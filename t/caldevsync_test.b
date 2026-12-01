implement CaldevsyncTest;

# The caldev tree with a federation link: ctl sync drives the sync
# layer, config describes the link, and a file write is pushed.
# Needs the Radicale harness; without its config the test skips.

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "caldev.m";
	caldev: Caldev;
	Store, Meta: import caldev;

include "caldav.m";
	caldav: Caldav;
	Client, Collection, Cred, Item: import caldav;

CaldevsyncTest: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

Cmd: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

confpath: con "/tmp/opencode/caldav.conf";
linkspath: con "/tmp/opencode/sync.links";

strstr(s, sub: string): int
{
	for(i := 0; i+len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return i;
	return -1;
}

hassuffix(s, suf: string): int
{
	return len s >= len suf && s[len s-len suf:] == suf;
}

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

readpath(path: string): (array of byte, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, "open " + path + ": " + sys->sprint("%r"));
	buf := array[8192] of byte;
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

writefile(path: string, data: array of byte): string
{
	fd := sys->create(path, Sys->OWRITE|Sys->OTRUNC, 8r666);
	if(fd == nil)
		return sys->sprint("%r");
	n := 0;
	while(n < len data){
		m := sys->write(fd, data[n:], len data - n);
		if(m <= 0){
			fd = nil;
			return sys->sprint("%r");
		}
		n += m;
	}
	fd = nil;
	return nil;
}

ctl(cmd: string): string
{
	fd := sys->open("/mnt/cal/ctl", Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("%r");
	data := array of byte (cmd + "\n");
	n := sys->write(fd, data, len data);
	fd = nil;
	if(n != len data)
		return sys->sprint("%r");
	return nil;
}

event(uid, summary: string): array of byte
{
	return array of byte ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n" +
		"PRODID:-//limbo-caldav//EN\r\nBEGIN:VEVENT\r\nUID:" + uid + "\r\n" +
		"DTSTAMP:20260101T000000Z\r\nDTSTART:20260117T090000Z\r\n" +
		"DTEND:20260117T100000Z\r\nSUMMARY:" + summary + "\r\n" +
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

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	caldev = load Caldev Caldev->PATH;
	caldav = load Caldav Caldav->PATH;
	if(testing == nil || caldev == nil || caldav == nil)
		raise "fail:load";
	testing->init();
	testing->own();

	(url0, sync_url, user, pass, ok) := readconf(confpath);
	if(!ok){
		sys->print("caldevsync: no %s; skipped (run tools/caldav_test.sh)\n", confpath);
		return;
	}
	if(sys->open(linkspath, Sys->OREAD) == nil){
		sys->print("caldevsync: no %s; skipped\n", linkspath);
		return;
	}

	# factotum holds the link with no user/pass in the links file.
	sys->create("/mnt", Sys->OREAD, 8r777|Sys->DMDIR);
	sys->create("/mnt/factotum", Sys->OREAD, 8r777|Sys->DMDIR);
	fac := load Cmd "/dis/auth/factotum.dis";
	if(fac != nil){
		fac->init(nil, "factotum" :: "-m" :: "/mnt/factotum" :: nil);
		ffd := sys->open("/mnt/factotum/ctl", Sys->OWRITE);
		if(ffd != nil){
			sys->fprint(ffd, "key proto=pass service=caldav server=127.0.0.1 user=%s !password=%s\n", user, pass);
			ffd = nil;
		}
	}

	client: ref Client;
	cerr: string;
	(client, cerr) = caldav->open(ref Collection("sync", sync_url, ""),
		ref Cred(user, pass), 20000);
	if(client == nil)
		raise "fail:client:" + cerr;

	root := "/tmp/caldevsync-" + epoch();
	st: ref Store;
	serr: string;
	(st, serr) = caldev->initstore(root);
	if(st == nil)
		raise "fail:store:" + serr;
	serr = caldev->setmeta(st, "sync", ref Meta("Family", "test", "#336699", "7", "", nil));
	if(serr != nil)
		raise "fail:meta:" + serr;

	cmd := load Cmd "/dis/caldev.dis";
	if(cmd == nil)
		raise "fail:load caldev";
	cmd->init(nil, "caldev" :: "-r" :: root :: "-m" :: "/mnt/cal" ::
		"-f" :: linkspath :: "-T" :: "2026-01-15" :: nil);

	t := testing->newT("caldev tree with sync");

	# config is a truthful, secret-free view of the link.
	(data, err) := readpath("/mnt/cal/config");
	t.assert(err == nil, "read config: " + err);
	if(data != nil){
		cfg := string data;
		t.assert(strstr(cfg, "link rad sync " + sync_url) >= 0, "config lists the link");
		t.assert(strstr(cfg, pass) < 0, "config has no password");
	}
	(data, err) = readpath("/mnt/cal/status");
	if(data != nil){
		t.assert(strstr(string data, "serving") == 0, "status is server status");
		t.assert(strstr(string data, "collections") >= 0, "status counts collections");
	}

	# Collection metadata: the collections mirror and .meta.
	names := dirnames("/mnt/cal/collections");
	t.assert(hasname(names, "sync"), "collections lists sync");
	(data, err) = readpath("/mnt/cal/collections/sync");
	t.assert(err == nil, "read collections/sync: " + err);
	if(data != nil){
		mt := string data;
		t.assert(strstr(mt, "displayname=Family") >= 0, "mirror displayname");
		t.assert(strstr(mt, "components=VEVENT,VTODO") >= 0, "mirror components");
	}
	(data, err) = readpath("/mnt/cal/calendars/local/sync/.meta");
	t.assert(err == nil, "read .meta: " + err);
	if(data != nil)
		t.assert(strstr(string data, "displayname=Family") >= 0, ".meta displayname");

	# Conditional write lock: OEXCL create, read, remove.
	lpath := "/mnt/cal/calendars/local/sync/tree1.lock";
	fd := sys->create(lpath, Sys->OWRITE, 8r666);
	t.assert(fd != nil, "create lock: " + sys->sprint("%r"));
	if(fd != nil){
		sys->write(fd, array of byte "pid 1\n", 6);
		fd = nil;
	}
	(data, err) = readpath(lpath);
	t.assert(err == nil && data != nil && len data > 0, "read lock");
	fd = sys->create(lpath, Sys->OWRITE|Sys->OEXCL, 8r666);
	t.assert(fd == nil, "lock is exclusive");
	fd = nil;
	r := sys->remove(lpath);
	t.assert(r >= 0, "remove lock: " + sys->sprint("%r"));
	(data, err) = readpath(lpath);
	t.assert(data == nil, "lock gone");

	# ctl sync pulls the seeded remote object into the tree.
	serr = ctl("sync");
	t.assert(serr == nil, "ctl sync: " + serr);
	(data, err) = readpath("/mnt/cal/calendars/local/sync/pull1.ics");
	t.assert(err == nil && data != nil && strstr(string data, "UID:pull1") >= 0, "pulled object visible");
	(data, err) = readpath("/mnt/cal/calendar/2026-01-14");
	t.assert(err == nil && data != nil && strstr(string data, "09:00  Pulled") >= 0, "Wada day view after pull");
	(data, err) = readpath("/mnt/cal/calendar.status");
	t.assert(err == nil && data != nil && strstr(string data, "event") >= 0, "Wada status after pull");
	(data, err) = readpath("/mnt/cal/status");
	if(data != nil)
		t.assert(strstr(string data, "sync rad pulled=") >= 0, "status reports the sync");
	t.assert(ctl("sync fact") == nil, "factotum-backed link syncs");
	(data, err) = readpath("/mnt/cal/status");
	if(data != nil)
		t.assert(strstr(string data, "sync fact") >= 0, "status reports the factotum link");

	# A file write through the tree is pushed by ctl sync.
	tree1 := event("tree1", "From tree");
	serr = writefile("/mnt/cal/calendars/local/sync/tree1.ics", tree1);
	t.assert(serr == nil, "write tree1: " + serr);
	serr = ctl("sync");
	t.assert(serr == nil, "ctl sync push: " + serr);
	(it, gerr) := client.get(sync_url + "tree1.ics");
	t.assert(gerr == nil && it != nil, "server has tree1: " + gerr);
	if(it != nil)
		t.assert(strstr(string it.data, "UID:tree1") >= 0, "tree1 bytes on server");

	# A remote put is pulled back into the tree.
	(pe, perr) := client.put(sync_url + "tree2.ics", event("tree2", "From server"), "*");
	t.assert(perr == nil, "remote put tree2: " + perr);
	serr = ctl("sync");
	t.assert(serr == nil, "ctl sync pull: " + serr);
	(data, err) = readpath("/mnt/cal/calendars/local/sync/tree2.ics");
	t.assert(err == nil && data != nil && strstr(string data, "UID:tree2") >= 0, "remote object visible");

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

hasname(a: array of string, s: string): int
{
	for(i := 0; i < len a; i++)
		if(a[i] == s)
			return 1;
	return 0;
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
	raise "fail:caldevsync tests failed";
}
