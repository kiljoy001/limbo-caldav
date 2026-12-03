implement Leads;

# Contact leads for the resume site: a VTODO in a dedicated CalDAV
# collection, created by POST /leads and mailed by a local watcher.
# See DESIGN 16.

include "sys.m";
	sys: Sys;

include "caldev.m";
	caldev: Caldev;
	Store, Entry, Meta: import caldev;

	tz: Tz;
	Zone: import tz;

include "icalendar.m";
	ical: Icalendar;
	Cal, Comp, Prop: import ical;

include "keyring.m";

include "tls.m";

include "mailconn.m";
	mc: Mailconn;
	Link: import mc;

include "encoding.m";
	base64: Encoding;

include "smtp.m";
	smtp: Smtp;

include "leads.m";

ensure(): string
{
	if(sys == nil)
		sys = load Sys Sys->PATH;
	if(caldev == nil)
		caldev = load Caldev Caldev->PATH;
	if(tz == nil)
		tz = load Tz Tz->PATH;
	if(ical == nil)
		ical = load Icalendar Icalendar->PATH;
	if(sys == nil || caldev == nil || tz == nil || ical == nil)
		return "leads: missing module";
	return nil;
}

Defaultbody: con 8192;
Defaultwindow: con 600;
Defaultmax: con 5;

strstr(s, sub: string): int
{
	for(i := 0; i+len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return i;
	return -1;
}

trim(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' ||
			    s[i] == '\r' || s[i] == '\n'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' ||
			s[j-1] == '\r' || s[j-1] == '\n'))
		j--;
	return s[i:j];
}

atoi(s: string): int
{
	if(s == nil || s == "")
		return 0;
	v := 0;
	for(i := 0; i < len s; i++){
		if(s[i] < '0' || s[i] > '9')
			return 0;
		v = v*10 + int (s[i] - '0');
	}
	return v;
}

parsebig(s: string): (big, int)
{
	if(s == nil || s == "")
		return (big 0, 0);
	v := big 0;
	for(i := 0; i < len s; i++){
		if(s[i] < '0' || s[i] > '9')
			return (big 0, 0);
		v = v*big 10 + big (int s[i] - '0');
	}
	return (v, 1);
}

readwhole(path: string): (string, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("%r"));
	(ok, d) := sys->fstat(fd);
	if(ok < 0)
		return (nil, sys->sprint("%r"));
	buf := array[int d.length + 1] of byte;
	n := sys->read(fd, buf, len buf);
	if(n < 0)
		return (nil, sys->sprint("%r"));
	return (string buf[0:n], nil);
}

# /dev/time is microseconds in this emu.
nowus(): big
{
	fd := sys->open("/dev/time", Sys->OREAD);
	if(fd == nil)
		return big 0;
	buf := array[64] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return big 0;
	s := string buf[0:n];
	v := big 0;
	for(i := 0; i < len s; i++){
		if(s[i] < '0' || s[i] > '9')
			break;
		v = v*big 10 + big (int s[i] - '0');
	}
	return v;
}

nowms(): big
{
	return nowus() / big 1000;
}

pad2(v: int): string
{
	if(v < 10)
		return "0" + string v;
	return string v;
}

nowstamp(): string
{
	if(ensure() != nil)
		return "19700101T000000Z";
	c := (tz->utc().utc2local(nowms() / big 1000)).t0;
	return string c.y + pad2(c.mo) + pad2(c.d) + "T" +
		pad2(c.h) + pad2(c.mi) + pad2(c.s) + "Z";
}

config(path: string): (ref Config, string)
{
	if((e2 := ensure()) != nil)
		return (nil, e2);
	(data, e) := readwhole(path);
	if(e != nil)
		return (nil, "leads config: " + path + ": " + e);
	c := ref Config("", "leads", "", "Resume Site", "",
		"", "", "starttls", 30, Defaultbody, Defaultwindow, Defaultmax);
	(nl, lines) := sys->tokenize(data, "\n");
	nl = nl;
	for(; lines != nil; lines = tl lines){
		l := trim(hd lines);
		if(l == "" || l[0] == '#')
			continue;
		(nf, f) := sys->tokenize(l, " \t");
		if(nf < 2)
			return (nil, "leads config: no value: " + l);
		key := hd f;
		val := trim(l[len key:]);
		case key {
		"root" => c.root = val;
		"collection" => c.collection = val;
		"recipient" => c.recipient = val;
		"from" => c.from = val;
		"smtp" => c.smtp = val;
		"smtpuser" => c.smtpuser = val;
		"smtppassfile" => c.passfile = val;
		"smtpmode" => c.smtpmode = val;
		"interval" => c.interval = atoi(val);
		"maxbody" => c.maxbody = atoi(val);
		"ratewindow" => c.ratewindow = atoi(val);
		"ratemax" => c.ratemax = atoi(val);
		* => return (nil, "leads config: unknown " + key);
		}
	}
	if(c.root == "" || c.collection == "")
		return (nil, "leads config: root and collection are required");
	if(c.maxbody <= 0)
		c.maxbody = Defaultbody;
	if(c.ratewindow <= 0)
		c.ratewindow = Defaultwindow;
	if(c.ratemax <= 0)
		c.ratemax = Defaultmax;
	if(c.interval <= 0)
		c.interval = 30;
	if(c.smtpmode == "")
		c.smtpmode = "starttls";
	return (c, nil);
}

validemail(s: string): int
{
	if(len s == 0 || len s > 320)
		return 0;
	at := -1;
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c == '@'){
			if(at >= 0)
				return 0;
			at = i;
		}else if(c <= ' ' || c == 127 || c == '<' || c == '>')
			return 0;
	}
	if(at <= 0 || at == len s-1)
		return 0;
	dom := s[at+1:];
	if(strstr(dom, ".") < 0 || dom[0] == '.' ||
	   dom[len dom-1] == '.')
		return 0;
	return 1;
}

validate(c: ref Config, name, email, message, honey, ts: string): string
{
	if(honey != "")
		return "honeypot";
	if(trim(name) == "")
		return "name is required";
	if(len name > 200)
		return "name is too long";
	if(trim(email) == "" || !validemail(trim(email)))
		return "email is not valid";
	if(trim(message) == "")
		return "message is required";
	if(len message > c.maxbody)
		return "message is too long";
	(v, ok) := parsebig(ts);
	if(!ok)
		return "missing timestamp";
	age := nowms() - v;
	if(age < big 2000)
		return "submitted too quickly";
	if(age > big 3600000)
		return "timestamp is stale";
	return nil;
}

ensuredir(path: string)
{
	if(sys->open(path, Sys->OREAD) != nil)
		return;
	sys->create(path, Sys->OREAD, 8r777|Sys->DMDIR);
}

safesrc(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		if((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
		   (c >= '0' && c <= '9') || c == '.' || c == '-' ||
		   c == '_')
			out += s[i:i+1];
		else
			out += "_";
	}
	if(out == "")
		out = "local";
	return out;
}

# File-backed per-source submission counter: survives restarts and
# connection handler processes.
ratecheck(c: ref Config, source: string): int
{
	if(ensure() != nil)
		return 0;
	dir := c.root + "/leads";
	ensuredir(dir);
	dir += "/rate";
	ensuredir(dir);
	dir += "/" + safesrc(source);
	ensuredir(dir);
	now := nowus();
	window := big c.ratewindow * big 1000000;
	n := 0;
	fd := sys->open(dir, Sys->OREAD);
	if(fd == nil)
		return 0;
	for(;;){
		(nr, ds) := sys->dirread(fd);
		if(nr <= 0)
			break;
		for(i := 0; i < nr; i++){
			nm := ds[i].name;
			j := 0;
			for(; j < len nm && nm[j] >= '0' && nm[j] <= '9'; j++)
				;
			if(j == 0)
				continue;
			(t, ok) := parsebig(nm[0:j]);
			if(!ok)
				continue;
			if(now - t > window)
				sys->remove(dir + "/" + nm);
			else
				n++;
		}
	}
	fd = nil;
	if(n >= c.ratemax)
		return 0;
	name := string now + "-" + string sys->pctl(0, nil);
	for(k := 0; k < 10; k++){
		f := sys->create(dir + "/" + name, Sys->OWRITE|Sys->OEXCL, 8r666);
		if(f != nil){
			f = nil;
			return 1;
		}
		name += "x";
	}
	return 0;
}

esc(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		case s[i] {
		'\\' => out += "\\\\";
		'\n' => out += "\\n";
		';' => out += "\\;";
		',' => out += "\\,";
		* => out += s[i:i+1];
		}
	}
	return out;
}

create(st: ref Store, c: ref Config, name, email, message,
       source: string): (string, string)
{
	source = source;
	if(ensure() != nil)
		return ("", "leads: missing module");
	if(st == nil)
		return ("", "no store");
	if(c.collection == "")
		return ("", "no collection");
	# This module instance may not have run Caldev.initstore yet, so
	# its Caldev module-private globals are still nil.
	(dummy, ie) := caldev->initstore(c.root);
	dummy = dummy;
	if(ie != nil)
		return ("", ie);
	found := 0;
	cs := caldev->collections(st);
	for(i := 0; i < len cs; i++)
		if(cs[i] == c.collection)
			found = 1;
	if(!found){
		if(caldev->setmeta(st, c.collection,
			ref Meta("Leads", "Resume-site contact leads", "", "",
				"", nil)) != nil)
			return ("", "cannot create collection");
	}
	uid := "lead-" + string nowus() + "-" + string sys->pctl(0, nil);
	body := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\n" +
		"PRODID:-//limbo-caldav//leads//EN\r\nBEGIN:VTODO\r\n" +
		"UID:" + uid + "\r\n" +
		"DTSTAMP:" + nowstamp() + "\r\n" +
		"SUMMARY:" + esc(name) + "\r\n" +
		"DESCRIPTION:Contact: " + esc(email) + "\\n\\n" +
		esc(message) + "\r\n" +
		"STATUS:NEEDS-ACTION\r\n" +
		"X-LIMBO-LEAD-EMAIL:" + esc(email) + "\r\n" +
		"X-LIMBO-MAIL-STATE:pending\r\n" +
		"X-LIMBO-MAIL-ATTEMPTS:0\r\n" +
		"X-LIMBO-MAIL-NEXT:0\r\n" +
		"END:VTODO\r\nEND:VCALENDAR\r\n";
	(e, err) := caldev->write(st, c.collection, uid, array of byte body);
	if(e == nil)
		return ("", err);
	return (uid, nil);
}

# ---- mail -----------------------------------------------------------

passwd(c: ref Config): (string, string)
{
	if(c.passfile != nil && c.passfile != ""){
		(s, e) := readwhole(c.passfile);
		if(e != nil)
			return ("", "password: " + e);
		return (trim(s), nil);
	}
	(s, e) := readwhole("/env/LEADS_SMTP_PASS");
	if(e != nil)
		return ("", "no smtppassfile and no LEADS_SMTP_PASS");
	return (trim(s), nil);
}

splitaddr(s: string): (string, string)
{
	i := strstr(s, "!");
	if(i < 0)
		return (s, nil);
	return (s[0:i], s[i+1:]);
}

envaddr(s: string): string
{
	i := strstr(s, "<");
	if(i < 0)
		return trim(s);
	j := strstr(s[i+1:], ">");
	if(j < 0)
		return trim(s[i+1:]);
	return s[i+1:i+1+j];
}

revl(l: list of string): list of string
{
	r: list of string;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

headerline(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		case s[i] {
		'\r' or '\n' => out += " ";
		* => out += s[i:i+1];
		}
	}
	return out;
}

smtpreply(l: ref Link): (int, string)
{
	(line, e) := l.getline(8192);
	if(e != nil)
		return (-1, e);
	if(len line < 3)
		return (-1, "short SMTP reply: " + line);
	code := int line[0:3];
	text := line;
	while(len line > 3 && line[3] == '-'){
		(line, e) = l.getline(8192);
		if(e != nil)
			return (-1, e);
		text += "\n" + line;
	}
	return (code, text);
}

smtpcmd(l: ref Link, cmd: string): (int, string)
{
	e := l.write(array of byte (cmd + "\r\n"));
	if(e != nil)
		return (-1, e);
	return smtpreply(l);
}

# Test/loopback SMTP: EHLO, optional AUTH PLAIN, MAIL/RCPT/DATA, QUIT.
# Never used for a non-clear configured mode.
sendclear(l: ref Link, c: ref Config, sender, rcpt, replyto, subject,
	  body: string, user, pass: string): string
{
	(code, msg) := smtpreply(l);
	if(code != 220)
		return "greeting: " + msg;
	(code, msg) = smtpcmd(l, "EHLO localhost");
	if(code != 250)
		return "EHLO: " + msg;
	if(user != ""){
		(code, msg) = smtpcmd(l, "AUTH PLAIN");
		if(code == 334)
			(code, msg) = smtpcmd(l,
				base64->enc(array of byte (user + "\0" + user + "\0" + pass)));
		if(code != 235)
			return "AUTH: " + msg;
	}
	(code, msg) = smtpcmd(l, "MAIL FROM:<" + envaddr(sender) + ">");
	if(code != 250)
		return "MAIL: " + msg;
	(code, msg) = smtpcmd(l, "RCPT TO:<" + envaddr(rcpt) + ">");
	if(code != 250)
		return "RCPT: " + msg;
	(code, msg) = smtpcmd(l, "DATA");
	if(code != 354)
		return "DATA: " + msg;
	msg = "From: " + headerline(sender) + "\r\n" +
		"To: " + headerline(rcpt) + "\r\n" +
		"Reply-To: " + headerline(replyto) + "\r\n" +
		"Subject: " + headerline(subject) + "\r\n" +
		"MIME-Version: 1.0\r\n" +
		"Content-Type: text/plain; charset=utf-8\r\n\r\n";
	start := 0;
	for(i := 0; i <= len body; i++){
		if(i < len body && body[i] != '\n')
			continue;
		line := body[start:i];
		if(len line > 0 && line[len line-1] == '\r')
			line = line[0:len line-1];
		if(len line > 0 && line[0] == '.')
			line = "." + line;
		msg += line + "\r\n";
		start = i+1;
	}
	msg += ".\r\n";
	e := l.write(array of byte msg);
	if(e != nil)
		return "DATA write: " + e;
	(code, msg) = smtpreply(l);
	if(code != 250)
		return "message: " + msg;
	smtpcmd(l, "QUIT");
	return nil;
}

sendmail(c: ref Config, name, email, message: string): string
{
	if(ensure() != nil)
		return "leads: missing module";
	subject := "New resume lead: " + headerline(name);
	body := "Name: " + name + "\nEmail: " + email +
		"\n\n" + message + "\n";
	if(c.smtpmode == "clear"){
		if(base64 == nil)
			base64 = load Encoding Encoding->BASE64PATH;
		if(base64 == nil)
			return "cannot load base64";
		if(mc == nil){
			mc = load Mailconn Mailconn->PATH;
			if(mc == nil || mc->init() != nil)
				return "cannot load mailconn";
		}
		(host, port) := splitaddr(c.smtp);
		if(port == nil || port == "")
			port = "25";
		(l, e) := Link.dial("tcp!" + host + "!" + port, host,
			Mailconn->CLEAR, "localhost", 30000);
		if(l == nil)
			return "dial: " + e;
		pass := "";
		if(c.smtpuser != ""){
			(pass, e) = passwd(c);
			if(e != nil){
				l.close();
				return e;
			}
		}
		e = sendclear(l, c, c.from, c.recipient, email, subject,
			body, c.smtpuser, pass);
		l.close();
		return e;
	}
	if(smtp == nil){
		smtp = load Smtp Smtp->PATH;
		if(smtp == nil)
			return "cannot load smtp";
	}
	if(c.smtpuser == "" || c.recipient == "")
		return "smtpuser and recipient are required";
	(pass, e) := passwd(c);
	if(e != nil)
		return e;
	mode := Smtp->STARTTLS;
	if(c.smtpmode == "implicit")
		mode = Smtp->IMPLICIT_TLS;
	(ok, serr) := smtp->authopen(c.smtpuser, pass, c.smtp, mode);
	if(ok < 0)
		return "authopen: " + serr;
	msgl: list of string;
	msgl = "Message-ID: <" + string nowus() + "@limbo-caldav>\r\n" :: msgl;
	msgl = "Subject: " + headerline(subject) + "\r\n" :: msgl;
	msgl = "Reply-To: " + headerline(email) + "\r\n" :: msgl;
	msgl = "To: " + headerline(c.recipient) + "\r\n" :: msgl;
	msgl = "From: " + headerline(c.from) + "\r\n" :: msgl;
	msgl = "\r\n" :: msgl;
	for(l := revl(bodylines(body)); l != nil; l = tl l)
		msgl = (hd l) :: msgl;
	(ok, serr) = smtp->sendmail(envaddr(c.from),
		c.recipient :: nil, nil, revl(msgl));
	smtp->close();
	if(ok < 0)
		return "send: " + serr;
	return nil;
}

bodylines(s: string): list of string
{
	out: list of string;
	start := 0;
	for(i := 0; i <= len s; i++){
		if(i < len s && s[i] != '\n')
			continue;
		line := s[start:i];
		if(len line > 0 && line[len line-1] == '\r')
			line = line[0:len line-1];
		out = (line + "\r\n") :: out;
		start = i+1;
	}
	return out;
}

# Rewrite the whole VTODO with a new mail state.
writelead(st: ref Store, c: ref Config, uid, stamp, name, email,
	  message, status, state: string, attempts: int, next: big): string
{
	body := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\n" +
		"PRODID:-//limbo-caldav//leads//EN\r\nBEGIN:VTODO\r\n" +
		"UID:" + uid + "\r\n" +
		"DTSTAMP:" + stamp + "\r\n" +
		"SUMMARY:" + esc(name) + "\r\n" +
		"DESCRIPTION:Contact: " + esc(email) + "\\n\\n" +
		esc(message) + "\r\n" +
		"STATUS:" + status + "\r\n" +
		"X-LIMBO-LEAD-EMAIL:" + esc(email) + "\r\n" +
		"X-LIMBO-MAIL-STATE:" + state + "\r\n" +
		"X-LIMBO-MAIL-ATTEMPTS:" + string attempts + "\r\n" +
		"X-LIMBO-MAIL-NEXT:" + string next + "\r\n" +
		"END:VTODO\r\nEND:VCALENDAR\r\n";
	(e, err) := caldev->write(st, c.collection, uid, array of byte body);
	if(e == nil)
		return err;
	return nil;
}

backoff(attempts: int): big
{
	d := 60;
	for(i := 1; i < attempts && d < 3600; i++)
		d *= 2;
	if(d > 3600)
		d = 3600;
	return big d * big 1000;
}

runonce(st: ref Store, c: ref Config): (int, int, string)
{
	if(ensure() != nil)
		return (0, 0, "leads: missing module");
	(dummy, ie) := caldev->initstore(c.root);
	dummy = dummy;
	if(ie != nil)
		return (0, 0, ie);
	if(caldev->reload(st) != nil)
		return (0, 0, "reload failed");
	(es, lerr) := caldev->ls(st, c.collection);
	if(lerr != nil)
		return (0, 0, lerr);
	sent := 0;
	failed := 0;
	{
		for(k := 0; k < len es; k++){
			e := es[k];
			(data, rerr) := caldev->read(st, c.collection, e.uid);
			if(rerr != nil)
				continue;
			(cal, perr) := ical->parse(data);
			if(perr != nil || cal == nil || cal.root == nil)
				continue;
			var: ref Comp;
			for(l := cal.root.kids; l != nil; l = tl l)
				if((hd l).name == "VTODO")
					var = hd l;
			if(var == nil)
				continue;
			statusp := var.get("STATUS");
			status := "";
			if(statusp != nil)
				status = statusp.text();
			statep := var.get("X-LIMBO-MAIL-STATE");
			state := "";
			if(statep != nil)
				state = statep.text();
			if(status == "COMPLETED" || state == "sent" ||
			   state == "sending")
				continue;
			if(status != "NEEDS-ACTION" && status != "")
				continue;
			att := 0;
			if((ap := var.get("X-LIMBO-MAIL-ATTEMPTS")) != nil)
				att = atoi(ap.text());
			next := big 0;
			if((np := var.get("X-LIMBO-MAIL-NEXT")) != nil){
				(v, ok) := parsebig(np.text());
				if(ok)
					next = v;
			}
			if(next > nowms())
				continue;
			name := "";
			if((sp := var.get("SUMMARY")) != nil)
				name = sp.text();
			email := "";
			if((ep := var.get("X-LIMBO-LEAD-EMAIL")) != nil)
				email = ep.text();
			msg := "";
			if((dp := var.get("DESCRIPTION")) != nil){
				msg = dp.text();
				pre := "Contact: " + email + "\n\n";
				if(strstr(msg, pre) == 0)
					msg = msg[len pre:];
			}
			stamp := nowstamp();
			if((tp := var.get("DTSTAMP")) != nil)
				stamp = tp.text();
			if(writelead(st, c, e.uid, stamp, name, email, msg,
				"NEEDS-ACTION", "sending", att, big 0) != nil)
				continue;
			serr := sendmail(c, name, email, msg);
			if(serr == nil){
				if(writelead(st, c, e.uid, stamp, name, email,
					msg, "COMPLETED", "sent", att+1, big 0) == nil)
					sent++;
				else
					failed++;
			}else{
				att++;
				nx := nowms() + backoff(att);
				writelead(st, c, e.uid, stamp, name, email, msg,
					"NEEDS-ACTION", "pending", att, nx);
				failed++;
			}
		}
	}
	return (sent, failed, nil);
}
