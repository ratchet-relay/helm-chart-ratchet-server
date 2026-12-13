# Helm chart for Ratchet Relay Server

Runs [Ratchet Relay Server](https://github.com/ratchet-relay/ratchet-server) on any Kubernetes cluster: EKS, GKE, AKS or your own. The chart has nothing tied to a cloud. What differs by platform comes in through values: storage, how the certificates arrive, the pods' cloud identity, and load balancers.

- **One StatefulSet per node.** Each node keeps its own name, address, certificate, role and zone. Its pod mounts only its own key and KEK.
- **Certificates from any source.** cert-manager, External Secrets, the Secrets Store CSI driver (AWS, Google, Azure, Vault), or Secrets you make yourself.
- **An optional founding Job.** It runs `rr_cluster start-cluster` once and joins the read replicas. It's a plain Job, so Helm, Kustomize, Argo CD or `kubectl apply` all work. Run again, it changes nothing.
- **Readiness from `rr_health`**, when you give it a monitor client.

On AWS, the Terraform module [terraform-aws-ratchet-server](https://github.com/ratchet-relay/terraform-aws-ratchet-server) makes the cloud side and feeds this chart its values.

## Before you install

Each node needs a certificate whose URI SAN is its address: `spiffe://<trust domain>/node/<host>:<port>`. The default host is the pod's name under the headless Service:

```
<release>-ratchet-server-<node>-0.<release>-ratchet-server.<namespace>.svc.cluster.local
```

Set `nodes.<node>.host` to use your own names, such as ones external-dns publishes.

By default the chart reads these Secrets in the release's namespace (`<fullname>` is `<release>-ratchet-server`):

| Secret | Keys | What |
|---|---|---|
| `<fullname>-<node>-tls` | `tls.crt`, `tls.key` | The node's certificate and key (type `kubernetes.io/tls`, as cert-manager writes it) |
| `<fullname>-<node>-kek` | `kek.bin` | The node's 32-byte key-encryption key, raw, or as base64 text with `kek.encoding: base64`. Never change it under a node's data. |
| `<fullname>-ca` | `nodes-ca.pem`, `clients-ca.pem` | The CA that signs the nodes, and the CA that signs the clients |
| `found.adminSecret.secretName` | `tls.crt`, `tls.key` | The admin client, whose SPIFFE ID is `adminPrincipal`, for the founding Job |

Every name and key can be changed in `values.yaml`.

## Install

A three-node cluster, founded by the Job:

```yaml
# values.yaml
adminPrincipal: spiffe://example.org/rr/admin
nodes:
  node-a: {}
  node-b: {}
  node-c: {}
found:
  adminSecret:
    secretName: ratchet-admin
```

```sh
helm install rr charts/ratchet-server -n ratchet -f values.yaml
kubectl -n ratchet logs -l app.kubernetes.io/component=found -f
```

The chart isn't published yet, so install from a clone. Publishing to `oci://ghcr.io/ratchet-relay/charts/ratchet-server` comes with the first release.

For one standalone node, give one node with `role: standalone`. No Job runs.

## Nodes

`nodes` maps a node's name (a DNS label) to its settings:

| Setting | What |
|---|---|
| `role` | `standalone`, `clustered` (default) or `read_replica`. A cluster has 3 to 16 clustered nodes plus any read replicas. |
| `host` | The node's address, as in its certificate. |
| `zone` | `zone` in rr.conf: voters of a group are spread over zones. With `pinToZone` (default true), the pod also runs only in that zone. |
| `tlsVolume`, `kekVolume` | Any volume source, in place of the node's Secret, such as a CSI volume. |
| `nodeSelector`, `tolerations`, `resources` | Override the chart-wide values for this node. |
| `service` | Merged over `service.perNode` for this node's Service. |

**Read replicas.** The server doesn't take `server_role = read_replica` yet. A read replica runs as a clustered node, and the founding Job joins it with `rr_cluster add-node --read-only`: it serves reads and never votes.

## Certificates

The pod copies its files into `/etc/ratchet` at start, with the modes `rrd` needs: a mounted Secret can't give the KEK mode 0600. So a renewed certificate takes effect when the pod restarts. A tool such as Reloader can restart pods when their Secret changes. Restart one node at a time (see Upgrades).

**cert-manager.** A `Certificate` per node, issued by the nodes CA:

```yaml
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: rr-ratchet-server-node-a
spec:
  secretName: rr-ratchet-server-node-a-tls
  issuerRef: {name: ratchet-nodes-ca, kind: Issuer}
  uris: ["spiffe://example.org/node/rr-ratchet-server-node-a-0.rr-ratchet-server.ratchet.svc.cluster.local:7443"]
  usages: [digital signature, server auth, client auth]
  privateKey: {algorithm: ECDSA, size: 256}
```

cert-manager puts the CA in each Secret as `ca.crt`. Set `tls.ca.fromNodeSecret: true` and `tls.ca.nodesKey: ca.crt` to read the nodes CA from there. The clients CA still comes from `<fullname>-ca`.

**Secrets Store CSI driver.** Set `nodes.<node>.tlsVolume` and `kekVolume` to a `csi` volume with the node's `SecretProviderClass`. Name its objects to match `tls.certKey`, `tls.keyKey` and `kek.key` (`objectAlias` on AWS). Give each node its own class, so a pod can only read its own key.

The driver writes a secret as it's stored. A KEK kept as base64 text, as the Terraform module stores it in Secrets Manager, needs `kek.encoding: base64`: the pod decodes it at start. The default, `raw`, takes the 32 bytes as they are.

## Founding

With `found.enabled` (the default) and clustered nodes, a Job:

1. waits until every node takes connections;
2. asks each clustered node for the member list. A member answers, and the Job goes to step 4;
3. if every clustered node is forming, runs `rr_cluster start-cluster` with the clustered nodes in name order. The first `found.voters` (3 or 5) become voters;
4. runs `rr_cluster add-node --read-only` for each read replica that isn't a member yet.

The server makes this safe to repeat. `start-cluster` needs every node forming, and a refusal before the commit leaves every node forming with nothing saved. When it can't proceed yet, the Job exits 1 and its backoff tries again. The Job's name carries a hash of what it does, since a Job can't be changed: a new node list makes a new Job.

Off (`found.enabled: false`), NOTES.txt prints the `start-cluster` command to run by hand.

## Upgrades

`updateStrategy` defaults to `OnDelete`. Each node is its own StatefulSet, so with `RollingUpdate` every changed node would restart at once, and a cluster would lose its quorum until they're back. With `OnDelete`, an upgrade changes the StatefulSets but restarts nothing. Roll the nodes yourself, one at a time:

1. Delete one node's pod: `kubectl -n ratchet delete pod rr-ratchet-server-node-a-0`.
2. Wait until `rr_cluster list-nodes` shows every node ok.
3. Go on to the next node.

A standalone node can use `RollingUpdate`.

## Platforms

| | Storage | Certificates | Identity | Reaching the nodes |
|---|---|---|---|---|
| EKS | `ebs.csi.aws.com` (gp3) | cert-manager, or Secrets Manager through the CSI driver | EKS Pod Identity, or IRSA through `serviceAccount.annotations` | NLB per node (`service.perNode`) |
| GKE | `pd.csi.storage.gke.io` | cert-manager, or Secret Manager through the CSI driver | Workload Identity through `serviceAccount.annotations` | Internal load balancer per node |
| Your own | Any CSI driver | cert-manager, or your own Secrets | None needed | MetalLB, NodePort, or in-cluster names only |

`storageClass.create` makes a storage class from a provisioner and its parameters; `persistence.storageClassName` names it. Data volumes are kept when the release or a StatefulSet is deleted.

`charts/ratchet-server/ci/eks-values.yaml` shows a full EKS setup.

## Not in the chart

- **Backups and monitoring.** Use your platform's: EBS snapshots (the Terraform module's backup schedule finds volumes by the tags `ratchet:cluster` and `ratchet:volume=data`), GKE backups, or VolumeSnapshots, and your metrics and log stack.
- **The zone from the Kubernetes node.** A pod can't read its node's labels, so `zone` is set per node.
- **The file-descriptor limit.** Kubernetes can't set `ulimit`. The EC2 path runs with 65536. Raise the container runtime's default if your nodes' limit is lower.

## Development

| Check | Run |
|---|---|
| Lint | `helm lint --strict charts/ratchet-server -f charts/ratchet-server/ci/<name>-values.yaml` |
| Unit tests | `docker run --rm -v "$PWD/charts/ratchet-server":/apps helmunittest/helm-unittest:4.3.2-1.3.0 .` |
| Schemas | `helm template t charts/ratchet-server -f ... \| kubeconform -strict -summary -` |
| The init container's script | `tests/prepare/run.sh`, in the server image (needs docker) |
| A real cluster | `tests/e2e/run.sh`, against the current kubectl context (CI uses kind) |

CI runs all five on every pull request and in the merge queue. A change to only Markdown files and `.github/` skips them, unless it's in `.github/workflows/` or `.github/scripts/`.

## License

Apache License 2.0: see [LICENSE](LICENSE).
