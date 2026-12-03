implement ClientquirkTest;

# Representative request shapes for the three target clients.  These are
# MODELLED from each client's documented behaviour, not captured traces:
# provenance is recorded per fixture below and in docs/DESIGN.md 13.5.
# They run through Calsrv.Front exactly as the product does.
#
# DAVx5: documented service discovery (PROPFIND /, principal, home),
#        calendar-home listing and sync-collection.
# Thunderbird: calendar-query with comp-filter/time-range, named
#        PROPFIND and conditional PUT.
# Apple: MKCALENDAR with component set, PROPPATCH color/order,
#        calendar-query C:expand, calendar-multiget with absolute hrefs,
#        sync-collection with sync-level 1.

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "caldev.m";
	caldev: Caldev;
	Store, Entry, Meta: import caldev;

include "calsrv.m";
	calsrv: Calsrv;
	Server, Front, Acl: import calsrv;

ClientquirkTest: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

httpd: Httpd;
gfront: ref Front;

event(uid, summary: string): array of byte
{
	return array of byte ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"+
		"PRODID:-//limbo-caldav//EN\r\nBEGIN:VEVENT\r\nUID:"+uid+"\r\n"+
		"DTSTAMP:20260101T000000Z\r\nDTSTART:20260115T090000Z\r\n"+
		"DTEND:20260115T100000Z\r\nSUMMARY:"+summary+"\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n");
}

recurring(): array of byte
{
	return array of byte ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"+
		"BEGIN:VEVENT\r\nUID:rec\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"RRULE:FREQ=DAILY;COUNT=3\r\nSUMMARY:Repeat\r\n"+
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

verify(user, pass: string): int
{
	return pass == "secret" && user == "ann";
}

servefront(r: ref Httpd->Request): ref Httpd->Response
{
	return gfront.serve(r);
}

runfront(rfd, wfd: ref Sys->FD, done: chan of string)
{
	done <-= httpd->serveconn(rfd, wfd, servefront, nil);
}

readresp(fd: ref Sys->FD): string
{
	buf := array[65536] of byte;
	n := 0;
	cl := -1;
	hdr := -1;
	for(;;){
		m := sys->read(fd, buf[n:], len buf - n);
		if(m <= 0)
			break;
		n += m;
		s := string buf[0:n];
		if(hdr < 0)
			hdr = strstr(s, "\r\n\r\n");
		if(hdr >= 0 && cl < 0){
			i := strstr(s, "Content-Length: ");
			if(i >= 0){
				j := i + len "Content-Length: ";
				cl = 0;
				while(j < len s && s[j] >= '0' && s[j] <= '9'){
					cl = cl*10 + int (s[j] - '0');
					j++;
				}
			}
		}
		if(hdr >= 0 && cl >= 0 && n >= hdr+4+cl)
			break;
	}
	return string buf[0:n];
}

roundtrip(req: string): string
{
	c2s := array[2] of ref Sys->FD;
	s2c := array[2] of ref Sys->FD;
	if(sys->pipe(c2s) < 0 || sys->pipe(s2c) < 0)
		return "";
	done := chan of string;
	spawn runfront(c2s[0], s2c[1], done);
	sys->write(c2s[1], array of byte req, len req);
	c2s[1] = nil;
	out := readresp(s2c[0]);
	<-done;
	return out;
}

auth: con "Authorization: Basic YW5uOnNlY3JldA==\r\n";

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	caldev = load Caldev Caldev->PATH;
	calsrv = load Calsrv Calsrv->PATH;
	httpd = load Httpd Httpd->PATH;
	if(testing == nil || caldev == nil || calsrv == nil || httpd == nil)
		raise "fail:load";
	testing->init();

	root := "/tmp/clientquirk-" + epoch();
	sys->create(root, Sys->OREAD, 8r777|Sys->DMDIR);
	st: ref Store;
	e: string;
	(st, e) = caldev->initstore(root);
	if(st == nil)
		raise "fail:store:" + e;
	se: ref Entry;
	(se, e) = caldev->write(st, "cal", "a", event("a", "Seed"));
	if(e != nil)
		raise "fail:seed:" + e;
	(se, e) = caldev->write(st, "cal", "rec", recurring());
	if(e != nil)
		raise "fail:rec:" + e;
	afd := sys->create(root + "/acl", Sys->OWRITE, 8r600);
	if(afd != nil){
		sys->fprint(afd, "ann cal rw\nann apple rw\n");
		afd = nil;
	}
	a: ref Acl;
	(a, e) = calsrv->loadacl(root);
	srv: ref Server;
	(srv, e) = calsrv->open(root, "http://127.0.0.1:5232");
	if(srv == nil)
		raise "fail:open:" + e;
	gfront = calsrv->front(srv, a, verify);

	t := testing->newT("client quirks");

	# DAVx5 discovery: PROPFIND / -> current-user-principal, then
	# principal -> calendar-home-set, then home Depth 1 -> collection.
	# Provenance: DAVx5 documents this three-step discovery sequence.
	disco := "<?xml version=\"1.0\"?>" +
		"<D:propfind xmlns:D=\"DAV:\"><D:prop>" +
		"<D:current-user-principal/><D:principal-URL/>" +
		"</D:prop></D:propfind>";
	resp := roundtrip("PROPFIND / HTTP/1.1\r\nHost: x\r\n" + auth +
		"Depth: 0\r\nContent-Type: application/xml\r\nContent-Length: " +
		string len disco + "\r\nConnection: close\r\n\r\n" + disco);
	t.assert(strstr(resp, "HTTP/1.1 207 Multi-Status\r\n") == 0, "davx5 root 207");
	t.assert(strstr(resp, "current-user-principal") > 0, "davx5 principal prop");

	prin := "<?xml version=\"1.0\"?>" +
		"<D:propfind xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\">" +
		"<D:prop><C:calendar-home-set/><C:calendar-user-address-set/>" +
		"<D:displayname/></D:prop></D:propfind>";
	resp = roundtrip("PROPFIND /principals/ann/ HTTP/1.1\r\nHost: x\r\n" + auth +
		"Depth: 0\r\nContent-Type: application/xml\r\nContent-Length: " +
		string len prin + "\r\nConnection: close\r\n\r\n" + prin);
	t.assert(strstr(resp, "calendar-home-set") > 0, "davx5 home set");

	home := "<?xml version=\"1.0\"?>" +
		"<D:propfind xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\"" +
		" xmlns:CS=\"http://calendarserver.org/ns/\"><D:prop>" +
		"<D:resourcetype/><D:displayname/>" +
		"<C:supported-calendar-component-set/><CS:getctag/>" +
		"</D:prop></D:propfind>";
	resp = roundtrip("PROPFIND /calendars/ann/ HTTP/1.1\r\nHost: x\r\n" + auth +
		"Depth: 1\r\nContent-Type: application/xml\r\nContent-Length: " +
		string len home + "\r\nConnection: close\r\n\r\n" + home);
	t.assert(strstr(resp, "/calendars/ann/cal/") > 0, "davx5 home lists cal");
	t.assert(strstr(resp, "getctag") > 0, "davx5 home ctag");

	# Thunderbird: named PROPFIND on the collection.  Provenance:
	# Thunderbird's calendar service reads these calendar properties
	# before it syncs.
	tbpf := "<?xml version=\"1.0\"?>" +
		"<D:propfind xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\"" +
		" xmlns:A=\"http://apple.com/ns/ical/\"" +
		" xmlns:CS=\"http://calendarserver.org/ns/\"><D:prop>" +
		"<D:resourcetype/><D:displayname/><C:calendar-description/>" +
		"<C:supported-calendar-component-set/><A:calendar-color/>" +
		"<A:calendar-order/><CS:getctag/><D:sync-token/>" +
		"</D:prop></D:propfind>";
	resp = roundtrip("PROPFIND /calendars/ann/cal/ HTTP/1.1\r\nHost: x\r\n" + auth +
		"Depth: 0\r\nContent-Type: application/xml\r\nContent-Length: " +
		string len tbpf + "\r\nConnection: close\r\n\r\n" + tbpf);
	t.assert(strstr(resp, "HTTP/1.1 207 Multi-Status\r\n") == 0, "thunderbird propfind 207");
	t.assert(strstr(resp, "supported-calendar-component-set") > 0,
		"thunderbird components");
	t.assert(strstr(resp, "getctag") > 0, "thunderbird ctag");

	# Apple: MKCALENDAR with component set and display properties.
	# Provenance: Apple Calendar creates calendars with
	# MKCALENDAR carrying supported components and display metadata.
	mk := "<?xml version=\"1.0\"?>" +
		"<C:mkcalendar xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\"" +
		" xmlns:A=\"http://apple.com/ns/ical/\"><D:set><D:prop>" +
		"<D:displayname>Apple</D:displayname>" +
		"<C:supported-calendar-component-set><C:comp name=\"VEVENT\"/>" +
		"<C:comp name=\"VTODO\"/></C:supported-calendar-component-set>" +
		"<A:calendar-color>#00AAFF</A:calendar-color>" +
		"<A:calendar-order>3</A:calendar-order>" +
		"</D:prop></D:set></C:mkcalendar>";
	resp = roundtrip("MKCALENDAR /calendars/ann/apple/ HTTP/1.1\r\nHost: x\r\n" + auth +
		"Content-Type: application/xml\r\nContent-Length: " +
		string len mk + "\r\nConnection: close\r\n\r\n" + mk);
	t.assert(strstr(resp, "HTTP/1.1 201 Created\r\n") == 0, "apple mkcalendar");
	resp = roundtrip("PROPFIND /calendars/ann/apple/ HTTP/1.1\r\nHost: x\r\n" + auth +
		"Depth: 0\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
	t.assert(strstr(resp, "Apple") > 0, "apple displayname");
	t.assert(strstr(resp, "#00AAFF") > 0, "apple color");
	t.assert(strstr(resp, "<A:calendar-order>3</A:calendar-order>") > 0,
		"apple order");

	# Apple: PROPPATCH color/order, then ctag moves.
	pp := "<?xml version=\"1.0\"?>" +
		"<D:propertyupdate xmlns:D=\"DAV:\" xmlns:A=\"http://apple.com/ns/ical/\">" +
		"<D:set><D:prop><A:calendar-color>#112233</A:calendar-color>" +
		"<A:calendar-order>9</A:calendar-order></D:prop></D:set>" +
		"</D:propertyupdate>";
	resp = roundtrip("PROPPATCH /calendars/ann/apple/ HTTP/1.1\r\nHost: x\r\n" + auth +
		"Content-Type: application/xml\r\nContent-Length: " +
		string len pp + "\r\nConnection: close\r\n\r\n" + pp);
	t.assert(strstr(resp, "HTTP/1.1 207 Multi-Status\r\n") == 0, "apple proppatch");
	t.assert(strstr(resp, "calendar-color") > 0, "apple proppatch color");

	# Thunderbird: calendar-query with a comp-filter and time range.
	# Provenance: Thunderbird's CalDAV provider uses calendar-query with
	# VCALENDAR/VEVENT and time-range for its agenda.
	q := "<?xml version=\"1.0\"?>" +
		"<C:calendar-query xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\">" +
		"<D:prop><D:getetag/><C:calendar-data/></D:prop>" +
		"<C:filter><C:comp-filter name=\"VCALENDAR\">" +
		"<C:comp-filter name=\"VEVENT\">" +
		"<C:time-range start=\"20260115T000000Z\" end=\"20260116T000000Z\"/>" +
		"</C:comp-filter></C:comp-filter></C:filter></C:calendar-query>";
	resp = roundtrip("REPORT /calendars/ann/cal/ HTTP/1.1\r\nHost: x\r\n" + auth +
		"Depth: 1\r\nContent-Type: application/xml\r\nContent-Length: " +
		string len q + "\r\nConnection: close\r\n\r\n" + q);
	t.assert(strstr(resp, "HTTP/1.1 207 Multi-Status\r\n") == 0, "thunderbird query 207");
	t.assert(strstr(resp, "UID:a") > 0, "thunderbird query event");
	t.assert(strstr(resp, "UID:rec") < 0, "thunderbird query range excludes rec");

	# Apple: C:expand recurrence.
	qx := "<?xml version=\"1.0\"?>" +
		"<C:calendar-query xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\">" +
		"<D:prop><D:getetag/><C:calendar-data/></D:prop>" +
		"<C:filter><C:comp-filter name=\"VCALENDAR\">" +
		"<C:comp-filter name=\"VEVENT\">" +
		"<C:time-range start=\"20260101T000000Z\" end=\"20260104T000000Z\"/>" +
		"</C:comp-filter></C:comp-filter></C:filter>" +
		"<C:expand start=\"20260101T000000Z\" end=\"20260104T000000Z\"/>" +
		"</C:calendar-query>";
	resp = roundtrip("REPORT /calendars/ann/cal/ HTTP/1.1\r\nHost: x\r\n" + auth +
		"Depth: 1\r\nContent-Type: application/xml\r\nContent-Length: " +
		string len qx + "\r\nConnection: close\r\n\r\n" + qx);
	t.assert(strstr(resp, "HTTP/1.1 207 Multi-Status\r\n") == 0, "apple expand 207");
	t.asserteq(countsub(resp, "RECURRENCE-ID"), 3, "apple expand three instances");

	# Apple: calendar-multiget with an absolute href.  Provenance:
	# Apple sends full URLs in multiget bodies on some clients.
	mg := "<?xml version=\"1.0\"?>" +
		"<C:calendar-multiget xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\">" +
		"<D:prop><D:getetag/><C:calendar-data/></D:prop>" +
		"<D:href>http://127.0.0.1:5232/calendars/ann/cal/rec.ics</D:href>" +
		"</C:calendar-multiget>";
	resp = roundtrip("REPORT /calendars/ann/cal/ HTTP/1.1\r\nHost: x\r\n" + auth +
		"Depth: 1\r\nContent-Type: application/xml\r\nContent-Length: " +
		string len mg + "\r\nConnection: close\r\n\r\n" + mg);
	t.assert(strstr(resp, "HTTP/1.1 207 Multi-Status\r\n") == 0, "apple multiget 207");
	t.assert(strstr(resp, "UID:rec") > 0, "apple multiget absolute href");
	t.asserteq(countsub(resp, "404 Not Found"), 0, "apple multiget no 404");

	# DAVx5: sync-collection initial, PUT, delta.  Provenance: DAVx5
	# uses sync-collection with sync-level 1 when the server advertises it.
	sy := "<?xml version=\"1.0\"?>" +
		"<D:sync-collection xmlns:D=\"DAV:\"><D:sync-token/>" +
		"<D:sync-level>1</D:sync-level><D:prop><D:getetag/></D:prop>" +
		"</D:sync-collection>";
	resp = roundtrip("REPORT /calendars/ann/cal/ HTTP/1.1\r\nHost: x\r\n" + auth +
		"Content-Type: application/xml\r\nContent-Length: " +
		string len sy + "\r\nConnection: close\r\n\r\n" + sy);
	t.assert(strstr(resp, "HTTP/1.1 207 Multi-Status\r\n") == 0, "davx5 sync 207");
	tok := syncTok(resp);
	t.assert(tok != "", "davx5 sync token");
	body := string event("d", "Delta");
	put := "PUT /calendars/ann/cal/d.ics HTTP/1.1\r\nHost: x\r\n" + auth +
		"Content-Type: text/calendar; charset=utf-8\r\nIf-None-Match: *\r\n" +
		"Content-Length: " + string len body + "\r\nConnection: close\r\n\r\n" + body;
	resp = roundtrip(put);
	t.assert(strstr(resp, "HTTP/1.1 201 Created\r\n") == 0, "davx5 put create");
	sy = "<?xml version=\"1.0\"?>" +
		"<D:sync-collection xmlns:D=\"DAV:\"><D:sync-token>" + tok +
		"</D:sync-token><D:sync-level>1</D:sync-level>" +
		"<D:prop><D:getetag/></D:prop></D:sync-collection>";
	resp = roundtrip("REPORT /calendars/ann/cal/ HTTP/1.1\r\nHost: x\r\n" + auth +
		"Content-Type: application/xml\r\nContent-Length: " +
		string len sy + "\r\nConnection: close\r\n\r\n" + sy);
	t.assert(strstr(resp, "d.ics") > 0, "davx5 sync delta");

	# Thunderbird: conditional PUT replace and stale 412.
	body = string event("d", "Delta v2");
	put = "PUT /calendars/ann/cal/d.ics HTTP/1.1\r\nHost: x\r\n" + auth +
		"Content-Type: text/calendar\r\nIf-Match: \"stale\"\r\n" +
		"Content-Length: " + string len body + "\r\nConnection: close\r\n\r\n" + body;
	resp = roundtrip(put);
	t.assert(strstr(resp, "HTTP/1.1 412 Precondition Failed\r\n") == 0,
		"thunderbird stale 412");

	# DAVx5: OPTIONS advertises class 1 and calendar-access.
	resp = roundtrip("OPTIONS /calendars/ann/cal/ HTTP/1.1\r\nHost: x\r\n" + auth +
		"Connection: close\r\n\r\n");
	t.assert(strstr(resp, "DAV: 1, calendar-access\r\n") > 0, "davx5 dav header");
	t.assert(strstr(resp, "PROPFIND") > 0, "davx5 allow propfind");

	finish(t);
}

syncTok(body: string): string
{
	i := strstr(body, "sync-token>");
	if(i < 0)
		return "";
	i += len "sync-token>";
	j := strstr(body[i:], "<");
	if(j < 0)
		return "";
	return body[i:i+j];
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
	raise "fail:client quirk tests failed";
}
