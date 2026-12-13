#!/bin/bash
# Runs files/prepare.sh in the server image of the chart's appVersion, as the pod's init
# container runs it (UID 10001, read-only root, the target folders in tmpfs), with a raw KEK, a
# base64 KEK, and KEKs it must refuse. Needs docker.
#
# Usage: run.sh [CHART_DIR]
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
chart=$(cd "${1:-$here/../../charts/ratchet-server}" && pwd)
tag=$(sed -n 's/^appVersion: *"\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$chart/Chart.yaml")
image=ghcr.io/ratchet-relay/ratchet-server:$tag
# Beside the script, not in $TMPDIR: Docker Desktop on macOS doesn't share its temp folders.
work=$(mktemp -d "$here/work.XXXXXX")
trap 'rm -rf "$work"' EXIT

fail() {
	echo "::error::prepare: $*"
	exit 1
}

# The pod's files: placeholders for the PEM files, which prepare.sh copies without reading.
for f in tls.crt tls.key nodes-ca.pem clients-ca.pem; do
	echo "$f" >"$work/$f"
done
head -c 32 /dev/urandom >"$work/kek.raw"
base64 <"$work/kek.raw" | tr -d "\n" >"$work/kek.b64"
head -c 31 /dev/urandom >"$work/kek.short"
echo 'not base64 !' >"$work/kek.bad"
# The container runs as 10001: open the folder (mktemp makes it 0700) and its throwaway files.
chmod 0755 "$work"
chmod 0644 "$work"/*

# prepare KEK_FILE ENCODING: runs prepare.sh, then prints the KEK it wrote as hex, and its mode.
prepare() {
	docker run --rm -u 10001:10001 --read-only \
		--tmpfs /etc/ratchet/tls:uid=10001,gid=10001 --tmpfs /etc/ratchet/keys:uid=10001,gid=10001 \
		-v "$work":/in:ro -v "$chart/files":/opt/ratchet/scripts:ro \
		-e CERT=/in/tls.crt -e KEY=/in/tls.key -e NODES_CA=/in/nodes-ca.pem \
		-e CLIENTS_CA=/in/clients-ca.pem -e KEK="/in/$1" -e KEK_ENCODING="$2" \
		--entrypoint bash "$image" -c \
		'bash /opt/ratchet/scripts/prepare.sh >&2 && od -An -tx1 -v /etc/ratchet/keys/kek.bin | tr -d " \n" && stat -c " %a" /etc/ratchet/keys/kek.bin'
}

want="$(od -An -tx1 -v "$work/kek.raw" | tr -d ' \n') 600"

echo "prepare: a raw KEK"
got=$(prepare kek.raw raw) || fail "refused a raw 32-byte KEK"
[ "$got" = "$want" ] || fail "a raw KEK came out as $got, not $want"

echo "prepare: a base64 KEK"
got=$(prepare kek.b64 base64) || fail "refused a base64 KEK"
[ "$got" = "$want" ] || fail "a base64 KEK came out as $got, not $want"

echo "prepare: refusals"
prepare kek.b64 raw >/dev/null 2>&1 && fail "took base64 text as a raw KEK"
prepare kek.short raw >/dev/null 2>&1 && fail "took a 31-byte KEK"
prepare kek.bad base64 >/dev/null 2>&1 && fail "took a KEK that is not base64"
prepare kek.raw hex >/dev/null 2>&1 && fail "took an unknown encoding"

echo "prepare: passed"
