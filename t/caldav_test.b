implement CaldavTest;

# The CalDAV client tests run against a local Radicale.  A plain
# `limbtest /t` has no server and skips; tools/caldav_test.sh starts
# Radicale, writes the config this reads, runs the test and stops it.

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "caldav.m";
	caldav: Caldav;
	Client, Collection, Cred, Change, Item, Info: import caldav;

CaldavTest: module {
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

hassuffix(s, suf: string): int
{
	return len s >= len suf && s[len s-len suf:] == suf;
}

# key=value lines from the harness.
readconf(path: string): (string, string, string, int)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return ("", "", "", 0);
	buf := array[4096] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return ("", "", "", 0);
	url, user, pass: string;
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
		"user" => user = val;
		"pass" => pass = val;
		}
	}
	if(url == "" || user == "")
		return ("", "", "", 0);
	return (url, user, pass, 1);
}

findcal(infos: array of ref Info, url: string): ref Info
{
	for(i := 0; i < len infos; i++)
		if(infos[i].url == url)
			return infos[i];
	return nil;
}

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	caldav = load Caldav Caldav->PATH;
	if(testing == nil || caldav == nil)
		raise "fail:load";
	testing->init();

	(url, user, pass, ok) := readconf(confpath);
	if(!ok){
		sys->print("caldav: no %s; skipped (run tools/caldav_test.sh)\n", confpath);
		return;
	}

	t := testing->newT("caldav client");

	# A wrong password is an auth error, not a parse or protocol one.
	bad := ref Cred(user, "not-the-password");
	bc: ref Client;
	berr, bhome: string;
	(bc, berr) = caldav->open(ref Collection("cal", url, ""), bad, 20000);
	if(bc != nil)
		(bhome, berr) = bc.discover();
	t.asserteq(caldav->errclass(berr), caldav->Eauth, "wrong password is auth");

	c: ref Client;
	cerr: string;
	(c, cerr) = caldav->open(ref Collection("cal", url, ""), ref Cred(user, pass), 20000);
	t.assert(c != nil, "open: " + cerr);
	if(c == nil){
		finish(t);
		return;
	}

	home: string;
	(home, cerr) = c.discover();
	t.assert(cerr == nil, "discover: " + cerr);
	t.assert(home != nil && strstr(home, "/" + user + "/") >= 0, "home is the principal");

	infos: array of ref Info;
	(infos, cerr) = c.calendars();
	t.assert(cerr == nil, "calendars: " + cerr);
	t.assert(len infos >= 1, "one calendar listed");
	cal := findcal(infos, url);
	t.assert(cal != nil, "calendar url listed");
	if(cal != nil){
		t.assertseq(cal.displayname, "Test", "calendar displayname");
		t.assert(cal.ctag != nil && cal.ctag != "", "calendar ctag");
		t.assert(cal.token != nil && cal.token != "", "calendar sync token");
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
	raise "fail:caldav tests failed";
}
