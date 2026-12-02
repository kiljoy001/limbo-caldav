#!/bin/sh
# Two-emu no-auth 9P smoke.  A exports with caldev -l ... -A; B mounts
# with caldev9p (auth=0) and reads A's object, writes its own, and lists
# both.  Loopback only.  The conflict and HTTP-race phases are separate.

set -e

repo=/home/scott/Repo/limbo-caldav
base=$repo/build/twoemu-$PPID-$$
port=45641
work=$repo/.scratch/twoemu-$PPID-$$
limbo=$repo/.ref/infernode-bin/limbo
mods="-I $repo/.ref/infernode-bin/module -I $repo/module"

mkdir -p "$work" "$base"
mkdir -p "$repo/build/root/dis/lib"

# Build the command, client, seed and the new client module.
$limbo $mods -o "$repo/build/root/dis/lib/caldev9p.dis" \
	"$repo/appl/lib/caldev9p.b"
$limbo $mods -o "$repo/build/root/dis/caldev.dis" "$repo/appl/cmd/caldev.b"
$limbo $mods -o "$repo/build/root/dis/c9p_client.dis" \
	"$repo/tools/c9p_client.b"
$limbo $mods -o "$repo/build/root/dis/seed_store.dis" \
	"$repo/tools/seed_store.b"

if ss -ltn 2>/dev/null | grep -q ":$port "; then
	echo "twoemu: port $port is in use" >&2
	exit 1
fi

# Two roots from the reference distribution, then our binaries/modules.
for r in a b; do
	cp -a "$repo/.ref/infernode-bin" "$base/root-$r"
	chmod -R u+w "$base/root-$r"
	cp -a "$repo/build/root/dis/lib/." "$base/root-$r/dis/lib/"
	cp "$repo/build/root/dis/caldev.dis" "$base/root-$r/dis/caldev.dis"
	cp "$repo/build/root/dis/c9p_client.dis" "$base/root-$r/dis/c9p_client.dis"
	cp "$repo/build/root/dis/seed_store.dis" "$base/root-$r/dis/seed_store.dis"
	cp -a "$repo/build/root/module/." "$base/root-$r/module/"
	cp "$repo/build/root/lib/tzdata" "$base/root-$r/lib/tzdata"
	mkdir -p "$base/root-$r/store"
done

# Seed A's store and the object A will write locally.
"$base/root-a/emu" -r "$base/root-a" /dis/seed_store.dis /store \
	> "$work/seed.log" 2>&1
cat > "$work/a.ics" <<'EOF'
BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//limbo-caldav//EN
BEGIN:VEVENT
UID:a
DTSTAMP:20260101T000000Z
DTSTART:20260115T090000Z
DTEND:20260115T100000Z
SUMMARY:From A
END:VEVENT
END:VCALENDAR
EOF
cp "$work/a.ics" "$base/root-a/tmp/a.ics"

cleanup()
{
	if [ -n "${apid:-}" ]; then
		kill "$apid" 2>/dev/null || true
		wait "$apid" 2>/dev/null || true
	fi
}
trap cleanup EXIT INT TERM

# A: export on loopback, then write its local object through the mount.
"$base/root-a/emu" -r "$base/root-a" /dis/sh.dis -c \
	"/dis/caldev.dis -r /store -l tcp!127.0.0.1!$port -A & \
	 sleep 3; cp /tmp/a.ics /mnt/cal/calendars/local/cal/a.ics; sleep 20" \
	> "$work/a.log" 2>&1 &
apid=$!

sleep 4

"$base/root-b/emu" -r "$base/root-b" /dis/c9p_client.dis read \
	"tcp!127.0.0.1!$port" /mnt/caldev cal a > "$work/read-a.log" 2>&1
grep -q 'SUMMARY:From A' "$work/read-a.log" || {
	echo "twoemu: B did not read A's object" >&2
	cat "$work/read-a.log" >&2
	exit 1
}
"$base/root-b/emu" -r "$base/root-b" /dis/c9p_client.dis write \
	"tcp!127.0.0.1!$port" /mnt/caldev cal b 'From B' \
	> "$work/write-b.log" 2>&1
grep -q 'c9p write ok' "$work/write-b.log" || {
	echo "twoemu: B did not write" >&2
	cat "$work/write-b.log" >&2
	exit 1
}
"$base/root-b/emu" -r "$base/root-b" /dis/c9p_client.dis list \
	"tcp!127.0.0.1!$port" /mnt/caldev cal > "$work/list-b.log" 2>&1
grep -q 'a.ics' "$work/list-b.log" && grep -q 'b.ics' "$work/list-b.log" || {
	echo "twoemu: B's listing is missing an object" >&2
	cat "$work/list-b.log" >&2
	exit 1
}

# A must see B's object on disk as well.
if ! find "$base/root-a/store/objects/cal/b" -name '*.ics' | grep -q .; then
	echo "twoemu: A's store has no B object" >&2
	exit 1
fi

echo "twoemu: PASS (A read/write, B mount/read/write/list)"
