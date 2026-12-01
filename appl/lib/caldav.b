implement Caldav;

# CalDAV client over HTTP: discovery and calendar listing now; the
# REPORT and write paths follow.  Responses are parsed by a small
# namespace-insensitive reader, enough for the multistatus shapes a
# CalDAV server sends; module/xmlutil.m will replace it when the server
# needs a full parser.

include "sys.m";
	sys: Sys;

include "draw.m";

include "keyring.m";
	keyring: Keyring;

include "webclient.m";
	webclient: Webclient;
	Response, Header: import webclient;

include "caldav.m";

MaxBody: con 16*1024*1024;

XNode: adt {
	name:	string;		# local name, prefix removed
	text:	string;
	kids:	list of ref XNode;
};

Ms: adt {
	href:	string;
	etag:	string;
	status:	string;		# the response's own status, for a deletion
	data:	string;		# calendar-data
	displayname:	string;
	ctag:	string;
	token:	string;
	principal:	string;
	home:	string;
	collection:	int;
	calendar:	int;
};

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

xlocal(s: string): string
{
	i := strstr(s, ":");
	if(i >= 0)
		return s[i+1:];
	return s;
}

xspace(c: int): int
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r';
}

xstarts(data: array of byte, i: int, s: string): int
{
	if(i+len s > len data)
		return 0;
	for(k := 0; k < len s; k++)
		if(data[i+k] != byte s[k])
			return 0;
	return 1;
}

utf8(cp: int): string
{
	if(cp < 16r80)
		return string cp;
	if(cp < 16r800)
		return string (16rC0 | (cp >> 6)) + string (16r80 | (cp & 16r3F));
	if(cp < 16r10000)
		return string (16rE0 | (cp >> 12)) + string (16r80 | ((cp >> 6) & 16r3F)) +
			string (16r80 | (cp & 16r3F));
	return string (16rF0 | (cp >> 18)) + string (16r80 | ((cp >> 12) & 16r3F)) +
		string (16r80 | ((cp >> 6) & 16r3F)) + string (16r80 | (cp & 16r3F));
}

hexval(c: int): int
{
	if(c >= '0' && c <= '9')
		return c - '0';
	if(c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	if(c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	return 0;
}

xdec(s: string): string
{
	out := "";
	i := 0;
	while(i < len s){
		if(s[i] != '&'){
			out += s[i:i+1];
			i++;
			continue;
		}
		j := i+1;
		while(j < len s && s[j] != ';')
			j++;
		if(j >= len s){
			out += s[i:i+1];
			i++;
			continue;
		}
		ent := s[i+1:j];
		case ent {
		"amp" => out += "&";
		"lt" => out += "<";
		"gt" => out += ">";
		"quot" => out += "\"";
		"apos" => out += "'";
		* =>
			if(len ent > 1 && ent[0] == '#'){
				cp := 0;
				k := 1;
				if(ent[1] == 'x' || ent[1] == 'X')
					k = 2;
				for(; k < len ent; k++)
					if(ent[0] == '#' && len ent > 1 && (ent[1] == 'x' || ent[1] == 'X'))
						cp = cp*16 + hexval(ent[k]);
					else
						cp = cp*10 + hexval(ent[k]);
				out += utf8(cp);
			}else
				out += s[i:j+1];
		}
		i = j+1;
	}
	return out;
}

xparse(data: array of byte): (ref XNode, string)
{
	root := ref XNode("", "", nil);
	stack := root :: nil;
	n := len data;
	i := 0;
	nodes := 0;
	while(i < n){
		if(data[i] != byte '<'){
			j := i;
			while(j < n && data[j] != byte '<')
				j++;
			cur := hd stack;
			cur.text += xdec(string data[i:j]);
			i = j;
			continue;
		}
		if(xstarts(data, i, "<!--")){
			j := i+4;
			while(j+3 <= n && !xstarts(data, j, "-->"))
				j++;
			if(j+3 > n)
				return (nil, "parse: unterminated comment");
			i = j+3;
			continue;
		}
		if(xstarts(data, i, "<![CDATA[")){
			j := i+9;
			while(j+3 <= n && !xstarts(data, j, "]]>"))
				j++;
			if(j+3 > n)
				return (nil, "parse: unterminated CDATA");
			cur := hd stack;
			cur.text += string data[i+9:j];
			i = j+3;
			continue;
		}
		if(xstarts(data, i, "<?")){
			j := i+2;
			while(j+2 <= n && !xstarts(data, j, "?>"))
				j++;
			if(j+2 > n)
				return (nil, "parse: unterminated processing instruction");
			i = j+2;
			continue;
		}
		if(i+1 < n && data[i+1] == byte '/'){
			j := i+2;
			while(j < n && data[j] != byte '>')
				j++;
			if(j >= n)
				return (nil, "parse: unterminated end tag");
			name := xlocal(string data[i+2:j]);
			if(len stack <= 1)
				return (nil, "parse: unexpected end tag " + name);
			if(xlocal((hd stack).name) != name)
				return (nil, "parse: mismatched end tag " + name);
			stack = tl stack;
			i = j+1;
			continue;
		}
		if(i+1 < n && data[i+1] == byte '!')
			return (nil, "parse: declaration not allowed");
		j := i+1;
		while(j < n && data[j] != byte '>' && data[j] != byte '/' && !xspace(int data[j]))
			j++;
		if(j >= n)
			return (nil, "parse: unterminated tag");
		name := string data[i+1:j];
		selfclose := 0;
		while(j < n && data[j] != byte '>'){
			c := int data[j];
			if(c == '"' || c == '\''){
				j++;
				while(j < n && int data[j] != c)
					j++;
				if(j < n)
					j++;
				continue;
			}
			if(c == '/')
				selfclose = 1;
			j++;
		}
		if(j >= n)
			return (nil, "parse: unterminated tag");
		node := ref XNode(xlocal(name), "", nil);
		nodes++;
		if(nodes > 100000)
			return (nil, "parse: too many nodes");
		cur := hd stack;
		cur.kids = node :: cur.kids;
		if(!selfclose){
			stack = node :: stack;
			if(len stack > 64)
				return (nil, "parse: too deep");
		}
		i = j+1;
	}
	if(len stack != 1)
		return (nil, "parse: unclosed element");
	return (root, nil);
}

xchild(n: ref XNode, name: string): ref XNode
{
	if(n == nil)
		return nil;
	for(l := n.kids; l != nil; l = tl l)
		if((hd l).name == name)
			return hd l;
	return nil;
}

xdesc(n: ref XNode, name: string): ref XNode
{
	if(n == nil)
		return nil;
	if(n.name == name)
		return n;
	for(l := n.kids; l != nil; l = tl l){
		d := xdesc(hd l, name);
		if(d != nil)
			return d;
	}
	return nil;
}

xtrim(s: string): string
{
	i := 0;
	while(i < len s && xspace(s[i]))
		i++;
	j := len s;
	while(j > i && xspace(s[j-1]))
		j--;
	return s[i:j];
}

xtext(n: ref XNode): string
{
	if(n == nil)
		return "";
	return xtrim(n.text);
}

xmsgs(root: ref XNode): (list of ref Ms, string)
{
	if(root == nil)
		return (nil, "parse: no document");
	if(root.name != "multistatus"){
		root = xchild(root, "multistatus");
		if(root == nil)
			return (nil, "parse: no multistatus");
	}
	mslist: list of ref Ms;
	for(l := root.kids; l != nil; l = tl l){
		r := hd l;
		if(r.name != "response")
			continue;
		m := ref Ms("", "", "", "", "", "", "", "", "", 0, 0);
		m.href = xtext(xchild(r, "href"));
		m.status = xtext(xchild(r, "status"));
		for(pl := r.kids; pl != nil; pl = tl pl){
			ps := hd pl;
			if(ps.name != "propstat")
				continue;
			if(strstr(xtext(xchild(ps, "status")), "200") < 0)
				continue;
			prop := xchild(ps, "prop");
			if(prop == nil)
				continue;
			if(m.etag == "")
				m.etag = xtext(xchild(prop, "getetag"));
			if(m.data == ""){
				d := xchild(prop, "calendar-data");
				if(d != nil)
					m.data = d.text;
			}
			if(m.displayname == "")
				m.displayname = xtext(xchild(prop, "displayname"));
			if(m.ctag == "")
				m.ctag = xtext(xchild(prop, "getctag"));
			if(m.token == "")
				m.token = xtext(xchild(prop, "sync-token"));
			rt := xchild(prop, "resourcetype");
			if(rt != nil){
				if(xchild(rt, "collection") != nil)
					m.collection = 1;
				if(xchild(rt, "calendar") != nil)
					m.calendar = 1;
			}
			if(m.principal == ""){
				p := xchild(prop, "current-user-principal");
				if(p != nil)
					m.principal = xtext(xdesc(p, "href"));
			}
			if(m.home == ""){
				h := xchild(prop, "calendar-home-set");
				if(h != nil)
					m.home = xtext(xdesc(h, "href"));
			}
		}
		mslist = m :: mslist;
	}
	return (mslist, nil);
}

origin(url: string): string
{
	i := strstr(url, "://");
	if(i < 0)
		return "";
	j := i+3;
	while(j < len url && url[j] != '/')
		j++;
	return url[0:j];
}

resolve(base, href: string): string
{
	if(href == "")
		return "";
	if(strstr(href, "://") > 0)
		return href;
	if(href[0] == '/')
		return origin(base) + href;
	if(hassuffix(base, "/"))
		return base + href;
	return base + "/" + href;
}

B64: con "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

b64(s: string): string
{
	out := "";
	i := 0;
	while(i < len s){
		n := int s[i] << 16;
		have := 1;
		if(i+1 < len s){
			n |= int s[i+1] << 8;
			have = 2;
		}
		if(i+2 < len s){
			n |= int s[i+2];
			have = 3;
		}
		out += B64[(n >> 18) & 16r3F:][0:1];
		out += B64[(n >> 12) & 16r3F:][0:1];
		if(have > 1)
			out += B64[(n >> 6) & 16r3F:][0:1];
		else
			out += "=";
		if(have > 2)
			out += B64[n & 16r3F:][0:1];
		else
			out += "=";
		i += 3;
	}
	return out;
}

autherr(resp: ref Response): string
{
	return "auth: " + string resp.statuscode + " " + resp.status;
}

md5hex(s: string): string
{
	if(keyring == nil)
		return "";
	d := array[Keyring->MD5dlen] of byte;
	keyring->md5(array of byte s, len s, d, nil);
	h := "0123456789abcdef";
	out := "";
	for(i := 0; i < len d; i++)
		out += h[(int d[i] >> 4) & 15:][0:1] + h[int d[i] & 15:][0:1];
	return out;
}

sha256hex(s: string): string
{
	if(keyring == nil)
		return "";
	d := array[Keyring->SHA256dlen] of byte;
	keyring->sha256(array of byte s, len s, d, nil);
	h := "0123456789abcdef";
	out := "";
	for(i := 0; i < len d; i++)
		out += h[(int d[i] >> 4) & 15:][0:1] + h[int d[i] & 15:][0:1];
	return out;
}

dhex(alg, s: string): string
{
	if(alg == "SHA-256")
		return sha256hex(s);
	return md5hex(s);
}

qopcontains(qop, name: string): int
{
	i := 0;
	while(i < len qop){
		while(i < len qop && (qop[i] == ' ' || qop[i] == ',' || qop[i] == '\t'))
			i++;
		j := i;
		while(j < len qop && qop[j] != ',')
			j++;
		if(dtrim(qop[i:j]) == name)
			return 1;
		i = j;
	}
	return 0;
}

dtrim(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t'))
		j--;
	return s[i:j];
}

digestparam(s, name: string): string
{
	i := 0;
	while(i < len s){
		while(i < len s && (s[i] == ' ' || s[i] == ',' || s[i] == '\t'))
			i++;
		j := i;
		while(j < len s && s[j] != '=')
			j++;
		if(j >= len s)
			break;
		key := dtrim(s[i:j]);
		i = j+1;
		val := "";
		if(i < len s && s[i] == '"'){
			i++;
			j = i;
			while(j < len s && s[j] != '"')
				j++;
			val = s[i:j];
			i = j+1;
		}else{
			j = i;
			while(j < len s && s[j] != ',')
				j++;
			val = dtrim(s[i:j]);
			i = j;
		}
		if(key == name)
			return val;
	}
	return nil;
}

urlpath(url: string): string
{
	i := strstr(url, "://");
	if(i < 0)
		return url;
	j := i+3;
	while(j < len url && url[j] != '/')
		j++;
	if(j >= len url)
		return "/";
	return url[j:];
}

digestauth(chal, method, url, user, pass: string, body: array of byte): string
{
	if(len chal > 7 && chal[0:7] == "Digest ")
		chal = chal[7:];
	nonce := digestparam(chal, "nonce");
	realm := digestparam(chal, "realm");
	if(nonce == nil || realm == nil)
		return nil;
	alg := digestparam(chal, "algorithm");
	if(alg == nil || alg == "")
		alg = "MD5";
	if(alg != "MD5" && alg != "SHA-256")
		return nil;
	qop := digestparam(chal, "qop");
	qchoice := "";
	if(qop != nil && qop != ""){
		if(qopcontains(qop, "auth"))
			qchoice = "auth";
		else if(qopcontains(qop, "auth-int"))
			qchoice = "auth-int";
		else
			return nil;
	}
	uri := urlpath(url);
	ha1 := dhex(alg, user + ":" + realm + ":" + pass);
	bs := "";
	if(body != nil)
		bs = string body;
	ha2 := dhex(alg, method + ":" + uri);
	if(qchoice == "auth-int")
		ha2 = dhex(alg, method + ":" + uri + ":" + dhex(alg, bs));
	cnonce := md5hex(string sys->millisec() + ":" + string sys->pctl(0, nil));
	nc := "00000001";
	resp := "";
	if(qchoice != "")
		resp = dhex(alg, ha1 + ":" + nonce + ":" + nc + ":" + cnonce + ":" +
			qchoice + ":" + ha2);
	else
		resp = dhex(alg, ha1 + ":" + nonce + ":" + ha2);
	out := "Digest username=\"" + user + "\", realm=\"" + realm +
		"\", nonce=\"" + nonce + "\", uri=\"" + uri +
		"\", response=\"" + resp + "\"";
	if(qchoice != "")
		out += ", qop=" + qchoice + ", nc=" + nc + ", cnonce=\"" + cnonce + "\"";
	opaque := digestparam(chal, "opaque");
	if(opaque != nil)
		out += ", opaque=\"" + opaque + "\"";
	out += ", algorithm=" + alg;
	return out;
}

call(c: ref Client, method, url: string, hdrs: list of Header,
	body: array of byte): (ref Response, string)
{
	h := hdrs;
	if(c.auth != "")
		h = Header("Authorization", c.auth) :: h;
	(resp, err) := webclient->requestbounded(method, url, h, body, 0, c.ms, MaxBody);
	if(resp == nil){
		if(err == nil)
			err = "request failed";
		return (nil, "offline: " + err);
	}
	if(resp.statuscode == 401 && c.cred != nil){
		wa := resp.hdrval("WWW-Authenticate");
		if(wa != nil && strstr(wa, "Digest ") == 0){
			da := digestauth(wa, method, url, c.cred.user, c.cred.pass, body);
			if(da != nil){
				h2 := Header("Authorization", da) :: hdrs;
				(resp2, err2) := webclient->requestbounded(method, url, h2,
					body, 0, c.ms, MaxBody);
				if(resp2 != nil)
					return (resp2, nil);
				if(err2 != nil)
					return (nil, "offline: " + err2);
			}
		}
	}
	return (resp, nil);
}

parsebody(resp: ref Response, what: string): (ref XNode, string)
{
	(tree, err) := xparse(resp.body);
	if(tree == nil)
		return (nil, err);
	(msgs, merr) := xmsgs(tree);
	if(merr != nil)
		return (nil, merr);
	# A multistatus with no responses is still a valid answer.
	return (tree, nil);
}

pf(c: ref Client, url: string, depth: int, body: string): (ref XNode, string)
{
	(resp, err) := call(c, "PROPFIND", url,
		Header("Depth", string depth) ::
		Header("Content-Type", "application/xml; charset=utf-8") :: nil,
		array of byte body);
	if(resp == nil)
		return (nil, err);
	if(resp.statuscode == 401 || resp.statuscode == 403)
		return (nil, autherr(resp));
	if(resp.statuscode != 207)
		return (nil, "proto: PROPFIND " + string resp.statuscode + " " + resp.status);
	(tree, perr) := parsebody(resp, "PROPFIND");
	if(tree == nil)
		return (nil, perr);
	return (tree, nil);
}

xesc(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		case s[i] {
		'&' => out += "&amp;";
		'<' => out += "&lt;";
		'>' => out += "&gt;";
		'"' => out += "&quot;";
		'\'' => out += "&apos;";
		* => out += s[i:i+1];
		}
	}
	return out;
}

pathof(href: string): string
{
	if(strstr(href, "://") < 0)
		return href;
	i := strstr(href, "://");
	j := i+3;
	while(j < len href && href[j] != '/')
		j++;
	if(j >= len href)
		return "/";
	return href[j:];
}

report(c: ref Client, url, body: string): (ref XNode, string)
{
	(resp, err) := call(c, "REPORT", url,
		Header("Depth", "1") ::
		Header("Content-Type", "application/xml; charset=utf-8") :: nil,
		array of byte body);
	if(resp == nil)
		return (nil, err);
	if(resp.statuscode == 401 || resp.statuscode == 403){
		if(strstr(string resp.body, "valid-sync-token") >= 0)
			return (nil, "parse: invalid sync token");
		return (nil, autherr(resp));
	}
	if(resp.statuscode != 207)
		return (nil, "proto: REPORT " + string resp.statuscode + " " + resp.status);
	(tree, perr) := parsebody(resp, "REPORT");
	if(tree == nil)
		return (nil, perr);
	return (tree, nil);
}

open(col: ref Collection, cred: ref Cred, ms: int): (ref Client, string)
{
	sys = load Sys Sys->PATH;
	keyring = load Keyring Keyring->PATH;
	webclient = load Webclient Webclient->PATH;
	if(webclient == nil)
		return (nil, "offline: webclient is not installed");
	if((err := webclient->init()) != "")
		return (nil, "offline: " + err);
	if(col == nil || col.url == "")
		return (nil, "parse: no collection url");
	if(origin(col.url) == "")
		return (nil, "parse: not an http url: " + col.url);
	auth := "";
	if(cred != nil)
		auth = "Basic " + b64(cred.user + ":" + cred.pass);
	return (ref Client(col, cred, ms, auth), nil);
}

Client.discover(c: self ref Client): (string, string)
{
	base := origin(c.col.url);
	if(base == "")
		return ("", "parse: no origin in url");
	body := "<?xml version=\"1.0\" encoding=\"utf-8\"?>" +
		"<D:propfind xmlns:D=\"DAV:\"><D:prop>" +
		"<D:current-user-principal/></D:prop></D:propfind>";
	(tree, err) := pf(c, base + "/", 0, body);
	if(tree == nil)
		return ("", err);
	(msgs, merr) := xmsgs(tree);
	if(merr != nil)
		return ("", merr);
	pu := "";
	for(l := msgs; l != nil; l = tl l)
		if((hd l).principal != "")
			pu = (hd l).principal;
	if(pu == "")
		return ("", "proto: no current-user-principal");
	purl := resolve(base + "/", pu);
	body = "<?xml version=\"1.0\" encoding=\"utf-8\"?>" +
		"<D:propfind xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\"><D:prop>" +
		"<C:calendar-home-set/></D:prop></D:propfind>";
	(tree, err) = pf(c, purl, 0, body);
	if(tree == nil)
		return ("", err);
	(msgs, merr) = xmsgs(tree);
	if(merr != nil)
		return ("", merr);
	home := "";
	for(l2 := msgs; l2 != nil; l2 = tl l2)
		if((hd l2).home != "")
			home = (hd l2).home;
	if(home == "")
		return ("", "proto: no calendar-home-set");
	hu := resolve(purl, home);
	return (hu, nil);
}

Client.calendars(c: self ref Client): (array of ref Info, string)
{
	(home, err) := c.discover();
	if(home == "")
		return (nil, err);
	body := "<?xml version=\"1.0\" encoding=\"utf-8\"?>" +
		"<D:propfind xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\"" +
		" xmlns:CS=\"http://calendarserver.org/ns/\"><D:prop>" +
		"<D:resourcetype/><D:displayname/><D:sync-token/><CS:getctag/>" +
		"</D:prop></D:propfind>";
	(tree, perr) := pf(c, home, 1, body);
	if(tree == nil)
		return (nil, perr);
	(msgs, merr) := xmsgs(tree);
	if(merr != nil)
		return (nil, merr);
	infos: array of ref Info;
	for(l := msgs; l != nil; l = tl l){
		m := hd l;
		if(!m.calendar || m.href == "")
			continue;
		u := resolve(home, m.href);
		if(u == home || u == home + "/")
			continue;
		name := m.displayname;
		if(name == "")
			name = pathname(u);
		infos = addinfo(infos, ref Info(u, name, m.ctag, m.token));
	}
	return (infos, nil);
}

pathname(u: string): string
{
	s := u;
	while(hassuffix(s, "/"))
		s = s[0:len s-1];
	i := len s;
	while(i > 0 && s[i-1] != '/')
		i--;
	return s[i:];
}

addchange(a: array of ref Change, c: ref Change): array of ref Change
{
	n := array[len a + 1] of ref Change;
	n[0:] = a;
	n[len a] = c;
	return n;
}

additem(a: array of ref Item, i: ref Item): array of ref Item
{
	n := array[len a + 1] of ref Item;
	n[0:] = a;
	n[len a] = i;
	return n;
}

addinfo(a: array of ref Info, i: ref Info): array of ref Info
{
	n := array[len a + 1] of ref Info;
	n[0:] = a;
	n[len a] = i;
	return n;
}

Client.query(c: self ref Client, comp: string): (array of ref Change, string)
{
	filter := "<C:comp-filter name=\"VCALENDAR\"/>" ;
	if(comp != "")
		filter = "<C:comp-filter name=\"VCALENDAR\"><C:comp-filter name=\"" +
			xesc(comp) + "\"/></C:comp-filter>";
	body := "<?xml version=\"1.0\" encoding=\"utf-8\"?>" +
		"<C:calendar-query xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\">" +
		"<D:prop><D:getetag/></D:prop><C:filter>" + filter + "</C:filter>" +
		"</C:calendar-query>";
	(tree, err) := report(c, c.col.url, body);
	if(tree == nil)
		return (nil, err);
	(msgs, merr) := xmsgs(tree);
	if(merr != nil)
		return (nil, merr);
	changes: array of ref Change;
	for(l := msgs; l != nil; l = tl l){
		m := hd l;
		if(m.href == "" || m.etag == "")
			continue;
		if(m.status != "" && strstr(m.status, "200") < 0)
			continue;
		changes = addchange(changes, ref Change(resolve(c.col.url, m.href), m.etag, 0));
	}
	return (changes, nil);
}

Client.queryrange(c: self ref Client, comp, start, end: string,
	expand: int): (array of ref Item, string)
{
	if(expand && (start == "" || end == ""))
		return (nil, "parse: expand needs start and end");
	tr := "";
	if(start != "" || end != "")
		tr = "<C:time-range start=\"" + xesc(start) + "\" end=\"" +
			xesc(end) + "\"/>";
	inner := "";
	if(comp != "")
		inner = "<C:comp-filter name=\"" + xesc(comp) + "\">" + tr +
			"</C:comp-filter>";
	else
		inner = tr;
	ex := "";
	if(expand)
		ex = "<C:expand start=\"" + xesc(start) + "\" end=\"" +
			xesc(end) + "\"/>";
	body := "<?xml version=\"1.0\" encoding=\"utf-8\"?>" +
		"<C:calendar-query xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\">" +
		"<D:prop><D:getetag/><C:calendar-data/></D:prop>" +
		"<C:filter><C:comp-filter name=\"VCALENDAR\">" + inner +
		"</C:comp-filter></C:filter>" + ex + "</C:calendar-query>";
	(tree, err) := report(c, c.col.url, body);
	if(tree == nil)
		return (nil, err);
	(msgs, merr) := xmsgs(tree);
	if(merr != nil)
		return (nil, merr);
	items: array of ref Item;
	for(l := msgs; l != nil; l = tl l){
		m := hd l;
		if(m.href == "" || m.data == "")
			continue;
		items = additem(items, ref Item(resolve(c.col.url, m.href), m.etag,
			array of byte m.data));
	}
	return (items, nil);
}

Client.multiget(c: self ref Client, hrefs: array of string): (array of ref Item, string)
{
	body := "<?xml version=\"1.0\" encoding=\"utf-8\"?>" +
		"<C:calendar-multiget xmlns:D=\"DAV:\" xmlns:C=\"urn:ietf:params:xml:ns:caldav\">" +
		"<D:prop><D:getetag/><C:calendar-data/></D:prop>";
	for(i := 0; i < len hrefs; i++)
		body += "<D:href>" + xesc(pathof(hrefs[i])) + "</D:href>";
	body += "</C:calendar-multiget>";
	(tree, err) := report(c, c.col.url, body);
	if(tree == nil)
		return (nil, err);
	(msgs, merr) := xmsgs(tree);
	if(merr != nil)
		return (nil, merr);
	items: array of ref Item;
	for(l := msgs; l != nil; l = tl l){
		m := hd l;
		if(m.href == "" || m.data == "")
			continue;
		items = additem(items, ref Item(resolve(c.col.url, m.href), m.etag,
			array of byte m.data));
	}
	return (items, nil);
}

Client.sync(c: self ref Client, token: string): (array of ref Change, string, string)
{
	body := "<?xml version=\"1.0\" encoding=\"utf-8\"?>" +
		"<D:sync-collection xmlns:D=\"DAV:\">" +
		"<D:sync-token>" + xesc(token) + "</D:sync-token>" +
		"<D:sync-level>1</D:sync-level><D:prop><D:getetag/></D:prop>" +
		"</D:sync-collection>";
	(tree, err) := report(c, c.col.url, body);
	if(tree == nil){
		if(strstr(err, "REPORT 403") >= 0)
			return (nil, "", "parse: invalid sync token");
		return (nil, "", err);
	}
	(msgs, merr) := xmsgs(tree);
	if(merr != nil)
		return (nil, "", merr);
	ms := xchild(tree, "multistatus");
	if(ms == nil)
		ms = tree;
	ntok := xtext(xchild(ms, "sync-token"));
	if(ntok == "")
		return (nil, "", "proto: sync response has no token");
	changes: array of ref Change;
	for(l := msgs; l != nil; l = tl l){
		m := hd l;
		if(m.href == "")
			continue;
		if(strstr(m.status, "404") >= 0){
			changes = addchange(changes, ref Change(resolve(c.col.url, m.href), "", 1));
			continue;
		}
		if(m.etag != "")
			changes = addchange(changes, ref Change(resolve(c.col.url, m.href), m.etag, 0));
	}
	return (changes, ntok, nil);
}

Client.get(c: self ref Client, href: string): (ref Item, string)
{
	(resp, err) := call(c, "GET", resolve(c.col.url, href), nil, nil);
	if(resp == nil)
		return (nil, err);
	if(resp.statuscode == 404)
		return (nil, "storage: not found");
	if(resp.statuscode == 401 || resp.statuscode == 403)
		return (nil, autherr(resp));
	if(resp.statuscode != 200)
		return (nil, "proto: GET " + string resp.statuscode + " " + resp.status);
	etag := resp.hdrval("ETag");
	if(etag == nil)
		etag = "";
	return (ref Item(href, etag, resp.body), nil);
}

Client.put(c: self ref Client, href: string, data: array of byte,
	ifmatch: string): (string, string)
{
	hdrs := Header("Content-Type", "text/calendar; charset=utf-8") :: nil;
	if(ifmatch == "*")
		hdrs = Header("If-None-Match", "*") :: hdrs;
	else if(ifmatch != "")
		hdrs = Header("If-Match", ifmatch) :: hdrs;
	(resp, err) := call(c, "PUT", resolve(c.col.url, href), hdrs, data);
	if(resp == nil)
		return ("", err);
	case resp.statuscode {
	200 or 201 or 204 =>
		etag := resp.hdrval("ETag");
		if(etag == nil)
			etag = "";
		return (etag, nil);
	401 or 403 =>
		return ("", autherr(resp));
	409 or 412 =>
		return ("", "conflict: " + string resp.statuscode + " " + resp.status);
	404 or 413 or 415 =>
		return ("", "storage: " + string resp.statuscode + " " + resp.status);
	}
	return ("", "proto: PUT " + string resp.statuscode + " " + resp.status);
}

# PUT with If-Match: * : replace only if the object exists.
Client.putexists(c: self ref Client, href: string,
	data: array of byte): (string, string)
{
	hdrs := Header("Content-Type", "text/calendar; charset=utf-8") ::
		Header("If-Match", "*") :: nil;
	(resp, err) := call(c, "PUT", resolve(c.col.url, href), hdrs, data);
	if(resp == nil)
		return ("", err);
	case resp.statuscode {
	200 or 201 or 204 =>
		etag := resp.hdrval("ETag");
		if(etag == nil)
			etag = "";
		return (etag, nil);
	401 or 403 =>
		return ("", autherr(resp));
	409 or 412 =>
		return ("", "conflict: " + string resp.statuscode + " " + resp.status);
	404 or 413 or 415 =>
		return ("", "storage: " + string resp.statuscode + " " + resp.status);
	}
	return ("", "proto: PUT " + string resp.statuscode + " " + resp.status);
}

Client.delete(c: self ref Client, href, ifmatch: string): string
{
	hdrs: list of Header;
	if(ifmatch != "")
		hdrs = Header("If-Match", ifmatch) :: hdrs;
	(resp, err) := call(c, "DELETE", resolve(c.col.url, href), hdrs, nil);
	if(resp == nil)
		return err;
	case resp.statuscode {
	200 or 204 =>
		return nil;
	401 or 403 =>
		return autherr(resp);
	409 or 412 =>
		return "conflict: " + string resp.statuscode + " " + resp.status;
	404 =>
		return "storage: not found";
	}
	return "proto: DELETE " + string resp.statuscode + " " + resp.status;
}

errclass(err: string): int
{
	if(err == nil || err == "")
		return Eok;
	if(strstr(err, "offline:") == 0)
		return Eoffline;
	if(strstr(err, "auth:") == 0)
		return Eauth;
	if(strstr(err, "conflict:") == 0)
		return Econflict;
	if(strstr(err, "parse:") == 0)
		return Eparse;
	if(strstr(err, "storage:") == 0)
		return Estorage;
	return Eproto;
}
