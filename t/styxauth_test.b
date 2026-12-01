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

addr: con "tcp!127.0.0.1!15645";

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
	e = styxauth->listen(addr, serve);
	if(e != "")
		t.assert(0, "styxauth listen: " + e);

	ai := auth->key("key=" + keyfile);
	t.assert(ai != nil, "key loads");
	(ok, dc) := sys->dial(addr, nil);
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
	(ok2, dc2) := sys->dial(addr, nil);
	t.assert(ok2 >= 0, "second dial: " + sys->sprint("%r"));
	if(ok2 >= 0){
		fd2 := sys->open(dc2.dir + "/data", Sys->ORDWR);
		(cfd2, id2) := auth->client("none", nil, fd2);
		t.assert(cfd2 == nil && id2 != nil, "client without a key is refused");
		cfd2 = nil;
		fd2 = nil;
	}

	# A listener with auth=1 and a missing key does not start.
	e = styxauth->init("/tmp/no-such-key-" + epoch(), nil, 1);
	t.assert(e != "", "missing key is refused");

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
	raise "fail:styxauth tests failed";
}
