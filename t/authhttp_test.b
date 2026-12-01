implement AuthhttpTest;

# Authhttp against an in-process file2chan authsrv, no socket.

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "authhttp.m";
	authhttp: Authhttp;
	Result: import authhttp;

include "caldev.m";
	caldev: Caldev;
	Store, Entry: import caldev;

include "calsrv.m";
	calsrv: Calsrv;
	Server, Front, Acl: import calsrv;

AuthhttpTest: module {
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

fakenpass, fakenver, fakeversion: int;
clocknow: int;

clockf(): int
{
	return clocknow;
}

hasprefix(s, p: string): int
{
	return len s >= len p && s[0:len p] == p;
}

authfake(fio: ref Sys->FileIO)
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
					fakenver++;
					if(first[len "version ":] == "ann")
						reply = sys->sprint("version %d\n", fakeversion);
				}else{
					fakenpass++;
					if(nf >= 2 && first == "ann" &&
					   hd tl lines == "secret")
						reply = sys->sprint("ok %d\n", fakeversion);
				}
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

event(uid: string): array of byte
{
	return array of byte ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:"+uid+"\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260115T090000Z\r\nDTEND:20260115T100000Z\r\n"+
		"SUMMARY:Seed\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n");
}

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	authhttp = load Authhttp Authhttp->PATH;
	caldev = load Caldev Caldev->PATH;
	calsrv = load Calsrv Calsrv->PATH;
	if(testing == nil || authhttp == nil || caldev == nil || calsrv == nil)
		raise "fail:load";
	testing->init();
	testing->own();
	t := testing->newT("authhttp");

	dir := "/tmp/authhttp-" + epoch();
	sys->create(dir, Sys->OREAD, 8r777|Sys->DMDIR);
	sys->bind("#s", dir, Sys->MREPL);
	fio := sys->file2chan(dir, "userpasswd");
	t.assert(fio != nil, "file2chan: " + sys->sprint("%r"));
	if(fio == nil)
		raise "fail:file2chan";
	spawn authfake(fio);
	if((e := authhttp->init(dir)) != "")
		raise "fail:init:" + e;
	fakeversion = 7;
	clocknow = 1000000;
	authhttp->setclock(clockf);

	r: Result;
	r = authhttp->authorize("Basic YW5uOnNlY3JldA==");
	t.assertseq(r.user, "ann", "authorized user");
	t.assert(r.err == nil, "authorized error");
	r = authhttp->authorize("Basic YW5uOndyb25n");
	t.assert(r.user == "" && r.err != nil, "wrong password denied");
	r = authhttp->authorize("Bearer x");
	t.assert(r.user == "" && r.err != nil, "bad header denied");
	r = authhttp->check("ann", "secret");
	t.assertseq(r.user, "ann", "check user");
	r = authhttp->check("bob", "secret");
	t.assert(r.user == "" && r.err != nil, "check denies bob");
	(h, v) := authhttp->challenge();
	t.assertseq(h, "WWW-Authenticate", "challenge header");
	t.assert(strstr(v, "Basic realm=") >= 0, "challenge value");

	# Calsrv.frontauth uses the real authhttp verifier.
	froot := "/tmp/authhttp-front-" + epoch();
	sys->create(froot, Sys->OREAD, 8r777|Sys->DMDIR);
	st: ref Store;
	serr: string;
	(st, serr) = caldev->initstore(froot);
	t.assert(st != nil, "front store: " + serr);
	se: ref Entry;
	(se, serr) = caldev->write(st, "cal", "a", event("a"));
	t.assert(serr == nil, "front seed: " + serr);
	afd := sys->create(froot + "/acl", Sys->OWRITE, 8r600);
	if(afd != nil){
		sys->fprint(afd, "ann cal rw\n");
		afd = nil;
	}
	a: ref Acl;
	(a, serr) = calsrv->loadacl(froot);
	srv: ref Server;
	(srv, serr) = calsrv->open(froot, "http://127.0.0.1:5232");
	t.assert(srv != nil, "front server: " + serr);
	f: ref Front;
	f = calsrv->frontauth(srv, a, dir);
	t.assert(f != nil && f.verify != nil, "frontauth verifier");
	if(f != nil && f.verify != nil){
		t.asserteq(f.verify("ann", "secret"), 1, "frontauth good");
		t.asserteq(f.verify("ann", "wrong"), 0, "frontauth bad");
	}

	# ten-minute cache: a hit checks the account version and skips the
	# password check; a changed version or an old entry checks again
	hdr := "Basic YW5uOnNlY3JldA==";
	clocknow += 601;
	pn := fakenpass;
	vn := fakenver;
	r = authhttp->authorize(hdr);
	t.assertseq(r.user, "ann", "cache miss user");
	t.asserteq(fakenpass, pn+1, "cache miss checks password");
	t.asserteq(fakenver, vn, "cache miss no version call");
	r = authhttp->authorize(hdr);
	t.assertseq(r.user, "ann", "cache hit user");
	t.asserteq(fakenpass, pn+1, "cache hit no password check");
	t.asserteq(fakenver, vn+1, "cache hit checks version");

	fakeversion = 8;
	r = authhttp->authorize(hdr);
	t.assertseq(r.user, "ann", "stale version user");
	t.asserteq(fakenpass, pn+2, "stale version rechecks password");
	t.asserteq(fakenver, vn+2, "stale version checked version");
	r = authhttp->authorize(hdr);
	t.assertseq(r.user, "ann", "new version cached user");
	t.asserteq(fakenpass, pn+2, "new version no password check");
	t.asserteq(fakenver, vn+3, "new version hit");

	clocknow += 601;
	r = authhttp->authorize(hdr);
	t.assertseq(r.user, "ann", "expired entry user");
	t.asserteq(fakenpass, pn+3, "expired entry checks password");
	t.asserteq(fakenver, vn+3, "expired entry no version call");

	wn := fakenpass;
	tn := fakenver;
	clocknow += 601;
	r = authhttp->authorize("Basic YW5uOndyb25n");
	t.assert(r.user == "" && r.err != nil, "bad credential first");
	r = authhttp->authorize("Basic YW5uOndyb25n");
	t.assert(r.user == "" && r.err != nil, "bad credential second");
	t.asserteq(fakenpass, wn+2, "bad credentials checked each time");
	t.asserteq(fakenver, tn, "bad credentials not version checked");

	testing->reap();
	finish(t);
}

strstr(s, sub: string): int
{
	for(i := 0; i+len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return i;
	return -1;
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
	raise "fail:authhttp tests failed";
}
