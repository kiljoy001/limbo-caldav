implement CalsrvAuthTest;

# Pure Basic/ACL binding for the HTTP front end, no socket.

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "caldev.m";
	caldev: Caldev;

include "calsrv.m";
	calsrv: Calsrv;
	Acl: import calsrv;

CalsrvAuthTest: module {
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

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	calsrv = load Calsrv Calsrv->PATH;
	if(testing == nil || calsrv == nil)
		raise "fail:load";
	testing->init();
	t := testing->newT("calsrv auth binding");

	user, pass: string;
	ok: int;
	(user, pass, ok) = calsrv->basicuser("Basic YW5uOnNlY3JldA==");
	t.asserteq(ok, 1, "basic decode ok");
	t.assertseq(user, "ann", "basic user");
	t.assertseq(pass, "secret", "basic pass");
	(user, pass, ok) = calsrv->basicuser("Basic YW5uOnNlOmNyZXQ=");
	t.asserteq(ok, 1, "basic colon ok");
	t.assertseq(user, "ann", "basic colon user");
	t.assertseq(pass, "se:cret", "basic colon pass");
	(user, pass, ok) = calsrv->basicuser("Bearer x");
	t.asserteq(ok, 0, "not basic");
	(user, pass, ok) = calsrv->basicuser("Basic !!!!");
	t.asserteq(ok, 0, "bad base64");

	root := "/tmp/calsrv-auth-" + epoch();
	sys->create(root, Sys->OREAD, 8r777|Sys->DMDIR);
	a: ref Acl;
	serr: string;
	(a, serr) = calsrv->loadacl(root);
	t.assert(a != nil && a.present == 0, "absent acl: " + serr);
	t.asserteq(calsrv->bind(a, "ann", "/calendars/ann/cal/u.ics", "GET"), 403, "absent acl denies user");
	t.asserteq(calsrv->bind(a, "local", "/calendars/local/cal/u.ics", "PUT"), 200, "local full");

	afd := sys->create(root + "/acl", Sys->OWRITE, 8r600);
	if(afd != nil){
		sys->fprint(afd, "ann cal r\nbob * rw\n* shared r\n");
		afd = nil;
	}
	(a, serr) = calsrv->loadacl(root);
	t.assert(a != nil && a.present == 1, "acl loaded: " + serr);
	t.asserteq(calsrv->bind(a, "ann", "/calendars/ann/cal/u.ics", "GET"), 200, "ann read");
	t.asserteq(calsrv->bind(a, "ann", "/calendars/ann/cal/u.ics", "PUT"), 403, "ann write denied");
	t.asserteq(calsrv->bind(a, "bob", "/calendars/bob/other/u.ics", "PUT"), 200, "bob wildcard write");
	t.asserteq(calsrv->bind(a, "ann", "/calendars/ann/shared/u.ics", "GET"), 200, "shared wildcard read");
	t.asserteq(calsrv->bind(a, "ann", "/calendars/bob/cal/u.ics", "GET"), 404, "wrong user path");
	t.asserteq(calsrv->bind(a, "ann", "/principals/ann/", "GET"), 404, "non-calendar path");
	t.asserteq(calsrv->bind(a, "ann", "/calendars/ann/cal/", "OPTIONS"), 200, "options allowed");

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
	raise "fail:calsrv auth tests failed";
}
