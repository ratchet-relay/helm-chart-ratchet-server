#!/bin/bash
# Runs before rrd, in its image and as its user: copies the node's TLS files and KEK from their
# volumes (a Secret, a CSI volume, anything) into /etc/ratchet, with the modes that rrd needs.
# A mounted Secret cannot give them: with fsGroup the KEK would be group-readable, and rrd
# refuses a KEK that is not 0600 or tighter.
#
# The environment names the source files:
#   CERT KEY NODES_CA CLIENTS_CA KEK [HEALTH_CERT HEALTH_KEY]
# and KEK_ENCODING says how the KEK file holds the key: raw (default) or base64.
set -euo pipefail
umask 077

# copy FROM TO MODE [base64]: with base64, FROM is decoded on the way.
copy() {
	local from=$1 to=$2 mode=$3 encoding=${4:-raw}
	if [ ! -s "$from" ]; then
		echo "prepare: $from is missing or empty" >&2
		exit 1
	fi
	if [ "$encoding" = base64 ]; then
		if ! base64 -d "$from" >"$to.new" 2>/dev/null; then
			rm -f "$to.new"
			echo "prepare: $from is not base64, and kek.encoding is base64" >&2
			exit 1
		fi
	else
		cp "$from" "$to.new"
	fi
	chmod "$mode" "$to.new"
	mv -f "$to.new" "$to"
}

case "${KEK_ENCODING:=raw}" in
raw | base64) ;;
*)
	echo "prepare: KEK_ENCODING must be raw or base64, not $KEK_ENCODING" >&2
	exit 1
	;;
esac

copy "${CERT:?}" /etc/ratchet/tls/server.pem 0644
copy "${KEY:?}" /etc/ratchet/tls/server.key 0600
copy "${NODES_CA:?}" /etc/ratchet/tls/nodes-ca.pem 0644
copy "${CLIENTS_CA:?}" /etc/ratchet/tls/clients-ca.pem 0644
copy "${KEK:?}" /etc/ratchet/keys/kek.bin 0600 "$KEK_ENCODING"
if [ "$(stat -c %s /etc/ratchet/keys/kek.bin)" != 32 ]; then
	rm -f /etc/ratchet/keys/kek.bin
	echo "prepare: the KEK in $KEK is not 32 bytes (kek.encoding is $KEK_ENCODING)" >&2
	exit 1
fi
if [ -n "${HEALTH_CERT:-}" ]; then
	copy "$HEALTH_CERT" /etc/ratchet/tls/health.pem 0644
	copy "${HEALTH_KEY:?}" /etc/ratchet/tls/health.key 0600
fi
echo "prepare: the node's certificate, key, CAs and KEK are in place"
