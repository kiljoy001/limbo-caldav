# limbo-caldav: design

Status: design for review. There is no code yet.

This is a foundational CalDAV/WebDAV stack for Inferno.  It **replaces**
any outside CalDAV server or service: the product is a Limbo CalDAV
server (`calsrv`) over a local store, plus a 9P view (`caldev`) and an
optional importer/federation client (`calsync`).  Server first.

Everything cited here is under `.ref/`.  No path outside this
repository is read by the design.

The one sentence version: **our own CalDAV server over an append-only
store, the Wada tile tree served from the same store, and no external
service in the data path.**

---

## 1. Scope, order and what carries over

### Decisions

- **Server + client, server first.**  `calsrv` implements the server
  side of RFC 4791 (CalDAV), the needed subset of RFC 4918 (WebDAV)
  and RFC 6578 (`sync-collection`).  The client module (`caldav`)
  exists for `calsync`, for our own tests, and for federation.
- **`calsrv` serves the same store `caldev` serves.**  There is one
  store and one `Caldev` API.  A write through HTTP, 9P or `calsync`
  goes through the same lock and journal.
- **`calsync` is not in the serving path.**  It imports from, or
  federates with, other CalDAV servers and other `caldev` 9P trees.
  It is optional, separate and can be stopped without affecting
  `calsrv` or `caldev`.
- **9P is a first-class transport.**  `caldev -l` exports the same
  tree over authenticated Styx; another Inferno (or Plan 9) mounts
  `/mnt/cal` and writes through the same store path.
- **Auth uses system accounts.**  Password clients are verified by the
  auth server/keyfs, like Plan 9 `auth_userpasswd`; calsrv stores no
  password, key or per-user secret.  Plan 9/Inferno clients use their
  own host auth over authenticated Styx.
- **Radicale is a test oracle only.**  It is run on `127.0.0.1` to
  compare responses for the same requests; it is never a runtime
  dependency and never in the installed tree.
- **Scheduling (RFC 6638) is out of scope** unless a target client
  needs it cheaply.  We do not advertise `calendar-auto-schedule`;
  absence of the scheduling properties disables invitations in clients
  that support them, without breaking calendars.

### Order of work

1. `tz` + `icalendar` core: parser, serializer, recurrence, zone
   conversion, conformance tests.  No HTTP, no 9P.
2. Store + `caldev`: the append-only log, the lock, the Wada tile
   tree, the day/range views, local 9P write path.
3. `caldev -l`: authenticated 9P export (`styxauth`/`caldev9p`),
   two-emu loopback tests, writes from both sides and the concurrent
   edit conflict.
4. `calsrv`: HTTP server, WebDAV/CalDAV methods, authsrv/keyfs
   Basic auth, ETag/ctag/sync tokens, interop tests.
5. `calsync`: HTTP and 9P import/federation, after the server and 9P
   export are stable.

### What carries over from the C design

- **Protocol correctness first** (`.ref/caldev-design.md:11-31`):
  iCalendar is the product; transport only moves objects.
- **Identity is the UID, not the date** (`.ref/caldev-design.md:139-141`).
- **Derived views are discardable** (`.ref/caldev-design.md:129-137`).
- **A failed sync never damages the published tree**
  (`.ref/caldev-design.md:180-196`), now applied to `calsync`; the
  server itself is the authority.
- **The test matrix** (`.ref/caldev-design.md:198-230`) carries over
  and is extended with server protocol and concurrency tests.

### What is superseded

| C design | Here |
|---|---|
| `caldev` is C on Harvey libc | Limbo modules and Dis bytecode |
| one user process because the kernel is for devices | `caldev` and `calsrv` are user programs because that is how 9P and HTTP are served in Inferno |
| "No TLS in the VM" (`.ref/caldev-design.md:64-67`) | Infernode ships Limbo TLS 1.3 (`Tls->server`), used here for HTTPS |
| a CalDAV client around an external server | our server is the authority; the client is only import/federation |

---

## 2. The compatibility contract: Wada's tile files

The current layout is written by `.ref/calendar-sync.py`.  It writes,
relative to the fleet directory:

```
calendar/index          schema=calendar; per-day blocks
calendar/<date>         day details
calendar.status         one line
```

`.ref/calendar-sync.py:108-137` is the authority.

### 2.1 `calendar/index`

Built at `.ref/calendar-sync.py:110-120`, written at
`.ref/calendar-sync.py:132-134`.

```
schema=calendar

date=2026-11-29
title=Sat 29
status=free

date=2026-11-30
title=Sun 30
status=2 events

```

- Exactly `schema=calendar`, then one blank line.
- One block per day in the window, in date order, including free days:
  `date=`, `title=`, `status=`, blank line.
- `status=` is `free`, `1 event`, or `<n> events`
  (`.ref/calendar-sync.py:113-114`).
- `title=` is `strftime("%a %d")`: English weekday, space, zero-padded
  day (`.ref/calendar-sync.py:117`).
- The final file is `"\n".join(idx).rstrip() + "\n"`: one trailing
  newline, no trailing blank line
  (`.ref/calendar-sync.py:132-133`).
- The window is today minus 365 days through today plus 365 days
  (`.ref/calendar-sync.py:26-27`, `.ref/calendar-sync.py:96-100`).

### 2.2 `calendar/<date>`

Written at `.ref/calendar-sync.py:121-130`.

```
09:00  Dentist  (Main St)
13:30  School pickup
```

- One line per occurrence: `HH:MM`, two spaces, summary, and
  `  (location)` when a location exists
  (`.ref/calendar-sync.py:122-126`).
- All-day uses the literal clock string `All day`
  (`.ref/calendar-sync.py:80-82`, `.ref/calendar-sync.py:122`).
- An empty day is exactly `No events.\n`
  (`.ref/calendar-sync.py:127`).
- Non-empty files end with a newline.
- Times are in the configured display zone
  (`.ref/calendar-sync.py:28-35`, `.ref/calendar-sync.py:74-79`).
- Sorted by `(date, clock, summary, location)`, deduplicated on
  `(date, clock, summary)` (`.ref/calendar-sync.py:83-92`).  `"09:00"`
  sorts before `"All day"`; timed events precede all-day events.

### 2.3 `calendar.status`

Written at `.ref/calendar-sync.py:135-137`:

```
1 year · 364 events
```

One line, trailing newline.  `·` is U+00B7, UTF-8 `c2 b7`.  `N` counts
occurrence rows inside the window after dedup
(`.ref/calendar-sync.py:101-106`).

### 2.4 What must not change

- The names and formats above, including the two spaces, the blank line
  between index blocks, the single trailing newline, and `No events.`.
- `calendar/` contains only `index` and date files.  Raw objects,
  collections and sync state live elsewhere; a client listing
  `calendar/` must not see them.

`calendar-sync.py` also skips cancelled events
(`.ref/calendar-sync.py:70-71`) and substitutes `(untitled)` for an
empty summary (`.ref/calendar-sync.py:72`).  The Wada views keep both.

Two choices, resolved in §15:

- A multi-day event appears on its start date only in
  `calendar/<date>`, matching the old script's one row per occurrence;
  `day/<date>` includes every overlapped day.
- `calendar.status` stays the pure event count; offline/conflict state
  is in `/status`, not appended to the tile subtitle.

---

## 3. Architecture: one store, three programs

### 3.1 Programs

```
calsrv      the HTTP authority.  HTTP/HTTPS listener, WebDAV/CalDAV
            methods, auth, ETags, ctag, sync tokens.  Writes the store.
caldev      the 9P server.  Serves the same store locally at -m /mnt/cal
            and, with -l, exports it on the network over
            Inferno-authenticated Styx.  Writes the store.
calsync     optional import/federation client.  Talks CalDAV over HTTP
            and caldev over 9P; writes the store through the same API.
```

`calsrv` and `caldev` are separate programs: a slow or broken HTTP
client must not block the 9P tree, and a slow 9P client must not block
HTTP.  On a single-threaded `disvm` this is the only way to keep both
responsive; on `emu` it costs nothing.

`caldev` has two modes: a local mount (`-m /mnt/cal`, no network) and
a network listener (`-l tcp!*!564`, authenticated Styx, §3.4).  The
same navigator, validation and store write path serve both.

`calsync` is never started by `calsrv` (Limbo has no fork/exec,
`.ref/module/sys.m:121-162`); for unattended sync it is run by
`localcron` or by hand.  With federation links configured (`caldev -f`),
an explicit `caldev ctl sync [name]` runs the sync library in the
`caldev` process: it is an admin action, and the write returns when the
run finishes.  Without links, `ctl sync` keeps the request-file form
for an external `calsync`.

### 3.2 The store is the single source of truth

```
store/
	index.log               append-only: put/del records, global seq
	index.snapshot          compacted base: base seq + live entries
	objects/<collection>/<encoded-uid>/<seq>.ics
	collections/<name>/meta libtab: displayname, components, color, order,
	                        timezone, owner
	keys/caldev             server key for authenticated 9P (or -k path)
	tls/cert.pem
	tls/key.pem
	federation/             calsync state, outbox, conflict copies
	locks/<collection>/<uid>  ephemeral conditional-write locks (OEXCL)
	config                  listeners, limits, display collections, auth mode
	lock                    O_EXCL writer lock
	gc/                     garbage-collection bookkeeping
```

**Objects are immutable.**  A write creates
`objects/<collection>/<uid>/<seq>.ics` with a new global sequence
number and then appends one record to `index.log`:

```
put <collection> <uid> <seq> <mtime> <sha256> <len>
del <collection> <uid> <seq> <mtime>
meta <collection> <seq> <mtime>
```

The last complete `put`/`del` record for a `(collection, uid)` is the
live object; a `del` removes it.  A `meta` record advances the
collection's ctag without changing an object href.  The log is the
journal and the change history.
An orphan object file (written but not logged) is ignored and later
garbage-collected.  A crash after the log append leaves a valid
object; a crash before it leaves an orphan, never a half object.

This is why there is no `rename` problem: Inferno has no
rename-over-existing (`.ref/module/sys.m:127-163`; `mv` removes then
`wstat`s, `.ref/appl/cmd/mv.b:96-100`), and the append-only log does
not need one.  Small mutable files (`config`, `meta`) use temp +
`fwstat` + `wstat` and are read whole.

**Sequence and identity.**  `seq` is a global `big` counter,
monotonically increasing, assigned under the lock.  A collection's
`ctag` and `sync-token` derive from the highest `seq` that affects it.
ETags are strong: `"<sha256-hex>"`, computed from the stored bytes.

### 3.3 Concurrency, locking and crash recovery

All writers — `calsrv`, `caldev` (local and network), `calsync` — use
the `Caldev` store API (§8.3).  None writes `index.log` or `objects/`
directly.

Writer protocol:

1. Create `store/lock` with `OEXCL`, write `pid time`; on `EEXIST`,
   read the owner.  A lock older than 10 minutes is taken over by a
   waiter that first wins `store/lock.break` with `OEXCL`: only that
   waiter re-reads the lock and compares its `pid time` with the
   content it checked; only if they are equal is the lock removed.
   A fresh lock is never removed by a waiter that merely observed an
   older one.  A residual window remains between that final read and
   `remove` (Inferno has no compare-and-unlink); it is accepted because
   the break file excludes other breakers, and a new owner that wins
   that window is simply the next lock holder.  Other waiters back off
   (10 ms, 20, 40, ... up to 1 s) to a 30 s deadline, then return
   `busy`.
2. Re-read the last log record (or the in-memory tail), validate the
   object (iCalendar, UID, size), choose `seq = last + 1`.
3. Write the immutable object file, `fwstat(fd, nulldir)` to flush
   (the "wstat changing nothing is a sync" idiom,
   `.ref/appl/cmd/brick.b:1028`), close.
4. Append one complete log record (`put`, `del` or `meta`) in a single
   `write` (records are well under `Sys->ATOMICIO`,
   `.ref/module/sys.m:74`); `fwstat` the log.
5. Update the in-memory index, remove `store/lock`.

Readers take no lock.  They read the log tail, or poll its size and
`mtime`, and serve either the old or the new immutable object; both
are complete.  A partial final line is ignored until completed; at
startup a partial line is truncated under the lock.

**Recovery.**  Replay `index.snapshot` then `index.log`; ignore and
later remove unreferenced `objects/*/*` files.  If the lock file is
stale, break it and log.  If a logged object file is missing, mark the
collection `damaged`, return 500 for reads of it, and keep serving the
rest; the admin can restore from a backup or re-import.

**Compaction.**  Under the lock, write a new `index.snapshot` with the
live entries and a base `seq`, then truncate `index.log`.  Tokens with
`seq < base` are no longer resolvable and get `403 valid-sync-token`,
which makes the client do a full `calendar-query`.  Retain old object
versions for a grace period (default 30 days) so an interrupted
client can finish; `gc` removes older versions.

**Tested.**  The concurrency test (§13.3) runs a 9P writer, an HTTP
writer and a `calsync` writer against the same collection, kills a
writer between steps 3 and 4, and checks: no lost update, no duplicate
`seq`, every committed ETag resolves, the sync report contains every
change exactly once, and `caldev`/`calsrv` agree on the live set after
reload.

### 3.4 Namespaces and listeners

- `calsrv` calls `sys->announce("tcp!*!5232")` (or the configured
  address), accepts with `sys->listen` (`.ref/module/sys.m:121,141`),
  and spawns a handler per connection.  The pattern is the one in
  `.ref/appl/cmd/listen.b:233-250,366`.
- `caldev` local mode follows the `llmsrv` mount pattern
  (`.ref/appl/cmd/llmsrv.b:335-356`): pipe, `Styxserver.new`, mount at
  `-m /mnt/cal`, `pctl(FORKFD|NEWPGRP)` rather than `FORKNS`.
- `caldev -l <addr>` is the network 9P export.  It announces (default
  `tcp!*!564`), accepts, and runs the standard Inferno authentication
  on the connection before any 9P byte: `Auth->server(algs, key, fd,
  setid)` with a server key from `-k` (`.ref/module/security.m:123-130`,
  `.ref/appl/lib/auth.b:83`; keyfiles are made by
  `.ref/appl/cmd/auth/createsignerkey.b`).  The returned fd is the
  authenticated, encrypted Styx stream; `Styxserver.new` runs on it.
  The attach user is the authenticated id (from `/dev/user` after
  `Auth->server` with `setid=1`), never the client's `Tattach.uname`.
  `setid=1` requires the host owner; otherwise the listener logs that
  it serves under the service identity and is read-only for foreign
  callers (the `listen.b` warning pattern,
  `.ref/appl/cmd/listen.b:545-560`).  `-A` disables auth only for
  loopback tests; production uses a keyfile.  Another Inferno or
  Plan 9 machine mounts the exported tree at `/mnt/cal`.
- `calsync` runs in its own process and namespace.  For CalDAV it uses
  `webclient`/`caldav`; for 9P it dials, authenticates with
  `Auth->client` (`.ref/module/security.m:123-130`,
  `.ref/appl/lib/auth.b:416`), and mounts the remote caldev tree at
  `/mnt/caldev/<name>`; it opens the local store by path and takes the
  same lock.

---

## 4. The served 9P tree

```
/mnt/cal/
	ctl                     read: status; write: server/config/gc verbs
	status                  one line: serving, collections, last sync
	                        or last error
	config                  read-only: root, collections, links,
	                        display set, listeners, key path, tls generation
	calendar/
		index           Wada tile page (2.1)
		YYYY-MM-DD      Wada day view (2.2)
	calendar.status         Wada subtitle (2.3)
	calendars/
		local/          # the local user for the first build
			<collection>/
				<uid>.ics       raw object, writable
				<uid>.etag      read: current ETag
				<uid>.lock      OEXCL: conditional 9P write/federation
				.meta           read: displayname/components
	tasks/
		index           libtab, schema=tasks
		YYYY-MM-DD      human task view
	day/<YYYY-MM-DD>        JSON: instances overlapping the day
	range/<from>-<to>       JSON: instances overlapping the range
	collections/            read-only mirror of collection metadata
```

`calendars/` is the raw store, one file per object, named by the
percent-encoded UID.  The encoding keeps `A-Z a-z 0-9 _ -` literal and
writes every other byte as `%XX`, so a UID may contain `/`, spaces,
`%` and UTF-8; `.` is encoded because it is a path special.  The same
encoding is used for the object directory and for the UID field of the
log records, so a UID survives write, replay, compaction and GC.  The
tree encodes the name (`a%2Fb%20c%25%C3%A9.ics`) and decodes it on
walk and create; collection names keep the stricter rule (no `/`).  Each collection also has `.meta`: the
`displayname` (the collection name by default), `components`
(`VEVENT,VTODO` by default), and `description`, `color`, `order` and
`timezone` when set.  `collections/<collection>` is the same text, one
file per collection; a collection with metadata and no objects is
listed.  `<uid>.lock` is backed by `store/locks/<collection>/<uid>`, holds
`pid time`, and can be read, rewritten and removed.  It is advisory;
its limits are stated with the conditional write protocol below.  `calendar/` is the Wada view, generated from the
configured display collections; it contains only `index` and date
files.  A family calendar is one collection or a configured union of
collections for the display set.

In `caldev -l` mode the same tree is served over the authenticated
connection.  The authenticated user selects `/calendars/<user>/...`;
the client's attach name is ignored.  A configured admin sees all
collections; a foreign caller sees its own (and any shared family
collection in the ACL).  Reads of another user's collection are
`Eperm`.

**Per-user ACLs.**  An authenticated listener connection is served
under its certificate id.  `store/acl` holds lines
`<user> <collection> <r|rw>`; `*` matches every user or collection.  If
the file is absent, an authenticated user has no access; only the local
mount (`user == ""`) is trusted.  The local mount is always `rw`.
`caldev` filters directory listings, walk, raw object/etag/meta/lock
reads, creates, writes and removes, and the task object tree;
`calendar/`, `calendar.status` and the JSON views require `r` on every
displayed collection, so a restricted user uses the raw tree rather
than a partially filtered tile.  `config` and `status` are local-only;
`ctl` is writable only by the local mount.
`setid` stays 0: the store files are single-owner, so switching the
process identity would lose file access; the ACLs are enforced at the
9P boundary, and per-user file ownership is future work.

**Local writes.**  Writing `calendars/<user>/<collection>/<uid>.ics`
with `OCREATE|OWRITE` (create) or `OWRITE|OTRUNC` (replace) buffers
per fid, validates on clunk (one `VCALENDAR`, one UID matching the
filename, `DTSTART` for `VEVENT`, size limit), then commits through
`Caldev.write`: new `seq`, immutable object, log record, new ETag.
`Remove` appends a `del`.  A local write is the server's own
authority: it does not take an HTTP `If-Match`.  A CalDAV client that
still holds the old ETag gets `412` on its next PUT and the normal
conflict report; local and remote are never merged silently.

Reads of `<uid>.etag` let a local editor or a federating `calsync` do a
read-modify-write check against the ETag it last saw.  The plain 9P
write is last-writer-wins.  A conditional writer takes `<uid>.lock`,
re-reads `<uid>.etag`, writes only if it still matches, and removes
the lock; this is the 9P equivalent of HTTP `If-Match`.

The lock is advisory in each of these senses:

- **`OEXCL` is the client's contract.**  `caldev` creates `<uid>.lock`
  with `OEXCL` when the create reaches the server, and a second create
  is `EEXIST`.  But a 9P client that omits `OEXCL` may have its create
  satisfied as an open of the existing file by the client's namespace,
  so it can truncate a lock it did not win.  Conditional writers must
  pass `OEXCL` and treat failure as "held"; nothing else is exclusion.
- **The store lock remains authoritative.**  Whether or not `<uid>.lock`
  is held, every commit takes `store/lock`, appends one journal record
  and assigns one `seq`; a writer that ignores the lock is serialized
  but can still overwrite.  The lock only coordinates the
  read-etag/write/check protocol between cooperative clients.
- **`caldev` does not expire it.**  The file holds `pid time` as
  information for the writer and the admin.  A stale lock is not
  broken automatically, because the server cannot distinguish a slow
  conditional writer from a dead one while that writer may still be
  between its etag read and its write.  `Remove` of `<uid>.lock` is
  allowed for an admin or a writer that has established staleness (the
  same 10-minute rule and `lock.break` discipline as `store/lock`);
  losing a lock file never corrupts an object, it only lets another
  conditional writer proceed.
- **`Remove` is not ownership-checked.**  There is no per-file owner in
  the tree yet; any local caller that can write the collection can
  remove the lock, as it can remove the object.  Per-user ACLs arrive
  with the network listener.

`ctl sync [name]` runs the configured link (or every link) through
`calsync` and returns when it is done; a failure is the write's error
and appears in `status`.  With no links it writes `sync/request`
instead, and `localcron` runs `calsync` and clears it.  The links file
is given by `-f`, one line per link:
`<name> <collection> <url> [<user> <pass>]`.  A line without user and
password is resolved through factotum with
`proto=pass service=caldav server=<url host>`; if there is no such key
the sync fails with a named error.  The file lives outside the store
(mode 600 in tests) so the store and `config` never hold a secret.  An in-process ctl sync blocks the server for that one request;
it is admin-initiated, and the scheduled path stays a separate
process.

`day/` and `range/` are JSON, one object with `instances`; a
multi-day event appears on every day it overlaps in `day/<date>`.
`day/` lists the window's dates and `range/` lists seven-day ranges.
The Wada views apply the old dedup and keep the start-date-only rule;
the JSON views keep every overlapped instance.

The read-only tree serves `calendar/`, `calendars/local/`,
`day/`, `range/`, `tasks/` and `ctl`.  A write to
`calendars/local/<collection>/<uid>.ics` is buffered per fid and
committed on clunk through `Caldev.write`; `Remove` calls
`Caldev.remove`.  Writes are whole objects, validated by the store; an
object whose UID does not match its filename is refused on clunk.  Raw
objects are also served under `tasks/objects/` when they hold a VTODO.
`config` lists the store root, collections and links without
credentials, plus the display set, listener addresses, key path and
TLS generation.  `status` is the server's line (never the Wada
subtitle).

`ctl` reads `ok` and accepts:

- `reload`, `compact`, `gc [grace]`: store maintenance.
- `sync [name]`: run the link, or write `sync/request` when no links
  are configured.
- `collections [<name>...]`: set the Wada display set, after checking
  every name exists; with no names it clears the set and the views use
  every collection.  The set is saved in `store/config` and restored
  at startup; only `calendar/`, `calendar.status` and the JSON views
  are filtered, `calendars/` remains the whole store.
- `listen 9p <addr>`: start a real Styx server on a TCP socket,
  serving the same tree and writing through the same store.  With a key
  set by `ctl key <path>`, every connection runs Inferno mutual
  authentication through `styxauth` and any address may be used,
  including `tcp!*!port`; without a key only `tcp!127.0.0.1!port` is
  allowed, as the unauthenticated `-A` test mode.  The address is saved
  in `store/config` and started again at startup.
- `listen http <addr>`: refused with an explanation.  `.ref` has no
  HTTP server, and `httpd`/`calsrv` (§5, §6) are not built, so there is
  nothing to listen with; the ctl surface says so instead of recording
  a listener that does not exist.
- `key <path>` (no path clears): record a readable server key file;
  the authenticated 9P listener uses it when that listener exists.
- `tls reload`: re-read `store/tls/cert.pem` and `store/tls/key.pem`,
  fail if either is missing, and advance `tlsgen` in `store/config`.
  `calsrv` watches `tlsgen` and gives each new connection the new pair;
  open connections keep theirs.

---

## 5. The HTTP server (`httpd`)

### 5.1 There is no HTTP server library in `.ref`

Verified:

- `.ref/module/web.m` is a client: `readurl`, `posturl`.
- `.ref/appl/lib/web.b` is a client built on `webget`.
- `.ref/appl/cmd/webfs.b` is a client filesystem over `webclient`.
- `webclient` (`.ref/module/webclient.m:84-113`) is a client only.

There is no request parser, no listener loop, no response writer.
`httpd.m`/`.b` is therefore part of this project.  It is small on
purpose: HTTP/1.1, the methods in §6, no proxying, no CGI.

### 5.2 Shape

```limbo
Httpd: module
{
	PATH: con "/dis/lib/httpd.dis";

	Header: adt { name, value: string; };
	Request: adt {
		method, target, version: string;
		headers: list of ref Header;
		body: array of byte;
		remote: string;
	};
	Response: adt {
		status: int;
		reason: string;
		headers: list of ref Header;
		body: array of byte;
	};
	Handler: adt {
		serve: fn(r: ref Request): ref Response;
	};
	Limits: adt {
		line: int;		# request line, default 8192
		headers: int;		# bytes, default 16384
		nheaders: int;		# default 64
		body: int;		# default 16 MiB
		requests: int;		# per connection, default 100
		idle: int;		# ms, default 30000
	};
	parse: fn(data: array of byte, l: ref Limits): (ref Request, int, string);
	render: fn(r: ref Response): array of byte;
	serve: fn(addr: string, h: ref Handler, l: ref Limits): string;
}
```

The wire layer is implemented: `parse` reads one request (request line,
headers, Content-Length or chunked body) and returns the bytes consumed,
so pipelined requests can be split; `render` writes the status, headers,
`Server: limbo-caldav`, an RFC 1123 `Date`, `Connection` and
`Content-Length`, and `renderat` takes the keep-alive decision and time
for deterministic tests; `date` formats an epoch.  Limits are enforced
before allocation.  `bodycap` (PUT 10 MiB, XML methods 1 MiB), `checklength`
(0 or 413) and `keepalive` (HTTP/1.1 default, close, HTTP/1.0
keep-alive, request cap) are pure helpers for the serve loop.
`serveconn` reads one or more requests from an fd pair, parses, calls the
handler, renders with the keep-alive decision and shifts the buffer;
`serve` announces and accepts, spawning `serveconn` on each data fd.  The
connection loop is tested through an in-process pipe pair; the listening
socket is not exercised yet.  Auth and TLS wrapping are still §5.5.

Request rules:

- Request line: `METHOD SP request-target SP HTTP/1.1`; CRLF only.
  Reject `HTTP/1.0` bodies without length; accept `HTTP/1.0` with
  `Connection: close` for old clients.
- Headers: case-insensitive names, no obs-fold, no NUL, no duplicate
  `Content-Length`, no `Content-Length` with `Transfer-Encoding`
  (request-smuggling defence: 400 and close).
- `Transfer-Encoding: chunked`: decode, reject chunk extensions over
  1 KiB, cap the decoded body at `Limits.body`.
- `Expect: 100-continue`: when the body is not already buffered, send
  `HTTP/1.1 100 Continue\r\n\r\n` before reading it; any other
  expectation is 417 before the body.  A body already present in the
  buffer is served directly (the interim response is optional then).
- `Content-Length` required for PUT/REPORT/PROPFIND bodies unless
  chunked.
- Keep-alive: HTTP/1.1 default; `Connection: close` honoured; at most
  `Limits.requests` per connection; idle deadline `Limits.idle`.
- Response: `Content-Length` always (we have the whole body); no
  chunked responses; `Date` in RFC 1123 GMT, `Server: limbo-caldav`,
  `Connection: keep-alive|close`.
- `HEAD`: same headers, no body.
- `OPTIONS *`: 200 with `Allow`/`DAV`.

Limits are enforced before allocation: 8 KiB line, 16 KiB headers, 64
headers, 16 MiB body, 100 requests, 30 s idle.  The serve loop reads
the method and `Content-Length` from complete headers and applies
`bodycap` before parsing (`PUT` 10 MiB, XML methods 1 MiB), so an
oversize request is 413 rather than 400.  A violation is 400, 413,
414 or 431 and closes the connection.

### 5.3 Connections, deadlines, slow clients

`serve` announces and accepts in one Prog; each accepted connection is
a `spawn`ed handler with its own pid.  A watchdog Prog sleeps for the
read/idle deadline and kills the handler through
`/prog/<pid>/ctl` — the pattern in `.ref/appl/cmd/listen.b:434-459`
(`kill` writes the ctl file at `:453`).  A watchdog that fires also
hangs up the network fd.  For TLS, `serveio` starts an `idletimer`
before each blocking read: `Limits.idle` (30 s default) without a byte
ends the handler's process group, and a completed read sets the gate
first.  The plain `serveconn`/pipe path has no group and does not time
out, so in-process tests are unaffected.  Per-source and total
pre-auth connection caps follow
`.ref/appl/cmd/listen.b:31-75,400-432`: default 8 per source, 64
total, overridable through `Limits.persource`/`Limits.total`.  The
accept loop holds one `Httpd.Conncap` per listener, refuses an
over-limit plain connection with 503, closes an over-limit TLS
connection before the handshake, and releases the slot when the
handler returns.  `acceptplain` exposes the same loop on a caller's
announced connection for tests.

On a single-threaded `disvm` a blocking read in one handler can still
stall the VM; the watchdog is the mitigation, and a reverse proxy is
the deployment escape hatch.  The interfaces do not change.

### 5.4 HTTPS

`Tls->server` is verified in `.ref/module/tls.m:152-183`: TLS 1.3
only, ECDSA P-256 server certificate, `ServerConfig` with
`certs`/`key`/`alpn`/`suites`, `checkserver`, `pemblocks`, `p256key`.
`calsrv` loads `tls/cert.pem` and `tls/key.pem` at startup,
`checkserver` refuses a bad pair, and ALPN offers only `http/1.1`.
There is no HTTP/2.  TLS 1.3 + P-256 is fine for current DAVx5,
Thunderbird and iOS/macOS; a client that cannot do TLS 1.3 needs a
terminating proxy, which is outside this server.

Client-side ALPN is out of scope.  `Tls->Config` has no `alpn` field
and `.ref/appl/lib/crypt/tls.b` sends no ALPN extension, so the CalDAV
client (`webclient`) offers none; only the server side is implemented.
A remote server that requires ALPN needs a newer TLS client.

Plain HTTP is allowed only for diagnostics without authentication
(loopback, no credentials).  There is no `insecure-auth` flag and no
plain-HTTP password login, including on loopback; Basic is accepted
only inside TLS.

### 5.5 Front end over `calsrv` (design; no networking code yet)

`calsrv` is the method layer and opens no socket.  `httpd` is the only
code that reads a network fd; it is not written yet.  This section fixes
its contract so the eventual code has no choices left.

**Request parsing.**

- HTTP/1.1; HTTP/1.0 only with `Connection: close`.  Request line at
  most 8 KiB; method and target are validated tokens, with no spaces or
  control characters in the target.  The path is percent-decoded once
  for routing; hrefs in responses are re-encoded by `calsrv`.
- At most 16 KiB of headers and 64 header fields; names are
  case-insensitive; obs-fold and NUL are rejected; duplicate
  `Content-Length` and `Content-Length` with `Transfer-Encoding` are
  400.  Chunked bodies are decoded with a 1 KiB chunk-extension cap;
  the decoded size obeys the per-method cap below.
- `Expect: 100-continue` gets an interim 100 before the body;
  anything else is 417.  `OPTIONS *` is allowed.
- Body caps before allocation: `PROPFIND`, `PROPPATCH`, `REPORT`,
  `MKCALENDAR` 1 MiB; `PUT` 10 MiB; 413 above.  A `PUT` must carry
  `Content-Type: text/calendar` (parameters allowed) or is 415.  XML
  methods accept `application/xml` or `text/xml`; a missing type is
  read, not guessed.  `GET`, `HEAD` and `DELETE` bodies are ignored.
- `Depth` on `PROPFIND` is 0 or 1; infinity is 403 and anything else
  400.  `REPORT` is Depth 1 or absent; `sync-level` must be 1, otherwise
  403 with `supported-report`.
- Keep-alive: at most 100 requests and 30 s idle per connection; every
  response has `Content-Length`, `Date`, `Server: limbo-caldav` and
  `Connection`.  `HEAD` calls `calsrv.get` and drops the body.  An
  unknown method is 405 with `Allow`; a method on the wrong resource is
  405 or 404 as in §6.2, never 500.

**Routing.**

| request | calsrv |
|---|---|
| `OPTIONS *` or any path | `options` |
| `GET /.well-known/caldav` | 302 `Location: /`, no auth |
| `PROPFIND /` | `current-user-principal` and `principal-URL` |
| `PROPFIND /principals/<user>/` | `calendar-home-set` and user address |
| `GET`/`HEAD` `/calendars/.../*.ics` | `get`; collection GET is 405 |
| `PUT` object | `put`, passing `If-Match`/`If-None-Match` |
| `DELETE` object or collection | `delete`, passing `If-Match` |
| `PROPFIND` | `propfind(depth)`; the requested prop set is fixed for now |
| `PROPPATCH` | `proppatch` |
| `REPORT` | `report` (`calendar-query`, `sync-collection`; others 403) |
| `MKCALENDAR` | `mkcalendar`; `MKCOL` is 405 |

`calsrv` returns status, headers and a body with no reason phrase; the
front end maps status to the standard reason, passes `ETag`,
`Content-Type`, `Allow`, `DAV` and `MS-Author-Via`, and supplies a
short text/plain body when the layer returned none.  A 207 is already
XML and must keep `application/xml; charset=utf-8`.

**Auth binding to ACLs.**

- Every path except `/.well-known/caldav` and `OPTIONS *` requires
  authentication.  Missing or bad credentials get 401 with
  `WWW-Authenticate: Basic realm="limbo-caldav"`.  Basic is accepted
  only inside TLS (§5.4); there is no plaintext login, cookie session or
  server-side Digest challenge (the client's Digest support in §8.7 is
  for other servers).  The password is checked through the local
  `authsrv`/keyfs path in §6.7; `httpd` stores and logs neither the
  header nor the body.
- The verified name is passed as `user` to every `calsrv` call.  The
  HTTP URL is `/calendars/<authuser>/<collection>/...`; the front end
  maps that to `/calendars/local/<collection>/...` before calling
  `calsrv`, because the store is single-user.  A path whose user segment
  is not the authenticated name is 404, not a redirect.
- `calsrv` then applies `store/acl`: absent file means an authenticated
  user has no collection access; a grant is `<user> <collection> r|rw`.
  Read methods need `r`, writes `w`, and collection creation needs `w`
  on the collection; `ctl` is not exposed over HTTP.  A refused
  collection is 403, an unknown one 404.  The pure helpers are
  `basicuser` (decode the header), `loadacl` (read the file) and `bind`
  (authenticated user + path + method -> 200/403/404, mapping
  `/calendars/<user>/...` to the single-user collection); the listener
  calls `authsrv` before `bind`.  `/.well-known/caldav`
  redirects unauthenticated; `OPTIONS *` advertises the methods without
  data access.
- The first verified name on a connection is kept in the Httpd
  `Request.session` for the rest of that connection: a later request
  may omit `Authorization` and is still that user, and a header naming
  another user is 401.  The password is not checked again on that
  connection; the ten-minute cache covers new connections.
- Pre-auth and per-source connection caps and the auth rate limit are
  the ones in §5.3 and §6.7; a failed authentication does not reveal
  whether the user or the password was wrong.

**TLS.**

- The listener wraps each accepted fd with `Tls->server` before parsing
  any HTTP byte: `tls/cert.pem`, `tls/key.pem`, TLS 1.3 only as in §5.4,
  ALPN `http/1.1` only, no HTTP/2.  `checkserver` refuses a
  bad pair at startup; `ctl tls reload` affects new connections only.
  The handshake has the watchdog deadline; data after it is not parsed.
- No plaintext listener exists in `calsrv`; tests call the module
  directly, and a loopback HTTP listener is only a future `-A`
  diagnostic with no credentials and read-only methods.

**TLS wrapping of `serve` (design).**  A TLS listener keeps the shape of
`serve`: announce, accept, one goroutine per connection.  For each
accepted `Connection` the accept loop opens `nc.dir + "/data"` ORDWR and
calls `Tls->server(fd, sc)` before reading any HTTP byte; a handshake
failure closes the fd and writes no HTTP bytes (there is no plaintext
error response on a TLS port).

`sc` is built once at startup from `Httpd.tlsconf`:

- the chain is `Tls->pemblocks(certpem, "CERTIFICATE")`;
- the leaf key is `Tls->p256key(der)` where `der` is the first
  `Tls->pemblocks(keypem, "PRIVATE KEY")` or `"EC PRIVATE KEY"`;
- `sc.alpn` is the validated list (`http/1.1` only);
- `Tls->checkserver(sc)` must return nil or startup fails.  TLS 1.3
  only is the module's `server`, so there is no version knob to get
  wrong (the client's `minver`/`maxver` in §5.4 are the other side).

After the handshake `conn.alpn` is `http/1.1` when the client offered
ALPN; a client that offered none is served HTTP/1.1 (RFC 7301 allows no
protocol to be selected).  A client that offered ALPN but got no
overlap is closed.

The handshake has a watchdog (default 10 s, `Tlsconf.handshake`): each
connection runs in its own process group, the accept loop starts a
timer beside `Tls->server`, and on expiry `killgrp` ends the group and
so closes the fd; a completed handshake sets the gate and the timer
returns.  `maxhello` stays at the module's 16384 default; the HTTP
limits of §5.2 apply only after the handshake.

`ctl tls reload` re-reads the pair and advances `tlsgen` in
`store/config`.  `Calsrv.servetls` watches that counter once a second: a
changed generation loads and checks a new pair into its `Conf`, and
only a valid pair replaces the live one.  Connections accepted after
that use the new pair; a connection already open keeps the keys and
certificate it handshook with.

`serveconn` is now the fd wrapper over `serveio`, which reads and
writes through an internal `Io` (two fds or a `Tls->Conn`), so the
parser, limits and renderer are shared.  `accepttls`/`servetls`
announce, accept and hand each accepted fd to `Tls->server` before any
HTTP byte; a connection then runs `serveio` over the `Conn` and sends
close_notify.  These are implemented and tested on loopback;
`appl/cmd/calsrv.b` calls `Calsrv.servetls` in production.  The
configuration and the loading are implemented now: `Httpd.alpnparse`, `alpnselect` and
`tlsconf` check the ALPN policy and the file names without touching a
file; `Httpd.tlsload` reads the two files, takes the `CERTIFICATE`
blocks in order and the `PRIVATE KEY`/`EC PRIVATE KEY` block, runs
`Tls->p256key` and `Tls->checkserver`, and returns the material in
`Tlsconf`.  Missing files, a file without the block, a non-P-256 key
and a key that is not the chain's are errors.  Tests are in
`t/httpd_test.b`; the P-256 fixtures come from
`tools/make_test_certs.sh` and live under `.scratch/pem`, never in the
tree.

**Lifecycle and tests.**  `appl/cmd/calsrv.b` is the entry point: it
loads a config file (`-f`), or takes the individual flags: address
(`-a`), store root (`-r`), base URL (`-u`), authsrv address (`-m`), the
certificate and key files (`-c`, `-k`), ALPN (`-A`) and the handshake
deadline (`-t`), then sleeps.  The config file is `root/calsrv.config`:

```
root /store
base https://calendar.example
listen tcp!*!5232
cert tls/cert.pem
key tls/key.pem
authsrv /mnt/authsrv
alpn http/1.1
handshake 10
```

A relative cert or key is under `root`; unknown keys, a line without a
value and an empty required value are errors.  `servetls` announces and
returns the local address for tests; `stoptls` hangs up the listeners
it started.  The existing method tests stay socket-free.
`t/calsrvlisten_test.b` opens loopback only inside the test.  Run it
through `tools/calsrvlisten_test.sh`: that harness generates the
fixtures with `tools/make_test_certs.sh`, copies `chain.pem`,
`leaf-key.pem` and `limbo-test-ca.der` into the build root, rebuilds the
modules the test loads and then runs `limbtest`.  The test reads those
paths, so it must not depend on a CA left behind by another harness;
`tools/caldav_test.sh` now saves and restores a pre-existing
`limbo-test-ca.der` instead of deleting it.  It starts a real `keyfs`
(test master key, empty store), creates `ann` and `bob` through its
tree as `createuser` does, and starts the `authsrv` service over
`/mnt/keys`.  It writes a config file, starts through
`Calsrv.config`/`servetlsconfig`, and sends a full CalDAV sequence on
one CA-verified TLS connection: PROPFIND Depth 0 and 1, REPORT
calendar-query, PUT create with `If-None-Match: *`, PUT replace with
`If-Match`, GET, DELETE with `If-Match` and a final 404.  Only the
first request carries Basic; the rest are served as the session user.
The same test covers a wrong password (401), ten failures locking
`bob` (the next check is throttled and HTTP is 401), a removed CA,
plain HTTP on the TLS port, the handshake watchdog and the reload.
`t/httpd_test.b` covers the accept path with a non-verifying client
(test only).

---

## 6. The CalDAV/WebDAV server (`calsrv`)

### 6.1 URL space and discovery

```
/.well-known/caldav             301/302 to /
/                               200 text/plain, or PROPFIND for principal
/principals/<user>/             principal resource
/calendars/<user>/              calendar home
/calendars/<user>/<coll>/       collection
/calendars/<user>/<coll>/<uid>.ics
```

- `PROPFIND /` returns `D:current-user-principal` and
  `D:principal-URL`.
- `PROPFIND /principals/<user>/` returns `C:calendar-home-set`,
  `C:calendar-user-address-set` (`mailto:<user>@<host>`),
  `D:displayname`.
- `PROPFIND` on `/calendars/<user>/` is the calendar home: Depth 0 is
  the home set itself (`resourcetype`, `displayname`,
  `current-user-principal`, `principal-URL`); Depth 1 adds the
  collections the authenticated user may read through the store ACL,
  with `D:resourcetype` (`collection` + `C:calendar`),
  `D:displayname`, `C:supported-calendar-component-set`, `CS:getctag`,
  `D:sync-token`, `C:calendar-description`, `A:calendar-color`,
  `A:calendar-order`.  A home for another user is 404; Depth infinity
  is 403.
- `/.well-known/caldav` is unauthenticated and redirects to `/`; this
  is RFC 6764 discovery for DAVx5, Thunderbird and Apple.

`OPTIONS` returns `DAV: 1, calendar-access` and an `Allow` of
`OPTIONS, GET, HEAD, PROPFIND, PROPPATCH, REPORT, PUT, DELETE,
MKCALENDAR`.  No `LOCK`/`UNLOCK`: we do not claim DAV class 2 or 3.
Clients that need class 2/3 are out of scope until there is evidence;
the target clients use class 1 + `calendar-access`.

### 6.2 Methods and status

| Method | Behaviour |
|---|---|
| `OPTIONS` | 200; `DAV`, `Allow`, `MS-Author-Via: DAV` |
| `GET`/`HEAD` | object: `text/calendar; charset=utf-8`, `ETag`, `Last-Modified`; collection: 405; `/`: 200 text |
| `PROPFIND` | 207 multistatus; `Depth: 0` or `1`; depth infinity 403 |
| `PROPPATCH` | 207; displayname, calendar-description, calendar-color/order; protected props 403 |
| `REPORT` | `calendar-query`, `calendar-multiget`, `sync-collection`; other reports 403 with `supported-report` |
| `PUT` | 201 create / 204 replace; `If-Match`, `If-None-Match`; 412, 409, 415, 413 |
| `DELETE` | 204 object/collection; `If-Match` on object; 412; 404 |
| `MKCALENDAR` | 201; body displayname/components/timezone; 405 if exists; 409 if parent missing |
| `MKCOL` | 405 (calendars are made with `MKCALENDAR`) |

`GET` on an object is for debugging and for clients that fetch a body
directly; sync and query use `REPORT`.  `GET` on a collection returns
405 with `Allow`.

### 6.3 PROPFIND and PROPPATCH

Live properties:

- `D:resourcetype`, `D:displayname`, `D:getetag`,
  `D:getcontenttype`, `D:getcontentlength`, `D:getlastmodified`.
- `D:current-user-principal`, `D:principal-URL`.
- `C:calendar-home-set`, `C:calendar-user-address-set`.
- `C:supported-calendar-component-set` (`VEVENT`, `VTODO`).
- `C:calendar-description`, `C:calendar-timezone` (stored VTIMEZONE or
  404), `C:max-resource-size`.
- `CS:getctag`, `D:sync-token`, `D:supported-report-set`.
- `A:calendar-color`, `A:calendar-order` (Apple namespace).
- `D:current-user-privilege-set` (`read`, `write`, `write-content`,
  `bind`, `unbind` for the owner).

`PROPFIND` accepts `<D:prop>` (named), `<D:allprop>`, `<D:propname>`.
Unknown properties get a 404 propstat, not a failed request.  The
response groups 200 and 404 propstats per href.  `Brief: t` is
honoured by omitting values (names only); it is not required.

`PROPPATCH` supports `displayname`, `calendar-description`,
`calendar-color`, `calendar-order` (set and remove).  Anything else is
403 with `<D:cannot-modify-protected-property/>`.  Property changes
append a `meta` record: the collection's ctag advances; the object
set does not change, so `sync-collection` reports no new href.

### 6.4 REPORT

`calendar-query`:

- Parse `C:comp-filter` (`VCALENDAR` then `VEVENT`/`VTODO`),
  `C:time-range start/end` in UTC, `C:prop-filter`/`C:param-filter`
  (optional, basic text match), and `C:expand`/`C:limit-recurrence-set`.
- Filter by the recurrence set: a master whose `DTSTART` is outside
  the range but whose occurrence is inside must be returned.  The
  `icalendar` engine expands with a cap (10,000 instances per object,
  100,000 per request); exceeding it is 403 with
  `<C:number-of-matches-within-limits/>`.
- Without `C:expand`, return the stored object bytes unchanged.
- With `C:expand`, return one `VCALENDAR` per object containing one
  `VEVENT`/`VTODO` per instance in the range, each with
  `RECURRENCE-ID`, `DTSTART`, `DTEND`, and the master's other
  properties; `DTSTAMP`/`UID` preserved.  This is what Apple clients
  ask for.
- `C:limit-recurrence-set` is treated like a time-range for the
  returned set; other `limit-*` values are ignored with a log line.

`calendar-multiget`: a list of `D:href`; return 200 propstat with
`getetag` + `calendar-data` for present objects and 404 for missing;
cap 50 hrefs / 4 MiB per request.

`sync-collection`:

- `D:sync-token` empty or absent: return all live objects and a new
  token (initial sync).
- With token `<collection>/<seq>`: return `put` records with
  `seq > token` and `del` records with `seq > token`, as 200 responses
  (with `getetag`) and 404 responses (deletions); end with the new
  `D:sync-token`.
- A token from another collection, a malformed token, or `seq` below
  the snapshot base: 403 with `<D:valid-sync-token/>`; the client does
  a full query.
- `sync-level` must be `1` (or absent); anything else, including
  `infinite`, is 403 with `<D:valid-sync-level/>`.

Reports we do not implement (`free-busy-query`, `principal-search`)
return 403 with `<D:supported-report/>`; they are not advertised in
`supported-report-set`.

### 6.5 PUT, DELETE, MKCALENDAR and conditionals

`PUT`:

- Require `Content-Type: text/calendar` (parameters allowed); 415
  otherwise.
- Body cap 10 MiB (object), 16 MiB (HTTP); 413 above.  The object
  boundary is inclusive: 10 MiB is stored, 10 MiB + 1 byte is 413.
  Only the HTTP front end checks the media type; `Server.put` is the
  store-level API and stays type-agnostic for tests and 9P peers.
- Parse: one `VCALENDAR`, one UID, one component type, `DTSTART` for
  `VEVENT`; UID must match the href basename without `.ics`; 409 with
  `<C:no-uid-conflict/>` otherwise.
- `If-None-Match: *` create only; existing → 412.
- `If-Match: <etag>` replace only if current ETag matches; mismatch →
  412.  `If-Match: *` means exists.
- `If-Unmodified-Since` is ignored with a log line (Last-Modified is
  advisory; ETag is the condition).
- On success, commit through `Caldev.write`, return 201/204 with the
  new `ETag`.

`DELETE`:

- Object: `If-Match` as above; 204; 412 on stale; 404 if absent.
- Collection: recursive delete under the lock; 204; `Depth` ignored;
  the ctag/token advance so clients drop the objects.
- Deleting a collection does not delete the keyfs/authsrv account.

`MKCALENDAR`:

- Parent must exist (409), target must not (405).
- Body may set `displayname`, `supported-calendar-component-set`,
  `calendar-timezone`, `calendar-description`, `calendar-color`,
  `calendar-order`; defaults are `VEVENT,VTODO`, empty timezone.
- Commit a `collections/<name>/meta` and an initial empty state; 201.
  The body is read into `Meta`: displayname, description, timezone,
  color, order and the component set (default `VEVENT`, `VTODO`).
- `MKCOL` is 405; `MKCALENDAR` is the CalDAV way.

`PROPPATCH` on an object is 403 (properties live on collections).

### 6.6 ETag, ctag and sync-token semantics

- **ETag** = `"<sha256-hex>"` of the stored bytes.  Strong; changes on
  any byte change; stable across reads.
- **ctag** = `"<collection>-<seq>"` where `seq` is the highest
  sequence that touched that collection (object put/delete or a
  `meta` record), not the global head.  A client that sees the same
  ctag can skip the query; a change to another collection does not
  move it.
- **sync-token** = `<collection>/<seq>`.  Opaque to clients; our client
  parses the final number for tests.  `seq` is the global sequence at
  the time of the response.  A future front end may wrap it in an
  absolute URL without changing the value.
- **Initial token**: a `sync-collection` with no token returns all
  current objects and a token at the current `seq`.
- **Deletions**: a `del` record after the token yields a 404 response
  for that href in the report.
- **Token expiry**: after compaction, a token below the snapshot base
  gets 403 `valid-sync-token`; the client falls back to
  `calendar-query`.
- **Consistency**: a token is only issued after the log append is
  flushed; a response never contains a change that is not durable.

### 6.7 Auth: exactly two paths

There are two authentication paths, and no more: factotum for
Plan 9/Inferno clients, and one password path (HTTP Basic over TLS)
for clients that speak HTTP.  No Digest, no HA1 block, no nonce state,
and no change to keyfs.

**Path 1: factotum (Plan 9/Inferno, 9P, calsync).**  A Plan 9 or
Inferno client authenticates its Styx connection with its own host
auth (`Auth`/Keyring, factotum/keyfs) as in §3.4; the authenticated id
is the identity.  `calsync` uses a `proto=pass` key from the client's
own factotum for outbound HTTP Basic to a remote server.  There is no
server-side per-user key.

**Path 2: HTTP Basic over TLS (phones, desktops).**  The client sends
`Authorization: Basic base64(user:password)`; calsrv sends the
credential to a local `authsrv` check, which verifies it against the
EXISTING keyfs secret.  keyfs is not changed: no new file, no HA1, no
duplicate credential.  `calsrv` stores no password, no key and no
users file, and never mounts keyfs.

**No userpass RPC exists.**  `.ref` has no `auth_userpasswd`
equivalent.  `logind` is the login(6) certification signer, not a
password check (`.ref/appl/cmd/auth/logind.b:1-6,33`); `keysrv` only
changes a secret (`.ref/appl/cmd/auth/keysrv.b:3-5`); `keyfs` stores
only `name`, `secret`, `expire`, `status`, `failed`
(`.ref/appl/cmd/auth/keyfs.b:33-53,790-860`); `Login` has `secret` and
`same`, not a verify call (`.ref/module/security.m:54-87`).

**Smallest addition: `authsrv`.**  A small local 9P service at
`/mnt/authsrv` exposes one file, `userpasswd`.  It runs as the keyfs
owner (host owner), like `logind`, mounts the keyfs instance that
serves that user, reads `/mnt/keys/<user>/secret`
(`.ref/appl/cmd/auth/logind.b:511`), computes
`Login->secret(user, password)` and compares with `Login->same`
(constant-time, `.ref/module/security.m:87`), accepting the old keyfs
form with `oldsecret`/`secretform`
(`.ref/module/security.m:64-65`).  Keyfs serves only the user that
started it (`.ref/appl/cmd/auth/keyfs.b:327-333`), so this is the only
way for one local service to check all accounts.  `authsrv` returns
only `ok`/`deny`/`throttled` and an account version; it never returns
a secret.  It is local
(no network); calsrv only mounts `/mnt/authsrv`.

**No plaintext at rest.**  calsrv uses the Basic password only for the
local authsrv call; it is not written, logged or cached in plaintext.
`authsrv` reads the existing keyfs secret; it does not store the
password.  A missing account, a failed check or an unavailable authsrv
is 401/503; there is no fallback and no local account file.

**Plain HTTP password login is refused**, including on loopback.
There is no `insecure-auth` flag.  TLS tests use a test P-256
certificate; the Radicale oracle runs plain HTTP with authentication
off on its own port, which is not calsrv.

**Cost and caching.**  Basic pays PBKDF2-HMAC-SHA-384 inside authsrv
(200,000 iterations, `.ref/module/security.m:62`), so calsrv caches a
successful `(user, hash(Authorization))` for 10 minutes (bounded, 256
entries) and keeps the first verified user in the connection's Httpd
session, so later requests on it need no header and are not checked
again.  A header naming another user on that connection is 401.  A password
change bumps an account version returned by authsrv; a cache hit
checks it, so the old credential stops working.  The §8.9 cache checks
the version on every hit, so it skips the password check but not the
version.  Failures are
rate-limited per source and user with `Login->charge`/`cleared`
(`.ref/module/security.m:110-115`), with a delay and a cap.  TLS
keys/certs are files, not keys in the tree; `tls reload` re-reads them.

### 6.8 Limits and errors

- Request/body limits in §5.2; object max 10 MiB; multiget 50/4 MiB;
  query expansion caps 10,000/100,000.
- Errors carry a DAV XML body where the protocol defines one:
  `<D:error>` with `<D:valid-sync-token/>`, `<C:no-uid-conflict/>`,
  `<C:number-of-matches-within-limits/>`,
  `<D:cannot-modify-protected-property/>`.
- 500 for a damaged collection; the rest of the server keeps serving.
- No stack trace, file path or account name in a response; details go
  to the server log.
- Every request logs method, target, status, bytes, user (if known),
  duration and remote; bodies are not logged.

### 6.9 Scheduling

RFC 6638 (`schedule-inbox-URL`, `schedule-outbox-URL`, `iTIP`) is out
of scope.  Those properties are absent (404 propstat), so Apple clients
turn off invitations and still sync calendars.  No `calendar-auto-schedule`
in `DAV`.  This is revisited only if a target client cannot work
without it.

---

## 7. Target client quirks

These are the behaviours `calsrv` must satisfy.  "Must work without" is
a hard requirement; "uses" is an optimization we support.

| Client | Discovery and sync | Must work without | Quirks to satisfy |
|---|---|---|---|
| **DAVx5** (Android) | `/.well-known/caldav`; principal and home; RFC 6578 `sync-collection` when a token is advertised; `calendar-multiget` | `sync-collection` (falls back to ctag + `calendar-query`) | `PROPFIND Depth: 0` on the collection for `current-user-principal`; `resourcetype` must be `<D:collection/>` + `<C:calendar/>`; `supported-calendar-component-set` decides event vs task; `PROPPATCH` displayname/color; stable ETags and 412 handling; 301 on `.well-known` |
| **Thunderbird** | `.well-known`; principal/home; ctag + `calendar-query`; `calendar-multiget` | `sync-collection` (ctag is the baseline) | `calendar-query` with `time-range` must return recurring masters whose occurrences overlap, not only masters with `DTSTART` inside; `MKCALENDAR`; `PROPPATCH` displayname/color; 207 multistatus; Basic auth; no HTML error pages |
| **iOS/macOS Calendar** | `.well-known`; principal/home; `calendar-user-address-set`; ctag + `calendar-query`; `calendar-multiget` | `sync-collection`; scheduling | `calendar-query` with `C:expand` and `C:limit-recurrence-set` must return occurrences, not just masters; `calendar-color`/`calendar-order` via PROPPATCH; `supported-calendar-component-set`; absence of `schedule-inbox-URL`/`schedule-outbox-URL` must be a clean 404 propstat, not 500; 301 on `.well-known`; `Depth: 1` PROPFIND |

Common to all: XML namespaces (`DAV:`, `urn:ietf:params:xml:ns:caldav`,
`http://calendarserver.org/ns/`, `http://apple.com/ns/ical/`), 207
multistatus, `text/calendar; charset=utf-8`, strong ETags,
`If-Match`/`If-None-Match`, 412, 404 for deleted hrefs in a sync
report, 403 `valid-sync-token`, and no dependency on an external
service.

Real-client smoke tests are later (§13.7); until then, representative
request traces are fixtures.

---

## 8. Modules and interfaces

```
module/icalendar.m      appl/lib/icalendar.b
module/tz.m             appl/lib/tz.b
module/caldev.m         appl/lib/caldev.b
module/httpd.m          appl/lib/httpd.b
module/webdav.m         appl/lib/webdav.b
module/calsrv.m         appl/lib/calsrv.b
module/authhttp.m       appl/lib/authhttp.b
module/styxauth.m       appl/lib/styxauth.b
module/caldev9p.m       appl/lib/caldev9p.b
module/caldav.m         appl/lib/caldav.b
module/calsync.m        appl/lib/calsync.b
module/xmlutil.m        appl/lib/xmlutil.b
module/authsrv.m        appl/lib/authsrv.b (client and service)
                        appl/cmd/auth/authsrv.b
                        appl/cmd/caldev.b
                        appl/cmd/calsrv.b
                        appl/cmd/calsync.b
                        t/*_test.b
lib/tzdata
lib/tzdata.version
```

Installed: `/dis/lib/*.dis`, `/dis/caldev.dis`, `/dis/calsrv.dis`,
`/dis/calsync.dis`, `/module/*.m`, `/lib/tzdata`.

### 8.1 `icalendar.m`

Parser, serializer, recurrence engine.  Same interface as the earlier
design; epoch is `big`.

```limbo
Icalendar: module
{
	PATH: con "/dis/lib/icalendar.dis";

	Param: adt { name, value: string; };
	Prop: adt {
		name:	string;
		params:	list of ref Param;
		value:	string;		# unfolded, escapes kept
		raw:	string;		# whole unfolded line, or nil
		line:	int;
		text:	fn(p: self ref Prop): string;
		param:	fn(p: self ref Prop, name: string): string;
	};
	Comp: adt {
		name:	string;
		props:	list of ref Prop;
		kids:	list of ref Comp;
		get:	fn(c: self ref Comp, name: string): ref Prop;
		all:	fn(c: self ref Comp, name: string): list of ref Prop;
	};
	Cal: adt { root: ref Comp; };

	DkDate, DkLocal, DkUtc, DkFloating: con iota;
	Stamp: adt {
		kind:	int;
		sec:	big;
		y, mo, d, h, mi, s: int;
		tzid:	string;
	};
	Rrule: adt {
		freq, interval, count, wkst: int;
		until:	ref Stamp;
		bysec, bymin, byhour:	array of int;
		byday:	array of (int, int);
		bymday, byyday, byweekno, bymonth, bysetpos: array of int;
	};
	Instance: adt {
		uid, recur, summary, location, status, tzid: string;
		start, end:	big;
		allday:	int;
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

Unknown properties survive through `raw`; an edit clears `raw` and the
serializer rebuilds from name/params/value, refolding at 75 octets.
`parse` accepts CRLF, LF and a UTF-8 BOM before `BEGIN:`; `serialize`
emits CRLF and never splits a UTF-8 sequence.  `BYSETPOS` is applied after the other `BY*` rules and
before the `DTSTART` filter (RFC 5545 §3.3.10).  `UNTIL` is inclusive;
`COUNT` counts the generated set before `EXDATE`.  `RDATE` accepts
`PERIOD`; if both `DTEND` and `DURATION` are present, `DTEND` sets the
length and `DURATION` is ignored (recorded as a warning in the design,
not a parse error).  Expansion is
bounded by `limit` and returns an error, not a hang.  `expand`
resolves each component's `TZID` through `Tz->zone`; embedded
`VTIMEZONE` wins; the `zone` argument is for floating times and the
final fallback.

### 8.2 `tz.m`

```limbo
Tz: module
{
	PATH: con "/dis/lib/tz.dis";

	Transition: adt { at: big; off: int; isdst: int; abbr: string; };
	Civil: adt { y, mo, d, h, mi, s, wday, yday, off: int; abbr: string; };
	Zone: adt {
		name:	string;
		trans:	array of ref Transition;
		tail:	string;
		local2utc: fn(z: self ref Zone, y, mo, d, h, mi, s, fold: int): (big, string);
		utc2local: fn(z: self ref Zone, t: big): (ref Civil, string);
		offset:    fn(z: self ref Zone, t: big): int;
	};
	zone:	fn(name: string): (ref Zone, string);
	new:	fn(name: string, trans: array of ref Transition, tail: string): ref Zone;
	utc:	fn(): ref Zone;
	version: fn(): string;
	setpath: fn(path: string): string;
}
```

`fold=0` is the first of two ambiguous instants.  A nonexistent
spring-forward time uses the offset before the gap (`02:30` displays
as `03:30`); the original `DTSTART` text stays in the object.  All-day
is a local date; `DTEND` is exclusive; day boundaries are computed
from actual instants (23/25-hour days).

### 8.3 `caldev.m`

Store and views.  `calsrv`, `caldev` and `calsync` all use this; no
one writes the log directly.

```limbo
Caldev: module
{
	PATH: con "/dis/lib/caldev.dis";

	KEvent, KTask: con iota;

	Meta: adt {
		displayname, description, color, order, timezone: string;
		comps:	list of string;	# "VEVENT", "VTODO"
	};
	Entry: adt {
		collection, uid, etag: string;
		seq, mtime:	big;
		size:	int;
	};
	Change: adt { collection, uid, etag: string; seq, mtime: big; deleted: int; };
	State: adt {
		root:	string;
		lastseq:	big;
		base:	big;		# snapshot base; older tokens are refused
		today:	string;		# calendar view date, -T in tests
		shown:	array of string;	# display collections; nil: all
		live:	list of ref Entry;
	};
	Store: adt { root: string; st: ref State; };

	initstore:	fn(root: string): (ref Store, string);
	setday:	fn(s: ref Store, day: string): string;
	encuid:		fn(uid: string): string;
	decuid:		fn(name: string): string;
	validuid:	fn(uid: string): int;
	setdisplay:	fn(s: ref Store, names: array of string): string;
	display:	fn(s: ref Store): array of string;
	collections:	fn(s: ref Store): array of string;
	reload:	fn(s: ref Store): string;
	head:		fn(s: ref Store): big;
	lookup:	fn(s: ref Store, coll, uid: string): (ref Entry, string);
	ls:		fn(s: ref Store, coll: string): (array of ref Entry, string);
	changes:	fn(s: ref Store, coll: string, seq: big): (array of ref Change, string);
	read:		fn(s: ref Store, coll, uid: string): (array of byte, string);
	write:		fn(s: ref Store, coll, uid: string, data: array of byte): (ref Entry, string);
	remove:	fn(s: ref Store, coll, uid: string): (big, string);
	meta:		fn(s: ref Store, coll: string): (ref Meta, string);
	setmeta:	fn(s: ref Store, coll: string, m: ref Meta): string;
	delmeta:	fn(s: ref Store, coll: string): string;
	compact:	fn(s: ref Store): string;
	gc:		fn(s: ref Store, grace: big): string;

	index:	fn(s: ref Store): array of byte;
	day:	fn(s: ref Store, date: string): array of byte;
	status:	fn(s: ref Store): string;
	dayjson:fn(s: ref Store, date: string): array of byte;
	range:	fn(s: ref Store, from, t1: string): array of byte;
	taskindex: fn(s: ref Store): array of byte;
	taskday: fn(s: ref Store, date: string): array of byte;
	taskuids: fn(s: ref Store): array of string;
}
```

`len`, `list` and `open` are Limbo keywords, so the interface uses
`size`, `ls` and `initstore`.  Collection and UID arguments are one
path component: no `/`, no `.`/`..` or leading `.`, no NUL/control,
at most 255 bytes; a UID read from the body is checked the same way.
The store state (`lastseq`, live entries, root) lives in each `Store`,
not in a module global, so one process may open several stores.
`write` takes the lock, assigns `seq`,
writes the immutable object,
appends the log, returns the new entry.  It refuses an object over
10 MiB or a UID that does not match the filename; callers add their
own protocol checks.  `remove` appends a `del`.  `setmeta` appends a
`meta` record and updates the metadata file.  `changes` replays object
`put`/`del` records after `seq` for one collection (`meta` advances
the ctag but yields no href).  `head` is the last assigned sequence.
`compact` snapshots and truncates; `gc` removes unreferenced versions
older than `grace`.

### 8.4 `httpd.m`

The full interface is in §5.2.  It knows nothing about DAV; it parses
HTTP/1.1 requests and calls one `Handler.serve`.  The TLS side is
configuration and loading: `Tlsconf` holds the certificate and key file
names, the validated ALPN list, and after `tlsload` the DER chain and
the P-256 scalar.  `alpnparse` reads a comma-separated preference list,
`alpnselect` takes the server's first protocol the client also offers,
and `tlsconf` refuses a missing name, a bad list or any protocol other
than `http/1.1` without opening a file.  `tlsload` adds the file read
(1 MiB cap), `pemblocks`, `p256key` and `checkserver`; it creates no
socket.  The §5.5 TLS design says how `Tls->server` will use the result.
The accept side is also here: `servetls` announces, `accepttls` (or
`accepttlsconf` with a caller's `Conf`) runs the accept loop on an
existing announcement, and each accepted fd goes to `Tls->server` in
its own process group under the handshake watchdog; `serveio` then runs
the HTTP loop over the `Tls->Conn`.  It also starts an `idletimer`
around each blocking read: `Limits.idle` without a byte ends that
connection's group.  `Conf` is the per-listener cell
read for each new connection; `tlsupdate(c, newconf)` swaps it, so a
reload affects only connections accepted after the swap.  `Session` is
the per-connection state: `serveio` makes one and puts it in every
request, and the front end sets `user` after the first verified
credential.  It is not a cache: `authhttp` still holds the timed cache.

### 8.5 `webdav.m`

HTTP-independent WebDAV dispatch: request path and depth, property
lookup, multistatus construction, conditionals, error XML.  It is
shared by `calsrv` and could serve a plain WebDAV collection later.

```limbo
Webdav: module
{
	PATH: con "/dis/lib/webdav.dis";

	Prop: adt { ns, name: string; };
	Status: adt { code: int; reason: string; };
	Result: adt {
		href:	string;
		status:	Status;
		props:	list of (Prop, string);	# value, or nil for 404
		body:	array of byte;
	};

	multistatus:	fn(rs: array of ref Result): array of byte;
	error:		fn(code: int, ns, name: string): array of byte;
	parse_propfind:	fn(body: array of byte): (list of ref Prop, int, string);
	parse_depth:	fn(h: string): int;
	etag:		fn(data: array of byte): string;
	match:		fn(ifmatch: string, etag: string): int;
}
```

### 8.6 `calsrv.m`

CalDAV semantics over `Caldev`.  The first slice is the object write
path with no socket: `put`, `get` and `delete` take a path, return a
`Response`, and the tests call them directly.  An HTTP front end and
REPORT/PROPFIND follow.

```limbo
Calsrv: module
{
	PATH: con "/dis/lib/calsrv.dis";

	Header: adt { name, value: string; };
	Response: adt {
		status:	int;
		headers:	list of ref Header;
		body:	array of byte;
	};

	Server: adt {
		store:	ref Caldev->Store;
		base:	string;

		get:	fn(s: self ref Server, user, path: string): ref Response;
		put:	fn(s: self ref Server, user, path: string, body: array of byte,
			   ifmatch, ifnonematch: string): ref Response;
		delete:	fn(s: self ref Server, user, path, ifmatch: string): ref Response;
		options:	fn(s: self ref Server, user: string): ref Response;
		propfind:	fn(s: self ref Server, user, path: string,
				   depth: int): ref Response;
		mkcalendar:	fn(s: self ref Server, user, path: string,
				   body: array of byte): ref Response;
		report:	fn(s: self ref Server, user, path: string,
			   body: array of byte): ref Response;
		proppatch:	fn(s: self ref Server, user, path: string,
				   body: array of byte): ref Response;
	};

	open:	fn(root, base: string): (ref Server, string);
	hdr:	fn(r: ref Response, name: string): string;
	basicuser:	fn(hdr: string): (string, string, int);
	loadacl:	fn(root: string): (ref Acl, string);
	bind:	fn(a: ref Acl, user, path, method: string): int;
	Front: adt {
		srv:	ref Server;
		acl:	ref Acl;
		verify:	ref fn(user, pass: string): int;
		serve:	fn(f: self ref Front, r: ref Httpd->Request): ref Httpd->Response;
	};
	front:	fn(srv: ref Server, acl: ref Acl,
		   verify: ref fn(user, pass: string): int): ref Front;
	frontauth:	fn(srv: ref Server, acl: ref Acl,
			   authsrvaddr: string): ref Front;

	# Start a TLS listener: store, ACL, authsrv and PEM loading, then
	# Httpd.servetls.  Returns the error and the announced address.
	servetls:	fn(addr, root, base, authsrvaddr,
			   certfile, keyfile, alpn: string, handshake: int):
				(string, string);
	Config: adt {
		addr, root, base, authsrv:	string;
		certfile, keyfile, alpn:	string;
		handshake:	int;
	};
	config:	fn(path: string): (ref Config, string);
	servetlsconfig:	fn(c: ref Config): (string, string);
	# hang up the listeners started by servetls
	stoptls:	fn();
}
```

`/calendars/local/<collection>/<uid>.ics` is parsed; the UID is
percent-decoded.  `get` returns 200 with `text/calendar` and `ETag`;
`put` is 201 create / 204 replace with the new `ETag`, 412 for
`If-None-Match: *` on an existing object, for `If-Match` mismatch, or
for `If-Match: *` on a missing one, 409 for a UID/filename mismatch, 413
for an oversize body, 400 for another store rejection.  `delete` is 204,
412 on a stale `If-Match`, 404 when absent.  `hdr` compares names
case-insensitively.  No socket is opened by the method layer;
`servetls` is the entry point: it opens the store, loads the ACL and the
TLS pair, builds the authsrv-backed Front, announces, and hands the
connection to `Httpd.accepttlsconf`; `stoptls` hangs up the listeners it
started.

`options` returns 200 with `Allow`, `DAV: 1, calendar-access` and
`MS-Author-Via`.  `propfind` (Depth 0 or 1) returns 207 with the
collection's `resourcetype`, `displayname`, component set, ctag and
sync token, and for Depth 1 each object's href, `getetag`, content type
and length.  `mkcalendar` creates collection metadata (201) and is 405
if it exists.  `report` handles `calendar-query` and `sync-collection`.  A
`calendar-query` applies the `VEVENT`/`VTODO` component filter, a
`prop-filter` with an optional case-insensitive `text-match`, a
`param-filter` with its own text-match, and a UTC `time-range`; objects
whose recurrence set does not overlap are omitted.  A recurrence set
over 10,000 instances for one object or 100,000 for the request is 403
with `number-of-matches-within-limits`.  `C:expand` (with a range)
returns one VCALENDAR per object containing one component per instance
with `RECURRENCE-ID`, `DTSTART`, `DTEND`, summary, location and status.
A malformed or reversed range is 400.  `proppatch` applies `D:set` and
`D:remove` independently for displayname, calendar-description,
calendar-color, calendar-order and calendar-timezone through
`Caldev.setmeta`, preserving properties not named in either block, and
returns 207; a protected property such as getetag or sync-token is 403
with `cannot-modify-protected-property`, and the change appears in a
later PROPFIND.  `sync-collection`: an empty token lists all live
objects; `<collection>/<seq>` returns changes after `seq`, with 404
responses for deletions and a new token.  A malformed token, a token
for another collection, or a sequence below the snapshot base is 403
with `<D:valid-sync-token/>`; the store is reloaded before comparing, so
an external compaction is seen.  `delete` on a collection
removes every object and its metadata.  The request body is read only
for the report kind, displayname, sync token, component filter, time
range, expand and PROPPATCH properties; an HTTP front end is still
absent.  The front end is `Calsrv.Front`: it decodes Basic, calls the
injected `verify(user,password)` (a stub in tests, `authhttp->check` in
`frontauth`), applies `bind`, rewrites `/calendars/<user>/...` to the
local store path, calls the method and converts the Response to an
Httpd Response.  Before the collection paths it serves the unauthenticated
`/.well-known/caldav` redirect, `PROPFIND /` with
`current-user-principal`/`principal-URL`, and
`PROPFIND /principals/<user>/` with `calendar-home-set` and the user
address; a principal for another user is 404.  `basicuser`,
`loadacl` and `bind` are the pure auth-binding helpers.  Request limits,
connection reuse and TLS are in §5.5; the front end is exercised through
in-process pipes, with no listener.

### 8.7 `caldav.m` (client)

The client used by `calsync` and by the tests.  It is not in the
server's request path.

```limbo
Caldav: module
{
	PATH: con "/dis/lib/caldav.dis";

	Collection: adt { name, url, key: string; };
	Cred: adt { user, pass: string; };
	Change: adt { href, etag: string; deleted: int; };
	Item: adt { href, etag: string; data: array of byte; };
	Info: adt { url, displayname, ctag, token: string; };

	Client: adt {
		col:	ref Collection;
		cred:	ref Cred;		# for reauthentication
		ms:	int;			# whole-exchange deadline
		auth:	string;			# Authorization header value
		discover:	fn(c: self ref Client): (string, string);
		calendars:	fn(c: self ref Client): (array of ref Info, string);
		query:		fn(c: self ref Client, comp: string): (array of ref Change, string);
		queryrange:	fn(c: self ref Client, comp, start, end: string,
				   expand: int): (array of ref Item, string);
		multiget:	fn(c: self ref Client, hrefs: array of string): (array of ref Item, string);
		sync:		fn(c: self ref Client, token: string): (array of ref Change, string, string);
		get:		fn(c: self ref Client, href: string): (ref Item, string);
		put:		fn(c: self ref Client, href: string, data: array of byte,
				   ifmatch: string): (string, string);
		putexists:	fn(c: self ref Client, href: string,
				   data: array of byte): (string, string);
		delete:		fn(c: self ref Client, href, ifmatch: string): string;
	};
	open:	fn(col: ref Collection, cred: ref Cred, ms: int): (ref Client, string);
	Eok, Eoffline, Eauth, Econflict, Eparse, Eproto, Estorage: con iota;
	errclass: fn(err: string): int;
}
```

`put`'s `ifmatch` is the header value: `*` means `If-None-Match: *`
for create; anything else is `If-Match`; empty means no condition.
`putexists` is the other direction, `If-Match: *`: replace only if the
object exists, otherwise `Econflict`.  HTTP authentication is Basic by
default; a 401 with a `Digest` challenge is retried once with an RFC
7616 response using MD5 or SHA-256 and `qop` `auth` or `auth-int`
(preferring `auth`), with `algorithm=` echoing the choice.  `-sess`
variants are not implemented.
`put` returns the ETag the server reports for the stored object.
`delete` takes the same `If-Match` value.  `queryrange` adds `C:time-range` (UTC `YYYYMMDDTHHMMSSZ`) inside the
component filter; with `expand` it also sends RFC 4791 9.9
`C:expand`, and the server returns one component per instance in the
range.  `expand` without both bounds is `Eparse`; the returned bytes are
the server's, unmodified.

`sync` sends the token
verbatim (empty for the initial sync), returns the server's new token,
and marks objects missing from the collection as `deleted`; a 403 on a
token is `Eparse`, so the caller falls back to a full `query`.

Errors are strings whose prefix names the class: `offline:` (no
connection or timeout), `auth:` (401/403), `conflict:` (409/412),
`parse:` (bad URL, XML or sync token), `storage:` (404/405/413/415/5xx)
and, for anything else, protocol.  A 403 whose body carries
`<valid-sync-token/>` is `parse:` (the caller does a full query); any
other 401/403 is `auth:`.  `errclass` reads the prefix; the empty
string is `Eok`.  The client reads multistatus with a small
namespace-insensitive scanner for now; `xmlutil` replaces it when the
server needs the strict parser.

### 8.8 `xmlutil.m`

Strict, namespace-aware XML tree parser and writer.  `Xml` is
insufficient (§9.2), so this is ours.

```limbo
Xmlutil: module
{
	PATH: con "/dis/lib/xmlutil.dis";

	Node: adt {
		ns, name:	string;
		attrs:	list of (string, string);	# (ns|name, value)
		kids:	list of ref Node;
		text:	string;
	};
	parse:	fn(data: array of byte, maxdepth, maxnodes: int): (ref Node, string);
	find:	fn(n: ref Node, ns, name: string): ref Node;
	findall:fn(n: ref Node, ns, name: string): list of ref Node;
	textof:	fn(n: ref Node): string;
	esc:	fn(s: string): string;
	elem:	fn(ns, name: string, attrs: list of (string, string),
		   kids: list of string): string;
	doc:	fn(root: string): string;
}
```

Limits: 8 MiB input, depth 64, 100,000 nodes.  DOCTYPE with an internal
subset is rejected (no external entities, no XXE).  Numeric character
references are encoded to UTF-8, not one byte.  Unbound prefixes are
errors.  The writer declares namespaces at the root and escapes text
and attributes.

### 8.9 `authhttp.m`

HTTP Basic verification through the local authsrv.  Isolated so both
the server and tests use one verifier.

```limbo
Authhttp: module
{
	PATH: con "/dis/lib/authhttp.dis";

	Result: adt { user, err: string; };

	init:	fn(authsrvaddr: string): string;
	# header is the Authorization value
	authorize: fn(header: string): Result;
	# the two fields after Basic decoding
	check:	fn(user, pass: string): Result;
	# the Basic challenge
	challenge: fn(): (string, string);
	# a clock for tests; nil restores the system clock
	setclock: fn(now: ref fn(): int);
}
```

`authorize` parses Basic, calls `Authsrv.userpasswd`, and returns the
user; it never reads keyfs.  The Basic credential is used for the call
and not persisted or logged; the verified
`(user, hash(Authorization))` cache lives here.  A missing authsrv or a
denied check is an error; there is no fallback.

Implemented: `check` hashes `user\npassword` with SHA-256 and looks the
digest up in a 256-entry list held for ten minutes.  A hit asks
`Authsrv.version` for the account version; if it matches, the user is
returned without running the password check.  A changed version or an
expired entry drops the entry and verifies normally.  Only successes
are cached; failures, a missing authsrv and a denied check are still
errors.  `setclock` lets the tests move time across the ten minutes;
production uses `Daytime`.  `authorize` decodes Basic first;
`Calsrv.frontauth` wires `check` into a Front, and tests can still
inject a stub `verify`.  The per-connection user for a connection's
lifetime belongs to the front end, not this per-call module.

### 8.10 `styxauth.m`

The authenticated 9P listener used by `caldev -l`.

```limbo
Styxauth: module
{
	PATH: con "/dis/lib/styxauth.dis";

	# serve one accepted connection; user is the authenticated id, or
	# nil under auth=0.  It owns fd until it returns.
	listen:	fn(addr: string,
		   serve: ref fn(fd: ref Sys->FD, user: string): string): string;
	listenaddr:	fn(addr: string,
		   serve: ref fn(fd: ref Sys->FD, user: string): string):
			(string, string);
	init:	fn(keyfile: string, algs: list of string, auth: int): string;
	settimeout:	fn(sec: int);
	setlimits:	fn(fails, locksecs: int);
}
```

`init` loads the server key with `Auth->key` (a path becomes
`key=<path>`); `listen` announces, accepts, runs `Auth->server`
(`.ref/module/security.m:123`, `.ref/appl/lib/auth.b:83`) on each
connection, and calls `serve` with the authenticated fd and id.  The
client's `Tattach.uname` is not trusted.  `setid=0` is deliberate: the
single-user store has no per-user file authority to switch to; the
`store/acl` checks in §4 enforce read/write per collection, and when
per-user file ownership exists, `Auth->server` gets `setid=1` and the
id from `/dev/user`.
`auth=0` is the loopback `-A` test mode.

The handshake is cut at 10 s by default (`settimeout`): a client that
opens the connection and sends nothing is killed with its process
group, so it cannot hold a handler.  Failed handshakes from one source
are counted in a per-listener state process; after 10 (default,
`setlimits`) that source is refused for 60 s, matching the authsrv/keyfs
lockout.  The counters are not module globals because each connection
handler is a separate process.  `listenaddr` returns the announced
local address for tests, which use `tcp!127.0.0.1!0` rather than a fixed
port.

### 8.11 `caldev9p.m`

The client side of the 9P transport, used by `calsync` and the
two-machine test.

```limbo
Caldev9p: module
{
	PATH: con "/dis/lib/caldev9p.dis";

	Mount: adt {
		addr, keyspec, alg: string;
		auth:	int;		# 0: no Auth, loopback tests
	};
	mount:	fn(m: ref Mount, mntpt: string): string;
	unmount: fn(mntpt: string): string;
}
```

`mount` dials, and with `auth` calls `Auth->key(keyspec)` and
`Auth->client(alg, ai, fd)` (`.ref/module/security.m:123`,
`.ref/appl/lib/auth.b:416`) before `sys->mount`.  The mounted tree is
the remote `caldev`; reads/writes go through the remote validation and
store lock exactly as local ones.

### 8.12 `authsrv.m` (new, small)

The local check service calsrv uses; it is the smallest addition because
`.ref` has no userpass RPC (§6.7).

```limbo
Authsrv: module
{
	PATH: con "/dis/lib/authsrv.dis";

	Ok, Deny, Throttled: con iota;
	Reply: adt { status: int; version: big; why: string; };

	init:	fn(addr: string): string;
	userpasswd: fn(user: string, password: array of byte): Reply;
	# service side: post userpasswd at addr, serving the keyfs tree
	post:	fn(addr, keydb: string): string;
}
```

`userpasswd` computes `Login->secret(user, password)` and compares with
the existing keyfs secret via `Login->same`.  It returns no secret.
The service runs as the keyfs owner (host owner), like `logind`, so
keyfs serves it all accounts
(`.ref/appl/cmd/auth/keyfs.b:327-333`); calsrv never mounts keyfs.  It
is local (`/mnt/authsrv`, 9P, no network) and rate-limits with
`Login->charge`/`cleared`.

Implemented: `post` binds `#s` over the address directory, posts
`userpasswd`, and serves one request per open by fid.  A request is
`user\npassword\n`; a reply is `ok <version>`, `deny [why]` or
`throttled <seconds>`.  `version <user>\n` asks only for the version,
without a password and without counting an attempt.  `charge` runs
before the account is examined
(a missing fail file is closed, not open); `cleared` runs on success.
The service reads `<keydb>/<user>/status`, `expire` and `secret`,
refuses disabled and expired accounts, accepts the old secret form with
`oldsecret` and writes the new form back, and reports the version as a
32-bit FNV-1a hash of the secret, so it changes exactly when the secret
does.  `appl/cmd/auth/authsrv.b` is the command (`-m addr`, `-k keydb`);
the service logic lives in the library so tests post it in process.

`t/authsrv_test.b` builds a plain keyfs tree with `Login->secret` (and
`oldsecret` for one account) and checks right, wrong, unknown, bad-name,
disabled, expired, old-form upgrade, version lookup and change, and the
lock after ten failures.  It creates `/keydb` in the test root and
removes `loginfail` first, so a run does not inherit a lock.

### 8.13 `calsync.m` (sync layer)

One federation link between a local `Caldev` collection and one
`Caldav` client.  The command uses it; so do the tests.

```limbo
Calsync: module
{
	PATH: con "/dis/lib/calsync.dis";

	Result: adt {
		pulled, pushed, deleted, removed, conflicts: int;
		token: string;
	};
	Sync: adt {
		store:	ref Caldev->Store;
		client:	ref Caldav->Client;
		name, coll:	string;
		token:	string;
		cursor:	big;
		base:	list of (string, string);	# uid, remote ETag
	};
	open:	fn(st: ref Caldev->Store, cl: ref Caldav->Client,
		   name, coll: string): (ref Sync, string);
	run:	fn(s: ref Sync): (ref Result, string);
}
```

`run` pulls first: `Caldav.sync` gives the remote changes, their
bodies come from one `calendar-multiget`, and only then are they
written locally, so a transport failure leaves the token unchanged.
Remote hrefs are URL paths, so the UID is percent-encoded there
(`a%20b%25%C3%A9.ics`) and decoded to the raw local UID
(`a b%é`); the same encoding builds the href for a push, get or
delete.  A UID containing `/` cannot be one CalDAV path segment:
Radicale answers 403 to `%2F`, so such an object stays local and is
reported rather than silently half-synced.  An invalid saved token is
`Eparse` and `run` does a full `sync("")`; Radicale's initial sync
reports tombstones as well as live objects, so a remote deletion made
while the token was stale still removes the local object.
Then local log records after `cursor` are pushed with `If-Match` (or
`If-None-Match: *` for a new object), and local deletes with
`If-Match`.  A conflict (412, or a local object that changed while the
remote did) keeps the losing local body under
`federation/conflict/<name>/<uid>.<seq>.ics` and the server's body
wins locally; a remote delete of a locally changed object also saves
the body.  `token`, `cursor` and the `uid -> ETag` base are saved in
`federation/<name>/state`; each run appends one line to
`federation/<name>/log`.  Counts in `Result`: `pulled` and
`removed` are remote changes applied locally, `pushed` and `deleted`
are local changes applied remotely.

---

## 9. Infernode facilities: verified, used, missing

All cited paths are under `.ref/`.

### 9.1 Verified and used

| Facility | Interface | Implementation | Installed | Use |
|---|---|---|---|---|
| TCP listener | `.ref/module/sys.m:121,141` | emu | built in | `sys->announce`, `sys->listen`, `Connection` (`.ref/module/sys.m:52`) |
| Listener pattern | `.ref/appl/cmd/listen.b:233-250,366` | same | same | accept loop, per-source slots |
| Deadlines | `.ref/appl/cmd/listen.b:434-459` | same | same | watchdog + `/prog/<pid>/ctl` kill |
| TLS server | `.ref/module/tls.m:152-183` | `.ref/appl/lib/crypt/tls.b` | `.ref/infernode-bin/dis/lib/crypt/tls.dis` | HTTPS, TLS 1.3, P-256 cert, ALPN |
| 9P auth | `.ref/module/security.m:121-130` | `.ref/appl/lib/auth.b:83,416` | `.ref/infernode-bin/dis/lib/auth.dis` | `Auth->server`/`client`, Keyring certificates, authenticated Styx |
| Keyfile | `.ref/appl/cmd/auth/createsignerkey.b` | same | `.ref/infernode-bin/dis/auth/createsignerkey.dis` | server key for `caldev -l` |
| Factotum pass key | `.ref/appl/cmd/auth/factotum/proto/pass.b:17-30` | `.ref/appl/cmd/auth/factotum/factotum.b` | `.ref/infernode-bin/dis/lib/factotum.dis` | `calsync` outbound only |
| Keyfs secret | `.ref/appl/cmd/auth/keyfs.b:33-53,790-860` | same | `.ref/infernode-bin/dis/auth/keyfs.dis` | system account secret (not read by calsrv) |
| Login secret | `.ref/module/security.m:54-87` | `.ref/appl/lib/login.b:450-520` | `.ref/infernode-bin/dis/lib/login.dis` | authsrv check; `same` compare |
| Logind key read | `.ref/appl/cmd/auth/logind.b:511` | same | `.ref/infernode-bin/dis/auth/logind.dis` | pattern for reading `/mnt/keys/<user>/secret` |
| Keyring | `.ref/module/keyring.m:176-198` | C builtin `$Keyring` | built in | SHA-256 ETags |
| Base64 | `.ref/module/encoding.m:3-8` | `.ref/appl/lib/encoding/base64.b` | `.ref/infernode-bin/dis/lib/encoding/base64.dis` | Basic auth |
| URL | `.ref/module/url.m:13-33` | `.ref/appl/lib/url.b` | `.ref/infernode-bin/dis/lib/url.dis` | request target, hrefs |
| Styx server | `.ref/module/styxservers.m:1-113` | `.ref/appl/lib/styxservers.b` | `.ref/infernode-bin/dis/lib/styxservers.dis` | `caldev` |
| JSON | `.ref/module/json.m:1-50` | `.ref/appl/lib/json.b` | `.ref/infernode-bin/dis/lib/json.dis` | `day/`/`range/` parse/validate in tests |
| Testing | `.ref/module/testing.m:1-80` | `.ref/appl/lib/testing.b` | `.ref/infernode-bin/dis/lib/testing.dis` | assertions |
| Test runner | `.ref/appl/cmd/limbtest.b:200-260` | same | `.ref/infernode-bin/dis/limbtest.dis` | `*_test.dis`, non-zero on failure |

### 9.2 Missing, and how each is filled

1. **HTTP server.**  No server in `.ref`: `module/web.m` is
   `readurl`/`posturl`, `appl/lib/web.b` is a client, `appl/cmd/webfs.b`
   is a client filesystem, `webclient` is a client.  Fill:
   `httpd.m`/`.b` (§5).

2. **CalDAV/WebDAV server.**  `.ref/appl/cmd/calendar9p.b` is a
   scaffold; its own comments say the CalDAV wiring is a "next pass"
   (`.ref/appl/cmd/calendar9p.b:22-30`,
   `.ref/appl/cmd/calendar9p.b:594-680`), and it has no HTTP, auth or
   XML.  Fill: `webdav.m` + `calsrv.m` (§6, §8).

3. **iCalendar.**  No parser, recurrence engine or serializer in
   `.ref/module` or `.ref/appl` (searched `VEVENT`, `iCalendar`,
   `RRULE`; only the scaffold and an RFC 3339 mention).  Fill:
   `icalendar.m`/`.b` (§8.1).

4. **Time zones.**  No IANA tzdata, no zone parser.  `daytime` reads
   `/env/timezone` or `/locale/timezone` and supports one standard
   offset, one DST offset and fixed DST intervals
   (`.ref/appl/lib/daytime.b:216-262`); the emu root has no `/locale`.
   Fill: `lib/tzdata` + `tz.m` (§10).  The tzdata source itself is
   **not** in `.ref` (report: no `/lib/tzdata`, no zoneinfo tree).

5. **XML namespaces, tree, writer, XXE safety.**  `module/xml.m` is a
   pull parser (`:3-79`) with no namespace resolution (`:33-43`), no
   writer, no empty-element distinction (`Start` and `Empty` both
   become `Item.Tag`, `.ref/appl/lib/xml.b:140-160`), and numeric
   entity decoding to one byte (`.ref/appl/lib/xml.b:592-601`).  Fill:
   `xmlutil.m`/`.b` (§8.8).

6. **HTTP auth.**  Client-side `webclient` has no `Authorization`
   handling.  `.ref` has no `auth_userpasswd` RPC (see §6.7): `logind`
   is a signer, `keysrv` only changes secrets, and keyfs has no check
   operation and is not changed.  Fill: the small `authsrv` check
   service (§8.12); calsrv uses only `authhttp`/`authsrv`.

7. **No rename-over-existing.**  `Sys` has no call that renames over a
   target (`.ref/module/sys.m:127-163`); `mv` removes then `wstat`s
   (`.ref/appl/cmd/mv.b:96-100`).  Fill: append-only immutable objects
   + log (§3.2), no rename for objects; small files use temp +
   `fwstat` + `wstat`.

8. **No process spawn from Limbo.**  `Sys` has no fork/exec
   (`.ref/module/sys.m:121-162`).  Fill: `calsrv`, `caldev`,
   `calsync` are launched by the namespace owner/rc/`localcron`;
   `httpd` uses `spawn` for connection Progs, not OS processes.

9. **No time arithmetic in `daytime` for our range.**  `Daytime.Tm`
   uses `int` epoch and `tm2epoch` returns `int`
   (`.ref/module/daytime.m:5-16,45-52`), with the Y2038 caveat
   (`.ref/module/rfc3339.m:34-40`).  Fill: `big` civil-date math in
   `tz.m`.

10. **No tzdata build tool.**  Fill: `tools/mktzdata.py` and a
    checked-in `lib/tzdata` (§10).  The IANA source is an input, not
    in `.ref`.

11. **No scheduling.**  RFC 6638 is not implemented; §6.9.  Clients
    that require it are out of scope.

---

## 10. Time zones

### 10.1 Source and compile

Source is an IANA `tzdata` release tarball plus `zic` and Python 3 for
the converter.  **None is present in `.ref/`**: `.ref/infernode-bin`
has no `/lib/tzdata`, no `/locale/timezone` and no zoneinfo tree.
The build is maintainer-only:

```
zic -b slim -d build/tzif <tzdata source files>
tools/mktzdata.py build/tzif lib/tzdata lib/tzdata.version
```

`zic` runs on the host, never at runtime.  `tools/mktzdata.py` reads
the TZif v2/v3 blocks, keeps transitions from 1900, and appends the
TZif POSIX tail.  The output is committed; an ordinary `mk` needs
neither Python nor `zic`.

### 10.2 On-disk form

One file, `/lib/tzdata`, big-endian:

```
"TZDB"
version      16 bytes, NUL padded (from lib/tzdata.version)
nzones       uint32
indexoff     uint32
index: nzones x { namelen u16, name bytes, off u32, len u32 }
zone:  ntrans u32, flags u32,
       ntrans x { at int64, off int32, isdst u8, abbrlen u8, abbr },
       tail int32 off, u8 isdst, u8 abbrlen, abbr, u16 tzlen, POSIX TZ
```

`at` is UTC seconds; `off` is seconds east.  The first transition is
the initial state.  The tail (`M3.2.0/2,M11.1.0/2`, `J<n>`, `n`) covers
dates after the last explicit transition.  `tz.b` reads the index at
first use (about 40 bytes per zone) and `pread`s a zone blob on
demand, caching 32 zones.  One file rather than hundreds of small
files because a 9P filesystem with many small files is slow to walk.

### 10.3 Size, update, verification

- No tzdata is present under `.ref/`, so no size is measured here.
  Budget **1–1.5 MB** for the full IANA set; record the actual size in
  the commit message when generated.  It is checked-in data, not a
  build artifact.
- Update: obtain the IANA release (not in this repository), run the
  two commands, update `lib/tzdata.version`, run `mk tzcheck`, commit.
- `mk tzcheck` checks: `America/New_York` at 2026-01-15T12:00Z
  (-05:00) and 2026-07-15T12:00Z (-04:00); the 2026-03-08 and
  2026-11-01 transitions; `Australia/Sydney` April/October;
  `Australia/Lord_Howe` 30-minute shift; `Europe/Berlin`; a 2101 date
  that uses the POSIX tail.

### 10.4 `VTIMEZONE` first, shipped data second

For a `TZID`: (1) a matching `VTIMEZONE` in the object wins
(RFC 5545 §3.6.5); (2) else `/lib/tzdata` (strip a leading `/`);
(3) empty `TZID` (floating) uses the display zone; (4) else UTC,
keep the `TZID`, set `Stamp.unknown` and log once per name.  The
stamp keeps `kind=DkLocal`; only the instant is resolved through UTC.

Floating times are displayed in the configured zone but never rewritten.

### 10.5 DST policies

- Spring forward, nonexistent local time: use the offset before the
  gap; `02:30` resolves to the instant displayed as `03:30`.
- Fall back, ambiguous: `fold=0` (first, DST) for a start; an end keeps
  the start's fold in the repeated hour.
- All-day: local date; `DTEND` exclusive.
- Day boundaries from actual instants (23/25-hour days).

---

## 11. iCalendar core

An embedded `VTIMEZONE` overrides tzdata for its `TZID`.  Each
`STANDARD`/`DAYLIGHT` uses its `DTSTART` (wall time in
`TZOFFSETFROM`), `TZOFFSETFROM`/`TZOFFSETTO`, `TZNAME`, optional yearly
`RRULE` and `RDATE`; transitions are generated through the year after
the query window and sorted.  A component with no usable transition is
ignored, so an unknown TZID still falls back to tzdata and then to UTC
with `Stamp.unknown=1` and a once-per-name warning.
Several `VTIMEZONE` components with the same `TZID` are merged, and
transitions at the same instant are deduplicated (DTSTART and an
RRULE's first occurrence are one transition).  A POSIX tail is derived
from the last STANDARD and DAYLIGHT transitions as an `M` rule, so a
zone whose DST rules are stable still works after the generated
horizon; an irregular final year is approximated by that last
observed pattern.  `expand` is not re-entrant: embedded zones live in a
module-global list rebuilt at each call, which is safe because the
single-threaded disvm runs one expansion at a time; a concurrent server
would pass the zone set as a parameter instead.

The RFC 5545 work is as specified in §8.1.  `BYHOUR`, `BYMINUTE` and
`BYSECOND` expand the times within each selected day; `BYSETPOS` is
applied after that time expansion, to the ordered instances of the
period, and before the DTSTART filter.  A `RECURRENCE-ID` override
carries its own `DTSTART`/`DTEND`/`SUMMARY`/`LOCATION`/`STATUS`;
`RANGE=THISANDFUTURE` moves the named occurrence and every later one by
the exception's DTSTART delta; its DTEND/DURATION sets the new length
when present and its SUMMARY/LOCATION/STATUS apply from that point.  A
later THISANDFUTURE supersedes an earlier one from its own start, and a
single override still wins for its instance.

The server adds one requirement: `calendar-query` time-range filtering
must be correct for recurring masters, and `C:expand` must produce the
occurrence set.
The same `Icalendar.expand` engine is used for the 9P views and
`REPORT`, so the tile and the clients cannot disagree.

Conformance tests (§13.1) cover `DAILY`/`WEEKLY`/`MONTHLY`/`YEARLY`,
`INTERVAL`, `BYDAY` ordinals, negative `BYMONTHDAY`, `BYSETPOS`,
`BYMONTH`, `BYYEARDAY`, `BYWEEKNO`, `WKST`, `UNTIL`/`COUNT`,
`RDATE`/`EXDATE`, `RECURRENCE-ID`, all-day, floating, UTC and `TZID`
forms, DST gaps/overlaps, `VTIMEZONE`, and the instance cap.

---

## 12. `calsync`: import and federation

`calsync` is a separate command, never in the serving path.  It has
two transports: CalDAV over HTTP (`caldav.m`) and 9P to another
`caldev` (`caldev9p.m`).

- **Import (default):** pull a remote collection into a local
  collection, one-way.  The remote is either a CalDAV collection
  (HTTP) or a remote `caldev` tree mounted over 9P; remote href/ETag
  stored under `federation/<name>/`.  Local objects are created through
  `Caldev.write` with the remote UID, preserving bytes and unknown
  properties.  If a local object with the same UID already exists and
  differs, the import stages both under `federation/conflict/` and
  does not overwrite.  A remote delete is not propagated by default; a
  configurable `mirror=1` removes local objects that the remote
  deleted, reported in `federation/log`.
- **Federation (opt-in):** two-way for a named collection, push local
  changes and pull remote changes.  Over HTTP, a `412` is a conflict.
  Over 9P, the writer takes `<uid>.lock` with `OEXCL`, re-reads
  `<uid>.etag`, and only writes if it still matches its base; a
  mismatch is the same conflict.  Both bodies are kept under
  `federation/conflict/`, never merged; `calsync` logs it and leaves
  resolution to `ctl`/the admin.
- **9P mount:** `caldev9p.m` dials, authenticates with `Auth->client`
  and a key/cert (`keyspec`), and mounts the remote tree at
  `/mnt/caldev/<name>`.  It reads `calendars/.../<uid>.ics` and
  `<uid>.etag`, and writes through the remote's normal 9P path, so
  the remote validation, store lock and log all apply.  `-A` no-auth
  is only for loopback tests.
- **TLS and auth:** the client's HTTPS path is exercised against a
  second Radicale on 127.0.0.1 with a test CA installed in
  `/lib/certs`; GET, PUT and DELETE all work.  Radicale 3.9 has no
  Digest backend (its backends are Basic htpasswd, remote-user and
  external services), so `tools/digest_caldav.py` is a local challenge
  fixture: the client answers MD5/auth, SHA-256/auth and
  SHA-256/auth-int challenges and completes `discover`.  The fixture is
  not a CalDAV server.
- **Credentials:** HTTP uses a factotum key
  `proto=pass service=caldav server=<host> role=client`, read with
  `Factotum->getuserpasswd` (`.ref/module/factotum.m:22-33`); the
  `caldev ctl sync` path now does this for links with no user/pass in
  the `-f` file.  For 9P, the key/cert is named by `keyspec` and
  loaded with `Auth->key` (`.ref/module/security.m:121-130`).  No
  secret in the store.
- **Store writes:** through `Caldev`, so the same lock and journal as
  `calsrv`/`caldev`; each imported object gets a new local `seq` and
  is immediately visible to CalDAV clients and the tile.
- **Outbox:** only for federation pushes that cannot be applied
  (remote down or conflict): `federation/<name>/outbox` holds the body
  and base ETag, replayed when the remote returns.  A raise from the
  transport (dead mount, module not loaded) is caught and treated as
  the same transport error; when the link cannot even be mounted,
  `caldev` still runs the local sync once so the pending pushes reach
  the outbox.  Local 9P writes need no outbox; the store is
  authoritative.
- **Offline:** a failed run changes nothing; it stages downloads in
  `federation/tmp` and commits at the end, like the old design's
  staging (`.ref/caldev-design.md:180-196`).  `federation/log` keeps
  the last runs and the next retry.
- **Scheduling:** `localcron` (from `ctl sync`) or a human; `calsrv`
  and `caldev` do not start it.

`calsync` uses `caldav.m`, `calsync.m` and `caldev9p.m`; the 9P path
is also the test transport for two-emu federation.  The HTTP path's
state is the library's `Sync` (§8.13): pull by `sync-collection`, push
by `PUT`/`DELETE` with `If-Match`, conflict keeps the local body and
lets the server win.

---

## 13. Test plan

Tests are Limbo programs on `module/testing.m`, run by `limbtest`
(`.ref/appl/cmd/limbtest.b`).  No network except `127.0.0.1`.

### 13.1 RFC 5545 and tz

| Area | Cases |
|---|---|
| Frequency | `DAILY`, `WEEKLY`, `MONTHLY`, `YEARLY`; `INTERVAL` 1, 2, 13 |
| `BYDAY` | plain, ordinal (`3TU`, `-1FR`), with `BYSETPOS` |
| `BYMONTHDAY` | positive, negative, invalid-for-month |
| `BYSETPOS` | `1`, `-1`, with `BYDAY`/`BYMONTH`; applied before the `DTSTART` filter |
| Other | `BYMONTH`, `BYYEARDAY` (366), `BYWEEKNO`, `BYHOUR`/`BYMINUTE`/`BYSECOND` |
| `WKST` | weekly `INTERVAL=2`; `BYWEEKNO` |
| `UNTIL`/`COUNT` | inclusive; UTC `UNTIL` vs zoned `DTSTART`; `COUNT` with `EXDATE`; both (warning) |
| `RDATE`/`EXDATE` | duplicate, `PERIOD`, first instance |
| Overrides | `RECURRENCE-ID` changed fields; `RANGE=THISANDFUTURE` shifts this and later instances; later ranges supersede; single overrides still win |
| Forms | all-day, floating, UTC, `TZID`; `DURATION` vs `DTEND` |
| Shape | zero-length, overlapping, multi-day, exclusive all-day end |
| Limits | pathological rule hits the cap and returns an error |

DST: `America/New_York` 2026-03-08 02:30 (gap) and 2026-11-01 01:30
(fold 0/1), a weekly series across both; `Europe/Berlin`;
`Australia/Sydney`; `Australia/Lord_Howe`; `VTIMEZONE` overrides
tzdata; unknown `TZID` → UTC + warning.

Round trip: parse → serialize → parse → serialize is idempotent;
unknown properties/parameters/components survive; folding at 75
octets never splits UTF-8; escapes; BOM/bare LF; editing `SUMMARY`
preserves everything else; `DTSTART` forms keep their text.

### 13.2 Store and concurrency

- Single writer: create/replace/delete; `seq` monotonic; ETag changes;
  log replay equals in-memory state.
- Three writers (local 9P, network 9P, HTTP PUT, `calsync` import)
  on one collection: no lost update, no duplicate `seq`, every commit
  visible, every ETag resolvable.
- Kill a writer after the object write and before the log append:
  orphan ignored; after the append: object valid; restart replays.
- Lock contention: second writer waits, stale lock breaks after the
  timeout, a live lock is not broken.
- Compaction: token below base → `valid-sync-token`; old versions GC'd
  after grace.
- Reader while writer replaces: read returns old or new bytes, never a
  mix; parse always succeeds.

### 13.3 9P and the tile

- Drive `Styxserver` over an in-process pipe with `.ref/module/styx.m`.
- Byte-compare `calendar/index`, `calendar/<date>`, `calendar.status`
  to golden files from §2 (free day, one, several, all-day, cancelled,
  duplicate, empty summary); `-T` fixes today.
- `calendar/` readdir contains only index + dates.
- Write/create/delete through `calendars/.../<uid>.ics`; ETag sidecar;
  views update; Wada start-date versus `day/` multi-day.
- Partial/out-of-order writes refused; oversize refused; invalid clunk
  leaves no object.

### 13.4 HTTP server

- Request line/header/body limits; duplicate `Content-Length`;
  `Content-Length` + `Transfer-Encoding`; bad chunk; obs-fold; NUL.
- Keep-alive, pipelining, `Connection: close`, 100-continue, `HEAD`,
  `OPTIONS *`.
- Slow client killed by the watchdog; per-source cap; total cap.
- TLS handshake with a test P-256 cert; ALPN `http/1.1`; bad cert
  refused at startup; Basic over TLS
  verified by authsrv/keyfs; plain-HTTP password login refused.

### 13.5 CalDAV protocol (our client vs our server)

- Discovery: `.well-known/caldav`, principal, home, collections.
- `PROPFIND Depth: 0/1`, named/allprop/propname, unknown props 404,
  207 grouping.
- `PROPPATCH` displayname/color/order; protected 403.
- `calendar-query`: time-range, recurring master outside range,
  `expand`, VTODO, malformed filters, cap.
- `calendar-multiget`: present/missing, batch cap.
- `sync-collection`: initial, incremental put/del, invalid/foreign/
  compacted token → 403 `valid-sync-token`, `sync-level` infinite 403.
- `PUT`/`DELETE`: create/replace, `If-None-Match`, `If-Match`, 412,
  409 UID mismatch, 415 type, 413 size; ETag changes on bytes.
- `MKCALENDAR` create/duplicate/parent; delete collection; ctag moves.
- Auth: Basic over TLS verified by authsrv/keyfs; wrong password
  refused; authsrv down refused; plain-HTTP password login refused;
  no calsrv users file, no per-user factotum keys.
- Password change: the new Basic credential works; the cache is
  invalidated by authsrv's account version (no HA1 or Digest state).
- Client quirks: `t/clientquirk_test.b` models documented
  DAVx5/Thunderbird/Apple request shapes.  These are not captured
  traces: each fixture names the documented behaviour it models in the
  test comment.  DAVx5: three-step discovery and `sync-collection`
  with `sync-level: 1`; Thunderbird: named PROPFIND, `calendar-query`
  with comp-filter/time-range and conditional PUT; Apple: MKCALENDAR
  with a component set, PROPPATCH color/order, `C:expand`,
  `calendar-multiget` with an absolute href.  All pass unchanged.
  Real-client smoke remains an external check, not a fixture claim.

### 13.6 Radicale oracle diffs

Radicale is run on `127.0.0.1` only, with its source under
`.ref/radicale`, for comparison.  It is not in the product.

```
cd .venv
PYTHONPATH=../.ref/radicale ./bin/python -m radicale \
  --config "" --server-hosts 127.0.0.1:5232 \
  --auth-type none \
  --storage-filesystem-folder ../.scratch/radicale
```

The same request corpus (discovery, PROPFIND, query, multiget, sync,
PUT/DELETE, conditionals) is sent to both servers.  Compare status
codes, headers, property presence/values, multistatus structure and
sync semantics; token/ETag/href values differ and are compared as
shapes.  Deviations are recorded in `t/oracle-diffs.md` with a
reason.  Radicale's limits are a reference for sane bounds
(`.ref/radicale/DOCUMENTATION.md:905-945,2416-2440,2965-2975`);
they are not copied as requirements.

Implemented as `tools/oracle_test.sh`: it builds and starts the plain
`Calsrv.Front` holder (`tools/oracle_server.b`) in `emu`, starts
Radicale from `.ref/radicale` with the `.venv` python and a temporary
htpasswd/store, pre-creates `/ann/cal/` in Radicale, and runs
`tools/oracle_diff.py`; the script writes `t/oracle-diffs.md` and stops
both.  All traffic is 127.0.0.1.  The first run found two real calsrv
bugs, both fixed with a failing Limbo test first: `calendar-multiget`
was 403 (now `multigetop`), and PROPFIND/REPORT hrefs used
`/calendars/local/...` (now `Front.rewritehrefs`, which rewrites only
`D:href` text).  The remaining differences are the documented choices:
fixed PROPFIND property set, DAV class 1 only, opaque sync token,
302 well-known, 204 DELETE, and per-change rather than coalesced sync
reports; `t/oracle-diffs.md` records each one.

### 13.7 Real-client smoke (later)

DAVx5 (Android), Thunderbird, iOS/macOS Calendar against `calsrv` on
a loopback/LAN test host.  Record the request trace and resulting
state; add any new quirk to §7 and a fixture to §13.5.  Not in CI.

### 13.8 How tests run under emu and later disvm

The emu root is `.ref/infernode-bin` (`emu`, `limbo`, `dis/`,
`module/`, `lib/certs`, writable `tmp/`).  `.ref` is read-only except
`tmp/`, so the test root is built in-repo under `build/`:

```
mkdir -p build
cp -a .ref/infernode-bin build/root
chmod -R u+w build/root
cp -a module/. build/root/module/
cp build/dis/lib/*.dis build/root/dis/lib/
cp build/dis/*.dis build/root/dis/
mkdir -p build/root/t
cp -a t/. build/root/t/
```

Compile with the root's compiler and interfaces:

```
EMUROOT=$PWD/.ref/infernode-bin
$EMUROOT/limbo -I "$EMUROOT/module" -I module \
  -o build/dis/lib/icalendar.dis appl/lib/icalendar.b
# ... all modules ...
```

Run:

```
build/root/emu -r "$PWD/build/root" /dis/sh.dis -c \
  '/dis/limbtest.dis -c -v /t'
```

`limbtest` compiles `/t/*_test.b` with `-I /module` (our `.m` files are
in `build/root/module`), loads the `.dis`, and exits non-zero on
failure (`.ref/appl/cmd/limbtest.b:200-260`).  A harmless
`fs: fsqid: top-bit dev` line is printed by emu.  No host root is
bound; no path outside this repository is read.  A test that starts a
server calls `testing->own()` first and `testing->reap()` before its
summary, so the server's Progs die and `emu` exits instead of waiting
for them; `caldev_test` does this for the mounted Styx server.

`t/caldav_test.b` needs a server and skips with a line when
`/tmp/opencode/caldav.conf` is absent, so plain `limbtest /t` still
passes.  The ctl listener test dials `tcp!127.0.0.1!15642`, mounts the result
at `/mnt/calnet`, reads `config` through it, writes `net1.ics` through
it and reads the object through the local mount.  `styxauth_test`
makes a signer key with `createsignerkey`, authenticates a client and
checks that a client without a key is refused.  `caldevauth_test`
starts `caldev` with no ACL first and checks its certificate id is
refused, then writes a read-only grant for one collection and reloads:
the granted collection reads, the second collection and the Wada views
are refused, create and ctl are refused, and the local mount still
writes.  The sync harness also starts factotum,
adds a `service=caldav` password key, includes a link with no
credentials and checks `ctl sync` resolves it.

`t/caldev9p_test.b` covers `Caldev9p.mount` argument handling: a nil
mount, auth without a key, a failed dial and unmounting an unmounted
point are errors.  `tools/twoemu_test.sh` is the two-emu no-auth smoke.

`t/calsrv_test.b` drives `calsrv` directly without a socket: create
with `If-None-Match: *`, GET with ETag, replace with `If-Match`, stale
and wildcard conditions, UID/file mismatch (409), bad paths, stale
delete and a final 404; OPTIONS, MKCALENDAR (201 then 405), PROPFIND
Depth 0/1 with an ETag, calendar-query with calendar-data,
calendar-multiget with a present and a missing href, sync tokens
for an add and a delete, and collection DELETE removing the
collection.

`t/httpd_test.b` exercises the wire layer: request line/headers, a
Content-Length body with a pipelined suffix, chunked decoding, duplicate
Content-Length, Content-Length with Transfer-Encoding, obsolete folding,
bad version, incomplete headers, header/line limits, and response
rendering (status, Server, Date, Connection, Content-Length, 204 no
body).  It also checks the pure TLS configuration: ALPN parsing
(spaces, empty elements, duplicates, bad tokens), server-preference
selection, and `tlsconf` accepting `http/1.1` while refusing a missing
file name, an empty list or `h2`.  `tlsload` is checked with P-256
fixtures made by `tools/make_test_certs.sh` under `.scratch/pem` and
copied into the build root only for the run: a two-certificate chain
and its leaf key load, and a missing file, a file without the block, an
RSA key or another pair's key fail.  Loopback sockets open only here: a
TLS request is served end to end with the client not verifying (test
only), and a peer that sends no ClientHello is closed by the
one-second watchdog.  With `Limits.idle` at one second, two keep-alive
requests 400 ms apart both get 200, and the silence after the second is
cut at the deadline.  `serveconn` is exercised over two
in-process pipes: a first request is answered keep-alive, a second with
`Connection: close` ends the loop.

`t/front_test.b` wires `serveconn` to `Calsrv.Front` over pipes: a
missing/bad password is 401 with the Basic challenge, ann PUT/GET/
PROPFIND/REPORT/DELETE succeed, bob gets 403 on PUT and 200 on GET, and
an ungranted collection is 403.  `verify` is the authsrv stub.  The
same test checks `/.well-known/caldav` 302, `PROPFIND /` principal,
`PROPFIND /principals/ann/` home set, another principal 404 and that
`PROPFIND /` without auth is 401.  On one keep-alive connection the
first ann request is 200, the next with no `Authorization` is still
200, a bob header is 401 and the request after it is 200 as ann.

`t/calsrvlisten_test.b` is the entry point over loopback: a real
`keyfs` with a test master key, `ann` and `bob` created through its
tree (as `createuser` does), and the `authsrv` service over
`/mnt/keys`; a store with one calendar and an ann ACL; and
`Calsrv.servetls` with a port-0 announce.  A client that verifies
against the test CA in `/lib/certs` runs the full CalDAV sequence; the
wrong password is 401, ten failures lock `bob` and the next check is
throttled (HTTP 401); removing the CA makes the next handshake fail
with a certificate error, and putting it back makes it work; plain
HTTP on the port gets no HTTP response and is cut at the handshake
deadline; a silent client is closed by a one-second watchdog.  For
`ctl tls reload` the test opens a connection on the first pair,
replaces the pair with a second leaf from the same CA and bumps
`tlsgen`: a new connection verifies the second CN, the old CN no longer
matches, and the first connection still answers a request.

`t/authhttp_test.b` binds `#s` over a temporary directory, serves a
file2chan `userpasswd` (`user\npassword\n` -> `ok <version>`, and
`version <user>` -> `version <n>`) with call counters, and checks Basic
authorize/check plus `Calsrv.frontauth` calling it.  With a test clock
it checks a cache miss, a hit, a version change, ten-minute expiry and
that a wrong password is checked every time.

`tools/caldav_test.sh` starts the local Radicale in
`/home/scott/Repo/radicale` on `127.0.0.1` with a temporary htpasswd
and store under `/tmp/opencode`, creates the fixture calendars (one
for the client tests, one for sync), writes the client config and the
`-f` links file, then runs `limbtest` on `/t/caldav_test.dis`,
`/t/calsync_test.dis` and `/t/caldevsync_test.dis`, and stops
Radicale; it removes only its own temporary directory, the config
files inside the emu root and the test CA.  It also starts a second
Radicale over TLS on 127.0.0.1 with a generated CA, installs the CA's
DER under `/lib/certs`, and the client tests GET/PUT/DELETE through the
HTTPS URL.  It also starts the Digest challenge fixture and checks the
client's Digest discover.  The calsrv auth
tests start `keyfs` (with a test master key) and `authsrv` in the
test root, create the `test` account with `auth/passwd`, and point
calsrv at `/mnt/authsrv`.  keyfs is not extended.  No `proto=pass`
server key and no users file are seeded; factotum is only for
`calsync` outbound client keys.

On `disvm`: install `/dis/lib/*.dis`, `/dis/*.dis`, `/module/*.m`,
`/lib/tzdata` into the disvm root; fixtures under `/lib/testdata`;
run `limbtest` from the boot/rc script.  CalDAV needs `httpd`, `tls`,
`login`, `keyfs`, `authsrv`, `keyring` and `/lib/certs`; 9P needs
`auth`, `keyring` and a keyfile.  If a target lacks them, the
offline/core half runs and the network tests skip with a reason.

### 13.9 9P transport, auth and two-emu federation

Two roots are built from `.ref/infernode-bin`: `build/root-a` (the
server) and `build/root-b` (the client), so neither binds the host
root.  All traffic is loopback.  `tools/twoemu_test.sh` implements
phases 1-6 below with a per-run free port, pidfile-scoped cleanup and a
listener-ready wait:

- **No-auth smoke:** A runs `caldev -l tcp!127.0.0.1!<port> -A`; B
  mounts with `caldev9p` (`auth=0`) at `/mnt/caldev`, reads A's object,
  writes its own and lists both; A's store shows B's object.
- **Writes from both sides:** A writes object X locally; B writes
  object Y through the mount; both appear in A's and B's views, with
  increasing `seq` and matching ETags after reload.
- **Concurrent edit:** B holds `<uid>.lock` from a live 9P mount and
  writes the new version; A lists the directory (the lock is visible),
  its OEXCL create fails, it re-reads the ETag and saves both bodies
  under `federation/conflict/`.  The store has one live object, one
  lock and one `put` per commit.
- **HTTP and 9P together:** A's `calsrv` PUT (`Calsrv.put`, same store
  path) runs while B's 9P mount writes; the store lock serializes,
  both commits appear in the log, and a `sync-collection` token taken
  before both reaches both changes.
- **With auth:** `createsignerkey` makes a signer in A's scratch store;
  A exports with `caldev -l ... -k /store/testkey` (no `-A`) and an ACL
  granting only the key owner `test`.  B mounts with `caldev9p`
  `auth=1` and reads/writes; success with that ACL shows the store is
  using the authenticated id, not the attaching uname.  A different
  signer key fails the mount, and `auth=1` without a key is refused.
- **9P federation (phase 5):** B has a caldev link
  `fed cal 9p!tcp!127.0.0.1!<port>` and the signer key; `ctl sync fed`
  runs through `readlinks`/`dosync`/`ninepRemote`.  The first sync
  imports A's objects.  A then creates `f` and edits `c` through the
  authenticated 9P export; B creates `g` and edits `c` from its own
  base.  The second sync pulls `f`, pushes `g`, keeps B's losing `c`
  body under `federation/conflict/fed`, and leaves one live `c`.
- **Outbox after a dead peer (phase 6):** A and the old B are stopped
  and the auth port is polled until no listener remains.  B makes ten
  local objects and syncs; the dial fails, so `calsync` stages all ten
  pending puts in `federation/<name>/outbox` (op, uid, If-Match, body)
  and does not advance the cursor.  B's published tree is unchanged
  apart from its own commits.  A restarts on the same store and port;
  B syncs again, the outbox replays first, and each uid gets exactly
  one put in A's log.  Both sides end with the same live UIDs, bodies
  and ETags.
- **Auth timeout and rate limiting:** the 9P listener cuts a silent
  handshake at 10 s and locks a source after 10 failed handshakes for
  60 s; the HTTP listener's Basic failures go through authsrv's
  ten-failure lock (both covered by `styxauth_test` and
  `calsrvlisten_test`).  The pre-auth connection caps are in §5.3.
  Nothing from the old §13.9 queued list remains.

---

## 14. Build, portability and Limbo 64-bit rules

### 14.1 Layout and mkfile

```
mkfile
mkconfig                 ROOT, LIMBO, EMUROOT
module/*.m
appl/lib/*.b
appl/cmd/*.b
t/*_test.b
lib/tzdata
lib/tzdata.version
tools/mktzdata.py
```

```
ROOT=/                     # install target; "/" inside Inferno
LIMBO=limbo                # or $EMUROOT/limbo on the host
MOD=module
LIB=appl/lib
CMD=appl/cmd
OUT=build
DISLIB=$OUT/dis/lib
DISCMD=$OUT/dis

MODULES=icalendar tz caldev httpd webdav calsrv authhttp authsrv styxauth caldev9p caldav xmlutil
CMDS=caldev calsrv calsync
TESTS=ical_test roundtrip_test store_test httpd_test auth_test styxnet_test caldav_test

all:V: $DISLIB/icalendar.dis ... $DISCMD/calsrv.dis $DISCMD/calsync.dis
test:V: all
	rc t/emu.rc
install:V: all
	cp $DISLIB/*.dis $ROOT/dis/lib
	cp $DISCMD/caldev.dis $DISCMD/calsrv.dis $DISCMD/calsync.dis $ROOT/dis
	cp $MOD/*.m $ROOT/module
	cp lib/tzdata lib/tzdata.version $ROOT/lib
tzdata:V:
	python3 tools/mktzdata.py $(TZDATA_SRC) lib/tzdata lib/tzdata.version
```

- On the host, `LIMBO=$EMUROOT/limbo`, includes are
  `-I "$EMUROOT/module" -I module`.  Inside Inferno, `LIMBO=limbo`,
  `ROOT=/`.
- `mk test` is host-only: `t/emu.rc` builds `build/root` from
  `.ref/infernode-bin`, installs modules, runs emu with
  `-r build/root`.
- `mk tzdata` is maintainer-only; it needs the IANA source (not in
  this repo), `zic` and Python 3.
- The new `authsrv` service is installed as `/dis/auth/authsrv.dis`
  and started by the auth server/rc; it is not a calsrv dependency in
  the sense of a library, but calsrv refuses all password logins if it
  is not running (no fallback).

### 14.2 Limbo 64-bit rules

`int` is 32-bit on every Dis host; `big` is 64-bit; `real` is 64-bit
IEEE 754 (`.ref/appl/cmd/limbo/dis.b:446`,
`.ref/module/math.m:87-90`).

| Rule | Why |
|---|---|
| `big` for epoch, duration, sequence, file length | `int` epoch wraps in 2038; `daytime->tm2epoch` is `int` (`.ref/module/rfc3339.m:34-40`); `Sys->Dir.length`/9P offsets are `big` |
| Never cast an epoch `big` to `int` | silent truncation |
| `int` for indices, counts, months, days, hours | arrays are indexed by `int` |
| `big` constants | `big 16rFFFFFFFF`; `1<<31` as `int` is negative (`DMDIR`, `.ref/module/sys.m:91`) |
| no unsigned `int` | masks/qids use `big`; `byte` is the unsigned 8-bit type |
| division truncates toward zero; `%` takes the dividend's sign | floor-division helper for dates |
| no `real` for time | double has 53 bits; avoid rounding |
| `%bd` for `big`, `%ud` for unsigned | `.ref/appl/lib/disks.b:289` |
| string index yields a byte `int` | decode UTF-8 with `Sys->byte2char` |
| `Sys->millisec()` wraps ~24.8 days | elapsed deltas only |
| `array` length is `int` | cap bodies well below `2^31-1` (16 MiB/10 MiB) |

`Sys->NAMEMAX` is 256 (`.ref/module/sys.m:80`); the UID filename
encoder respects it.

---

## 15. Resolved decisions

### 15.1 Answers approved by Scott

| Question | Answer |
|---|---|
| `calendar.status` | Stays the exact `1 year · N events` count; offline/conflict state is in `/status`. |
| Multi-day events | Start date only in `calendar/<date>`, matching the old script; full spans in `day/`. |
| `ctl sync` | Queues a request; `localcron` runs `calsync`.  It never starts a process from `calsrv`/`caldev`. |
| Tasks | `tasks/` in `caldev` (raw VTODO, index, date views); no separate service in v1. |
| DST | As written: gap uses the prior offset, overlap uses `fold=0`, all-day is local, day boundaries from actual instants. |
| `RANGE=THISANDFUTURE` | Supported: shift this and later instances, latest range wins, single overrides still apply. |
| tzdata | Full IANA set shipped; source is an input not in `.ref`; size recorded at generation. |
| UID filenames | Percent-encoded, with a SHA-256 fallback over `NAMEMAX`. |
| Radicale | Run from `.ref/radicale` with `PYTHONPATH`; loopback oracle only, never a dependency. |
| Credentials | Basic over TLS, verified by the auth server/keyfs; no calsrv users file, no per-user server keys, no plaintext at rest. |

### 15.2 Decisions added for the server-first stack

| # | Decision |
|---|---|
| 1 | **Server + client, server first.**  `calsrv` is the authority and the product; `caldav` is a client for `calsync` and tests. |
| 2 | **No outside CalDAV service in the data path.**  `calsrv` implements RFC 4791 + RFC 4918 subset + RFC 6578.  Radicale is a loopback test oracle only. |
| 3 | **One store, one API, one lock.**  `calsrv`, `caldev` (local and network) and `calsync` all write through `Caldev`; objects are immutable, `index.log` is append-only, `seq` is global. |
| 4 | **Auth uses system accounts, not per-user server keys.**  Password clients are checked by the auth server/keyfs (the `auth_userpasswd` role); calsrv stores no password, key or per-user secret.  `.ref` has no userpass RPC, so the small `authsrv` service is added. |
| 5 | **No calsrv users file and no fallback.**  A missing account, authsrv failure or keyfs error is 401/503; there is no local file, no per-user `proto=pass` server key, and no bypass. |
| 6 | **Basic over TLS only.**  Digest, HA1, nonce and `nc` state are dropped; keyfs is unchanged and stores no duplicate credential.  Plain-HTTP password login is refused, including loopback. |
| 7 | **9P is a first-class transport.**  `caldev -l` exports the same tree over Inferno-authenticated Styx (`Auth->server`, Keyring certificates, `setid` when hostowner); a remote Inferno/Plan 9 mounts it and reads/writes with the same validation, store lock and log.  `Tattach.uname` is ignored in favour of the authenticated id. |
| 8 | **9P conditional writes use `<uid>.lock` + `<uid>.etag`.**  Plain 9P writes are last-writer-wins; `calsync` and conditional editors take the lock, re-read the ETag, and write only on a match.  The store lock still serializes every commit. |
| 9 | **`calsync` has HTTP and 9P transports.**  Import defaults one-way; federation is opt-in; a 9P conflict is the same as an HTTP 412.  The outbox exists only for federation pushes, not for local writes. |
| 10 | **DAV class 1 + `calendar-access`.**  No LOCK/UNLOCK, no class 2/3 claim; no RFC 6638 scheduling.  Target clients use class 1 + calendar-access. |
| 11 | **HTTP/1.1 only, TLS 1.3.**  Infernode `Tls->server` with P-256; ALPN `http/1.1`; no HTTP/2. |
| 12 | **Real clients are smoke-tested later.**  DAVx5, Thunderbird and iOS/macOS are the targets; their quirks are §7 and become fixtures. |
| 13 | **Order of work:** tz/icalendar, then store + caldev tile, then authenticated 9P export, then calsrv + interop, then calsync HTTP/9P. |

### 15.3 Deferred by decision

Real-client certification results, RFC 6638 scheduling, WebDAV
locking (class 2), and HTTP/2.  Each has a named workaround
(fixtures, no scheduling props, class 1, TLS 1.3 reverse proxy).

### 15.4 Open questions

None.  The one item left from review, the authsrv name and transport,
is decided here: a local 9P service at `/mnt/authsrv` with one
`userpasswd` file, implemented as `appl/cmd/auth/authsrv.b` with the
client module `module/authsrv.m`.  It runs as the keyfs owner, reads
the existing keyfs secret, and never returns it.  The 9P conditional
write policy is also decided: plain 9P writes are last-writer-wins;
`calsync` and conditional editors use `<uid>.lock` + `<uid>.etag`, and
the store does not reject a plain write.

---

## 16. Resume-site contact leads

The resume site posts contact messages to this stack; CalDAV remains
the store of record and a local watcher submits them by SMTP.

### 16.1 Shape and ownership

- A dedicated collection (default `leads`) holds one `VTODO` per lead.
  `SUMMARY` is the sender's name, `DESCRIPTION` is the message plus a
  `Contact: <email>` line, `DTSTAMP` is the submission time, and
  `STATUS` starts as `NEEDS-ACTION` and becomes `COMPLETED` once the
  mail has been handed to the SMTP server.
- The public writes only through `POST /leads` on the HTTP front.  The
  collection is not granted to the anonymous or public DAV path: a
  direct CalDAV `PUT` needs an ACL grant like any other collection.
- The endpoint is unauthenticated by design (the resume page has no
  account) and creates objects through `Caldev`, so the store lock,
  validation and journal are the same as for DAV.

### 16.2 Endpoint contract (what the resume form posts)

`POST /leads` with
`Content-Type: application/x-www-form-urlencoded`:

| field | required | meaning |
|---|---|---|
| `name` | yes | sender name, at most 200 bytes |
| `email` | yes | reply address, basic `local@domain` shape, at most 320 bytes |
| `message` | yes | body, at most `maxbody` bytes (default 8192) |
| `website` | no | honeypot: a real person leaves it empty |
| `ts` | yes | form-render time in milliseconds since the epoch |

Status: `201` with `{"ok":true,"uid":"..."}` on creation; `202` when
the honeypot is filled (nothing stored); `400` for a missing/invalid
field or a timestamp younger than 2 s or older than 1 h; `413` over
the message cap; `415` for another content type; `429` when the source
is over its submission rate; `405` for another method.  The exact form
markup, `ts` script, honeypot placement and response handling are in
`docs/SITE-FORM.md`; `ts` is the only field the page has to generate.

Per-source submissions are counted in files under
`<root>/leads/rate/<source>`, so the limit survives restarts and
connection handlers; the default is 5 per 600 s.  Source is the HTTP
peer address, or `local` for the in-process tests.  The rate limit is
checked before validation and before any object is created.

### 16.3 Mail watcher

`leadsd -f <config> [-o]` scans the leads collection (Caldev `ls`; no
calsync dependency), formats a plain-text message and submits it:

- `From:` the configured site address; `To:` the one configured
  recipient; `Reply-To:` the lead's email; subject
  `New resume lead: <name>`; body = name, email and message.
- SMTP goes out through the tree's `smtp(2)` client, which uses
  `mailconn(2)` deadlines and TLS.  `smtpmode` is `starttls`
  (submission port 587, `Smtp.authopen`), `implicit` (465) or `clear`
  (loopback tests only).  A non-clear mode requires `smtpuser` and a
  password from `smtppassfile` (0600) or `LEADS_SMTP_PASS`; neither is
  ever in the repository.
- Outbound only: the endpoint cannot set `To:` and the watcher has one
  configured recipient, so there is no open relay.
- At most once across restarts is enforced by the object:
  `X-LIMBO-MAIL-STATE` is written as `sending` *before* the SMTP
  transaction, then `sent` with `STATUS:COMPLETED` on success.  A
  process that restarts with a `sending` object treats it as already
  attempted and never resends it (the trade is at most once, not at
  least once).  A failed submission returns the object to
  `NEEDS-ACTION`/`pending`, increments `X-LIMBO-MAIL-ATTEMPTS` and sets
  `X-LIMBO-MAIL-NEXT` to now plus a capped exponential backoff
  (60 s, 120 s, … 3600 s).
- The watcher can run under `localcron` with `-o` or as a loop with
  `interval` seconds.  It keeps no cursor: every pass lists the
  collection and skips `sent`/`sending`/`COMPLETED` objects, so a lost
  state file cannot cause a resend.

### 16.4 Configuration and tests

`leads.config` follows the existing `calsrv.config` key/value style:

```
root /store
collection leads
recipient scott@rentonsoftworks.com
from Resume Site <leads@rentonsoftworks.com>
smtp smtp.example.com!587
smtpuser leads@rentonsoftworks.com
smtppassfile /run/leads/smtp.pass
smtpmode starttls
interval 30
maxbody 8192
ratewindow 600
ratemax 5
```

`calsrv.config` gains `leads <path>` to load the same file for the
front end; the endpoint is absent when no leads config is set.

Tests are loopback only with a stub SMTP server on `127.0.0.1` that
captures the message: submit -> one VTODO with the expected fields ->
one mail with the lead content and `Reply-To` -> `COMPLETED`; invalid,
oversize, honeypot and over-rate submissions create no object and send
no mail; a second watcher pass and a restarted store do not resend;
an SMTP failure leaves `NEEDS-ACTION` with attempts/backoff and a later
success completes it.  The stub runs on a dynamic port in
`smtpmode clear`, which is also the only mode that allows AUTH PLAIN
without TLS; the production `starttls`/`implicit` transports are the
tree's `smtp(2)` client and are not exercised by the stub (no trusted
certificate for a dynamic loopback port).  The message builder and
the one-mail state machine are shared by both paths.
