implement Calsync;

# Federation between one local caldev collection and one CalDAV
# collection.  Pull uses RFC 6578 sync-collection, push uses PUT and
# DELETE with If-Match, and a conflict keeps the local body under
# federation/conflict/ while the server's body wins locally.

include "sys.m";
	sys: Sys;

include "draw.m";

include "caldev.m";
	caldev: Caldev;
	Store, Entry, Change: import caldev;

include "caldav.m";
	caldav: Caldav;
	Client, Item: import caldav;

include "calsync.m";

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

validname(s: string): int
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

ensuredir(path: string)
{
	if(sys->open(path, Sys->OREAD) != nil)
		return;
	sys->create(path, Sys->OREAD, 8r777|Sys->DMDIR);
}

readwhole(path: string): (array of byte, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("%r"));
	(ok, d) := sys->fstat(fd);
	if(ok < 0)
		return (nil, sys->sprint("%r"));
	buf := array[int d.length + 1] of byte;
	n := 0;
	for(;;){
		m := sys->read(fd, buf[n:], len buf - n);
		if(m <= 0)
			break;
		n += m;
		if(n == len buf){
			nb := array[len buf * 2] of byte;
			nb[0:] = buf;
			buf = nb;
		}
	}
	return (buf[0:n], nil);
}

writewhole(path: string, data: array of byte): string
{
	fd := sys->create(path, Sys->OWRITE|Sys->OTRUNC, 8r666);
	if(fd == nil)
		return sys->sprint("%r");
	n := 0;
	while(n < len data){
		m := sys->write(fd, data[n:], len data - n);
		if(m <= 0){
			fd = nil;
			return sys->sprint("%r");
		}
		n += m;
	}
	fd = nil;
	return nil;
}

appendfile(path: string, data: array of byte): string
{
	fd := sys->open(path, Sys->OWRITE);
	if(fd == nil)
		fd = sys->create(path, Sys->OWRITE, 8r666);
	if(fd == nil)
		return sys->sprint("%r");
	sys->seek(fd, big 0, Sys->SEEKEND);
	sys->write(fd, data, len data);
	fd = nil;
	return nil;
}

fields(s: string): array of string
{
	(n, l) := sys->tokenize(s, " \t\r");
	n = n;
	a: array of string;
	for(; l != nil; l = tl l)
		a = addstr(a, hd l);
	return a;
}

addstr(a: array of string, s: string): array of string
{
	n := array[len a + 1] of string;
	n[0:] = a;
	n[len a] = s;
	return n;
}

uidof(href: string): string
{
	s := href;
	i := strstr(s, "?");
	if(i >= 0)
		s = s[0:i];
	i = strstr(s, "#");
	if(i >= 0)
		s = s[0:i];
	while(hassuffix(s, "/"))
		s = s[0:len s-1];
	i = len s;
	while(i > 0 && s[i-1] != '/')
		i--;
	u := s[i:];
	if(hassuffix(u, ".ics"))
		u = u[0:len u-4];
	return caldev->decuid(u);
}

hrefof(s: ref Sync, uid: string): string
{
	base := s.remote.hrefbase;
	if(!hassuffix(base, "/"))
		base += "/";
	return base + caldev->encuid(uid) + ".ics";
}

# ---- Remote: HTTP/CalDAV or a mounted caldev tree ----

Remote.sync(r: self ref Remote, token: string):
	(array of ref Caldav->Change, string, string)
{
	if(r.kind == 0)
		return r.client.sync(token);
	if(r.kind == 2){
		if(r.raisesync > 0){
			r.raisesync--;
			raise "stub transport";
		}
		return (r.changes, "stub", nil);
	}
	(ents, err) := nineplist(r.mnt);
	if(err != nil)
		return (nil, "", "offline: " + err);
	tok := "";
	for(i := 0; i < len ents; i++)
		tok += caldev->encuid(ents[i].uid) + ":" + ents[i].etag + ";";
	out: array of ref Caldav->Change;
	if(token == tok)
		return (nil, tok, nil);
	old := tokenuids(token);
	for(i = 0; i < len old; i++){
		found := 0;
		for(j := 0; j < len ents; j++)
			if(ents[j].uid == old[i])
				found = 1;
		if(!found)
			out = addchange(out, ref Caldav->Change(r.hrefbase +
				caldev->encuid(old[i]) + ".ics", "", 1));
	}
	for(i = 0; i < len ents; i++)
		out = addchange(out, ref Caldav->Change(r.hrefbase +
			caldev->encuid(ents[i].uid) + ".ics", ents[i].etag, 0));
	return (out, tok, nil);
}

Remote.multiget(r: self ref Remote, hrefs: array of string):
	(array of ref Caldav->Item, string)
{
	if(r.kind == 0)
		return r.client.multiget(hrefs);
	if(r.kind == 2){
		if(r.failmultiget > 0){
			r.failmultiget--;
			return (nil, "offline: injected");
		}
		out: array of ref Caldav->Item;
		for(i := 0; i < len hrefs; i++){
			(it, e) := r.get(hrefs[i]);
			if(e == nil)
				out = additem(out, it);
		}
		return (out, nil);
	}
	out: array of ref Caldav->Item;
	for(i := 0; i < len hrefs; i++){
		(it, e) := r.get(hrefs[i]);
		if(e == nil)
			out = additem(out, it);
	}
	return (out, nil);
}

Remote.get(r: self ref Remote, href: string): (ref Caldav->Item, string)
{
	if(r.kind == 0)
		return r.client.get(href);
	if(r.kind == 2){
		if(r.raiseget > 0){
			r.raiseget--;
			raise "stub transport";
		}
		for(i := 0; i < len r.items; i++)
			if(r.items[i] != nil && r.items[i].href == href)
				return (r.items[i], nil);
		return (nil, "storage: 404");
	}
	uid := uidof(href);
	base := r.mnt;
	if(!hassuffix(base, "/"))
		base += "/";
	(d, e) := readwhole(base + caldev->encuid(uid) + ".ics");
	if(e != nil)
		return (nil, "storage: 404");
	(ed, ee) := readwhole(base + caldev->encuid(uid) + ".etag");
	if(ee != nil)
		return (nil, "storage: 404");
	return (ref Caldav->Item(href, trim(string ed), d), nil);
}

Remote.put(r: self ref Remote, href: string, data: array of byte,
	   ifmatch: string): (string, string)
{
	if(r.kind == 0)
		return r.client.put(href, data, ifmatch);
	if(r.kind == 2){
		r.puts++;
		if(r.raiseput > 0){
			r.raiseput--;
			raise "stub transport";
		}
		if(r.failput > 0){
			r.failput--;
			return ("", "offline: injected");
		}
		return ("stub-etag", nil);
	}
	uid := uidof(href);
	base := r.mnt;
	if(!hassuffix(base, "/"))
		base += "/";
	enc := caldev->encuid(uid);
	lock := base + enc + ".lock";
	fd := sys->create(lock, Sys->OWRITE|Sys->OEXCL, 8r666);
	if(fd == nil)
		return ("", "conflict: lock held");
	fd = nil;
	cur := "";
	(cd, ce) := readwhole(base + enc + ".etag");
	if(ce == nil)
		cur = trim(string cd);
	if(ifmatch == "*" && cur != ""){
		sys->remove(lock);
		return ("", "conflict: exists");
	}
	if(ifmatch != "" && ifmatch != "*" && ifmatch != cur){
		sys->remove(lock);
		return ("", "conflict: etag");
	}
	wfd := sys->create(base + enc + ".ics", Sys->OWRITE, 8r666);
	if(wfd == nil){
		sys->remove(lock);
		return ("", "offline: " + sys->sprint("%r"));
	}
	n := sys->write(wfd, data, len data);
	wfd = nil;
	sys->remove(lock);
	if(n != len data)
		return ("", "offline: short write");
	(ed, _) := readwhole(base + enc + ".etag");
	return (trim(string ed), nil);
}

Remote.delete(r: self ref Remote, href, ifmatch: string): string
{
	if(r.kind == 0)
		return r.client.delete(href, ifmatch);
	if(r.kind == 2)
		return nil;
	uid := uidof(href);
	base := r.mnt;
	if(!hassuffix(base, "/"))
		base += "/";
	enc := caldev->encuid(uid);
	lock := base + enc + ".lock";
	fd := sys->create(lock, Sys->OWRITE|Sys->OEXCL, 8r666);
	if(fd == nil)
		return "conflict: lock held";
	fd = nil;
	cur := "";
	(cd, ce) := readwhole(base + enc + ".etag");
	if(ce == nil)
		cur = trim(string cd);
	if(ifmatch != "" && ifmatch != "*" && ifmatch != cur){
		sys->remove(lock);
		return "conflict: etag";
	}
	if(sys->remove(base + enc + ".ics") < 0){
		sys->remove(lock);
		return "storage: 404";
	}
	sys->remove(lock);
	return nil;
}

Ent9: adt { uid, etag: string; };

nineplist(mnt: string): (array of Ent9, string)
{
	base := mnt;
	if(!hassuffix(base, "/"))
		base += "/";
	fd := sys->open(base, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("%r"));
	out: array of Ent9;
	for(;;){
		(n, dirs) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++){
			name := dirs[i].name;
			if(len name <= 4 || !hassuffix(name, ".ics"))
				continue;
			uid := caldev->decuid(name[0:len name-4]);
			(ed, e) := readwhole(base + name[0:len name-4] + ".etag");
			if(e != nil)
				continue;
			nv := array[len out + 1] of Ent9;
			nv[0:] = out;
			nv[len out] = Ent9(uid, trim(string ed));
			out = nv;
		}
	}
	fd = nil;
	return (out, nil);
}

tokenuids(token: string): array of string
{
	out: array of string;
	for(;;){
		i := strstr(token, ";");
		if(i < 0){
			if(token != ""){
				j := strstr(token, ":");
				if(j >= 0)
					out = addstr(out, caldev->decuid(token[0:j]));
			}
			break;
		}
		part := token[0:i];
		token = token[i+1:];
		j := strstr(part, ":");
		if(j >= 0)
			out = addstr(out, caldev->decuid(part[0:j]));
	}
	return out;
}

addchange(a: array of ref Caldav->Change, c: ref Caldav->Change):
	array of ref Caldav->Change
{
	n := array[len a + 1] of ref Caldav->Change;
	n[0:] = a;
	n[len a] = c;
	return n;
}

additem(a: array of ref Caldav->Item, c: ref Caldav->Item):
	array of ref Caldav->Item
{
	n := array[len a + 1] of ref Caldav->Item;
	n[0:] = a;
	n[len a] = c;
	return n;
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

finditem(a: array of ref Item, href: string): ref Item
{
	uid := uidof(href);
	for(i := 0; i < len a; i++)
		if(a[i] != nil && uidof(a[i].href) == uid)
			return a[i];
	return nil;
}

statepath(s: ref Sync): string
{
	return s.store.st.root + "/federation/" + s.name + "/state";
}

baseetag(s: ref Sync, uid: string): string
{
	for(l := s.base; l != nil; l = tl l)
		if((hd l).t0 == uid)
			return (hd l).t1;
	return "";
}

setbase(s: ref Sync, uid, etag: string)
{
	n: list of (string, string);
	for(l := s.base; l != nil; l = tl l)
		if((hd l).t0 != uid)
			n = hd l :: n;
	n = (uid, etag) :: n;
	s.base = n;
}

dropbase(s: ref Sync, uid: string)
{
	n: list of (string, string);
	for(l := s.base; l != nil; l = tl l)
		if((hd l).t0 != uid)
			n = hd l :: n;
	s.base = n;
}

# Keep the losing local body; the caller has already counted the
# conflict.  tag makes the name unique within a run.
saveloser(s: ref Sync, uid: string, data: array of byte, tag: big): string
{
	if(data == nil)
		return nil;
	dir := s.store.st.root + "/federation/conflict/" + s.name;
	ensuredir(s.store.st.root + "/federation");
	ensuredir(s.store.st.root + "/federation/conflict");
	ensuredir(dir);
	name := dir + "/" + caldev->encuid(uid) + "." + string tag + ".ics";
	return writewhole(name, data);
}

outboxdir(s: ref Sync): string
{
	dir := s.store.st.root + "/federation/outbox/" + s.name;
	ensuredir(s.store.st.root + "/federation");
	ensuredir(s.store.st.root + "/federation/outbox");
	ensuredir(dir);
	return dir;
}

# A record is a header line "put|delete <encuid> <ifmatch>" and, for
# put, the body after the newline.
saveoutbox(s: ref Sync, uid, op, ifmatch: string, body: array of byte,
	   tag: int): string
{
	dir := outboxdir(s);
	head := op + " " + caldev->encuid(uid) + " " + ifmatch + "\n";
	a := array[len head + len body] of byte;
	a[0:] = array of byte head;
	a[len head:] = body;
	name := dir + "/" + nowstr() + "-" + string tag + "-" +
		caldev->encuid(uid) + ".op";
	return writewhole(name, a);
}

readoutbox(path: string): (string, string, string, array of byte, string)
{
	(data, err) := readwhole(path);
	if(err != nil)
		return ("", "", "", nil, err);
	s := string data;
	i := strstr(s, "\n");
	if(i < 0)
		return ("", "", "", nil, "parse: outbox header");
	f := fields(s[0:i]);
	if(len f < 3)
		return ("", "", "", nil, "parse: outbox header");
	return (f[0], caldev->decuid(f[1]), f[2], data[i+1:], nil);
}

outboxlist(dir: string): array of string
{
	fd := sys->open(dir, Sys->OREAD);
	if(fd == nil)
		return nil;
	a: array of string;
	for(;;){
		(n, dirs) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++){
			name := dirs[i].name;
			# insertion sort by name
			j := len a;
			nb := array[len a + 1] of string;
			nb[0:] = a;
			for(; j > 0 && nb[j-1] > name; j--)
				nb[j] = nb[j-1];
			nb[j] = name;
			a = nb;
		}
	}
	fd = nil;
	return a;
}

replay(s: ref Sync, r: ref Result, head0: big): string
{
	dir := outboxdir(s);
	names := outboxlist(dir);
	for(i := 0; i < len names; i++){
		path := dir + "/" + names[i];
		(op, uid, ifmatch, body, e) := readoutbox(path);
		if(e != nil)
			return e;
		if(op == "put"){
			(etag, perr) := s.remote.put(hrefof(s, uid), body, ifmatch);
			if(perr == nil){
				setbase(s, uid, etag);
				r.pushed++;
				sys->remove(path);
				continue;
			}
			if(caldav->errclass(perr) != caldav->Econflict)
				return perr;
			saveloser(s, uid, body, head0);
			(it, gerr) := s.remote.get(hrefof(s, uid));
			if(gerr == nil && it != nil){
				werr: string;
				ne: ref Entry;
				(ne, werr) = caldev->write(s.store, s.coll, uid, it.data);
				if(ne == nil)
					return "storage: write";
				if(werr != nil)
					return werr;
				setbase(s, uid, it.etag);
			}else if(caldav->errclass(gerr) == caldav->Estorage)
				dropbase(s, uid);
			else
				return gerr;
			r.conflicts++;
			sys->remove(path);
			continue;
		}
		if(op == "delete"){
			derr := s.remote.delete(hrefof(s, uid), ifmatch);
			if(derr == nil){
				dropbase(s, uid);
				r.deleted++;
				sys->remove(path);
				continue;
			}
			if(caldav->errclass(derr) != caldav->Econflict)
				return derr;
			(it, gerr) := s.remote.get(hrefof(s, uid));
			if(gerr == nil && it != nil){
				werr: string;
				ne: ref Entry;
				(ne, werr) = caldev->write(s.store, s.coll, uid, it.data);
				if(ne == nil)
					return "storage: write";
				if(werr != nil)
					return werr;
				setbase(s, uid, it.etag);
			}else if(caldav->errclass(gerr) == caldav->Estorage)
				dropbase(s, uid);
			else
				return gerr;
			r.conflicts++;
			sys->remove(path);
			continue;
		}
		return "parse: outbox op";
	}
	return nil;
}

loadstate(s: ref Sync)
{
	(data, err) := readwhole(statepath(s));
	if(err != nil || data == nil)
		return;
	(nl, lines) := sys->tokenize(string data, "\n");
	nl = nl;
	for(; lines != nil; lines = tl lines){
		f := fields(hd lines);
		if(len f < 2)
			continue;
		case f[0] {
		"token" => s.token = f[1];
		"cursor" => s.cursor = big f[1];
		"base" =>
			if(len f >= 3)
				setbase(s, caldev->decuid(f[1]), f[2]);
		}
	}
}

savestate(s: ref Sync): string
{
	buf := "token " + s.token + "\n" + "cursor " + string s.cursor + "\n";
	for(l := s.base; l != nil; l = tl l)
		buf += "base " + caldev->encuid((hd l).t0) + " " + (hd l).t1 + "\n";
	return writewhole(statepath(s), array of byte buf);
}

nowstr(): string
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

logrun(s: ref Sync, r: ref Result)
{
	line := nowstr() + " pulled=" + string r.pulled + " pushed=" + string r.pushed +
		" deleted=" + string r.deleted + " removed=" + string r.removed +
		" conflicts=" + string r.conflicts + "\n";
	appendfile(s.store.st.root + "/federation/" + s.name + "/log", array of byte line);
}

open(st: ref Store, cl: ref Client, name, coll: string): (ref Sync, string)
{
	sys = load Sys Sys->PATH;
	caldev = load Caldev Caldev->PATH;
	caldav = load Caldav Caldav->PATH;
	if(sys == nil || caldev == nil || caldav == nil)
		return (nil, "proto: missing module");
	# An adt method runs in the instance the caller loaded, so this
	# instance needs its own webclient too.
	(dc, derr) := caldav->open(cl.col, cl.cred, cl.ms);
	dc = dc;
	if(derr != nil)
		return (nil, derr);
	if(st == nil || cl == nil)
		return (nil, "proto: no store or client");
	if(!validname(name) || !validname(coll))
		return (nil, "parse: bad federation or collection name");
	if(st.st == nil || st.st.root == "")
		return (nil, "proto: store has no root");
	# This load has its own Caldev instance; initstore is what loads its
	# modules and state, so call it before using the caller's Store.
	(dummy, ierr) := caldev->initstore(st.st.root);
	dummy = dummy;
	if(ierr != nil)
		return (nil, ierr);
	root := st.st.root + "/federation";
	ensuredir(root);
	ensuredir(root + "/conflict");
	ensuredir(root + "/" + name);
	s := ref Sync(st, ref Remote(0, cl, nil, cl.col.url, nil, nil, 0, 0, 0, 0, 0, 0), name, coll,
		"", big 0, nil);
	loadstate(s);
	return (s, nil);
}

opennine(st: ref Store, mnt: string, name, coll: string): (ref Sync, string)
{
	sys = load Sys Sys->PATH;
	caldev = load Caldev Caldev->PATH;
	caldav = load Caldav Caldav->PATH;
	if(sys == nil || caldev == nil)
		return (nil, "proto: missing module");
	if(st == nil || mnt == nil || mnt == "")
		return (nil, "proto: no store or mount");
	if(!validname(name) || !validname(coll))
		return (nil, "parse: bad federation or collection name");
	if(st.st == nil || st.st.root == "")
		return (nil, "proto: store has no root");
	(dummy, ierr) := caldev->initstore(st.st.root);
	dummy = dummy;
	if(ierr != nil)
		return (nil, ierr);
	root := st.st.root + "/federation";
	ensuredir(root);
	ensuredir(root + "/conflict");
	ensuredir(root + "/" + name);
	base := mnt;
	if(!hassuffix(base, "/"))
		base += "/";
	s := ref Sync(st, ref Remote(1, nil, base, base, nil, nil, 0, 0, 0, 0, 0, 0), name, coll,
		"", big 0, nil);
	loadstate(s);
	return (s, nil);
}

openremote(st: ref Store, rem: ref Remote, name, coll: string): (ref Sync, string)
{
	sys = load Sys Sys->PATH;
	caldev = load Caldev Caldev->PATH;
	caldav = load Caldav Caldav->PATH;
	if(sys == nil || caldev == nil)
		return (nil, "proto: missing module");
	if(st == nil || rem == nil)
		return (nil, "proto: no store or remote");
	if(!validname(name) || !validname(coll))
		return (nil, "parse: bad federation or collection name");
	if(st.st == nil || st.st.root == "")
		return (nil, "proto: store has no root");
	(dummy, ierr) := caldev->initstore(st.st.root);
	dummy = dummy;
	if(ierr != nil)
		return (nil, ierr);
	root := st.st.root + "/federation";
	ensuredir(root);
	ensuredir(root + "/conflict");
	ensuredir(root + "/" + name);
	s := ref Sync(st, rem, name, coll, "", big 0, nil);
	loadstate(s);
	return (s, nil);
}

# A Remote that raised is a transport failure: save the local changes
# since the cursor so the next run can replay them.  Used only when the
# outbox is empty, so a repeated failure does not duplicate records.
outboxchanges(s: ref Sync, head0: big): string
{
	if(outboxlist(outboxdir(s)) != nil)
		return nil;
	(ch, e) := caldev->changes(s.store, s.coll, s.cursor);
	if(e != nil)
		return e;
	for(i := 0; i < len ch; i++){
		uid := ch[i].uid;
		be := baseetag(s, uid);
		if(ch[i].deleted){
			if(be != "")
				saveoutbox(s, uid, "delete", be, nil, i);
			continue;
		}
		le: ref Entry;
		(le, e) = caldev->lookup(s.store, s.coll, uid);
		if(le == nil || le.etag != ch[i].etag || (be != "" && be == le.etag))
			continue;
		d: array of byte;
		(d, e) = caldev->read(s.store, s.coll, uid);
		if(e != nil)
			continue;
		im := be;
		if(im == "")
			im = "*";
		saveoutbox(s, uid, "put", im, d, i);
	}
	return nil;
}

run(s: ref Sync): (ref Result, string)
{
	st := s.store;
	err := caldev->reload(st);
	if(err != nil)
		return (nil, err);
	head0 := caldev->head(st);
	r := ref Result(0, 0, 0, 0, 0, s.token);
	hadout := outboxlist(outboxdir(s));
	if((oerr := replay(s, r, head0)) != nil)
		return (nil, oerr);
	# If an outbox existed, the failed run's changes are now either
	# pushed or replayed; do not push them again.  Otherwise the cursor
	# must stay where it was so this run's local changes are pushed.
	if(hadout != nil)
		s.cursor = head0;
	changes: array of ref Caldev->Change;
	(changes, err) = caldev->changes(st, s.coll, s.cursor);
	if(err != nil)
		return (nil, err);

	# ---- pull: fetch the bodies first, then apply them, so a
	# transport failure leaves the token where it was.
	rc: array of ref Caldav->Change;
	ntok, serr: string;
	{
		(rc, ntok, serr) = s.remote.sync(s.token);
		if(serr != nil && caldav != nil &&
		   caldav->errclass(serr) == caldav->Eparse)
			(rc, ntok, serr) = s.remote.sync("");
	} exception e {
	"*" =>
		outboxchanges(s, head0);
		return (nil, "offline: " + e);
	}
	if(serr != nil){
		outboxchanges(s, head0);
		return (nil, serr);
	}
	nf := 0;
	i: int;
	for(i = 0; i < len rc; i++)
		if(rc[i].deleted == 0)
			nf++;
	hrefs := array[nf] of string;
	k := 0;
	for(i = 0; i < len rc; i++)
		if(rc[i].deleted == 0){
			hrefs[k] = rc[i].href;
			k++;
		}
	items: array of ref Item;
	if(nf > 0){
		ierr: string;
		{
			(items, ierr) = s.remote.multiget(hrefs);
		} exception e {
		"*" =>
			outboxchanges(s, head0);
			return (nil, "offline: " + e);
		}
		if(ierr != nil){
			outboxchanges(s, head0);
			return (nil, ierr);
		}
	}
	# Stage every downloaded body before changing the published tree.
	tmpdir := s.store.st.root + "/federation/tmp/" + s.name;
	ensuredir(s.store.st.root + "/federation");
	ensuredir(s.store.st.root + "/federation/tmp");
	ensuredir(tmpdir);
	for(i = 0; i < len items; i++)
		if(items[i] != nil){
			se := writewhole(tmpdir + "/" + caldev->encuid(uidof(items[i].href)),
				items[i].data);
			if(se != nil)
				return (nil, "storage: " + se);
		}
	it: ref Item;
	le: ref Entry;
	ch: ref Caldav->Change;
	d: array of byte;
	lerr, derr, werr, gerr: string;
	rmseq: big;
	wentry: ref Entry;
	for(i = 0; i < len rc; i++){
		ch = rc[i];
		uid := uidof(ch.href);
		(le, lerr) = caldev->lookup(st, s.coll, uid);
		if(ch.deleted){
			if(le != nil){
				be := baseetag(s, uid);
				if(be == "" || le.etag != be){
					(d, derr) = caldev->read(st, s.coll, uid);
					saveloser(s, uid, d, head0);
					r.conflicts++;
				}
				(rmseq, derr) = caldev->remove(st, s.coll, uid);
				if(derr != nil)
					return (nil, derr);
				r.removed++;
			}
			dropbase(s, uid);
			continue;
		}
		it = finditem(items, ch.href);
		if(it == nil){
			if(le != nil){
				be := baseetag(s, uid);
				if(be == "" || le.etag != be){
					(d, derr) = caldev->read(st, s.coll, uid);
					saveloser(s, uid, d, head0);
					r.conflicts++;
				}
				(rmseq, derr) = caldev->remove(st, s.coll, uid);
				if(derr != nil)
					return (nil, derr);
				r.removed++;
			}
			dropbase(s, uid);
			continue;
		}
		if(le != nil && le.etag == it.etag){
			setbase(s, uid, it.etag);
			continue;
		}
		if(le != nil){
			be := baseetag(s, uid);
			if(be == "" || le.etag != be){
				(d, derr) = caldev->read(st, s.coll, uid);
				saveloser(s, uid, d, head0);
				r.conflicts++;
			}
		}
		(wentry, werr) = caldev->write(st, s.coll, uid, it.data);
		if(werr != nil)
			return (nil, werr);
		setbase(s, uid, it.etag);
		r.pulled++;
	}
	for(i = 0; i < len items; i++)
		if(items[i] != nil)
			sys->remove(tmpdir + "/" + caldev->encuid(uidof(items[i].href)));
	s.token = ntok;
	r.token = ntok;

	# ---- push: local log records since the last run.
	lch: ref Caldev->Change;
	for(i = 0; i < len changes; i++){
		lch = changes[i];
		uid := lch.uid;
		(le, lerr) = caldev->lookup(st, s.coll, uid);
		be := baseetag(s, uid);
		if(lch.deleted){
			if(le != nil)
				continue;	# a later local write or pull brought it back
			if(be == "")
				continue;	# never reached the server
			derr = s.remote.delete(hrefof(s, uid), be);
			if(derr == nil){
				dropbase(s, uid);
				r.deleted++;
				continue;
			}
			if(caldav->errclass(derr) == caldav->Econflict){
				(it, gerr) = s.remote.get(hrefof(s, uid));
				if(gerr == nil && it != nil){
					(wentry, werr) = caldev->write(st, s.coll, uid, it.data);
					if(werr != nil)
						return (nil, werr);
					setbase(s, uid, it.etag);
				} else if(caldav->errclass(gerr) == caldav->Estorage)
					dropbase(s, uid);
				else
					return (nil, gerr);
				r.conflicts++;
				continue;
			}
			saveoutbox(s, uid, "delete", be, nil, i);
			return (nil, derr);
		}
		if(le == nil)
			continue;
		if(le.etag != lch.etag)
			continue;	# superseded by a later local change
		if(be != "" && be == le.etag)
			continue;	# already there
		(d, derr) = caldev->read(st, s.coll, uid);
		if(derr != nil)
			return (nil, derr);
		im := be;
		if(im == "")
			im = "*";
		etag, perr: string;
		{
			(etag, perr) = s.remote.put(hrefof(s, uid), d, im);
		} exception e {
		"*" =>
			outboxchanges(s, head0);
			return (nil, "offline: " + e);
		}
		if(perr == nil){
			setbase(s, uid, etag);
			r.pushed++;
			continue;
		}
		if(caldav->errclass(perr) == caldav->Econflict){
			saveloser(s, uid, d, head0);
			(it, gerr) = s.remote.get(hrefof(s, uid));
			if(gerr == nil && it != nil){
				(wentry, werr) = caldev->write(st, s.coll, uid, it.data);
				if(werr != nil)
					return (nil, werr);
				setbase(s, uid, it.etag);
			} else if(caldav->errclass(gerr) == caldav->Estorage)
				dropbase(s, uid);
			else
				return (nil, gerr);
			r.conflicts++;
			continue;
		}
		saveoutbox(s, uid, "put", im, d, i);
		return (nil, perr);
	}

	s.cursor = caldev->head(st);
	err = savestate(s);
	if(err != nil)
		return (nil, err);
	logrun(s, r);
	return (r, nil);
}
