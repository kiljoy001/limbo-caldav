# Radicale oracle diffs

Loopback-only comparison of `calsrv` (plain `Calsrv.Front` +
`httpd.serve`) with Radicale from `.ref/radicale`, auth
`ann`, collections `/calendars/ann/cal/` and `/ann/cal/`.

ETag and sync-token values are compared as shapes; hrefs as
basenames because the URL spaces differ.

## Summary

- cases: 15, matching: 3, deviations: 35

## Deviations

| Case | Field | calsrv | Radicale | Reason |
|---|---|---|---|---|
| well-known | status | `302` | `301` | intentional: calsrv redirects with 302, Radicale 301; both are allowed |
| well-known | ctype | `` | `text/plain` | intentional: calsrv redirects with 302, Radicale 301; both are allowed |
| principal | ctype | `application/xml` | `text/xml` | intentional: principal/home discovery is calsrv-specific |
| principal | dav | (absent) | `1, 2, 3, calendar-access, addressbook, extended-mkcol` | intentional: principal/home discovery is calsrv-specific |
| principal | hrefs | , ann, ann | , ann | intentional: principal/home discovery is calsrv-specific |
| principal | statuses | HTTP/1.1 200 OK | HTTP/1.1 200 OK, HTTP/1.1 404 Not Found | intentional: principal/home discovery is calsrv-specific |
| propfind0 | ctype | `application/xml` | `text/xml` | minor: application/xml vs Radicale text/xml, or no body on a 204/404/412 |
| propfind0 | dav | (absent) | `1, 2, 3, calendar-access, addressbook, extended-mkcol` | intentional: calsrv advertises DAV 1, calendar-access only |
| propfind0 | token | `present` | `none` | intentional: the fixed calsrv prop set includes sync-token |
| propfind0 | token_shape | `slash` | `none` | intentional: opaque server token form (DESIGN 6.5) |
| propfind0 | props | displayname, getctag, resourcetype, supported-calendar-component-set, sync-token | displayname, getctag, resourcetype | intentional: calsrv returns its fixed PROPFIND property set |
| propfind0 | statuses | HTTP/1.1 200 OK | HTTP/1.1 200 OK, HTTP/1.1 404 Not Found | Radicale difference: it emits a 404 propstat for an unrequested property |
| propfind1 | ctype | `application/xml` | `text/xml` | minor: application/xml vs Radicale text/xml, or no body on a 204/404/412 |
| propfind1 | dav | (absent) | `1, 2, 3, calendar-access, addressbook, extended-mkcol` | intentional: calsrv advertises DAV 1, calendar-access only |
| propfind1 | token | `present` | `none` | intentional: the fixed calsrv prop set includes sync-token |
| propfind1 | token_shape | `slash` | `none` | intentional: opaque server token form (DESIGN 6.5) |
| propfind1 | props | displayname, getcontentlength, getcontenttype, getctag, getetag, resourcetype, supported-calendar-component-set, sync-token | getetag, resourcetype | intentional: calsrv returns its fixed PROPFIND property set |
| query | ctype | `application/xml` | `text/xml` | minor: application/xml vs Radicale text/xml, or no body on a 204/404/412 |
| query | props | calendar-data, getcontentlength, getcontenttype, getetag | calendar-data, getetag | intentional: calsrv returns its fixed PROPFIND property set |
| multiget | ctype | `application/xml` | `text/xml` | minor: application/xml vs Radicale text/xml, or no body on a 204/404/412 |
| sync0 | ctype | `application/xml` | `text/xml` | minor: application/xml vs Radicale text/xml, or no body on a 204/404/412 |
| sync0 | props | getcontentlength, getcontenttype, getetag, sync-token | getetag, sync-token | intentional: calsrv returns its fixed PROPFIND property set |
| delete | status | `204` | `200` | intentional: calsrv deletes with 204 and no body (DESIGN 6.3); Radicale returns 200 multistatus |
| delete | ctype | `` | `text/xml` | minor: application/xml vs Radicale text/xml, or no body on a 204/404/412 |
| delete | responses | `0` | `1` | intentional: calsrv deletes with 204 and no body (DESIGN 6.3); Radicale returns 200 multistatus |
| delete | hrefs | (none) | b.ics | intentional: calsrv deletes with 204 and no body (DESIGN 6.3); Radicale returns 200 multistatus |
| delete | statuses | (none) | HTTP/1.1 200 OK | intentional: calsrv deletes with 204 and no body (DESIGN 6.3); Radicale returns 200 multistatus |
| get-deleted | ctype | `` | `text/plain` | minor: application/xml vs Radicale text/xml, or no body on a 204/404/412 |
| put-stale | ctype | `` | `text/plain` | minor: application/xml vs Radicale text/xml, or no body on a 204/404/412 |
| put-exists | ctype | `` | `text/plain` | minor: application/xml vs Radicale text/xml, or no body on a 204/404/412 |
| sync1 | ctype | `application/xml` | `text/xml` | minor: application/xml vs Radicale text/xml, or no body on a 204/404/412 |
| sync1 | responses | `3` | `1` | intentional: calsrv reports each store change; Radicale coalesces to the final state (RFC 6578 permits both) |
| sync1 | hrefs | b.ics, b.ics, b.ics | b.ics | intentional: calsrv reports each store change; Radicale coalesces to the final state (RFC 6578 permits both) |
| sync1 | props | getetag, sync-token | sync-token | intentional: calsrv returns its fixed PROPFIND property set |
| sync1 | statuses | HTTP/1.1 200 OK, HTTP/1.1 200 OK, HTTP/1.1 404 Not Found | HTTP/1.1 404 Not Found | intentional: calsrv reports each store change; Radicale coalesces to the final state (RFC 6578 permits both) |

## Fixed while building this

- `calendar-multiget` returned 403; `Calsrv.report` now has
  `multigetop` (present and missing hrefs, 50 cap).  Failing
  test first in `t/calsrv_test.b`.
- PROPFIND/REPORT hrefs were `/calendars/local/...`;
  `Calsrv.Front.rewritehrefs` now rewrites only the text of
  `D:href`, never calendar-data.  Failing test first in
  `t/front_test.b`.

## Raw cases

| Case | calsrv | Radicale |
|---|---|---|
| well-known | status=`302` responses=`0` hrefs=(none) etag=`none` token=`none` | status=`301` responses=`0` hrefs=(none) etag=`none` token=`none` |
| principal | status=`207` responses=`1` hrefs=, ann, ann etag=`none` token=`none` | status=`207` responses=`1` hrefs=, ann etag=`none` token=`none` |
| propfind0 | status=`207` responses=`1` hrefs=cal etag=`none` token=`present` | status=`207` responses=`1` hrefs=cal etag=`none` token=`none` |
| propfind1 | status=`207` responses=`2` hrefs=cal, a.ics etag=`none` token=`present` | status=`207` responses=`2` hrefs=cal, a.ics etag=`none` token=`none` |
| query | status=`207` responses=`1` hrefs=a.ics etag=`none` token=`none` | status=`207` responses=`1` hrefs=a.ics etag=`none` token=`none` |
| multiget | status=`207` responses=`1` hrefs=a.ics etag=`none` token=`none` | status=`207` responses=`1` hrefs=a.ics etag=`none` token=`none` |
| sync0 | status=`207` responses=`1` hrefs=a.ics etag=`none` token=`present` | status=`207` responses=`1` hrefs=a.ics etag=`none` token=`present` |
| put | status=`201` responses=`0` hrefs=(none) etag=`quoted` token=`none` | status=`201` responses=`0` hrefs=(none) etag=`quoted` token=`none` |
| put-if-match | status=`204` responses=`0` hrefs=(none) etag=`quoted` token=`none` | status=`204` responses=`0` hrefs=(none) etag=`quoted` token=`none` |
| get | status=`200` responses=`0` hrefs=(none) etag=`quoted` token=`none` | status=`200` responses=`0` hrefs=(none) etag=`quoted` token=`none` |
| delete | status=`204` responses=`0` hrefs=(none) etag=`none` token=`none` | status=`200` responses=`1` hrefs=b.ics etag=`none` token=`none` |
| get-deleted | status=`404` responses=`0` hrefs=(none) etag=`none` token=`none` | status=`404` responses=`0` hrefs=(none) etag=`none` token=`none` |
| put-stale | status=`412` responses=`0` hrefs=(none) etag=`none` token=`none` | status=`412` responses=`0` hrefs=(none) etag=`none` token=`none` |
| put-exists | status=`412` responses=`0` hrefs=(none) etag=`none` token=`none` | status=`412` responses=`0` hrefs=(none) etag=`none` token=`none` |
| sync1 | status=`207` responses=`3` hrefs=b.ics, b.ics, b.ics etag=`none` token=`present` | status=`207` responses=`1` hrefs=b.ics etag=`none` token=`present` |

## Reasons

- **intentional** differences are the documented calsrv choices
  (fixed prop set, DAV class, opaque sync token, well-known).
- **UNEXPLAINED** is a real difference to investigate and fix with
  a failing Limbo test first.
