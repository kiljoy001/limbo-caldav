implement Calsrv;

# Minimal CalDAV write path over a Caldev store: object GET, PUT and
# DELETE with strong ETags and If-Match / If-None-Match.  No socket is
# opened here; an HTTP front end can turn the Response into HTTP.

include "sys.m";
	sys: Sys;

include "caldev.m";
	caldev: Caldev;
	Store, Entry: import caldev;

include "calsrv.m";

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

open(root, base: string): (ref Server, string)
{
	sys = load Sys Sys->PATH;
	caldev = load Caldev Caldev->PATH;
	if(sys == nil || caldev == nil)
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
	(coll, uid, perr) := parse(path);
	if(perr != 0)
		return resp(perr, nil, nil, nil);
	cur: ref Entry;
	lerr: string;
	(cur, lerr) = caldev->lookup(s.store, coll, uid);
	lerr = lerr;
	if(cur == nil)
		return resp(404, nil, nil, nil);
	if(ifmatch != ""){
		if(ifmatch == "*"){
			;
		}else if(cur.etag != ifmatch)
			return resp(412, nil, nil, nil);
	}
	(_, rerr) := caldev->remove(s.store, coll, uid);
	if(rerr != nil)
		return resp(500, nil, nil, nil);
	return resp(204, nil, nil, nil);
}
