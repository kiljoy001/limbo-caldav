implement Calsrv;

# Minimal CalDAV write path over a Caldev store: object GET, PUT and
# DELETE with strong ETags and If-Match / If-None-Match.  No socket is
# opened here; an HTTP front end can turn the Response into HTTP.

include "sys.m";
	sys: Sys;

include "caldev.m";
	caldev: Caldev;
	Store, Entry, Meta: import caldev;

include "icalendar.m";
	ical: Icalendar;
	Instance, Cal, Prop, Comp: import ical;

tz: Tz;
Zone: import tz;

include "calsrv.m";

	leadsmod: Leads;

	httpd: Httpd;

include "authhttp.m";
	authhttp: Authhttp;

strstr(s, sub: string): int
{
	for(i := 0; i+len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return i;
	return -1;
}

lower(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		c := int s[i];
		if(c >= 'A' && c <= 'Z')
			c += 'a' - 'A';
		b := array[1] of byte;
		b[0] = byte c;
		out += string b;
	}
	return out;
}

hdr(r: ref Response, name: string): string
{
	if(r == nil)
		return nil;
	want := lower(name);
	for(l := r.headers; l != nil; l = tl l)
		if(lower((hd l).name) == want)
			return (hd l).value;
	return nil;
}

resp(status: int, name, value: string, body: array of byte): ref Response
{
	h: list of ref Header;
	if(name != "")
		h = ref Header(name, value) :: h;
	return ref Response(status, h, body);
}

# /calendars/local/<collection>/<uid>.ics
parse(path: string): (string, string, int)
{
	prefix: con "/calendars/";
	if(len path <= len prefix || path[0:len prefix] != prefix)
		return ("", "", 404);
	rest := path[len prefix:];
	parts: array of string;
	last := 0;
	for(i := 0; i <= len rest; i++)
		if(i == len rest || rest[i] == '/'){
			parts = addstr(parts, rest[last:i]);
			last = i+1;
		}
	if(len parts != 3 || parts[0] != "local" || parts[2] == "")
		return ("", "", 404);
	name := parts[2];
	if(len name <= 4 || name[len name-4:] != ".ics")
		return ("", "", 404);
	uid := caldev->decuid(name[0:len name-4]);
	if(!caldev->validuid(uid))
		return ("", "", 404);
	if(!validcoll(parts[1]))
		return ("", "", 404);
	return (parts[1], uid, 0);
}

addstr(a: array of string, s: string): array of string
{
	n := array[len a + 1] of string;
	n[0:] = a;
	n[len a] = s;
	return n;
}

validcoll(s: string): int
{
	if(len s == 0 || len s > 200 || s == "." || s == ".." || s[0] == '.')
		return 0;
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c == '/' || c == 0 || c < 32 || c == 127)
			return 0;
	}
	return 1;
}

hassuffix(s, suf: string): int
{
	return len s >= len suf && s[len s-len suf:] == suf;
}

hascollection(s: ref Server, coll: string): int
{
	cs := caldev->collections(s.store);
	for(i := 0; i < len cs; i++)
		if(cs[i] == coll)
			return 1;
	return 0;
}

# /calendars/local/<collection>/ or without the trailing slash.
parsecollection(path: string): (string, int)
{
	prefix: con "/calendars/local/";
	if(len path <= len prefix || path[0:len prefix] != prefix)
		return ("", 0);
	rest := path[len prefix:];
	if(hassuffix(rest, "/"))
		rest = rest[0:len rest-1];
	if(rest == "" || strstr(rest, "/") >= 0 || !validcoll(rest))
		return ("", 0);
	return (rest, 1);
}

collhref(coll: string): string
{
	return "/calendars/local/" + coll + "/";
}

objhref(coll: string, e: ref Entry): string
{
	return collhref(coll) + caldev->encuid(e.uid) + ".ics";
}

xescp(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		case s[i] {
		'&' => out += "&amp;";
		'<' => out += "&lt;";
		'>' => out += "&gt;";
		* => out += s[i:i+1];
		}
	}
	return out;
}

xmlresp(status: int, body: string): ref Response
{
	r := ref Response(status, nil, array of byte body);
	r.headers = ref Header("Content-Type", "application/xml; charset=utf-8") :: nil;
	return r;
}

xmlhead(): string
{
	return "<?xml version=\"1.0\" encoding=\"utf-8\"?>" +
		"<D:multistatus xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\"" +
		" xmlns:A=\"http://apple.com/ns/ical/\"" +
		" xmlns:CS=\"http://calendarserver.org/ns/\">";
}

# ---- XML names -----------------------------------------------------
#
# Requests name properties with arbitrary prefixes.  We only need the
# local name to find a live property and the original spelling to echo
# an unknown one, so the scanner below is deliberately small.

eqname(tag, local: string): int
{
	i := strstr(tag, ":");
	if(i >= 0)
		tag = tag[i+1:];
	return tag == local;
}

localname(tag: string): string
{
	i := strstr(tag, ":");
	if(i >= 0)
		return tag[i+1:];
	return tag;
}

# The index just past the opening tag whose local name is local, or -1.
openof(body: string, local: string): int
{
	p := 0;
	while(p < len body){
		j := strstr(body[p:], "<");
		if(j < 0)
			return -1;
		j += p;
		if(j+1 < len body && body[j+1] == '/'){
			k := strstr(body[j:], ">");
			if(k < 0)
				return -1;
			p = j + k + 1;
			continue;
		}
		k := j+1;
		while(k < len body && body[k] != '>' && body[k] != ' ' &&
		      body[k] != '\t' && body[k] != '/')
			k++;
		name := body[j+1:k];
		if(eqname(name, local)){
			e := strstr(body[j:], ">");
			if(e < 0)
				return -1;
			e += j;
			if(e > j && body[e-1] == '/')
				return -1;	# self-closing: no interior
			return e+1;
		}
		p = j+1;
	}
	return -1;
}

# The index of the closing tag for local, at or after start.
closeof(body: string, start: int, local: string): int
{
	p := start;
	while(p < len body){
		j := strstr(body[p:], "</");
		if(j < 0)
			return -1;
		j += p;
		k := j+2;
		while(k < len body && body[k] != '>')
			k++;
		if(k >= len body)
			return -1;
		if(eqname(body[j+2:k], local))
			return j;
		p = k+1;
	}
	return -1;
}

hastaglocal(body: string, local: string): int
{
	p := 0;
	while(p < len body){
		j := strstr(body[p:], "<");
		if(j < 0)
			return 0;
		j += p;
		if(j+1 < len body && body[j+1] == '/'){
			k := strstr(body[j:], ">");
			if(k < 0)
				return 0;
			p = j + k + 1;
			continue;
		}
		k := j+1;
		while(k < len body && body[k] != '>' && body[k] != ' ' &&
		      body[k] != '\t' && body[k] != '/')
			k++;
		if(eqname(body[j+1:k], local))
			return 1;
		p = j+1;
	}
	return 0;
}

# Direct children of the first <...prop> element.
propnames(body: string): array of string
{
	i := openof(body, "prop");
	if(i < 0)
		return nil;
	end := closeof(body, i, "prop");
	if(end < 0)
		end = len body;
	a: array of string;
	p := i;
	while(p < end){
		j := strstr(body[p:end], "<");
		if(j < 0)
			break;
		j += p;
		if(j+1 < end && body[j+1] == '/'){
			k := strstr(body[j:], ">");
			if(k < 0)
				break;
			p = j + k + 1;
			continue;
		}
		k := j+1;
		while(k < end && body[k] != '>' && body[k] != ' ' &&
		      body[k] != '\t' && body[k] != '/')
			k++;
		if(k > j+1)
			a = addstr(a, body[j+1:k]);
		e := strstr(body[j:], ">");
		if(e < 0)
			break;
		p = j + e + 1;
	}
	return a;
}

# The public spelling we use for a property we know.
canonname(name: string): string
{
	case name {
	"calendar-description" or "calendar-timezone" or "calendar-data" or
	"supported-calendar-component-set" or "max-resource-size" or
	"calendar-home-set" or "calendar-user-address-set" =>
		return "C:" + name;
	"calendar-color" or "calendar-order" =>
		return "A:" + name;
	"getctag" =>
		return "CS:" + name;
	}
	return "D:" + name;
}

# Try to keep the client's prefix for a 404 propstat when its namespace
# is one we declare; otherwise use DAV.
echoname(raw: string): string
{
	i := strstr(raw, ":");
	if(i > 0){
		p := raw[0:i];
		if(p == "D" || p == "d" || p == "C" || p == "c" ||
		   p == "A" || p == "a" || p == "CS" || p == "cs")
			return raw;
		return "D:" + raw[i+1:];
	}
	return "D:" + raw;
}

joinarr(a: array of string): string
{
	out := "";
	for(i := 0; i < len a; i++)
		out += a[i];
	return out;
}

collallnames(m: ref Meta): array of string
{
	a := array[] of {"resourcetype", "displayname",
		"supported-calendar-component-set", "getctag", "sync-token",
		"current-user-principal", "principal-URL",
		"supported-report-set", "current-user-privilege-set",
		"max-resource-size"};
	if(m != nil){
		if(m.description != nil && m.description != "")
			a = addstr(a, "calendar-description");
		if(m.color != nil && m.color != "")
			a = addstr(a, "calendar-color");
		if(m.order != nil && m.order != "")
			a = addstr(a, "calendar-order");
		if(m.timezone != nil && m.timezone != "")
			a = addstr(a, "calendar-timezone");
	}
	return a;
}

objallnames(): array of string
{
	return array[] of {"resourcetype", "getetag", "getcontenttype",
		"getcontentlength", "getlastmodified"};
}

compsxml(cal: string, m: ref Meta): string
{
	out := "<C:supported-calendar-component-set>";
	cs: list of string;
	if(m != nil && m.comps != nil)
		cs = m.comps;
	else
		cs = "VEVENT" :: "VTODO" :: nil;
	for(; cs != nil; cs = tl cs)
		out += "<C:comp name=\"" + xescp(hd cs) + "\"/>";
	return out + "</C:supported-calendar-component-set>";
}

# The complete element for a live collection property, or (0, nil).
collprop(s: ref Server, coll: string, m: ref Meta, user, name: string):
	(int, string)
{
	cseq := string caldev->collhead(s.store, coll);
	head := string caldev->head(s.store);
	case name {
	"resourcetype" =>
		return (1, "<D:resourcetype><D:collection/><C:calendar/></D:resourcetype>");
	"displayname" =>
		dn := coll;
		if(m != nil && m.displayname != nil && m.displayname != "")
			dn = m.displayname;
		return (1, "<D:displayname>" + xescp(dn) + "</D:displayname>");
	"supported-calendar-component-set" =>
		return (1, compsxml(coll, m));
	"getctag" =>
		return (1, "<CS:getctag>\"" + xescp(coll) + "-" + cseq +
			"\"</CS:getctag>");
	"sync-token" =>
		return (1, "<D:sync-token>" + xescp(coll) + "/" + head +
			"</D:sync-token>");
	"current-user-principal" =>
		return (1, "<D:current-user-principal><D:href>/principals/" +
			xescp(user) + "/</D:href></D:current-user-principal>");
	"principal-URL" =>
		return (1, "<D:principal-URL><D:href>/principals/" +
			xescp(user) + "/</D:href></D:principal-URL>");
	"supported-report-set" =>
		return (1, "<D:supported-report-set>" +
			"<D:supported-report><D:report><C:calendar-query/></D:report></D:supported-report>" +
			"<D:supported-report><D:report><C:calendar-multiget/></D:report></D:supported-report>" +
			"<D:supported-report><D:report><D:sync-collection/></D:report></D:supported-report>" +
			"</D:supported-report-set>");
	"current-user-privilege-set" =>
		return (1, "<D:current-user-privilege-set>" +
			"<D:privilege><D:read/></D:privilege>" +
			"<D:privilege><D:write/></D:privilege>" +
			"<D:privilege><D:write-content/></D:privilege>" +
			"<D:privilege><D:bind/></D:privilege>" +
			"<D:privilege><D:unbind/></D:privilege>" +
			"</D:current-user-privilege-set>");
	"max-resource-size" =>
		return (1, "<C:max-resource-size>10485760</C:max-resource-size>");
	"calendar-description" =>
		if(m != nil && m.description != nil && m.description != "")
			return (1, "<C:calendar-description>" +
				xescp(m.description) + "</C:calendar-description>");
	"calendar-timezone" =>
		if(m != nil && m.timezone != nil && m.timezone != "")
			return (1, "<C:calendar-timezone>" +
				xescp(m.timezone) + "</C:calendar-timezone>");
	"calendar-color" =>
		if(m != nil && m.color != nil && m.color != "")
			return (1, "<A:calendar-color>" + xescp(m.color) +
				"</A:calendar-color>");
	"calendar-order" =>
		if(m != nil && m.order != nil && m.order != "")
			return (1, "<A:calendar-order>" + xescp(m.order) +
				"</A:calendar-order>");
	}
	return (0, "");
}

objprop(s: ref Server, coll: string, e: ref Entry, name: string): (int, string)
{
	case name {
	"resourcetype" =>
		return (1, "<D:resourcetype/>");
	"getetag" =>
		return (1, "<D:getetag>" + xescp(e.etag) + "</D:getetag>");
	"getcontenttype" =>
		return (1, "<D:getcontenttype>text/calendar; charset=utf-8</D:getcontenttype>");
	"getcontentlength" =>
		return (1, "<D:getcontentlength>" + string e.size +
			"</D:getcontentlength>");
	"getlastmodified" =>
		lm := "";
		if(httpd != nil)
			lm = httpd->date(int e.mtime);
		return (1, "<D:getlastmodified>" + xescp(lm) +
			"</D:getlastmodified>");
	"calendar-data" =>
		(data, err) := caldev->read(s.store, coll, e.uid);
		if(err != nil)
			return (0, "");
		return (1, "<C:calendar-data>" + xescp(string data) +
			"</C:calendar-data>");
	}
	return (0, "");
}

propstat(ok, miss: array of string): string
{
	out := "";
	if(len ok > 0)
		out += "<D:propstat><D:prop>" + joinarr(ok) +
			"</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>";
	if(len miss > 0)
		out += "<D:propstat><D:prop>" + joinarr(miss) +
			"</D:prop><D:status>HTTP/1.1 404 Not Found</D:status></D:propstat>";
	return out;
}

collmultiresp(s: ref Server, coll: string, m: ref Meta, user: string,
	      names: array of string, mode: int, href: string): string
{
	ok: array of string;
	miss: array of string;
	if(mode == 2){
		for(i := 0; i < len names; i++)
			ok = addstr(ok, "<" + canonname(names[i]) + "/>");
	}else if(mode == 1){
		for(i := 0; i < len names; i++){
			(found, val) := collprop(s, coll, m, user, names[i]);
			if(found)
				ok = addstr(ok, val);
		}
	}else{
		for(i := 0; i < len names; i++){
			(found, val) := collprop(s, coll, m, user,
				localname(names[i]));
			if(found)
				ok = addstr(ok, val);
			else
				miss = addstr(miss, "<" + echoname(names[i]) + "/>");
		}
	}
	return "<D:response><D:href>" + xescp(href) +
		"</D:href>" + propstat(ok, miss) + "</D:response>";
}

objmultiresp(s: ref Server, coll: string, e: ref Entry,
	     names: array of string, mode: int): string
{
	ok: array of string;
	miss: array of string;
	if(mode == 2){
		for(i := 0; i < len names; i++)
			ok = addstr(ok, "<" + canonname(names[i]) + "/>");
	}else if(mode == 1){
		for(i := 0; i < len names; i++){
			(found, val) := objprop(s, coll, e, names[i]);
			if(found)
				ok = addstr(ok, val);
		}
	}else{
		for(i := 0; i < len names; i++){
			(found, val) := objprop(s, coll, e, localname(names[i]));
			if(found)
				ok = addstr(ok, val);
			else
				miss = addstr(miss, "<" + echoname(names[i]) + "/>");
		}
	}
	return "<D:response><D:href>" + xescp(objhref(coll, e)) +
		"</D:href>" + propstat(ok, miss) + "</D:response>";
}

collresp(s: ref Server, coll: string): string
{
	m: ref Meta;
	(m, nil) = caldev->meta(s.store, coll);
	dn := coll;
	if(m != nil && m.displayname != nil && m.displayname != "")
		dn = m.displayname;
	head := string caldev->head(s.store);
	extra := "";
	if(m != nil){
		if(m.description != nil && m.description != "")
			extra += "<C:calendar-description>" + xescp(m.description) +
				"</C:calendar-description>";
		if(m.color != nil && m.color != "")
			extra += "<A:calendar-color>" + xescp(m.color) + "</A:calendar-color>";
		if(m.order != nil && m.order != "")
			extra += "<A:calendar-order>" + xescp(m.order) + "</A:calendar-order>";
		if(m.timezone != nil && m.timezone != "")
			extra += "<C:calendar-timezone>" + xescp(m.timezone) +
				"</C:calendar-timezone>";
	}
	return "<D:response><D:href>" + xescp(collhref(coll)) + "</D:href>" +
		"<D:propstat><D:prop>" +
		"<D:resourcetype><D:collection/><C:calendar/></D:resourcetype>" +
		"<D:displayname>" + xescp(dn) + "</D:displayname>" +
		"<D:supported-calendar-component-set>" +
		"<C:comp name=\"VEVENT\"/><C:comp name=\"VTODO\"/>" +
		"</D:supported-calendar-component-set>" +
		"<D:getctag>\"" + xescp(coll) + "-" + head + "\"</D:getctag>" +
		"<D:sync-token>" + xescp(coll) + "/" + head + "</D:sync-token>" +
		extra +
		"</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>";
}

objresp(coll: string, e: ref Entry, withdata: int, s: ref Server): string
{
	body := "<D:response><D:href>" + xescp(objhref(coll, e)) + "</D:href>" +
		"<D:propstat><D:prop><D:getetag>" + xescp(e.etag) + "</D:getetag>" +
		"<D:getcontenttype>text/calendar; charset=utf-8</D:getcontenttype>" +
		"<D:getcontentlength>" + string e.size + "</D:getcontentlength>";
	if(withdata){
		(data, err) := caldev->read(s.store, coll, e.uid);
		if(err == nil)
			body += "<C:calendar-data>" + xescp(string data) + "</C:calendar-data>";
	}
	body += "</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>";
	return body;
}

xmltext(body, tag: string): string
{
	if(strstr(body, tag) < 0)
		return "";
	i := strstr(body, tag) + len tag;
	j := i;
	while(j < len body && body[j] != '>')
		j++;
	if(j >= len body)
		return "";
	i = j+1;
	j = strstr(body[i:], "<");
	if(j < 0)
		return "";
	return body[i:i+j];
}

# The content between <...tag> and its matching </...tag>.  A nested
# tag with a different final name (param-filter inside prop-filter) is
# skipped by matching the closing name.
elementinner(body, tag: string): string
{
	i := strstr(body, tag);
	if(i < 0)
		return "";
	j := i + len tag;
	while(j < len body && body[j] != '>')
		j++;
	if(j >= len body)
		return "";
	if(j > 0 && body[j-1] == '/')
		return "";
	start := j + 1;
	k := start;
	while(k < len body){
		m := strstr(body[k:], "</");
		if(m < 0)
			return "";
		m += k;
		n := m + 2;
		while(n < len body && body[n] != '>')
			n++;
		if(n >= len body)
			return "";
		name := body[m+2:n];
		if(hassuffix(name, tag))
			return body[start:m];
		k = n+1;
	}
	return "";
}

containsfold(s, sub: string): int
{
	return strstr(lower(s), lower(sub)) >= 0;
}

propmatch(cal: ref Cal, comp, req: string): int
{
	pname := xmlattr(req, "prop-filter", "name");
	if(pname == "")
		return 1;
	content := elementinner(req, "prop-filter");
	outer := content;
	pi := strstr(content, "param-filter");
	if(pi >= 0)
		outer = content[0:pi];
	match := xmltext(outer, "text-match");
	pnameparam := xmlattr(content, "param-filter", "name");
	ptext := "";
	if(pnameparam != "")
		ptext = xmltext(elementinner(content, "param-filter"), "text-match");
	if(cal == nil || cal.root == nil)
		return 0;
	for(l := cal.root.kids; l != nil; l = tl l){
		c := hd l;
		if(c.name != comp)
			continue;
		p := c.get(pname);
		if(p == nil)
			continue;
		if(match != "" && !containsfold(p.text(), match))
			continue;
		if(pnameparam != ""){
			pv := p.param(pnameparam);
			if(pv == nil || !containsfold(pv, ptext))
				continue;
		}
		return 1;
	}
	return 0;
}

parseuint(s: string): (big, int)
{
	if(s == "")
		return (big 0, 0);
	v := big 0;
	for(i := 0; i < len s; i++){
		if(s[i] < '0' || s[i] > '9')
			return (big 0, 0);
		v = v*big 10 + big (int s[i] - '0');
	}
	return (v, 1);
}

hastag(body, tag: string): int
{
	return strstr(body, tag) >= 0;
}

xmlattr(body, tag, name: string): string
{
	i := strstr(body, tag);
	if(i < 0)
		return "";
	j := i + len tag;
	while(j < len body && body[j] != '>')
		j++;
	seg := body[i:j];
	k := strstr(seg, name + "=");
	if(k < 0)
		return "";
	k += len name + 1;
	if(k < len seg && (seg[k] == '"' || seg[k] == '\'')){
		q := seg[k];
		k++;
		m := k;
		while(m < len seg && seg[m] != q)
			m++;
		return seg[k:m];
	}
	m := k;
	while(m < len seg && seg[m] != ' ' && seg[m] != '/')
		m++;
	return seg[k:m];
}

parseutc(s: string): (big, int)
{
	if(s == nil || len s != 16 || s[8] != 'T' || s[15] != 'Z')
		return (big 0, 0);
	for(i := 0; i < len s; i++)
		if(i != 8 && i != 15 && (s[i] < '0' || s[i] > '9'))
			return (big 0, 0);
	p := ref Prop("DTSTART", nil, s, nil, 0);
	(st, err) := ical->parse_stamp(p, tz->utc());
	if(err != nil)
		return (big 0, 0);
	return (st.sec, 1);
}

hascomp(cal: ref Cal, comp: string): int
{
	if(cal == nil || cal.root == nil)
		return 0;
	for(l := cal.root.kids; l != nil; l = tl l)
		if((hd l).name == comp)
			return 1;
	return 0;
}

utcstamp(sec: big): string
{
	(c, err) := tz->utc().utc2local(sec);
	if(err != nil)
		return "";
	pad := "";
	if(c.mo < 10)
		pad = "0";
	mo := pad + string c.mo;
	pad = "";
	if(c.d < 10)
		pad = "0";
	d := pad + string c.d;
	pad = "";
	if(c.h < 10)
		pad = "0";
	h := pad + string c.h;
	pad = "";
	if(c.mi < 10)
		pad = "0";
	mi := pad + string c.mi;
	pad = "";
	if(c.s < 10)
		pad = "0";
	ss := pad + string c.s;
	return string c.y + mo + d + "T" + h + mi + ss + "Z";
}

expandeddata(insts: array of ref Instance, comp: string): string
{
	out := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//limbo-caldav//EN\r\n";
	for(i := 0; i < len insts; i++){
		x := insts[i];
		out += "BEGIN:" + comp + "\r\n";
		out += "UID:" + x.uid + "\r\n";
		out += "RECURRENCE-ID:" + utcstamp(x.start) + "\r\n";
		out += "DTSTART:" + utcstamp(x.start) + "\r\n";
		out += "DTEND:" + utcstamp(x.end) + "\r\n";
		if(x.summary != "")
			out += "SUMMARY:" + x.summary + "\r\n";
		if(x.location != "")
			out += "LOCATION:" + x.location + "\r\n";
		if(x.status != "")
			out += "STATUS:" + x.status + "\r\n";
		out += "END:" + comp + "\r\n";
	}
	return out + "END:VCALENDAR\r\n";
}

objdataresp(coll: string, e: ref Entry, data: string): string
{
	return "<D:response><D:href>" + xescp(objhref(coll, e)) + "</D:href>" +
		"<D:propstat><D:prop><D:getetag>" + xescp(e.etag) + "</D:getetag>" +
		"<C:calendar-data>" + xescp(data) + "</C:calendar-data>" +
		"</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>";
}

open(root, base: string): (ref Server, string)
{
	sys = load Sys Sys->PATH;
	caldev = load Caldev Caldev->PATH;
	ical = load Icalendar Icalendar->PATH;
	tz = load Tz Tz->PATH;
	httpd = load Httpd Httpd->PATH;
	leadsmod = load Leads Leads->PATH;
	if(sys == nil || caldev == nil || ical == nil || tz == nil ||
	   httpd == nil || leadsmod == nil)
		return (nil, "calsrv: missing module");
	st: ref Store;
	err: string;
	(st, err) = caldev->initstore(root);
	if(st == nil)
		return (nil, err);
	return (ref Server(st, base), nil);
}

Server.get(s: self ref Server, user, path: string): ref Response
{
	user = user;
	(coll, uid, perr) := parse(path);
	if(perr != 0)
		return resp(perr, nil, nil, nil);
	(e, eerr) := caldev->lookup(s.store, coll, uid);
	if(e == nil)
		return resp(404, nil, nil, nil);
	eerr = eerr;
	(data, rerr) := caldev->read(s.store, coll, uid);
	if(rerr != nil)
		return resp(500, nil, nil, nil);
	r := resp(200, "ETag", e.etag, data);
	r.headers = ref Header("Content-Type", "text/calendar; charset=utf-8") ::
		r.headers;
	return r;
}

Server.put(s: self ref Server, user, path: string, body: array of byte,
	ifmatch, ifnonematch: string): ref Response
{
	user = user;
	(coll, uid, perr) := parse(path);
	if(perr != 0)
		return resp(perr, nil, nil, nil);
	cur: ref Entry;
	lerr: string;
	(cur, lerr) = caldev->lookup(s.store, coll, uid);
	lerr = lerr;
	if(ifnonematch == "*" && cur != nil)
		return resp(412, nil, nil, nil);
	if(ifmatch != ""){
		if(ifmatch == "*"){
			if(cur == nil)
				return resp(412, nil, nil, nil);
		}else if(cur == nil || cur.etag != ifmatch)
			return resp(412, nil, nil, nil);
	}
	existed := cur != nil;
	(e, werr) := caldev->write(s.store, coll, uid, body);
	if(werr != nil){
		if(strstr(werr, "UID") >= 0)
			return resp(409, nil, nil, nil);
		if(strstr(werr, "too large") >= 0)
			return resp(413, nil, nil, nil);
		return resp(400, nil, nil, nil);
	}
	status := 201;
	if(existed)
		status = 204;
	return resp(status, "ETag", e.etag, nil);
}

Server.delete(s: self ref Server, user, path, ifmatch: string): ref Response
{
	user = user;
	if(hassuffix(path, ".ics")){
		(coll, uid, perr) := parse(path);
		if(perr != 0)
			return resp(perr, nil, nil, nil);
		cur: ref Entry;
		lerr: string;
		(cur, lerr) = caldev->lookup(s.store, coll, uid);
		lerr = lerr;
		if(cur == nil)
			return resp(404, nil, nil, nil);
		if(ifmatch != "" && ifmatch != "*" && cur.etag != ifmatch)
			return resp(412, nil, nil, nil);
		(_, rerr) := caldev->remove(s.store, coll, uid);
		if(rerr != nil)
			return resp(500, nil, nil, nil);
		return resp(204, nil, nil, nil);
	}
	(coll, ok) := parsecollection(path);
	if(!ok || !hascollection(s, coll))
		return resp(404, nil, nil, nil);
	(es, lerr) := caldev->ls(s.store, coll);
	if(lerr != nil)
		return resp(500, nil, nil, nil);
	rseq: big;
	rerr: string;
	for(i := 0; i < len es; i++){
		(rseq, rerr) = caldev->remove(s.store, coll, es[i].uid);
		if(rerr != nil)
			return resp(500, nil, nil, nil);
	}
	dmerr: string;
	dmerr = caldev->delmeta(s.store, coll);
	if(dmerr != nil)
		return resp(500, nil, nil, nil);
	return resp(204, nil, nil, nil);
}

Server.options(s: self ref Server, user: string): ref Response
{
	s = s;
	user = user;
	r := ref Response(200, nil, nil);
	r.headers = ref Header("Allow",
		"OPTIONS, GET, HEAD, PROPFIND, PROPPATCH, REPORT, PUT, DELETE, MKCALENDAR") ::
		ref Header("DAV", "1, calendar-access") ::
		ref Header("MS-Author-Via", "DAV") :: nil;
	return r;
}

homellnames(): array of string
{
	return array[] of {"resourcetype", "displayname",
		"current-user-principal", "principal-URL"};
}

homeprop(user, name: string): (int, string)
{
	case name {
	"resourcetype" =>
		return (1, "<D:resourcetype><D:collection/></D:resourcetype>");
	"displayname" =>
		return (1, "<D:displayname>" + xescp(user) + "</D:displayname>");
	"current-user-principal" =>
		return (1, "<D:current-user-principal><D:href>/principals/" +
			xescp(user) + "/</D:href></D:current-user-principal>");
	"principal-URL" =>
		return (1, "<D:principal-URL><D:href>/principals/" +
			xescp(user) + "/</D:href></D:principal-URL>");
	}
	return (0, "");
}

homemultiresp(user: string, names: array of string, mode: int): string
{
	ok: array of string;
	miss: array of string;
	if(mode == 2){
		for(i := 0; i < len names; i++)
			ok = addstr(ok, "<" + canonname(names[i]) + "/>");
	}else if(mode == 1){
		all := homellnames();
		for(i := 0; i < len all; i++){
			(found, val) := homeprop(user, all[i]);
			if(found)
				ok = addstr(ok, val);
		}
	}else{
		for(i := 0; i < len names; i++){
			(found, val) := homeprop(user, localname(names[i]));
			if(found)
				ok = addstr(ok, val);
			else
				miss = addstr(miss, "<" + echoname(names[i]) + "/>");
		}
	}
	return "<D:response><D:href>" + xescp("/calendars/" + user + "/") +
		"</D:href>" + propstat(ok, miss) + "</D:response>";
}

# PROPFIND on /calendars/<user>/: the home set at Depth 0 and the
# collections this user may read at Depth 1.
Server.homepropfind(s: self ref Server, user: string, depth: int,
		body: array of byte, acl: ref Acl): ref Response
{
	if(depth < 0)
		return resp(403, nil, nil, nil);
	req := "";
	if(body != nil)
		req = string body;
	mode := 0;
	names: array of string;
	if(hastaglocal(req, "propname"))
		mode = 2;
	else if(hastaglocal(req, "allprop") || req == "")
		mode = 1;
	else
		names = propnames(req);
	out := xmlhead();
	if(mode == 1)
		out += homemultiresp(user, nil, 1);
	else if(mode == 2)
		out += homemultiresp(user, nil, 2);
	else
		out += homemultiresp(user, names, 0);
	if(depth > 0){
		cs := caldev->collections(s.store);
		for(i := 0; i < len cs; i++){
			coll := cs[i];
			if(aclperm(acl, user, coll) == "")
				continue;
			m: ref Meta;
			(m, nil) = caldev->meta(s.store, coll);
			href := "/calendars/" + user + "/" + coll + "/";
			if(mode == 1)
				out += collmultiresp(s, coll, m, user,
					collallnames(m), 1, href);
			else if(mode == 2)
				out += collmultiresp(s, coll, m, user,
					collallnames(m), 2, href);
			else
				out += collmultiresp(s, coll, m, user, names, 0,
					href);
		}
	}
	out += "</D:multistatus>";
	return xmlresp(207, out);
}

Server.propfind(s: self ref Server, user, path: string, depth: int,
		body: array of byte): ref Response
{
	if(depth < 0)
		return resp(403, nil, nil, nil);
	(coll, ok) := parsecollection(path);
	if(!ok || !hascollection(s, coll))
		return resp(404, nil, nil, nil);
	req := "";
	if(body != nil)
		req = string body;
	mode := 0;
	names: array of string;
	if(hastaglocal(req, "propname"))
		mode = 2;
	else if(hastaglocal(req, "allprop") || req == "")
		mode = 1;
	else
		names = propnames(req);
	m: ref Meta;
	(m, nil) = caldev->meta(s.store, coll);
	out := xmlhead();
	if(mode == 1)
		out += collmultiresp(s, coll, m, user, collallnames(m), 1,
			collhref(coll));
	else if(mode == 2)
		out += collmultiresp(s, coll, m, user, collallnames(m), 2,
			collhref(coll));
	else
		out += collmultiresp(s, coll, m, user, names, 0,
			collhref(coll));
	if(depth > 0){
		(es, lerr) := caldev->ls(s.store, coll);
		if(lerr != nil)
			return resp(500, nil, nil, nil);
		for(i := 0; i < len es; i++){
			if(mode == 1)
				out += objmultiresp(s, coll, es[i], objallnames(), 1);
			else if(mode == 2)
				out += objmultiresp(s, coll, es[i], objallnames(), 2);
			else
				out += objmultiresp(s, coll, es[i], names, 0);
		}
	}
	out += "</D:multistatus>";
	return xmlresp(207, out);
}

# Every <...comp name="..."/> in a MKCALENDAR body.
compnames(body: string): list of string
{
	out: list of string;
	p := 0;
	while(p < len body){
		j := strstr(body[p:], "<");
		if(j < 0)
			break;
		j += p;
		if(j+1 < len body && body[j+1] == '/'){
			k := strstr(body[j:], ">");
			if(k < 0)
				break;
			p = j + k + 1;
			continue;
		}
		k := j+1;
		while(k < len body && body[k] != '>' && body[k] != ' ' &&
		      body[k] != '\t' && body[k] != '/')
			k++;
		if(eqname(body[j+1:k], "comp")){
			e := strstr(body[j:], ">");
			if(e >= 0){
				nm := xmlattr(body[j:j+e+1], "comp", "name");
				if(nm != "")
					out = nm :: out;
			}
		}
		p = j+1;
	}
	return revstr(out);
}

Server.mkcalendar(s: self ref Server, user, path: string,
	body: array of byte): ref Response
{
	user = user;
	(coll, ok) := parsecollection(path);
	if(!ok)
		return resp(404, nil, nil, nil);
	if(hascollection(s, coll))
		return resp(405, nil, nil, nil);
	req := "";
	if(body != nil)
		req = string body;
	dn := xmltext(req, "displayname");
	if(dn == "")
		dn = coll;
	desc := xmltext(req, "calendar-description");
	color := xmltext(req, "calendar-color");
	order := xmltext(req, "calendar-order");
	zone := xmltext(req, "calendar-timezone");
	comps := compnames(req);
	if(comps == nil)
		comps = "VEVENT" :: "VTODO" :: nil;
	if(caldev->setmeta(s.store, coll,
		ref Meta(dn, desc, color, order, zone, comps)) != nil)
		return resp(500, nil, nil, nil);
	return resp(201, nil, nil, nil);
}

hasprop(names: array of string, name: string): int
{
	for(i := 0; i < len names; i++)
		if(localname(names[i]) == name)
			return 1;
	return 0;
}

inlist(a: array of string, s: string): int
{
	for(i := 0; i < len a; i++)
		if(a[i] == s)
			return 1;
	return 0;
}

protectederr(): ref Response
{
	return xmlresp(403,
		"<D:error xmlns:D=\"DAV:\"><D:cannot-modify-protected-property/></D:error>");
}

Server.proppatch(s: self ref Server, user, path: string,
	body: array of byte): ref Response
{
	user = user;
	(coll, ok) := parsecollection(path);
	if(!ok || !hascollection(s, coll))
		return resp(404, nil, nil, nil);
	req := "";
	if(body != nil)
		req = string body;
	if(req == "")
		return resp(400, nil, nil, nil);
	setpart := elementinner(req, "set");
	rempart := elementinner(req, "remove");
	if(setpart == "" && rempart == "")
		return resp(400, nil, nil, nil);
	i: int;
	sn := propnames(setpart);
	rn := propnames(rempart);
	allowed := array[] of {"displayname", "calendar-description",
		"calendar-color", "calendar-order", "calendar-timezone"};
	for(i = 0; i < len sn; i++)
		if(!inlist(allowed, localname(sn[i])))
			return protectederr();
	for(i = 0; i < len rn; i++)
		if(!inlist(allowed, localname(rn[i])))
			return protectederr();
	m: ref Meta;
	(m, nil) = caldev->meta(s.store, coll);
	dn := "";
	desc := "";
	color := "";
	order := "";
	zone := "";
	if(m != nil){
		dn = m.displayname;
		desc = m.description;
		color = m.color;
		order = m.order;
		zone = m.timezone;
	}
	if(hasprop(sn, "displayname") || hasprop(rn, "displayname")){
		dn = xmltext(setpart, "displayname");
		if(hasprop(rn, "displayname"))
			dn = "";
	}
	if(hasprop(sn, "calendar-description") || hasprop(rn, "calendar-description")){
		desc = xmltext(setpart, "calendar-description");
		if(hasprop(rn, "calendar-description"))
			desc = "";
	}
	if(hasprop(sn, "calendar-color") || hasprop(rn, "calendar-color")){
		color = xmltext(setpart, "calendar-color");
		if(hasprop(rn, "calendar-color"))
			color = "";
	}
	if(hasprop(sn, "calendar-order") || hasprop(rn, "calendar-order")){
		order = xmltext(setpart, "calendar-order");
		if(hasprop(rn, "calendar-order"))
			order = "";
	}
	if(hasprop(sn, "calendar-timezone") || hasprop(rn, "calendar-timezone")){
		zone = xmltext(setpart, "calendar-timezone");
		if(hasprop(rn, "calendar-timezone"))
			zone = "";
	}
	comps: list of string;
	if(m != nil)
		comps = m.comps;
	if(caldev->setmeta(s.store, coll,
		ref Meta(dn, desc, color, order, zone, comps)) != nil)
		return resp(500, nil, nil, nil);
	names: array of string;
	for(i = 0; i < len sn; i++)
		names = addstr(names, "<" + canonname(localname(sn[i])) + "/>");
	for(i = 0; i < len rn; i++)
		names = addstr(names, "<" + canonname(localname(rn[i])) + "/>");
	out := xmlhead() + "<D:response><D:href>" + xescp(collhref(coll)) +
		"</D:href><D:propstat><D:prop>" + joinarr(names) +
		"</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>" +
		"</D:response></D:multistatus>";
	return xmlresp(207, out);
}

Server.report(s: self ref Server, user, path: string,
	body: array of byte): ref Response
{
	user = user;
	(coll, ok) := parsecollection(path);
	if(!ok || !hascollection(s, coll))
		return resp(404, nil, nil, nil);
	bs := "";
	if(body != nil)
		bs = string body;
	if(strstr(bs, "sync-collection") >= 0)
		return syncop(s, coll, bs);
	if(strstr(bs, "calendar-multiget") >= 0)
		return multigetop(s, coll, bs);
	if(strstr(bs, "calendar-query") < 0)
		return resp(403, nil, nil, nil);
	return queryop(s, coll, bs);
}

multigetop(s: ref Server, coll, req: string): ref Response
{
	hrefs := xmlhrefs(req);
	if(hrefs == nil)
		return resp(400, nil, nil, nil);
	out := xmlhead();
	n := 0;
	for(l := hrefs; l != nil; l = tl l){
		n++;
		if(n > 50)
			return limiterr();
		h := hd l;
		(_, uid, ok) := hrefuid(h, coll);
		if(!ok){
			out += missingresp(h);
			continue;
		}
		e: ref Entry;
		lerr: string;
		(e, lerr) = caldev->lookup(s.store, coll, uid);
		if(e == nil || lerr != nil){
			out += missingresp(h);
			continue;
		}
		(data, rerr) := caldev->read(s.store, coll, uid);
		if(rerr != nil){
			out += missingresp(h);
			continue;
		}
		out += objdataresp(coll, e, string data);
	}
	out += "</D:multistatus>";
	return xmlresp(207, out);
}

missingresp(href: string): string
{
	return "<D:response><D:href>" + xescp(href) +
		"</D:href><D:status>HTTP/1.1 404 Not Found</D:status></D:response>";
}

# The collection and uid of a multiget href; the collection passed to the
# report is the one the front end already authorised.
hrefuid(h, coll: string): (string, string, int)
{
	if(h == nil || h == "")
		return ("", "", 0);
	for(i := 0; i < len h; i++)
		if(h[i] == '?' || h[i] == '#'){
			h = h[0:i];
			break;
		}
	while(len h > 0 && h[len h-1] == '/')
		h = h[0:len h-1];
	j := len h;
	while(j > 0 && h[j-1] != '/')
		j--;
	uid := h[j:];
	cn := "";
	if(j > 0){
		k := j - 1;
		while(k > 0 && h[k-1] != '/')
			k--;
		cn = h[k:j-1];
	}
	if(uid == "" || cn != coll || len uid <= 4 ||
	   uid[len uid-4:] != ".ics")
		return ("", "", 0);
	uid = caldev->decuid(uid[0:len uid-4]);
	if(!caldev->validuid(uid))
		return ("", "", 0);
	return (coll, uid, 1);
}

revstr(l: list of string): list of string
{
	r: list of string;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

xmlhrefs(body: string): list of string
{
	out: list of string;
	for(;;){
		i := strstr(body, "<D:href>");
		tag := "<D:href>";
		if(i < 0){
			i = strstr(body, "<href>");
			tag = "<href>";
		}
		if(i < 0)
			break;
		body = body[i+len tag:];
		j := strstr(body, "</");
		if(j < 0)
			break;
		out = body[0:j] :: out;
		body = body[j:];
	}
	return revstr(out);
}

queryop(s: ref Server, coll, req: string): ref Response
{
	comp := "VEVENT";
	if(strstr(req, "VTODO") >= 0)
		comp = "VTODO";
	hasrange := strstr(req, "time-range") >= 0;
	start, end: big;
	if(hasrange){
		ss := xmlattr(req, "time-range", "start");
		ee := xmlattr(req, "time-range", "end");
		sok, eok: int;
		(start, sok) = parseutc(ss);
		(end, eok) = parseutc(ee);
		if(!sok || !eok || end <= start)
			return resp(400, nil, nil, nil);
	}
	expand := strstr(req, "expand") >= 0;
	if(expand && !hasrange)
		return resp(400, nil, nil, nil);
	(es, lerr) := caldev->ls(s.store, coll);
	if(lerr != nil)
		return resp(500, nil, nil, nil);
	out := xmlhead();
	total := 0;
	for(i := 0; i < len es; i++){
		e := es[i];
		(data, rerr) := caldev->read(s.store, coll, e.uid);
		if(rerr != nil)
			continue;
		(cal, perr) := ical->parse(data);
		if(perr != nil || !hascomp(cal, comp))
			continue;
		if(!propmatch(cal, comp, req))
			continue;
		if(hasrange){
			(ins, xerr) := ical->expand(cal, tz->utc(), start, end, 10000);
			if(xerr != nil){
				if(strstr(xerr, "limit") >= 0)
					return limiterr();
				continue;
			}
			if(len ins == 0)
				continue;
			total += len ins;
			if(total > 100000)
				return limiterr();
			if(expand)
				out += objdataresp(coll, e, expandeddata(ins, comp));
			else
				out += objresp(coll, e, 1, s);
		}else
			out += objresp(coll, e, 1, s);
	}
	out += "</D:multistatus>";
	return xmlresp(207, out);
}

limiterr(): ref Response
{
	return xmlresp(403,
		"<D:error xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\">" +
		"<C:number-of-matches-within-limits/></D:error>");
}

syncerr(): ref Response
{
	return xmlresp(403,
		"<D:error xmlns:D=\"DAV:\"><D:valid-sync-token/></D:error>");
}

synclevelerr(): ref Response
{
	return xmlresp(403,
		"<D:error xmlns:D=\"DAV:\"><D:valid-sync-level/></D:error>");
}

syncop(s: ref Server, coll, req: string): ref Response
{
	lev := xmltext(req, "sync-level");
	if(lev != "" && lev != "1")
		return synclevelerr();
	if(caldev->reload(s.store) != nil)
		return resp(500, nil, nil, nil);
	token := xmltext(req, "sync-token");
	seq := big 0;
	initial := (token == "");
	if(!initial){
		i := strstr(token, "/");
		if(i < 0)
			return syncerr();
		if(token[0:i] != coll)
			return syncerr();
		sok: int;
		(seq, sok) = parseuint(token[i+1:]);
		if(!sok)
			return syncerr();
	}
	head := string caldev->head(s.store);
	out := xmlhead() + "<D:sync-token>" + xescp(coll) + "/" + head +
		"</D:sync-token>";
	if(initial){
		(es, lerr) := caldev->ls(s.store, coll);
		if(lerr != nil)
			return resp(500, nil, nil, nil);
		for(i := 0; i < len es; i++)
			out += objresp(coll, es[i], 0, s);
	}else{
		(ch, cerr) := caldev->changes(s.store, coll, seq);
		if(cerr != nil)
			return syncerr();
		for(i := 0; i < len ch; i++){
			if(ch[i].deleted){
				out += "<D:response><D:href>" +
					xescp(collhref(coll) + caldev->encuid(ch[i].uid) + ".ics") +
					"</D:href><D:status>HTTP/1.1 404 Not Found</D:status></D:response>";
			}else{
				out += "<D:response><D:href>" +
					xescp(collhref(coll) + caldev->encuid(ch[i].uid) + ".ics") +
					"</D:href><D:propstat><D:prop><D:getetag>" +
					xescp(ch[i].etag) + "</D:getetag></D:prop>" +
					"<D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>";
			}
		}
	}
	out += "</D:multistatus>";
	return xmlresp(207, out);
}

basicuser(hdr: string): (string, string, int)
{
	if(hdr == nil || len hdr < 6 || lower(hdr[0:6]) != "basic ")
		return ("", "", 0);
	s := hdr[6:];
	out := array[len s + 1] of byte;
	n := 0;
	acc := 0;
	nb := 0;
	for(i := 0; i < len s; i++){
		if(s[i] == '=')
			break;
		v := base64val(s[i]);
		if(v < 0)
			return ("", "", 0);
		acc = (acc << 6) | v;
		nb += 6;
		if(nb >= 8){
			nb -= 8;
			out[n] = byte ((acc >> nb) & 16rFF);
			n++;
		}
	}
	dec := string out[0:n];
	c := strstr(dec, ":");
	if(c < 0)
		return ("", "", 0);
	return (dec[0:c], dec[c+1:], 1);
}

base64val(c: int): int
{
	if(c >= 'A' && c <= 'Z')
		return c - 'A';
	if(c >= 'a' && c <= 'z')
		return c - 'a' + 26;
	if(c >= '0' && c <= '9')
		return c - '0' + 52;
	if(c == '+')
		return 62;
	if(c == '/')
		return 63;
	return -1;
}

readall(path: string): (array of byte, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("%r"));
	(ok, d) := sys->fstat(fd);
	if(ok < 0){
		fd = nil;
		return (nil, sys->sprint("%r"));
	}
	buf := array[int d.length + 1] of byte;
	n := 0;
	for(;;){
		m := sys->read(fd, buf[n:], len buf - n);
		if(m <= 0)
			break;
		n += m;
	}
	fd = nil;
	return (buf[0:n], nil);
}

loadacl(root: string): (ref Acl, string)
{
	if(sys == nil)
		sys = load Sys Sys->PATH;
	(data, err) := readall(root + "/acl");
	if(err != nil)
		return (ref Acl(0, nil), nil);
	a := ref Acl(1, nil);
	(nl, lines) := sys->tokenize(string data, "\n");
	nl = nl;
	for(; lines != nil; lines = tl lines){
		line := hd lines;
		if(len line == 0 || line[0] == '#')
			continue;
		(nf, f) := sys->tokenize(line, " \t\r");
		if(nf < 3)
			continue;
		a.entries = (hd f, hd tl f, hd tl tl f) :: a.entries;
	}
	return (a, nil);
}

aclperm(a: ref Acl, user, coll: string): string
{
	if(user == "" || user == "local")
		return "rw";
	if(a == nil || !a.present)
		return "";
	best := "";
	for(l := a.entries; l != nil; l = tl l){
		e := hd l;
		if((e.t0 == "*" || e.t0 == user) &&
		   (e.t1 == "*" || e.t1 == coll)){
			if(strstr(e.t2, "w") >= 0)
				return "rw";
			best = "r";
		}
	}
	return best;
}

bind(a: ref Acl, user, path, method: string): int
{
	if(method == "OPTIONS")
		return 200;
	prefix: con "/calendars/";
	if(len path <= len prefix || path[0:len prefix] != prefix)
		return 404;
	rest := path[len prefix:];
	parts: array of string;
	last := 0;
	for(i := 0; i <= len rest; i++)
		if(i == len rest || rest[i] == '/'){
			parts = addstr(parts, rest[last:i]);
			last = i+1;
		}
	if(len parts < 3 || parts[0] == "" || parts[1] == "")
		return 404;
	if(parts[0] != user)
		return 404;
	coll := parts[1];
	perm := aclperm(a, user, coll);
	write := method == "PUT" || method == "DELETE" ||
		method == "PROPPATCH" || method == "MKCALENDAR" || method == "MKCOL";
	if(write){
		if(strstr(perm, "w") < 0)
			return 403;
	}else if(strstr(perm, "r") < 0)
		return 403;
	return 200;
}

front(srv: ref Server, acl: ref Acl,
      verify: ref fn(user, pass: string): int): ref Front
{
	return ref Front(srv, acl, verify, nil);
}

setleads(f: ref Front, c: ref Leads->Config)
{
	if(f != nil)
		f.leads = c;
}

authcheck(user, pass: string): int
{
	if(authhttp == nil)
		return 0;
	r := authhttp->check(user, pass);
	return r.err == nil && r.user == user;
}

frontauth(srv: ref Server, acl: ref Acl,
	  authsrvaddr: string): ref Front
{
	authhttp = load Authhttp Authhttp->PATH;
	if(authhttp == nil || authhttp->init(authsrvaddr) != nil)
		return ref Front(srv, acl, nil, nil);
	return ref Front(srv, acl, authcheck, nil);
}

lfront: ref Front;

listenfront(r: ref Httpd->Request): ref Httpd->Response
{
	if(lfront == nil)
		return statusresp(500, "Server error\n");
	return lfront.serve(r);
}

lastacs: list of Sys->Connection;

netaddr(dir: string): string
{
	fd := sys->open(dir + "/local", Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[128] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	s := string buf[0:n];
	i := 0;
	while(i < len s && s[i] != '\n' && s[i] != '\r' && s[i] != ' ')
		i++;
	return s[0:i];
}

servetls(addr, root, base, authsrvaddr,
	 certfile, keyfile, alpn: string, handshake: int): (string, string)
{
	if(httpd == nil){
		httpd = load Httpd Httpd->PATH;
		if(httpd == nil)
			return ("calsrv: can't load Httpd", nil);
	}
	(srv, se) := open(root, base);
	if(srv == nil)
		return (se, nil);
	(a, ae) := loadacl(root);
	if(ae != nil)
		return (ae, nil);
	f := frontauth(srv, a, authsrvaddr);
	if(f == nil || f.verify == nil)
		return ("calsrv: no authsrv verifier", nil);
	(conf, ce) := httpd->tlsload(certfile, keyfile, alpn);
	if(conf == nil)
		return (ce, nil);
	conf.handshake = handshake;
	(ok, ac) := sys->announce(addr);
	if(ok < 0)
		return (sys->sprint("%r"), nil);
	laddr := netaddr(ac.dir);
	lfront = f;
	c := ref Httpd->Conf(conf);
	le := httpd->accepttlsconf(ac, c, listenfront, nil);
	if(le != nil)
		return (le, nil);
	lastacs = ac :: lastacs;
	spawn watchtls(c, root, certfile, keyfile, alpn, handshake,
		tlsgenof(root));
	return (nil, laddr);
}

stoptls()
{
	for(; lastacs != nil; lastacs = tl lastacs)
		if((hd lastacs).cfd != nil)
			sys->fprint((hd lastacs).cfd, "hangup");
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

isabs(s: string): int
{
	return s != nil && len s > 0 && s[0] == '/';
}

config(path: string): (ref Config, string)
{
	if(sys == nil){
		sys = load Sys Sys->PATH;
		if(sys == nil)
			return (nil, "calsrv: no Sys");
	}
	(data, e) := readall(path);
	if(e != nil)
		return (nil, "config: " + path + ": " + e);
	c := ref Config("tcp!*!5232", "/", "https://localhost:5232",
		"/mnt/authsrv", "tls/cert.pem", "tls/key.pem", "http/1.1", 0,
		"");
	(nl, lines) := sys->tokenize(string data, "\n");
	line := 0;
	for(; lines != nil; lines = tl lines){
		line++;
		l := trim(hd lines);
		if(l == "" || l[0] == '#')
			continue;
		(nf, f) := sys->tokenize(l, " \t");
		if(nf < 2)
			return (nil, sys->sprint("config: line %d: no value", line));
		key := hd f;
		val := trim(l[len key:]);
		case key {
		"root" => c.root = val;
		"base" => c.base = val;
		"listen" => c.addr = val;
		"authsrv" => c.authsrv = val;
		"cert" => c.certfile = val;
		"key" => c.keyfile = val;
		"alpn" => c.alpn = val;
		"handshake" => c.handshake = atoi(val);
		"leads" => c.leads = val;
		* => return (nil, sys->sprint("config: line %d: unknown %s",
			line, key));
		}
	}
	if(c.root == "" || c.addr == "" || c.authsrv == "" || c.alpn == "")
		return (nil, "config: a required value is empty");
	if(!isabs(c.certfile))
		c.certfile = c.root + "/" + c.certfile;
	if(!isabs(c.keyfile))
		c.keyfile = c.root + "/" + c.keyfile;
	return (c, nil);
}

servetlsconfig(c: ref Config): (string, string)
{
	if(c == nil)
		return ("calsrv: no config", nil);
	(e, a) := servetls(c.addr, c.root, c.base, c.authsrv, c.certfile,
		c.keyfile, c.alpn, c.handshake);
	if(e != nil || c.leads == "")
		return (e, a);
	lc: ref Leads->Config;
	(lc, e) = leadsmod->config(c.leads);
	if(e != nil){
		stoptls();
		return (e, nil);
	}
	lfront.leads = lc;
	return (nil, a);
}

Reloadms: con 1000;

tlsgenof(root: string): int
{
	(data, e) := readall(root + "/config");
	if(e != nil)
		return 0;
	(nl, lines) := sys->tokenize(string data, "\n");
	for(; lines != nil; lines = tl lines){
		(nf, f) := sys->tokenize(hd lines, " \t");
		if(nf >= 2 && hd f == "tlsgen")
			return atoi(hd tl f);
	}
	return 0;
}

# ctl tls reload re-reads the pair and advances tlsgen in config; a
# connection accepted after that uses the new pair, one already open
# keeps the pair it handshook with.
watchtls(c: ref Httpd->Conf, root, certfile, keyfile, alpn: string,
	 handshake, gen: int)
{
	for(;;){
		sys->sleep(Reloadms);
		g := tlsgenof(root);
		if(g == gen)
			continue;
		(conf, e) := httpd->tlsload(certfile, keyfile, alpn);
		if(conf == nil){
			sys->fprint(sys->fildes(2), "calsrv: tls reload: %s\n", e);
			gen = g;
			continue;
		}
		conf.handshake = handshake;
		httpd->tlsupdate(c, conf);
		gen = g;
	}
}

reqhdr(r: ref Httpd->Request, name: string): string
{
	want := lower(name);
	for(l := r.headers; l != nil; l = tl l)
		if(lower((hd l).name) == want)
			return (hd l).value;
	return nil;
}

statusresp(status: int, msg: string): ref Httpd->Response
{
	return ref Httpd->Response(status, "", nil, array of byte msg);
}

unauth(): ref Httpd->Response
{
	authh: list of ref Httpd->Header;
	authh = ref Httpd->Header("WWW-Authenticate",
		"Basic realm=\"limbo-caldav\"") :: nil;
	return ref Httpd->Response(401, "", authh, array of byte "Unauthorized\n");
}

# calsrv works in the single-user /calendars/local/ tree; a client at
# /calendars/<user>/ must see its own hrefs.  Rewrite only the text of
# D:href elements, never calendar-data.
rewritehrefs(r: ref Httpd->Response, user: string): ref Httpd->Response
{
	if(r == nil || r.body == nil)
		return r;
	s := string r.body;
	out := "";
	open := "<D:href>";
	close := "</D:href>";
	for(;;){
		i := strstr(s, open);
		if(i < 0){
			out += s;
			break;
		}
		out += s[0:i+len open];
		s = s[i+len open:];
		j := strstr(s, close);
		if(j < 0){
			out += s;
			break;
		}
		href := s[0:j];
		if(strstr(href, "/calendars/local/") == 0)
			href = "/calendars/" + user + "/" +
				href[len "/calendars/local/":];
		out += href + close;
		s = s[j+len close:];
	}
	r.body = array of byte out;
	return r;
}

xmlhttp(status: int, body: string): ref Httpd->Response
{
	h: list of ref Httpd->Header;
	h = ref Httpd->Header("Content-Type",
		"application/xml; charset=utf-8") :: nil;
	return ref Httpd->Response(status, "", h, array of byte body);
}

principalxml(user: string): string
{
	p := "/principals/" + user + "/";
	return "<D:multistatus xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\">" +
		"<D:response><D:href>/</D:href><D:propstat><D:prop>" +
		"<D:current-user-principal><D:href>" + p + "</D:href></D:current-user-principal>" +
		"<D:principal-URL><D:href>" + p + "</D:href></D:principal-URL>" +
		"</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>" +
		"</D:response></D:multistatus>";
}

homexml(user: string): string
{
	p := "/principals/" + user + "/";
	c := "/calendars/" + user + "/";
	return "<D:multistatus xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\">" +
		"<D:response><D:href>" + p + "</D:href><D:propstat><D:prop>" +
		"<C:calendar-home-set><D:href>" + c + "</D:href></C:calendar-home-set>" +
		"<C:calendar-user-address-set><D:href>mailto:" + user +
		"@limbo-caldav</D:href></C:calendar-user-address-set>" +
		"<D:displayname>" + user + "</D:displayname>" +
		"</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>" +
		"</D:response></D:multistatus>";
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

jsonresp(status: int, body: string): ref Httpd->Response
{
	h: list of ref Httpd->Header;
	h = ref Httpd->Header("Content-Type", "application/json") :: nil;
	return ref Httpd->Response(status, "", h, array of byte body);
}

hexval(c: int): int
{
	if(c >= '0' && c <= '9')
		return c - '0';
	if(c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	if(c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	return -1;
}

urldecode(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		if(s[i] == '+'){
			out += " ";
			continue;
		}
		if(s[i] == '%' && i+2 < len s){
			h := hexval(s[i+1]);
			l := hexval(s[i+2]);
			if(h >= 0 && l >= 0){
				b := array[1] of byte;
				b[0] = byte (h*16+l);
				out += string b;
				i += 2;
				continue;
			}
		}
		out += s[i:i+1];
	}
	return out;
}

formval(body, key: string): string
{
	start := 0;
	for(i := 0; i <= len body; i++){
		if(i < len body && body[i] != '&')
			continue;
		seg := body[start:i];
		eq := strstr(seg, "=");
		if(eq >= 0 && seg[0:eq] == key)
			return urldecode(seg[eq+1:]);
		start = i+1;
	}
	return "";
}

leadspost(f: ref Front, r: ref Httpd->Request): ref Httpd->Response
{
	if(r.method != "POST"){
		h: list of ref Httpd->Header;
		h = ref Httpd->Header("Allow", "POST") :: nil;
		return ref Httpd->Response(405, "", h,
			array of byte "Method Not Allowed\n");
	}
	if(f.leads == nil)
		return statusresp(404, "Not Found\n");
	ct := reqhdr(r, "Content-Type");
	if(ct == nil)
		return statusresp(415, "Unsupported Media Type\n");
	lc := lower(ct);
	typ := "application/x-www-form-urlencoded";
	if(len lc < len typ || lc[0:len typ] != typ)
		return statusresp(415, "Unsupported Media Type\n");
	body := "";
	if(r.body != nil)
		body = string r.body;
	if(len body > 64*1024)
		return statusresp(413, "Payload Too Large\n");
	src := "local";
	if(r.remote != nil && r.remote != "")
		src = r.remote;
	if(!leadsmod->ratecheck(f.leads, src))
		return jsonresp(429, "{\"ok\":false,\"error\":\"rate limited\"}");
	name := formval(body, "name");
	email := formval(body, "email");
	message := formval(body, "message");
	honey := formval(body, "website");
	ts := formval(body, "ts");
	verr := leadsmod->validate(f.leads, name, email, message, honey, ts);
	if(verr == "honeypot")
		return jsonresp(202, "{\"ok\":true}");
	if(verr != nil){
		if(verr == "message is too long")
			return jsonresp(413,
				"{\"ok\":false,\"error\":\"" + xescp(verr) + "\"}");
		return jsonresp(400,
			"{\"ok\":false,\"error\":\"" + xescp(verr) + "\"}");
	}
	(uid, cerr) := leadsmod->create(f.srv.store, f.leads, name,
		email, message, src);
	if(cerr != nil)
		return jsonresp(500,
			"{\"ok\":false,\"error\":\"store error\"}");
	return jsonresp(201, "{\"ok\":true,\"uid\":\"" + xescp(uid) + "\"}");
}

Front.serve(f: self ref Front, r: ref Httpd->Request): ref Httpd->Response
{
	if(r.target == "/leads")
		return leadspost(f, r);
	if(r.target == "/.well-known/caldav"){
		loch: list of ref Httpd->Header;
		loch = ref Httpd->Header("Location", "/") :: nil;
		return ref Httpd->Response(302, "", loch, nil);
	}
	if(r.method == "OPTIONS"){
		cr := f.srv.options("");
		return convert(cr);
	}
	ah := reqhdr(r, "Authorization");
	user, pass: string;
	ok: int;
	if(r.session != nil && r.session.user != nil){
		# the connection's first verified user lasts for its requests;
		# a header for another name is refused, a repeated one is not
		# checked again
		user = r.session.user;
		if(ah != nil){
			u: string;
			(u, pass, ok) = basicuser(ah);
			if(ok == 0 || u != user)
				return unauth();
		}
	}else{
		(user, pass, ok) = basicuser(ah);
		if(ok == 0 || f.verify == nil || f.verify(user, pass) == 0)
			return unauth();
		if(r.session != nil)
			r.session.user = user;
	}
	if(r.target == "/"){
		if(r.method == "PROPFIND")
			return xmlhttp(207, principalxml(user));
		return statusresp(405, "Method Not Allowed\n");
	}
	pprefix: con "/principals/";
	if(len r.target > len pprefix && r.target[0:len pprefix] == pprefix){
		rest := r.target[len pprefix:];
		if(hassuffix(rest, "/"))
			rest = rest[0:len rest-1];
		if(rest != user)
			return statusresp(404, "Not Found\n");
		if(r.method != "PROPFIND")
			return statusresp(405, "Method Not Allowed\n");
		return xmlhttp(207, homexml(user));
	}
	# /calendars/<user>/ is the calendar home, not a collection path.
	if(len r.target > len "/calendars/" &&
	   r.target[0:len "/calendars/"] == "/calendars/"){
		hrest := r.target[len "/calendars/":];
		hslash := strstr(hrest, "/");
		if(hslash < 0 || hslash == len hrest - 1){
			hname := hrest;
			if(hslash >= 0)
				hname = hrest[0:hslash];
			if(hname != user)
				return statusresp(404, "Not Found\n");
			if(r.method != "PROPFIND")
				return statusresp(405, "Method Not Allowed\n");
			hdepth := 0;
			hdh := reqhdr(r, "Depth");
			if(hdh != nil && hdh == "infinity")
				hdepth = -1;
			else if(hdh != nil)
				hdepth = atoi(hdh);
			return convert(f.srv.homepropfind(user, hdepth, r.body, f.acl));
		}
	}
	b := bind(f.acl, user, r.target, r.method);
	if(b != 200)
		return statusresp(b, "Forbidden\n");
	pfx := "/calendars/" + user + "/";
	local := "/calendars/local/" + r.target[len pfx:];
	case r.method {
	"GET" or "HEAD" =>
		cr := f.srv.get(user, local);
		if(r.method == "HEAD")
			cr.body = nil;
		return convert(cr);
	"PUT" =>
		ct := reqhdr(r, "Content-Type");
		if(ct == nil)
			return statusresp(415, "Unsupported Media Type\n");
		cl := lower(ct);
		typ := "text/calendar";
		if(len cl < len typ || cl[0:len typ] != typ)
			return statusresp(415, "Unsupported Media Type\n");
		rest := cl[len typ:];
		if(rest != "" && rest[0] != ';')
			return statusresp(415, "Unsupported Media Type\n");
		return convert(f.srv.put(user, local, r.body,
			reqhdr(r, "If-Match"), reqhdr(r, "If-None-Match")));
	"DELETE" =>
		return convert(f.srv.delete(user, local, reqhdr(r, "If-Match")));
	"PROPFIND" =>
		depth := 0;
		ds := reqhdr(r, "Depth");
		if(ds != nil && ds == "infinity")
			depth = -1;
		else if(ds != nil)
			depth = atoi(ds);
		return rewritehrefs(convert(f.srv.propfind(user, local, depth,
			r.body)), user);
	"PROPPATCH" =>
		return convert(f.srv.proppatch(user, local, r.body));
	"MKCALENDAR" =>
		return convert(f.srv.mkcalendar(user, local, r.body));
	"REPORT" =>
		return rewritehrefs(convert(f.srv.report(user, local, r.body)), user);
	}
	methodh: list of ref Httpd->Header;
	methodh = ref Httpd->Header("Allow",
		"OPTIONS, GET, HEAD, PROPFIND, PROPPATCH, REPORT, PUT, DELETE, MKCALENDAR") :: nil;
	return ref Httpd->Response(405, "", methodh, array of byte "Method Not Allowed\n");
}

convert(cr: ref Response): ref Httpd->Response
{
	if(cr == nil)
		return statusresp(500, "Server error\n");
	hs: list of ref Httpd->Header;
	for(l := cr.headers; l != nil; l = tl l)
		hs = ref Httpd->Header((hd l).name, (hd l).value) :: hs;
	return ref Httpd->Response(cr.status, "", hs, cr.body);
}
