#!/usr/bin/env python3
"""Minimal CalDAV-ish Digest challenge for the client tests.

Radicale has no HTTP Digest backend, so this fixture supplies a Digest
challenge and returns the two PROPFIND properties discover() needs.  It
is not a CalDAV server.

Usage: digest_caldav.py port user pass mode
mode: md5 (qop auth), sha256 (SHA-256, qop auth), authint (SHA-256,
qop auth-int).
"""
import hashlib
import http.server
import sys

PORT = int(sys.argv[1])
USER = sys.argv[2]
PASS = sys.argv[3]
MODE = sys.argv[4] if len(sys.argv) > 4 else "md5"
REALM = "limbo"
NONCE = "0123456789abcdef0123456789abcdef"

if MODE == "authint":
    ALG = "SHA-256"
    QOP = "auth-int"
elif MODE == "sha256":
    ALG = "SHA-256"
    QOP = "auth"
else:
    ALG = "MD5"
    QOP = "auth"


def h(data):
    name = "sha256" if ALG == "SHA-256" else "md5"
    return hashlib.new(name, data.encode("utf-8")).hexdigest()


def params(value):
    out = {}
    i = 0
    while i < len(value):
        while i < len(value) and value[i] in " ,\t":
            i += 1
        j = i
        while j < len(value) and value[j] != "=":
            j += 1
        if j >= len(value):
            break
        name = value[i:j].strip().lower()
        i = j + 1
        if i < len(value) and value[i] == '"':
            i += 1
            j = value.find('"', i)
            if j < 0:
                break
            val = value[i:j]
            i = j + 1
        else:
            j = i
            while j < len(value) and value[j] != ",":
                j += 1
            val = value[i:j].strip()
            i = j
        out[name] = val
    return out


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def challenge(self):
        self.send_response(401)
        self.send_header("WWW-Authenticate",
                         'Digest realm="%s", nonce="%s", qop="%s", algorithm=%s'
                         % (REALM, NONCE, QOP, ALG))
        self.send_header("Content-Length", "0")
        self.end_headers()

    def authorized(self, body):
        hdr = self.headers.get("Authorization", "")
        if not hdr.startswith("Digest "):
            return False
        p = params(hdr[len("Digest "):])
        if p.get("username") != USER or p.get("realm") != REALM or p.get("nonce") != NONCE:
            return False
        if p.get("algorithm", "MD5") != ALG:
            return False
        uri = p.get("uri")
        ha1 = h("%s:%s:%s" % (USER, REALM, PASS))
        if p.get("qop") == "auth-int":
            ha2 = h("%s:%s:%s" % (self.command, uri, h(body)))
        else:
            ha2 = h("%s:%s" % (self.command, uri))
        if p.get("qop"):
            want = h("%s:%s:%s:%s:%s:%s" % (ha1, NONCE, p.get("nc", ""),
                                           p.get("cnonce", ""), p.get("qop"), ha2))
        else:
            want = h("%s:%s:%s" % (ha1, NONCE, ha2))
        return want == p.get("response")

    def do_PROPFIND(self):
        n = int(self.headers.get("Content-Length", "0") or 0)
        body = self.rfile.read(n).decode("utf-8", "replace") if n else ""
        if not self.authorized(body):
            self.challenge()
            return
        out = ('<?xml version="1.0" encoding="utf-8"?>'
               '<D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">'
               '<D:response><D:href>/ann/</D:href><D:propstat><D:prop>'
               '<D:current-user-principal><D:href>/ann/</D:href></D:current-user-principal>'
               '<C:calendar-home-set><D:href>/ann/</D:href></C:calendar-home-set>'
               '</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>'
               '</D:response></D:multistatus>').encode("utf-8")
        self.send_response(207)
        self.send_header("Content-Type", "application/xml; charset=utf-8")
        self.send_header("Content-Length", str(len(out)))
        self.end_headers()
        self.wfile.write(out)


class Server(http.server.ThreadingHTTPServer):
    allow_reuse_address = True


Server(("127.0.0.1", PORT), Handler).serve_forever()
