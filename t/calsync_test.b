implement CalsyncTest;

# Sync-layer tests against the local Radicale started by
# tools/caldav_test.sh.  Without its config the test skips, so plain
# `limbtest /t` still passes.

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
	caldav: Caldav;
	Client, Collection, Cred, Item: import caldav;

include "calsync.m";
	calsync: Calsync;
	Sync, Result: import calsync;

CalsyncTest: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

confpath: con "/tmp/opencode/caldav.conf";

strstr(s, sub: string): int
{
	for(i := 0; i+len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return i;
	return -1;
}

# key=value lines from the harness.
readconf(path: string): (string, string, string, string, int)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return ("", "", "", "", 0);
	buf := array[4096] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return ("", "", "", "", 0);
	url, sync, user, pass: string;
	(nf, f) := sys->tokenize(string buf[0:n], "\n");
	for(; f != nil; f = tl f){
		line := hd f;
		i := strstr(line, "=");
		if(i < 0)
			continue;
		key := line[0:i];
		val := line[i+1:];
		case key {
		"url" => url = val;
		"sync_url" => sync = val;
		"user" => user = val;
		"pass" => pass = val;
		}
	}
	if(sync == "" || user == "")
		return ("", "", "", "", 0);
	return (url, sync, user, pass, 1);
}

event(uid, summary: string): array of byte
{
	return array of byte ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n" +
		"PRODID:-//limbo-caldav//EN\r\nBEGIN:VEVENT\r\nUID:" + uid + "\r\n" +
		"DTSTAMP:20260101T000000Z\r\nDTSTART:20260116T090000Z\r\n" +
		"DTEND:20260116T100000Z\r\nSUMMARY:" + summary + "\r\n" +
		"END:VEVENT\r\nEND:VCALENDAR\r\n");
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

dirnames(path: string): array of string
{
	a: array of string;
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	for(;;){
		(n, ds) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			a = addname(a, ds[i].name);
	}
	return a;
}

addname(a: array of string, s: string): array of string
{
	n := array[len a + 1] of string;
	n[0:] = a;
	n[len a] = s;
	return n;
}

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	caldev = load Caldev Caldev->PATH;
	caldav = load Caldav Caldav->PATH;
	calsync = load Calsync Calsync->PATH;
	if(testing == nil || caldev == nil || caldav == nil || calsync == nil)
		raise "fail:load";
	testing->init();
	testing->own();

	(url0, sync_url, user, pass, ok) := readconf(confpath);
	if(!ok){
		sys->print("calsync: no %s; skipped (run tools/caldav_test.sh)\n", confpath);
		return;
	}

	client: ref Client;
	cerr: string;
	(client, cerr) = caldav->open(ref Collection("sync", sync_url, ""),
		ref Cred(user, pass), 20000);
	if(client == nil)
		raise "fail:client:" + cerr;

	root := "/tmp/calsync-" + epoch();
	st: ref Store;
	serr: string;
	(st, serr) = caldev->initstore(root);
	if(st == nil)
		raise "fail:store:" + serr;

	s: ref Sync;
	(s, serr) = calsync->open(st, client, "rad", "sync");
	t := testing->newT("calsync tree to CalDAV");
	t.assert(s != nil, "open: " + serr);
	if(s == nil){
		finish(t);
		return;
	}

	# Pull the seeded object through sync-collection.
	r: ref Result;
	(r, serr) = calsync->run(s);
	t.assert(serr == nil, "first run: " + serr);
	t.assert(r != nil && r.pulled >= 1, "pull seeded object");
	data, rerr: string;
	if(st != nil){
		(d, e) := caldev->read(st, "sync", "pull1");
		data = string d;
		rerr = e;
	}
	t.assert(rerr == nil && strstr(data, "UID:pull1") >= 0, "seeded object is local");

	# A local create is pushed with If-None-Match.
	(_, werr) := caldev->write(st, "sync", "push1", event("push1", "Pushed"));
	t.assert(werr == nil, "local create: " + werr);
	(r, serr) = calsync->run(s);
	t.assert(serr == nil, "push run: " + serr);
	t.assert(r != nil && r.pushed == 1, "local create pushed");
	(it, gerr) := client.get(sync_url + "push1.ics");
	t.assert(gerr == nil && it != nil, "server has push1: " + gerr);

	# Both sides edit: the server wins and the local body is kept.
	caldev->write(st, "sync", "both1", event("both1", "Base"));
	(r, serr) = calsync->run(s);
	t.assert(serr == nil, "both base: " + serr);
	(it, gerr) = client.get(sync_url + "both1.ics");
	t.assert(gerr == nil && it != nil, "both1 on server: " + gerr);
	base := "";
	if(it != nil)
		base = it.etag;
	caldev->write(st, "sync", "both1", event("both1", "Local version"));
	(pe, perr) := client.put(sync_url + "both1.ics", event("both1", "Server version"), base);
	t.assert(perr == nil, "server edit: " + perr);
	(r, serr) = calsync->run(s);
	t.assert(serr == nil, "conflict run: " + serr);
	t.assert(r != nil && r.conflicts == 1, "one conflict");
	(d, e) := caldev->read(st, "sync", "both1");
	t.assert(e == nil && strstr(string d, "Server version") >= 0, "server wins locally");
	confdir := root + "/federation/conflict/rad";
	names := dirnames(confdir);
	t.assert(len names >= 1, "conflict file kept");

	# A remote delete removes the local object.
	(it, gerr) = client.get(sync_url + "push1.ics");
	t.assert(gerr == nil && it != nil, "push1 before delete: " + gerr);
	if(it != nil)
		t.assert(client.delete(sync_url + "push1.ics", it.etag) == nil, "remote delete");
	(r, serr) = calsync->run(s);
	t.assert(serr == nil, "remote delete run: " + serr);
	t.assert(r != nil && r.removed >= 1, "remote delete applied");
	(le, lerr) := caldev->lookup(st, "sync", "push1");
	t.assert(le == nil, "push1 gone locally");

	# A local delete is pushed with If-Match.
	(rmseq, rmerr) := caldev->remove(st, "sync", "both1");
	t.assert(rmseq != big 0 && rmerr == nil, "local remove: " + rmerr);
	(r, serr) = calsync->run(s);
	t.assert(serr == nil, "local delete run: " + serr);
	t.assert(r != nil && r.deleted == 1, "local delete pushed");
	gone: ref Item;
	(gone, gerr) = client.get(sync_url + "both1.ics");
	t.assert(gone == nil && gerr != nil && caldav->errclass(gerr) == caldav->Estorage, "both1 gone remotely");

	# Non-simple UIDs round-trip: the remote href is percent-encoded and
	# decoded back to the local UID.
	eb := array[2] of byte;
	eb[0] = byte 16rC3;
	eb[1] = byte 16rA9;
	localodd := "a b%" + string eb;
	(oe, oerr) := caldev->write(st, "sync", localodd, event(localodd, "Odd local"));
	oerr = oerr;
	t.assert(serr == nil, "local odd write: " + serr);
	(r, serr) = calsync->run(s);
	t.assert(serr == nil, "odd push run: " + serr);
	t.assert(r != nil && r.pushed == 1, "odd uid pushed");
	oddurl := sync_url + caldev->encuid(localodd) + ".ics";
	(it, gerr) = client.get(oddurl);
	t.assert(gerr == nil && it != nil, "odd uid on server: " + gerr);
	if(it != nil)
		t.assert(strstr(string it.data, "UID:" + localodd) >= 0, "odd uid bytes remote");

	remoteodd := "r s%2" + string eb;
	(pe2, perr2) := client.put(sync_url + caldev->encuid(remoteodd) + ".ics",
		event(remoteodd, "Odd remote"), "*");
	t.assert(perr2 == nil, "remote odd put: " + perr2);
	(r, serr) = calsync->run(s);
	t.assert(serr == nil, "odd pull run: " + serr);
	(loe, loerr) := caldev->lookup(st, "sync", remoteodd);
	t.assert(loe != nil && loerr == nil, "odd remote uid mapped local");

	(r, serr) = calsync->run(s);
	t.assert(serr == nil, "odd quiet run: " + serr);
	t.assert(r != nil && r.pushed == 0 && r.pulled == 0, "odd state round-trips");

	# A stale token falls back to a full sync; an object that was in the
	# base and is gone remotely is removed locally.
	goneuid := "gone1";
	(ge, gwerr) := caldev->write(st, "sync", goneuid, event(goneuid, "Gone"));
	t.assert(gwerr == nil, "gone write: " + gwerr);
	(r, serr) = calsync->run(s);
	t.assert(serr == nil, "gone push run: " + serr);
	(git, ggerr) := client.get(sync_url + "gone1.ics");
	t.assert(ggerr == nil && git != nil, "gone on server: " + ggerr);
	if(git != nil)
		t.assert(client.delete(sync_url + "gone1.ics", git.etag) == nil, "gone remote delete");
	s.token = "not-a-sync-token";
	(r, serr) = calsync->run(s);
	t.assert(serr == nil, "stale token full sync: " + serr);
	(gele, gelerr) := caldev->lookup(st, "sync", goneuid);
	t.assert(gele == nil && gelerr != nil, "stale local object removed");
	t.assert(r != nil && r.removed >= 1, "stale removal counted");
	t.assert(s.token != "not-a-sync-token", "token replaced");

	# State is kept: a new link starts from the saved token.
	tok := "";
	if(r != nil)
		tok = r.token;
	s2: ref Sync;
	(s2, serr) = calsync->open(st, client, "rad", "sync");
	t.assert(s2 != nil, "reopen: " + serr);
	if(s2 != nil){
		t.assert(s2.token == tok && s2.token != "", "token persisted");
		r2: ref Result;
		(r2, serr) = calsync->run(s2);
		t.assert(serr == nil, "quiet run: " + serr);
		t.assert(r2 != nil && r2.pulled == 0 && r2.pushed == 0 && r2.conflicts == 0, "quiet run changes nothing");
	}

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
	raise "fail:calsync tests failed";
}
