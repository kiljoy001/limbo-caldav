#!/bin/sh
# Loopback-only Radicale oracle harness.  Starts our plain Calsrv.Front
# holder in emu and Radicale from .ref/radicale, sends the corpus, and
# writes t/oracle-diffs.md.  Radicale is an oracle only: this script and
# its output are not installed or used at run time.

set -e

repo=/home/scott/Repo/limbo-caldav
root=$repo/build/root
stamp=$$
work=$repo/.scratch/oracle-$stamp
ours_port=52441
rad_port=52442
user=ann
pass=secret

mkdir -p "$work"
mkdir -p "$root/tmp"

cleanup()
{
	if [ -n "${hpid:-}" ]; then
		kill "$hpid" 2>/dev/null || true
		wait "$hpid" 2>/dev/null || true
	fi
	if [ -n "${rpid:-}" ]; then
		kill "$rpid" 2>/dev/null || true
		wait "$rpid" 2>/dev/null || true
	fi
}
trap cleanup EXIT INT TERM

# Our plain front holder (same Calsrv.Front and httpd.serve, no TLS).
"$repo/.ref/infernode-bin/limbo" -I "$repo/.ref/infernode-bin/module" \
	-I "$repo/module" -o "$root/dis/oracle_server.dis" \
	"$repo/tools/oracle_server.b"
"$root/emu" -r "$root" /dis/oracle_server.dis \
	-a "tcp!127.0.0.1!$ours_port" -r "/tmp/oracle-$stamp" \
	> "$work/ours.log" 2>&1 &
hpid=$!

# Radicale with a loopback-only htpasswd and a temporary store.
hash=$("$repo/.venv/bin/python" -c \
	'import bcrypt; print(bcrypt.hashpw(b"secret", bcrypt.gensalt()).decode())')
printf '%s:%s\nbob:%s\n' "$user" "$hash" "$hash" > "$work/users"
cat > "$work/radicale.conf" <<EOF
[server]
hosts = 127.0.0.1:$rad_port
max_connections = 8

[auth]
type = htpasswd
htpasswd_filename = $work/users
htpasswd_encryption = bcrypt

[rights]
type = owner_only

[storage]
type = multifilesystem
filesystem_folder = $work/data

[logging]
level = warning
EOF
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$repo/.ref/radicale" \
	"$repo/.venv/bin/python" -m radicale --config "$work/radicale.conf" \
	> "$work/radicale.log" 2>&1 &
rpid=$!

# Ready checks.
n=0
while [ "$n" -lt 100 ]; do
	if curl -sf -u "$user:$pass" -o /dev/null -X PROPFIND \
		-H 'Depth: 0' -H 'Content-Type: application/xml' \
		--data '<D:propfind xmlns:D="DAV:"><D:prop><D:resourcetype/></D:prop></D:propfind>' \
		"http://127.0.0.1:$ours_port/calendars/$user/cal/"; then
		break
	fi
	n=$((n + 1))
	sleep 0.1
done
if [ "$n" -ge 100 ]; then
	echo "oracle: calsrv holder did not start" >&2
	tail -n 20 "$work/ours.log" >&2 || true
	exit 1
fi

n=0
while [ "$n" -lt 100 ]; do
	if curl -sf -u "$user:$pass" -o /dev/null -X PROPFIND \
		-H 'Depth: 0' -H 'Content-Type: application/xml' \
		--data '<D:propfind xmlns:D="DAV:"><D:prop><D:resourcetype/></D:prop></D:propfind>' \
		"http://127.0.0.1:$rad_port/"; then
		break
	fi
	n=$((n + 1))
	sleep 0.1
done
if [ "$n" -ge 100 ]; then
	echo "oracle: Radicale did not start" >&2
	tail -n 20 "$work/radicale.log" >&2 || true
	exit 1
fi

# Radicale needs the collection before the corpus; calsrv has it seeded.
code=$(curl -s -u "$user:$pass" -o /dev/null -w '%{http_code}' \
	-X MKCALENDAR -H 'Content-Type: application/xml' \
	--data '<C:mkcalendar xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav"><D:set><D:prop><D:displayname>cal</D:displayname></D:prop></D:set></C:mkcalendar>' \
	"http://127.0.0.1:$rad_port/$user/cal/")
case $code in
201|405) ;;
*) echo "oracle: Radicale MKCALENDAR $code" >&2; exit 1 ;;
esac

"$repo/.venv/bin/python" "$repo/tools/oracle_diff.py" \
	--ours-port "$ours_port" --radicale-port "$rad_port" \
	--user "$user" --pass "$pass" > "$repo/t/oracle-diffs.md"

echo "oracle: wrote t/oracle-diffs.md"
