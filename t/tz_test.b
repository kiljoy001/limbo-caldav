implement TzTest;

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "tz.m";
	tz: Tz;
	Civil: import tz;
	Zone: import tz;

TzTest: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

stderr: ref Sys->FD;

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	testing = load Testing Testing->PATH;
	if(testing == nil){
		sys->fprint(stderr, "tz_test: cannot load %s: %r\n", Testing->PATH);
		raise "fail:load";
	}
	testing->init();
	tz = load Tz Tz->PATH;
	if(tz == nil){
		sys->fprint(stderr, "tz_test: cannot load %s: %r\n", Tz->PATH);
		raise "fail:load";
	}
	tz->setpath("/lib/tzdata");

	t := testing->newT("tz");

	z: ref Tz->Zone;
	err: string;
	(z, err) = tz->zone("America/New_York");
	if(err != nil){
		t.assert(0, "load America/New_York: "+err);
		finish(t);
		return;
	}
	t.assert(z != nil, "zone is not nil");

	# January: EST, UTC-5.
	sec: big;
	(sec, err) = z.local2utc(2026, 1, 15, 12, 0, 0, 0);
	t.assert(err == nil, "Jan local2utc: "+err);
	t.asserteq(int sec, 1768496400, "Jan exact instant");
	t.asserteq(z.offset(sec), -5*3600, "Jan offset");
	c := (z.utc2local(sec)).t0;
	t.asserteq(c.h, 12, "Jan local hour");

	# July: EDT, UTC-4.
	(sec, err) = z.local2utc(2026, 7, 15, 12, 0, 0, 0);
	t.assert(err == nil, "Jul local2utc: "+err);
	t.asserteq(int sec, 1784131200, "Jul exact instant");
	t.asserteq(z.offset(sec), -4*3600, "Jul offset");
	c = (z.utc2local(sec)).t0;
	t.asserteq(c.h, 12, "Jul local hour");

	# Exact transition offsets: 07:00Z spring, 06:00Z fall.
	t.asserteq(z.offset(big 1772953199), -5*3600, "before spring");
	t.asserteq(z.offset(big 1772953200), -4*3600, "at spring");
	t.asserteq(z.offset(big 1793512799), -4*3600, "before fall");
	t.asserteq(z.offset(big 1793512800), -5*3600, "at fall");

	# Spring forward: 02:30 does not exist; the design says prior offset,
	# which displays as 03:30.
	(sec, err) = z.local2utc(2026, 3, 8, 2, 30, 0, 0);
	t.assert(err == nil, "gap local2utc: "+err);
	c = (z.utc2local(sec)).t0;
	t.asserteq(c.h, 3, "gap resolves to 03:xx");
	t.asserteq(c.mi, 30, "gap resolves to xx:30");

	# Fall back: 01:30 is ambiguous; fold 0 and 1 differ by an hour.
	t0: big;
	t1: big;
	(t0, err) = z.local2utc(2026, 11, 1, 1, 30, 0, 0);
	t.assert(err == nil, "overlap fold0: "+err);
	(t1, err) = z.local2utc(2026, 11, 1, 1, 30, 0, 1);
	t.assert(err == nil, "overlap fold1: "+err);
	t.asserteq(int (t1-t0), 3600, "fold difference");
	c = (z.utc2local(t0)).t0;
	t.asserteq(c.h, 1, "fold0 local hour");
	t.asserteq(c.mi, 30, "fold0 local minute");

	# Europe/Berlin: both sides of its spring and fall transitions.
	(z, err) = tz->zone("Europe/Berlin");
	t.assert(err == nil, "load Europe/Berlin: "+err);
	if(z != nil){
		(sec, err) = z.local2utc(2026, 7, 1, 12, 0, 0, 0);
		t.assert(err == nil, "Berlin local2utc: "+err);
		t.asserteq(z.offset(sec), 2*3600, "Berlin summer offset");
		t.asserteq(z.offset(big 1774745999), 3600, "Berlin before spring");
		t.asserteq(z.offset(big 1774746000), 7200, "Berlin at spring");
		t.asserteq(z.offset(big 1792889999), 7200, "Berlin before fall");
		t.asserteq(z.offset(big 1792890000), 3600, "Berlin at fall");
	}
	(z, err) = tz->zone("Australia/Sydney");
	t.assert(err == nil, "load Australia/Sydney: "+err);
	if(z != nil){
		(sec, err) = z.local2utc(2026, 1, 15, 12, 0, 0, 0);
		t.assert(err == nil, "Sydney local2utc: "+err);
		t.asserteq(z.offset(sec), 11*3600, "Sydney summer offset");
		t.asserteq(z.offset(big 1775318399), 11*3600, "Sydney before fall");
		t.asserteq(z.offset(big 1775318400), 10*3600, "Sydney at fall");
		t.asserteq(z.offset(big 1791043199), 10*3600, "Sydney before spring");
		t.asserteq(z.offset(big 1791043200), 11*3600, "Sydney at spring");
	}

	# POSIX tail past the last explicit transition.
	(z, err) = tz->zone("America/New_York");
	t.asserteq(z.offset(big 4149619200), -4*3600, "NY 2101 summer tail");
	t.asserteq(z.offset(big 4133980800), -5*3600, "NY 2101 winter tail");

	# Unknown zone.
	(z, err) = tz->zone("No/Such_Zone");
	t.assert(z == nil && err != nil, "unknown zone refused");

	t.assert(tz->version() != nil, "version is set");

	finish(t);
}

finish(t: ref Testing->T)
{
	if(testing->done(t)){
		testing->summary(1, 0, 0);
		return;
	}
	testing->summary(1, 1, 0);
	raise "fail:tz tests failed";
}
