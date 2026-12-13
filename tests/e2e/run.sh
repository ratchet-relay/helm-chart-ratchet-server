#!/bin/bash
# Installs the chart on a Kubernetes cluster (kind in CI), with throwaway certificates, and
# checks that a real cluster comes up:
#   1. three clustered nodes and a read replica start, and the Job founds the cluster;
#   2. every node reports ok, and the replica is a read-only member;
#   3. an upgrade that makes a new founding Job changes nothing: the Job sees a founded cluster;
#   4. a node whose pod is deleted comes back with its data, and the cluster is ok again.
#
# Usage: run.sh [CHART_DIR]. Needs kubectl, helm and openssl, and a current kubectl context.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
chart=${1:-$here/../../charts/ratchet-server}
ns=ratchet-e2e
release=rr
full=$release-ratchet-server
port=7443
domain=test.ratchet
values=$chart/ci/cluster-values.yaml
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

log() { echo "e2e: $*"; }
fail() {
	echo "::error::e2e: $*"
	dump
	exit 1
}

dump() {
	echo "::group::pods, events and logs"
	kubectl -n "$ns" get pods,pvc,jobs -o wide || true
	kubectl -n "$ns" get events --sort-by=.lastTimestamp | tail -40 || true
	for p in $(kubectl -n "$ns" get pods -o name 2>/dev/null); do
		echo "--- $p"
		kubectl -n "$ns" logs "$p" --all-containers --tail=60 || true
	done
	echo "::endgroup::"
}

host() { echo "$full-$1-0.$full.$ns.svc.cluster.local"; }

nodes=(node-a node-b node-c replica)

log "making certificates"
specs=()
for n in "${nodes[@]}"; do
	specs+=("$n=$(host "$n"):$port")
done
"$here/certs.sh" "$work/certs" "$domain" "${specs[@]}" >/dev/null 2>&1

log "making the Secrets"
kubectl create namespace "$ns"
c=$work/certs
for n in "${nodes[@]}"; do
	kubectl -n "$ns" create secret tls "$full-$n-tls" --cert="$c/$n.pem" --key="$c/$n.key" >/dev/null
	kubectl -n "$ns" create secret generic "$full-$n-kek" --from-file=kek.bin="$c/$n.kek" >/dev/null
done
kubectl -n "$ns" create secret generic "$full-ca" \
	--from-file=nodes-ca.pem="$c/nodes-ca.pem" --from-file=clients-ca.pem="$c/clients-ca.pem" >/dev/null
kubectl -n "$ns" create secret tls ratchet-admin --cert="$c/admin.pem" --key="$c/admin.key" >/dev/null

# list_nodes: rr_cluster list-nodes from inside node-a, with the admin client the probe uses.
list_nodes() {
	kubectl -n "$ns" exec "$full-node-a-0" -c rrd -- rr_cluster list-nodes \
		--host="$(host node-b)" --port="$port" --cert=/etc/ratchet/tls/health.pem \
		--key=/etc/ratchet/tls/health.key --ca=/etc/ratchet/tls/nodes-ca.pem
}

# wait_ok SECONDS: until every node, the replica too, reports ok.
wait_ok() {
	local deadline=$((SECONDS + $1)) out
	while :; do
		if out=$(list_nodes 2>&1) && [ "$(grep -c ' ok ' <<<"$out")" = "${#nodes[@]}" ]; then
			echo "$out"
			return 0
		fi
		if [ "$SECONDS" -ge "$deadline" ]; then
			echo "$out"
			return 1
		fi
		sleep 5
	done
}

wait_found() {
	kubectl -n "$ns" wait --for=condition=complete job \
		-l "app.kubernetes.io/instance=$release,app.kubernetes.io/component=found" --timeout=600s ||
		fail "the founding Job did not complete"
	kubectl -n "$ns" logs -l "app.kubernetes.io/instance=$release,app.kubernetes.io/component=found" --tail=-1
}

log "1. installing: three clustered nodes and a read replica"
helm install "$release" "$chart" -n "$ns" -f "$values" --wait --timeout 10m ||
	fail "helm install failed"
log "waiting for the founding Job"
wait_found

log "2. every node ok, the replica read-only"
out=$(wait_ok 180) || fail "not every node is ok: $out"
echo "$out"
grep -q "^$(host replica):$port .* read-only " <<<"$out" || fail "the replica is not a read-only member"
[ "$(grep -c ' yes ' <<<"$out")" = 3 ] || fail "the cluster does not have 3 voters"

log "3. an upgrade with a new founding Job changes nothing"
helm upgrade "$release" "$chart" -n "$ns" -f "$values" --set 'found.extraArgs={--max-groups=16}' \
	--wait --timeout 10m || fail "helm upgrade failed"
jobs=$(kubectl -n "$ns" get jobs -l "app.kubernetes.io/component=found" -o name)
[ "$(wc -l <<<"$jobs")" = 1 ] || fail "expected one founding Job after the upgrade: $jobs"
wait_found | tee "$work/found2.log"
grep -q "is a member: the cluster is founded" "$work/found2.log" || fail "the second Job did not see a founded cluster"
if grep -q "founding the cluster" "$work/found2.log"; then
	fail "the second Job founded the cluster again"
fi

log "4. a deleted pod comes back with its data"
kubectl -n "$ns" delete pod "$full-node-c-0" --wait
kubectl -n "$ns" wait --for=condition=ready pod "$full-node-c-0" --timeout=300s || fail "node-c did not come back"
out=$(wait_ok 180) || fail "the cluster is not ok after node-c came back: $out"
echo "$out"

log "passed"
