#!/bin/sh
# Two-emu 9P/federation test: both-side writes, reload ETags, one lock
# winner, conflict with both bodies.  Loopback only; one A per run.

set -e

repo=/home/scott/Repo/limbo-caldav
base=$repo/build/twoemu-$PPID-$$
work=$repo/.scratch/twoemu-$PPID-$$
limbo=$repo/.ref/infernode-bin/limbo
mods="-I $repo/.ref/infernode-bin/module -I $repo/module"
port=

mkdir -p "$work" "$base" "$repo/build/root/dis/lib"

# A port with no TCP socket at all (LISTEN or established), not just no
# listener: 46000 was held by an established host connection.
for p in $(seq 46000 46200); do
	if ! ss -tan 2>/dev/null | grep -q ":$p "; then
		port=$p
		break
	fi
done
[ -n "$port" ] || { echo "twoemu: no free loopback port" >&2; exit 1; }
echo "$port" > "$work/port"

$limbo $mods -o "$repo/build/root/dis/lib/caldev9p.dis" \
	"$repo/appl/lib/caldev9p.b"
$limbo $mods -o "$repo/build/root/dis/caldev.dis" "$repo/appl/cmd/caldev.b"
$limbo $mods -o "$repo/build/root/dis/c9p_client.dis" \
	"$repo/tools/c9p_client.b"
$limbo $mods -o "$repo/build/root/dis/seed_store.dis" \
	"$repo/tools/seed_store.b"
$limbo $mods -o "$repo/build/root/dis/lockwrite.dis" \
	"$repo/tools/lockwrite.b"
$limbo $mods -o "$repo/build/root/dis/storeput.dis" \
	"$repo/tools/storeput.b"
$limbo $mods -o "$repo/build/root/dis/syncshow.dis" \
	"$repo/tools/syncshow.b"
$limbo $mods -o "$repo/build/root/dis/c9p_auth.dis" \
	"$repo/tools/c9p_auth.b"

for r in a b; do
	cp -a "$repo/.ref/infernode-bin" "$base/root-$r"
	chmod -R u+w "$base/root-$r"
	cp -a "$repo/build/root/dis/lib/." "$base/root-$r/dis/lib/"
	cp "$repo/build/root/dis/caldev.dis" "$base/root-$r/dis/caldev.dis"
	cp "$repo/build/root/dis/c9p_client.dis" "$base/root-$r/dis/c9p_client.dis"
	cp "$repo/build/root/dis/seed_store.dis" "$base/root-$r/dis/seed_store.dis"
	cp "$repo/build/root/dis/lockwrite.dis" "$base/root-$r/dis/lockwrite.dis"
	cp "$repo/build/root/dis/storeput.dis" "$base/root-$r/dis/storeput.dis"
	cp "$repo/build/root/dis/syncshow.dis" "$base/root-$r/dis/syncshow.dis"
	cp "$repo/build/root/dis/c9p_auth.dis" "$base/root-$r/dis/c9p_auth.dis"
	cp -a "$repo/build/root/module/." "$base/root-$r/module/"
	cp "$repo/build/root/lib/tzdata" "$base/root-$r/lib/tzdata"
	mkdir -p "$base/root-$r/store"
done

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
cat > "$work/a2.ics" <<'EOF'
BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//limbo-caldav//EN
BEGIN:VEVENT
UID:a
DTSTAMP:20260101T000000Z
DTSTART:20260115T090000Z
DTEND:20260115T100000Z
SUMMARY:From A v2
END:VEVENT
END:VCALENDAR
EOF
cp "$work/a.ics" "$base/root-a/tmp/a.ics"
cp "$work/a2.ics" "$base/root-a/tmp/a2.ics"

killpid()
{
	f=$work/$1.pid
	[ -f "$f" ] || return 0
	pid=$(cat "$f")
	if [ -r "/proc/$pid/cmdline" ] &&
	   grep -aqF "$base/root-$1" "/proc/$pid/cmdline"; then
		kill "$pid" 2>/dev/null || true
		wait "$pid" 2>/dev/null || true
	fi
	rm -f "$f"
}

cleanup()
{
	killpid a
	killpid b
	n=0
	while ss -tan 2>/dev/null | grep -q ":$port "; do
		sleep 0.1
		n=$((n + 1))
		[ "$n" -gt 50 ] && break
	done
}
trap cleanup EXIT INT TERM

"$base/root-a/emu" -r "$base/root-a" /dis/sh.dis -c \
	"/dis/caldev.dis -r /store -l tcp!127.0.0.1!$port -A & \
	 sleep 3; cat /mnt/cal/status > /tmp/a-status; \
	 cat /store/config > /tmp/a-config; \
	 cp /tmp/a.ics /mnt/cal/calendars/local/cal/a.ics; \
	 cat /mnt/cal/calendars/local/cal/a.etag > /tmp/a-base; \
	 sleep 8; ls /mnt/cal/calendars/local/cal > /tmp/a-list; \
	 cat /mnt/cal/calendars/local/cal/a.etag > /tmp/a-etag; \
	 cat /mnt/cal/calendars/local/cal/b.etag > /tmp/b-etag; \
	 cat /mnt/cal/calendars/local/cal/b.ics > /tmp/a-read-b; \
	 sleep 14; ls /mnt/cal/calendars/local/cal > /tmp/lock-list; \
	 /dis/lockwrite.dis -s /store -m /mnt/cal -c cal -u a \
		-b /tmp/a2.ics -e /tmp/a-base -n two; sleep 2" \
	> "$work/a.log" 2>&1 &
apid=$!
echo "$apid" > "$work/a.pid"

# Wait for A's listener on the chosen port before B dials.
n=0
while [ "$n" -lt 50 ]; do
	ss -ltn 2>/dev/null | grep -q ":$port " && break
	sleep 0.2
	n=$((n + 1))
done
if ! ss -ltn 2>/dev/null | grep -q ":$port "; then
	echo "twoemu: A listener did not come up on $port" >&2
	cat "$work/a.log" >&2
	cat "$base/root-a/tmp/a-status" >&2 2>/dev/null || true
	cat "$base/root-a/tmp/a-config" >&2 2>/dev/null || true
	exit 1
fi

sleep 8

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
	echo "twoemu: B did not write b" >&2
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
"$base/root-b/emu" -r "$base/root-b" /dis/c9p_client.dis etag \
	"tcp!127.0.0.1!$port" /mnt/caldev cal a > "$work/etag-b-a.log" 2>&1
"$base/root-b/emu" -r "$base/root-b" /dis/c9p_client.dis etag \
	"tcp!127.0.0.1!$port" /mnt/caldev cal b > "$work/etag-b-b.log" 2>&1

sleep 9
grep -q 'a.ics' "$base/root-a/tmp/a-list" &&
	grep -q 'b.ics' "$base/root-a/tmp/a-list" || {
	echo "twoemu: A's local listing is missing an object" >&2
	cat "$base/root-a/tmp/a-list" >&2
	exit 1
}
grep -q 'From B' "$base/root-a/tmp/a-read-b" || {
	echo "twoemu: A could not read B's object" >&2
	cat "$base/root-a/tmp/a-read-b" >&2
	exit 1
}
head -1 "$base/root-a/tmp/a-etag" > "$work/a-etag.one"
grep '^"' "$work/etag-b-a.log" | head -1 > "$work/b-etag-a.one"
head -1 "$base/root-a/tmp/b-etag" > "$work/a-etag-b.one"
grep '^"' "$work/etag-b-b.log" | head -1 > "$work/b-etag-b.one"
cmp -s "$work/a-etag.one" "$work/b-etag-a.one" || {
	echo "twoemu: a.etag differs after reload" >&2
	exit 1
}
cmp -s "$work/a-etag-b.one" "$work/b-etag-b.one" || {
	echo "twoemu: b.etag differs after reload" >&2
	exit 1
}
aseq=$(grep '^put cal a ' "$base/root-a/store/index.log" | tail -1 |
	awk '{print $4}')
bseq=$(grep '^put cal b ' "$base/root-a/store/index.log" | tail -1 |
	awk '{print $4}')
if [ -z "$aseq" ] || [ -z "$bseq" ] || [ "$bseq" -le "$aseq" ]; then
	echo "twoemu: seq did not increase ($aseq, $bseq)" >&2
	exit 1
fi
find "$base/root-a/store/objects/cal/b" -name '*.ics' | grep -q . || {
	echo "twoemu: A's store has no B object" >&2
	exit 1
}
echo "twoemu: PASS phase 1 (both sides read/write, seq $aseq < $bseq, etags match)"

# Phase 2: B holds the lock from a live process and writes a new a.
"$base/root-b/emu" -r "$base/root-b" /dis/c9p_client.dis lock \
	"tcp!127.0.0.1!$port" /mnt/caldev cal a > "$work/lock-b.log" 2>&1 &
bpid=$!
echo "$bpid" > "$work/b.pid"
n=0
while [ "$n" -lt 50 ]; do
	grep -q 'lock ok' "$work/lock-b.log" && break
	sleep 0.1
	n=$((n + 1))
done
grep -q 'lock ok' "$work/lock-b.log" || {
	echo "twoemu: B could not take the lock" >&2
	cat "$work/lock-b.log" >&2
	exit 1
}
"$base/root-b/emu" -r "$base/root-b" /dis/c9p_client.dis write \
	"tcp!127.0.0.1!$port" /mnt/caldev cal a 'From B v2' \
	> "$work/write-a2.log" 2>&1
grep -q 'c9p write ok' "$work/write-a2.log" || {
	echo "twoemu: B could not write a's new version" >&2
	cat "$work/write-a2.log" >&2
	exit 1
}

sleep 16
grep -q 'a.lock' "$base/root-a/tmp/lock-list" || {
	echo "twoemu: A's listing did not show the held lock" >&2
	cat "$base/root-a/tmp/lock-list" >&2
	exit 1
}
grep -q 'lockprobe present' "$work/a.log" || {
	echo "twoemu: A's lock probe did not see the lock" >&2
	cat "$work/a.log" >&2
	exit 1
}
grep -q 'lost conflict' "$work/a.log" || {
	echo "twoemu: A did not report the conflict" >&2
	cat "$work/a.log" >&2
	exit 1
}
conf=$base/root-a/store/federation/conflict/two
[ -f "$conf/a.local.ics" ] && [ -f "$conf/a.remote.ics" ] || {
	echo "twoemu: conflict files missing" >&2
	exit 1
}
grep -q 'From A v2' "$conf/a.local.ics" || {
	echo "twoemu: local conflict body missing" >&2
	exit 1
}
grep -q 'From B v2' "$conf/a.remote.ics" || {
	echo "twoemu: remote conflict body missing" >&2
	exit 1
}
[ "$(find "$base/root-a/store/locks/cal" -name a | wc -l)" -eq 1 ] || {
	echo "twoemu: expected exactly one a.lock" >&2
	exit 1
}
aputs=$(grep -c '^put cal a ' "$base/root-a/store/index.log")
[ "$aputs" -eq 3 ] || {
	echo "twoemu: expected three a puts (seed, A, B), got $aputs" >&2
	exit 1
}
lseq=$(grep '^put cal a ' "$base/root-a/store/index.log" | tail -1 |
	awk '{print $4}')
grep -q 'From B v2' "$base/root-a/store/objects/cal/a/$lseq.ics" || {
	echo "twoemu: the live object is not B's body" >&2
	exit 1
}
echo "twoemu: PASS phase 2 (lock visible, conflict has both bodies, live is B, $aputs puts)"

# Phase 3: calsrv PUT on A concurrent with B's 9P write; both commits,
# then one sync token reaches both.
"$base/root-a/emu" -r "$base/root-a" /dis/syncshow.dis -r /store \
	> "$work/sync0.log" 2>&1
tok=$(sed -n 's/.*<D:sync-token>\([^<]*\)<.*/\1/p' "$work/sync0.log" |
	tail -1)
[ -n "$tok" ] || { echo "twoemu: no initial sync token" >&2; exit 1; }

"$base/root-a/emu" -r "$base/root-a" /dis/storeput.dis -r /store \
	-u c -s 'From HTTP' > "$work/storeput.log" 2>&1 &
cpid=$!
echo "$cpid" > "$work/c.pid"
"$base/root-b/emu" -r "$base/root-b" /dis/c9p_client.dis write \
	"tcp!127.0.0.1!$port" /mnt/caldev cal d 'From B 9P' \
	> "$work/write-d.log" 2>&1
wait "$cpid"
rm -f "$work/c.pid"
grep -q 'storeput 201\|storeput 204' "$work/storeput.log" || {
	echo "twoemu: calsrv PUT failed" >&2
	cat "$work/storeput.log" >&2
	exit 1
}
grep -q 'c9p write ok' "$work/write-d.log" || {
	echo "twoemu: B 9P write d failed" >&2
	cat "$work/write-d.log" >&2
	exit 1
}
grep -q '^put cal c ' "$base/root-a/store/index.log" &&
	grep -q '^put cal d ' "$base/root-a/store/index.log" || {
	echo "twoemu: both phase-3 commits are not in the log" >&2
	cat "$base/root-a/store/index.log" >&2
	exit 1
}
"$base/root-a/emu" -r "$base/root-a" /dis/syncshow.dis -r /store -t "$tok" \
	> "$work/sync1.log" 2>&1
grep -q 'c.ics' "$work/sync1.log" && grep -q 'd.ics' "$work/sync1.log" || {
	echo "twoemu: sync token did not reach both changes" >&2
	cat "$work/sync1.log" >&2
	exit 1
}
echo "twoemu: PASS phase 3 (HTTP+9P commits, sync reaches c and d)"

# Phase 4: authenticated export.  Create a signer key in A's scratch
# root, grant its owner "test" on the collection, export without -A, and
# mount from B with caldev9p auth=1.
killpid a
authport=
for p in $(seq 46201 46400); do
	if ! ss -tan 2>/dev/null | grep -q ":$p "; then
		authport=$p
		break
	fi
done
[ -n "$authport" ] || { echo "twoemu: no free auth port" >&2; exit 1; }
"$base/root-a/emu" -r "$base/root-a" /dis/auth/createsignerkey.dis \
	-f /store/testkey test > "$work/key.log" 2>&1
[ -f "$base/root-a/store/testkey" ] || {
	echo "twoemu: signer key was not made" >&2
	cat "$work/key.log" >&2
	exit 1
}
cp "$base/root-a/store/testkey" "$base/root-b/store-testkey"
printf 'test cal rw\n' > "$base/root-a/store/acl"
"$base/root-a/emu" -r "$base/root-a" /dis/sh.dis -c \
	"/dis/caldev.dis -r /store -l tcp!127.0.0.1!$authport \
	 -k /store/testkey & sleep 10" > "$work/auth-a.log" 2>&1 &
apid=$!
echo "$apid" > "$work/a.pid"
n=0
while [ "$n" -lt 50 ]; do
	ss -ltn 2>/dev/null | grep -q ":$authport " && break
	sleep 0.2
	n=$((n + 1))
done
if ! ss -ltn 2>/dev/null | grep -q ":$authport "; then
	echo "twoemu: auth listener did not come up" >&2
	cat "$work/auth-a.log" >&2
	exit 1
fi
sleep 2

"$base/root-b/emu" -r "$base/root-b" /dis/c9p_auth.dis read \
	"tcp!127.0.0.1!$authport" /mnt/authcal /store-testkey a \
	> "$work/auth-read.log" 2>&1
grep -q 'UID:a' "$work/auth-read.log" || {
	echo "twoemu: authenticated read failed" >&2
	cat "$work/auth-read.log" >&2
	exit 1
}
"$base/root-b/emu" -r "$base/root-b" /dis/c9p_auth.dis write \
	"tcp!127.0.0.1!$authport" /mnt/authcal /store-testkey e \
	> "$work/auth-write.log" 2>&1
grep -q 'auth write ok' "$work/auth-write.log" || {
	echo "twoemu: authenticated write failed" >&2
	cat "$work/auth-write.log" >&2
	exit 1
}
[ -f "$base/root-a/store/objects/cal/e" ] ||
	find "$base/root-a/store/objects/cal/e" -name '*.ics' | grep -q . || {
	echo "twoemu: authenticated write not in A's store" >&2
	exit 1
}

# A different signer key must fail the mount.
"$base/root-b/emu" -r "$base/root-b" /dis/auth/createsignerkey.dis \
	-f /store-wrongkey wrong > "$work/wrongkey.log" 2>&1
"$base/root-b/emu" -r "$base/root-b" /dis/c9p_auth.dis read \
	"tcp!127.0.0.1!$authport" /mnt/wrongcal /store-wrongkey a \
	> "$work/auth-wrong.log" 2>&1
grep -q 'auth mount failed' "$work/auth-wrong.log" || {
	echo "twoemu: wrong key did not fail the mount" >&2
	cat "$work/auth-wrong.log" >&2
	exit 1
}
echo "twoemu: PASS phase 4 (authenticated id test, auth read/write, wrong key refused)"

# Phase 5: B imports A's collection through a caldev 9p link, both sides
# edit, and the link syncs via ctl sync.
mkdir -p "$base/root-b/storeb/collections"
cp -a "$base/root-a/store/collections/cal" "$base/root-b/storeb/collections/"
printf 'fed cal 9p!tcp!127.0.0.1!%s\n' "$authport" > "$base/root-b/links"
"$base/root-b/emu" -r "$base/root-b" /dis/sh.dis -c \
	"/dis/caldev.dis -r /storeb -m /mnt/calb -f /links \
	 -k /store-testkey & sleep 3; \
	 echo 'sync fed' > /mnt/calb/ctl; sleep 8; \
	 echo 'sync fed' > /mnt/calb/ctl; sleep 20" \
	> "$work/b-feded.log" 2>&1 &
bpid=$!
echo "$bpid" > "$work/b.pid"

sleep 6
"$base/root-b/emu" -r "$base/root-b" /dis/c9p_auth.dis write \
	"tcp!127.0.0.1!$authport" /mnt/authf /store-testkey f \
	> "$work/fed-a-f.log" 2>&1
"$base/root-b/emu" -r "$base/root-b" /dis/c9p_auth.dis write \
	"tcp!127.0.0.1!$authport" /mnt/authc /store-testkey c \
	> "$work/fed-a-c.log" 2>&1
"$base/root-b/emu" -r "$base/root-b" /dis/storeput.dis -r /storeb \
	-u g -s 'From B g' > "$work/fed-b-g.log" 2>&1
"$base/root-b/emu" -r "$base/root-b" /dis/storeput.dis -r /storeb \
	-u c -s 'From B c' -e > "$work/fed-b-c.log" 2>&1

sleep 10
# A must have B's g; B must have A's f; the c conflict keeps A's c.
for u in f g; do
	for r in a b; do
		root=$base/root-$r/store
		[ "$r" = b ] && root=$base/root-b/storeb
		find "$root/objects/cal/$u" -name '*.ics' | grep -q . || {
			echo "twoemu: federation missing $u on $r" >&2
			exit 1
		}
	done
done
grep -q 'From auth B' "$base/root-b/storeb/objects/cal/c/"*.ics || {
	echo "twoemu: B did not take A c" >&2
	exit 1
}
[ -n "$(find "$base/root-b/storeb/federation/conflict/fed" -name '*.ics' 2>/dev/null)" ] || {
	echo "twoemu: no B conflict for c" >&2
	exit 1
}
echo "twoemu: PASS phase 5 (9p link import, both-side edits converge, c conflict kept)"


# Phase 6: deterministic outbox.  Stop A and B completely, make B's
# edits, run ctl sync (dial fails); calsync stages the pending pushes in
# the outbox.  Restart A, sync again, and replay each push exactly once.
killpid b
killpid a
n=0
while ss -ltn 2>/dev/null | grep -q ":$authport "; do
	sleep 0.1
	n=$((n + 1))
	[ "$n" -gt 50 ] && break
done
[ "$n" -lt 50 ] || { echo "twoemu: A listener did not close" >&2; exit 1; }

# Live body of an object: the highest sequence revision in its dir.
livebody()
{
	d="$1/objects/cal/$2"
	last=$(ls "$d" 2>/dev/null | grep '\.ics$' | sort -n | tail -1)
	[ -n "$last" ] && sha1sum "$d/$last" | awk '{print $1}'
}

statef=$base/root-b/storeb/federation/fed/state
cur0=$(sed -n 's/^cursor //p' "$statef" 2>/dev/null)
[ -n "$cur0" ] || { echo "twoemu: no B cursor before phase 6" >&2; exit 1; }
c0=$(livebody "$base/root-b/storeb" c)
live0=$(cd "$base/root-b/storeb/objects/cal" && ls -d */ 2>/dev/null | tr -d / | sort | tr '\n' ' ')
for n in 0 1 2 3 4 5 6 7 8 9; do
	"$base/root-b/emu" -r "$base/root-b" /dis/storeput.dis -r /storeb \
		-u "q$n" -s "Pending $n" > "$work/q$n.log" 2>&1
done
outdir=$base/root-b/storeb/federation/outbox/fed
rm -rf "$outdir"

"$base/root-b/emu" -r "$base/root-b" /dis/sh.dis -c \
	"/dis/caldev.dis -r /storeb -m /mnt/calb5 -f /links \
	 -k /store-testkey & sleep 3; \
	 echo 'sync fed' > /mnt/calb5/ctl; sleep 60" \
	> "$work/b-down.log" 2>&1 &
bpid=$!
echo "$bpid" > "$work/b.pid"
n=0
while [ -z "$(find "$outdir" -name '*.op' 2>/dev/null)" ]; do
	sleep 0.2
	n=$((n + 1))
	[ "$n" -gt 150 ] && break
done
killpid b
[ -n "$(find "$outdir" -name '*.op' 2>/dev/null)" ] || {
	echo "twoemu: no outbox while A was down" >&2
	cat "$work/b-down.log" >&2
	exit 1
}
outcount=0
for f in "$outdir"/*.op; do
	[ -f "$f" ] || continue
	outcount=$((outcount + 1))
	head -1 "$f" | grep -q '^put q[0-9] ' || {
		echo "twoemu: bad outbox header in $f" >&2
		cat "$f" >&2
		exit 1
	}
	grep -q 'SUMMARY:Pending ' "$f" || {
		echo "twoemu: no body in outbox record $f" >&2
		exit 1
	}
done
[ "$outcount" -eq 10 ] || {
	echo "twoemu: $outcount outbox records (want 10)" >&2
	exit 1
}
for n in 0 1 2 3 4 5 6 7 8 9; do
	c=$(grep -l "^put q$n " "$outdir"/*.op | wc -l)
	[ "$c" -eq 1 ] || {
		echo "twoemu: q$n has $c outbox records (want one)" >&2
		exit 1
	}
done
cur1=$(sed -n 's/^cursor //p' "$statef" 2>/dev/null)
[ "$cur0" = "$cur1" ] || {
	echo "twoemu: cursor moved while A was down ($cur0 -> $cur1)" >&2
	exit 1
}
c1=$(livebody "$base/root-b/storeb" c)
[ "$c0" = "$c1" ] || {
	echo "twoemu: B changed a published object while A was down" >&2
	exit 1
}
live1=$(cd "$base/root-b/storeb/objects/cal" && ls -d */ 2>/dev/null | tr -d / | sort | tr '\n' ' ')
for n in 0 1 2 3 4 5 6 7 8 9; do
	find "$base/root-b/storeb/objects/cal/q$n" -name '*.ics' | grep -q . || {
		echo "twoemu: B lost local q$n" >&2
		exit 1
	}
	case "$live1" in
	*"q$n "*) ;;
	*) echo "twoemu: B live set lacks q$n" >&2; exit 1;;
	esac
done
echo "twoemu: phase 6 outbox staged ($outcount records, cursor $cur0, B live: $live0|$live1)" \
	> "$work/phase6-stage.log"

"$base/root-a/emu" -r "$base/root-a" /dis/sh.dis -c \
	"/dis/caldev.dis -r /store -l tcp!127.0.0.1!$authport \
	 -k /store/testkey & sleep 10" > "$work/auth-a3.log" 2>&1 &
apid=$!
echo "$apid" > "$work/a.pid"
n=0
while [ "$n" -lt 50 ]; do
	ss -ltn 2>/dev/null | grep -q ":$authport " && break
	sleep 0.2
	n=$((n + 1))
done
[ "$n" -lt 50 ] || { echo "twoemu: A did not restart" >&2; exit 1; }

logf=$base/root-b/storeb/federation/fed/log
log0=$(wc -l < "$logf" 2>/dev/null || echo 0)
"$base/root-b/emu" -r "$base/root-b" /dis/sh.dis -c \
	"/dis/caldev.dis -r /storeb -m /mnt/calb6 -f /links \
	 -k /store-testkey & sleep 3; \
	 echo 'sync fed' > /mnt/calb6/ctl; sleep 60" \
	> "$work/b-up.log" 2>&1 &
bpid=$!
echo "$bpid" > "$work/b.pid"
n=0
while [ "$(wc -l < "$logf" 2>/dev/null || echo 0)" -le "$log0" ]; do
	sleep 0.2
	n=$((n + 1))
	[ "$n" -gt 200 ] && break
done
killpid b
[ -z "$(find "$outdir" -name '*.op' 2>/dev/null)" ] || {
	echo "twoemu: outbox not drained" >&2
	find "$outdir" -name '*.op' >&2
	cat "$work/b-up.log" >&2
	exit 1
}
[ "$authport" -gt 0 ] || exit 1
for n in 0 1 2 3 4 5 6 7 8 9; do
	find "$base/root-a/store/objects/cal/q$n" -name '*.ics' | grep -q . || {
		echo "twoemu: replay missing q$n on A" >&2
		exit 1
	}
	c=$(grep -c "^put cal q$n " "$base/root-a/store/index.log")
	[ "$c" -eq 1 ] || {
		echo "twoemu: q$n has $c puts on A (want one)" >&2
		exit 1
	}
done
# Same live UIDs, bodies and ETags on both sides.
b_uid=$(cd "$base/root-b/storeb/objects/cal" && ls -d */ 2>/dev/null | tr -d / | sort | tr '\n' ' ')
a_uid=$(cd "$base/root-a/store/objects/cal" && ls -d */ 2>/dev/null | tr -d / | sort | tr '\n' ' ')
[ "$a_uid" = "$b_uid" ] || {
	echo "twoemu: live UID sets differ: A [$a_uid] B [$b_uid]" >&2
	exit 1
}
for u in $a_uid; do
	a=$(livebody "$base/root-a/store" "$u")
	b=$(livebody "$base/root-b/storeb" "$u")
	[ "$a" = "$b" ] || {
		echo "twoemu: body for $u differs after replay" >&2
		exit 1
	}
	aet=$(grep "^put cal $u " "$base/root-a/store/index.log" | tail -1 | awk '{print $6}')
	bet=$(grep "^put cal $u " "$base/root-b/storeb/index.log" | tail -1 | awk '{print $6}')
	[ -n "$aet" ] && [ "$aet" = "$bet" ] || {
		echo "twoemu: etag for $u differs after replay ($aet vs $bet)" >&2
		exit 1
	}
done
echo "twoemu: PASS phase 6 (A down, $outcount outbox records, cursor unchanged, replay once, both sides converged)"
