implement HttpdTest;

# HTTP wire format: parse one request and render one response, no socket.

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "httpd.m";
	httpd: Httpd;
	Request, Response, Header, Limits: import httpd;
	Tlsconf, Conncap: import httpd;

include "tls.m";
	tlsclient: TLS;
	Conn, Config: import tlsclient;

HttpdTest: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

strstr(s, sub: string): int
{
	for(i := 0; i+len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return i;
	return -1;
}

certcount(l: list of array of byte): int
{
	n := 0;
	for(; l != nil; l = tl l)
		n++;
	return n;
}

serveok(nil: ref Request): ref Response
{
	return ref Response(200, "", nil, array of byte "ok");
}

runserver(rfd, wfd: ref Sys->FD, done: chan of string)
{
	done <-= httpd->serveconn(rfd, wfd, serveok, nil);
}

readresp(fd: ref Sys->FD): string
{
	buf := array[8192] of byte;
	n := 0;
	cl := -1;
	hdr := -1;
	for(;;){
		m := sys->read(fd, buf[n:], len buf - n);
		if(m <= 0)
			break;
		n += m;
		s := string buf[0:n];
		if(hdr < 0)
			hdr = strstr(s, "\r\n\r\n");
		if(hdr >= 0 && cl < 0){
			i := strstr(s, "Content-Length: ");
			if(i >= 0){
				j := i + len "Content-Length: ";
				cl = 0;
				while(j < len s && s[j] >= '0' && s[j] <= '9'){
					cl = cl*10 + int (s[j] - '0');
					j++;
				}
			}
		}
		if(hdr >= 0 && cl >= 0 && n >= hdr+4+cl)
			break;
	}
	return string buf[0:n];
}

readhead(fd: ref Sys->FD): string
{
	buf := array[4096] of byte;
	n := 0;
	for(;;){
		m := sys->read(fd, buf[n:], len buf - n);
		if(m <= 0)
			break;
		n += m;
		if(strstr(string buf[0:n], "\r\n\r\n") >= 0)
			break;
	}
	return string buf[0:n];
}

readconn(c: ref Conn): string
{
	buf := array[8192] of byte;
	n := 0;
	cl := -1;
	hdr := -1;
	for(;;){
		m := c.read(buf[n:], len buf - n);
		if(m <= 0)
			break;
		n += m;
		s := string buf[0:n];
		if(hdr < 0)
			hdr = strstr(s, "\r\n\r\n");
		if(hdr >= 0 && cl < 0){
			i := strstr(s, "Content-Length: ");
			if(i >= 0){
				j := i + len "Content-Length: ";
				cl = 0;
				while(j < len s && s[j] >= '0' && s[j] <= '9'){
					cl = cl*10 + int (s[j] - '0');
					j++;
				}
			}
		}
		if(hdr >= 0 && cl >= 0 && n >= hdr+4+cl)
			break;
	}
	return string buf[0:n];
}

netaddr(dir: string): string
{
	fd := sys->open(dir + "/local", Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[128] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	s := string buf[0:n];
	i := 0;
	while(i < len s && s[i] != '\n' && s[i] != '\r' && s[i] != ' ')
		i++;
	return s[0:i];
}

tlsdial(addr: string): (ref Conn, string)
{
	(ok, dc) := sys->dial("tcp!" + addr, nil);
	if(ok < 0)
		return (nil, sys->sprint("%r"));
	fd := sys->open(dc.dir + "/data", Sys->ORDWR);
	if(fd == nil)
		return (nil, sys->sprint("%r"));
	cfg := tlsclient->defaultconfig();
	cfg.servername = "limbo-test-leaf";
	cfg.insecure = 1;
	return tlsclient->client(fd, cfg);
}

readconnch(c: ref Conn, ch: chan of string)
{
	ch <-= readconn(c);
}

readfd(fd: ref Sys->FD, c: chan of int)
{
	buf := array[64] of byte;
	c <-= sys->read(fd, buf, len buf);
}

sleept(c: chan of int, secs: int)
{
	sys->sleep(secs * 1000);
	c <-= 1;
}

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	httpd = load Httpd Httpd->PATH;
	tlsclient = load TLS TLS->PATH;
	if(tlsclient == nil)
		raise "fail:load:tls";
	if((te := tlsclient->init()) != nil)
		raise "fail:tls:" + te;
	if(testing == nil || httpd == nil)
		raise "fail:load";
	testing->init();
	t := testing->newT("httpd wire");

	get := "GET /calendars/local/cal/ HTTP/1.1\r\nHost: x\r\nDepth: 1\r\n\r\n";
	req: ref Request;
	used: int;
	err: string;
	(req, used, err) = httpd->parse(array of byte get, nil);
	t.assert(err == nil, "parse get: " + err);
	t.asserteq(used, len get, "get consumed");
	if(req != nil){
		t.assertseq(req.method, "GET", "method");
		t.assertseq(req.target, "/calendars/local/cal/", "target");
		t.assertseq(req.version, "HTTP/1.1", "version");
	}

	body := "BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n";
	put := "PUT /calendars/local/cal/u1.ics HTTP/1.1\r\nContent-Length: " +
		string len body + "\r\n\r\n" + body + "NEXT";
	(req, used, err) = httpd->parse(array of byte put, nil);
	t.assert(err == nil, "parse put: " + err);
	t.asserteq(used, len put - 4, "put consumed");
	if(req != nil)
		t.assertseq(string req.body, body, "put body");

	chunked := "PUT /calendars/local/cal/u2.ics HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n" +
		"5\r\nhello\r\n6\r\n world\r\n0\r\n\r\nREST";
	(req, used, err) = httpd->parse(array of byte chunked, nil);
	t.assert(err == nil, "parse chunked: " + err);
	if(req != nil)
		t.assertseq(string req.body, "hello world", "chunked body");
	t.asserteq(used, len chunked - 4, "chunked consumed");

	lim := ref Limits(100, 20, 4, 8, 100, 30000, 0, 0);
	dreq: ref Request;
	dused: int;
	(dreq, dused, err) = httpd->parse(array of byte get, lim);
	t.assert(err != nil, "header limit");

	bad := "POST / HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 1\r\n\r\nx";
	(dreq, dused, err) = httpd->parse(array of byte bad, nil);
	t.assert(err != nil, "duplicate content-length");

	bad = "POST / HTTP/1.1\r\nContent-Length: 1\r\nTransfer-Encoding: chunked\r\n\r\nx";
	(dreq, dused, err) = httpd->parse(array of byte bad, nil);
	t.assert(err != nil, "content-length and transfer-encoding");

	bad = "GET / HTTP/1.1\r\n folded: x\r\n\r\n";
	(dreq, dused, err) = httpd->parse(array of byte bad, nil);
	t.assert(err != nil, "obsolete folding");

	bad = "GET / HTTP/2.0\r\n\r\n";
	(dreq, dused, err) = httpd->parse(array of byte bad, nil);
	t.assert(err != nil, "bad version");

	bad = "GET / HTTP/1.1\r\n";
	(dreq, dused, err) = httpd->parse(array of byte bad, nil);
	t.assert(err != nil, "incomplete headers");

	# render
	resp := ref Response(200, "", nil, array of byte "hello");
	out := string httpd->render(resp);
	t.assert(strstr(out, "HTTP/1.1 200 OK\r\n") == 0, "render status");
	t.assert(strstr(out, "Server: limbo-caldav\r\n") > 0, "render server");
	t.assert(strstr(out, "Content-Length: 5\r\n") > 0, "render length");
	t.assert(strstr(out, "\r\n\r\nhello") > 0, "render body");

	resp = ref Response(204, "", nil, array of byte "ignored");
	out = string httpd->render(resp);
	t.assert(strstr(out, "HTTP/1.1 204 No Content\r\n") == 0, "render 204");
	t.assert(strstr(out, "Content-Length: 0\r\n") > 0, "render 204 length");
	t.assert(strstr(out, "ignored") < 0, "render 204 body");

	resp = ref Response(404, "Gone", ref Header("X-Test", "1") :: nil,
		array of byte "no");
	out = string httpd->render(resp);
	t.assert(strstr(out, "HTTP/1.1 404 Gone\r\n") == 0, "render custom reason");
	t.assert(strstr(out, "X-Test: 1\r\n") > 0, "render header");

	t.asserteq(httpd->bodycap("PUT"), 10*1024*1024, "put cap");
	t.asserteq(httpd->bodycap("REPORT"), 1024*1024, "report cap");
	t.asserteq(httpd->bodycap("GET"), 0, "get cap");
	t.asserteq(httpd->checklength("PUT", 10*1024*1024), 0, "put at cap");
	t.asserteq(httpd->checklength("PUT", 10*1024*1024+1), 413, "put over cap");
	t.asserteq(httpd->checklength("REPORT", 1024*1024+1), 413, "xml over cap");
	t.asserteq(httpd->checklength("GET", 100), 0, "get body ignored");
	t.asserteq(httpd->keepalive("HTTP/1.1", "", 0, 100), 1, "1.1 keepalive");
	t.asserteq(httpd->keepalive("HTTP/1.1", "close", 0, 100), 0, "close header");
	t.asserteq(httpd->keepalive("HTTP/1.0", "", 0, 100), 0, "1.0 default close");
	t.asserteq(httpd->keepalive("HTTP/1.0", "keep-alive", 0, 100), 1, "1.0 keepalive");
	t.asserteq(httpd->keepalive("HTTP/1.1", "", 100, 100), 0, "max requests");

	# Pre-auth connection caps: per source and total, with release.
	cap := httpd->capnew(ref Limits(0, 0, 0, 0, 0, 0, 2, 3));
	t.asserteq(cap.allow("a"), 1, "cap first a");
	t.asserteq(cap.allow("a"), 1, "cap second a");
	t.asserteq(cap.allow("a"), 0, "cap per-source");
	t.asserteq(cap.allow("b"), 1, "cap other source");
	cap.release("a");
	t.asserteq(cap.allow("c"), 1, "cap total slot after release");
	t.asserteq(cap.allow("a"), 0, "cap total refuses");
	t.asserteq(cap.allow("b"), 0, "cap per-source still refuses");

	# Expect: 100-continue gets an interim response before the body.
	ec2s := array[2] of ref Sys->FD;
	es2c := array[2] of ref Sys->FD;
	t.assert(sys->pipe(ec2s) == 0 && sys->pipe(es2c) == 0, "expect pipes");
	edone := chan of string;
	spawn runserver(ec2s[0], es2c[1], edone);
	ehdr := "PUT /u HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\nExpect: 100-continue\r\n\r\n";
	sys->write(ec2s[1], array of byte ehdr, len ehdr);
	eint := readhead(es2c[0]);
	t.assert(strstr(eint, "HTTP/1.1 100 Continue\r\n") == 0, "interim 100");
	sys->write(ec2s[1], array of byte "hello", 5);
	efin := readresp(es2c[0]);
	t.assert(strstr(efin, "HTTP/1.1 200 OK\r\n") == 0, "expect final 200");
	ec2s[1] = nil;
	eerr := <-edone;
	t.assert(eerr == nil, "expect end: " + eerr);

	# An unsupported expectation is 417 without reading the body.
	uc2s := array[2] of ref Sys->FD;
	us2c := array[2] of ref Sys->FD;
	t.assert(sys->pipe(uc2s) == 0 && sys->pipe(us2c) == 0, "417 pipes");
	udone := chan of string;
	spawn runserver(uc2s[0], us2c[1], udone);
	uhdr := "PUT /u HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\nExpect: 200-ok\r\n\r\n";
	sys->write(uc2s[1], array of byte uhdr, len uhdr);
	uresp := readresp(us2c[0]);
	t.assert(strstr(uresp, "HTTP/1.1 417 Expectation Failed\r\n") == 0, "417 expectation");
	uc2s[1] = nil;
	uerr := <-udone;
	t.assert(uerr != nil, "417 closed");

	# Two pipelined requests in one write are answered in order.
	pc2s := array[2] of ref Sys->FD;
	ps2c := array[2] of ref Sys->FD;
	t.assert(sys->pipe(pc2s) == 0 && sys->pipe(ps2c) == 0, "pipeline pipes");
	pdone := chan of string;
	spawn runserver(pc2s[0], ps2c[1], pdone);
	pq := "GET /one HTTP/1.1\r\nHost: x\r\n\r\n" +
		"GET /two HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n";
	sys->write(pc2s[1], array of byte pq, len pq);
	p1 := readresp(ps2c[0]);
	p2 := readresp(ps2c[0]);
	t.assert(strstr(p1, "HTTP/1.1 200 OK\r\n") == 0, "pipeline first");
	t.assert(strstr(p2, "HTTP/1.1 200 OK\r\n") == 0, "pipeline second");
	t.assert(strstr(p2, "Connection: close\r\n") > 0, "pipeline second close");
	pc2s[1] = nil;
	perr := <-pdone;
	t.assert(perr == nil, "pipeline end: " + perr);

	# Listener cap: a second connection over the total is refused 503.
	(lok, lac) := sys->announce("tcp!127.0.0.1!0");
	t.assert(lok >= 0, "cap announce");
	if(lok >= 0){
		clim := ref Limits(0, 0, 0, 0, 10, 5000, 1, 1);
		t.assert(httpd->acceptplain(lac, serveok, clim) == nil,
			"cap accept start");
		laddr := netaddr(lac.dir);
		(fok, fdc) := sys->dial("tcp!" + laddr, nil);
		t.assert(fok >= 0, "cap first dial");
		if(fok >= 0){
			ffd := sys->open(fdc.dir + "/data", Sys->ORDWR);
			q := "GET / HTTP/1.1\r\nHost: x\r\n\r\n";
			sys->write(ffd, array of byte q, len q);
			fr := readresp(ffd);
			t.assert(strstr(fr, "HTTP/1.1 200 OK\r\n") == 0,
				"cap first 200");
			(sok, sdc) := sys->dial("tcp!" + laddr, nil);
			t.assert(sok >= 0, "cap second dial");
			if(sok >= 0){
				sfd := sys->open(sdc.dir + "/data", Sys->ORDWR);
				sr := readresp(sfd);
				t.assert(strstr(sr,
					"HTTP/1.1 503 Service Unavailable\r\n") == 0,
					"cap second 503");
				sfd = nil;
			}
			ffd = nil;
			if(fdc.cfd != nil)
				sys->fprint(fdc.cfd, "hangup");
			sys->sleep(500);
			(tok, tdc) := sys->dial("tcp!" + laddr, nil);
			t.assert(tok >= 0, "cap third dial");
			if(tok >= 0){
				tfd := sys->open(tdc.dir + "/data", Sys->ORDWR);
				sys->write(tfd, array of byte q, len q);
				tr := readresp(tfd);
				t.assert(strstr(tr, "HTTP/1.1 200 OK\r\n") == 0,
					"cap release frees slot");
				tfd = nil;
			}
		}
		sys->fprint(lac.cfd, "hangup");
	}

	# ALPN and the pure TLS server configuration
	al: list of string;
	e: string;
	(al, e) = httpd->alpnparse("http/1.1");
	t.assert(e == nil, "alpn parse");
	t.assertseq(hd al, "http/1.1", "alpn one");
	t.assert(tl al == nil, "alpn one only");
	(al, e) = httpd->alpnparse("http/1.1, h2");
	t.assert(e == nil, "alpn parse two");
	t.assertseq(hd al, "http/1.1", "alpn first");
	t.assertseq(hd tl al, "h2", "alpn second");
	t.assert(tl tl al == nil, "alpn two");
	(al, e) = httpd->alpnparse("http/1.1,http/1.1");
	t.assert(e == nil && tl al == nil, "alpn dedup");
	(al, e) = httpd->alpnparse("");
	t.assert(al == nil && e != nil, "alpn missing");
	(al, e) = httpd->alpnparse("http/1.1,,h2");
	t.assert(al == nil && e != nil, "alpn empty element");
	(al, e) = httpd->alpnparse("http/1.1 h2");
	t.assert(al == nil && e != nil, "alpn space");
	t.assertseq(httpd->alpnselect("h2" :: "http/1.1" :: nil,
		"http/1.1" :: "h2" :: nil), "http/1.1", "alpn server order");
	t.assert(httpd->alpnselect("h2" :: nil, "http/1.1" :: nil) == nil,
		"alpn no overlap");

	tc: ref Tlsconf;
	(tc, e) = httpd->tlsconf("/lib/tls/cert.pem", "/lib/tls/key.pem",
		"http/1.1");
	t.assert(tc != nil && e == nil, "tls conf");
	t.assertseq(tc.certfile, "/lib/tls/cert.pem", "tls cert path");
	t.assertseq(hd tc.alpn, "http/1.1", "tls alpn");
	(tc, e) = httpd->tlsconf("", "key.pem", "http/1.1");
	t.assert(tc == nil && e != nil, "tls no cert");
	(tc, e) = httpd->tlsconf("cert.pem", "", "http/1.1");
	t.assert(tc == nil && e != nil, "tls no key");
	(tc, e) = httpd->tlsconf("cert.pem", "key.pem", "");
	t.assert(tc == nil && e != nil, "tls no alpn");
	(tc, e) = httpd->tlsconf("cert.pem", "key.pem", "h2");
	t.assert(tc == nil && e != nil, "tls h2 refused");

	# PEM loading: the chain and the leaf's P-256 key
	pem := "/lib/testdata/tls/";
	(tc, e) = httpd->tlsload(pem+"chain.pem", pem+"leaf-key.pem", "http/1.1");
	t.assert(tc != nil && e == nil, "tls load");
	if(tc != nil){
		t.asserteq(certcount(tc.certs), 2, "tls chain blocks");
		t.asserteq(len tc.key, 32, "tls P-256 key");
		t.assertseq(hd tc.alpn, "http/1.1", "tls load alpn");
	}
	(tc, e) = httpd->tlsload(pem+"absent.pem", pem+"leaf-key.pem", "http/1.1");
	t.assert(tc == nil && e != nil, "tls missing certificate file");
	(tc, e) = httpd->tlsload(pem+"chain.pem", pem+"absent-key.pem", "http/1.1");
	t.assert(tc == nil && e != nil, "tls missing key file");
	(tc, e) = httpd->tlsload(pem+"leaf-key.pem", pem+"leaf-key.pem", "http/1.1");
	t.assert(tc == nil && e != nil, "tls file without a certificate");
	(tc, e) = httpd->tlsload(pem+"chain.pem", pem+"chain.pem", "http/1.1");
	t.assert(tc == nil && e != nil, "tls file without a key");
	(tc, e) = httpd->tlsload(pem+"chain.pem", pem+"rsa-key.pem", "http/1.1");
	t.assert(tc == nil && e != nil, "tls non-P-256 key");
	(tc, e) = httpd->tlsload(pem+"chain.pem", pem+"other-key.pem", "http/1.1");
	t.assert(tc == nil && e != nil, "tls key not the certificate's");

	t.assertseq(httpd->date(0), "Thu, 01 Jan 1970 00:00:00 GMT", "date epoch");
	resp = ref Response(200, "", nil, array of byte "x");
	out = string httpd->renderat(resp, 1, 0);
	t.assert(strstr(out, "Date: Thu, 01 Jan 1970 00:00:00 GMT\r\n") > 0, "date header");
	t.assert(strstr(out, "Connection: keep-alive\r\n") > 0, "keep-alive header");
	out = string httpd->renderat(resp, 0, 0);
	t.assert(strstr(out, "Connection: close\r\n") > 0, "close header");
	resp = ref Response(200, "", ref Header("Connection", "upgrade") :: nil, array of byte "x");
	out = string httpd->renderat(resp, 1, 0);
	t.assert(strstr(out, "Connection: upgrade\r\n") > 0, "explicit connection kept");

	# serveconn through a pair of in-process pipes, no socket.
	c2s := array[2] of ref Sys->FD;
	s2c := array[2] of ref Sys->FD;
	t.assert(sys->pipe(c2s) == 0, "pipe c2s");
	t.assert(sys->pipe(s2c) == 0, "pipe s2c");
	done := chan of string;
	spawn runserver(c2s[0], s2c[1], done);
	req1 := "GET / HTTP/1.1\r\nHost: x\r\n\r\n";
	sys->write(c2s[1], array of byte req1, len req1);
	r1 := readresp(s2c[0]);
	t.assert(strstr(r1, "HTTP/1.1 200 OK\r\n") == 0, "serve first status");
	t.assert(strstr(r1, "Connection: keep-alive\r\n") > 0, "serve keepalive");
	t.assert(strstr(r1, "\r\n\r\nok") > 0, "serve body");
	req2 := "GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n";
	sys->write(c2s[1], array of byte req2, len req2);
	r2 := readresp(s2c[0]);
	t.assert(strstr(r2, "Connection: close\r\n") > 0, "serve close");
	c2s[1] = nil;
	serr := <-done;
	t.assert(serr == nil, "serve end: " + serr);

	# TLS accept loop, loopback only inside the test.
	(tc, e) = httpd->tlsload(pem+"chain.pem", pem+"leaf-key.pem", "http/1.1");
	t.assert(tc != nil && e == nil, "tls accept config");
	if(tc != nil){
		(aok, ac) := sys->announce("tcp!127.0.0.1!0");
		t.assert(aok >= 0, "tls announce");
		if(aok >= 0){
			t.assert(httpd->accepttls(ac, tc, serveok, nil) == nil,
				"tls accept start");
			laddr := netaddr(ac.dir);
			t.assert(laddr != nil, "tls local address");
			(cok, dc) := sys->dial("tcp!" + laddr, nil);
			t.assert(cok >= 0, "tls dial");
			if(cok >= 0){
				dfd := sys->open(dc.dir + "/data", Sys->ORDWR);
				t.assert(dfd != nil, "tls data fd");
				if(dfd != nil){
					ccfg := tlsclient->defaultconfig();
					ccfg.servername = "limbo-test-leaf";
					ccfg.insecure = 1;
					conn: ref Conn;
					(conn, e) = tlsclient->client(dfd, ccfg);
					t.assert(conn != nil, "tls handshake: " + e);
					if(conn != nil){
						rq := "GET /tls HTTP/1.1\r\nHost: x\r\n" +
							"Connection: close\r\n\r\n";
						t.asserteq(conn.write(array of byte rq, len rq),
							len rq, "tls write");
						tr := readconn(conn);
						t.assert(strstr(tr, "HTTP/1.1 200 OK\r\n") == 0,
							"tls response");
						t.assert(strstr(tr, "\r\n\r\nok") > 0,
							"tls body");
						conn.close();
					}
				}
			}
			sys->fprint(ac.cfd, "hangup");
		}

		# A connection that sends no ClientHello is ended by the
		# handshake watchdog; the read returns at or before 5 s.
		(wok, wac) := sys->announce("tcp!127.0.0.1!0");
		t.assert(wok >= 0, "tls watchdog announce");
		if(wok >= 0){
			tc.handshake = 1;
			t.assert(httpd->accepttls(wac, tc, serveok, nil) == nil,
				"tls watchdog start");
			(dok, wdc) := sys->dial("tcp!" + netaddr(wac.dir), nil);
			t.assert(dok >= 0, "tls watchdog dial");
			if(dok >= 0){
				wfd := sys->open(wdc.dir + "/data", Sys->ORDWR);
				t.assert(wfd != nil, "tls watchdog fd");
				if(wfd != nil){
					wdone := chan[1] of int;
					spawn readfd(wfd, wdone);
					wt := chan[1] of int;
					spawn sleept(wt, 5);
					alt {
					rn := <-wdone =>
						t.assert(rn <= 0,
							"tls watchdog closed");
					<-wt =>
						t.assert(0,
							"tls watchdog did not close");
					}
				}
			}
			sys->fprint(wac.cfd, "hangup");
		}
	}

	# Limits.idle: a keep-alive survives a short pause, then silence
	# ends the connection
	if(tc != nil){
		lim := ref Limits(0, 0, 0, 0, 0, 1000, 0, 0);
		(iok, iac) := sys->announce("tcp!127.0.0.1!0");
		t.assert(iok >= 0, "idle announce");
		if(iok >= 0){
			t.assert(httpd->accepttls(iac, tc, serveok, lim) == nil,
				"idle accept");
			(ic, ie) := tlsdial(netaddr(iac.dir));
			t.assert(ic != nil, "idle handshake: " + ie);
			if(ic != nil){
				q1 := "GET / HTTP/1.1\r\nHost: x\r\n\r\n";
				ic.write(array of byte q1, len q1);
				ir := readconn(ic);
				t.assert(strstr(ir, "HTTP/1.1 200 OK\r\n") == 0,
					"idle first 200");
				sys->sleep(400);
				ic.write(array of byte q1, len q1);
				ir = readconn(ic);
				t.assert(strstr(ir, "HTTP/1.1 200 OK\r\n") == 0,
					"idle second 200");
				ich := chan[1] of string;
				spawn readconnch(ic, ich);
				it := chan[1] of int;
				spawn sleept(it, 4);
				alt {
				z := <-ich =>
					t.assert(z == "", "idle closed");
				<-it =>
					t.assert(0, "idle did not close");
				}
				ic.close();
			}
			sys->fprint(iac.cfd, "hangup");
		}
	}

	finish(t);
}

finish(t: ref Testing->T)
{
	if(testing->done(t)){
		testing->summary(1, 0, 0);
		return;
	}
	if(t.skipped){
		testing->summary(0, 0, 1);
		return;
	}
	testing->summary(1, 1, 0);
	raise "fail:httpd tests failed";
}
