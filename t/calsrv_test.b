implement CalsrvTest;

# The minimal CalDAV server write path: PUT/GET/DELETE over Caldev with
# ETags and If-Match/If-None-Match.  No socket is opened.

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "caldev.m";
	caldev: Caldev;
	Store: import caldev;

include "calsrv.m";
	calsrv: Calsrv;
	Server, Response: import calsrv;

CalsrvTest: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

event(uid, summary: string): array of byte
{
	return array of byte ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"+
		"PRODID:-//limbo-caldav//EN\r\nBEGIN:VEVENT\r\nUID:"+uid+"\r\n"+
		"DTSTAMP:20260101T000000Z\r\nDTSTART:20260115T090000Z\r\n"+
		"DTEND:20260115T100000Z\r\nSUMMARY:"+summary+"\r\n"+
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
	calsrv = load Calsrv Calsrv->PATH;
	if(testing == nil || caldev == nil || calsrv == nil)
		raise "fail:load";
	testing->init();

	root := "/tmp/calsrv-" + epoch();
	s: ref Server;
	serr: string;
	(s, serr) = calsrv->open(root, "http://127.0.0.1:5232");
	if(s == nil)
		raise "fail:open:" + serr;

	t := testing->newT("calsrv write path");
	url := "/calendars/local/cal/u1.ics";
	r: ref Response;
	r = s.put("local", url, event("u1", "First"), "", "*");
	t.asserteq(r.status, 201, "create status");
	etag1 := calsrv->hdr(r, "ETag");
	t.assert(etag1 != nil && len etag1 > 2 && etag1[0] == '"', "create etag");

	r = s.get("local", url);
	t.asserteq(r.status, 200, "get status");
	t.assertseq(string r.body, string event("u1", "First"), "get body");
	t.assertseq(calsrv->hdr(r, "ETag"), etag1, "get etag");

	r = s.put("local", url, event("u1", "Second"), etag1, "");
	t.asserteq(r.status, 204, "replace status");
	etag2 := calsrv->hdr(r, "ETag");
	t.assert(etag2 != nil && etag2 != etag1, "replace etag");
	r = s.get("local", url);
	t.assertseq(string r.body, string event("u1", "Second"), "replaced body");

	r = s.put("local", url, event("u1", "Stale"), etag1, "");
	t.asserteq(r.status, 412, "stale If-Match");
	r = s.put("local", url, event("u1", "Third"), "*", "");
	t.asserteq(r.status, 204, "If-Match * exists");
	etag3 := calsrv->hdr(r, "ETag");
	t.assert(etag3 != nil && etag3 != etag2, "If-Match * etag");
	r = s.put("local", "/calendars/local/cal/missing.ics", event("missing", "No"), "*", "");
	t.asserteq(r.status, 412, "If-Match * missing");
	r = s.put("local", url, event("u1", "Again"), "", "*");
	t.asserteq(r.status, 412, "If-None-Match * exists");

	r = s.put("local", "/calendars/local/cal/bad.ics", event("u1", "Mismatch"), "", "*");
	t.asserteq(r.status, 409, "UID mismatch is 409");
	r = s.get("local", "/calendars/local/cal/bad.ics");
	t.asserteq(r.status, 404, "mismatch not stored");
	r = s.get("local", "/calendars/local/cal/nope.ics");
	t.asserteq(r.status, 404, "missing get");

	r = s.delete("local", url, etag1);
	t.asserteq(r.status, 412, "stale delete");
	r = s.delete("local", url, etag3);
	t.asserteq(r.status, 204, "delete status");
	r = s.get("local", url);
	t.asserteq(r.status, 404, "deleted get");
	r = s.delete("local", url, "");
	t.asserteq(r.status, 404, "missing delete");

	r = s.put("local", "/elsewhere/u1.ics", event("u1", "Bad path"), "", "*");
	t.asserteq(r.status, 404, "bad path");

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
	raise "fail:calsrv tests failed";
}
