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

	# OPTIONS advertises the CalDAV methods.
	r = s.options("local");
	t.asserteq(r.status, 200, "options status");
	allow := calsrv->hdr(r, "Allow");
	t.assert(allow != nil && strstr(allow, "PROPFIND") >= 0, "options allow propfind");
	t.assert(allow != nil && strstr(allow, "REPORT") >= 0, "options allow report");

	# MKCALENDAR creates an empty collection; a second is 405.
	fresh := "/calendars/local/fresh/";
	r = s.mkcalendar("local", fresh, nil);
	t.asserteq(r.status, 201, "mkcalendar status");
	r = s.mkcalendar("local", fresh, nil);
	t.asserteq(r.status, 405, "mkcalendar exists");
	r = s.propfind("local", fresh, 0, nil);
	t.asserteq(r.status, 207, "propfind fresh");
	t.assert(strstr(string r.body, "resourcetype") >= 0, "propfind resourcetype");
	t.assert(strstr(string r.body, "calendar") >= 0, "propfind calendar");

	# PROPFIND Depth 1 lists objects with ETags.
	u2url := "/calendars/local/cal/u2.ics";
	r = s.put("local", u2url, event("u2", "Prop"), "", "*");
	t.asserteq(r.status, 201, "u2 create");
	etagU2 := calsrv->hdr(r, "ETag");
	r = s.propfind("local", "/calendars/local/cal/", 1, nil);
	t.asserteq(r.status, 207, "propfind depth1");
	t.assert(strstr(string r.body, "u2.ics") >= 0, "propfind lists u2");
	t.assert(etagU2 != nil && strstr(string r.body, etagU2) >= 0, "propfind etag");

	# REPORT calendar-query returns object data.
	rep := "<?xml version=\"1.0\"?><C:calendar-query xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\"><D:prop><D:getetag/><C:calendar-data/></D:prop><C:filter><C:comp-filter name=\"VCALENDAR\"/></C:filter></C:calendar-query>";
	r = s.report("local", "/calendars/local/cal/", array of byte rep);
	t.asserteq(r.status, 207, "report query status");
	t.assert(strstr(string r.body, "u2.ics") >= 0, "report query href");
	t.assert(strstr(string r.body, "UID:u2") >= 0, "report query data");

	# REPORT calendar-multiget: the named object and a missing one.
	mg := "<?xml version=\"1.0\"?><C:calendar-multiget xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\"><D:prop><D:getetag/><C:calendar-data/></D:prop><D:href>/calendars/local/cal/u2.ics</D:href><D:href>/calendars/local/cal/nope.ics</D:href></C:calendar-multiget>";
	r = s.report("local", "/calendars/local/cal/", array of byte mg);
	t.asserteq(r.status, 207, "multiget status");
	t.assert(strstr(string r.body, "u2.ics") >= 0, "multiget present href");
	t.assert(strstr(string r.body, "UID:u2") >= 0, "multiget data");
	t.assert(strstr(string r.body, "nope.ics") >= 0, "multiget missing href");
	t.assert(countsub(string r.body, "404 Not Found") >= 1, "multiget missing 404");

	# calendar-query applies the component filter and time range.
	r1 := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:r1\r\n"+
		"DTSTAMP:20260101T000000Z\r\nDTSTART:20260101T090000Z\r\n"+
		"DTEND:20260101T100000Z\r\nRRULE:FREQ=DAILY;COUNT=3\r\n"+
		"SUMMARY:Repeat\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
	r2 := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:r2\r\n"+
		"DTSTAMP:20260101T000000Z\r\nDTSTART:20260201T090000Z\r\n"+
		"DTEND:20260201T100000Z\r\nSUMMARY:Later\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	r = s.put("local", "/calendars/local/cal/r1.ics", array of byte r1, "", "*");
	t.asserteq(r.status, 201, "r1 create");
	r = s.put("local", "/calendars/local/cal/r2.ics", array of byte r2, "", "*");
	t.asserteq(r.status, 201, "r2 create");

	qrange := "<?xml version=\"1.0\"?><C:calendar-query xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\"><D:prop><D:getetag/><C:calendar-data/></D:prop><C:filter><C:comp-filter name=\"VCALENDAR\"><C:comp-filter name=\"VEVENT\"><C:time-range start=\"20260102T000000Z\" end=\"20260103T000000Z\"/></C:comp-filter></C:comp-filter></C:filter></C:calendar-query>";
	r = s.report("local", "/calendars/local/cal/", array of byte qrange);
	t.asserteq(r.status, 207, "range query status");
	t.assert(strstr(string r.body, "r1.ics") >= 0, "range query includes recurrence");
	t.assert(strstr(string r.body, "r2.ics") < 0, "range query excludes later");
	t.assert(strstr(string r.body, "u2.ics") < 0, "range query excludes other dates");

	qexpand := "<?xml version=\"1.0\"?><C:calendar-query xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\"><D:prop><D:getetag/><C:calendar-data/></D:prop><C:filter><C:comp-filter name=\"VCALENDAR\"><C:comp-filter name=\"VEVENT\"><C:time-range start=\"20260101T000000Z\" end=\"20260104T000000Z\"/></C:comp-filter></C:comp-filter></C:filter><C:expand start=\"20260101T000000Z\" end=\"20260104T000000Z\"/></C:calendar-query>";
	r = s.report("local", "/calendars/local/cal/", array of byte qexpand);
	t.asserteq(r.status, 207, "expand query status");
	t.asserteq(countsub(string r.body, "RECURRENCE-ID"), 3, "expand recurrence ids");
	t.assert(strstr(string r.body, "RRULE") < 0, "expand drops rule");
	t.assert(strstr(string r.body, "r1.ics") >= 0, "expand keeps href");

	qtodo := "<?xml version=\"1.0\"?><C:calendar-query xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\"><D:prop><D:getetag/><C:calendar-data/></D:prop><C:filter><C:comp-filter name=\"VCALENDAR\"><C:comp-filter name=\"VTODO\"/></C:comp-filter></C:filter></C:calendar-query>";
	r = s.report("local", "/calendars/local/cal/", array of byte qtodo);
	t.asserteq(r.status, 207, "todo query status");
	t.assert(strstr(string r.body, "u2.ics") < 0, "todo query excludes events");

	# prop-filter text-match and param-filter.
	qprop := "<?xml version=\"1.0\"?><C:calendar-query xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\"><D:prop><D:getetag/><C:calendar-data/></D:prop><C:filter><C:comp-filter name=\"VCALENDAR\"><C:comp-filter name=\"VEVENT\"><C:prop-filter name=\"SUMMARY\"><C:text-match>repeat</C:text-match></C:prop-filter></C:comp-filter></C:comp-filter></C:filter></C:calendar-query>";
	r = s.report("local", "/calendars/local/cal/", array of byte qprop);
	t.asserteq(r.status, 207, "prop-filter status");
	t.assert(strstr(string r.body, "r1.ics") >= 0, "prop-filter includes repeat");
	t.assert(strstr(string r.body, "r2.ics") < 0, "prop-filter excludes later");
	t.assert(strstr(string r.body, "u2.ics") < 0, "prop-filter excludes prop");
	tz1 := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:tz1\r\n"+
		"DTSTAMP:20260101T000000Z\r\n"+
		"DTSTART;TZID=America/New_York:20260120T090000\r\n"+
		"DTEND;TZID=America/New_York:20260120T100000\r\n"+
		"SUMMARY:TZ event\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
	r = s.put("local", "/calendars/local/cal/tz1.ics", array of byte tz1, "", "*");
	t.asserteq(r.status, 201, "tz1 create");
	qparam := "<?xml version=\"1.0\"?><C:calendar-query xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\"><D:prop><D:getetag/><C:calendar-data/></D:prop><C:filter><C:comp-filter name=\"VCALENDAR\"><C:comp-filter name=\"VEVENT\"><C:prop-filter name=\"DTSTART\"><C:param-filter name=\"TZID\"><C:text-match>America/New_York</C:text-match></C:param-filter></C:prop-filter></C:comp-filter></C:comp-filter></C:filter></C:calendar-query>";
	r = s.report("local", "/calendars/local/cal/", array of byte qparam);
	t.asserteq(r.status, 207, "param-filter status");
	t.assert(strstr(string r.body, "tz1.ics") >= 0, "param-filter includes tz1");
	t.assert(strstr(string r.body, "u2.ics") < 0, "param-filter excludes u2");

	# A recurrence set over the per-object cap is 403 with the named
	# precondition.
	bigev := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:big\r\n"+
		"DTSTAMP:20260101T000000Z\r\nDTSTART:20260101T090000Z\r\n"+
		"DTEND:20260101T100000Z\r\n"+
		"RRULE:FREQ=DAILY;BYHOUR=0,1,2,3,4,5,6,7,8,9,10,11;COUNT=20000\r\nSUMMARY:Big\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	r = s.put("local", "/calendars/local/cal/big.ics", array of byte bigev, "", "*");
	t.asserteq(r.status, 201, "big create");
	qlim := "<?xml version=\"1.0\"?><C:calendar-query xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\"><D:prop><D:getetag/></D:prop><C:filter><C:comp-filter name=\"VCALENDAR\"><C:comp-filter name=\"VEVENT\"><C:time-range start=\"20260101T000000Z\" end=\"20600101T000000Z\"/></C:comp-filter></C:comp-filter></C:filter></C:calendar-query>";
	r = s.report("local", "/calendars/local/cal/", array of byte qlim);
	t.asserteq(r.status, 403, "recurrence limit status");
	t.assert(strstr(string r.body, "number-of-matches-within-limits") >= 0, "recurrence limit body");

	qbad := "<?xml version=\"1.0\"?><C:calendar-query xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\"><D:prop><C:calendar-data/></D:prop><C:filter><C:comp-filter name=\"VCALENDAR\"><C:comp-filter name=\"VEVENT\"><C:time-range start=\"2026-01-01\" end=\"2026-01-02\"/></C:comp-filter></C:comp-filter></C:filter></C:calendar-query>";
	r = s.report("local", "/calendars/local/cal/", array of byte qbad);
	t.asserteq(r.status, 400, "bad time range");

	# PROPPATCH changes collection metadata and refuses protected props.
	pp := "<?xml version=\"1.0\"?><D:propertyupdate xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\" xmlns:A=\"http://apple.com/ns/ical/\"><D:set><D:prop><D:displayname>Renamed</D:displayname><C:calendar-description>Desc</C:calendar-description><A:calendar-color>#112233</A:calendar-color></D:prop></D:set></D:propertyupdate>";
	r = s.proppatch("local", "/calendars/local/cal/", array of byte pp);
	t.asserteq(r.status, 207, "proppatch status");
	r = s.propfind("local", "/calendars/local/cal/", 0, nil);
	t.assert(strstr(string r.body, "Renamed") >= 0, "proppatch displayname");
	t.assert(strstr(string r.body, "Desc") >= 0, "proppatch description");
	t.assert(strstr(string r.body, "#112233") >= 0, "proppatch color");
	ppbad := "<?xml version=\"1.0\"?><D:propertyupdate xmlns:D=\"DAV:\"><D:set><D:prop><D:getetag>x</D:getetag></D:prop></D:set></D:propertyupdate>";
	r = s.proppatch("local", "/calendars/local/cal/", array of byte ppbad);
	t.asserteq(r.status, 403, "proppatch protected");
	t.assert(strstr(string r.body, "cannot-modify-protected-property") >= 0, "proppatch protected tag");
	pprm := "<?xml version=\"1.0\"?><D:propertyupdate xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\" xmlns:A=\"http://apple.com/ns/ical/\"><D:set><D:prop><D:displayname>Kept</D:displayname></D:prop></D:set><D:remove><D:prop><A:calendar-color/></D:prop></D:remove></D:propertyupdate>";
	r = s.proppatch("local", "/calendars/local/cal/", array of byte pprm);
	t.asserteq(r.status, 207, "proppatch set+remove status");
	r = s.propfind("local", "/calendars/local/cal/", 0, nil);
	t.assert(strstr(string r.body, "Kept") >= 0, "proppatch set survives remove");
	t.assert(strstr(string r.body, "#112233") < 0, "proppatch remove color");

	# sync-collection: initial token, then delta add and delete.
	req := "<?xml version=\"1.0\"?><D:sync-collection xmlns:D=\"DAV:\"><D:sync-token/><D:sync-level>1</D:sync-level><D:prop><D:getetag/></D:prop></D:sync-collection>";
	r = s.report("local", "/calendars/local/cal/", array of byte req);
	t.asserteq(r.status, 207, "sync initial");
	tok1 := syntok(r.body);
	t.assert(tok1 != nil && tok1 != "", "sync token");
	t.assert(strstr(string r.body, "u2.ics") >= 0, "sync initial u2");

	u3url := "/calendars/local/cal/u3.ics";
	r = s.put("local", u3url, event("u3", "Delta"), "", "*");
	t.asserteq(r.status, 201, "u3 create");
	etagU3 := calsrv->hdr(r, "ETag");
	req = "<?xml version=\"1.0\"?><D:sync-collection xmlns:D=\"DAV:\"><D:sync-token>" + tok1 + "</D:sync-token><D:sync-level>1</D:sync-level><D:prop><D:getetag/></D:prop></D:sync-collection>";
	r = s.report("local", "/calendars/local/cal/", array of byte req);
	t.asserteq(r.status, 207, "sync delta add");
	tok2 := syntok(r.body);
	t.assert(tok2 != nil && tok2 != tok1, "sync token advances");
	t.assert(strstr(string r.body, "u3.ics") >= 0, "sync delta u3");

	r = s.delete("local", u3url, etagU3);
	t.asserteq(r.status, 204, "sync u3 delete");
	req = "<?xml version=\"1.0\"?><D:sync-collection xmlns:D=\"DAV:\"><D:sync-token>" + tok2 + "</D:sync-token><D:sync-level>1</D:sync-level><D:prop><D:getetag/></D:prop></D:sync-collection>";
	r = s.report("local", "/calendars/local/cal/", array of byte req);
	t.asserteq(r.status, 207, "sync delta delete");
	t.assert(strstr(string r.body, "u3.ics") >= 0, "sync delta lists u3");
	t.assert(strstr(string r.body, "404") >= 0, "sync delta marks delete");

	# Invalid and too-old sync tokens return valid-sync-token.
	req = "<?xml version=\"1.0\"?><D:sync-collection xmlns:D=\"DAV:\"><D:sync-token/><D:sync-level>1</D:sync-level><D:prop><D:getetag/></D:prop></D:sync-collection>";
	r = s.report("local", "/calendars/local/cal/", array of byte req);
	tokNow := syntok(r.body);
	r = s.report("local", "/calendars/local/cal/", array of byte "<?xml version=\"1.0\"?><D:sync-collection xmlns:D=\"DAV:\"><D:sync-token>bad</D:sync-token><D:sync-level>1</D:sync-level></D:sync-collection>");
	t.asserteq(r.status, 403, "bad sync token status");
	t.assert(strstr(string r.body, "valid-sync-token") >= 0, "bad sync token body");
	r = s.report("local", "/calendars/local/cal/", array of byte "<?xml version=\"1.0\"?><D:sync-collection xmlns:D=\"DAV:\"><D:sync-token>other/1</D:sync-token><D:sync-level>1</D:sync-level></D:sync-collection>");
	t.asserteq(r.status, 403, "wrong collection token status");
	t.assert(strstr(string r.body, "valid-sync-token") >= 0, "wrong collection token body");
	stinit: ref Store;
	cinit: string;
	(stinit, cinit) = caldev->initstore(root);
	t.assert(cinit == nil, "initstore for compact: " + cinit);
	r = s.put("local", "/calendars/local/cal/z1.ics", event("z1", "Compact"), "", "*");
	t.asserteq(r.status, 201, "token-age object");
	t.assert(caldev->compact(s.store) == nil, "compact");
	req = "<?xml version=\"1.0\"?><D:sync-collection xmlns:D=\"DAV:\"><D:sync-token>" + tokNow + "</D:sync-token><D:sync-level>1</D:sync-level></D:sync-collection>";
	r = s.report("local", "/calendars/local/cal/", array of byte req);
	t.asserteq(r.status, 403, "old token status");
	t.assert(strstr(string r.body, "valid-sync-token") >= 0, "old token body");

	# PROPFIND modes: named props, allprop, propname, unknown -> 404.
	coll := "/calendars/local/cal/";
	pf := "<?xml version=\"1.0\"?><D:propfind xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\" xmlns:CS=\"http://calendarserver.org/ns/\"><D:prop><D:resourcetype/><D:displayname/><CS:getctag/><D:sync-token/><D:getetag/><D:bogus/></D:prop></D:propfind>";
	r = s.propfind("local", coll, 0, array of byte pf);
	t.asserteq(r.status, 207, "named propfind status");
	t.assert(strstr(string r.body, "getctag") >= 0, "named getctag");
	t.assert(strstr(string r.body, "sync-token") >= 0, "named sync-token");
	t.assert(strstr(string r.body, "bogus") >= 0, "named unknown echoed");
	t.assert(strstr(string r.body, "getetag") >= 0, "named unknown getetag echoed");
	t.asserteq(countsub(string r.body, "404 Not Found"), 1, "named one 404 group");
	t.asserteq(countsub(string r.body, "200 OK"), 1, "named one 200 group");

	r = s.propfind("local", coll, 1, array of byte
		"<?xml version=\"1.0\"?><D:propfind xmlns:D=\"DAV:\"><D:prop><D:getetag/><D:bogus/></D:prop></D:propfind>");
	t.asserteq(r.status, 207, "object named status");
	t.assert(strstr(string r.body, "u2.ics") >= 0, "object named lists u2");
	t.assert(etagU2 != nil && strstr(string r.body, etagU2) >= 0, "object named etag");
	# propfind is collection-scoped; an object path is not a collection.
	r = s.propfind("local", "/calendars/local/cal/u2.ics", 0, nil);
	t.asserteq(r.status, 404, "object propfind 404");

	r = s.propfind("local", coll, 0, array of byte
		"<?xml version=\"1.0\"?><D:propfind xmlns:D=\"DAV:\"><D:allprop/></D:propfind>");
	t.asserteq(r.status, 207, "allprop status");
	t.assert(strstr(string r.body, "supported-calendar-component-set") >= 0, "allprop comps");
	t.assert(strstr(string r.body, "getctag") >= 0, "allprop ctag");
	t.assert(strstr(string r.body, "getetag") < 0, "allprop collection no getetag");

	r = s.propfind("local", coll, 0, array of byte
		"<?xml version=\"1.0\"?><D:propfind xmlns:D=\"DAV:\"><D:propname/></D:propfind>");
	t.asserteq(r.status, 207, "propname status");
	t.assert(strstr(string r.body, "<D:displayname/>") >= 0, "propname displayname");
	t.assert(strstr(string r.body, "<CS:getctag/>") >= 0, "propname ctag");
	t.assert(strstr(string r.body, "Kept") < 0, "propname omits values");
	t.assert(countsub(string r.body, "404 Not Found") == 0, "propname no 404");

	r = s.propfind("local", coll, -1, nil);
	t.asserteq(r.status, 403, "depth infinity 403");

	# Every protected property is refused atomically.
	prot := array[] of {"resourcetype", "getetag", "getctag", "sync-token",
		"supported-calendar-component-set", "getcontentlength",
		"getcontenttype", "getlastmodified"};
	for(i := 0; i < len prot; i++){
		p := "<?xml version=\"1.0\"?><D:propertyupdate xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\" xmlns:A=\"http://apple.com/ns/ical/\"><D:set><D:prop><D:displayname>Must not stick</D:displayname><D:" + prot[i] + ">x</D:" + prot[i] + "></D:prop></D:set></D:propertyupdate>";
		r = s.proppatch("local", coll, array of byte p);
		t.asserteq(r.status, 403, "protected " + prot[i]);
		t.assert(strstr(string r.body, "cannot-modify-protected-property") >= 0,
			"protected tag " + prot[i]);
	}
	r = s.propfind("local", coll, 0, nil);
	t.assert(strstr(string r.body, "Must not stick") < 0, "protected patch atomic");

	# Settable metadata, including timezone and order.
	ppset := "<?xml version=\"1.0\"?><D:propertyupdate xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\" xmlns:A=\"http://apple.com/ns/ical/\"><D:set><D:prop><D:displayname>Proto</D:displayname><C:calendar-description>Proto desc</C:calendar-description><A:calendar-color>#abcdef</A:calendar-color><A:calendar-order>7</A:calendar-order><C:calendar-timezone>TZ-BEGIN</C:calendar-timezone></D:prop></D:set></D:propertyupdate>";
	r = s.proppatch("local", coll, array of byte ppset);
	t.asserteq(r.status, 207, "settable proppatch status");
	t.assert(strstr(string r.body, "calendar-timezone") >= 0, "proppatch names timezone");
	r = s.propfind("local", coll, 0, array of byte
		"<?xml version=\"1.0\"?><D:propfind xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\" xmlns:A=\"http://apple.com/ns/ical/\"><D:prop><D:displayname/><C:calendar-description/><A:calendar-color/><A:calendar-order/><C:calendar-timezone/></D:prop></D:propfind>");
	t.assert(strstr(string r.body, "Proto</D:displayname>") >= 0, "proppatch displayname value");
	t.assert(strstr(string r.body, "Proto desc") >= 0, "proppatch description value");
	t.assert(strstr(string r.body, "#abcdef") >= 0, "proppatch color value");
	t.assert(strstr(string r.body, "<A:calendar-order>7</A:calendar-order>") >= 0, "proppatch order value");
	t.assert(strstr(string r.body, "TZ-BEGIN") >= 0, "proppatch timezone value");

	# ctag moves for create, replace, delete, MKCALENDAR and metadata,
	# and only when this collection changed.
	ct0 := "<none>";
	r = s.propfind("local", coll, 0, array of byte
		"<?xml version=\"1.0\"?><D:propfind xmlns:D=\"DAV:\" xmlns:CS=\"http://calendarserver.org/ns/\"><D:prop><CS:getctag/></D:prop></D:propfind>");
	ct0 = ctagof(string r.body);
	t.assert(ct0 != "<none>", "ctag present");
	cturl := "/calendars/local/cal/ct.ics";
	r = s.put("local", cturl, event("ct", "Ctag"), "", "*");
	t.asserteq(r.status, 201, "ctag create");
	ct1url := "/calendars/local/cal/ct2.ics";
	r = s.put("local", ct1url, event("ct2", "Ctag2"), "", "*");
	ct1 := ctagafter(s, coll, "ctag create");
	t.assert(ct1 != ct0, "ctag moves on create");
	r = s.put("local", ct1url, event("ct2", "Ctag2 v2"), "*", "");
	ct2 := ctagafter(s, coll, "ctag replace");
	t.assert(ct2 != ct1, "ctag moves on replace");
	ctet := calsrv->hdr(r, "ETag");
	r = s.delete("local", ct1url, ctet);
	t.asserteq(r.status, 204, "ctag delete");
	ct3 := ctagafter(s, coll, "ctag delete");
	t.assert(ct3 != ct2, "ctag moves on delete");

	# A different collection does not move this ctag.
	iso := "/calendars/local/iso/";
	r = s.mkcalendar("local", iso, nil);
	t.asserteq(r.status, 201, "ctag mkcalendar");
	ctIso := ctagafter(s, iso, "ctag mkcalendar");
	t.assert(ctIso != "" && ctIso != "<none>", "new collection ctag");
	ct4 := ctagafter(s, coll, "ctag isolation");
	t.assert(ct4 == ct3, "ctag ignores other collection");

	r = s.proppatch("local", coll, array of byte
		"<?xml version=\"1.0\"?><D:propertyupdate xmlns:D=\"DAV:\"><D:set><D:prop><D:displayname>Meta move</D:displayname></D:prop></D:set></D:propertyupdate>");
	t.asserteq(r.status, 207, "ctag metadata patch");
	ct5 := ctagafter(s, coll, "ctag metadata");
	t.assert(ct5 != ct4, "ctag moves on metadata");

	# sync-level must be 1.
	for(i = 0; i < 2; i++){
		lv := "infinite";
		if(i == 1)
			lv = "0";
		r = s.report("local", coll, array of byte
			("<?xml version=\"1.0\"?><D:sync-collection xmlns:D=\"DAV:\"><D:sync-token/><D:sync-level>" + lv + "</D:sync-level><D:prop><D:getetag/></D:prop></D:sync-collection>"));
		t.asserteq(r.status, 403, "sync-level " + lv + " 403");
		t.assert(strstr(string r.body, "valid-sync-level") >= 0,
			"sync-level " + lv + " body");
	}

	# PUT body boundary: exactly 10 MiB is accepted, one byte more 413.
	bg := bigevent("bigobj", 10*1024*1024);
	r = s.put("local", "/calendars/local/cal/bigobj.ics", bg, "", "*");
	t.asserteq(r.status, 201, "10 MiB object accepted");
	r = s.delete("local", "/calendars/local/cal/bigobj.ics", calsrv->hdr(r, "ETag"));
	t.asserteq(r.status, 204, "big object deleted");
	bg = bigevent("bigobj", 10*1024*1024 + 1);
	r = s.put("local", "/calendars/local/cal/bigobj.ics", bg, "", "*");
	t.asserteq(r.status, 413, "10 MiB + 1 object 413");

	# DELETE of a collection removes it.
	r = s.delete("local", fresh, "");
	t.asserteq(r.status, 204, "collection delete");
	r = s.propfind("local", fresh, 0, nil);
	t.asserteq(r.status, 404, "deleted collection propfind");

	finish(t);
}

syntok(body: array of byte): string
{
	s := string body;
	i := strstr(s, "sync-token>");
	if(i < 0)
		return "";
	i += len "sync-token>";
	j := strstr(s[i:], "</");
	if(j < 0)
		return "";
	return s[i:i+j];
}

strstr(s, sub: string): int
{
	for(i := 0; i+len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return i;
	return -1;
}

countsub(s, sub: string): int
{
	n := 0;
	for(i := 0; i+len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			n++;
	return n;
}

ctagof(body: string): string
{
	i := strstr(body, "getctag>");
	if(i < 0)
		return "<none>";
	i += len "getctag>";
	j := strstr(body[i:], "<");
	if(j < 0)
		return "<none>";
	return body[i:i+j];
}

ctagafter(s: ref Server, coll, why: string): string
{
	r := s.propfind("local", coll, 0, nil);
	why = why;
	return ctagof(string r.body);
}

bigevent(uid: string, n: int): array of byte
{
	head := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//limbo-caldav//EN\r\n" +
		"BEGIN:VEVENT\r\nUID:" + uid + "\r\nSUMMARY:";
	tail := "\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
	a := array[n] of byte;
	for(i := 0; i < n; i++)
		a[i] = byte 'A';
	a[0:] = array of byte head;
	a[n-len tail:] = array of byte tail;
	return a;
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
