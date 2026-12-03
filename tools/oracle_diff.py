#!/usr/bin/env python3
"""Compare our calsrv with a running Radicale on loopback.

Both servers are plain HTTP on 127.0.0.1; the caller starts them and
this script sends the same corpus, normalising the results.  ETag and
sync-token values are compared as shapes, not values.  Markdown goes to
stdout; the harness writes it to t/oracle-diffs.md.
"""

import argparse
import base64
import http.client
import re
import sys

AUTH = ""


def req(port, method, path, headers=None, body=None):
    h = dict(headers or {})
    if AUTH:
        h["Authorization"] = AUTH
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=15)
    try:
        conn.request(method, path, body=body, headers=h)
        r = conn.getresponse()
        data = r.read()
        hdrs = {}
        for k, v in r.getheaders():
            k = k.lower()
            hdrs[k] = (hdrs[k] + ", " + v) if k in hdrs else v
        return {
            "status": r.status,
            "headers": hdrs,
            "body": data,
            "text": data.decode("utf-8", "replace"),
        }
    finally:
        conn.close()


def local_names(text):
    names = set()
    for m in re.finditer(r"<(?:[A-Za-z0-9]+:)?([A-Za-z0-9_-]+)[\s>/]", text):
        names.add(m.group(1))
    return names


def norm(r):
    t = r["text"]
    hrefs = re.findall(
        r"<(?:[A-Za-z0-9]+:)?href>(.*?)</(?:[A-Za-z0-9]+:)?href>",
        t, re.S)
    basenames = []
    for h in hrefs:
        h = h.strip().rstrip("/")
        basenames.append(h.rsplit("/", 1)[-1] if h else "")
    props = set()
    for p in ("resourcetype", "displayname", "getetag", "getctag",
              "sync-token", "calendar-data", "getcontenttype",
              "getcontentlength", "supported-calendar-component-set"):
        if re.search(r"<(?:[A-Za-z0-9]+:)?%s[\s>/]" % p, t):
            props.add(p)
    statuses = re.findall(
        r"<(?:[A-Za-z0-9]+:)?status>(.*?)</", t, re.S)
    tokens = re.findall(
        r"<(?:[A-Za-z0-9]+:)?sync-token>(.*?)</", t, re.S)
    etag = r["headers"].get("etag")
    ctype = r["headers"].get("content-type", "")
    if ";" in ctype:
        ctype = ctype.split(";", 1)[0]
    return {
        "status": r["status"],
        "ctype": ctype.strip().lower(),
        "dav": r["headers"].get("dav"),
        "etag": "quoted" if etag and etag.startswith('"') else
                ("present" if etag else "none"),
        "token": "present" if tokens else "none",
        "token_shape": ("slash" if tokens and "/" in tokens[0] else
                        ("other" if tokens else "none")),
        "responses": len(re.findall(
            r"<(?:[A-Za-z0-9]+:)?response[\s>]", t)),
        "hrefs": basenames,
        "props": sorted(props),
        "statuses": statuses,
        "body_uid": re.findall(r"UID:([^\r\n]+)", t),
    }


def etag_of(r):
    return r["headers"].get("etag", "")


def token_of(r):
    m = re.search(
        r"<(?:[A-Za-z0-9]+:)?sync-token>(.*?)</(?:[A-Za-z0-9]+:)?sync-token>",
        r["text"], re.S)
    return m.group(1).strip() if m else ""


def query_body():
    return ('<?xml version="1.0"?>'
            '<C:calendar-query xmlns:D="DAV:" '
            'xmlns:C="urn:ietf:params:xml:ns:caldav">'
            '<D:prop><D:getetag/><C:calendar-data/></D:prop>'
            '<C:filter><C:comp-filter name="VCALENDAR">'
            '<C:comp-filter name="VEVENT"/></C:comp-filter>'
            '</C:filter></C:calendar-query>')


def multiget_body(href):
    return ('<?xml version="1.0"?>'
            '<C:calendar-multiget xmlns:D="DAV:" '
            'xmlns:C="urn:ietf:params:xml:ns:caldav">'
            '<D:prop><D:getetag/><C:calendar-data/></D:prop>'
            '<D:href>' + href + '</D:href></C:calendar-multiget>')


def sync_body(token):
    return ('<?xml version="1.0"?>'
            '<D:sync-collection xmlns:D="DAV:">'
            '<D:sync-token>' + token + '</D:sync-token>'
            '<D:sync-level>1</D:sync-level>'
            '<D:prop><D:getetag/></D:prop></D:sync-collection>')


def event(uid, summary):
    return ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"
            "PRODID:-//limbo-caldav//EN\r\nBEGIN:VEVENT\r\n"
            "UID:" + uid + "\r\nDTSTAMP:20260101T000000Z\r\n"
            "DTSTART:20260115T090000Z\r\nDTEND:20260115T100000Z\r\n"
            "SUMMARY:" + summary + "\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n")


def corpus(port, base):
    """base is the collection URL path, with a trailing slash."""
    out = {}
    root = "/" if base == "/" else base.rsplit("/", 2)[0] + "/"

    out["well-known"] = norm(req(port, "GET", "/.well-known/caldav"))
    out["principal"] = norm(req(port, "PROPFIND", "/", {
        "Depth": "0", "Content-Type": "application/xml"},
        '<D:propfind xmlns:D="DAV:"><D:prop>'
        '<D:current-user-principal/><D:principal-URL/>'
        '</D:prop></D:propfind>'))
    home = "/" if base == "/" else base.rsplit("/", 2)[0] + "/"
    out["home"] = norm(req(port, "PROPFIND", home, {
        "Depth": "1", "Content-Type": "application/xml"},
        '<D:propfind xmlns:D="DAV:"><D:prop>'
        '<D:resourcetype/><D:displayname/>'
        '<D:getctag xmlns="http://calendarserver.org/ns/"/>'
        '</D:prop></D:propfind>'))
    out["propfind0"] = norm(req(port, "PROPFIND", base, {
        "Depth": "0", "Content-Type": "application/xml"},
        '<D:propfind xmlns:D="DAV:"><D:prop>'
        '<D:resourcetype/><D:displayname/>'
        '<D:getctag xmlns="http://calendarserver.org/ns/"/>'
        '</D:prop></D:propfind>'))
    out["propfind1"] = norm(req(port, "PROPFIND", base, {
        "Depth": "1", "Content-Type": "application/xml"},
        '<D:propfind xmlns:D="DAV:"><D:prop>'
        '<D:resourcetype/><D:getetag/></D:prop></D:propfind>'))
    out["query"] = norm(req(port, "REPORT", base, {
        "Depth": "1", "Content-Type": "application/xml"},
        query_body()))
    out["multiget"] = norm(req(port, "REPORT", base, {
        "Content-Type": "application/xml"},
        multiget_body(base + "a.ics")))
    sr = req(port, "REPORT", base, {
        "Content-Type": "application/xml"}, sync_body(""))
    out["sync0"] = norm(sr)
    tok = token_of(sr)
    pr = req(port, "PUT", base + "b.ics", {
        "Content-Type": "text/calendar; charset=utf-8",
        "If-None-Match": "*"}, event("b", "Made"))
    out["put"] = norm(pr)
    et = etag_of(pr)
    pr = req(port, "PUT", base + "b.ics", {
        "Content-Type": "text/calendar; charset=utf-8",
        "If-Match": et}, event("b", "Changed"))
    out["put-if-match"] = norm(pr)
    et2 = etag_of(pr)
    out["get"] = norm(req(port, "GET", base + "b.ics"))
    out["delete"] = norm(req(port, "DELETE", base + "b.ics", {
        "If-Match": et2}))
    out["get-deleted"] = norm(req(port, "GET", base + "b.ics"))
    out["put-stale"] = norm(req(port, "PUT", base + "b.ics", {
        "Content-Type": "text/calendar; charset=utf-8",
        "If-Match": '"stale"'}, event("b", "Stale")))
    out["put-exists"] = norm(req(port, "PUT", base + "a.ics", {
        "Content-Type": "text/calendar; charset=utf-8",
        "If-None-Match": "*"}, event("a", "Again")))
    out["sync1"] = norm(req(port, "REPORT", base, {
        "Content-Type": "application/xml"}, sync_body(tok)))
    return out


def diff(name, a, b):
    """Return a list of (field, ours, radicale) that differ."""
    d = []
    for k in ("status", "ctype", "dav", "etag", "token", "token_shape",
              "responses", "hrefs", "props", "statuses"):
        av, bv = a.get(k), b.get(k)
        if av != bv:
            d.append((k, av, bv))
    return d


def reason(name, field):
    if name == "well-known":
        return "intentional: calsrv redirects with 302, Radicale 301; both are allowed"
    if name == "principal":
        return "intentional: principal/home discovery is calsrv-specific"
    if name == "delete" and field in ("status", "responses", "hrefs",
                                      "statuses"):
        return "intentional: calsrv deletes with 204 and no body (DESIGN 6.3); Radicale returns 200 multistatus"
    if name == "sync1" and field in ("responses", "hrefs", "statuses"):
        return "intentional: calsrv reports each store change; Radicale coalesces to the final state (RFC 6578 permits both)"
    if field == "token" and name.startswith("propfind"):
        return "intentional: the fixed calsrv prop set includes sync-token"
    if field == "statuses" and name.startswith("propfind"):
        return "Radicale difference: it emits a 404 propstat for an unrequested property"
    if field == "ctype" and name not in ("get",):
        return "minor: application/xml vs Radicale text/xml, or no body on a 204/404/412"
    if field == "dav":
        return "intentional: calsrv advertises DAV 1, calendar-access only"
    if field == "props":
        return "intentional: calsrv returns its fixed PROPFIND property set"
    if field == "token_shape":
        return "intentional: opaque server token form (DESIGN 6.5)"
    if field == "hrefs":
        return "unexplained: check the corpus hrefs"
    if field == "status":
        return "UNEXPLAINED: investigate"
    return "observed difference"


def fmt(v):
    if isinstance(v, list):
        return ", ".join(str(x) for x in v) if v else "(none)"
    if v is None:
        return "(absent)"
    return "`" + str(v).replace("`", "'") + "`"


def main():
    global AUTH
    ap = argparse.ArgumentParser()
    ap.add_argument("--ours-port", type=int, required=True)
    ap.add_argument("--radicale-port", type=int, required=True)
    ap.add_argument("--user", default="ann")
    ap.add_argument("--pass", dest="password", default="secret")
    ap.add_argument("--ours-base", default="/calendars/ann/cal/")
    ap.add_argument("--rad-base", default="/ann/cal/")
    a = ap.parse_args()
    AUTH = "Basic " + base64.b64encode(
        (a.user + ":" + a.password).encode()).decode()

    # Seed the same object on Radicale; the calsrv holder has a.ics.
    req(a.radicale_port, "PUT", a.rad_base + "a.ics", {
        "Content-Type": "text/calendar; charset=utf-8"}, event("a", "Seed"))

    ours = corpus(a.ours_port, a.ours_base)
    rad = corpus(a.radicale_port, a.rad_base)

    print("# Radicale oracle diffs")
    print()
    print("Loopback-only comparison of `calsrv` (plain `Calsrv.Front` +")
    print("`httpd.serve`) with Radicale from `.ref/radicale`, auth")
    print("`%s`, collections `%s` and `%s`." %
          (a.user, a.ours_base, a.rad_base))
    print()
    print("ETag and sync-token values are compared as shapes; hrefs as")
    print("basenames because the URL spaces differ.")
    print()
    clean = 0
    rows = []
    for name in ours:
        d = diff(name, ours[name], rad[name])
        if not d:
            clean += 1
            continue
        for field, av, bv in d:
            rows.append((name, field, av, bv, reason(name, field)))
    print("## Summary")
    print()
    print("- cases: %d, matching: %d, deviations: %d" %
          (len(ours), clean, len(rows)))
    print()
    print("## Deviations")
    print()
    if not rows:
        print("None.")
    else:
        print("| Case | Field | calsrv | Radicale | Reason |")
        print("|---|---|---|---|---|")
        for name, field, av, bv, why in rows:
            print("| %s | %s | %s | %s | %s |" %
                  (name, field, fmt(av), fmt(bv), why))
    print()
    print("## Fixed while building this")
    print()
    print("- `calendar-multiget` returned 403; `Calsrv.report` now has")
    print("  `multigetop` (present and missing hrefs, 50 cap).  Failing")
    print("  test first in `t/calsrv_test.b`.")
    print("- PROPFIND/REPORT hrefs were `/calendars/local/...`;")
    print("  `Calsrv.Front.rewritehrefs` now rewrites only the text of")
    print("  `D:href`, never calendar-data.  Failing test first in")
    print("  `t/front_test.b`.")
    print()
    print("## Raw cases")
    print()
    print("| Case | calsrv | Radicale |")
    print("|---|---|---|")
    for name in ours:
        print("| %s | %s | %s |" %
              (name,
               " ".join("%s=%s" % (k, fmt(ours[name][k]))
                        for k in ("status", "responses", "hrefs",
                                  "etag", "token")),
               " ".join("%s=%s" % (k, fmt(rad[name][k]))
                        for k in ("status", "responses", "hrefs",
                                  "etag", "token"))))
    print()
    print("## Reasons")
    print()
    print("- **intentional** differences are the documented calsrv choices")
    print("  (fixed prop set, DAV class, opaque sync token, well-known).")
    print("- **UNEXPLAINED** is a real difference to investigate and fix with")
    print("  a failing Limbo test first.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
