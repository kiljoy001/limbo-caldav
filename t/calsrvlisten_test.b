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

include "keyring.m";

include "security.m";
	login: Login;

include "authsrv.m";
	authsrv: Authsrv;
	Reply: import authsrv;

Keyfs: module {
	init: fn(nil: ref Draw->Context, nil: list of string);
};
Authsrvcmd: module {
	init: fn(nil: ref Draw->Context, nil: list of string);
};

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

mkuser(id, pw: string): string
{
	ud := sys->create("/mnt/keys/" + id, Sys->OREAD, 8r777|Sys->DMDIR);
	if(ud == nil)
		return "create user: " + sys->sprint("%r");
	ud = nil;
	secret := login->secret(id, array of byte pw);
	fd := sys->open("/mnt/keys/" + id + "/secret", Sys->OWRITE);
	if(fd == nil)
		return "secret: " + sys->sprint("%r");
	sys->write(fd, secret, len secret);
	fd = nil;
	fd = sys->open("/mnt/keys/" + id + "/expire", Sys->OWRITE);
	if(fd == nil)
		return "expire: " + sys->sprint("%r");
	sys->write(fd, array of byte "never", 5);
	fd = nil;
	return nil;
}

resetfails()
{
	sys->create("/keydb", Sys->OREAD, 8r777|Sys->DMDIR);
	sys->remove("/keydb/loginfail");
	sys->remove("/keydb/loginfail.lock");
}

slurp(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	b := array[512] of byte;
	n := sys->read(fd, b, len b);
	if(n <= 0)
		return nil;
	return string b[0:n];
}

# keyfs runs in its own process group; end it by the module name in
# its #p status, not the test's KeyfsProbe.
killkeyfs()
{
	fd := sys->open("#p", Sys->OREAD);
	if(fd == nil)
		return;
	for(;;){
		(n, dirs) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++){
			st := slurp("#p/" + dirs[i].name + "/status");
			if(st == nil)
				continue;
			(nf, f) := sys->tokenize(st, " \t");
			last := "";
			for(l := f; l != nil; l = tl l)
				last = hd l;
			if(last == "Keyfs"){
				cfd := sys->open("#p/" + dirs[i].name + "/ctl",
					Sys->OWRITE);
				if(cfd != nil)
					sys->fprint(cfd, "killgrp");
				return;
			}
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
	login = load Login Login->PATH;
	authsrv = load Authsrv Authsrv->PATH;
	if(testing == nil || caldev == nil || calsrv == nil || tls == nil ||
	   login == nil || authsrv == nil)
		raise "fail:load";
	if((te := tls->init()) != nil)
		raise "fail:tls:" + te;
	testing->init();
	testing->own();
	t := testing->newT("calsrv tls");

	# a real keyfs, users created through its tree (as createuser(8)
	# does), and the authsrv service over it
	kdir := "/tmp/calsrv-keyfs-" + epoch();
	sys->create(kdir, Sys->OREAD, 8r777|Sys->DMDIR);
	master := kdir + "/master";
	storekey := kdir + "/keys";
	writefile(master, array of byte "testmaster");
	kfd := sys->create(storekey, Sys->OREAD, 8r600);
	kfd = nil;
	kmod := load Keyfs "/dis/auth/keyfs.dis";
	t.assert(kmod != nil, "load keyfs");
	if(kmod == nil)
		raise "fail:keyfs";
	spawn kmod->init(nil, "keyfs" :: "-m" :: "/mnt/keys" ::
		"-n" :: master :: storekey :: nil);
	sys->sleep(1000);
	me := mkuser("ann", "secret");
	t.assert(me == nil, "ann user: " + me);
	me = mkuser("bob", "secret");
	t.assert(me == nil, "bob user: " + me);
	acmd := load Authsrvcmd "/dis/auth/authsrv.dis";
	t.assert(acmd != nil, "load authsrv command");
	if(acmd == nil){
		killkeyfs();
		raise "fail:authsrvcmd";
	}
	spawn acmd->init(nil, "authsrv" :: "-m" :: "/mnt/authsrv" ::
		"-k" :: "/mnt/keys" :: nil);
	sys->sleep(500);
	resetfails();

	root := "/tmp/calsrv-tls-store-" + epoch();
	sys->create(root, Sys->OREAD, 8r777|Sys->DMDIR);
	st: ref Store;
	e: string;
	(st, e) = caldev->initstore(root);
	t.assert(st != nil, "store: " + e);
	if(st == nil){
		killkeyfs();
		raise "fail:store";
	}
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
		"authsrv /mnt/authsrv\n" +
		"alpn http/1.1\n" +
		"handshake 2\n";
	writefile(cfgpath, array of byte cfgtxt);

	capath := "/lib/certs/limbo-test-ca.der";
	ca := readfile(capath);
	t.assert(ca != nil, "test CA installed");
	if(ca == nil){
		killkeyfs();
		raise "fail:no test CA";
	}

	laddr: string;
	(cfg, ce) := calsrv->config(cfgpath);
	t.assert(cfg != nil && ce == nil, "config: " + ce);
	if(cfg == nil){
		killkeyfs();
		calsrv->stoptls();
		testing->reap();
		finish(t);
		return;
	}
	(e, laddr) = calsrv->servetlsconfig(cfg);
	t.assert(e == nil && laddr != nil, "servetlsconfig: " + e);
	if(e != nil || laddr == nil){
		killkeyfs();
		raise "fail:servetls";
	}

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
			"Content-Type: text/calendar; charset=utf-8\r\n" +
			"If-None-Match: *\r\nContent-Length: " + string len bod +
			"\r\n\r\n" + bod;
		sr = reqconn(sc, put);
		t.assert(strstr(sr, "HTTP/1.1 201 Created\r\n") == 0,
			"sequence put create");
		et := etagof(sr);
		t.assert(et != "", "sequence create etag");
		bod2 := string event("b", "Changed");
		put2 := "PUT /calendars/ann/cal/b.ics HTTP/1.1\r\nHost: x\r\n" +
			"Content-Type: text/calendar\r\n" +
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

	# wrong password over TLS is 401, and a locked account stays 401
	(wrongc, wronge) := tlsdial(laddr, "limbo-test-leaf");
	t.assert(wrongc != nil, "wrong-password handshake: " + wronge);
	if(wrongc != nil){
		wr := reqconn(wrongc, "GET /calendars/ann/cal/a.ics HTTP/1.1\r\n" +
			"Host: x\r\nAuthorization: Basic YW5uOndyb25n\r\n" +
			"Connection: close\r\n\r\n");
		t.assert(strstr(wr, "HTTP/1.1 401 Unauthorized\r\n") == 0,
			"wrong password 401");
		wrongc.close();
	}
	r: Reply;
	for(li := 0; li < 10; li++)
		r = authsrv->userpasswd("bob", array of byte "wrong");
	r = authsrv->userpasswd("bob", array of byte "wrong");
	t.asserteq(r.status, Authsrv->Throttled, "bob locked");
	(lockc, locke) := tlsdial(laddr, "limbo-test-leaf");
	t.assert(lockc != nil, "locked handshake: " + locke);
	if(lockc != nil){
		lr := reqconn(lockc, "GET /calendars/ann/cal/a.ics HTTP/1.1\r\n" +
			"Host: x\r\nAuthorization: Basic Ym9iOnNlY3JldA==\r\n" +
			"Connection: close\r\n\r\n");
		t.assert(strstr(lr, "HTTP/1.1 401 Unauthorized\r\n") == 0,
			"locked account 401");
		lockc.close();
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
		"authsrv /mnt/authsrv\n" +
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
	killkeyfs();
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
