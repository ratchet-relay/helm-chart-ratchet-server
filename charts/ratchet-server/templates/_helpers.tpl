{{/* Names: the chart's full name, at most 63 characters less room for a node's suffix. */}}
{{- define "ratchet.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "ratchet.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 40 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .Chart.Name .Values.nameOverride -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 40 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 40 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "ratchet.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "ratchet.selectorLabels" -}}
app.kubernetes.io/name: {{ include "ratchet.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "ratchet.labels" -}}
helm.sh/chart: {{ include "ratchet.chart" . }}
{{ include "ratchet.selectorLabels" . }}
app.kubernetes.io/version: {{ include "ratchet.imageTag" . | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{- define "ratchet.imageTag" -}}
{{- default .Chart.AppVersion .Values.image.tag -}}
{{- end -}}

{{- define "ratchet.image" -}}
{{- printf "%s:%s" .Values.image.repository (include "ratchet.imageTag" .) -}}
{{- end -}}

{{- define "ratchet.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (include "ratchet.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
{{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{/* A node's StatefulSet, and the prefix of its pod's name. Call with (dict "root" $ "node" $name). */}}
{{- define "ratchet.nodeName" -}}
{{- printf "%s-%s" (include "ratchet.fullname" .root) .node -}}
{{- end -}}

{{/* A node's host: its own, or its pod's name under the headless Service. */}}
{{- define "ratchet.nodeHost" -}}
{{- $n := index .root.Values.nodes .node -}}
{{- if $n.host -}}
{{- $n.host -}}
{{- else -}}
{{- printf "%s-0.%s.%s.svc.%s" (include "ratchet.nodeName" .) (include "ratchet.fullname" .root) .root.Release.Namespace .root.Values.clusterDomain -}}
{{- end -}}
{{- end -}}

{{- define "ratchet.nodeEndpoint" -}}
{{- printf "%s:%d" (include "ratchet.nodeHost" .) (int .root.Values.port) -}}
{{- end -}}

{{- define "ratchet.tlsSecretName" -}}
{{- if .root.Values.tls.secretNameTemplate -}}
{{- tpl .root.Values.tls.secretNameTemplate (dict "node" .node "Template" .root.Template) -}}
{{- else -}}
{{- printf "%s-tls" (include "ratchet.nodeName" .) -}}
{{- end -}}
{{- end -}}

{{- define "ratchet.kekSecretName" -}}
{{- if .root.Values.kek.secretNameTemplate -}}
{{- tpl .root.Values.kek.secretNameTemplate (dict "node" .node "Template" .root.Template) -}}
{{- else -}}
{{- printf "%s-kek" (include "ratchet.nodeName" .) -}}
{{- end -}}
{{- end -}}

{{- define "ratchet.caSecretName" -}}
{{- default (printf "%s-ca" (include "ratchet.fullname" .)) .Values.tls.ca.secretName -}}
{{- end -}}

{{/* The node names of a role, sorted. */}}
{{- define "ratchet.nodesWithRole" -}}
{{- $out := list -}}
{{- range $name := keys .root.Values.nodes | sortAlpha -}}
{{- if eq (default "clustered" (index $.root.Values.nodes $name).role) $.role -}}
{{- $out = append $out $name -}}
{{- end -}}
{{- end -}}
{{- toJson $out -}}
{{- end -}}

{{/* Refuse a set of nodes the server cannot run: one standalone node, or 3 to 16 clustered nodes plus read replicas. */}}
{{- define "ratchet.validate" -}}
{{- $standalone := include "ratchet.nodesWithRole" (dict "root" . "role" "standalone") | fromJsonArray -}}
{{- $clustered := include "ratchet.nodesWithRole" (dict "root" . "role" "clustered") | fromJsonArray -}}
{{- $replicas := include "ratchet.nodesWithRole" (dict "root" . "role" "read_replica") | fromJsonArray -}}
{{- if eq (len .Values.nodes) 0 -}}
{{- fail "nodes: give one standalone node, or 3 to 16 clustered nodes and any read replicas" -}}
{{- end -}}
{{- range $name, $n := .Values.nodes -}}
{{- if not (regexMatch "^[a-z0-9]([a-z0-9-]*[a-z0-9])?$" $name) -}}
{{- fail (printf "nodes: %q is not a DNS label: use lowercase letters, digits and '-'" $name) -}}
{{- end -}}
{{- if not (has (default "clustered" $n.role) (list "standalone" "clustered" "read_replica")) -}}
{{- fail (printf "nodes.%s.role must be standalone, clustered or read_replica" $name) -}}
{{- end -}}
{{- end -}}
{{- if gt (len $standalone) 0 -}}
{{- if ne (len .Values.nodes) 1 -}}
{{- fail "nodes: a standalone node runs alone: give one standalone node, or 3 to 16 clustered nodes and any read replicas" -}}
{{- end -}}
{{- else if or (lt (len $clustered) 3) (gt (len $clustered) 16) -}}
{{- fail "nodes: a cluster needs 3 to 16 clustered nodes, plus any read replicas" -}}
{{- end -}}
{{- if not (has .Values.kek.encoding (list "raw" "base64")) -}}
{{- fail "kek.encoding must be raw or base64" -}}
{{- end -}}
{{- if not (has (int .Values.found.voters) (list 3 5)) -}}
{{- fail "found.voters must be 3 or 5" -}}
{{- end -}}
{{- if and (gt (len $clustered) 0) (gt (int .Values.found.voters) (len $clustered)) -}}
{{- fail "found.voters is more than the clustered nodes" -}}
{{- end -}}
{{- if and .Values.found.enabled (gt (len $clustered) 0) (not .Values.found.adminSecret.secretName) -}}
{{- fail "found.adminSecret.secretName: the founding Job needs the admin client's certificate and key; or set found.enabled=false and found the cluster by hand" -}}
{{- end -}}
{{- if and .Values.found.enabled (gt (len $clustered) 0) (not .Values.adminPrincipal) -}}
{{- fail "adminPrincipal: the founding Job's client needs admin rights, which adminPrincipal grants while no ACL rule exists" -}}
{{- end -}}
{{- end -}}

{{/* A node's rr.conf: what the chart writes, then settings, section by section. Paths are the
image's. Call with (dict "root" $ "node" $name). */}}
{{- define "ratchet.rrConf" -}}
{{- $root := .root -}}
{{- $n := index $root.Values.nodes .node -}}
{{- /* A read replica runs as clustered: the server takes no server_role = read_replica yet, and
the founding Job joins it with add-node --read-only, so it never votes. */ -}}
{{- $server := dict
  "server_role" (ternary "standalone" "clustered" (eq (default "clustered" $n.role) "standalone"))
  "listen_addr" "0.0.0.0"
  "listen_port" (toString $root.Values.port)
  "tls_cert" "/etc/ratchet/tls/server.pem"
  "tls_key" "/etc/ratchet/tls/server.key"
  "tls_ca" "/etc/ratchet/tls/clients-ca.pem"
  "peer_tls_ca" "/etc/ratchet/tls/nodes-ca.pem"
  "pid_file" "" -}}
{{- if $n.zone -}}
{{- $_ := set $server "zone" $n.zone -}}
{{- end -}}
{{- $base := dict
  "server" $server
  "security" (dict "file_encryption_enabled" "true" "kek_path" "/etc/ratchet/keys/kek.bin" "admin_principal" $root.Values.adminPrincipal)
  "extensions" (dict "extension_path" "/usr/lib/ratchet/extensions")
  "logging" (dict "level" $root.Values.logLevel "format" "json" "file" "stderr") -}}
{{- $order := list "server" "security" "extensions" "logging" -}}
{{- range $s := keys $root.Values.settings | sortAlpha -}}
{{- if not (has $s $order) -}}
{{- $order = append $order $s -}}
{{- end -}}
{{- end -}}
{{- range $i, $s := $order -}}
{{- if $i }}
{{ end -}}
[{{ $s }}]
{{ $section := merge (deepCopy (default dict (index $root.Values.settings $s))) (default dict (index $base $s)) -}}
{{- range $k := keys $section | sortAlpha -}}
{{ $k }} = {{ index $section $k }}
{{ end -}}
{{- end -}}
{{- end -}}

{{/* What restarts a node when it changes: its rr.conf and the scripts. */}}
{{- define "ratchet.nodeChecksum" -}}
{{- printf "%s\n%s\n%s" (include "ratchet.rrConf" .) (.root.Files.Get "files/prepare.sh") (.root.Files.Get "files/found.sh") | sha256sum -}}
{{- end -}}
