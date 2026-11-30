implement CaldevTest;

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "keyring.m";
	keyring: Keyring;

include "caldev.m";
	caldev: Caldev;
	Store, Entry: import caldev;

CaldevTest: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

Cmd: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

stderr: ref Sys->FD;
root: string;

ics(uid, start, end, summary, location: string): array of byte
{
	s := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:"+uid+"\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:"+start+"\r\nDTEND:"+end+"\r\n"+
		"SUMMARY:"+summary+"\r\n";
	if(location != "")
		s += "LOCATION:"+location+"\r\n";
	return array of byte (s+"END:VEVENT\r\nEND:VCALENDAR\r\n");
}

allday(uid, day, end, summary: string): array of byte
{
	return array of byte ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:"+uid+"\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART;VALUE=DATE:"+day+"\r\nDTEND;VALUE=DATE:"+end+"\r\n"+
		"SUMMARY:"+summary+"\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n");
}

readpath(path: string): (array of byte, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, "open "+path+": "+sys->sprint("%r"));
	(ok, d) := sys->fstat(fd);
	if(ok < 0)
		return (nil, "stat");
	buf := array[int d.length + 4096] of byte;
	n := 0;
	for(;;){
		m := sys->read(fd, buf[n:], len buf - n);
		if(m <= 0)
			break;
		n += m;
		if(n == len buf){
			nb := array[len buf * 2] of byte;
			nb[0:] = buf;
			buf = nb;
		}
	}
	return (buf[0:n], nil);
}

hex(d: array of byte): string
{
	h := "0123456789abcdef";
	s := "";
	for(i := 0; i < len d; i++)
		s += h[(int d[i] >> 4) & 15:][0:1] + h[int d[i] & 15:][0:1];
	return s;
}

etag(data: array of byte): string
{
	d := array[Keyring->SHA256dlen] of byte;
	keyring->sha256(data, len data, d, nil);
	return "\"" + hex(d) + "\"";
}

strstr(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return i;
	return -1;
}

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	testing = load Testing Testing->PATH;
	keyring = load Keyring Keyring->PATH;
	caldev = load Caldev Caldev->PATH;
	if(testing == nil || keyring == nil || caldev == nil)
		raise "fail:load";
	testing->init();
	root = "/tmp/caldev-tree-" + epoch();
	st: ref Store;
	err: string;
	(st, err) = caldev->initstore(root);
	if(st == nil)
		raise "fail:" + err;

	u1 := ics("u1", "20260115T090000Z", "20260115T100000Z", "Dentist", "Main St");
	u2 := allday("u2", "20260116", "20260117", "Trip");
	u3 := ics("u3", "20260115T133000Z", "20260115T143000Z", "Pickup", "");
	e: ref Entry;
	(e, err) = caldev->write(st, "cal", "u1", u1);
	if(err != nil) raise "fail:seed1:"+err;
	(e, err) = caldev->write(st, "cal", "u2", u2);
	if(err != nil) raise "fail:seed2:"+err;
	(e, err) = caldev->write(st, "cal", "u3", u3);
	if(err != nil) raise "fail:seed3:"+err;
	vtodo := array of byte ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VTODO\r\n"+
		"UID:t1\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DUE:20260120T170000Z\r\nSUMMARY:Return\r\n"+
		"STATUS:NEEDS-ACTION\r\nPRIORITY:5\r\n"+
		"END:VTODO\r\nEND:VCALENDAR\r\n");
	(e, err) = caldev->write(st, "cal", "t1", vtodo);
	if(err != nil) raise "fail:seedtask:"+err;
	u4 := allday("u4", "20260120", "20260123", "Conference");
	(e, err) = caldev->write(st, "cal", "u4", u4);
	if(err != nil) raise "fail:seed4:"+err;

	(es, lserr) := caldev->ls(st, "cal");
	cmd := load Cmd "/dis/caldev.dis";
	if(cmd == nil)
		raise "fail:load caldev";
	cmd->init(nil, "caldev" :: "-r" :: root :: "-m" :: "/mnt/cal" :: "-T" :: "2026-01-15" :: nil);

	t := testing->newT("caldev tree");
	data: array of byte;
	(data, err) = readpath("/mnt/cal/calendar/index");
	t.assert(err == nil, "read index: "+err);
	if(data != nil){
		s := string data;
		t.assert(strstr(s, "date=2026-01-15\ntitle=Thu 15\nstatus=2 events\n") >= 0, "index block");
	}
	(data, err) = readpath("/mnt/cal/calendar/2026-01-15");
	t.assert(err == nil, "read day: "+err);
	if(data != nil)
		t.assertseq(string data, "09:00  Dentist  (Main St)\n13:30  Pickup\n", "day lines");
	(data, err) = readpath("/mnt/cal/calendar/2026-01-16");
	if(data != nil)
		t.assertseq(string data, "All day  Trip\n", "all-day line");
	(data, err) = readpath("/mnt/cal/calendar.status");
	if(data != nil)
		t.assertseq(string data, "1 year · 4 events\n", "status line");

	(data, err) = readpath("/mnt/cal/calendars/local/cal/u1.ics");
	t.assert(err == nil && data != nil, "raw object read");
	if(data != nil){
		t.assertseq(etag(data), etag(u1), "raw etag");
		(data, err) = readpath("/mnt/cal/calendars/local/cal/u1.etag");
		t.assert(err == nil, "etag read");
		if(data != nil)
			t.assertseq(string data, etag(u1) + "\n", "etag file");
	}
	(data, err) = readpath("/mnt/cal/day/2026-01-15");
	if(data != nil){
		t.assert(strstr(string data, "\"uid\":\"u1\"") >= 0, "day json");
	}
	(data, err) = readpath("/mnt/cal/range/2026-01-15-2026-01-16");
	if(data != nil)
		t.assert(strstr(string data, "\"uid\":\"u2\"") >= 0, "range json");
	# multi-day event appears on every overlapped day in day/
	(data, err) = readpath("/mnt/cal/day/2026-01-21");
	if(data != nil)
		t.assert(strstr(string data, "\"uid\":\"u4\"") >= 0, "multi-day day");
	# directories enumerate their entries
	names := dirnames("/mnt/cal/day");
	t.assert(hasname(names, "2026-01-15"), "day dir enumerates dates");
	names = dirnames("/mnt/cal/range");
	t.assert(hasname(names, "2026-01-15-2026-01-21"), "range dir enumerates weeks");
	(data, err) = readpath("/mnt/cal/tasks/index");
	if(data != nil){
		ts := string data;
		t.assert(strstr(ts, "uid=t1") >= 0, "task index uid");
		t.assert(strstr(ts, "due=2026-01-20T17:00:00Z") >= 0, "task due");
		t.assert(strstr(ts, "summary=Return") >= 0, "task summary");
		t.assert(strstr(ts, "priority=5") >= 0, "task priority");
	}
	(data, err) = readpath("/mnt/cal/tasks/2026-01-20");
	if(data != nil)
		t.assertseq(string data, "17:00  Return  [NEEDS-ACTION]\n", "task day");
	(data, err) = readpath("/mnt/cal/tasks/objects/t1.ics");
	if(data != nil)
		t.assertseq(string data, string vtodo, "task raw");
	tnames := dirnames("/mnt/cal/tasks/objects");
	t.assert(hasname(tnames, "t1.ics"), "task object listed");
	(data, err) = readpath("/mnt/cal/ctl");
	if(data != nil)
		t.assertseq(string data, "ok\n", "ctl stub");

	sys->unmount(nil, "/mnt/cal");
	finish(t);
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

hasname(a: array of string, s: string): int
{
	for(i := 0; i < len a; i++)
		if(a[i] == s)
			return 1;
	return 0;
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

finish(t: ref Testing->T)
{
	if(testing->done(t)){
		testing->summary(1, 0, 0);
		return;
	}
	testing->summary(1, 1, 0);
	raise "fail:caldev tree tests failed";
}
