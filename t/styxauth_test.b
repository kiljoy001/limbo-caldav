implement StyxauthTest;

# The authenticated listener: make a signer key, start styxauth with it,
# authenticate a client, and check a client without a key is refused.

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "keyring.m";

include "security.m";
	auth: Auth;

include "styxauth.m";
	styxauth: Styxauth;

StyxauthTest: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

Cmd: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

serve(fd: ref Sys->FD, user: string): string
{
	msg := "user=" + user + "\n";
	sys->write(fd, array of byte msg, len msg);
	return nil;
}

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

readstr(fd: ref Sys->FD): string
{
	buf := array[256] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return "";
	return string buf[0:n];
}

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	auth = load Auth Auth->PATH;
	styxauth = load Styxauth Styxauth->PATH;
	if(testing == nil || auth == nil || styxauth == nil)
		raise "fail:load";
	testing->init();
	testing->own();

	t := testing->newT("styxauth listener");
	e: string;
	e = auth->init();
	if(e != "")
		t.assert(0, "auth init: " + e);

	keyfile := "/tmp/styxauth-key-" + epoch();
	cmd := load Cmd "/dis/auth/createsignerkey.dis";
	if(cmd == nil)
		raise "fail:load createsignerkey";
	cmd->init(nil, "createsignerkey" :: "-f" :: keyfile :: "test" :: nil);
	cmd = nil;

	e = styxauth->init(keyfile, nil, 1);
	if(e != "")
		t.assert(0, "styxauth init: " + e);
	paddr: string;
	(e, paddr) = styxauth->listenaddr("tcp!127.0.0.1!0", serve);
	if(e != "")
		t.assert(0, "styxauth listen: " + e);
	peer := "tcp!" + paddr;

	ai := auth->key("key=" + keyfile);
	t.assert(ai != nil, "key loads");
	(ok, dc) := sys->dial(peer, nil);
	t.assert(ok >= 0, "dial: " + sys->sprint("%r"));
	if(ok >= 0){
		fd1 := sys->open(dc.dir + "/data", Sys->ORDWR);
		(cfd1, id1) := auth->client("none", ai, fd1);
		t.assert(cfd1 != nil, "authenticated client: " + id1);
		if(cfd1 != nil){
			greet := readstr(cfd1);
			t.assert(strstr(greet, "user=test") >= 0, "user is the certificate owner: " + greet);
			cfd1 = nil;
		}
		fd1 = nil;
	}

	# Without a key the server refuses the handshake.
	(ok2, dc2) := sys->dial(peer, nil);
	t.assert(ok2 >= 0, "second dial: " + sys->sprint("%r"));
	if(ok2 >= 0){
		fd2 := sys->open(dc2.dir + "/data", Sys->ORDWR);
		(cfd2, id2) := auth->client("none", nil, fd2);
		t.assert(cfd2 == nil && id2 != nil, "client without a key is refused");
		cfd2 = nil;
		fd2 = nil;
	}

	# A client that sends nothing is cut at the auth timeout.
	e = styxauth->init(keyfile, nil, 1);
	t.assert(e == "", "timeout init: " + e);
	styxauth->settimeout(1);
	styxauth->setlimits(50, 60);
	taddr: string;
	(e, taddr) = styxauth->listenaddr("tcp!127.0.0.1!0", serve);
	t.assert(e == "", "timeout listen: " + e);
	tpeer := "tcp!" + taddr;
	(okt, dct) := sys->dial(tpeer, nil);
	t.assert(okt >= 0, "timeout dial");
	if(okt >= 0){
		ft := sys->open(dct.dir + "/data", Sys->ORDWR);
		tdone := chan[1] of int;
		spawn drain(ft, tdone);
		tt := chan[1] of int;
		spawn sleept(tt, 4);
		alt {
		<-tdone =>
			t.assert(1, "auth timeout closed");
		<-tt =>
			t.assert(0, "auth timeout did not close");
		}
		ft = nil;
	}

	# Failed handshakes lock the source, consistent with authsrv.
	e = styxauth->init(keyfile, nil, 1);
	t.assert(e == "", "lock init: " + e);
	styxauth->settimeout(2);
	styxauth->setlimits(2, 5);
	laddr: string;
	(e, laddr) = styxauth->listenaddr("tcp!127.0.0.1!0", serve);
	t.assert(e == "", "lock listen: " + e);
	lpeer := "tcp!" + laddr;
	for(i := 0; i < 2; i++){
		(okb, dcb) := sys->dial(lpeer, nil);
		if(okb >= 0){
			fdb := sys->open(dcb.dir + "/data", Sys->ORDWR);
			(cfdb, idb) := auth->client("none", nil, fdb);
			t.assert(cfdb == nil && idb != nil, "bad handshake refused");
			cfdb = nil;
			fdb = nil;
		}else
			t.assert(0, "bad dial");
	}
	sys->sleep(300);
	(okl, dcl) := sys->dial(lpeer, nil);
	t.assert(okl >= 0, "locked dial");
	if(okl >= 0){
		fdl := sys->open(dcl.dir + "/data", Sys->ORDWR);
		(cfdl, idl) := auth->client("none", ai, fdl);
		t.assert(cfdl == nil, "locked source refused a valid key");
		cfdl = nil;
		fdl = nil;
	}
	sys->sleep(5200);
	(oka, dca) := sys->dial(lpeer, nil);
	t.assert(oka >= 0, "unlock dial");
	if(oka >= 0){
		fda := sys->open(dca.dir + "/data", Sys->ORDWR);
		(cfda, ida) := auth->client("none", ai, fda);
		t.assert(cfda != nil, "unlock allows a valid key: " + ida);
		if(cfda != nil){
			readstr(cfda);
			cfda = nil;
		}
		fda = nil;
	}

	# A listener with auth=1 and a missing key does not start.
	e = styxauth->init("/tmp/no-such-key-" + epoch(), nil, 1);
	t.assert(e != "", "missing key is refused");

	testing->reap();
	finish(t);
}

drain(fd: ref Sys->FD, done: chan of int)
{
	buf := array[256] of byte;
	for(;;){
		n := sys->read(fd, buf, len buf);
		if(n <= 0)
			break;
	}
	done <-= 1;
}

sleept(c: chan of int, secs: int)
{
	sys->sleep(secs * 1000);
	c <-= 1;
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
	raise "fail:styxauth tests failed";
}
