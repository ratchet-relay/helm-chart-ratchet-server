#!/bin/bash
# Runs before rrd, in its image and as its user: copies the node's TLS files and KEK from their
# volumes (a Secret, a CSI volume, anything) into /etc/ratchet, with the modes that rrd needs.
# A mounted Secret cannot give them: with fsGroup the KEK would be group-readable, and rrd
# refuses a KEK that is not 0600 or tighter.
#
# The environment names the source files:
#   CERT KEY NODES_CA CLIENTS_CA KEK [HEALTH_CERT HEALTH_KEY]
set -euo pipefail
umask 077

copy() {
	local from=$1 to=$2 mode=$3
	if [ ! -s "$from" ]; then
		echo "prepare: $from is missing or empty" >&2
		exit 1
	fi
	cp "$from" "$to.new"
	chmod "$mode" "$to.new"
	mv -f "$to.new" "$to"
}

copy "${CERT:?}" /etc/ratchet/tls/server.pem 0644
copy "${KEY:?}" /etc/ratchet/tls/server.key 0600
copy "${NODES_CA:?}" /etc/ratchet/tls/nodes-ca.pem 0644
copy "${CLIENTS_CA:?}" /etc/ratchet/tls/clients-ca.pem 0644
copy "${KEK:?}" /etc/ratchet/keys/kek.bin 0600
if [ "$(stat -c %s /etc/ratchet/keys/kek.bin)" != 32 ]; then
	echo "prepare: the KEK in $KEK is not 32 bytes" >&2
	exit 1
fi
if [ -n "${HEALTH_CERT:-}" ]; then
	copy "$HEALTH_CERT" /etc/ratchet/tls/health.pem 0644
	copy "${HEALTH_KEY:?}" /etc/ratchet/tls/health.key 0600
fi
echo "prepare: the node's certificate, key, CAs and KEK are in place"
