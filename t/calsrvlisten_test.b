implement CalsrvListenTest;

# The calsrv TLS entry point over loopback: store, ACL, authsrv, PEM
# loading and Httpd.accepttls.  The client verifies the server against
# the test CA installed in /lib/certs; no insecure mode.

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "caldev.m";
	caldev: Caldev;
	Store, Entry: import caldev;

include "calsrv.m";
	calsrv: Calsrv;
	Config: import calsrv;

include "tls.m";
	tls: TLS;
	Conn: import tls;

CalsrvListenTest: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

epoch(): string
{
	fd := sys->open("/dev/time", Sys->OREAD);
	if(fd == nil)
		return "0";
	buf := array[64] of byte;
	n := sys->read(fd, buf, len buf);
	s := string buf[0:n];
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return s[0:i];
	return s;
}

strstr(s, sub: string): int
{
	for(i := 0; i+len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return i;
	return -1;
}

hasprefix(s, p: string): int
{
	return len s >= len p && s[0:len p] == p;
}

readfile(path: string): array of byte
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	(ok, d) := sys->fstat(fd);
	if(ok < 0){
		fd = nil;
		return nil;
	}
	a := array[int d.length] of byte;
	n := sys->read(fd, a, len a);
	fd = nil;
	if(n < 0)
		return nil;
	return a[0:n];
}

writefile(path: string, a: array of byte)
{
	fd := sys->create(path, Sys->OWRITE, 8r644);
	if(fd == nil)
		return;
	sys->write(fd, a, len a);
	fd = nil;
}

copyfile(src, dst: string)
{
	a := readfile(src);
	if(a != nil)
		writefile(dst, a);
}

event(uid, summary: string): array of byte
{
	return array of byte ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"+
		"PRODID:-//limbo-caldav//EN\r\nBEGIN:VEVENT\r\nUID:"+uid+"\r\n"+
		"DTSTAMP:20260101T000000Z\r\nDTSTART:20260115T090000Z\r\n"+
		"DTEND:20260115T100000Z\r\nSUMMARY:"+summary+"\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n");
}

fakeauth(fio: ref Sys->FileIO)
{
	req := "";
	for(;;){
		alt {
		(nil, nil, nil, rc) := <-fio.read =>
			if(rc == nil)
				continue;
			reply := "deny\n";
			(nf, lines) := sys->tokenize(req, "\n");
			if(nf >= 1){
				first := hd lines;
				if(hasprefix(first, "version ")){
					if(first[len "version ":] == "ann")
						reply = "version 1\n";
				}else if(nf >= 2 && first == "ann" &&
					 hd tl lines == "secret")
					reply = "ok 1\n";
			}
			rc <-= (array of byte reply, nil);
			req = "";
		(nil, data, nil, wc) := <-fio.write =>
			if(wc == nil)
				continue;
			req += string data;
			wc <-= (len data, nil);
		}
	}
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

tlsdial(addr, name: string): (ref Conn, string)
{
	(ok, dc) := sys->dial("tcp!" + addr, nil);
	if(ok < 0)
		return (nil, sys->sprint("%r"));
	fd := sys->open(dc.dir + "/data", Sys->ORDWR);
	if(fd == nil)
		return (nil, sys->sprint("%r"));
	cfg := tls->defaultconfig();
	cfg.servername = name;
	return tls->client(fd, cfg);
}

reqconn(c: ref Conn, q: string): string
{
	if(c.write(array of byte q, len q) != len q)
		return "";
	return readconn(c);
}

etagof(resp: string): string
{
	i := strstr(resp, "ETag: ");
	if(i < 0)
		return "";
	i += len "ETag: ";
	j := i;
	while(j < len resp && resp[j] != '\r' && resp[j] != '\n')
		j++;
	return resp[i:j];
}

readstr(fd: ref Sys->FD, c: chan of string)
{
	buf := array[512] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		c <-= "";
	else
		c <-= string buf[0:n];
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

plainhttp(addr: string): string
{
	(ok, dc) := sys->dial("tcp!" + addr, nil);
	if(ok < 0)
		return "timeout";
	fd := sys->open(dc.dir + "/data", Sys->ORDWR);
	if(fd == nil)
		return "timeout";
	q := "GET / HTTP/1.1\r\nHost: x\r\n\r\n";
	sys->write(fd, array of byte q, len q);
	got := chan[1] of string;
	spawn readstr(fd, got);
	tm := chan[1] of int;
	spawn sleept(tm, 5);
	alt {
	r := <-got =>
		return r;
	<-tm =>
		return "timeout";
	}
}

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	caldev = load Caldev Caldev->PATH;
	calsrv = load Calsrv Calsrv->PATH;
	tls = load TLS TLS->PATH;
	if(testing == nil || caldev == nil || calsrv == nil || tls == nil)
		raise "fail:load";
	if((te := tls->init()) != nil)
		raise "fail:tls:" + te;
	testing->init();
	testing->own();
	t := testing->newT("calsrv tls");

	# authsrv: a file2chan userpasswd that knows ann/secret
	adir := "/tmp/calsrv-tls-auth-" + epoch();
	sys->create(adir, Sys->OREAD, 8r777|Sys->DMDIR);
	sys->bind("#s", adir, Sys->MREPL);
	fio := sys->file2chan(adir, "userpasswd");
	t.assert(fio != nil, "file2chan: " + sys->sprint("%r"));
	if(fio == nil)
		raise "fail:file2chan";
	spawn fakeauth(fio);

	root := "/tmp/calsrv-tls-store-" + epoch();
	sys->create(root, Sys->OREAD, 8r777|Sys->DMDIR);
	st: ref Store;
	e: string;
	(st, e) = caldev->initstore(root);
	t.assert(st != nil, "store: " + e);
	if(st == nil)
		raise "fail:store";
	se: ref Entry;
	(se, e) = caldev->write(st, "cal", "a", event("a", "Seed"));
	t.assert(e == nil, "seed: " + e);
	afd := sys->create(root + "/acl", Sys->OWRITE, 8r600);
	if(afd != nil){
		sys->fprint(afd, "ann cal rw\n");
		afd = nil;
	}

	tlsdir := root + "/tls";
	sys->create(tlsdir, Sys->OREAD, 8r777|Sys->DMDIR);
	copyfile("/lib/testdata/tls/chain.pem", tlsdir + "/cert.pem");
	copyfile("/lib/testdata/tls/leaf-key.pem", tlsdir + "/key.pem");
	writefile(root + "/config", array of byte "tlsgen 1\n");

	cfgpath := root + "/calsrv.config";
	cfgtxt := "root " + root + "\n" +
		"base https://127.0.0.1\n" +
		"listen tcp!127.0.0.1!0\n" +
		"cert tls/cert.pem\n" +
		"key tls/key.pem\n" +
		"authsrv " + adir + "\n" +
		"alpn http/1.1\n" +
		"handshake 2\n";
	writefile(cfgpath, array of byte cfgtxt);

	capath := "/lib/certs/limbo-test-ca.der";
	ca := readfile(capath);
	t.assert(ca != nil, "test CA installed");
	if(ca == nil)
		raise "fail:no test CA";

	laddr: string;
	(cfg, ce) := calsrv->config(cfgpath);
	t.assert(cfg != nil && ce == nil, "config: " + ce);
	if(cfg == nil){
		calsrv->stoptls();
		testing->reap();
		finish(t);
		return;
	}
	(e, laddr) = calsrv->servetlsconfig(cfg);
	t.assert(e == nil && laddr != nil, "servetlsconfig: " + e);
	if(e != nil || laddr == nil)
		raise "fail:servetls";

	# good chain verifies and authenticates
	(gc, ge) := tlsdial(laddr, "limbo-test-leaf");
	t.assert(gc != nil, "good handshake: " + ge);
	if(gc != nil){
		rq := "GET /calendars/ann/cal/a.ics HTTP/1.1\r\nHost: x\r\n" +
			"Authorization: Basic YW5uOnNlY3JldA==\r\n" +
			"Connection: close\r\n\r\n";
		t.asserteq(gc.write(array of byte rq, len rq), len rq,
			"tls write");
		gr := readconn(gc);
		t.assert(strstr(gr, "HTTP/1.1 200 OK\r\n") == 0, "tls get 200");
		t.assert(strstr(gr, "UID:a") > 0, "tls body");
		gc.close();
	}

	# A real CalDAV sequence on one CA-verified TLS connection.  Only
	# the first request carries Basic; the rest use the session user.
	(sc, sce) := tlsdial(laddr, "limbo-test-leaf");
	t.assert(sc != nil, "sequence handshake: " + sce);
	if(sc != nil){
		pf0 := "PROPFIND /calendars/ann/cal/ HTTP/1.1\r\nHost: x\r\n" +
			"Authorization: Basic YW5uOnNlY3JldA==\r\n" +
			"Depth: 0\r\nContent-Length: 0\r\n\r\n";
		sr := reqconn(sc, pf0);
		t.assert(strstr(sr, "HTTP/1.1 207 Multi-Status\r\n") == 0,
			"sequence propfind 0");
		pf1 := "PROPFIND /calendars/ann/cal/ HTTP/1.1\r\nHost: x\r\n" +
			"Depth: 1\r\nContent-Length: 0\r\n\r\n";
		sr = reqconn(sc, pf1);
		t.assert(strstr(sr, "HTTP/1.1 207 Multi-Status\r\n") == 0,
			"sequence propfind 1");
		t.assert(strstr(sr, "a.ics") > 0, "sequence depth 1 lists");
		rep := "<C:calendar-query xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\"><D:prop><D:getetag/><C:calendar-data/></D:prop><C:filter><C:comp-filter name=\"VCALENDAR\"><C:comp-filter name=\"VEVENT\"/></C:comp-filter></C:filter></C:calendar-query>";
		repq := "REPORT /calendars/ann/cal/ HTTP/1.1\r\nHost: x\r\n" +
			"Content-Type: application/xml\r\nContent-Length: " +
			string len rep + "\r\n\r\n" + rep;
		sr = reqconn(sc, repq);
		t.assert(strstr(sr, "HTTP/1.1 207 Multi-Status\r\n") == 0,
			"sequence report");
		t.assert(strstr(sr, "UID:a") > 0, "sequence report data");
		bod := string event("b", "Made");
		put := "PUT /calendars/ann/cal/b.ics HTTP/1.1\r\nHost: x\r\n" +
			"If-None-Match: *\r\nContent-Length: " + string len bod +
			"\r\n\r\n" + bod;
		sr = reqconn(sc, put);
		t.assert(strstr(sr, "HTTP/1.1 201 Created\r\n") == 0,
			"sequence put create");
		et := etagof(sr);
		t.assert(et != "", "sequence create etag");
		bod2 := string event("b", "Changed");
		put2 := "PUT /calendars/ann/cal/b.ics HTTP/1.1\r\nHost: x\r\n" +
			"If-Match: " + et + "\r\nContent-Length: " + string len bod2 +
			"\r\n\r\n" + bod2;
		sr = reqconn(sc, put2);
		t.assert(strstr(sr, "HTTP/1.1 204 No Content\r\n") == 0,
			"sequence put if-match");
		et2 := etagof(sr);
		t.assert(et2 != "", "sequence replace etag");
		getq := "GET /calendars/ann/cal/b.ics HTTP/1.1\r\nHost: x\r\n\r\n";
		sr = reqconn(sc, getq);
		t.assert(strstr(sr, "HTTP/1.1 200 OK\r\n") == 0,
			"sequence get");
		t.assert(strstr(sr, "UID:b") > 0 && strstr(sr, "Changed") > 0,
			"sequence get body");
		delq := "DELETE /calendars/ann/cal/b.ics HTTP/1.1\r\nHost: x\r\n" +
			"If-Match: " + et2 + "\r\n\r\n";
		sr = reqconn(sc, delq);
		t.assert(strstr(sr, "HTTP/1.1 204 No Content\r\n") == 0,
			"sequence delete");
		sr = reqconn(sc, getq);
		t.assert(strstr(sr, "HTTP/1.1 404 Not Found\r\n") == 0,
			"sequence deleted get");
		sc.close();
	}

	# plain HTTP on the TLS port gets no HTTP response
	pr := plainhttp(laddr);
	t.assert(strstr(pr, "HTTP/1.1") < 0, "plain HTTP not served");
	t.assert(pr != "timeout", "plain HTTP connection closed");

	# without the test CA in the trust store the chain fails
	sys->remove(capath);
	(wc, we) := tlsdial(laddr, "limbo-test-leaf");
	t.assert(wc == nil && we != nil, "wrong CA refused: " + we);
	t.assert(we != nil && (strstr(we, "certificate") >= 0 ||
		strstr(we, "chain") >= 0 || strstr(we, "root") >= 0),
		"wrong CA reason: " + we);
	if(wc != nil)
		wc.close();
	writefile(capath, ca);
	(rc2, re2) := tlsdial(laddr, "limbo-test-leaf");
	t.assert(rc2 != nil, "restored CA works: " + re2);
	if(rc2 != nil)
		rc2.close();

	# tls reload: a new connection gets the new pair, an open one keeps
	# the pair it handshook with
	(oc, oe) := tlsdial(laddr, "limbo-test-leaf");
	t.assert(oc != nil, "pre-reload handshake: " + oe);
	copyfile("/lib/testdata/tls/chain2.pem", tlsdir + "/cert.pem");
	copyfile("/lib/testdata/tls/leaf2-key.pem", tlsdir + "/key.pem");
	writefile(root + "/config", array of byte "tlsgen 2\n");
	gotnew := 0;
	nc: ref Conn;
	ne: string;
	for(i := 0; i < 20 && !gotnew; i++){
		(nc, ne) = tlsdial(laddr, "limbo-test-leaf2");
		if(nc != nil){
			gotnew = 1;
			nc.close();
		}else
			sys->sleep(300);
	}
	t.assert(gotnew, "reload new certificate: " + ne);
	(oldc, olde) := tlsdial(laddr, "limbo-test-leaf");
	t.assert(oldc == nil, "old certificate retired: " + olde);
	if(oldc != nil)
		oldc.close();
	if(oc != nil){
		rq := "GET /calendars/ann/cal/a.ics HTTP/1.1\r\nHost: x\r\n" +
			"Authorization: Basic YW5uOnNlY3JldA==\r\n" +
			"Connection: close\r\n\r\n";
		t.asserteq(oc.write(array of byte rq, len rq), len rq,
			"old connection write");
		orr := readconn(oc);
		t.assert(strstr(orr, "HTTP/1.1 200 OK\r\n") == 0,
			"old connection still served");
		t.assert(strstr(orr, "UID:a") > 0, "old connection body");
		oc.close();
	}

	# a silent client is ended by the handshake watchdog
	wcfgpath := root + "/calsrv-watch.config";
	wcfgtxt := "root " + root + "\n" +
		"base https://127.0.0.1\n" +
		"listen tcp!127.0.0.1!0\n" +
		"cert tls/cert.pem\n" +
		"key tls/key.pem\n" +
		"authsrv " + adir + "\n" +
		"alpn http/1.1\n" +
		"handshake 1\n";
	writefile(wcfgpath, array of byte wcfgtxt);
	(wcfg, wce) := calsrv->config(wcfgpath);
	t.assert(wcfg != nil && wce == nil, "watchdog config: " + wce);
	wse: string;
	waddr: string;
	if(wcfg != nil)
		(wse, waddr) = calsrv->servetlsconfig(wcfg);
	t.assert(wse == nil && waddr != nil, "watchdog servetls: " + wse);
	if(wse == nil && waddr != nil){
		(dok, wdc) := sys->dial("tcp!" + waddr, nil);
		t.assert(dok >= 0, "watchdog dial");
		if(dok >= 0){
			wfd := sys->open(wdc.dir + "/data", Sys->ORDWR);
			t.assert(wfd != nil, "watchdog fd");
			if(wfd != nil){
				wdone := chan[1] of int;
				spawn readfd(wfd, wdone);
				wt := chan[1] of int;
				spawn sleept(wt, 5);
				alt {
				rn := <-wdone =>
					t.assert(rn <= 0,
						"watchdog closed");
				<-wt =>
					t.assert(0,
						"watchdog did not close");
				}
			}
		}
	}

	calsrv->stoptls();
	testing->reap();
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
	raise "fail:calsrv tls tests failed";
}
