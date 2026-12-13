#!/bin/bash
# Makes throwaway certificates for a test cluster, as the Terraform pki module makes them: a
# nodes CA and a clients CA (ECDSA P-256), a node certificate per node with the URI SAN
# spiffe://<trust domain>/node/<host>:<port>, an admin client with the URI SAN
# spiffe://<trust domain>/rr/admin, and a 32-byte KEK per node. For tests only.
#
# Usage: certs.sh OUT_DIR TRUST_DOMAIN NAME=HOST:PORT...
# Writes to OUT_DIR: nodes-ca.pem, clients-ca.pem, admin.pem, admin.key, and per node NAME.pem,
# NAME.key and NAME.kek.
set -euo pipefail

out=${1:?usage: certs.sh OUT_DIR TRUST_DOMAIN NAME=HOST:PORT...}
domain=${2:?}
shift 2
mkdir -p "$out"
cd "$out"
umask 077

key() { openssl ecparam -name prime256v1 -genkey -noout -out "$1"; }

ca() {
	key "$1.key"
	openssl req -x509 -new -key "$1.key" -subj "/CN=test $1" -days 30 -sha256 \
		-addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign \
		-out "$1.pem"
}

# leaf NAME CA URI EKU
leaf() {
	key "$1.key"
	openssl req -new -key "$1.key" -subj "/CN=$1" -out "$1.csr"
	openssl x509 -req -in "$1.csr" -CA "$2.pem" -CAkey "$2.key" -CAcreateserial -days 30 -sha256 \
		-extfile <(printf 'basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=%s\nsubjectAltName=URI:%s\n' "$4" "$3") \
		-out "$1.pem" 2>/dev/null
	rm -f "$1.csr"
}

ca nodes-ca
ca clients-ca
for spec in "$@"; do
	name=${spec%%=*}
	leaf "$name" nodes-ca "spiffe://$domain/node/${spec#*=}" serverAuth,clientAuth
	head -c 32 /dev/urandom >"$name.kek"
done
leaf admin clients-ca "spiffe://$domain/rr/admin" clientAuth
chmod 0644 ./*.pem
