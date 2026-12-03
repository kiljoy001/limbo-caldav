#!/bin/sh
# Run t/calsrvlisten_test.b with the TLS/keyfs/authsrv fixtures it needs.
#
# The test reads /lib/testdata/tls/chain.pem and /lib/certs/limbo-test-ca.der
# inside the emu root, so this harness generates the test certificates and
# copies them into build/root before running.  Ports are chosen by the test
# with tcp!127.0.0.1!0; nothing here binds a fixed port.

set -eu

repo=$(cd "$(dirname "$0")/.." && pwd)
root=$repo/build/root
limbo=$repo/.ref/infernode-bin/limbo
mods="-I $repo/.ref/infernode-bin/module -I $repo/module"

mkdir -p "$root/dis/lib" "$root/t" "$root/lib/testdata/tls" "$root/lib/certs"

# The test-only key material is generated, never committed.
sh "$repo/tools/make_test_certs.sh"
cp "$repo/.scratch/pem/chain.pem" "$root/lib/testdata/tls/chain.pem"
cp "$repo/.scratch/pem/chain2.pem" "$root/lib/testdata/tls/chain2.pem"
cp "$repo/.scratch/pem/leaf-key.pem" "$root/lib/testdata/tls/leaf-key.pem"
cp "$repo/.scratch/pem/leaf2-key.pem" "$root/lib/testdata/tls/leaf2-key.pem"
cp "$repo/.scratch/pem/other-key.pem" "$root/lib/testdata/tls/other-key.pem"
cp "$repo/.scratch/pem/rsa-key.pem" "$root/lib/testdata/tls/rsa-key.pem"
cp "$repo/.scratch/pem/ca-cert.der" "$root/lib/certs/limbo-test-ca.der"

# Rebuild only what this test loads.
$limbo $mods -o "$root/dis/lib/tz.dis" "$repo/appl/lib/tz.b"
$limbo $mods -o "$root/dis/lib/icalendar.dis" "$repo/appl/lib/icalendar.b"
$limbo $mods -o "$root/dis/lib/caldev.dis" "$repo/appl/lib/caldev.b"
$limbo $mods -o "$root/dis/lib/httpd.dis" "$repo/appl/lib/httpd.b"
$limbo $mods -o "$root/dis/lib/authhttp.dis" "$repo/appl/lib/authhttp.b"
$limbo $mods -o "$root/dis/lib/calsrv.dis" "$repo/appl/lib/calsrv.b"
$limbo $mods -o "$root/t/calsrvlisten_test.dis" "$repo/t/calsrvlisten_test.b"

timeout 120 "$root/emu" -r "$root" /dis/sh.dis \
	-c '/dis/limbtest.dis /t/calsrvlisten_test.dis'
