implement FrontTest;

# End-to-end HTTP front end over an in-process pipe pair: Basic auth,
# store/acl binding, calsrv methods.  No socket.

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

FrontTest: module {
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

verify(user, pass: string): int
{
	return pass == "secret" && (user == "ann" || user == "bob");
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
	buf := array[8192] of byte;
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

revl(l: list of string): list of string
{
	r: list of string;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

roundtripn(reqs: list of string): list of string
{
	c2s := array[2] of ref Sys->FD;
	s2c := array[2] of ref Sys->FD;
	if(sys->pipe(c2s) < 0 || sys->pipe(s2c) < 0)
		return nil;
	done := chan of string;
	spawn runfront(c2s[0], s2c[1], done);
	outs: list of string;
	for(; reqs != nil; reqs = tl reqs){
		q := hd reqs;
		sys->write(c2s[1], array of byte q, len q);
		outs = readresp(s2c[0]) :: outs;
	}
	c2s[1] = nil;
	<-done;
	return revl(outs);
}

etagof(resp: string): string
{
	i := strstr(resp, "ETag: ");
	if(i < 0)
		return "";
	i += len "ETag: ";
	j := i;
	while(j < len resp && resp[j] != '\r' && resp[j] != '\n')
		j++;
	return resp[i:j];
}

countsub(s, sub: string): int
{
	n := 0;
	for(i := 0; i+len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			n++;
	return n;
}

strstr(s, sub: string): int
{
	for(i := 0; i+len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return i;
	return -1;
}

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

	root := "/tmp/front-" + epoch();
	sys->create(root, Sys->OREAD, 8r777|Sys->DMDIR);
	st: ref Store;
	serr: string;
	(st, serr) = caldev->initstore(root);
	if(st == nil)
		raise "fail:store:" + serr;
	se: ref Entry;
	(se, serr) = caldev->write(st, "cal", "a", event("a", "Seed"));
	if(serr != nil)
		raise "fail:seed:" + serr;
	# Disjoint collections for the home-listing tests.
	if(caldev->setmeta(st, "acal",
		ref Meta("Ann only", "", "", "", "", nil)) != nil)
		raise "fail:acal";
	if(caldev->setmeta(st, "bcal",
		ref Meta("Bob only", "", "", "", "", nil)) != nil)
		raise "fail:bcal";
	afd := sys->create(root + "/acl", Sys->OWRITE, 8r600);
	if(afd != nil){
		sys->fprint(afd, "ann cal rw\nann acal rw\nbob bcal rw\nbob cal r\n");
		afd = nil;
	}
	a: ref Acl;
	(a, serr) = calsrv->loadacl(root);
	srv: ref Server;
	(srv, serr) = calsrv->open(root, "http://127.0.0.1:5232");
	if(srv == nil)
		raise "fail:open:" + serr;
	gfront = calsrv->front(srv, a, verify);

	t := testing->newT("http front end");
	ann := "Authorization: Basic YW5uOnNlY3JldA==\r\n";
	bob := "Authorization: Basic Ym9iOnNlY3JldA==\r\n";

	resp := roundtrip("GET /calendars/ann/cal/a.ics HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n");
	t.assert(strstr(resp, "HTTP/1.1 401 Unauthorized\r\n") == 0, "no auth 401");
	t.assert(strstr(resp, "WWW-Authenticate: Basic realm=\"limbo-caldav\"") > 0, "basic challenge");
	resp = roundtrip("GET /calendars/ann/cal/a.ics HTTP/1.1\r\nHost: x\r\nAuthorization: Basic d3Jvbmc=\r\nConnection: close\r\n\r\n");
	t.assert(strstr(resp, "HTTP/1.1 401 Unauthorized\r\n") == 0, "bad password 401");

	resp = roundtrip("GET /.well-known/caldav HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n");
	t.assert(strstr(resp, "HTTP/1.1 302 Found\r\n") == 0, "well-known redirect");
	t.assert(strstr(resp, "Location: /\r\n") > 0, "well-known location");

	resp = roundtrip("PROPFIND / HTTP/1.1\r\nHost: x\r\n" + ann +
		"Depth: 0\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
	t.assert(strstr(resp, "HTTP/1.1 207 Multi-Status\r\n") == 0, "principal propfind");
	t.assert(strstr(resp, "/principals/ann/") > 0, "principal href");
	t.assert(strstr(resp, "current-user-principal") > 0, "principal property");

	resp = roundtrip("PROPFIND /principals/ann/ HTTP/1.1\r\nHost: x\r\n" + ann +
		"Depth: 0\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
	t.assert(strstr(resp, "HTTP/1.1 207 Multi-Status\r\n") == 0, "home propfind");
	t.assert(strstr(resp, "/calendars/ann/") > 0, "home href");
	t.assert(strstr(resp, "calendar-home-set") > 0, "home property");

	resp = roundtrip("PROPFIND /principals/bob/ HTTP/1.1\r\nHost: x\r\n" + ann +
		"Depth: 0\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
	t.assert(strstr(resp, "HTTP/1.1 404 Not Found\r\n") == 0, "other principal 404");

	resp = roundtrip("PROPFIND / HTTP/1.1\r\nHost: x\r\nDepth: 0\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
	t.assert(strstr(resp, "HTTP/1.1 401 Unauthorized\r\n") == 0, "principal needs auth");

	# Calendar home: Depth 0 is the home set; Depth 1 lists only the
	# collections this user may read.
	homeq := "<?xml version=\"1.0\"?><D:propfind xmlns:D=\"DAV:\" xmlns:CS=\"http://calendarserver.org/ns/\"><D:prop><D:resourcetype/><D:displayname/><CS:getctag/><D:bogus/></D:prop></D:propfind>";
	resp = roundtrip("PROPFIND /calendars/ann/ HTTP/1.1\r\nHost: x\r\n" + ann +
		"Depth: 0\r\nContent-Type: application/xml\r\nContent-Length: " +
		string len homeq + "\r\nConnection: close\r\n\r\n" + homeq);
	t.assert(strstr(resp, "HTTP/1.1 207 Multi-Status\r\n") == 0, "home depth0 207");
	t.assert(strstr(resp, "<D:href>/calendars/ann/</D:href>") > 0, "home depth0 href");
	t.assert(strstr(resp, "Ann only") < 0, "home depth0 has no collections");
	t.assert(countsub(resp, "<D:response>") == 1, "home depth0 one response");

	resp = roundtrip("PROPFIND /calendars/ann/ HTTP/1.1\r\nHost: x\r\n" + ann +
		"Depth: 1\r\nContent-Type: application/xml\r\nContent-Length: " +
		string len homeq + "\r\nConnection: close\r\n\r\n" + homeq);
	t.assert(strstr(resp, "HTTP/1.1 207 Multi-Status\r\n") == 0, "home depth1 207");
	t.assert(strstr(resp, "/calendars/ann/acal/") > 0, "ann sees acal");
	t.assert(strstr(resp, "/calendars/ann/cal/") > 0, "ann sees shared cal");
	t.assert(strstr(resp, "Ann only") > 0, "ann acal displayname");
	t.assert(strstr(resp, "getctag") > 0, "home listing ctag");
	t.assert(strstr(resp, "bcal") < 0, "ann does not see bcal");
	t.assert(strstr(resp, "bogus") > 0, "home unknown prop echoed");
	t.assert(strstr(resp, "404 Not Found") > 0, "home unknown prop 404");

	resp = roundtrip("PROPFIND /calendars/bob/ HTTP/1.1\r\nHost: x\r\n" + bob +
		"Depth: 1\r\nContent-Type: application/xml\r\nContent-Length: " +
		string len homeq + "\r\nConnection: close\r\n\r\n" + homeq);
	t.assert(strstr(resp, "/calendars/bob/bcal/") > 0, "bob sees bcal");
	t.assert(strstr(resp, "/calendars/bob/cal/") > 0, "bob sees shared cal");
	t.assert(strstr(resp, "Bob only") > 0, "bob bcal displayname");
	t.assert(strstr(resp, "acal") < 0, "bob does not see acal");

	resp = roundtrip("PROPFIND /calendars/bob/ HTTP/1.1\r\nHost: x\r\n" + ann +
		"Depth: 0\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
	t.assert(strstr(resp, "HTTP/1.1 404 Not Found\r\n") == 0, "other home 404");

	resp = roundtrip("PROPFIND /calendars/ann/ HTTP/1.1\r\nHost: x\r\n" + ann +
		"Depth: infinity\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
	t.assert(strstr(resp, "HTTP/1.1 403 Forbidden\r\n") == 0, "home infinity 403");

	body := string event("b", "Made");
	put := "PUT /calendars/ann/cal/b.ics HTTP/1.1\r\nHost: x\r\n" + ann +
		"Content-Type: text/calendar; charset=utf-8\r\n" +
		"If-None-Match: *\r\nContent-Length: " + string len body +
		"\r\nConnection: close\r\n\r\n" + body;
	resp = roundtrip(put);
	t.assert(strstr(resp, "HTTP/1.1 201 Created\r\n") == 0, "put 201");
	etag := etagof(resp);
	t.assert(etag != nil && etag != "", "put etag");

	# PUT media type: calendar accepted, everything else 415.
	cbody := string event("c", "Media");
	resp = roundtrip("PUT /calendars/ann/cal/c.ics HTTP/1.1\r\nHost: x\r\n" + ann +
		"Content-Type: application/json\r\nContent-Length: " + string len cbody +
		"\r\nConnection: close\r\n\r\n" + cbody);
	t.assert(strstr(resp, "HTTP/1.1 415 Unsupported Media Type\r\n") == 0, "wrong media type 415");
	resp = roundtrip("PUT /calendars/ann/cal/c.ics HTTP/1.1\r\nHost: x\r\n" + ann +
		"Content-Length: " + string len cbody +
		"\r\nConnection: close\r\n\r\n" + cbody);
	t.assert(strstr(resp, "HTTP/1.1 415 Unsupported Media Type\r\n") == 0, "missing media type 415");
	resp = roundtrip("PUT /calendars/ann/cal/c.ics HTTP/1.1\r\nHost: x\r\n" + ann +
		"Content-Type: text/calendarish\r\nContent-Length: " + string len cbody +
		"\r\nConnection: close\r\n\r\n" + cbody);
	t.assert(strstr(resp, "HTTP/1.1 415 Unsupported Media Type\r\n") == 0, "bad media type suffix 415");
	resp = roundtrip("PUT /calendars/ann/cal/c.ics HTTP/1.1\r\nHost: x\r\n" + ann +
		"Content-Type: text/calendar; charset=utf-8\r\nContent-Length: " + string len cbody +
		"\r\nConnection: close\r\n\r\n" + cbody);
	t.assert(strstr(resp, "HTTP/1.1 201 Created\r\n") == 0, "calendar media type 201");

	resp = roundtrip("GET /calendars/ann/cal/b.ics HTTP/1.1\r\nHost: x\r\n" + ann + "Connection: close\r\n\r\n");
	t.assert(strstr(resp, "HTTP/1.1 200 OK\r\n") == 0, "get 200");
	t.assert(strstr(resp, "UID:b") > 0, "get body");

	resp = roundtrip("PROPFIND /calendars/ann/cal/ HTTP/1.1\r\nHost: x\r\n" + ann +
		"Depth: 1\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
	t.assert(strstr(resp, "HTTP/1.1 207 Multi-Status\r\n") == 0, "propfind 207");
	t.assert(strstr(resp, "getetag") > 0 && strstr(resp, "b.ics") > 0, "propfind listing");
	t.assert(strstr(resp, "<D:href>/calendars/ann/cal/") > 0, "propfind user href");
	t.assert(strstr(resp, "/calendars/local/") < 0, "propfind no local href");

	rep := "<C:calendar-query xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\"><D:prop><D:getetag/><C:calendar-data/></D:prop><C:filter><C:comp-filter name=\"VCALENDAR\"><C:comp-filter name=\"VEVENT\"/></C:comp-filter></C:filter></C:calendar-query>";
	resp = roundtrip("REPORT /calendars/ann/cal/ HTTP/1.1\r\nHost: x\r\n" + ann +
		"Content-Type: application/xml\r\nContent-Length: " + string len rep +
		"\r\nConnection: close\r\n\r\n" + rep);
	t.assert(strstr(resp, "HTTP/1.1 207 Multi-Status\r\n") == 0, "report 207");
	t.assert(strstr(resp, "UID:b") > 0, "report data");
	t.assert(strstr(resp, "<D:href>/calendars/ann/cal/") > 0, "report user href");
	t.assert(strstr(resp, "/calendars/local/") < 0, "report no local href");

	resp = roundtrip("PUT /calendars/bob/cal/c.ics HTTP/1.1\r\nHost: x\r\n" + bob +
		"Content-Type: text/calendar\r\nContent-Length: " + string len body +
		"\r\nConnection: close\r\n\r\n" + body);
	t.assert(strstr(resp, "HTTP/1.1 403 Forbidden\r\n") == 0, "read-only put 403");
	resp = roundtrip("GET /calendars/bob/cal/b.ics HTTP/1.1\r\nHost: x\r\n" + bob + "Connection: close\r\n\r\n");
	t.assert(strstr(resp, "HTTP/1.1 200 OK\r\n") == 0, "bob get 200");

	resp = roundtrip("GET /calendars/ann/other/a.ics HTTP/1.1\r\nHost: x\r\n" + ann + "Connection: close\r\n\r\n");
	t.assert(strstr(resp, "HTTP/1.1 403 Forbidden\r\n") == 0, "ungranted collection 403");

	resp = roundtrip("DELETE /calendars/ann/cal/b.ics HTTP/1.1\r\nHost: x\r\n" + ann +
		"If-Match: " + etag + "\r\nConnection: close\r\n\r\n");
	t.assert(strstr(resp, "HTTP/1.1 204 No Content\r\n") == 0, "delete 204");
	resp = roundtrip("GET /calendars/ann/cal/b.ics HTTP/1.1\r\nHost: x\r\n" + ann + "Connection: close\r\n\r\n");
	t.assert(strstr(resp, "HTTP/1.1 404 Not Found\r\n") == 0, "deleted get 404");

	# one connection keeps its first user for its lifetime
	q1 := "GET /calendars/ann/cal/a.ics HTTP/1.1\r\nHost: x\r\n" + ann + "\r\n";
	q2 := "GET /calendars/ann/cal/a.ics HTTP/1.1\r\nHost: x\r\n\r\n";
	q3 := "GET /calendars/ann/cal/a.ics HTTP/1.1\r\nHost: x\r\n" + bob + "\r\n";
	q4 := "GET /calendars/ann/cal/a.ics HTTP/1.1\r\nHost: x\r\n\r\n";
	pres := roundtripn(q1 :: q2 :: q3 :: q4 :: nil);
	t.assert(strstr(hd pres, "HTTP/1.1 200 OK\r\n") == 0, "session first 200");
	pres = tl pres;
	t.assert(strstr(hd pres, "HTTP/1.1 200 OK\r\n") == 0, "session no header 200");
	t.assert(strstr(hd pres, "UID:a") > 0, "session body");
	pres = tl pres;
	t.assert(strstr(hd pres, "HTTP/1.1 401 Unauthorized\r\n") == 0, "session other user 401");
	pres = tl pres;
	t.assert(strstr(hd pres, "HTTP/1.1 200 OK\r\n") == 0, "session user unchanged");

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
	raise "fail:front tests failed";
}
