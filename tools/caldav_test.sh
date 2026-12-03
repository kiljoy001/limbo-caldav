#!/bin/sh
# Start a local Radicale, run t/caldav_test.dis against it, stop it.
#
# The test is skipped when /tmp/opencode/caldav.conf is absent, so plain
# `limbtest /t` needs no server.  This harness writes that file, so the
# CalDAV client tests run for real and against a fresh, temporary store.
#
# Layout: Radicale and its data live under /tmp/opencode; the config the
# test reads is inside the emu root (build/root/tmp/opencode).

set -eu

repo=$(cd "$(dirname "$0")/.." && pwd)
ref=$repo/.ref/infernode-bin
root=$repo/build/root
port=${CALDAV_PORT:-52321}
user=ann
pass=secret
tmp=$(mktemp -d /tmp/opencode/caldav-test.XXXXXX)
pid=
tls_pid=
digest_pid=
digest_sha_pid=
digest_ai_pid=
clean=

cleanup()
{
	if [ -n "$pid" ]; then
		kill "$pid" 2>/dev/null || true
		wait "$pid" 2>/dev/null || true
	fi
	if [ -n "$tls_pid" ]; then
		kill "$tls_pid" 2>/dev/null || true
		wait "$tls_pid" 2>/dev/null || true
	fi
	if [ -n "$digest_pid" ]; then
		kill "$digest_pid" 2>/dev/null || true
		wait "$digest_pid" 2>/dev/null || true
	fi
	if [ -n "$digest_sha_pid" ]; then
		kill "$digest_sha_pid" 2>/dev/null || true
		wait "$digest_sha_pid" 2>/dev/null || true
	fi
	if [ -n "$digest_ai_pid" ]; then
		kill "$digest_ai_pid" 2>/dev/null || true
		wait "$digest_ai_pid" 2>/dev/null || true
	fi
	if [ -n "$clean" ]; then
		rm -rf "$tmp"
		rm -f "$root/tmp/opencode/caldav.conf" "$root/tmp/opencode/sync.links"
		if [ -f "$tmp/ca.saved" ]; then
			cp "$tmp/ca.saved" "$root/lib/certs/limbo-test-ca.der"
		else
			rm -f "$root/lib/certs/limbo-test-ca.der"
		fi
	fi
}
trap cleanup EXIT INT TERM

if [ ! -x "$repo/.venv/bin/python" ]; then
	echo "caldav_test: $repo/.venv/bin/python is missing" >&2
	exit 1
fi
if [ ! -d /home/scott/Repo/radicale/radicale ]; then
	echo "caldav_test: /home/scott/Repo/radicale is missing" >&2
	exit 1
fi

mkdir -p "$tmp/data"
hash=$("$repo/.venv/bin/python" -c \
	'import bcrypt; print(bcrypt.hashpw(b"secret", bcrypt.gensalt()).decode())')
printf '%s:%s\n%s:%s\n' "$user" "$hash" bob "$hash" > "$tmp/users"

cat > "$tmp/config" <<EOF
[server]
hosts = 127.0.0.1:$port
max_connections = 8

[auth]
type = htpasswd
htpasswd_filename = $tmp/users
htpasswd_encryption = bcrypt

[rights]
type = owner_only

[storage]
type = multifilesystem
filesystem_folder = $tmp/data

[logging]
level = warning
EOF

PYTHONDONTWRITEBYTECODE=1 PYTHONPATH=/home/scott/Repo/radicale \
	"$repo/.venv/bin/python" -m radicale --config "$tmp/config" \
	> "$tmp/radicale.log" 2>&1 &
pid=$!
clean=1

ready=0
n=0
while [ "$n" -lt 100 ]; do
	if curl -sf -u "$user:$pass" -o /dev/null \
		-X PROPFIND -H 'Depth: 0' -H 'Content-Type: application/xml' \
		--data '<D:propfind xmlns:D="DAV:"><D:prop><D:resourcetype/></D:prop></D:propfind>' \
		"http://127.0.0.1:$port/"; then
		ready=1
		break
	fi
	n=$((n + 1))
	sleep 0.1
done
if [ "$ready" -ne 1 ]; then
	echo "caldav_test: Radicale did not start" >&2
	tail -n 20 "$tmp/radicale.log" >&2 || true
	exit 1
fi

code=$(curl -s -u "$user:$pass" -o /dev/null -w '%{http_code}' \
	-X MKCALENDAR -H 'Content-Type: application/xml' \
	--data '<C:mkcalendar xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav"><D:set><D:prop><D:displayname>Test</D:displayname></D:prop></D:set></C:mkcalendar>' \
	"http://127.0.0.1:$port/$user/cal/")
case $code in
201|405) ;;
*)
	echo "caldav_test: MKCALENDAR returned $code" >&2
	exit 1
	;;
esac

# Seed one event without the client under test.
seed=$(printf 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//limbo-caldav//EN\r\nBEGIN:VEVENT\r\nUID:seed1\r\nDTSTAMP:20260101T000000Z\r\nDTSTART:20260115T090000Z\r\nDTEND:20260115T100000Z\r\nSUMMARY:Seeded event\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n')
code=$(printf '%s' "$seed" | curl -s -u "$user:$pass" -o /dev/null -w '%{http_code}' \
	-X PUT -H 'Content-Type: text/calendar; charset=utf-8' --data-binary @- \
	"http://127.0.0.1:$port/$user/cal/seed1.ics")
case $code in
201|204) ;;
*)
	echo "caldav_test: seeding PUT returned $code" >&2
	exit 1
	;;
esac

# A recurring event for time-range and expand.
rec=$(printf 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//limbo-caldav//EN\r\nBEGIN:VEVENT\r\nUID:rec1\r\nDTSTAMP:20260101T000000Z\r\nDTSTART:20260110T090000Z\r\nDTEND:20260110T093000Z\r\nRRULE:FREQ=DAILY;COUNT=3\r\nSUMMARY:Recurring\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n')
code=$(printf '%s' "$rec" | curl -s -u "$user:$pass" -o /dev/null -w '%{http_code}' \
	-X PUT -H 'Content-Type: text/calendar; charset=utf-8' --data-binary @- \
	"http://127.0.0.1:$port/$user/cal/rec1.ics")
case $code in
201|204) ;;
*)
	echo "caldav_test: recurring seed PUT returned $code" >&2
	exit 1
	;;
esac

code=$(curl -s -u "$user:$pass" -o /dev/null -w '%{http_code}' \
	-X MKCALENDAR -H 'Content-Type: application/xml' \
	--data '<C:mkcalendar xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav"><D:set><D:prop><D:displayname>Sync</D:displayname></D:prop></D:set></C:mkcalendar>' \
	"http://127.0.0.1:$port/$user/sync/")
case $code in
201|405) ;;
*)
	echo "caldav_test: second MKCALENDAR returned $code" >&2
	exit 1
	;;
esac
pull=$(printf 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//limbo-caldav//EN\r\nBEGIN:VEVENT\r\nUID:pull1\r\nDTSTAMP:20260101T000000Z\r\nDTSTART:20260114T090000Z\r\nDTEND:20260114T100000Z\r\nSUMMARY:Pulled\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n')
code=$(printf '%s' "$pull" | curl -s -u "$user:$pass" -o /dev/null -w '%{http_code}' \
	-X PUT -H 'Content-Type: text/calendar; charset=utf-8' --data-binary @- \
	"http://127.0.0.1:$port/$user/sync/pull1.ics")
case $code in
201|204) ;;
*)
	echo "caldav_test: sync seed PUT returned $code" >&2
	exit 1
	;;
esac

# A second Radicale over TLS, with a test CA installed in the emu root.
tls_port=${CALDAV_TLS_PORT:-52328}
mkdir -p "$tmp/tls" "$tmp/tlsdata"
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$tmp/tls/ca.key" \
	-out "$tmp/tls/ca.pem" -days 2 -subj "/CN=Limbo Test CA" \
	-addext "basicConstraints=critical,CA:TRUE" >/dev/null 2>&1
openssl req -newkey rsa:2048 -nodes -keyout "$tmp/tls/srv.key" \
	-out "$tmp/tls/srv.csr" -subj "/CN=127.0.0.1" >/dev/null 2>&1
printf 'subjectAltName=IP:127.0.0.1\nextendedKeyUsage=serverAuth\n' > "$tmp/tls/ext.cnf"
openssl x509 -req -in "$tmp/tls/srv.csr" -CA "$tmp/tls/ca.pem" \
	-CAkey "$tmp/tls/ca.key" -CAcreateserial -out "$tmp/tls/srv.pem" \
	-days 2 -extfile "$tmp/tls/ext.cnf" >/dev/null 2>&1
# Do not clobber a CA installed by the listener test harness.
if [ -f "$root/lib/certs/limbo-test-ca.der" ]; then
	cp "$root/lib/certs/limbo-test-ca.der" "$tmp/ca.saved"
fi
openssl x509 -in "$tmp/tls/ca.pem" -outform DER \
	-out "$root/lib/certs/limbo-test-ca.der"

cat > "$tmp/tls/config" <<EOF
[server]
hosts = 127.0.0.1:$tls_port
ssl = True
certificate = $tmp/tls/srv.pem
key = $tmp/tls/srv.key

[auth]
type = htpasswd
htpasswd_filename = $tmp/users
htpasswd_encryption = bcrypt

[rights]
type = owner_only

[storage]
type = multifilesystem
filesystem_folder = $tmp/tlsdata

[logging]
level = warning
EOF
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH=/home/scott/Repo/radicale \
	"$repo/.venv/bin/python" -m radicale --config "$tmp/tls/config" \
	> "$tmp/tls/radicale.log" 2>&1 &
tls_pid=$!
ready=0
n=0
while [ "$n" -lt 100 ]; do
	if curl -skf -u "$user:$pass" -o /dev/null \
		-X PROPFIND -H 'Depth: 0' -H 'Content-Type: application/xml' \
		--data '<D:propfind xmlns:D="DAV:"><D:prop><D:resourcetype/></D:prop></D:propfind>' \
		"https://127.0.0.1:$tls_port/"; then
		ready=1
		break
	fi
	n=$((n + 1))
	sleep 0.1
done
if [ "$ready" -ne 1 ]; then
	echo "caldav_test: TLS Radicale did not start" >&2
	tail -n 20 "$tmp/tls/radicale.log" >&2 || true
	exit 1
fi
code=$(curl -sk -u "$user:$pass" -o /dev/null -w '%{http_code}' \
	-X MKCALENDAR -H 'Content-Type: application/xml' \
	--data '<C:mkcalendar xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav"/>' \
	"https://127.0.0.1:$tls_port/$user/tls/")
case $code in
201|405) ;;
*)
	echo "caldav_test: TLS MKCALENDAR returned $code" >&2
	exit 1
	;;
esac
tseed=$(printf 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:tl1\r\nDTSTAMP:20260101T000000Z\r\nDTSTART:20260115T090000Z\r\nDTEND:20260115T100000Z\r\nSUMMARY:TLS\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n')
code=$(printf '%s' "$tseed" | curl -sk -u "$user:$pass" -o /dev/null -w '%{http_code}' \
	-X PUT -H 'Content-Type: text/calendar; charset=utf-8' --data-binary @- \
	"https://127.0.0.1:$tls_port/$user/tls/tl1.ics")
case $code in
201|204) ;;
*)
	echo "caldav_test: TLS seed PUT returned $code" >&2
	exit 1
	;;
esac

# Radicale has no Digest backend; local challenge fixtures test the
# client's Digest paths (MD5/auth, SHA-256/auth, SHA-256/auth-int).
digest_port=${CALDAV_DIGEST_PORT:-52329}
digest_sha_port=${CALDAV_DIGEST_SHA_PORT:-52330}
digest_ai_port=${CALDAV_DIGEST_AI_PORT:-52331}
python3 "$repo/tools/digest_caldav.py" "$digest_port" "$user" "$pass" md5 \
	> "$tmp/digest.log" 2>&1 &
digest_pid=$!
python3 "$repo/tools/digest_caldav.py" "$digest_sha_port" "$user" "$pass" sha256 \
	> "$tmp/digest-sha.log" 2>&1 &
digest_sha_pid=$!
python3 "$repo/tools/digest_caldav.py" "$digest_ai_port" "$user" "$pass" authint \
	> "$tmp/digest-authint.log" 2>&1 &
digest_ai_pid=$!
ready=0
n=0
while [ "$n" -lt 50 ]; do
	if curl -s -o /dev/null "http://127.0.0.1:$digest_port/" &&
	   curl -s -o /dev/null "http://127.0.0.1:$digest_sha_port/" &&
	   curl -s -o /dev/null "http://127.0.0.1:$digest_ai_port/"; then
		ready=1
		break
	fi
	n=$((n + 1))
	sleep 0.1
done
if [ "$ready" -ne 1 ]; then
	echo "caldav_test: digest fixtures did not start" >&2
	tail -n 20 "$tmp/digest.log" >&2 || true
	exit 1
fi

mkdir -p "$root/tmp/opencode" "$root/dis/lib" "$root/t"
cat > "$root/tmp/opencode/caldav.conf" <<EOF
url=http://127.0.0.1:$port/$user/cal/
sync_url=http://127.0.0.1:$port/$user/sync/
user=$user
pass=$pass
tls_url=https://127.0.0.1:$tls_port/$user/tls/
digest_url=http://127.0.0.1:$digest_port/$user/cal/
digest_sha_url=http://127.0.0.1:$digest_sha_port/$user/cal/
digest_ai_url=http://127.0.0.1:$digest_ai_port/$user/cal/
digest_user=$user
digest_pass=$pass
user2=bob
pass2=$pass
EOF
cat > "$root/tmp/opencode/sync.links" <<EOF
rad sync http://127.0.0.1:$port/$user/sync/ $user $pass
fact sync http://127.0.0.1:$port/$user/sync/
EOF

cp "$repo/module/caldev.m" "$repo/module/caldav.m" "$repo/module/calsync.m" "$repo/module/styxauth.m" "$root/module/"

"$ref/limbo" -I "$ref/module" -I "$repo/module" -o "$root/dis/lib/caldev.dis" \
	"$repo/appl/lib/caldev.b"
"$ref/limbo" -I "$ref/module" -I "$repo/module" -o "$root/dis/lib/styxauth.dis" \
	"$repo/appl/lib/styxauth.b"
"$ref/limbo" -I "$ref/module" -I "$repo/module" -o "$root/dis/lib/caldav.dis" \
	"$repo/appl/lib/caldav.b"
"$ref/limbo" -I "$ref/module" -I "$repo/module" -o "$root/dis/lib/calsync.dis" \
	"$repo/appl/lib/calsync.b"
"$ref/limbo" -I "$ref/module" -I "$repo/module" -o "$root/dis/caldev.dis" \
	"$repo/appl/cmd/caldev.b"
"$ref/limbo" -I "$ref/module" -I "$repo/module" -o "$root/t/caldav_test.dis" \
	"$repo/t/caldav_test.b"
"$ref/limbo" -I "$ref/module" -I "$repo/module" -o "$root/t/caldevsync_test.dis" \
	"$repo/t/caldevsync_test.b"
"$ref/limbo" -I "$ref/module" -I "$repo/module" -o "$root/t/calsync_test.dis" \
	"$repo/t/calsync_test.b"

log=$tmp/tests.log
set +e
"$root/emu" -r "$root" /dis/sh.dis -c '/dis/limbtest.dis /t/caldav_test.dis /t/calsync_test.dis /t/caldevsync_test.dis' \
	> "$log" 2>&1
status=$?
set -e
tail -n 40 "$log"
exit $status
