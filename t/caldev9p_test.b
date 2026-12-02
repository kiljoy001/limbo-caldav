implement Caldev9pTest;

# caldev9p argument handling without a listener: a failed dial is an
# error, auth needs a key, and unmount of an unmounted point fails.

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "caldev9p.m";
	c9p: Caldev9p;
	Mount: import c9p;

Caldev9pTest: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	c9p = load Caldev9p Caldev9p->PATH;
	if(testing == nil || c9p == nil)
		raise "fail:load";
	testing->init();
	testing->own();
	t := testing->newT("caldev9p");

	t.assert(c9p->mount(nil, "/tmp/c9p-none") != nil, "nil mount refused");
	m := ref Mount("tcp!127.0.0.1!1", "", "", 1);
	e := c9p->mount(m, "/tmp/c9p-key");
	t.assert(e != nil && strstr(e, "key") >= 0, "auth needs a key: " + e);
	m = ref Mount("tcp!127.0.0.1!1", "", "", 0);
	e = c9p->mount(m, "/tmp/c9p-dial");
	t.assert(e != nil && strstr(e, "dial") >= 0, "failed dial: " + e);
	e = c9p->unmount("/tmp/c9p-not-mounted");
	t.assert(e != nil, "unmount of an unmounted point fails");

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
	raise "fail:caldev9p tests failed";
}
