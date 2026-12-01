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
readconf(path: string): (string, string, string, string, string, string, string, string, string, string, string, int)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return ("", "", "", "", "", "", "", "", "", "", "", 0);
	buf := array[4096] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return ("", "", "", "", "", "", "", "", "", "", "", 0);
	url, user, pass, user2, pass2, tls_url, digest_url, digest_sha_url, digest_ai_url, digest_user, digest_pass: string;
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
		"user2" => user2 = val;
		"pass2" => pass2 = val;
		"tls_url" => tls_url = val;
		"digest_url" => digest_url = val;
		"digest_sha_url" => digest_sha_url = val;
		"digest_ai_url" => digest_ai_url = val;
		"digest_user" => digest_user = val;
		"digest_pass" => digest_pass = val;
		}
	}
	if(url == "" || user == "")
		return ("", "", "", "", "", "", "", "", "", "", "", 0);
	return (url, user, pass, user2, pass2, tls_url, digest_url, digest_sha_url, digest_ai_url, digest_user, digest_pass, 1);
}

digestcheck(url, user, pass, label: string, t: ref T)
{
	dc: ref Client;
	derr: string;
	(dc, derr) = caldav->open(ref Collection("d", url, ""),
		ref Cred(user, pass), 20000);
	t.assert(dc != nil, label + " open: " + derr);
	if(dc != nil){
		home: string;
		(home, derr) = dc.discover();
		t.assert(derr == nil && strstr(home, "/ann/") >= 0,
			label + " discover: " + derr);
	}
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

	(url, user, pass, user2, pass2, tls_url, digest_url, digest_sha_url, digest_ai_url, digest_user, digest_pass, ok) := readconf(confpath);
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

	# A 403 from valid credentials on another principal's collection is
	# auth, not an invalid sync token.
	if(user2 != ""){
		bc2: ref Client;
		berr2: string;
		(bc2, berr2) = caldav->open(ref Collection("cal", url, ""),
			ref Cred(user2, pass2), 20000);
		if(bc2 != nil){
			btok: string;
			bch: array of ref Change;
			(bch, btok, berr2) = bc2.sync("");
			bch = bch;
		}
		t.asserteq(caldav->errclass(berr2), caldav->Eauth, "forbidden sync is auth");
	}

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

	# REPORT calendar-query and calendar-multiget, and GET's ETag.
	changes: array of ref Change;
	(changes, cerr) = c.query("VEVENT");
	t.assert(cerr == nil, "query: " + cerr);
	ch := findchange(changes, "/seed1.ics");
	t.assert(ch != nil, "query finds the seeded event");
	etag := "";
	if(ch != nil)
		etag = ch.etag;
	t.assert(etag != nil && etag != "" && etag[0] == '"', "query etag");
	tch: array of ref Change;
	(tch, cerr) = c.query("VTODO");
	t.assert(cerr == nil, "todo query: " + cerr);
	t.assert(len tch == 0, "no VTODO yet");

	it: ref Item;
	(it, cerr) = c.get(seeded(ch));
	t.assert(cerr == nil, "get: " + cerr);
	if(it != nil){
		t.assert(strstr(string it.data, "UID:seed1") >= 0, "get body uid");
		t.assert(strstr(string it.data, "Seeded event") >= 0, "get body summary");
		t.assertseq(it.etag, etag, "get etag matches query");
	}

	hrefs := array[1] of string;
	hrefs[0] = seeded(ch);
	items: array of ref Item;
	(items, cerr) = c.multiget(hrefs);
	t.assert(cerr == nil, "multiget: " + cerr);
	t.assert(len items == 1, "multiget returns one item");
	if(len items == 1){
		t.assert(strstr(string items[0].data, "UID:seed1") >= 0, "multiget body");
		t.assertseq(items[0].etag, etag, "multiget etag");
	}
	mi: ref Item;
	(mi, cerr) = c.get(c.col.url + "missing.ics");
	t.assert(mi == nil && caldav->errclass(cerr) == caldav->Estorage, "missing object");

	# PUT and DELETE with ETags, and RFC 6578 sync-collection.
	href := c.col.url;
	new1 := href + "new1.ics";
	e1, perr: string;
	(e1, perr) = c.put(new1, event("new1", "New one"), "*");
	t.assert(perr == nil, "put create: " + perr);
	t.assert(e1 != nil && e1 != "", "put returns an etag");
	(it, cerr) = c.get(new1);
	t.assert(cerr == nil && it != nil, "get created: " + cerr);
	if(it != nil)
		t.assertseq(it.etag, e1, "created etag");

	pe: string;
	(pe, perr) = c.put(new1, event("new1", "Again"), "*");
	t.assert(perr != nil && caldav->errclass(perr) == caldav->Econflict, "create-only refused");

	(pe, perr) = c.put(new1, event("new1", "Stale"), "\"not-the-etag\"");
	t.assert(perr != nil && caldav->errclass(perr) == caldav->Econflict, "stale If-Match refused");

	e2, perr2: string;
	(e2, perr2) = c.put(new1, event("new1", "Edited"), e1);
	t.assert(perr2 == nil, "put replace: " + perr2);
	t.assert(e2 != nil && e2 != e1, "replace changes the etag");

	# If-Match: * means the object must exist.
	ex := href + "exists1.ics";
	exe, exerr: string;
	(exe, exerr) = c.put(ex, event("exists1", "First"), "*");
	t.assert(exerr == nil, "exists create: " + exerr);
	exe2, exerr2: string;
	(exe2, exerr2) = c.putexists(ex, event("exists1", "Second"));
	t.assert(exerr2 == nil, "putexists: " + exerr2);
	t.assert(exe2 != nil && exe2 != exe, "putexists new etag");
	(exi, exierr) := c.get(ex);
	t.assert(exierr == nil && exi != nil, "get exists: " + exierr);
	if(exi != nil)
		t.assert(strstr(string exi.data, "Second") >= 0, "putexists body");
	mis, miserr: string;
	(mis, miserr) = c.putexists(href + "no-such-exists.ics", event("noex", "No"));
	t.assert(miserr != nil && caldav->errclass(miserr) == caldav->Econflict, "putexists missing is conflict");
	t.assert(c.delete(ex, exe2) == nil, "delete exists");

	sch: array of ref Change;
	stok, stok2: string;
	(sch, stok, cerr) = c.sync("");
	t.assert(cerr == nil, "sync initial: " + cerr);
	t.assert(stok != nil && stok != "", "initial sync token");
	t.assert(findchange(sch, "/seed1.ics") != nil, "initial sync lists seed");
	t.assert(findchange(sch, "/new1.ics") != nil, "initial sync lists new1");

	third := href + "new2.ics";
	(pe, perr) = c.put(third, event("new2", "Third"), "*");
	t.assert(perr == nil, "put third: " + perr);
	derr: string;
	derr = c.delete(new1, e2);
	t.assert(derr == nil, "delete new1: " + derr);

	badch: array of ref Change;
	badok, baderr: string;
	(badch, badok, baderr) = c.sync("not-a-sync-token");
	badch = badch;
	badok = badok;
	t.asserteq(caldav->errclass(baderr), caldav->Eparse, "bogus sync token is parse");

	delta: array of ref Change;
	(delta, stok2, cerr) = c.sync(stok);
	t.assert(cerr == nil, "sync delta: " + cerr);
	t.assert(stok2 != nil && stok2 != "" && stok2 != stok, "delta advances the token");
	added := findchange(delta, "/new2.ics");
	t.assert(added != nil && added.deleted == 0, "delta lists new2");
	gone := findchange(delta, "/new1.ics");
	t.assert(gone != nil && gone.deleted == 1, "delta reports the deletion");

	derrr: string;
	derrr = c.delete(third, "\"stale\"");
	t.assert(derrr != nil && caldav->errclass(derrr) == caldav->Econflict, "stale delete refused");
	if(added != nil){
		derrr = c.delete(third, added.etag);
		t.assert(derrr == nil, "delete third: " + derrr);
	}
	(it, cerr) = c.get(third);
	t.assert(it == nil && caldav->errclass(cerr) == caldav->Estorage, "deleted object gone");

	# The same client over TLS, with the test CA in /lib/certs.
	if(tls_url != ""){
		tc: ref Client;
		terr: string;
		(tc, terr) = caldav->open(ref Collection("tls", tls_url, ""),
			ref Cred(user, pass), 20000);
		t.assert(tc != nil, "TLS open: " + terr);
		if(tc != nil){
			tinfos: array of ref Info;
			(tinfos, terr) = tc.calendars();
			t.assert(terr == nil && len tinfos >= 1, "TLS calendars: " + terr);
			titem: ref Item;
			(titem, terr) = tc.get(tls_url + "tl1.ics");
			t.assert(terr == nil && titem != nil, "TLS get: " + terr);
			if(titem != nil)
				t.assert(strstr(string titem.data, "UID:tl1") >= 0, "TLS body");
			tn := tls_url + "tlsnew.ics";
			tne: string;
			(tne, terr) = tc.put(tn, event("tlsnew", "Over TLS"), "*");
			tne = tne;
			t.assert(terr == nil, "TLS put: " + terr);
			(titem, terr) = tc.get(tn);
			t.assert(terr == nil && titem != nil, "TLS get new: " + terr);
			te := "";
			if(titem != nil)
				te = titem.etag;
			t.assert(tc.delete(tn, te) == nil, "TLS delete");
		}
	}

	# HTTP Digest against the local challenge fixtures (Radicale has no
	# Digest backend).
	if(digest_url != "")
		digestcheck(digest_url, digest_user, digest_pass, "md5 digest", t);
	if(digest_sha_url != "")
		digestcheck(digest_sha_url, digest_user, digest_pass, "sha256 digest", t);
	if(digest_ai_url != "")
		digestcheck(digest_ai_url, digest_user, digest_pass, "auth-int digest", t);

	# Time-range filtering and C:expand (RFC 4791 9.9).
	rangeitems: array of ref Item;
	(rangeitems, cerr) = c.queryrange("VEVENT", "20260111T000000Z", "20260112T000000Z", 0);
	t.assert(cerr == nil, "queryrange: " + cerr);
	ri := finditem(rangeitems, "/rec1.ics");
	t.assert(ri != nil, "time-range finds the recurrence");
	if(ri != nil)
		t.assert(strstr(string ri.data, "RRULE:FREQ=DAILY;COUNT=3") >= 0, "unexpanded master bytes");

	exp: array of ref Item;
	(exp, cerr) = c.queryrange("VEVENT", "20260110T000000Z", "20260113T000000Z", 1);
	t.assert(cerr == nil, "expand: " + cerr);
	ei := finditem(exp, "/rec1.ics");
	t.assert(ei != nil, "expand returns the event");
	if(ei != nil){
		body := string ei.data;
		t.asserteq(countsub(body, "RECURRENCE-ID"), 3, "expand three instances");
		t.assert(strstr(body, "RECURRENCE-ID:20260111T090000Z") >= 0, "expand middle instance");
		t.assert(strstr(body, "RRULE") < 0, "expand drops the rule");
	}
	none: array of ref Item;
	(none, cerr) = c.queryrange("VEVENT", "20260201T000000Z", "20260202T000000Z", 0);
	t.assert(cerr == nil, "empty range: " + cerr);
	t.assert(len none == 0, "range outside matches nothing");
	dummy: array of ref Item;
	(dummy, cerr) = c.queryrange("VEVENT", "", "", 1);
	t.assert(cerr != nil && caldav->errclass(cerr) == caldav->Eparse, "expand needs a range");

	finish(t);
}

finditem(a: array of ref Item, suffix: string): ref Item
{
	for(i := 0; i < len a; i++)
		if(a[i] != nil && hassuffix(a[i].href, suffix))
			return a[i];
	return nil;
}

countsub(s, sub: string): int
{
	n := 0;
	for(i := 0; i+len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			n++;
	return n;
}

event(uid, summary: string): array of byte
{
	return array of byte ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n" +
		"PRODID:-//limbo-caldav//EN\r\nBEGIN:VEVENT\r\nUID:" + uid + "\r\n" +
		"DTSTAMP:20260101T000000Z\r\nDTSTART:20260116T090000Z\r\n" +
		"DTEND:20260116T100000Z\r\nSUMMARY:" + summary + "\r\n" +
		"END:VEVENT\r\nEND:VCALENDAR\r\n");
}

seeded(ch: ref Change): string
{
	if(ch == nil)
		return "";
	return ch.href;
}

findchange(a: array of ref Change, suffix: string): ref Change
{
	for(i := 0; i < len a; i++)
		if(a[i] != nil && hassuffix(a[i].href, suffix))
			return a[i];
	return nil;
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
