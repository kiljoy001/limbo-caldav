#!/bin/sh
# Generate the P-256 fixtures the TLS server tests need.  These are
# test-only keys: they stay under .scratch/pem, are never committed,
# and are copied into a build root only to run a test.

set -e

mkdir -p /home/scott/Repo/limbo-caldav/.scratch/pem
rm -f /home/scott/Repo/limbo-caldav/.scratch/pem/*.pem
rm -f /home/scott/Repo/limbo-caldav/.scratch/pem/*.csr
rm -f /home/scott/Repo/limbo-caldav/.scratch/pem/*.srl

# CA
openssl ecparam -name prime256v1 -genkey -noout \
	-out /home/scott/Repo/limbo-caldav/.scratch/pem/ca-sec1.pem
openssl pkcs8 -topk8 -nocrypt \
	-in /home/scott/Repo/limbo-caldav/.scratch/pem/ca-sec1.pem \
	-out /home/scott/Repo/limbo-caldav/.scratch/pem/ca-key.pem
openssl req -new -x509 -sha256 -days 3650 \
	-key /home/scott/Repo/limbo-caldav/.scratch/pem/ca-key.pem \
	-out /home/scott/Repo/limbo-caldav/.scratch/pem/ca-cert.pem \
	-subj /CN=limbo-test-ca

# leaf, signed by the CA
openssl ecparam -name prime256v1 -genkey -noout \
	-out /home/scott/Repo/limbo-caldav/.scratch/pem/leaf-sec1.pem
openssl pkcs8 -topk8 -nocrypt \
	-in /home/scott/Repo/limbo-caldav/.scratch/pem/leaf-sec1.pem \
	-out /home/scott/Repo/limbo-caldav/.scratch/pem/leaf-key.pem
openssl req -new -sha256 \
	-key /home/scott/Repo/limbo-caldav/.scratch/pem/leaf-key.pem \
	-out /home/scott/Repo/limbo-caldav/.scratch/pem/leaf.csr \
	-subj /CN=limbo-test-leaf
openssl x509 -req -sha256 -days 3650 \
	-in /home/scott/Repo/limbo-caldav/.scratch/pem/leaf.csr \
	-CA /home/scott/Repo/limbo-caldav/.scratch/pem/ca-cert.pem \
	-CAkey /home/scott/Repo/limbo-caldav/.scratch/pem/ca-key.pem \
	-CAcreateserial \
	-out /home/scott/Repo/limbo-caldav/.scratch/pem/leaf-cert.pem
cat /home/scott/Repo/limbo-caldav/.scratch/pem/leaf-cert.pem \
    /home/scott/Repo/limbo-caldav/.scratch/pem/ca-cert.pem \
	> /home/scott/Repo/limbo-caldav/.scratch/pem/chain.pem

# a second leaf from the same CA, for a TLS reload
openssl ecparam -name prime256v1 -genkey -noout \
	-out /home/scott/Repo/limbo-caldav/.scratch/pem/leaf2-sec1.pem
openssl pkcs8 -topk8 -nocrypt \
	-in /home/scott/Repo/limbo-caldav/.scratch/pem/leaf2-sec1.pem \
	-out /home/scott/Repo/limbo-caldav/.scratch/pem/leaf2-key.pem
openssl req -new -sha256 \
	-key /home/scott/Repo/limbo-caldav/.scratch/pem/leaf2-key.pem \
	-out /home/scott/Repo/limbo-caldav/.scratch/pem/leaf2.csr \
	-subj /CN=limbo-test-leaf2
openssl x509 -req -sha256 -days 3650 \
	-in /home/scott/Repo/limbo-caldav/.scratch/pem/leaf2.csr \
	-CA /home/scott/Repo/limbo-caldav/.scratch/pem/ca-cert.pem \
	-CAkey /home/scott/Repo/limbo-caldav/.scratch/pem/ca-key.pem \
	-CAcreateserial \
	-out /home/scott/Repo/limbo-caldav/.scratch/pem/leaf2-cert.pem
cat /home/scott/Repo/limbo-caldav/.scratch/pem/leaf2-cert.pem \
    /home/scott/Repo/limbo-caldav/.scratch/pem/ca-cert.pem \
	> /home/scott/Repo/limbo-caldav/.scratch/pem/chain2.pem

# the CA in DER, for a client trust store
openssl x509 -in /home/scott/Repo/limbo-caldav/.scratch/pem/ca-cert.pem \
	-outform DER \
	-out /home/scott/Repo/limbo-caldav/.scratch/pem/ca-cert.der

# an independent P-256 pair, for a key that is not the chain's
openssl ecparam -name prime256v1 -genkey -noout \
	-out /home/scott/Repo/limbo-caldav/.scratch/pem/other-sec1.pem
openssl pkcs8 -topk8 -nocrypt \
	-in /home/scott/Repo/limbo-caldav/.scratch/pem/other-sec1.pem \
	-out /home/scott/Repo/limbo-caldav/.scratch/pem/other-key.pem
openssl req -new -x509 -sha256 -days 3650 \
	-key /home/scott/Repo/limbo-caldav/.scratch/pem/other-key.pem \
	-out /home/scott/Repo/limbo-caldav/.scratch/pem/other-cert.pem \
	-subj /CN=limbo-test-other

# an RSA key: a private key that is not P-256
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 \
	-out /home/scott/Repo/limbo-caldav/.scratch/pem/rsa-key.pem 2>/dev/null

exit 0
