implement AuthsrvTest;

# Authsrv against an in-process service over #s and a plain keyfs
# tree, no keyfs process and no socket.  The tree's secret files are
# made with the same Login functions the service checks.

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "keyring.m";
	keyring: Keyring;

include "security.m";
	login: Login;

include "authsrv.m";
	authsrv: Authsrv;
	Reply: import authsrv;

AuthsrvTest: module {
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

putbytes(path: string, a: array of byte)
{
	fd := sys->create(path, Sys->OWRITE, 8r600);
	if(fd == nil)
		return;
	sys->write(fd, a, len a);
	fd = nil;
}

putstr(path, s: string)
{
	putbytes(path, array of byte s);
}

getbytes(path: string): array of byte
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

mkuser(keys, user, pw, status, expire: string)
{
	dir := keys + "/" + user;
	sys->create(dir, Sys->OREAD, 8r777|Sys->DMDIR);
	putbytes(dir + "/secret", login->secret(user, array of byte pw));
	putstr(dir + "/status", status);
	putstr(dir + "/expire", expire);
}

# Login's failure count is a file at /keydb/loginfail; the run starts
# with it gone, so repeated runs do not inherit a lock.
resetfails()
{
	sys->create("/keydb", Sys->OREAD, 8r777|Sys->DMDIR);
	sys->remove("/keydb/loginfail");
	sys->remove("/keydb/loginfail.lock");
}

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	login = load Login Login->PATH;
	authsrv = load Authsrv Authsrv->PATH;
	if(testing == nil || login == nil || authsrv == nil)
		raise "fail:load";
	testing->init();
	testing->own();
	t := testing->newT("authsrv");
	resetfails();

	keys := "/tmp/authsrv-keys-" + epoch();
	mnt := "/tmp/authsrv-mnt-" + epoch();
	sys->create(keys, Sys->OREAD, 8r777|Sys->DMDIR);
	sys->create(mnt, Sys->OREAD, 8r777|Sys->DMDIR);
	mkuser(keys, "ann", "secret", "ok", "never");
	mkuser(keys, "dis", "secret", "disabled", "never");
	mkuser(keys, "exp", "secret", "ok", "1");
	sys->create(keys + "/bob", Sys->OREAD, 8r777|Sys->DMDIR);
	putbytes(keys + "/bob/secret", login->oldsecret(array of byte "oldpw"));
	putstr(keys + "/bob/status", "ok");
	putstr(keys + "/bob/expire", "never");

	e: string;
	if((e = authsrv->post(mnt, keys)) != nil)
		raise "fail:post:" + e;
	if((e = authsrv->init(mnt)) != nil)
		raise "fail:init:" + e;

	r: Reply;
	r = authsrv->userpasswd("ann", array of byte "secret");
	t.asserteq(r.status, Authsrv->Ok, "right password");
	t.assert(r.version != big 0, "account version");
	v1 := r.version;
	r = authsrv->version("ann");
	t.asserteq(r.status, Authsrv->Ok, "version lookup");
	t.assert(r.version == v1, "version matches check");
	r = authsrv->version("nobody");
	t.asserteq(r.status, Authsrv->Deny, "version unknown user");
	r = authsrv->version("a/b");
	t.asserteq(r.status, Authsrv->Deny, "version bad name");
	r = authsrv->userpasswd("ann", array of byte "wrong");
	t.asserteq(r.status, Authsrv->Deny, "wrong password");
	r = authsrv->userpasswd("nobody", array of byte "secret");
	t.asserteq(r.status, Authsrv->Deny, "unknown user");
	r = authsrv->userpasswd("a/b", array of byte "secret");
	t.asserteq(r.status, Authsrv->Deny, "bad user name");
	r = authsrv->userpasswd("dis", array of byte "secret");
	t.asserteq(r.status, Authsrv->Deny, "disabled account");
	r = authsrv->userpasswd("exp", array of byte "secret");
	t.asserteq(r.status, Authsrv->Deny, "expired account");

	# old keyfs form is accepted and given the new form at login
	r = authsrv->userpasswd("bob", array of byte "oldpw");
	t.asserteq(r.status, Authsrv->Ok, "old form accepted");
	t.asserteq(len getbytes(keys + "/bob/secret"), Login->Secretlen,
		"old form upgraded");

	# a password change changes the version a cache would hold
	mkuser(keys, "ann", "second", "ok", "never");
	r = authsrv->userpasswd("ann", array of byte "second");
	t.asserteq(r.status, Authsrv->Ok, "changed password");
	t.assert(r.version != v1, "version changes with secret");
	r = authsrv->version("ann");
	t.assert(r.version != v1, "version lookup changes");

	# ten failures lock the name; the next attempt is throttled
	for(i := 0; i < 10; i++)
		authsrv->userpasswd("carol", array of byte "wrong");
	r = authsrv->userpasswd("carol", array of byte "wrong");
	t.asserteq(r.status, Authsrv->Throttled, "throttled after ten");
	lr: Reply;
	lr = authsrv->userpasswd("ann", array of byte "second");
	t.asserteq(lr.status, Authsrv->Ok, "other user still works");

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
	raise "fail:authsrv tests failed";
}
