implement Leads;

# Contact leads for the resume site: a VTODO in a dedicated CalDAV
# collection, created by POST /leads and mailed by a local watcher.
# See DESIGN 16.

include "sys.m";
	sys: Sys;

include "caldev.m";
	caldev: Caldev;
	Store, Entry, Meta: import caldev;

include "tz.m";
	tz: Tz;
	Zone: import tz;

include "leads.m";

ensure(): string
{
	if(sys == nil)
		sys = load Sys Sys->PATH;
	if(caldev == nil)
		caldev = load Caldev Caldev->PATH;
	if(tz == nil)
		tz = load Tz Tz->PATH;
	if(sys == nil || caldev == nil || tz == nil)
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

# Filled in by the watcher slice.
runonce(st: ref Store, c: ref Config): (int, int, string)
{
	st = st;
	c = c;
	return (0, 0, nil);
}
