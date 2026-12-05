# limbo-caldav

RFC 5545 iCalendar and RFC 4791 CalDAV for Inferno, written in Limbo (Dis), plus
caldev: a Styx (9P) calendar device built on them.

## What it does

The repository is a CalDAV/WebDAV stack for Inferno with one shared append-only
store:

- `calsrv` is the HTTP authority: a CalDAV/WebDAV server with ETags, collection
  metadata, and RFC 6578 sync tokens.
- `caldev` is a 9P server. It serves the same store locally (`-m /mnt/cal`) or
  exports it over authenticated Styx (`-l`).
- `calsync` is an optional import/federation client over CalDAV and 9P. It exists
  as `module/calsync.m` and `appl/lib/calsync.b`; there is no `appl/cmd/calsync.b`
  command in the repository.
- `icalendar` implements parsing, serialization, recurrence, and time-zone
  conversion; `tz` handles zone data.
- `httpd` is a small HTTP/1.1 server, with TLS support from Infernode.
- `authhttp`, `authsrv`, and `styxauth` provide Basic authentication backed by
  the Inferno auth server/keyfs and authenticated 9P.
- `leads` and `leadsd` implement the resume-site contact form: a `POST /leads`
  endpoint stores leads as VTODOs and a watcher submits them over SMTP.

`docs/DESIGN.md` is the long-form design and protocol reference (store format,
HTTP methods, 9P tree, locking, tests). `docs/SITE-FORM.md` documents the contact
form contract.

## Layout

```
module/            Limbo module interfaces: icalendar, tz, caldev, caldev9p,
                   calsrv, calsync, caldav, httpd, authhttp, authsrv, styxauth, leads
appl/lib/          implementations of the same modules
appl/cmd/          caldev.b, calsrv.b, leadsd.b; auth/authsrv.b
t/                 Limbo test programs (ical, store, httpd, caldav, calsrv,
                   caldev9p, calsync, styxauth, leads, tz, and others)
tools/             test harnesses and helper scripts (caldav_test.sh,
                   twoemu_test.sh, make_test_certs.sh, mktzdata.py, c9p clients)
lib/tzdata         generated time-zone data, with lib/tzdata.version
docs/              DESIGN.md, SITE-FORM.md
```

## Requirements

- Inferno or Infernode, with `emu`, the Limbo compiler, and the base modules
  (`sys`, `styx`, `styxservers`, `security`, `draw`, `arg`, `daytime`, `rfc3339`,
  and the test module `testing`)
- The Infernode binary tree for the test harnesses (referenced as
  `.ref/infernode-bin`, which is not committed)
- Python 3 for `tools/mktzdata.py` and `tools/oracle_diff.py`, and for the
  optional Radicale test oracle

## Build / Run

No `mkfile`, `mkconfig`, or build script is committed, so the build commands
cannot be verified from the repository. `docs/DESIGN.md` section 14.1 sketches an
intended `mkfile` layout (`ROOT`, `LIMBO`, `EMUROOT`, `all`, `test`, `install`,
`tzdata` targets), and sections 13.8 and 14.1 describe building into
`build/root` from `.ref/infernode-bin`, but those files are not present here.
Until a build description is added, the modules and commands must be compiled
with `limbo` using the include paths described in the design document.

## Tests

`t/` contains Limbo test programs run by `limbtest`, for example:

```
t/ical_test.b          t/store_test.b        t/httpd_test.b
t/caldav_test.b        t/calsrv_test.b       t/calsrvlisten_test.b
t/caldev_test.b        t/caldev9p_test.b     t/caldevsync_test.b
t/calsync_test.b       t/calsyncoutbox_test.b
t/authhttp_test.b      t/authsrv_test.b      t/styxauth_test.b
t/leads_test.b         t/leadmail_test.b     t/tz_test.b
```

`tools/caldav_test.sh` starts a local Radicale instance and runs the CalDAV and
sync tests; it expects the Infernode tree at `.ref/infernode-bin` and an emu
root at `build/root`. `tools/twoemu_test.sh` runs two-emulator 9P federation
tests. The harnesses use loopback addresses only.

## Status / Notes

- The header of `docs/DESIGN.md` says "There is no code yet", which is stale:
  about 20,800 lines of Limbo modules, libraries, commands, and tests are
  committed.
- The design document names an intended `mkfile` and `mkconfig`; neither is in
  the repository.
- No LICENSE or COPYING file is included.
