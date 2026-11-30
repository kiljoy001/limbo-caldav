implement Caldev;

include "sys.m";
	sys: Sys;

include "daytime.m";
	daytime: Daytime;

include "keyring.m";
	keyring: Keyring;

include "caldev.m";

root: string;
lastseq: big;
live: list of ref Entry;

MaxObject: con 10*1024*1024;
MaxName: con 255;

validname(s: string): int
{
	if(len s == 0 || len s > MaxName)
		return 0;
	if(s == "." || s == ".." || s[0] == '.')
		return 0;
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c == '/' || c == 0 || c < 32 || c == 127)
			return 0;
	}
	return 1;
}

validpair(coll, uid: string): string
{
	if(!validname(coll))
		return "caldev: bad collection name";
	if(!validname(uid))
		return "caldev: bad uid";
	return nil;
}
LockStale: con 600;

initstore(r: string): (ref Store, string)
{
	sys = load Sys Sys->PATH;
	daytime = load Daytime Daytime->PATH;
	keyring = load Keyring Keyring->PATH;
	if(daytime == nil || keyring == nil)
		return (nil, "caldev: missing module");
	root = r;
	while(len root > 0 && root[len root-1] == '/')
		root = root[0:len root-1];
	ensuredir(root);
	ensuredir(root + "/objects");
	ensuredir(root + "/collections");
	s := ref Store(root);
	return (s, reload(s));
}

ensuredir(path: string)
{
	if(sys->open(path, Sys->OREAD) != nil)
		return;
	sys->create(path, Sys->OREAD, 8r777 | Sys->DMDIR);
}

readfile(path: string): (array of byte, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("%r"));
	(ok, d) := sys->fstat(fd);
	if(ok < 0)
		return (nil, sys->sprint("%r"));
	buf := array[int d.length] of byte;
	n := 0;
	while(n < len buf){
		m := sys->read(fd, buf[n:], len buf - n);
		if(m <= 0)
			break;
		n += m;
	}
	if(n != len buf)
		return (nil, "short read");
	return (buf, nil);
}

writefile(path: string, data: array of byte): string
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
	sys->fwstat(fd, sys->nulldir);
	fd = nil;
	return nil;
}

appendrecord(rec: string): string
{
	path := root + "/index.log";
	data: array of byte;
	(old, oerr) := readfile(path);
	if(oerr == nil && len old > 0 && old[len old-1] != byte '\n')
		data = array of byte ("\n" + rec);
	else
		data = array of byte rec;
	return appendfile(path, data);
}

appendfile(path: string, data: array of byte): string
{
	fd := sys->open(path, Sys->OWRITE);
	if(fd == nil)
		fd = sys->create(path, Sys->OWRITE, 8r666);
	if(fd == nil)
		return sys->sprint("%r");
	sys->seek(fd, big 0, Sys->SEEKEND);
	n := 0;
	while(n < len data){
		m := sys->write(fd, data[n:], len data - n);
		if(m <= 0){
			fd = nil;
			return sys->sprint("%r");
		}
		n += m;
	}
	sys->fwstat(fd, sys->nulldir);
	fd = nil;
	return nil;
}

hex(d: array of byte): string
{
	h := "0123456789abcdef";
	s := "";
	for(i := 0; i < len d; i++)
		s += h[(int d[i] >> 4) & 15:][0:1] + h[int d[i] & 15:][0:1];
	return s;
}

sha(data: array of byte): string
{
	d := array[Keyring->SHA256dlen] of byte;
	keyring->sha256(data, len data, d, nil);
	return hex(d);
}

now(): big
{
	return big daytime->now();
}

# first UID: line in an iCalendar object
uidof(data: array of byte): string
{
	s := string data;
	start := 0;
	for(i := 0; i <= len s; i++){
		if(i == len s || s[i] == '\n'){
			line := s[start:i];
			if(len line > 0 && line[len line-1] == '\r')
				line = line[0:len line-1];
			if(len line >= 4 && line[0:4] == "UID:")
				return line[4:];
			start = i+1;
		}
	}
	return nil;
}

split(s: string, sep: string): array of string
{
	a: array of string;
	last := 0;
	for(i := 0; i <= len s; i++){
		if(i == len s || s[i] == sep[0]){
			a = addstr(a, s[last:i]);
			last = i+1;
		}
	}
	return a;
}

addstr(a: array of string, s: string): array of string
{
	n := array[len a + 1] of string;
	n[0:] = a;
	n[len a] = s;
	return n;
}

addentry(a: array of ref Entry, e: ref Entry): array of ref Entry
{
	n := array[len a + 1] of ref Entry;
	n[0:] = a;
	n[len a] = e;
	return n;
}

addchange(a: array of ref Change, c: ref Change): array of ref Change
{
	n := array[len a + 1] of ref Change;
	n[0:] = a;
	n[len a] = c;
	return n;
}

# Complete lines only: a final line without '\n' is a torn append.
loglines(): array of string
{
	(data, err) := readfile(root + "/index.log");
	if(err != nil)
		return nil;
	s := string data;
	a: array of string;
	start := 0;
	for(i := 0; i < len s; i++)
		if(s[i] == '\n'){
			a = addstr(a, s[start:i]);
			start = i+1;
		}
	# bytes after the last newline are a torn record; ignore
	return a;
}

delentry(coll, uid: string)
{
	nl: list of ref Entry;
	for(l := live; l != nil; l = tl l)
		if((hd l).collection != coll || (hd l).uid != uid)
			nl = hd l :: nl;
	live = nl;
}

applyput(coll, uid: string, seq: big, mtime: big, hash: string, size: int)
{
	delentry(coll, uid);
	live = ref Entry(coll, uid, "\"" + hash + "\"", seq, mtime, size) :: live;
	if(seq > lastseq)
		lastseq = seq;
}

applydel(coll, uid: string, seq: big)
{
	delentry(coll, uid);
	if(seq > lastseq)
		lastseq = seq;
}

applymeta(seq: big)
{
	if(seq > lastseq)
		lastseq = seq;
}

reload(s: ref Store): string
{
	if(s == nil)
		return "caldev: nil store";
	root = s.root;
	live = nil;
	lastseq = big 0;
	lines := loglines();
	for(i := 0; i < len lines; i++){
		f := split(lines[i], " ");
		if(len f == 0)
			continue;
		case f[0] {
		"put" =>
			if(len f != 7)
				continue;
			applyput(f[1], f[2], big f[3], big f[4], f[5], int f[6]);
		"del" =>
			if(len f != 5)
				continue;
			applydel(f[1], f[2], big f[3]);
		"meta" =>
			if(len f != 4)
				continue;
			applymeta(big f[2]);
		}
	}
	return nil;
}

head(s: ref Store): big
{
	return lastseq;
}

lookup(s: ref Store, coll, uid: string): (ref Entry, string)
{
	err: string;
	err = validpair(coll, uid);
	if(err != nil)
		return (nil, err);
	for(l := live; l != nil; l = tl l){
		e := hd l;
		if(e.collection == coll && e.uid == uid)
			return (e, nil);
	}
	return (nil, "caldev: no such object");
}

ls(s: ref Store, coll: string): (array of ref Entry, string)
{
	if(!validname(coll))
		return (nil, "caldev: bad collection name");
	a: array of ref Entry;
	for(l := live; l != nil; l = tl l)
		if((hd l).collection == coll)
			a = addentry(a, hd l);
	# stable by uid
	for(i := 0; i < len a; i++)
		for(j := i+1; j < len a; j++)
			if(a[j].uid < a[i].uid){
				t := a[i]; a[i] = a[j]; a[j] = t;
			}
	return (a, nil);
}

changes(s: ref Store, coll: string, seq: big): (array of ref Change, string)
{
	if(!validname(coll))
		return (nil, "caldev: bad collection name");
	a: array of ref Change;
	lines := loglines();
	for(i := 0; i < len lines; i++){
		f := split(lines[i], " ");
		if(len f == 0)
			continue;
		case f[0] {
		"put" =>
			if(len f != 7 || f[1] != coll || big f[3] <= seq)
				continue;
			a = addchange(a, ref Change(f[1], f[2], "\"" + f[5] + "\"",
						    big f[3], big f[4], 0));
		"del" =>
			if(len f != 5 || f[1] != coll || big f[3] <= seq)
				continue;
			a = addchange(a, ref Change(f[1], f[2], "", big f[3],
						    big f[4], 1));
		}
	}
	return (a, nil);
}

objectpath(coll, uid: string, seq: big): string
{
	return root + "/objects/" + coll + "/" + uid + "/" + string seq + ".ics";
}

read(s: ref Store, coll, uid: string): (array of byte, string)
{
	terr: string;
	terr = validpair(coll, uid);
	if(terr != nil)
		return (nil, terr);
	(e, err) := lookup(s, coll, uid);
	if(e == nil)
		return (nil, err);
	(data, rerr) := readfile(objectpath(coll, uid, e.seq));
	if(rerr != nil)
		return (nil, rerr);
	if("\"" + sha(data) + "\"" != e.etag)
		return (nil, "caldev: object hash mismatch");
	return (data, nil);
}

lock(): string
{
	lp := root + "/lock";
	deadline := now() + big 30;
	for(;;){
		fd := sys->create(lp, Sys->OWRITE|Sys->OEXCL, 8r600);
		if(fd != nil){
			sys->fprint(fd, "%d %bd\n", sys->pctl(0, nil), now());
			sys->fwstat(fd, sys->nulldir);
			fd = nil;
			return nil;
		}
		# stale?
		(data, rerr) := readfile(lp);
		stale := 0;
		if(rerr == nil){
			f := split(string data, " ");
			if(len f >= 2 && now() - big f[1] > big LockStale)
				stale = 1;
		}else{
			(ok, d) := sys->stat(lp);
			if(ok >= 0 && now() - big d.mtime > big LockStale)
				stale = 1;
		}
		if(stale){
			sys->remove(lp);
			continue;
		}
		if(now() >= deadline)
			return "caldev: busy";
		sys->sleep(10);
	}
}

unlock()
{
	sys->remove(root + "/lock");
}

write(s: ref Store, coll, uid: string, data: array of byte): (ref Entry, string)
{
	terr: string;
	terr = validpair(coll, uid);
	if(terr != nil)
		return (nil, terr);
	if(len data > MaxObject)
		return (nil, "caldev: object too large");
	u := uidof(data);
	if(u == nil)
		return (nil, "caldev: no UID");
	if(!validname(u))
		return (nil, "caldev: bad uid in object");
	if(u != uid)
		return (nil, "caldev: UID does not match filename");
	err: string;
	err = lock();
	if(err != nil)
		return (nil, err);
	err = reload(s);
	if(err != nil){
		unlock();
		return (nil, err);
	}
	seq := lastseq + big 1;
	ensuredir(root + "/objects/" + coll);
	ensuredir(root + "/objects/" + coll + "/" + uid);
	path := objectpath(coll, uid, seq);
	fd := sys->create(path, Sys->OWRITE|Sys->OEXCL, 8r666);
	if(fd == nil){
		unlock();
		return (nil, "caldev: create object: "+sys->sprint("%r"));
	}
	n := 0;
	while(n < len data){
		m := sys->write(fd, data[n:], len data - n);
		if(m <= 0){
			fd = nil;
			unlock();
			return (nil, "caldev: write object: "+sys->sprint("%r"));
		}
		n += m;
	}
	sys->fwstat(fd, sys->nulldir);
	fd = nil;
	mtime := now();
	hash := sha(data);
	rec := "put " + coll + " " + uid + " " + string seq + " " +
		string mtime + " " + hash + " " + string len data + "\n";
	err = appendrecord(rec);
	if(err != nil){
		unlock();
		return (nil, "caldev: append log: "+err);
	}
	applyput(coll, uid, seq, mtime, hash, len data);
	e: ref Entry;
	(ee, eerr) := lookup(s, coll, uid);
	e = ee;
	eerr = eerr;
	unlock();
	return (e, nil);
}

remove(s: ref Store, coll, uid: string): (big, string)
{
	terr: string;
	terr = validpair(coll, uid);
	if(terr != nil)
		return (big 0, terr);
	err: string;
	err = lock();
	if(err != nil)
		return (big 0, err);
	err = reload(s);
	if(err != nil){
		unlock();
		return (big 0, err);
	}
	(e, eerr) := lookup(s, coll, uid);
	if(e == nil){
		unlock();
		return (big 0, "caldev: no such object");
	}
	seq := lastseq + big 1;
	mtime := now();
	rec := "del " + coll + " " + uid + " " + string seq + " " +
		string mtime + "\n";
	err = appendrecord(rec);
	if(err != nil){
		unlock();
		return (big 0, "caldev: append log: "+err);
	}
	applydel(coll, uid, seq);
	unlock();
	return (seq, nil);
}

metapath(coll: string): string
{
	return root + "/collections/" + coll + "/meta";
}

meta(s: ref Store, coll: string): (ref Meta, string)
{
	if(!validname(coll))
		return (nil, "caldev: bad collection name");
	m := ref Meta(nil, nil, nil, nil, nil, nil);
	(data, err) := readfile(metapath(coll));
	if(err != nil)
		return (m, nil);
	text := string data;
	for(i := 0; i < len text;){
		j := i;
		while(j < len text && text[j] != '\n')
			j++;
		line := text[i:j];
		i = j+1;
		eq := -1;
		for(q := 0; q < len line; q++)
			if(line[q] == '='){
				eq = q;
				break;
			}
		if(eq < 0)
			continue;
		key := line[0:eq];
		v := line[eq+1:];
		case key {
		"displayname" => m.displayname = v;
		"description" => m.description = v;
		"color" => m.color = v;
		"order" => m.order = v;
		"timezone" => m.timezone = v;
		"comps" =>
			if(v != ""){
				a := split(v, ",");
				for(q := len a - 1; q >= 0; q--)
					m.comps = a[q] :: m.comps;
			}
		}
	}
	return (m, nil);
}

setmeta(s: ref Store, coll: string, m: ref Meta): string
{
	if(!validname(coll))
		return "caldev: bad collection name";
	err: string;
	err = lock();
	if(err != nil)
		return err;
	err = reload(s);
	if(err != nil){
		unlock();
		return err;
	}
	ensuredir(root + "/collections/" + coll);
	text := "";
	if(m.displayname != nil)
		text += "displayname=" + m.displayname + "\n";
	if(m.description != nil)
		text += "description=" + m.description + "\n";
	if(m.color != nil)
		text += "color=" + m.color + "\n";
	if(m.order != nil)
		text += "order=" + m.order + "\n";
	if(m.timezone != nil)
		text += "timezone=" + m.timezone + "\n";
	if(m.comps != nil){
		cs := "";
		for(l := m.comps; l != nil; l = tl l){
			if(cs != "")
				cs += ",";
			cs += hd l;
		}
		text += "comps=" + cs + "\n";
	}
	err = writefile(metapath(coll), array of byte text);
	if(err != nil){
		unlock();
		return "caldev: meta: "+err;
	}
	seq := lastseq + big 1;
	rec := "meta " + coll + " " + string seq + " " + string now() + "\n";
	err = appendrecord(rec);
	if(err != nil){
		unlock();
		return "caldev: append log: "+err;
	}
	applymeta(seq);
	unlock();
	return nil;
}

compact(s: ref Store): string
{
	return "caldev: compact not implemented";
}

gc(s: ref Store, grace: big): string
{
	return "caldev: gc not implemented";
}

index(s: ref Store): array of byte
{
	return nil;
}

day(s: ref Store, date: string): array of byte
{
	return nil;
}

status(s: ref Store): string
{
	return nil;
}

dayjson(s: ref Store, date: string): array of byte
{
	return nil;
}

range(s: ref Store, from, t1: string): array of byte
{
	return nil;
}

taskindex(s: ref Store): array of byte
{
	return nil;
}
