#!/usr/bin/env python3
"""Minimal CalDAV-ish Digest challenge for the client tests.

Radicale 3.9 has no HTTP Digest backend, so this small server supplies a
Digest challenge and returns the two PROPFIND properties discover()
needs.  It is only a test fixture; it is not a CalDAV server.
"""
import hashlib
import http.server
import sys

PORT = int(sys.argv[1])
USER = sys.argv[2]
PASS = sys.argv[3]
REALM = "limbo"
NONCE = "0123456789abcdef0123456789abcdef"


def md5(s):
    return hashlib.md5(s.encode("utf-8")).hexdigest()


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
                         'Digest realm="%s", nonce="%s", qop="auth", algorithm=MD5' % (REALM, NONCE))
        self.send_header("Content-Length", "0")
        self.end_headers()

    def authorized(self):
        h = self.headers.get("Authorization", "")
        if not h.startswith("Digest "):
            return False
        p = params(h[len("Digest "):])
        if p.get("username") != USER or p.get("realm") != REALM or p.get("nonce") != NONCE:
            return False
        qop = p.get("qop")
        uri = p.get("uri")
        ha1 = md5("%s:%s:%s" % (USER, REALM, PASS))
        ha2 = md5("%s:%s" % (self.command, uri))
        if qop == "auth":
            want = md5("%s:%s:%s:%s:%s:%s" % (ha1, NONCE, p.get("nc", ""),
                                             p.get("cnonce", ""), qop, ha2))
        else:
            want = md5("%s:%s:%s" % (ha1, NONCE, ha2))
        return want == p.get("response")

    def do_PROPFIND(self):
        n = int(self.headers.get("Content-Length", "0") or 0)
        if n:
            self.rfile.read(n)
        if not self.authorized():
            self.challenge()
            return
        body = ('<?xml version="1.0" encoding="utf-8"?>'
                '<D:multistatus xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">'
                '<D:response><D:href>/ann/</D:href><D:propstat><D:prop>'
                '<D:current-user-principal><D:href>/ann/</D:href></D:current-user-principal>'
                '<C:calendar-home-set><D:href>/ann/</D:href></C:calendar-home-set>'
                '</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>'
                '</D:response></D:multistatus>').encode("utf-8")
        self.send_response(207)
        self.send_header("Content-Type", "application/xml; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


class Server(http.server.ThreadingHTTPServer):
    allow_reuse_address = True


server = Server(("127.0.0.1", PORT), Handler)
server.serve_forever()
