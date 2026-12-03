implement Caldev;

include "sys.m";
	sys: Sys;

include "daytime.m";
	daytime: Daytime;

include "keyring.m";
	keyring: Keyring;

include "icalendar.m";
	ical: Icalendar;
	Comp, Prop: import ical;
	DkDate: import ical;

include "caldev.m";

tz: Tz;

Zone: import tz;
Ev: adt {
	date:	string;
	clock:	string;
	summary:	string;
	location:	string;
	allday:	int;
	start:	big;
	end:	big;
	uid:	string;
	status:	string;
};

MaxObject: con 10*1024*1024;

pad2(n: int): string
{
	if(n < 10)
		return "0" + string n;
	return string n;
}

curday(): string
{
	tm := daytime->local(daytime->now());
	return string (tm.year+1900) + "-" + pad2(tm.mon+1) + "-" + pad2(tm.mday);
}

setday(s: ref Store, day: string): string
{
	if(len day != 10 || day[4] != '-' || day[7] != '-')
		return "caldev: bad date";
	for(i := 0; i < len day; i++)
		if(i != 4 && i != 7 && (day[i] < '0' || day[i] > '9'))
			return "caldev: bad date";
	s.st.today = day;
	return nil;
}

setdisplay(s: ref Store, names: array of string): string
{
	for(i := 0; i < len names; i++){
		if(!validname(names[i]))
			return "caldev: bad collection name";
		found := 0;
		cs := collections(s);
		for(j := 0; j < len cs; j++)
			if(cs[j] == names[i])
				found = 1;
		if(!found)
			return "caldev: no collection " + names[i];
	}
	s.st.shown = names;
	return nil;
}

display(s: ref Store): array of string
{
	return s.st.shown;
}

collections(s: ref Store): array of string
{
	# Objects make a collection, and so does metadata: an empty
	# collection created by setmeta is still a collection.
	a := readdirnames(s.st.root + "/objects");
	b := readdirnames(s.st.root + "/collections");
	n: array of string;
	for(i := 0; i < len a; i++)
		if(validname(a[i]))
			n = addstr(n, a[i]);
	for(i = 0; i < len b; i++)
		if(validname(b[i])){
			found := 0;
			for(j := 0; j < len n; j++)
				if(n[j] == b[i])
					found = 1;
			if(!found)
				n = addstr(n, b[i]);
		}
	for(i = 0; i < len n; i++)
		for(j := i+1; j < len n; j++)
			if(n[j] < n[i]){
				t := n[i]; n[i] = n[j]; n[j] = t;
			}
	return n;
}
MaxName: con 255;
LockStale: con 600;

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

Hex: con "0123456789ABCDEF";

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

unreserved(c: int): int
{
	return c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' ||
		c >= '0' && c <= '9' || c == '_' || c == '-';
}

# Object directory and tree names carry UIDs percent-encoded, so a UID
# may hold '/', spaces, '%' and non-ASCII.  Only unreserved bytes stay
# literal; '.' is encoded because it is a path special.
encuid(uid: string): string
{
	b := array of byte uid;
	out := "";
	for(i := 0; i < len b; i++){
		c := int b[i];
		if(unreserved(c))
			out += string b[i:i+1];
		else
			out += "%" + Hex[(c >> 4) & 15:][0:1] + Hex[c & 15:][0:1];
	}
	return out;
}

decuid(name: string): string
{
	b := array of byte name;
	out := array[len b + 1] of byte;
	n := 0;
	i := 0;
	while(i < len b){
		if(b[i] == byte '%' && i+2 < len b){
			hi := hexval(int b[i+1]);
			lo := hexval(int b[i+2]);
			if(hi >= 0 && lo >= 0){
				out[n] = byte ((hi << 4) | lo);
				n++;
				i += 3;
				continue;
			}
		}
		out[n] = b[i];
		n++;
		i++;
	}
	return string out[0:n];
}

validuid(uid: string): int
{
	if(len uid == 0)
		return 0;
	if(len encuid(uid) > MaxName)
		return 0;
	b := array of byte uid;
	for(i := 0; i < len b; i++){
		c := int b[i];
		if(c == 0 || c < 32 || c == 127)
			return 0;
	}
	return 1;
}

validpair(coll, uid: string): string
{
	if(!validname(coll))
		return "caldev: bad collection name";
	if(!validuid(uid))
		return "caldev: bad uid";
	return nil;
}
initstore(r: string): (ref Store, string)
{
	sys = load Sys Sys->PATH;
	daytime = load Daytime Daytime->PATH;
	keyring = load Keyring Keyring->PATH;
	ical = load Icalendar Icalendar->PATH;
	tz = load Tz Tz->PATH;
	if(daytime == nil || keyring == nil || ical == nil || tz == nil)
		return (nil, "caldev: missing module");
	root := r;
	while(len root > 0 && root[len root-1] == '/')
		root = root[0:len root-1];
	ensuredir(root);
	ensuredir(root + "/objects");
	ensuredir(root + "/collections");
	st := ref State(root, big 0, big 0, curday(), nil, nil);
	s := ref Store(root, st);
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

appendrecord(st: ref State, rec: string): string
{
	path := st.root + "/index.log";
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
loglines(st: ref State): array of string
{
	(data, err) := readfile(st.root + "/index.log");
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

delentry(st: ref State, coll, uid: string)
{
	nl: list of ref Entry;
	for(l := st.live; l != nil; l = tl l)
		if((hd l).collection != coll || (hd l).uid != uid)
			nl = hd l :: nl;
	st.live = nl;
}

applyput(st: ref State, coll, uid: string, seq: big, mtime: big, hash: string, size: int)
{
	delentry(st, coll, uid);
	st.live = ref Entry(coll, uid, "\"" + hash + "\"", seq, mtime, size) :: st.live;
	if(seq > st.lastseq)
		st.lastseq = seq;
}

applydel(st: ref State, coll, uid: string, seq: big)
{
	delentry(st, coll, uid);
	if(seq > st.lastseq)
		st.lastseq = seq;
}

applymeta(st: ref State, seq: big)
{
	if(seq > st.lastseq)
		st.lastseq = seq;
}

snapshotpath(st: ref State): string
{
	return st.root + "/index.snapshot";
}

linesof(data: array of byte): array of string
{
	s := string data;
	a: array of string;
	start := 0;
	for(i := 0; i < len s; i++)
		if(s[i] == '\n'){
			a = addstr(a, s[start:i]);
			start = i+1;
		}
	return a;
}

readsnapshot(st: ref State): (array of string, big, string)
{
	(data, err) := readfile(snapshotpath(st));
	if(err != nil)
		return (nil, big 0, nil);
	base := big 0;
	a: array of string;
	lines := linesof(data);
	for(i := 0; i < len lines; i++){
		f := split(lines[i], " ");
		if(len f == 2 && f[0] == "base")
			base = big f[1];
		else if(len f == 7 && f[0] == "put")
			a = addstr(a, lines[i]);
		else if(len f != 0)
			return (nil, big 0, "caldev: bad snapshot");
	}
	return (a, base, nil);
}

reload(s: ref Store): string
{
	if(s == nil)
		return "caldev: nil store";
	st := s.st;
	st.live = nil;
	st.lastseq = big 0;
	st.base = big 0;
	(slines, base, serr) := readsnapshot(st);
	if(serr != nil)
		return serr;
	for(i := 0; i < len slines; i++){
		f := split(slines[i], " ");
		if(len f == 7)
			applyput(st, f[1], decuid(f[2]), big f[3], big f[4], f[5], int f[6]);
	}
	st.base = base;
	st.lastseq = base;
	lines := loglines(st);
	for(j := 0; j < len lines; j++){
		g := split(lines[j], " ");
		if(len g == 0)
			continue;
		case g[0] {
		"put" =>
			if(len g != 7 || big g[3] <= st.base)
				continue;
			applyput(st, g[1], decuid(g[2]), big g[3], big g[4], g[5], int g[6]);
		"del" =>
			if(len g != 5 || big g[3] <= st.base)
				continue;
			applydel(st, g[1], decuid(g[2]), big g[3]);
		"meta" =>
			if(len g != 4 || big g[2] <= st.base)
				continue;
			applymeta(st, big g[2]);
		}
	}
	return nil;
}

head(s: ref Store): big
{
	st := s.st;
	return st.lastseq;
}

# The highest sequence that touched this collection (object put/delete
# or a metadata write), independent of other collections.  Ctags use
# this; sync tokens use the global head.
collhead(s: ref Store, coll: string): big
{
	st := s.st;
	if(!validname(coll))
		return big 0;
	h := big 0;
	lines := loglines(st);
	for(i := 0; i < len lines; i++){
		f := split(lines[i], " ");
		if(len f == 0 || f[1] != coll)
			continue;
		v := big 0;
		ok := 0;
		case f[0] {
		"put" or "del" =>
			if(len f >= 4){
				v = big f[3];
				ok = 1;
			}
		"meta" =>
			if(len f >= 3){
				v = big f[2];
				ok = 1;
			}
		}
		if(ok && v > h)
			h = v;
	}
	return h;
}

lookup(s: ref Store, coll, uid: string): (ref Entry, string)
{
	st := s.st;
	err: string;
	err = validpair(coll, uid);
	if(err != nil)
		return (nil, err);
	for(l := st.live; l != nil; l = tl l){
		e := hd l;
		if(e.collection == coll && e.uid == uid)
			return (e, nil);
	}
	return (nil, "caldev: no such object");
}

ls(s: ref Store, coll: string): (array of ref Entry, string)
{
	st := s.st;
	if(!validname(coll))
		return (nil, "caldev: bad collection name");
	a: array of ref Entry;
	for(l := st.live; l != nil; l = tl l)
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
	st := s.st;
	if(!validname(coll))
		return (nil, "caldev: bad collection name");
	if(seq < st.base)
		return (nil, "caldev: sync token too old");
	a: array of ref Change;
	lines := loglines(st);
	for(i := 0; i < len lines; i++){
		f := split(lines[i], " ");
		if(len f == 0)
			continue;
		case f[0] {
		"put" =>
			if(len f != 7 || f[1] != coll || big f[3] <= seq)
				continue;
			a = addchange(a, ref Change(f[1], decuid(f[2]), "\"" + f[5] + "\"",
						    big f[3], big f[4], 0));
		"del" =>
			if(len f != 5 || f[1] != coll || big f[3] <= seq)
				continue;
			a = addchange(a, ref Change(f[1], decuid(f[2]), "", big f[3],
						    big f[4], 1));
		}
	}
	return (a, nil);
}

objectpath(st: ref State, coll, uid: string, seq: big): string
{
	return st.root + "/objects/" + coll + "/" + encuid(uid) + "/" + string seq + ".ics";
}

read(s: ref Store, coll, uid: string): (array of byte, string)
{
	st := s.st;
	terr: string;
	terr = validpair(coll, uid);
	if(terr != nil)
		return (nil, terr);
	(e, err) := lookup(s, coll, uid);
	if(e == nil)
		return (nil, err);
	(data, rerr) := readfile(objectpath(st, coll, uid, e.seq));
	if(rerr != nil)
		return (nil, rerr);
	if("\"" + sha(data) + "\"" != e.etag)
		return (nil, "caldev: object hash mismatch");
	return (data, nil);
}

lockstale(path: string): int
{
	(data, rerr) := readfile(path);
	if(rerr == nil){
		f := split(string data, " ");
		if(len f >= 2)
			return now() - big f[1] > big LockStale;
	}
	(ok, d) := sys->stat(path);
	if(ok >= 0)
		return now() - big d.mtime > big LockStale;
	return 0;
}

breakstale(path: string): int
{
	(data, rerr) := readfile(path);
	if(rerr == nil){
		f := split(string data, " ");
		if(len f >= 2)
			return now() - big f[1] > big 10;
	}
	(ok, d) := sys->stat(path);
	if(ok >= 0)
		return now() - big d.mtime > big 10;
	return 0;
}

lock(st: ref State): string
{
	lp := st.root + "/lock";
	bp := lp + ".break";
	deadline := now() + big 30;
	for(;;){
		fd := sys->create(lp, Sys->OWRITE|Sys->OEXCL, 8r600);
		if(fd != nil){
			sys->fprint(fd, "%d %bd\n", sys->pctl(0, nil), now());
			sys->fwstat(fd, sys->nulldir);
			fd = nil;
			return nil;
		}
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
			# Only the waiter that wins the break file may take over.
			bfd := sys->create(bp, Sys->OWRITE|Sys->OEXCL, 8r600);
			if(bfd != nil){
				sys->fprint(bfd, "%d %bd\n", sys->pctl(0, nil), now());
				sys->fwstat(bfd, sys->nulldir);
				bfd = nil;
				# Remove only if the same stale lock is still there.
				(nowdata, nerr) := readfile(lp);
				if(nerr == nil && rerr == nil &&
				   string nowdata == string data && lockstale(lp))
					sys->remove(lp);
				sys->remove(bp);
				continue;
			}
			if(breakstale(bp))
				sys->remove(bp);
		}
		if(now() >= deadline)
			return "caldev: busy";
		sys->sleep(10);
	}
}

unlock(st: ref State)
{
	sys->remove(st.root + "/lock");
}

write(s: ref Store, coll, uid: string, data: array of byte): (ref Entry, string)
{
	st := s.st;
	terr: string;
	terr = validpair(coll, uid);
	if(terr != nil)
		return (nil, terr);
	if(len data > MaxObject)
		return (nil, "caldev: object too large");
	u := uidof(data);
	if(u == nil)
		return (nil, "caldev: no UID");
	if(!validuid(u))
		return (nil, "caldev: bad uid in object");
	if(u != uid)
		return (nil, "caldev: UID does not match filename");
	err: string;
	err = lock(st);
	if(err != nil)
		return (nil, err);
	err = reload(s);
	if(err != nil){
		unlock(st);
		return (nil, err);
	}
	seq := st.lastseq + big 1;
	ensuredir(st.root + "/objects/" + coll);
	ensuredir(st.root + "/objects/" + coll + "/" + encuid(uid));
	path := objectpath(st, coll, uid, seq);
	fd := sys->create(path, Sys->OWRITE|Sys->OEXCL, 8r666);
	if(fd == nil){
		unlock(st);
		return (nil, "caldev: create object: "+sys->sprint("%r"));
	}
	n := 0;
	while(n < len data){
		m := sys->write(fd, data[n:], len data - n);
		if(m <= 0){
			fd = nil;
			unlock(st);
			return (nil, "caldev: write object: "+sys->sprint("%r"));
		}
		n += m;
	}
	sys->fwstat(fd, sys->nulldir);
	fd = nil;
	mtime := now();
	hash := sha(data);
	rec := "put " + coll + " " + encuid(uid) + " " + string seq + " " +
		string mtime + " " + hash + " " + string len data + "\n";
	err = appendrecord(st, rec);
	if(err != nil){
		unlock(st);
		return (nil, "caldev: append log: "+err);
	}
	applyput(st, coll, uid, seq, mtime, hash, len data);
	e: ref Entry;
	(ee, eerr) := lookup(s, coll, uid);
	e = ee;
	eerr = eerr;
	unlock(st);
	return (e, nil);
}

remove(s: ref Store, coll, uid: string): (big, string)
{
	st := s.st;
	terr: string;
	terr = validpair(coll, uid);
	if(terr != nil)
		return (big 0, terr);
	err: string;
	err = lock(st);
	if(err != nil)
		return (big 0, err);
	err = reload(s);
	if(err != nil){
		unlock(st);
		return (big 0, err);
	}
	(e, eerr) := lookup(s, coll, uid);
	if(e == nil){
		unlock(st);
		return (big 0, "caldev: no such object");
	}
	seq := st.lastseq + big 1;
	mtime := now();
	rec := "del " + coll + " " + uid + " " + string seq + " " +
		string mtime + "\n";
	err = appendrecord(st, rec);
	if(err != nil){
		unlock(st);
		return (big 0, "caldev: append log: "+err);
	}
	applydel(st, coll, uid, seq);
	unlock(st);
	return (seq, nil);
}

metapath(st: ref State, coll: string): string
{
	return st.root + "/collections/" + coll + "/meta";
}

meta(s: ref Store, coll: string): (ref Meta, string)
{
	st := s.st;
	if(!validname(coll))
		return (nil, "caldev: bad collection name");
	m := ref Meta(nil, nil, nil, nil, nil, nil);
	(data, err) := readfile(metapath(st, coll));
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
	st := s.st;
	if(!validname(coll))
		return "caldev: bad collection name";
	err: string;
	err = lock(st);
	if(err != nil)
		return err;
	err = reload(s);
	if(err != nil){
		unlock(st);
		return err;
	}
	ensuredir(st.root + "/collections/" + coll);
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
	err = writefile(metapath(st, coll), array of byte text);
	if(err != nil){
		unlock(st);
		return "caldev: meta: "+err;
	}
	seq := st.lastseq + big 1;
	rec := "meta " + coll + " " + string seq + " " + string now() + "\n";
	err = appendrecord(st, rec);
	if(err != nil){
		unlock(st);
		return "caldev: append log: "+err;
	}
	applymeta(st, seq);
	unlock(st);
	return nil;
}

delmeta(s: ref Store, coll: string): string
{
	st := s.st;
	if(!validname(coll))
		return "caldev: bad collection name";
	err: string;
	err = lock(st);
	if(err != nil)
		return err;
	err = reload(s);
	if(err != nil){
		unlock(st);
		return err;
	}
	dir := st.root + "/collections/" + coll;
	names := readdirnames(dir);
	for(i := 0; i < len names; i++)
		sys->remove(dir + "/" + names[i]);
	sys->remove(dir);
	unlock(st);
	return nil;
}

compact(s: ref Store): string
{
	st := s.st;
	err: string;
	err = lock(st);
	if(err != nil)
		return err;
	err = reload(s);
	if(err != nil){
		unlock(st);
		return err;
	}
	text := "base " + string st.lastseq + "\n";
	for(l := st.live; l != nil; l = tl l){
		e := hd l;
		et := e.etag;
		if(len et >= 2 && et[0] == '"' && et[len et-1] == '"')
			et = et[1:len et-1];
		text += "put " + e.collection + " " + encuid(e.uid) + " " + string e.seq +
			" " + string e.mtime + " " + et + " " + string e.size + "\n";
	}
	tmp := snapshotpath(st) + ".tmp";
	err = writefile(tmp, array of byte text);
	if(err == nil){
		sys->remove(snapshotpath(st));
		d := sys->nulldir;
		d.name = "index.snapshot";
		if(sys->wstat(tmp, d) < 0)
			err = "caldev: install snapshot: "+sys->sprint("%r");
	}
	if(err == nil)
		err = writefile(st.root + "/index.log", array of byte "");
	if(err != nil){
		unlock(st);
		return err;
	}
	st.base = st.lastseq;
	unlock(st);
	return nil;
}

readdirnames(path: string): array of string
{
	a: array of string;
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	for(;;){
		(n, ds) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			a = addstr(a, ds[i].name);
	}
	return a;
}

gc(s: ref Store, grace: big): string
{
	st := s.st;
	err: string;
	err = lock(st);
	if(err != nil)
		return err;
	err = reload(s);
	if(err != nil){
		unlock(st);
		return err;
	}
	objroot := st.root + "/objects";
	colls := readdirnames(objroot);
	for(ci := 0; ci < len colls; ci++){
		coll := colls[ci];
		if(!validname(coll))
			continue;
		uids := readdirnames(objroot + "/" + coll);
		for(ui := 0; ui < len uids; ui++){
			en := uids[ui];
			uid := decuid(en);
			if(!validuid(uid))
				continue;
			files := readdirnames(objroot + "/" + coll + "/" + en);
			le: ref Entry;
			lerr: string;
			(le, lerr) = lookup(s, coll, uid);
			for(fi := 0; fi < len files; fi++){
				fname := files[fi];
				if(len fname < 5 || fname[len fname-4:] != ".ics")
					continue;
				seqs := fname[0:len fname-4];
				digits := 1;
				for(q := 0; q < len seqs; q++)
					if(seqs[q] < '0' || seqs[q] > '9')
						digits = 0;
				if(!digits)
					continue;
				seq: big;
				seq = big seqs;
				if(le != nil && le.seq == seq)
					continue;
				full := objroot + "/" + coll + "/" + en + "/" + fname;
				(ok, d) := sys->stat(full);
				if(ok < 0 || now() - big d.mtime <= grace)
					continue;
				sys->remove(full);
			}
		}
	}
	unlock(st);
	return nil;
}

addev(a: array of ref Ev, e: ref Ev): array of ref Ev
{
	n := array[len a + 1] of ref Ev;
	n[0:] = a;
	n[len a] = e;
	return n;
}

dayof(t: big): int
{
	d := int (t / big 86400);
	if(t < big 0 && t % big 86400 != big 0)
		d--;
	return d;
}

days(y, m, d: int): int
{
	yy := y;
	if(m <= 2)
		yy--;
	era := yy / 400;
	if(yy < 0 && yy % 400 != 0)
		era--;
	yoe := yy - era*400;
	mp := m - 3;
	if(m <= 2)
		mp = m + 9;
	doy := (153*mp + 2)/5 + d - 1;
	doe := yoe*365 + yoe/4 - yoe/100 + doy;
	return era*146097 + doe - 719468;
}

civil(z: int): (int, int, int)
{
	zz := z + 719468;
	era := zz / 146097;
	if(zz < 0 && zz % 146097 != 0)
		era--;
	doe := zz - era*146097;
	yoe := (doe - doe/1460 + doe/36524 - doe/146096) / 365;
	y := yoe + era*400;
	doy := doe - (365*yoe + yoe/4 - yoe/100);
	mp := (5*doy + 2)/153;
	d := doy - (153*mp + 2)/5 + 1;
	m := mp + 3;
	if(mp >= 10)
		m = mp - 9;
	if(m <= 2)
		y++;
	return (y, m, d);
}

daynum(s: string): int
{
	if(len s != 10 || s[4] != '-' || s[7] != '-')
		return -1;
	for(i := 0; i < len s; i++)
		if(i != 4 && i != 7 && (s[i] < '0' || s[i] > '9'))
			return -1;
	return days(int s[0:4], int s[5:7], int s[8:10]);
}

datestr(d: int): string
{
	(y, m, dd) := civil(d);
	return string y + "-" + pad2(m) + "-" + pad2(dd);
}

titlestr(d: int): string
{
	c := (tz->utc().utc2local(big d * big 86400 + big 43200)).t0;
	names := array[] of {"Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"};
	return names[c.wday] + " " + string c.d;
}

clockstr(t: big): string
{
	c := (tz->utc().utc2local(t)).t0;
	return pad2(c.h) + ":" + pad2(c.mi);
}

collect(st: ref State, from, t1: big): array of ref Ev
{
	a: array of ref Ev;
	for(l := st.live; l != nil; l = tl l){
		e := hd l;
		if(len st.shown > 0){
			seen := 0;
			for(k := 0; k < len st.shown; k++)
				if(st.shown[k] == e.collection)
					seen = 1;
			if(!seen)
				continue;
		}
		(data, rerr) := read(ref Store(st.root, st), e.collection, e.uid);
		if(rerr != nil)
			continue;
		(cal, perr) := ical->parse(data);
		if(perr != nil)
			continue;
		(ins, xerr) := ical->expand(cal, tz->utc(), from, t1, 10000);
		if(xerr != nil)
			continue;
		for(i := 0; i < len ins; i++){
			x := ins[i];
			if(x.start >= t1 || x.end <= from)
				continue;
			c := (tz->utc().utc2local(x.start)).t0;
			d := dayof(x.start);
			clk := "All day";
			if(!x.allday)
				clk = clockstr(x.start);
			a = addev(a, ref Ev(datestr(d), clk, x.summary, x.location,
					    x.allday, x.start, x.end, x.uid, x.status));
		}
	}
	return a;
}

sortanddedup(a: array of ref Ev): array of ref Ev
{
	for(i := 0; i < len a; i++)
		for(j := i+1; j < len a; j++)
			if(a[j].date < a[i].date ||
			   (a[j].date == a[i].date && a[j].clock < a[i].clock) ||
			   (a[j].date == a[i].date && a[j].clock == a[i].clock &&
			    a[j].summary < a[i].summary)){
				t := a[i]; a[i] = a[j]; a[j] = t;
			}
	b: array of ref Ev;
	last := "";
	for(i = 0; i < len a; i++){
		key := a[i].date + "|" + a[i].clock + "|" + a[i].summary;
		if(key == last)
			continue;
		last = key;
		b = addev(b, a[i]);
	}
	return b;
}

joinlines(a: array of string): string
{
	s := "";
	for(i := 0; i < len a; i++)
		s += a[i] + "\n";
	return s;
}

wadasummary(s: string): string
{
	if(s == "")
		return "(untitled)";
	return s;
}

filtercancel(a: array of ref Ev): array of ref Ev
{
	b: array of ref Ev;
	for(i := 0; i < len a; i++)
		if(a[i].status != "CANCELLED")
			b = addev(b, a[i]);
	return b;
}

index(s: ref Store): array of byte
{
	st := s.st;
	if(st.today == nil)
		st.today = curday();
	td := daynum(st.today);
	evs := sortanddedup(filtercancel(collect(st,
		big (td-365)*big 86400, big (td+366)*big 86400)));
	lines: array of string;
	lines = addstr(lines, "schema=calendar");
	lines = addstr(lines, "");
	for(d := td-365; d <= td+365; d++){
		ds := datestr(d);
		n := 0;
		for(i := 0; i < len evs; i++)
			if(evs[i].date == ds)
				n++;
		lines = addstr(lines, "date=" + ds);
		lines = addstr(lines, "title=" + titlestr(d));
		stt := "free";
		if(n == 1)
			stt = "1 event";
		else if(n > 1)
			stt = string n + " events";
		lines = addstr(lines, "status=" + stt);
		lines = addstr(lines, "");
	}
	# exact trailing newline, no trailing blank line
	while(len lines > 0 && lines[len lines-1] == "")
		lines = lines[0:len lines-1];
	return array of byte (joinlines(lines));
}

day(s: ref Store, date: string): array of byte
{
	d := daynum(date);
	if(d < 0)
		return array of byte "No events.\n";
	evs := sortanddedup(filtercancel(collect(s.st,
		big d*big 86400, big (d+1)*big 86400)));
	lines: array of string;
	for(i := 0; i < len evs; i++){
		if(evs[i].date != date)
			continue;
		line := evs[i].clock + "  " + wadasummary(evs[i].summary);
		if(evs[i].location != "")
			line += "  (" + evs[i].location + ")";
		lines = addstr(lines, line);
	}
	if(len lines == 0)
		return array of byte "No events.\n";
	return array of byte joinlines(lines);
}

status(s: ref Store): string
{
	st := s.st;
	if(st.today == nil)
		st.today = curday();
	td := daynum(st.today);
	evs := sortanddedup(filtercancel(collect(st,
		big (td-365)*big 86400, big (td+366)*big 86400)));
	return "1 year · " + string len evs + " events\n";
}

jesc(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		case s[i] {
		'"' => out += "\\\"";
		'\\' => out += "\\\\";
		'\n' => out += "\\n";
		* => out += s[i:i+1];
		}
	}
	return out;
}

dayjson(s: ref Store, date: string): array of byte
{
	d := daynum(date);
	out := "{\"schema\":\"instances\",\"date\":\"" + jesc(date) + "\",\"zone\":\"UTC\",\"instances\":[";
	first := 1;
	if(d >= 0){
		day0 := big d*big 86400;
		day1 := big (d+1)*big 86400;
		evs := sortanddedup(collect(s.st, day0, day1));
		for(i := 0; i < len evs; i++){
			if(evs[i].start >= day1 || evs[i].end <= day0)
				continue;
			if(!first)
				out += ",";
			first = 0;
			out += "{\"uid\":\"" + jesc(evs[i].uid) +
				"\",\"start\":\"" + string evs[i].start +
				"\",\"end\":\"" + string evs[i].end +
				"\",\"allday\":" + string evs[i].allday +
				",\"summary\":\"" + jesc(evs[i].summary) +
				"\",\"location\":\"" + jesc(evs[i].location) + "\"}";
		}
	}
	out += "]}";
	return array of byte out;
}

range(s: ref Store, from, t1: string): array of byte
{
	d0 := daynum(from);
	d1 := daynum(t1);
	if(d0 < 0 || d1 < 0 || d1 < d0)
		return array of byte "{}";
	evs := sortanddedup(collect(s.st, big d0*big 86400, big (d1+1)*big 86400));
	out := "{\"schema\":\"instances\",\"from\":\"" + jesc(from) +
		"\",\"to\":\"" + jesc(t1) + "\",\"instances\":[";
	first := 1;
	for(i := 0; i < len evs; i++){
		if(!first)
			out += ",";
		first = 0;
		out += "{\"uid\":\"" + jesc(evs[i].uid) +
			"\",\"start\":\"" + string evs[i].start +
			"\",\"end\":\"" + string evs[i].end +
			"\",\"allday\":" + string evs[i].allday +
			",\"summary\":\"" + jesc(evs[i].summary) + "\"}";
	}
	return array of byte (out + "]}");
}

ptext(c: ref Comp, name: string): string
{
	p := c.get(name);
	if(p == nil)
		return "";
	return p.text();
}

taskuids(s: ref Store): array of string
{
	a: array of string;
	for(l := s.st.live; l != nil; l = tl l){
		e := hd l;
		(data, err) := read(s, e.collection, e.uid);
		if(err != nil)
			continue;
		(cal, perr) := ical->parse(data);
		if(perr != nil || cal == nil)
			continue;
		for(k := cal.root.kids; k != nil; k = tl k)
			if((hd k).name == "VTODO"){
				a = addstr(a, e.uid);
				break;
			}
	}
	return a;
}

taskstamp(p: ref Prop): string
{
	if(p == nil)
		return "";
	(st, err) := ical->parse_stamp(p, tz->utc());
	if(err != nil)
		return p.value;
	if(st.kind == DkDate)
		return string st.y + "-" + pad2(st.mo) + "-" + pad2(st.d);
	return string st.y + "-" + pad2(st.mo) + "-" + pad2(st.d) + "T" +
		pad2(st.h) + ":" + pad2(st.mi) + ":" + pad2(st.s) + "Z";
}

taskday(s: ref Store, date: string): array of byte
{
	lines: array of string;
	for(l := s.st.live; l != nil; l = tl l){
		e := hd l;
		(data, err) := read(s, e.collection, e.uid);
		if(err != nil)
			continue;
		(cal, perr) := ical->parse(data);
		if(perr != nil || cal == nil)
			continue;
		for(k := cal.root.kids; k != nil; k = tl k){
			c := hd k;
			if(c.name != "VTODO")
				continue;
			p := c.get("DUE");
			if(p == nil)
				p = c.get("DTSTART");
			ts := taskstamp(p);
			if(len ts < 10 || ts[0:10] != date)
				continue;
			clock := "Due";
			if(len ts > 10)
				clock = ts[11:16];
			line := clock + "  " + ptext(c, "SUMMARY");
			st := ptext(c, "STATUS");
			if(st != "")
				line += "  [" + st + "]";
			lines = addstr(lines, line);
		}
	}
	if(len lines == 0)
		return array of byte "No tasks.\n";
	return array of byte joinlines(lines);
}

taskindex(s: ref Store): array of byte
{
	lines: array of string;
	lines = addstr(lines, "schema=tasks");
	lines = addstr(lines, "");
	for(l := s.st.live; l != nil; l = tl l){
		e := hd l;
		(data, err) := read(s, e.collection, e.uid);
		if(err != nil)
			continue;
		(cal, perr) := ical->parse(data);
		if(perr != nil || cal == nil)
			continue;
		for(k := cal.root.kids; k != nil; k = tl k){
			c := hd k;
			if(c.name != "VTODO")
				continue;
			p := c.get("DUE");
			if(p == nil)
				p = c.get("DTSTART");
			lines = addstr(lines, "uid=" + e.uid);
			lines = addstr(lines, "due=" + taskstamp(p));
			lines = addstr(lines, "status=" + ptext(c, "STATUS"));
			lines = addstr(lines, "summary=" + ptext(c, "SUMMARY"));
			pr := c.get("PRIORITY");
			pv := "";
			if(pr != nil)
				pv = pr.value;
			lines = addstr(lines, "priority=" + pv);
			lines = addstr(lines, "");
		}
	}
	while(len lines > 0 && lines[len lines-1] == "")
		lines = lines[0:len lines-1];
	return array of byte joinlines(lines);
}
