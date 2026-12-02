implement CalsyncOutboxTest;

include "sys.m";
	sys: Sys;
include "draw.m";
include "testing.m";
	testing: Testing;
	T: import testing;
include "caldev.m";
	caldev: Caldev;
	Store, Entry: import caldev;
include "caldav.m";

include "calsync.m";
	calsync: Calsync;
	Sync, Result, Remote: import calsync;

CalsyncOutboxTest: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

epoch(): string
{
	fd := sys->open("/dev/time", Sys->OREAD);
	if(fd == nil) return "0";
	buf := array[64] of byte;
	n := sys->read(fd, buf, len buf);
	s := string buf[0:n];
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return s[0:i];
	return s;
}

event(uid, summary: string): array of byte
{
	return array of byte ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"+
		"BEGIN:VEVENT\r\nUID:"+uid+"\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260115T090000Z\r\nDTEND:20260115T100000Z\r\n"+
		"SUMMARY:"+summary+"\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n");
}

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	caldev = load Caldev Caldev->PATH;
	calsync = load Calsync Calsync->PATH;
	if(testing == nil || caldev == nil || calsync == nil)
		raise "fail:load";
	testing->init();
	testing->own();
	t := testing->newT("calsync outbox");

	root := "/tmp/calsync-outbox-" + epoch();
	sys->create(root, Sys->OREAD, 8r777|Sys->DMDIR);
	st: ref Store;
	e: string;
	(st, e) = caldev->initstore(root);
	t.assert(st != nil, "store: " + e);
	xe: ref Entry;
	(xe, e) = caldev->write(st, "cal", "x", event("x", "Local"));
	t.assert(e == nil, "local write: " + e);

	rem := ref Remote(2, nil, nil, "http://stub/", nil, nil, 0, 0, 0, 0, 0, 0);
	s: ref Sync;
	(s, e) = calsync->openremote(st, rem, "o", "cal");
	t.assert(s != nil, "open: " + e);
	s.cursor = big 0;

	# Push fails once: outbox, tree and cursor unchanged.
	rem.failput = 1;
	rr: ref Result;
	(rr, e) = calsync->run(s);
	t.assert(rr == nil && e != nil, "failed push reported");
	t.assert(s.cursor == big 0, "cursor unchanged after failure");
	outdir := root + "/federation/outbox/o";
	names := dirnames(outdir);
	t.assert(len names == 1, "one outbox record");
	le: ref Entry;
	(le, e) = caldev->lookup(st, "cal", "x");
	t.assert(le != nil && e == nil, "local object kept");

	# Replay succeeds; no duplicate push/seq.
	rem.failput = 0;
	(rr, e) = calsync->run(s);
	t.assert(rr != nil && e == nil, "replay run: " + e);
	t.assert(rem.puts == 2, "one failed + one replay put");
	t.assert(len dirnames(outdir) == 0, "outbox drained");
	t.assert(caldev->head(st) == big 1, "no duplicate local seq");

	# A Remote that raises is a transport failure, not a Broken.
	ze: ref Entry;
	(ze, e) = caldev->write(st, "cal", "z", event("z", "Raised"));
	t.assert(e == nil, "z write: " + e);
	cur := s.cursor;
	rem.raiseput = 1;
	(rr, e) = calsync->run(s);
	t.assert(rr == nil && e != nil, "raised put reported");
	t.assert(s.cursor == cur, "raised put cursor unchanged");
	t.assert(len dirnames(outdir) == 1, "raised put outbox record");
	rem.raiseput = 0;
	(rr, e) = calsync->run(s);
	t.assert(rr != nil && e == nil, "raised put replay: " + e);
	t.assert(len dirnames(outdir) == 0, "raised put outbox drained");
	t.assert(caldev->head(st) == big 2, "raised put no duplicate seq");

	# Pull transport failure leaves the tree and a clean tmp.
	root2 := "/tmp/calsync-pull-" + epoch();
	sys->create(root2, Sys->OREAD, 8r777|Sys->DMDIR);
	st2: ref Store;
	(st2, e) = caldev->initstore(root2);
	t.assert(st2 != nil, "store2: " + e);
	rem2 := ref Remote(2, nil, nil, "http://stub/", nil, nil, 0, 0, 0, 0, 0, 0);
	rem2.changes = array[1] of ref Caldav->Change;
	rem2.changes[0] = ref Caldav->Change("http://stub/y.ics", "\"e\"", 0);
	rem2.items = array[1] of ref Caldav->Item;
	rem2.items[0] = ref Caldav->Item("http://stub/y.ics", "\"e\"",
		event("y", "Remote"));
	rem2.failmultiget = 1;
	s2: ref Sync;
	(s2, e) = calsync->openremote(st2, rem2, "p", "cal");
	t.assert(s2 != nil, "open2: " + e);
	(rr, e) = calsync->run(s2);
	t.assert(rr == nil && e != nil, "failed pull reported");
	le2: ref Entry;
	(le2, e) = caldev->lookup(st2, "cal", "y");
	t.assert(le2 == nil, "failed pull left no object");
	t.assert(s2.cursor == big 0, "pull cursor unchanged");

	# A raised get inside multiget is also a transport failure.
	rem2.failmultiget = 0;
	rem2.raiseget = 1;
	(rr, e) = calsync->run(s2);
	t.assert(rr == nil && e != nil, "raised get reported");
	t.assert(s2.cursor == big 0, "raised get cursor unchanged");
	(le2, e) = caldev->lookup(st2, "cal", "y");
	t.assert(le2 == nil, "raised get left no object");
	t.assert(len dirnames(root2 + "/federation/outbox/p") == 0,
		"raised get no outbox");

	# A raised sync (dead mount, as caldev reports when the listener is
	# gone) must stage the pending push instead of a Broken.
	rem2.raiseget = 0;
	we: ref Entry;
	(we, e) = caldev->write(st2, "cal", "w", event("w", "Pending"));
	t.assert(e == nil, "pending write: " + e);
	rem2.raisesync = 1;
	(rr, e) = calsync->run(s2);
	t.assert(rr == nil && e != nil, "raised sync reported: " + e);
	t.assert(s2.cursor == big 0, "raised sync cursor unchanged");
	(le2, e) = caldev->lookup(st2, "cal", "w");
	t.assert(le2 != nil && e == nil, "raised sync kept local w");
	ob := dirnames(root2 + "/federation/outbox/p");
	t.assert(len ob == 1, "raised sync one outbox record");
	rem2.raisesync = 0;
	(rr, e) = calsync->run(s2);
	t.assert(rr != nil && e == nil, "raised sync replay: " + e);
	t.assert(len dirnames(root2 + "/federation/outbox/p") == 0,
		"raised sync outbox drained");
	t.assert(rem2.puts == 1, "raised sync replayed once");

	testing->reap();
	finish(t);
}

dirnames(dir: string): array of string
{
	fd := sys->open(dir, Sys->OREAD);
	if(fd == nil)
		return nil;
	outv: array of string;
	for(;;){
		(n, ds) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++){
			nv := array[len outv + 1] of string;
			nv[0:] = outv;
			nv[len outv] = ds[i].name;
			outv = nv;
		}
	}
	fd = nil;
	return outv;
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
	raise "fail:calsync outbox tests failed";
}
