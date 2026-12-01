implement CaldevauthTest;

# caldev's ctl listener with styxauth: a signer key makes a non-loopback
# (wildcard here) address allowed, and a client authenticates before
# mounting the tree.

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "keyring.m";

include "security.m";
	auth: Auth;

include "caldev.m";
	caldev: Caldev;
	Store: import caldev;

CaldevauthTest: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

Cmd: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

addr: con "tcp!*!15646";

ctl(cmd: string): int
{
	fd := sys->open("/mnt/cala/ctl", Sys->OWRITE);
	if(fd == nil)
		return -1;
	data := array of byte (cmd + "\n");
	n := sys->write(fd, data, len data);
	fd = nil;
	return n == len data;
}

readpath(path: string): (array of byte, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, "open " + path + ": " + sys->sprint("%r"));
	buf := array[8192] of byte;
	n := sys->read(fd, buf, len buf);
	if(n < 0)
		return (nil, sys->sprint("%r"));
	return (buf[0:n], nil);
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

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	auth = load Auth Auth->PATH;
	caldev = load Caldev Caldev->PATH;
	if(testing == nil || auth == nil || caldev == nil)
		raise "fail:load";
	testing->init();
	testing->own();
	if((e := auth->init()) != "")
		raise "fail:auth:" + e;

	root := "/tmp/caldevauth-" + epoch();
	st: ref Store;
	serr: string;
	(st, serr) = caldev->initstore(root);
	if(st == nil)
		raise "fail:store:" + serr;

	keyfile := root + "/key";
	cmd := load Cmd "/dis/auth/createsignerkey.dis";
	if(cmd == nil)
		raise "fail:load createsignerkey";
	cmd->init(nil, "createsignerkey" :: "-f" :: keyfile :: "test" :: nil);
	cmd = nil;

	ccmd := load Cmd "/dis/caldev.dis";
	if(ccmd == nil)
		raise "fail:load caldev";
	ccmd->init(nil, "caldev" :: "-r" :: root :: "-m" :: "/mnt/cala" :: nil);

	t := testing->newT("caldev authenticated listener");
	t.assert(ctl("key " + keyfile) == 1, "ctl key");
	t.assert(ctl("listen 9p " + addr) == 1, "ctl listen with a key allows a wildcard");
	(data, err) := readpath("/mnt/cala/config");
	t.assert(err == nil && data != nil, "local config: " + err);
	if(data != nil)
		t.assert(strstr(string data, "key " + keyfile) >= 0, "config has the key path");

	ai := auth->key("key=" + keyfile);
	t.assert(ai != nil, "client key loads");
	(ok, dc) := sys->dial("tcp!127.0.0.1!15646", nil);
	t.assert(ok >= 0, "dial: " + sys->sprint("%r"));
	if(ok >= 0){
		fd := sys->open(dc.dir + "/data", Sys->ORDWR);
		(cfd, id) := auth->client("none", ai, fd);
		t.assert(cfd != nil, "authenticated: " + id);
		if(cfd != nil){
			sys->create("/mnt/cala-net", Sys->OREAD, 8r777|Sys->DMDIR);
			m := sys->mount(cfd, nil, "/mnt/cala-net", Sys->MREPL|Sys->MCREATE, nil);
			t.assert(m >= 0, "mount authenticated: " + sys->sprint("%r"));
			if(m >= 0){
				(data, err) = readpath("/mnt/cala-net/config");
				t.assert(err == nil && data != nil, "read authenticated tree: " + err);
				if(data != nil)
					t.assert(strstr(string data, "root " + root) >= 0, "authenticated config");
				sys->unmount(nil, "/mnt/cala-net");
			}
			cfd = nil;
		}
		fd = nil;
	}

	sys->unmount(nil, "/mnt/cala");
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
	raise "fail:caldevauth tests failed";
}
