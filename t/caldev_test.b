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

ctl(cmd: string): int
{
	fd := sys->open("/mnt/cal/ctl", Sys->OWRITE);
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
	testing->own();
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
	# UIDs with '/', space, '%' and non-ASCII are percent-encoded in
	# object names and decode back to the same UID.
	eb := array[2] of byte;
	eb[0] = byte 16rC3;
	eb[1] = byte 16rA9;
	puid := "a/b c%" + string eb;
	pdata := ics(puid, "20260122T090000Z", "20260122T100000Z", "Percent", "");
	(e, err) = caldev->write(st, "cal", puid, pdata);
	t.assert(err == nil, "complex uid write: " + err);
	t.assert(ctl("reload") == 1, "reload after complex uid");
	penc := "a%2Fb%20c%25%C3%A9";
	(data, err) = readpath("/mnt/cal/calendars/local/cal/" + penc + ".ics");
	t.assert(err == nil && data != nil, "encoded object read: " + err);
	if(data != nil)
		t.assertseq(string data, string pdata, "encoded object bytes");
	(data, err) = readpath("/mnt/cal/calendars/local/cal/" + penc + ".etag");
	t.assert(err == nil && data != nil && len data > 2, "encoded etag");

	wuid := "q/x y%z";
	wdata := ics(wuid, "20260122T110000Z", "20260122T120000Z", "Written", "");
	pfd := sys->create("/mnt/cal/calendars/local/cal/q%2Fx%20y%25z.ics", Sys->OWRITE, 8r666);
	t.assert(pfd != nil, "encoded create: " + sys->sprint("%r"));
	if(pfd != nil){
		sys->write(pfd, wdata, len wdata);
		pfd = nil;
	}
	caldev->reload(st);
	(ple, plerr) := caldev->lookup(st, "cal", wuid);
	t.assert(ple != nil && plerr == nil, "created uid round-trips");
	if(ple != nil){
		(data, err) = caldev->read(st, "cal", wuid);
		t.assert(err == nil && string data == string wdata, "created bytes round-trip");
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

	# Write path: create, edit and delete through files.
	newics := ics("u5", "20260118T110000Z", "20260118T120000Z", "New event", "Room");
	fd := sys->create("/mnt/cal/calendars/local/cal/u5.ics", Sys->OWRITE, 8r666);
	t.assert(fd != nil, "create object: "+sys->sprint("%r"));
	if(fd != nil){
		sys->write(fd, newics, len newics);
		fd = nil;
	}
	(data, err) = readpath("/mnt/cal/calendars/local/cal/u5.ics");
	t.assert(err == nil && data != nil, "created object read");
	if(data != nil)
		t.assertseq(string data, string newics, "created object bytes");
	(data, err) = readpath("/mnt/cal/calendar/2026-01-18");
	if(data != nil)
		t.assert(strstr(string data, "11:00  New event  (Room)") >= 0, "created in day view");
	names = dirnames("/mnt/cal/calendars/local/cal");
	t.assert(countname(names, "u5.ics") == 1, "created object listed once");

	# A create whose object carries a different UID must not appear.
	bad := ics("u9", "20260118T140000Z", "20260118T150000Z", "Bad", "");
	fd = sys->create("/mnt/cal/calendars/local/cal/bad.ics", Sys->OWRITE, 8r666);
	if(fd != nil){
		sys->write(fd, bad, len bad);
		fd = nil;
	}
	(data, err) = readpath("/mnt/cal/calendars/local/cal/bad.ics");
	t.assert(data == nil, "bad uid create rejected");
	names = dirnames("/mnt/cal/calendars/local/cal");
	t.assert(!hasname(names, "bad.ics"), "bad uid not listed");

	# Only object files are writable; etags are read-only.
	fd = sys->open("/mnt/cal/calendars/local/cal/u1.etag", Sys->OWRITE);
	t.assert(fd == nil, "etag write denied");
	fd = nil;

	edit := ics("u1", "20260115T090000Z", "20260115T100000Z", "Edited", "Main St");
	fd = sys->open("/mnt/cal/calendars/local/cal/u1.ics", Sys->OWRITE|Sys->OTRUNC);
	t.assert(fd != nil, "open edit: "+sys->sprint("%r"));
	if(fd != nil){
		sys->write(fd, edit, len edit);
		fd = nil;
	}
	(data, err) = readpath("/mnt/cal/calendars/local/cal/u1.ics");
	if(data != nil)
		t.assert(strstr(string data, "SUMMARY:Edited") >= 0, "edited bytes");
	(data, err) = readpath("/mnt/cal/calendar/2026-01-15");
	if(data != nil)
		t.assert(strstr(string data, "09:00  Edited  (Main St)") >= 0, "edited view");

	r := sys->remove("/mnt/cal/calendars/local/cal/u3.ics");
	t.assert(r >= 0, "remove object: "+sys->sprint("%r"));
	(data, err) = readpath("/mnt/cal/calendars/local/cal/u3.ics");
	t.assert(data == nil && err != nil, "removed object gone");
	(data, err) = readpath("/mnt/cal/calendar/2026-01-15");
	if(data != nil)
		t.assert(strstr(string data, "Pickup") < 0, "removed from day view");

	# ctl: sync queues a request for calsync.
	fd = sys->open("/mnt/cal/ctl", Sys->OWRITE);
	t.assert(fd != nil, "open ctl: "+sys->sprint("%r"));
	if(fd != nil){
		cmd := array of byte "sync\n";
		t.assert(sys->write(fd, cmd, len cmd) == len cmd, "ctl sync");
		fd = nil;
	}
	(_, serr) := readpath(root + "/sync/request");
	t.assert(serr == nil, "sync request queued");

	# ctl: unknown verbs are refused.
	fd = sys->open("/mnt/cal/ctl", Sys->OWRITE);
	if(fd != nil){
		cmd := array of byte "nope\n";
		t.assert(sys->write(fd, cmd, len cmd) < 0, "unknown ctl refused");
		fd = nil;
	}

	# ctl: reload picks up a direct store change.
	u6 := ics("u6", "20260119T080000Z", "20260119T090000Z", "Reloaded", "");
	(e, err) = caldev->write(st, "cal", "u6", u6);
	t.assert(err == nil, "seed u6: "+err);
	fd = sys->open("/mnt/cal/ctl", Sys->OWRITE);
	if(fd != nil){
		cmd := array of byte "reload\n";
		t.assert(sys->write(fd, cmd, len cmd) == len cmd, "ctl reload");
		fd = nil;
	}
	(data, err) = readpath("/mnt/cal/calendar/2026-01-19");
	t.assert(err == nil && data != nil, "reload read");
	if(data != nil)
		t.assert(strstr(string data, "08:00  Reloaded") >= 0, "reload picked up u6");

	# ctl surface: display collections, listen, key, tls.
	other := ics("o1", "20260115T150000Z", "20260115T160000Z", "Other", "");
	(e, err) = caldev->write(st, "other", "o1", other);
	t.assert(err == nil, "seed other: " + err);
	t.assert(ctl("reload") == 1, "ctl reload sees other");
	t.assert(ctl("collections cal") == 1, "ctl collections cal");
	(data, err) = readpath("/mnt/cal/calendar/2026-01-15");
	t.assert(data != nil && strstr(string data, "Other") < 0, "display hides other");
	t.assert(ctl("collections") == 1, "ctl collections clears");
	(data, err) = readpath("/mnt/cal/calendar/2026-01-15");
	t.assert(data != nil && strstr(string data, "Other") >= 0, "clear shows other");
	t.assert(ctl("collections nope") != 1, "unknown collection refused");
	t.assert(ctl("listen 9p tcp!127.0.0.1!15642") == 1, "ctl listen 9p");
	t.assert(ctl("listen 9p tcp!0.0.0.0!15642") != 1, "non-loopback refused");
	t.assert(ctl("listen http 127.0.0.1:0") != 1, "http listener not built");
	t.assert(ctl("listen bogus 1") != 1, "bad listener refused");

	# The 9P listener serves the same tree over loopback.
	(dok, dc) := sys->dial("tcp!127.0.0.1!15642", nil);
	t.assert(dok >= 0, "dial listener: " + sys->sprint("%r"));
	if(dok >= 0){
		nfd := sys->open(dc.dir + "/data", Sys->ORDWR);
		t.assert(nfd != nil, "open listener data: " + sys->sprint("%r"));
		sys->create("/mnt/calnet", Sys->OREAD, 8r777|Sys->DMDIR);
		nm := sys->mount(nfd, nil, "/mnt/calnet", Sys->MREPL|Sys->MCREATE, nil);
		t.assert(nm >= 0, "mount listener: " + sys->sprint("%r"));
		(data, err) = readpath("/mnt/calnet/config");
		t.assert(err == nil && data != nil, "read over listener: " + err);
		if(data != nil)
			t.assert(strstr(string data, "root " + root) >= 0, "listener config");
		net1 := ics("net1", "20260123T090000Z", "20260123T100000Z", "Net", "");
		wfd := sys->create("/mnt/calnet/calendars/local/cal/net1.ics", Sys->OWRITE, 8r666);
		t.assert(wfd != nil, "net create: " + sys->sprint("%r"));
		if(wfd != nil){
			sys->write(wfd, net1, len net1);
			wfd = nil;
		}
		(data, err) = readpath("/mnt/cal/calendars/local/cal/net1.ics");
		t.assert(err == nil && data != nil, "net write visible locally: " + err);
		# The local ETag sidecar must be the committed one.
		(data, err) = readpath("/mnt/cal/calendars/local/cal/net1.etag");
		t.assert(err == nil && data != nil && len data > 2,
			"net write etag locally: " + err);
		if(data != nil)
			t.assertseq(string data, etag(net1) + "\n",
				"net etag matches the body");
		efd := sys->open("/mnt/cal/calendars/local/cal/net1.etag", Sys->OREAD);
		t.assert(efd != nil, "etag open for stat");
		if(efd != nil){
			(ok, ed) := sys->fstat(efd);
			t.assert(ok == 0 && int ed.length == len(etag(net1)) + 1,
				"etag stat length");
			efd = nil;
		}
		(data, err) = readpath("/mnt/calnet/calendars/local/cal/net1.etag");
		t.assert(err == nil && data != nil && len data > 2,
			"net write etag remotely: " + err);
		# Reverse: a local write, then the remote ETag sidecar.
		net2 := ics("net2", "20260123T110000Z", "20260123T120000Z", "Net2", "");
		lfd := sys->create("/mnt/cal/calendars/local/cal/net2.ics", Sys->OWRITE, 8r666);
		if(lfd != nil){
			sys->write(lfd, net2, len net2);
			lfd = nil;
		}
		(data, err) = readpath("/mnt/calnet/calendars/local/cal/net2.etag");
		t.assert(err == nil && data != nil && len data > 2,
			"local write etag remotely: " + err);
		# The advisory lock must mean the same from both paths.
		rl := sys->create("/mnt/calnet/calendars/local/cal/net1.lock",
			Sys->OWRITE|Sys->OEXCL, 8r666);
		t.assert(rl != nil, "remote lock create");
		rl = nil;
		(data, err) = readpath("/mnt/cal/calendars/local/cal/net1.lock");
		t.assert(err == nil && data != nil, "local sees remote lock");
		ll := sys->create("/mnt/cal/calendars/local/cal/net1.lock",
			Sys->OWRITE|Sys->OEXCL, 8r666);
		t.assert(ll == nil, "local lock refused while remote holds");
		if(ll != nil)
			ll = nil;
		ll = sys->create("/mnt/cal/calendars/local/cal/net2.lock",
			Sys->OWRITE|Sys->OEXCL, 8r666);
		t.assert(ll != nil, "local lock create");
		ll = nil;
		rl = sys->create("/mnt/calnet/calendars/local/cal/net2.lock",
			Sys->OWRITE|Sys->OEXCL, 8r666);
		t.assert(rl == nil, "remote lock refused while local holds");
		if(rl != nil)
			rl = nil;
		sys->unmount(nil, "/mnt/calnet");
		nl := sys->create("/mnt/cal/calendars/local/cal/net1.lock",
			Sys->OWRITE|Sys->OEXCL, 8r666);
		t.assert(nl == nil, "remote lock survives unmount");
		if(nl != nil)
			nl = nil;
	}

	keyfile := root + "/testkey";
	kfd := sys->create(keyfile, Sys->OWRITE, 8r600);
	if(kfd != nil){
		sys->write(kfd, array of byte "key\n", 4);
		kfd = nil;
	}
	t.assert(ctl("key " + keyfile) == 1, "ctl key");
	t.assert(ctl("tls reload") != 1, "tls needs files");
	sys->create(root + "/tls", Sys->OREAD, 8r777|Sys->DMDIR);
	cfd := sys->create(root + "/tls/cert.pem", Sys->OWRITE, 8r600);
	if(cfd != nil){
		sys->write(cfd, array of byte "cert\n", 5);
		cfd = nil;
	}
	kfd = sys->create(root + "/tls/key.pem", Sys->OWRITE, 8r600);
	if(kfd != nil){
		sys->write(kfd, array of byte "key\n", 4);
		kfd = nil;
	}
	t.assert(ctl("tls reload") == 1, "tls reload");
	t.assert(ctl("tls reload") == 1, "tls reload again");
	t.assert(ctl("collections cal") == 1, "display set for config");
	(data, err) = readpath(root + "/config");
	t.assert(err == nil, "read store config: " + err);
	if(data != nil){
		cfg := string data;
		t.assert(strstr(cfg, "display cal") >= 0, "config display");
		t.assert(strstr(cfg, "listen 9p tcp!127.0.0.1!15642") >= 0, "config listen");
		t.assert(strstr(cfg, "key " + keyfile) >= 0, "config key");
		t.assert(strstr(cfg, "tlsgen 2") >= 0, "config tlsgen");
	}

	# Wada views: cancelled rows are skipped, an empty summary is
	# (untitled), and duplicates across collections count once.
	t.assert(ctl("collections") == 1, "clear display for Wada checks");
	cancelled := array of byte ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:cx\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260115T100000Z\r\nDTEND:20260115T103000Z\r\n"+
		"STATUS:CANCELLED\r\nSUMMARY:Cancelled\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n");
	untitled := array of byte ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:ux\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260115T110000Z\r\nDTEND:20260115T113000Z\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n");
	dup := ics("dup1", "20260115T090000Z", "20260115T100000Z", "Edited", "Main St");
	(e, err) = caldev->write(st, "cal", "cx", cancelled);
	t.assert(err == nil, "seed cancelled: " + err);
	(e, err) = caldev->write(st, "cal", "ux", untitled);
	t.assert(err == nil, "seed untitled: " + err);
	(e, err) = caldev->write(st, "dup", "dup1", dup);
	t.assert(err == nil, "seed duplicate: " + err);
	t.assert(ctl("reload") == 1, "reload Wada events");
	(data, err) = readpath("/mnt/cal/calendar/2026-01-15");
	t.assert(err == nil && data != nil, "Wada day after seed: " + err);
	if(data != nil)
		t.assertseq(string data, "09:00  Edited  (Main St)\n11:00  (untitled)\n15:00  Other\n", "Wada cancelled/untitled/dedup");
	(data, err) = readpath("/mnt/cal/calendar/index");
	if(data != nil){
		t.assert(strstr(string data, "date=2026-01-15\ntitle=Thu 15\nstatus=3 events\n") >= 0, "Wada index counts deduped active rows");
	}

	sys->unmount(nil, "/mnt/cal");
	testing->reap();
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

countname(a: array of string, s: string): int
{
	n := 0;
	for(i := 0; i < len a; i++)
		if(a[i] == s)
			n++;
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
