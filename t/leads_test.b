implement LeadsTest;

# The public leads endpoint: form validation, honeypot, timestamp,
# message cap and per-source rate limiting.  No SMTP here; slice 2.

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "caldev.m";
	caldev: Caldev;
	Store, Entry: import caldev;

include "calsrv.m";
	calsrv: Calsrv;
	Server, Front, Acl, Config: import calsrv;
	leads: Leads;

LeadsTest: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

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

urlenc(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		if((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
		   (c >= '0' && c <= '9') || c == '.' || c == '-' || c == '_')
			out += s[i:i+1];
		else if(c == ' ')
			out += "+";
		else {
			b := array[1] of byte;
			b[0] = byte c;
			out += "%" + hex2(int c);
		}
	}
	return out;
}

Hex: con "0123456789ABCDEF";

hex2(c: int): string
{
	return Hex[(c >> 4) & 15:][0:1] + Hex[c & 15:][0:1];
}

form(name, email, message, honey, ts: string): string
{
	return "name=" + urlenc(name) + "&email=" + urlenc(email) +
		"&message=" + urlenc(message) + "&website=" + urlenc(honey) +
		"&ts=" + urlenc(ts);
}

post(f: ref Front, body, ctype, remote: string): ref Httpd->Response
{
	h: list of ref Httpd->Header;
	h = ref Httpd->Header("Content-Type", ctype) :: nil;
	r := ref Httpd->Request("POST", "/leads", "HTTP/1.1", h,
		array of byte body, remote, nil);
	return f.serve(r);
}

bodyof(r: ref Httpd->Response): string
{
	if(r == nil || r.body == nil)
		return "";
	return string r.body;
}

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	caldev = load Caldev Caldev->PATH;
	leads = load Leads Leads->PATH;
	calsrv = load Calsrv Calsrv->PATH;
	if(testing == nil || caldev == nil || leads == nil ||
	   calsrv == nil)
		raise "fail:load";
	testing->init();

	root := "/tmp/leads-" + epoch();
	sys->create(root, Sys->OREAD, 8r777|Sys->DMDIR);
	st: ref Store;
	e: string;
	(st, e) = caldev->initstore(root);
	if(st == nil)
		raise "fail:store:" + e;

	cfgpath := root + "/leads.config";
	cfgtxt := "root " + root + "\n" +
		"collection leads\n" +
		"recipient scott@rentonsoftworks.com\n" +
		"from Resume Site <leads@rentonsoftworks.com>\n" +
		"smtp 127.0.0.1!2525\n" +
		"smtpuser lead@example\n" +
		"smtppassfile " + root + "/smtp.pass\n" +
		"smtpmode clear\n" +
		"interval 1\n" +
		"maxbody 64\n" +
		"ratewindow 600\n" +
		"ratemax 2\n";
	fd := sys->create(cfgpath, Sys->OWRITE, 8r600);
	sys->write(fd, array of byte cfgtxt, len cfgtxt);
	fd = nil;
	lc: ref Leads->Config;
	(lc, e) = leads->config(cfgpath);
	if(lc == nil)
		raise "fail:config:" + e;
	ccpath := root + "/calsrv.config";
	cctxt := "root " + root + "\nbase https://127.0.0.1\n" +
		"listen tcp!127.0.0.1!0\nauthsrv /mnt/authsrv\n" +
		"cert tls/cert.pem\nkey tls/key.pem\nalpn http/1.1\n" +
		"leads " + cfgpath + "\n";
	cfd := sys->create(ccpath, Sys->OWRITE, 8r600);
	sys->write(cfd, array of byte cctxt, len cctxt);
	cfd = nil;
	cc: ref Config;
	(cc, e) = calsrv->config(ccpath);
	if(cc == nil)
		raise "fail:calsrv config:" + e;
	if(cc.leads != cfgpath)
		raise "fail:calsrv leads path";

	a: ref Acl;
	(a, e) = calsrv->loadacl(root);
	srv: ref Server;
	(srv, e) = calsrv->open(root, "http://127.0.0.1:5232");
	if(srv == nil)
		raise "fail:open:" + e;
	f := calsrv->front(srv, a, verify);
	calsrv->setleads(f, lc);

	t := testing->newT("leads endpoint");
	now := leads->nowms();
	fresh := string (now - big 3000);

	# Valid submission creates one VTODO with the expected fields.
	r := post(f, form("Alice", "alice@example.com",
		"Hello Scott", "", fresh), "application/x-www-form-urlencoded",
		"10.0.0.1");
	t.asserteq(r.status, 201, "valid post 201: " + bodyof(r));
	caldev->reload(st);
	es: array of ref Entry;
	(es, e) = caldev->ls(st, "leads");
	t.asserteq(len es, 1, "one lead object");
	if(len es == 1){
		data: array of byte;
		(data, e) = caldev->read(st, "leads", es[0].uid);
		t.assert(e == nil, "read lead: " + e);
		s := string data;
		t.assert(strstr(s, "BEGIN:VTODO") >= 0, "lead is a VTODO");
		t.assert(strstr(s, "SUMMARY:Alice") >= 0, "lead summary");
		t.assert(strstr(s, "STATUS:NEEDS-ACTION") >= 0, "lead status");
		t.assert(strstr(s, "alice@example.com") >= 0, "lead email");
		t.assert(strstr(s, "Hello Scott") >= 0, "lead message");
		t.assert(strstr(s, "X-LIMBO-MAIL-STATE:pending") >= 0,
			"lead mail state");
	}

	# Bad email, missing field, bad timestamp and oversize are 400/413.
	r = post(f, form("Bob", "not-an-email", "hi", "", fresh),
		"application/x-www-form-urlencoded", "10.0.0.2");
	t.asserteq(r.status, 400, "bad email 400");
	r = post(f, "email=bob@example.com&message=hi&ts=" + fresh,
		"application/x-www-form-urlencoded", "10.0.0.3");
	t.asserteq(r.status, 400, "missing name 400");
	r = post(f, form("Bob", "bob@example.com", "hi", "", "0"),
		"application/x-www-form-urlencoded", "10.0.0.4");
	t.asserteq(r.status, 400, "missing timestamp 400");
	long := "";
	for(i := 0; i < 80; i++)
		long += "x";
	r = post(f, form("Bob", "bob@example.com", long, "", fresh),
		"application/x-www-form-urlencoded", "10.0.0.5");
	t.asserteq(r.status, 413, "oversize message 413");
	caldev->reload(st);
	(es, e) = caldev->ls(st, "leads");
	t.asserteq(len es, 1, "invalid posts stored nothing");

	# Honeypot is silently accepted and stores nothing.
	r = post(f, form("Bot", "bot@example.com", "spam", "http://bot",
		fresh), "application/x-www-form-urlencoded", "10.0.0.3");
	t.asserteq(r.status, 202, "honeypot 202");
	caldev->reload(st);
	(es, e) = caldev->ls(st, "leads");
	t.asserteq(len es, 1, "honeypot stored nothing");

	# Wrong media type and method.
	r = post(f, form("C", "c@example.com", "hi", "", fresh),
		"application/json", "10.0.0.4");
	t.asserteq(r.status, 415, "json 415");
	r = f.serve(ref Httpd->Request("GET", "/leads", "HTTP/1.1", nil, nil,
		"10.0.0.4", nil));
	t.asserteq(r.status, 405, "GET leads 405");

	# Per-source rate: two allowed, the third 429 and no object.
	caldev->reload(st);
	(es, e) = caldev->ls(st, "leads");
	before := len es;
	r = post(f, form("D", "d@example.com", "one", "", fresh),
		"application/x-www-form-urlencoded", "10.0.0.9");
	t.asserteq(r.status, 201, "rate first 201");
	r = post(f, form("D", "d@example.com", "two", "", fresh),
		"application/x-www-form-urlencoded", "10.0.0.9");
	t.asserteq(r.status, 201, "rate second 201");
	r = post(f, form("D", "d@example.com", "three", "", fresh),
		"application/x-www-form-urlencoded", "10.0.0.9");
	t.asserteq(r.status, 429, "rate third 429");
	caldev->reload(st);
	(es, e) = caldev->ls(st, "leads");
	t.asserteq(len es, before + 2, "rate limit stored only two");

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
	raise "fail:leads tests failed";
}
