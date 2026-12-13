#!/bin/bash
# Founds the cluster, once: rr_cluster start-cluster with the clustered nodes, then add-node
# --read-only for each read replica that is not a member yet. Run again on a founded cluster, it
# changes nothing. The server enforces "once": start-cluster needs every node forming (no saved
# member list), and a refusal before the commit leaves every node forming with nothing saved.
#
# The environment:
#   CLUSTERED  the clustered nodes' host:port, voters first, space-separated
#   REPLICAS   the read replicas' host:port, space-separated, or empty
#   VOTERS     3 or 5
#   CERT KEY   the admin client's certificate and key
#   CA         the nodes CA
#   EXTRA_ARGS more start-cluster options, space-separated, or empty
#   WAIT       seconds to wait for every node to take connections (default 600)
#
# Exit 0 when the cluster is founded and every replica is a member; 1 to be run again later
# (a node is not up yet, or the cluster is not ready); the Job's backoff retries it.
set -euo pipefail

read -r -a clustered <<<"${CLUSTERED:?}"
read -r -a replicas <<<"${REPLICAS:-}"
read -r -a extra <<<"${EXTRA_ARGS:-}"
tls=(--cert="${CERT:?}" --key="${KEY:?}" --ca="${CA:?}")

log() { echo "found: $*"; }

# host_of and port_of ENDPOINT: an IPv6 address keeps its brackets out.
host_of() {
	local h=${1%:*}
	h=${h#[}
	echo "${h%]}"
}
port_of() { echo "${1##*:}"; }

# Wait for every node to take TCP connections.
deadline=$((SECONDS + ${WAIT:-600}))
for e in "${clustered[@]}" "${replicas[@]}"; do
	until timeout 5 bash -c "exec 3<>/dev/tcp/$(host_of "$e")/$(port_of "$e")" 2>/dev/null; do
		if [ "$SECONDS" -ge "$deadline" ]; then
			log "$e takes no connection yet: will run again"
			exit 1
		fi
		sleep 5
	done
done
log "every node takes connections"

# list ENDPOINT: the members as that node knows them, or why not. A node answers with a table
# that starts with ADDRESS once it is a member, healthy or not.
members=
forming=0
for e in "${clustered[@]}"; do
	out=$(rr_cluster list-nodes --host="$(host_of "$e")" --port="$(port_of "$e")" "${tls[@]}" 2>&1) || true
	if grep -q '^ADDRESS ' <<<"$out"; then
		members=$out
		log "$e is a member: the cluster is founded"
		break
	fi
	if grep -q 'waits to be founded' <<<"$out"; then
		forming=$((forming + 1))
	else
		log "$e: $out"
	fi
done

if [ -z "$members" ]; then
	if [ "$forming" -ne "${#clustered[@]}" ]; then
		log "not every clustered node is forming, and none answers as a member: will run again"
		exit 1
	fi
	args=()
	for e in "${clustered[@]}"; do
		args+=(--node="$e")
	done
	log "founding the cluster with ${#clustered[@]} nodes, ${VOTERS:?} voters"
	rr_cluster start-cluster "${args[@]}" --voters="$VOTERS" "${extra[@]}" "${tls[@]}"
	members=$(rr_cluster list-nodes --host="$(host_of "${clustered[0]}")" --port="$(port_of "${clustered[0]}")" "${tls[@]}" 2>&1) || true
fi

for r in "${replicas[@]}"; do
	if grep -qxF "$r" <<<"$(awk 'NR > 1 { print $1 }' <<<"$members")"; then
		log "$r is a member already"
		continue
	fi
	log "adding the read replica $r"
	rr_cluster add-node --read-only --node="$r" \
		--host="$(host_of "${clustered[0]}")" --port="$(port_of "${clustered[0]}")" "${tls[@]}"
done
log "done"
