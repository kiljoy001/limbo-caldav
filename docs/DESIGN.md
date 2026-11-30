# limbo-caldav: design

Status: design for review. There is no code yet.

This supersedes the language and Harvey-kernel choices of
`harvey-dtb-pdma/doc/drivers/caldev-design.md` (read here from
`.ref/caldev-design.md`).  Its tree, sync loop and test matrix carry
over.  On Inferno a 9P server is still a user process, but because
that is how 9P is served, not because of Harvey's kernel-device rules.
This is Limbo/Dis on any Inferno.

The one sentence version: **RFC 5545 first, CalDAV second, a 9P tree
that Wada's tile already knows how to read, and no network I/O in the
process that serves the tree.**

---

## 1. What carries over, and what is superseded

### Carries over

- **Protocol order** (`.ref/caldev-design.md:11-31`): iCalendar
  correctness is the product; CalDAV is transport.  The first
  milestone serves the tile files from a directory of `.ics` objects
  with no network at all.
- **Identity is the UID, not the date** (`.ref/caldev-design.md:139-141`).
  A moved event must not look like a delete plus a create.
- **Derived views are discardable** (`.ref/caldev-design.md:129-137`):
  expansion is ours, not the server's, so the device works offline and
  does not depend on server-specific `expand` behaviour.
- **Sync loop, credentials, error/offline policy** (`.ref/caldev-design.md:143-196`):
  `getctag` dirty check, RFC 6578 `sync-collection` when a token
  exists, `calendar-query` + `calendar-multiget` otherwise, `PUT` and
  `DELETE` with `If-Match`, a `412` reported and never silently
  merged, a failed sync that never damages the published tree.
- **Test matrix** (`.ref/caldev-design.md:198-230`): recurrence edge
  cases, DST, floating vs UTC, unknown-property round trip, Radicale
  on loopback, offline replay, interrupted sync.

### Superseded

| C design | Here |
|---|---|
| `caldev` is C on Harvey libc | Limbo modules and Dis bytecode, no C |
| a user process because the kernel is for devices | a user process because that is how a 9P server is written in Inferno |
| "No TLS in the VM" (`:64-67`) | infernode ships a Limbo TLS 1.2/1.3 stack (`module/tls.m`, `appl/lib/crypt/tls.b`) and an HTTP client (`module/webclient.m`, `appl/lib/webclient.b`) |
| the Dis VM is one thread, so no network in the daemon | still true enough to matter: network work is a separate program (`calsync`), and the 9P server never blocks on it |
| tests under QEMU on arm64 Harvey | tests under `emu` on this machine, later on `disvm` |
| Recurrence engine in C | the same engine in Limbo, with `big` epoch seconds |

The C design's objection that "a blocking syscall blocks the only VM"
is still the reason for the process split in §3.  It is not a reason
for C: the blocking code lives in a program whose only job is to
block, and the server is a different program.

---

## 2. The compatibility contract: Wada's tile files

The real current layout is written by
`harvey/util/fleet/calendar-sync.py` (read here from
`.ref/calendar-sync.py`).  It writes, relative to the fleet directory:

```
calendar/index          schema=calendar; per-day blocks
calendar/<date>         day details
calendar.status         one line
```

`calendar-sync.py:108-137` is the authority.  The exact shapes:

### 2.1 `calendar/index`

Built at `calendar-sync.py:110-120` and written at `:132-134`.

```
schema=calendar

date=2026-11-29
title=Sat 29
status=free

date=2026-11-30
title=Sun 30
status=2 events

```

- The first line is exactly `schema=calendar`, followed by one blank
  line.
- One block per day in the window, in date order, including days with
  no events.  A block is `date=`, `title=`, `status=`, then a blank
  line.
- `status=` is `free`, `1 event`, or `<n> events`
  (`calendar-sync.py:113-114`).
- `title=` is Python `strftime("%a %d")`: English three-letter weekday,
  space, zero-padded day (`calendar-sync.py:117`).
- The final file is `"\n".join(idx).rstrip() + "\n"`
  (`calendar-sync.py:132-133`): exactly one trailing newline, no
  trailing blank line.
- The window is `today - 365 days` through `today + 365 days`
  (`calendar-sync.py:26-27`, `:96-100`).  Days outside it are skipped.

### 2.2 `calendar/<date>`

Written at `calendar-sync.py:121-130`.

```
09:00  Dentist  (Main St)
13:30  School pickup
```

- One line per occurrence: `HH:MM`, **two spaces**, summary, and
  `  (location)` if a location is present (`:122-126`).
- An all-day occurrence uses the literal clock string `All day`
  (`:80-82`, `:122`).
- An empty day is exactly `No events.\n` (`:127`).
- The file ends with a newline when non-empty (`:127`).
- Times and dates are in the configured local zone
  (`calendar-sync.py:28-35`, `:74-79`).
- Occurrences are sorted by `(date, clock, summary, location)` and
  deduplicated on `(date, clock, summary)` (`:83-92`).  One
  consequence to preserve: the strings sort bytewise, so `"09:00"`
  sorts before `"All day"`; timed events appear before all-day events
  within a day.

### 2.3 `calendar.status`

Written at `calendar-sync.py:135-137`:

```
1 year · 364 events
```

- Exactly one line, trailing newline.
- `·` is U+00B7, UTF-8 `c2 b7`, not a hyphen or a bullet.
- `N` is the number of occurrence rows inside the window, after
  dedup (`calendar-sync.py:101-106`).

### 2.4 What must not change

- The names `calendar/index`, `calendar/<date>`, `calendar.status`.
- The formats above, down to two spaces, the blank line between index
  blocks, the one trailing newline, and `No events.`.
- The contents of the `calendar/` directory: only `index` and date
  files.  Raw objects, sync state and generated views go elsewhere.
  A client that lists `calendar/` must not see `objects/` or
  `day/` there.

`calendar-sync.py` also skips cancelled events
(`calendar-sync.py:70-71`) and substitutes `(untitled)` for an empty
summary (`:72`).  We keep both behaviours in the Wada views.

Two choices worth stating:

- A multi-day event appears on its **start date only** in
  `calendar/<date>`, matching the old script's one row per occurrence
  start.  The machine-readable `day/<date>` view includes every day
  the event overlaps (§4.4).  This keeps the tile output identical to
  the old script for the same occurrence set; showing a trip on day
  two would change lines the tile has never seen.
- `calendar.status` stays a pure event count.  Sync state and
  "offline" are in `/status` and `/sync/log` (§4.6, §11), not
  appended to the tile subtitle.  Whether to append is open question 1.

---

## 3. Architecture

### 3.1 Two programs, one store

```
caldev      the 9P server: parses objects, expands recurrences, serves
            the tree, accepts edits.  No network.  Never blocks on a
            remote server.
calsync     a one-shot CalDAV client: reads/writes the same store,
            talks HTTP/TLS, exits.  Started by `localcron`, by hand, or
            by the `ctl sync` request.
```

Both are Limbo programs sharing `module/caldev.m` for the store and
view API.  They are separate `.dis` files and separate Inferno
processes.

### 3.2 Why the server does no network I/O

A blocking `read` on a slow TLS connection blocks the Dis VM it runs
in.  If that VM is also answering 9P reads, the wall calendar freezes.
The C design says this at `.ref/caldev-design.md:56-63`; it is still
the operative constraint.

- `caldev` does local file reads, parsing and expansion only.  Its
  slowest operation is a recurrence expansion, which is bounded
  (§6.1) and cached.
- `calsync` may block for as long as it likes.  It stages downloads
  in `sync/tmp/` and commits at the end (§11).
- `ctl sync` cannot fork/exec from Limbo (`module/sys.m:127-163` has
  no fork/exec; the shell runs commands in the same VM), so it writes
  `sync/request` and returns.  A `localcron` entry runs `calsync`
  every minute, or a human runs it.  This is open question 3.

On an Inferno whose emu has host threads, the split still costs
nothing and keeps the server's latency independent of the network.
On a single-threaded `disvm`, it is the only way to keep the tree
responsive while a sync runs.

### 3.3 Namespace and mounting

`caldev` follows the `llmsrv` pattern (`appl/cmd/llmsrv.b:335-356`):

1. `sys->pipe(fds)`;
2. `Styxserver.new(fds[0], Navigator.new(navops), big Qroot)`;
3. `sys->mount(fds[1], nil, mountpt, Sys->MREPL|Sys->MCREATE, nil)`.

It calls `pctl(Sys->FORKFD|Sys->NEWPGRP, nil)`, not `FORKNS`,
following `llmsrv`.  With the default shared mount table the mount is
visible to the caller; a caller that wants an isolated namespace
starts `caldev` after `FORKNS`.  `-m /mnt/cal` is the default.  To
publish beyond that namespace, run `export /mnt/cal` or use the `#s`
pattern from `appl/cmd/9win.b:290-317`; the first build does not need
it.

The store lives outside the served tree.  Default
`/usr/<user>/calendar` (created 0700), overridden with `-r`.  The
served tree is generated in memory from the store; only `objects/`,
`tasks/objects/`, `outbox/`, `conflict/`, `rejected/`, `config` and
`sync/` are backed by files.

---

## 4. The served tree

### 4.1 Layout

```
/mnt/cal/
	ctl                     read: status; write: commands (see 4.7)
	status                  one line: ok/offline, counts, last sync
	config                  read-only libtab view of the config
	calendar/
		index           Wada tile page (exact format, 2.1)
		YYYY-MM-DD      Wada day view (exact format, 2.2)
	calendar.status         Wada tile subtitle (exact format, 2.3)
	objects/
		<uid>.ics       raw VEVENT resource, exactly as received
	tasks/
		index           libtab, schema=tasks
		YYYY-MM-DD      human task view
		objects/
			<uid>.ics   raw VTODO resource
	day/<YYYY-MM-DD>        JSON: instances overlapping that local day
	range/<from>-<to>       JSON: instances overlapping [from, to)
	sync/
		state           scalar sync state (libtab)
		log             last N runs, newest first
		journal         in-progress replace records (recovery only)
		request         write anything to queue a sync
		lock            OEXCL lock file
		tmp/            staging area for an in-progress sync
		collections/<name>/state
		collections/<name>/ctag
		collections/<name>/token
		etags/<name>/<uid>       one object's href, ETag and hash
		conflicts/<uid>          base ETag of an unresolved 412
		objects.rev     bumped after a committed object batch
	outbox/
		<uid>.ics   content to PUT (or the deleted body)
		<uid>.meta  action, base ETag, collection
	conflict/
		<uid>.local.ics
		<uid>.server.ics
	rejected/
		<uid>.ics
		<uid>.why
```

`objects/` is at the root, not under `calendar/`, for the reason in
§2.4.  `tasks/objects/` is new, so its shape is ours.

In the tree, `<uid>` is a filename-safe encoding of the raw UID:
bytes outside `[A-Za-z0-9@._-]` and `%` itself become `%XX`; a
leading `.` is `%2E`.  The UID is arbitrary text and may contain `/`,
spaces or non-ASCII.  If the encoded name exceeds `Sys->NAMEMAX` (256,
`module/sys.m:80`), the filename is the lowercase SHA-256 of the UID
plus `.u`, and the real UID is read from the object body.  The mapping
is always recoverable from the body, never from the name alone.

`etag` values are stored raw, including quotes.  A weak ETag
(`W/"..."`) is recorded but cannot be used in `If-Match` (RFC 7232
requires strong comparison); see §9.5.

### 4.2 `calendar/index`, `calendar/<date>`, `calendar.status`

Generated by `caldev` from the same instance set as `day/` and
`range/`, so the tablet's view and the app's view cannot disagree.
The Wada views apply the old script's dedup on
`(date, clock, summary)` after expansion, and `calendar.status`
counts the deduped rows; the JSON views keep every instance.  The
formatting rules are §2.1–§2.3.  Generation is in memory; the
files are not written to the backing store, so there is no
file-replacement race for them.

Only dates in the configured window (`window.past`,
`window.future`; defaults 365/365) have a `calendar/<date>` file.  A
read of `calendar/<date>` outside the window is `Enotfound`, except
that `calendar/index` always exists.  `day/<date>` and `range/` are
generated on demand within the expansion cap.  `-T YYYY-MM-DD` fixes
"today" for tests.

### 4.3 Raw objects

`objects/<uid>.ics` is the **exact bytes** the server returned for
that resource: the whole `VCALENDAR`, one UID, the master plus any
`RECURRENCE-ID` overrides.  Unknown properties (`X-*`, `ATTACH`,
`VALARM`, vendor properties) are never rewritten by a sync.  An edit
from a client is also stored as the client's bytes after validation.
This is what makes round-tripping trivial in the normal path; the
parser/serializer is for indexing, expansion and synthesized edits.

`tasks/objects/<uid>.ics` is the same for `VTODO`.

A resource with no UID or invalid syntax goes to `rejected/` with
`.why`, and the rest of the collection is untouched.  A resource with
more than one UID is accepted under the first UID and flagged
`multi-uid` in `sync/log`; edits to it are refused until it is split.

### 4.4 `day/` and `range/` (JSON)

Machine-readable views are JSON, not libtab, because summaries,
locations and UIDs may contain newlines, commas and `=`.  `day/<date>`
is one JSON object:

```json
{"schema":"instances","date":"2026-11-29","zone":"America/Los_Angeles",
 "instances":[
  {"uid":"...","recur":"","start":"2026-11-29T09:00:00-08:00",
   "end":"2026-11-29T10:00:00-08:00","allday":0,
   "summary":"Dentist","location":"Main St","status":"CONFIRMED",
   "days":1}
 ]}
```

`range/<from>-<to>` has `"from"`, `"to"` and the same `instances`
array; dates are inclusive, the range end is exclusive at local
midnight.  Instances that overlap the day/range are included,
including multi-day events and all-day events (whose `end` is the
exclusive next-day midnight).  Sorting is by `start`, then UID, then
`recur`.

`days` is the number of local days overlapped, computed from the
instance's local start/end, not from a 24-hour assumption.

The emitter is a small fixed-shape writer in `caldev.b` (the views
have a known schema, so a general writer is not needed); the verified
JSON module (`module/json.m`, `appl/lib/json.b`) parses and validates
the views in the tests, and is the parser for any future
`status.json`.

### 4.5 `tasks/`

`tasks/index` is libtab:

```
schema=tasks

uid=...
due=2026-12-01T17:00:00-08:00
status=NEEDS-ACTION
summary=Return the form
priority=5
```

`tasks/<date>` is a human view in the same style as
`calendar/<date>`: `HH:MM  summary  [STATUS]`, with `Due` when there
is no time.  `tasks/` is not read by Wada's calendar tile; it is for
the app and for `ctl`/scripts.

### 4.6 `sync/`, `outbox/`, `conflict/`, `rejected/`

- `sync/state` is libtab scalars, no nested structures:

```
schema=caldav-state
zone=America/Los_Angeles
collection=family
lastok=2026-11-29T09:12:00Z
lastattempt=2026-11-29T09:12:00Z
lasterr=
nexttry=0
```

- `sync/collections/<name>/state` holds the per-collection URL, ctag
  and sync token.  `sync/etags/<name>/<uid>` holds one object's href,
  ETag and body hash, percent-encoded so a token or href with
  spaces/quotes cannot break the file.
- `sync/log` keeps the last N runs, newest first, one line each:
  `2026-11-29T09:12:00Z ok pulled=12 pushed=1 conflicts=0`.
  A failed run is `... offline connect: ...`, `... auth ...`,
  `... parse <href>: <line>: <why>`.
- `sync/request` is a zero-length file; writing it queues a sync.
  `calsync` truncates it at the start of a run.
- `sync/lock` is created with `OEXCL`; `calsync` and `caldev` writes
  take it.  A stale lock (pid + timestamp, older than 10 minutes) is
  broken and logged.
- `outbox/<uid>.meta` is libtab: `action=put|delete`, `base=<etag>`,
  `collection=<name>`, `seq=<n>`.  `base=*` means a create
  (`If-None-Match: *`).
- `conflict/` holds both sides after a `412`; `ctl resolve` decides.
- `rejected/` holds the bytes and a one-line reason.

### 4.7 `ctl` and `config`

`ctl` read returns a short status block (the same facts as `status`,
plus collection names).  `ctl` write is line-oriented; the write
returns the byte count or a 9P error string.  Verbs:

```
sync [name]                       queue a sync (all collections or one)
sync-add name=family kind=event url=https://dav.example/family/ key=family
sync-rm name=family
reload                            re-read objects/ and rebuild views
resolve <uid> local|server        resolve a 412 conflict
rm <kind> <uid>                   same as a 9P Remove
timezone America/Los_Angeles      set the display zone
window 365 365                    past/future days for the tile view
debug on|off
```

Create and edit are file writes, not `ctl` verbs: the body is the
object, and a line protocol would have to carry it.  `ctl` covers the
operations that are not file-shaped: sync, config, resolve, reload,
and a convenience delete.

`config` is a libtab file in the store; `ctl` rewrites it
temp+`fwstat`+`wstat` (there is no rename-over-existing; §5.4) and
`caldev` reloads.  It contains URLs and factotum key *names*, never
passwords.  Mode 0600.

---

## 5. The write path

Edits from the device are whole-object writes, not field edits.  That
is deliberate: a field editor cannot preserve unknown properties, and
the raw object is the unit CalDAV PUTs.

### 5.1 Create

- Client creates `objects/<uid>.ics` (`OCREATE|OWRITE`, optional
  `OEXCL`) with a full `VCALENDAR`/`VEVENT`.
- `caldev` buffers the bytes per fid.  Writes must be sequential;
  an out-of-order offset is `Ebadarg`.  Cap: 1 MB per object, 16 MB
  per fid.
- On `Clunk`, validate: one `VCALENDAR`; one UID; the UID must equal
  the decoded filename; `DTSTART` present for `VEVENT`; no duplicate
  UID in the store.  On failure, the clunk returns the error and no
  file is created.
- On success, write `objects/.tmp.<pid>.<seq>`, `fwstat(fd,
  nulldir)` to flush (the "wstat changing nothing is a sync" idiom,
  `appl/cmd/brick.b:1028`), close, then rename with
  `sys->wstat(tmp, d.name = "<uid>.ics")` (`appl/cmd/mv.b:96-100`).
- Append `outbox/<uid>.meta` with `action=put`, `base=*` and delete
  the meta only after the server confirms.  A create is sent with
  `If-None-Match: *`.
- Bump `sync/objects.rev` last.

### 5.2 Edit

- Open the existing object `OWRITE|OTRUNC`, write the full new body,
  clunk.  Same validation; the UID must not change.
- Queue `action=put` with `base=<the ETag last seen for that object>`
  (or `base=weak`/`base=none` if the server gave none; §9.5).
- The old body is kept in `conflict/` only if a `412` happens, not
  before.

### 5.3 Delete

- 9P `Remove` on `objects/<uid>.ics`.
- Move the body to `outbox/<uid>.ics` and write
  `action=delete`, `base=<etag>`, then remove the live object and
  update the index.  If the DELETE fails with `412`, the body is
  still there to restore under `conflict/`.
- Deleting an object with a queued unsent create cancels the create
  instead of queueing a delete.

### 5.4 Commit, atomicity and locking

Inferno has no `Sys` call that renames over an existing target; `mv`
implements rename as `remove(target)` then
`wstat(source, name)` (`appl/cmd/mv.b:96-100`).  There is therefore a
window in which the target name does not exist.  We accept it and
make recovery explicit:

- Write a `replace <uid>` record to `sync/journal` before removing the
  target; clear it after the `wstat` succeeds.
- Readers (`caldev`) keep the last good in-memory object and only
  replace it after a successful parse.  A client that opens during
  the window gets `Enotfound`, which 9P clients already handle.
- On startup, any `.tmp.*` file is deleted; an object named in the
  journal but missing is re-fetched by the next sync.
- Writes and syncs serialize on `sync/lock`.  A write while a sync
  holds the lock waits (short) or returns `busy`; `caldev` does not
  block its server loop on the lock.

### 5.5 Conflicts (`412`)

`calsync` on `PUT` or `DELETE`:

1. `412 Precondition Failed` (or `409` for a missing parent):
   fetch the server's current body with `GET` (or a `calendar-multiget`
   of that href), store it as `conflict/<uid>.server.ics`;
2. store the local body as `conflict/<uid>.local.ics`;
3. leave `objects/<uid>.ics` at the local version, mark
   `sync/conflicts/<uid>` with the base ETag, append
   `conflict <uid>` to `sync/log`;
4. never merge silently.

`ctl resolve <uid> local` re-queues the local body with the fresh
ETag (an explicit overwrite); `ctl resolve <uid> server` replaces the
object with the server copy and drops the outbox entry.  Until
resolved, the object is readable and visible in the views, and
`status` says `1 conflict`.

A `412` on a create is treated the same way (the UID already exists
on the server under a different href, or a stale `If-None-Match`).

---

## 6. Modules and interfaces

Layout in the repository mirrors the Inferno tree so it can be
installed anywhere:

```
module/icalendar.m      appl/lib/icalendar.b
module/tz.m             appl/lib/tz.b
module/caldav.m         appl/lib/caldav.b
module/caldev.m         appl/lib/caldev.b
module/xmlutil.m        appl/lib/xmlutil.b
                        appl/cmd/caldev.b
                        appl/cmd/calsync.b
                        t/*_test.b
lib/tzdata              generated time-zone blob
```

Installed paths are `/dis/lib/*.dis`, `/dis/caldev.dis`,
`/dis/calsync.dis`, `/module/*.m`, `/lib/tzdata`.

### 6.1 `icalendar.m`

Parser, serializer, recurrence engine.  It knows nothing about HTTP
or 9P.  Epoch seconds are `big` throughout.

```limbo
Icalendar: module
{
	PATH: con "/dis/lib/icalendar.dis";

	Param: adt {
		name:	string;
		value:	string;		# unquoted, as written
	};
	Prop: adt {
		name:	string;		# upper case
		params:	list of ref Param;
		value:	string;		# unfolded, escape sequences kept
		raw:	string;		# the unfolded source line, or nil
		line:	int;		# source line, for diagnostics

		text:	fn(p: self ref Prop): string;	# unescape TEXT
		param:	fn(p: self ref Prop, name: string): string;
	};
	Comp: adt {
		name:	string;
		props:	list of ref Prop;
		kids:	list of ref Comp;

		get:	fn(c: self ref Comp, name: string): ref Prop;
		all:	fn(c: self ref Comp, name: string): list of ref Prop;
	};
	Cal: adt {
		root:	ref Comp;
	};

	DkDate, DkLocal, DkUtc, DkFloating: con iota;
	Stamp: adt {
		kind:	int;
		sec:	big;		# UTC seconds; DATE is midnight UTC
		y, mo, d:	int;	# as written
		h, mi, s:	int;
		tzid:	string;
	};

	Rrule: adt {
		freq:	int;
		interval:	int;
		count:	int;		# 0 if absent
		until:	ref Stamp;	# nil if absent
		wkst:	int;		# 0=MO ... 6=SU
		bysec, bymin, byhour:	array of int;
		byday:	array of (int, int);	# (ordinal, weekday); 0 = every
		bymday, byyday, byweekno, bymonth, bysetpos:	array of int;
	};

	Instance: adt {
		uid:	string;
		recur:	string;		# RECURRENCE-ID text, "" for the master
		start:	big;
		end:	big;		# exclusive
		allday:	int;
		summary:	string;
		location:	string;
		status:	string;
		tzid:	string;
	};

	parse:		fn(data: array of byte): (ref Cal, string);
	parsefile:	fn(path: string): (ref Cal, string);
	serialize:	fn(c: ref Cal): array of byte;
	parse_rrule:	fn(s: string): (ref Rrule, string);
	parse_stamp:	fn(p: ref Prop, zone: ref Tz->Zone): (ref Stamp, string);
	expand:		fn(cal: ref Cal, zone: ref Tz->Zone,
			   from, to: big, limit: int): (array of ref Instance, string);
}
```

Notes:

- `Prop.raw` is the unfolded logical line with its original casing,
  parameter quoting and escaped value.  The serializer emits `raw`
  when the property has not been edited, refolded at 75 octets, and
  rebuilds from name/params/value when it has.  An edit clears `raw`.
  That is how unknown properties and parameters survive.
- `parse` accepts CRLF and bare LF; `serialize` emits CRLF.  Folding
  never splits a UTF-8 sequence.
- Recurrence is per `VCALENDAR`, not per component, so overrides
  (`RECURRENCE-ID`) can be applied.  The engine expands in the
  frequency's local calendar, then maps each wall time to UTC through
  the zone.  It applies `BYSETPOS` after the other `BY*` rules and
  before the `DTSTART` filter (RFC 5545 §3.3.10 order), and bounds
  itself with `limit` (10,000 instances per object, 100,000 total per
  request); exceeding the limit is an error string, not a hang.
  `expand` resolves each component's `TZID` through `Tz->load`, using
  the `zone` argument only for floating times and as the final
  fallback; an embedded `VTIMEZONE` is converted to a `Tz->Zone`
  first.
- `UNTIL` is inclusive.  `UNTIL` is compared in UTC; if the value is
  local it is interpreted in the series zone with a warning.
  `COUNT` counts the generated set before `EXDATE` removes members,
  and `EXDATE`/`RDATE` are applied after the rule.
- `RDATE` accepts `PERIOD`; `DTEND` and `DURATION` are mutually
  exclusive (the second is a warning).

### 6.2 `tz.m`

Loads the shipped IANA blob, converts local wall time to UTC and back,
and hosts zones built from a `VTIMEZONE`.  It does **not** include
`icalendar.m` (no module cycle); `icalendar` converts a `VTIMEZONE`
component to `array of ref Tz->Transition` and calls `Tz->new`.

```limbo
Tz: module
{
	PATH: con "/dis/lib/tz.dis";

	Transition: adt {
		at:	big;		# UTC seconds
		off:	int;		# seconds east of UTC
		isdst:	int;
		abbr:	string;
	};
	Civil: adt {
		y, mo, d, h, mi, s, wday, yday:	int;
		off:	int;
		abbr:	string;
	};
	Zone: adt {
		name:	string;
		trans:	array of ref Transition;
		tail:	string;		# POSIX TZ tail, or nil

		local2utc: fn(z: self ref Zone, y, mo, d, h, mi, s: int,
			      fold: int): (big, string);
		utc2local: fn(z: self ref Zone, t: big): (ref Civil, string);
		offset:    fn(z: self ref Zone, t: big): int;
	};
	load:	fn(name: string): (ref Zone, string);
	new:	fn(name: string, trans: array of ref Transition,
		    tail: string): ref Zone;
	utc:	fn(): ref Zone;
	version: fn(): string;
	setpath: fn(path: string): string;	# default /lib/tzdata
}
```

`local2utc` takes `fold=0` for the first of two ambiguous instants,
`fold=1` for the second.  A nonexistent local time (spring forward) is
resolved with the offset **before** the gap, which is what Python's
`zoneinfo` does for `fold=0`: `02:30` on the gap day becomes the
instant that displays as `03:30`.  The instance's displayed local
label is the resolved one; the original `DTSTART` text is kept in the
object for round-trip.

### 6.3 `caldav.m`

The client.  It owns HTTP method construction, DAV XML, auth, tokens
and ETags.  It does not parse iCalendar; it returns bodies.

```limbo
Caldav: module
{
	PATH: con "/dis/lib/caldav.dis";

	Collection: adt {
		name:	string;
		url:	string;		# collection URL, trailing /
		key:	string;		# factotum tag
	};
	Cred: adt { user, pass: string; };
	Change: adt { href, etag: string; deleted: int; };
	Item: adt { href, etag: string; data: array of byte; };
	Info: adt { url, displayname, ctag, token: string; };

	Client: adt {
		col:	ref Collection;

		discover:	fn(c: self ref Client): (string, string);
		calendars:	fn(c: self ref Client): (array of ref Info, string);
		query:		fn(c: self ref Client, comp: string): (array of ref Change, string);
		multiget:	fn(c: self ref Client, hrefs: array of string): (array of ref Item, string);
		sync:		fn(c: self ref Client, token: string): (array of ref Change, string, string);
		get:		fn(c: self ref Client, href: string): (ref Item, string);
		put:		fn(c: self ref Client, href: string, data: array of byte,
				   ifmatch: string): (string, string);
		delete:		fn(c: self ref Client, href, ifmatch: string): string;
	};

	open:	fn(col: ref Collection, cred: ref Cred, ms: int): (ref Client, string);

	# error classes, not HTTP status codes
	Eok, Eoffline, Eauth, Econflict, Eparse, Eproto, Estorage: con iota;
	errclass: fn(err: string): int;
}
```

`query` sends `calendar-query` for `VEVENT` or `VTODO` with
`getetag` and no time range, returning hrefs and ETags.  `multiget`
batches bodies.  `sync` sends `sync-collection` with the token and
returns deletions as `Change.deleted = 1`.  `put`'s `ifmatch` is the
header value: `*` means `If-None-Match: *` for a create; any other
value is sent as `If-Match`.  `delete` always takes an `If-Match`
value.  Status codes are mapped to the error classes; the text keeps
the server's reason.

### 6.4 `caldev.m`

The store and view API shared by the server and `calsync`.  This is
not the 9P protocol; it is the file-level model the protocol serves.

```limbo
Caldev: module
{
	PATH: con "/dis/lib/caldev.dis";

	KEvent, KTask: con iota;

	Store: adt {
		root:	string;
	};

	open:	fn(root: string): (ref Store, string);
	reload:	fn(s: ref Store): string;
	rev:	fn(s: ref Store): big;
	objects:fn(s: ref Store, kind: int): array of string;
	read:	fn(s: ref Store, kind: int, uid: string): (array of byte, string);
	write:	fn(s: ref Store, kind: int, uid: string,
		   data: array of byte, create: int): string;
	remove:	fn(s: ref Store, kind: int, uid: string): string;

	index:	fn(s: ref Store): array of byte;		# calendar/index
	day:	fn(s: ref Store, date: string): array of byte;	# calendar/<date>
	status:	fn(s: ref Store): string;			# calendar.status
	dayjson:fn(s: ref Store, date: string): array of byte;	# day/<date>
	range:	fn(s: ref Store, from, to: string): array of byte;
	taskindex: fn(s: ref Store): array of byte;
}
```

The store maintains a parsed object index and a per-object expansion
cache.  `reload` re-reads changed files (by `mtime` and size, or all
if `sync/objects.rev` moved).  The view functions use the configured
zone and window.

`calsync` writes `sync/`, `outbox/`, `conflict/` and `rejected/`
directly (they are its files), and calls `Caldev.write`/`remove` for
`objects/` so validation and naming are shared.  It bumps
`sync/objects.rev` after a committed batch; `caldev` reloads on its
next access.

### 6.5 `xmlutil.m`

A small, strict, namespace-aware XML tree parser and writer for DAV
responses and requests.  It exists because the verified `Xml` module
is not sufficient (§7.2).

```limbo
Xmlutil: module
{
	PATH: con "/dis/lib/xmlutil.dis";

	Node: adt {
		ns:	string;		# namespace URI, "" for none
		name:	string;		# local name
		attrs:	list of (string, string);	# (ns|name, value)
		kids:	list of ref Node;
		text:	string;
	};

	parse:	fn(data: array of byte, maxdepth, maxnodes: int): (ref Node, string);
	find:	fn(n: ref Node, ns, name: string): ref Node;
	findall:fn(n: ref Node, ns, name: string): list of ref Node;
	textof:	fn(n: ref Node): string;
	esc:	fn(s: string): string;
	elem:	fn(ns, name: string,
		   attrs: list of (string, string),
		   kids: list of string): string;
	doc:	fn(root: string): string;
}
```

Limits: 8 MB input, depth 64, 100,000 nodes.  DOCTYPE with an
internal subset is rejected (no external entity expansion, no XXE).
Numeric character references are encoded to UTF-8, not to one byte.
Namespace prefixes are resolved from `xmlns`/`xmlns:p` with a stack;
an unbound prefix is an error.  The writer emits namespace
declarations at the root and escapes text and attributes.

### 6.6 Why no separate `http.m`

`webclient` already is the HTTP/HTTPS client: arbitrary method,
caller headers, body, redirects, deadlines, size caps
(`module/webclient.m:84-113`).  A second module would only wrap it.
`caldav` adds the DAV request bodies, auth, href resolution and
response parsing.  That is the right seam.

---

## 7. infernode facilities: verified, used, missing

Paths are the infernode tree's (`/home/scott/Repo/infernode-amd64/...`).
The read-only copies inspected for this design are
`.ref/module/...` and `.ref/appl/...`; installed modules were checked
in `.ref/infernode-bin/dis/...`.

### 7.1 Verified and used

| Facility | Interface | Implementation | Installed | Use |
|---|---|---|---|---|
| Styx protocol | `module/styx.m` | `appl/lib/styx.b` | `dis/lib/styx.dis` | Tmsg/Rmsg, `IOHDRSZ`, msize |
| Styx server | `module/styxservers.m:1-113` | `appl/lib/styxservers.b` | `dis/lib/styxservers.dis` | fids, Navigator, walk/stat/readdir, `canwrite`, `Enotfound`, `Eperm` |
| HTTP client | `module/webclient.m:84-113` | `appl/lib/webclient.b` | `dis/lib/webclient.dis` | `requestbounded` for PROPFIND/REPORT/PUT/DELETE; deadlines `:58-71`; `tlsdial` `:118-125` |
| TLS | `module/tls.m:165-196` | `appl/lib/crypt/tls.b` | `dis/lib/crypt/tls.dis` | TLS 1.2/1.3 client, certificate verification; roots `/lib/certs` (`appl/lib/crypt/x509.b:197-231`) |
| JSON | `module/json.m:1-50` | `appl/lib/json.b` | `dis/lib/json.dis` | parse/validate `day/` and `range/` in tests; `JValue.Int` is `big` (`:14`) |
| Factotum | `module/factotum.m:22-33` | `appl/lib/factotum.b:284-302` | `dis/lib/factotum.dis` | `getuserpasswd(keyspec)` returns user/password |
| Keyring | `module/keyring.m:176-198` | C builtin `$Keyring` | built in | MD5/SHA-256 for Digest and ETag fallback hashes |
| Base64 | `module/encoding.m:3-8` | `appl/lib/encoding/base64.b` | `dis/lib/encoding/base64.dis` | HTTP Basic |
| URL | `module/url.m:13-33` | `appl/lib/url.b` | `dis/lib/url.dis` | resolve hrefs against the collection URL |
| Bufio/String/Args | `module/bufio.m`, `module/string.m`, `module/arg.m` | lib | `dis/lib/...` | whole-file reads, splitting, command args |
| Sorting | `module/sort.m` | `appl/lib/sort.b` | `dis/lib/sort.dis` | instance ordering |
| Timers | `module/timers.m:1-17` | `appl/lib/timers.b` | `dis/lib/timers.dis` | retry scheduling in `calsync` (if it loops) |
| Tests | `module/testing.m:1-80` | `appl/lib/testing.b` | `dis/lib/testing.dis` | assertions, summary |
| Test runner | — | `appl/cmd/limbtest.b:200-260` | `dis/limbtest.dis` | discovers and runs `*_test.dis`, non-zero on failure |

### 7.2 Missing, and how each is filled

1. **iCalendar.**  No parser, recurrence engine or serializer anywhere
   in `module/` or `appl/` (searched for `VEVENT`, `iCalendar`,
   `RRULE`; only the `calendar9p` scaffold and an RFC 3339 mention).
   Fill: `icalendar.m`/`.b` (§6.1).

2. **CalDAV.**  `appl/cmd/calendar9p.b` is a scaffold: it creates
   accounts and a `/ctl`, but its own comments say the CalDAV wiring
   is a "next pass" (`:22-30`, `:594-680`), and it has no HTTP,
   factotum or XML code.  Fill: `caldav.m`/`.b` (§6.3).

3. **Time zones.**  There is no IANA tzdata and no zone parser.
   `daytime` reads `/env/timezone` or `/locale/timezone` and supports
   one standard offset, one DST offset and a fixed list of DST
   intervals (`appl/lib/daytime.b:216-262`); the emu root has no
   `/locale` at all.  Fill: ship `lib/tzdata` and `tz.m`/`.b` (§8).

4. **XML namespaces, tree, writer, XXE safety.**  `module/xml.m` is a
   pull parser with `Item.Tag`/`Text` and `Parser.next/up/down`
   (`:3-79`).  It has:
   - no namespace resolution — `Attribute` is just name/value
     (`module/xml.m:33-43`);
   - no writer — the interface has no output function;
   - no empty-element distinction — `Start` and `Empty` both become
     `Item.Tag` (`appl/lib/xml.b:140-160`), so `<D:collection/>` and
     `<D:collection>` are indistinguishable;
   - numeric character references decoded to one byte, truncating
     anything above U+00FF (`appl/lib/xml.b:592-601`).

   These are fatal for WebDAV (namespaces and empty properties are
   everywhere).  Fill: `xmlutil.m`/`.b` (§6.5), a strict tree parser
   with limits and a writer.  We do not use `Xml` for DAV.

5. **HTTP authentication.**  `webclient` sends exactly the headers it
   is given; there is no `Authorization` handling and no 401 retry
   (searched `appl/lib/webclient.b`).  Fill: `caldav` builds Basic and
   Digest headers from a factotum key and retries once (§10).

6. **No redirect control.**  `webclient` follows 301/302/303/307/308
   and changes to GET only for 303 or POST+301/302
   (`appl/lib/webclient.b:634-655`).  For DAV this is acceptable
   after discovery because we use canonical hrefs, but a redirected
   PUT could land elsewhere.  Fill: compare `Response.url` with the
   requested URL; log a warning and refuse to apply a redirected
   write.  (There is no "no redirect" flag to set.)

7. **No rename-over-existing.**  `Sys` has no call that renames over
   an existing target (`module/sys.m:127-163`); `mv` removes the
   target then `wstat`s the name (`appl/cmd/mv.b:96-100`).  Fill:
   temp+`fwstat`+`wstat` with a journal, and in-memory views (§5.4).
   No atomic-overwrite promise is made.

8. **No process spawn from Limbo.**  `Sys` has no fork/exec; `Sh.run`
   loads and runs in the same VM (`module/sh.m`).  Fill: `caldev` and
   `calsync` are separate programs started by the namespace owner or
   `localcron`; `ctl sync` queues a request (§3.2, open question 3).

9. **No time arithmetic in `daytime` for our range.**  `Daytime.Tm`
   uses `int` epoch seconds and `tm2epoch` returns `int`
   (`module/daytime.m:5-16`, `:45-52`), with the documented Y2038
   wrap (`module/rfc3339.m:34-40`).  Fill: civil-date math in `tz.m`
   with `big`; `daytime` is not used for calendar time.

10. **No tzdata build tool.**  Fill: `tools/mktzdata.py` (host-only,
    maintainer-only) and a checked-in `lib/tzdata` (§8).

---

## 8. Time zones

### 8.1 Source and compile

Source is an IANA `tzdata` release tarball (this machine has
**2026e**, `/usr/share/zoneinfo/tzdata.zi:1`).  The build is:

```
zic -b slim -d build/tzif <tzdata source files>
tools/mktzdata.py build/tzif lib/tzdata lib/tzdata.version
```

`zic` is run on the host at maintainer time, not at Inferno build
time and never at runtime.  `tools/mktzdata.py` reads the TZif v2/v3
blocks (64-bit transitions), keeps transitions from 1900 through the
last one, and appends the TZif POSIX tail string.  The output is
committed, so an ordinary `mk` needs neither Python nor `zic`.

### 8.2 On-disk form

One file, `/lib/tzdata`, big-endian, with an index and per-zone
blobs:

```
"TZDB"
version      16 bytes, NUL padded ("2026e")
nzones       uint32
indexoff     uint32

index at indexoff:
  nzones x { namelen u16, name bytes, off u32, len u32 }

zone blob:
  ntrans     uint32
  flags      uint32          # bit 0: POSIX tail present
  ntrans x { at int64, off int32, isdst u8, abbrlen u8, abbr }
  tail       int32 off, u8 isdst, u8 abbrlen, abbr,
             u16 tzlen, POSIX TZ string
```

`at` is UTC seconds, `off` is seconds east of UTC.  The first
transition is the zone's state at the start of its history.  The tail
covers dates after the last explicit transition:
`M3.2.0/2,M11.1.0/2` style rules, plus `J<n>` and `n` forms, are
evaluated by `tz.b`.

`tz.b` reads the index at first use (about 18 KB) and `pread`s a zone
blob on demand, caching 32 zones.  It never maps or loads the whole
file.

One file rather than 454 files under `/lib/tzdata/`: a 9P filesystem
with 454 small files is slow to walk, and a single `pread`-able blob
is simpler to install.

### 8.3 Update, size and verification

- Update: unpack the new IANA release, run the two commands above,
  update `lib/tzdata.version`, run `mk tzcheck`, commit both.
- Size: the host's 2026e TZif set is **454 files, 646,395 bytes
  (0.62 MiB)** excluding `right/` and `posix/` (measured with `find`
  on `/usr/share/zoneinfo`).  Our blob keeps the same transitions
  plus abbreviations, so budget **1–1.5 MB**; it is a checked-in data
  file, not a build artifact that must be regenerated.
- `mk tzcheck` verifies a fixed table: `America/New_York` at
  2026-01-15T12:00Z = -05:00 and 2026-07-15T12:00Z = -04:00; the
  2026-03-08 and 2026-11-01 transitions; `Australia/Sydney` on its
  April/October transitions; `Australia/Lord_Howe`'s 30-minute shift;
  `Europe/Berlin`; and a 2101 date that must use the POSIX tail.

### 8.4 `VTIMEZONE` first, shipped data second

For a `TZID`:

1. If the object contains a matching `VTIMEZONE`, build the zone from
   its `STANDARD`/`DAYLIGHT` observances (including their `RRULE`s).
   The object is authoritative (RFC 5545 §3.6.5).
2. Else load the same name from `/lib/tzdata` (strip a leading `/`).
3. Else use the configured display zone if the `TZID` is empty
   (floating time).
4. Else use UTC for computation, keep the `TZID` in the object, mark
   the instance `tz=unknown` in `day/` and log once per name.

Floating times are interpreted in the configured display zone for
views (a wall calendar has one observer), but are never rewritten in
the object.

### 8.5 DST policies (tested, not assumed)

- **Spring forward, nonexistent local time:** use the offset before
  the gap.  02:30 on the gap day resolves to the instant displayed as
  03:30.  The displayed local label is the resolved time.
- **Fall back, ambiguous local time:** `fold=0` (the first, DST
  occurrence) for a start; an end keeps the start's fold when it falls
  in the repeated hour, so a one-hour event does not become two.
- **All-day:** local date, not UTC midnight.  `DTEND` is exclusive.
- **Day boundaries:** computed with `local2utc(date, 00:00)` and the
  next date's 00:00; on zones that shift at midnight, the first valid
  instant is used.  A spring-forward day is 23 hours, a fall-back day
  25; `days` in the JSON view is computed from the actual instants.

---

## 9. Sync

### 9.1 Discovery

1. `PROPFIND` `Depth: 0` on the configured URL for
   `D:current-user-principal`; follow the href.
2. `PROPFIND` `Depth: 0` on the principal for
   `C:calendar-home-set`.
3. `PROPFIND` `Depth: 1` on the home for `D:resourcetype`,
   `D:displayname`, `C:supported-calendar-component-set`,
   `CS:getctag` and `D:sync-token`.

Namespace URIs: `DAV:`, `urn:ietf:params:xml:ns:caldav`,
`http://calendarserver.org/ns/`.  A collection that does not advertise
`VEVENT` (or `VTODO` for `tasks/`) is skipped with a log line.

### 9.2 Full pull

No token, or token invalid:

1. `REPORT calendar-query` with `Depth: 1`, `D:getetag`, and a
   `C:comp-filter` for `VCALENDAR`/`VEVENT` (or `VTODO`), **without**
   a `C:time-range`.  A time-range would drop masters whose `DTSTART`
   is outside the range but whose recurrences are inside, and servers
   disagree about that edge.
2. Compare href+ETag with the stored map.  Unchanged ETags skip the
   body; new/changed hrefs go to `calendar-multiget` in batches of 50
   hrefs or 4 MB.
3. Deletions in a full pull are hrefs in the stored map that the
   report did not return (the collection is the authority).

### 9.3 Incremental pull

With a token:

```
REPORT sync-collection  Depth: 1
  <D:sync-token>...</D:sync-token>
  <D:sync-level>1</D:sync-level>
  <D:prop><D:getetag/></D:prop>
```

- `D:response` with `D:status` `404` (or a `D:propstat` 404) is a
  delete.
- Other responses give href + ETag; bodies come from
  `calendar-multiget`.
- The new `D:sync-token` at the end of the multistatus replaces the
  stored one **only after** all bodies are staged and committed.
- A `403` with `<D:error><D:valid-sync-token/></D:error>` (Radicale
  does this, `radicale/app/report.py:388-391`) clears the token and
  falls back to §9.2.  The tree is not touched by the failed attempt.

### 9.4 ETag fallback

Every synced object records the ETag the server gave, plus the
SHA-256 of the stored bytes (`Keyring->sha256`).

- If a server returns ETags, they are the comparison key.
- If it returns none, the hash is the comparison key: a `calendar-query`
  lists hrefs, `calendar-multiget` fetches, and an unchanged hash
  skips the rewrite.
- If neither ETag nor a stable body hash is available (a server that
  rewrites `DTSTAMP` on every GET), every pull fetches every body;
  correctness is preserved, and `sync/log` says `no-etag`.
- A weak ETag cannot be sent in `If-Match` (RFC 7232).  If the only
  ETag is weak, pushes use `If-Match: *` (existence only) and log
  `weak-etag`; if `Last-Modified` is available it is used with
  `If-Unmodified-Since` instead.  This is a known, reported reduction
  in conflict detection, not a silent one.

### 9.5 Push and `If-Match`

- Create: `PUT` with `If-None-Match: *`.
- Edit: `PUT` with `If-Match: <base ETag>`.
- Delete: `DELETE` with `If-Match: <base ETag>`.
- `Content-Type: text/calendar; charset=utf-8`.
- The body is the exact bytes in `outbox/<uid>.ics`; no re-serialization.
- `201`/`204` on PUT: store the response `ETag` if present, else
  re-`GET` the href for the new ETag.  `200`/`204` on DELETE: remove
  the object and the state entry.
- `412` → §5.5.  `409` → conflict/missing parent.  `401` → §10.
  `403` without `valid-sync-token` → `auth`/`proto`, no retry storm.

### 9.6 Batching and limits

`webclient` caps a response at 64 MB (`module/webclient.m:9`) and
`requestbounded` takes its own `maxbody`.  We use 8 MB for a
multistatus and 2 MB for one `.ics`, and 50 hrefs per multiget.
A body over the cap is a `parse`/`storage` error for that href,
not a truncated object.

`requestpublic` resolves and dials only validated public IPv4
destinations (`module/webclient.m:86-89`), so the loopback tests use
`requestbounded(..., public=0, ...)`.  Production URLs use the same
call with `public=0`; the "public" mode is for fetching untrusted
links, not for a configured calendar server.

### 9.7 ctag and token state

`getctag` is a cheap dirty check.  If the ctag is unchanged and the
outbox is empty, the run is a no-op (logged as `unchanged`).  If the
server has no ctag, the sync token is the check; if neither, run the
report every time.  The ctag is never used to decide deletions; only
the report or a full query is.

### 9.8 Radicale specifics (the version in `.ref/radicale` is 3.9.2.dev)

- Token form is `http://radicale.org/ns/sync/<name>`
  (`radicale/storage/multifilesystem/sync.py:36,67`); treat it as
  opaque.
- Invalid/expired token: `403` + `valid-sync-token`
  (`radicale/app/report.py:388-391`).
- Token age is `storage.max_sync_token_age`, default 30 days
  (`radicale/config.py:596-599`); setting it to 0 forces a full sync.
- `auth type = none` is the default config
  (`radicale/config:223`), which is what the loopback tests use.

---

## 10. Credentials and TLS

- The account is a factotum key, never a file in the tree:

```
key proto=pass service=caldav tag=family server=dav.example user=scott !password=...
```

- `ctl` names the tag: `sync-add ... key=family`.  `caldav` asks:

```
Factotum->getuserpasswd("proto=pass service=caldav tag=family role=client")
```

  (`module/factotum.m:33`, `appl/lib/factotum.b:284-302`).  No
  password is read from `config`, `ctl`, `sync/state` or the log.
- **Basic** is the default over `https`: base64 of
  `user:password` (`Encoding`/`base64`, `module/encoding.m:3-8`).
- **Digest** is attempted when the server sends
  `WWW-Authenticate: Digest ...`: MD5 or SHA-256, `qop=auth`,
  `nc`/`cnonce` from `/dev/random`, retry once.  `auth-int`
  is refused with a clear error.  The request URI for the digest is
  the path+query exactly as sent (from `Url->ParsedUrl`).
- TLS verification is on by default: `tls.defaultconfig()` does not
  set `insecure` (`appl/lib/crypt/tls.b:198-213`), roots come from
  `/lib/certs` (122 DER roots in the emu root), CRLs from `/lib/crls`
  (`appl/lib/crypt/x509.b:197,231,292`).  A private CA is installed
  there; there is no per-request "insecure" escape through
  `webclient`.
- Plain `http://` is allowed only for loopback (`127.0.0.1`, `::1`,
  `localhost`) or when `config` says `insecure-auth=yes`.  Otherwise
  `caldav` refuses before sending credentials.  This is what keeps
  the Radicale test honest.
- Redirects do not carry credentials to another origin: `webclient`
  strips them (`appl/lib/webclient.b:643-645`).  `caldav` still logs
  a cross-origin redirect on a write and refuses to apply it (§7.2).

---

## 11. Offline behaviour and error reporting

- **Phase deadlines** in `calsync`: discovery 30 s, report 120 s,
  each body 60 s, whole run 10 min.  `webclient` gives an overall and
  a stall deadline (`module/webclient.m:58-71`); we pass a bounded
  request and treat a timeout as `offline`.
- **Staging:** all downloaded bodies go to `sync/tmp/<run>/` first.
  Nothing under `objects/` changes until the run has all bodies and
  has validated them.  Commit order: objects (temp+`fwstat`+`wstat`),
  then `sync/collections/.../state`, then `sync/objects.rev`.  A crash
  between steps leaves either old state + old objects, or new objects
  + old state, which the next run corrects; it never leaves half a
  collection.
- **A failed sync never touches `objects/` or the views.**  The
  published tree stays at the last good state.  This is what a wall
  calendar must do.
- **Log:** `sync/log` keeps the last 100 runs, newest first, with
  phase and counts: `ok`, `unchanged`, `offline connect`,
  `offline tls`, `auth`, `parse <href>: <line>`, `conflict <uid>`,
  `rejected <href>: <why>`, `storage`.
- **Status:** `/status` is one line:
  `ok · 2 collections · 412 events · last sync 3m ago` or
  `offline · last sync 2h ago · 1 conflict`.  `calendar.status` stays
  the exact tile count (§2.3).
- **Backoff:** `nexttry` in `sync/state`; `calsync` refuses to run
  before it.  Sequence 1m, 5m, 15m, 1h, capped.  A manual
  `ctl sync` clears it.
- **Rejected object:** stored under `rejected/` with the reason; the
  rest of the collection is indexed.  One bad event must not empty a
  family's calendar.
- **Offline edits:** queued in `outbox/` and replayed on the next
  successful connection with the stored base ETag.  A conflict is
  surfaced, never merged.

---

## 12. Test plan

Tests are Limbo programs built on `module/testing.m` and run by
`limbtest` (`appl/cmd/limbtest.b`).  Fixtures are `.ics` files and
expected outputs under `t/data/`.  No network except `127.0.0.1`.

### 12.1 RFC 5545 conformance (`t/ical_test.b`)

| Area | Cases |
|---|---|
| Frequency | `DAILY`, `WEEKLY`, `MONTHLY`, `YEARLY`; `INTERVAL` 1, 2, 13 |
| `BYDAY` | plain (`MO`), ordinal (`3TU`, `-1FR`), combined with `BYSETPOS` |
| `BYMONTHDAY` | positive, negative (`-1`), invalid-for-month (31 in Feb, -31) |
| `BYSETPOS` | `1`, `-1`, with `BYDAY` and `BYMONTH`; `BYSETPOS` applied before the `DTSTART` filter |
| Other `BY*` | `BYMONTH`, `BYYEARDAY` including 366, `BYWEEKNO`, `BYHOUR`/`BYMINUTE`/`BYSECOND` |
| `WKST` | weekly `INTERVAL=2` starting Sunday vs Monday; `BYWEEKNO` |
| `UNTIL`/`COUNT` | inclusive `UNTIL`; UTC `UNTIL` against a zoned `DTSTART`; `COUNT` with `EXDATE`; both present (accepted with a warning) |
| `RDATE`/`EXDATE` | duplicate `RDATE`, `PERIOD` `RDATE`, `EXDATE` on the first instance |
| Overrides | `RECURRENCE-ID` with a changed `DTSTART`/`SUMMARY`; `RANGE=THISANDFUTURE` (support stated; if unsupported, a named error) |
| Forms | all-day (`VALUE=DATE`), floating, UTC (`Z`), `TZID` for the same instant; `DURATION` vs `DTEND` |
| Shape | zero-length, overlapping, multi-day, all-day `DTEND` exclusive |
| Limits | a pathological rule hits the instance cap and returns an error, not a hang |

DST cases:

- `America/New_York`: 2026-03-08 02:30 (nonexistent), 2026-11-01
  01:30 (ambiguous, fold 0 and 1), a weekly series crossing both.
- `Europe/Berlin`: the March/October transitions.
- `Australia/Sydney`: southern-hemisphere transitions.
- `Australia/Lord_Howe`: the 30-minute DST shift.
- A `TZID` with a matching `VTIMEZONE` whose rules differ from the
  shipped zone: the `VTIMEZONE` wins.
- A `TZID` with no `VTIMEZONE` and no tzdata: UTC with a warning, the
  object still indexed.

### 12.2 Round trip (`t/roundtrip_test.b`)

- Parse → serialize → parse → serialize; the second serialization is
  byte-identical to the first (idempotence).
- Every fixture's unfolded logical lines survive, including `X-*`
  properties with parameters, `ATTACH;VALUE=URI`, `VALARM`,
  `VJOURNAL`, unknown components, parameter quoting with `,;:` and a
  quoted value containing a colon.
- Folding: a property longer than 75 octets folds at 75 with CRLF +
  space; a multi-byte UTF-8 character is not split; unfold → refold is
  stable.
- Escaping: `\\`, `\,`, `\;`, `\n` in `SUMMARY`/`LOCATION`/`DESCRIPTION`.
- Header: `VERSION`, `PRODID`, `CALSCALE`, `METHOD` preserved; property
  and component order preserved.
- Editing `SUMMARY` preserves every other byte of the object.
- `DTSTART;TZID=...`, `VALUE=DATE`, `Z` and floating forms keep their
  exact value text.
- A BOM and a bare-LF input are accepted and normalized on output.

### 12.3 CalDAV against Radicale (`t/caldav_test.b`)

Server, only on loopback:

```
PYTHONPATH=.ref/radicale .venv/bin/python -m radicale \
  --config t/radicale.conf \
  --server-hosts 127.0.0.1:5232 \
  --auth-type none \
  --storage-filesystem-folder build/radicale-data
```

(Verified on this machine: `radicale --version` prints
`3.9.2.dev0`; the venv has Radicale's dependencies, and the source
runs from `.ref/radicale`.  The venv does **not** contain the
`radicale` package itself, so `PYTHONPATH` is required.  See open
question 9.)

Cases, all against `http://127.0.0.1:5232/`:

- discovery: principal and `calendar-home-set`;
- create a collection (`MKCALENDAR`/`MKCOL`), list it, ctag present;
- initial sync into an empty store with 0, 1 and many objects;
- server-side add, move (same UID, new `DTSTART`) and delete; sync
  again; ETags and hrefs;
- incremental sync returns only the changed href; a `404` response
  deletes;
- token expiry: set `max_sync_token_age = 0` (or delete the
  collection's history), expect `403 valid-sync-token`, full-query
  fallback, tree unchanged by the failed attempt;
- a server without `sync-token` (unit stub) uses the ETag fallback;
- a server without ETags uses the hash fallback;
- `PUT` with `If-Match` succeeds; force a `412` by changing the server
  copy first; both bodies appear under `conflict/`; `ctl resolve`
  works both ways;
- `DELETE` with `If-Match` succeeds; a stale ETag gives `412` and
  leaves the object;
- Basic auth against a second Radicale with `auth type = htpasswd`
  and a factotum key; wrong password gives `auth`, no retry storm
  (optional, loopback only);
- a malformed object is `rejected/` and the others still sync;
- interrupt a sync (kill `calsync` after the report, before commit):
  `objects/` and the views are unchanged.

### 12.4 9P and the tile (`t/caldev_test.b`)

- Drive `Styxserver` over an in-process pipe with `module/styx.m`
  Tmsg/Rmsg: attach, walk, open, read, readdir, create, write, clunk,
  remove, stat.
- Read `calendar/index`, a `calendar/<date>`, and `calendar.status`
  and compare **byte for byte** with golden files produced by the
  rules in §2.  Fixtures include a free day, one event, several
  events, an all-day event, a cancelled event, a duplicate occurrence
  and an empty summary.
- `calendar/` readdir contains only `index` and date files.
- Write a new object, clunk, see it in the views and in `outbox/`;
  edit it; delete it; check the outbox meta.
- Partial/out-of-order writes are refused; an oversized object is
  refused.
- A write that fails validation returns an error on clunk and leaves
  no file.
- `day/<date>` includes a multi-day event on every overlapped day;
  `calendar/<date>` includes it on the start date only.
- `-T 2026-11-29` fixes today for the golden comparison.

### 12.5 How tests run under infernode emu on this machine

The emu binary and a complete root are in `.ref/infernode-bin`
(`emu`, `limbo`, `dis/`, `module/`, `lib/certs`).  The host root is
reachable inside emu as `#U*`; verified by binding it and listing the
repository.  Loopback HTTP from inside emu is verified (`webgrab`
against `python3 -m http.server --bind 127.0.0.1` returned
`HTTP/1.0 200 OK`).

Compile and run:

```
EMUROOT=$PWD/.ref/infernode-bin
$EMUROOT/limbo -I./module -o build/dis/lib/icalendar.dis appl/lib/icalendar.b
# ... all modules ...
$EMUROOT/emu -r $EMUROOT /dis/sh.dis -c "
  bind -a '#U*' /n
  bind -a /n$PWD/module /module
  bind -a /n$PWD/build/dis /dis
  cd /n$PWD
  /dis/limbtest.dis -c -v t
"
```

`limbtest` compiles each `t/*_test.b` with `-I /module`, loads the
`.dis`, and exits non-zero if any test fails
(`appl/cmd/limbtest.b:200-260`).  The build directory is bound after
the root's `/dis`, so our modules shadow nothing and the standard
ones remain visible.  `build/dis/lib` must be in the union first if a
name collides; use `bind -b` there.

For the CalDAV suite, the host wrapper starts Radicale, waits for
`127.0.0.1:5232`, runs the same emu command, and kills Radicale.
Inside Inferno the test takes a URL and uses `testing->skip` if the
server is not reachable.

### 12.6 Later on `disvm`

The same `.dis` files and the same test binaries.  Differences:

- install `/dis/lib/*.dis`, `/dis/*.dis`, `/module/*.m`,
  `/lib/tzdata` into the disvm root; no `#U*` binding;
- fixtures are installed under `/lib/testdata` (the test takes the
  data directory as an argument) or embedded;
- `limbtest` is started from the boot/rc script; its exit status
  gates the run;
- CalDAV needs `webclient`, `tls`, `factotum`, `keyring` and
  `/lib/certs` on that system.  If a target Inferno lacks them, the
  offline half of the suite still runs, and the CalDAV tests skip
  with a named reason.

The interfaces do not change between emu and disvm: epoch is `big`,
tzdata is a file, and the 9P protocol is the same.

---

## 13. Build layout (mkfile)

The repository is standalone but shaped like an Inferno sub-tree, so
the same sources can be dropped into `/appl/lib` and `/appl/cmd` or
built in place.

```
mkfile
mkconfig                 local defaults: ROOT, LIMBO, EMUROOT
module/*.m
appl/lib/*.b
appl/cmd/*.b
t/*_test.b
lib/tzdata
lib/tzdata.version
tools/mktzdata.py
```

`mkfile` outline:

```
ROOT=/                     # install target; "/" inside Inferno
LIMBO=limbo                # or $EMUROOT/limbo on the host
MOD=module
LIB=appl/lib
CMD=appl/cmd
OUT=build
DISLIB=$OUT/dis/lib
DISCMD=$OUT/dis

MODULES=icalendar tz caldav caldev xmlutil
CMDS=caldev calsync
TESTS=ical_test roundtrip_test caldav_test caldev_test

all:V: $DISLIB/icalendar.dis ... $DISCMD/caldev.dis $DISCMD/calsync.dis
test:V: all
	rc t/emu.rc
install:V: all
	cp $DISLIB/*.dis $ROOT/dis/lib
	cp $DISCMD/caldev.dis $DISCMD/calsync.dis $ROOT/dis
	cp $MOD/*.m $ROOT/module
	cp lib/tzdata lib/tzdata.version $ROOT/lib
tzdata:V:
	python3 tools/mktzdata.py $(TZDATA_SRC) lib/tzdata lib/tzdata.version
```

- `mk` builds with `limbo -I$MOD -o ...`; no host paths appear in
  the compiler commands except `LIMBO` and `EMUROOT`, which are
  variables.
- Inside Inferno, `mk` is `/dis/mk.dis`, `LIMBO=limbo`,
  `ROOT=/`, and `install` works as is.  No rule assumes a Linux
  shell; recipes are one command per line.
- `mk test` is host-only (it needs to start emu and Radicale); the
  recipe is `rc t/emu.rc`, and `t/emu.rc` computes the absolute repo
  path for the `#U*` bind.  On Inferno, run `limbtest` directly.
- `mk tzdata` is maintainer-only and requires `zic` and Python 3 on
  the host; normal builds use the committed `lib/tzdata`.

---

## 14. Limbo 64-bit gotchas

`int` is 32-bit on every Dis host, including amd64; `big` is 64-bit;
`real` is 64-bit IEEE 754.  The compiler's own code shows the split
(`appl/cmd/limbo/dis.b:446`), and `math.m` exposes 32- and 64-bit real
conversions (`module/math.m:87-90`).  Consequences for this project:

| Rule | Why it matters here |
|---|---|
| Use `big` for every epoch second, duration and file length | `int` epoch wraps in 2038; `daytime->tm2epoch` is `int` and documents the wrap (`module/rfc3339.m:34-40`).  `Sys->Dir.length` and 9P offsets are already `big`. |
| Never cast an epoch `big` to `int` | The cast truncates silently; an event in 2040 becomes 1903. |
| Use `int` for indices, counts, array lengths, months, days, hours | Arrays are indexed by `int`; a day window of 731 is trivial. |
| Write large constants as `big` | `big 16rFFFFFFFF`, not an `int` literal; `1<<31` as `int` is negative (`DMDIR` itself is `con int 1<<31`, `module/sys.m:91`). |
| Remember there is no unsigned `int` | For 32-bit masks and qid packing use `big`; `byte` is the unsigned 8-bit type. |
| Division truncates toward zero; `%` takes the dividend's sign | Date normalization needs floor division; write a helper, do not rely on `/`. |
| Do not use `real` for time | Double has 53 bits of mantissa; epoch seconds fit, but arithmetic and formatting invite rounding.  `real` is only for non-calendar values (none here). |
| `sys->sprint("%bd", big)` | `%d` is for `int`; `%bd` for `big`, `%ud` for unsigned (`appl/lib/disks.b:289`). |
| `string` index yields a byte `int` | UTF-8 must be decoded (`Sys->byte2char`); summaries and UIDs are UTF-8.  Do not iterate runes by byte. |
| `Sys->millisec()` is `int` and wraps about every 24.8 days | Use it only for elapsed deltas within a run; never as an absolute clock. |
| `big` arithmetic is slower than `int` | Keep the recurrence inner loops on `int` day numbers and convert to `big` at the boundaries. |
| `array` length is `int`; a huge `array of byte` cannot exceed `2^31-1` | Cap ICS and multistatus bodies well below that (8 MB/2 MB, §9.6). |

`Sys->NAMEMAX` is 256 (`module/sys.m:80`); the UID filename encoder
(§4.1) must respect it.

---

## 15. Open questions

1. **`calendar.status` truth vs compatibility.**  Keep the exact
   `1 year · N events` line and put offline state only in `/status`,
   or append `· offline 2h` so the tile subtitle tells the truth?
   (This design keeps it exact; §2.4.)
2. **Multi-day events in `calendar/<date>`.**  This design follows
   the old script and shows them on the start date only, with full
   spans in `day/`.  Should the tile show a trip on every day
   instead, accepting that the output differs from the old script?
3. **`ctl sync` and process start.**  Limbo cannot fork/exec, so
   `ctl sync` queues a request and a `localcron` entry (or a human)
   runs `calsync`.  Is that acceptable, or should the tree be served
   by a long-running process that also owns the timer and calls
   `calsync` in a separate `emu`?
4. **Task placement.**  Is `tasks/` (raw VTODO + index + date views)
   enough, or do tasks belong in a separate service that reuses the
   tile format, as the C design asked (`.ref/caldev-design.md:236-241`)?
5. **Recurrence policy for the two hard DST cases.**  This design
   shifts a nonexistent spring-forward time forward (using the prior
   offset) and takes the first occurrence for an ambiguous fall-back
   time.  Confirm that matches what the family expects to see.
6. **`RANGE=THISANDFUTURE`.**  Support it now (it changes all later
   instances of a series) or reject it with a named error until a
   client needs it?
7. **tzdata scope.**  Ship the full zone set (454 files, 0.62 MiB of
   TZif, ~1–1.5 MB in our blob) or only the zones the family uses plus
   UTC?  All is simpler and survives travel; a subset is smaller.
8. **UID filenames.**  Percent-encoding keeps names readable; a
   SHA-256 name is uniform and bounded.  This design uses
   percent-encoding with a hash fallback over 256 bytes.  Is a
   hashed-only tree preferable for scripts?
9. **Radicale in the venv.**  `.venv` has Radicale's dependencies but
   not the `radicale` package; the tests run it from `.ref/radicale`
   with `PYTHONPATH`.  Should the venv install Radicale (from a local
   wheel) so the test command is the plain `radicale` script?
10. **Credentials scope.**  Basic/Digest with `proto=pass` only, or
    also a factotum challenge-response path for servers that accept
    it?  The latter is not HTTP Digest and would need a custom
    scheme.
