implement StoreTest;

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "keyring.m";
	keyring: Keyring;


include "caldev.m";
	caldev: Caldev;
	Store, Entry, Change, Meta: import caldev;

StoreTest: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

stderr: ref Sys->FD;
root := "/tmp/caldev-store";

ics(uid: string): array of byte
{
	return array of byte ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:"+uid+"\r\nDTSTART:20260101T090000Z\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n");
}

addstr(a: array of string, s: string): array of string
{
	n := array[len a + 1] of string;
	n[0:] = a;
	n[len a] = s;
	return n;
}

hex(d: array of byte): string
{
	h := "0123456789abcdef";
	s := "";
	for(i := 0; i < len d; i++)
		s += h[(int d[i] >> 4) & 15:][0:1] + h[int d[i] & 15:][0:1];
	return s;
}

etag(data: array of byte): string
{
	d := array[Keyring->SHA256dlen] of byte;
	keyring->sha256(data, len data, d, nil);
	return "\"" + hex(d) + "\"";
}

eq(a, b: array of byte): int
{
	if(a == nil || b == nil)
		return a == b;
	if(len a != len b)
		return 0;
	for(i := 0; i < len a; i++)
		if(a[i] != b[i])
			return 0;
	return 1;
}

writepath(path: string, data: array of byte)
{
	fd := sys->create(path, Sys->OWRITE|Sys->OTRUNC, 8r666);
	if(fd == nil)
		return;
	sys->write(fd, data, len data);
	fd = nil;
}

readfile_test(path: string): (array of byte, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, "open");
	(ok, d) := sys->fstat(fd);
	if(ok < 0)
		return (nil, "stat");
	buf := array[int d.length] of byte;
	n := sys->read(fd, buf, len buf);
	if(n < 0)
		return (nil, "read");
	return (buf[0:n], nil);
}

appendpath(path: string, data: array of byte)
{
	fd := sys->open(path, Sys->OWRITE);
	if(fd == nil)
		return;
	sys->seek(fd, big 0, Sys->SEEKEND);
	sys->write(fd, data, len data);
	fd = nil;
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

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	root = "/tmp/caldev-store-" + epoch();
	stderr = sys->fildes(2);
	testing = load Testing Testing->PATH;
	if(testing == nil)
		raise "fail:load";
	testing->init();
	keyring = load Keyring Keyring->PATH;
	if(keyring == nil)
		raise "fail:keyring";
	caldev = load Caldev Caldev->PATH;
	if(caldev == nil)
		raise "fail:load";

	t := testing->newT("caldev store");

	# fresh root
	sys->remove(root + "/index.log");
	sys->remove(root + "/lock");
	st: ref Store;
	err: string;
	(st, err) = caldev->initstore(root);
	t.assert(err == nil, "open: "+err);
	if(st == nil){
		finish(t);
		return;
	}

	e: ref Entry;
	(e, err) = caldev->write(st, "cal", "u1", ics("u1"));
	t.assert(err == nil, "write u1: "+err);
	if(e != nil){
		t.asserteq(int e.seq, 1, "first seq");
		t.assertseq(e.etag, etag(ics("u1")), "etag is sha256");
	}
	t.asserteq(int caldev->head(st), 1, "head 1");

	data: array of byte;
	(data, err) = caldev->read(st, "cal", "u1");
	t.assert(err == nil, "read u1: "+err);
	t.assert(eq(data, ics("u1")), "read round trip");

	(e, err) = caldev->lookup(st, "cal", "u1");
	t.assert(err == nil && e != nil, "lookup u1");
	if(e != nil)
		t.asserteq(int e.seq, 1, "lookup seq");

	(e, err) = caldev->write(st, "cal", "u2", ics("u2"));
	t.assert(err == nil, "write u2: "+err);
	if(e != nil)
		t.asserteq(int e.seq, 2, "second seq");

	ents: array of ref Entry;
	(ents, err) = caldev->ls(st, "cal");
	t.assert(err == nil, "list: "+err);
	t.asserteq(len ents, 2, "list count");

	# changes after 1: put u2 only
	ch: array of ref Change;
	(ch, err) = caldev->changes(st, "cal", big 1);
	t.assert(err == nil, "changes: "+err);
	t.asserteq(len ch, 1, "changes after 1");
	if(len ch == 1){
		t.assertseq(ch[0].uid, "u2", "change uid");
		t.asserteq(ch[0].deleted, 0, "change not deleted");
	}

	# remove u1
	seq: big;
	(seq, err) = caldev->remove(st, "cal", "u1");
	t.assert(err == nil, "remove: "+err);
	t.asserteq(int seq, 3, "remove seq");
	(e, err) = caldev->lookup(st, "cal", "u1");
	t.assert(e == nil && err != nil, "removed lookup");
	(ch, err) = caldev->changes(st, "cal", big 1);
	t.asserteq(len ch, 2, "put and del changes");
	if(len ch == 2)
		t.asserteq(ch[1].deleted, 1, "delete change flag");

	# meta advances head but changes has no href
	err = caldev->setmeta(st, "cal", ref Meta("Family", "desc", "#fff", "1", "UTC", "VEVENT"::nil));
	t.assert(err == nil, "setmeta: "+err);
	t.asserteq(int caldev->head(st), 4, "meta seq");
	m: ref Meta;
	(m, err) = caldev->meta(st, "cal");
	t.assert(err == nil && m != nil, "getmeta: "+err);
	if(m != nil)
		t.assertseq(m.displayname, "Family", "meta displayname");
	(ch, err) = caldev->changes(st, "cal", big 3);
	t.asserteq(len ch, 0, "meta not an href change");

	# UID mismatch and oversize
	(e, err) = caldev->write(st, "cal", "wrong", ics("u9"));
	t.assert(e == nil && err != nil, "uid mismatch refused");
	huge := array[10*1024*1024 + 1] of byte;
	(e, err) = caldev->write(st, "cal", "u9", huge);
	t.assert(e == nil && err != nil, "oversize refused");

	# orphan object file (no log record) is ignored
	sys->create(root + "/objects/cal/orphan", Sys->OREAD, 8r777|Sys->DMDIR);
	writepath(root + "/objects/cal/orphan/99.ics", ics("orphan"));
	caldev->reload(st);
	(e, err) = caldev->lookup(st, "cal", "orphan");
	t.assert(e == nil && err != nil, "orphan ignored");
	(ents, err) = caldev->ls(st, "cal");
	for(i := 0; i < len ents; i++)
		t.assertseq(ents[i].uid, "u2", "only u2 live");

	# torn final log record is ignored
	appendpath(root + "/index.log", array of byte "put cal torn 99 0 dead");
	caldev->reload(st);
	e = nil;
	(e, err) = caldev->lookup(st, "cal", "torn");
	t.assert(e == nil && err != nil, "torn record ignored");
	t.asserteq(int caldev->head(st), 4, "torn seq ignored");

	# stale lock is broken
	writepath(root + "/lock", array of byte "0 0 0\n");
	(e, err) = caldev->write(st, "cal", "u3", ics("u3"));
	t.assert(err == nil, "stale lock broken: "+err);
	if(e != nil)
		t.asserteq(int e.seq, 5, "stale lock seq");

	# two writers serialise
	c := chan of (int, string);
	ra: int; ea: string; rb: int; eb: string;
	spawn writer(st, "a", c);
	spawn writer(st, "b", c);
	(ra, ea) = <-c;
	(rb, eb) = <-c;
	t.assert(ea == nil && eb == nil, "concurrent writes");
	t.assert(ra != rb, "concurrent seqs differ");
	t.asserteq(int caldev->head(st), 7, "concurrent head");

	# UIDs may hold path and UTF-8 bytes because object names are
	# percent-encoded; empty, control and overlong UIDs are refused.
	bad: array of string;
	bad = addstr(bad, "");
	bad = addstr(bad, "a\nb");
	longname := "";
	for(q := 0; q < 300; q++)
		longname += "a";
	bad = addstr(bad, longname);
	for(bi := 0; bi < len bad; bi++){
		(e, err) = caldev->write(st, "cal", bad[bi], ics("x"));
		t.assert(e == nil && err != nil, "bad uid refused: "+bad[bi]);
		(e, err) = caldev->lookup(st, "cal", bad[bi]);
		t.assert(e == nil && err != nil, "bad uid lookup refused");
		(data, err) = caldev->read(st, "cal", bad[bi]);
		t.assert(data == nil && err != nil, "bad uid read refused");
		(seq, err) = caldev->remove(st, "cal", bad[bi]);
		t.assert(seq == big 0 && err != nil, "bad uid remove refused");
	}

	# Collection names keep the stricter rule.
	badcoll: array of string;
	badcoll = addstr(badcoll, "");
	badcoll = addstr(badcoll, ".");
	badcoll = addstr(badcoll, "..");
	badcoll = addstr(badcoll, ".hidden");
	badcoll = addstr(badcoll, "a/b");
	badcoll = addstr(badcoll, "a\nb");
	badcoll = addstr(badcoll, longname);
	for(ci := 0; ci < len badcoll; ci++){
		(m, err) = caldev->meta(st, badcoll[ci]);
		t.assert(m == nil && err != nil, "bad collection meta refused");
		err = caldev->setmeta(st, badcoll[ci], ref Meta("x", nil, nil, nil, nil, nil));
		t.assert(err != nil, "bad collection setmeta refused");
	}

	# A UID that looks like a path escape is encoded, not refused.
	escape := "/tmp/caldev-escape-" + epoch();
	odd: array of string;
	odd = addstr(odd, ".");
	odd = addstr(odd, "..");
	odd = addstr(odd, ".hidden");
	odd = addstr(odd, "a/b");
	odd = addstr(odd, "../../../../tmp/caldev-escape-" + epoch());
	for(oi := 0; oi < len odd; oi++){
		(e, err) = caldev->write(st, "cal", odd[oi], ics(odd[oi]));
		t.assert(e != nil && err == nil, "odd uid accepted: "+odd[oi]);
		(le, lerr) := caldev->lookup(st, "cal", odd[oi]);
		t.assert(le != nil && lerr == nil, "odd uid lookup");
		(data, err) = caldev->read(st, "cal", odd[oi]);
		t.assert(data != nil && err == nil, "odd uid read");
		(seq, err) = caldev->remove(st, "cal", odd[oi]);
		t.assert(seq != big 0 && err == nil, "odd uid remove");
	}
	# A body UID that does not match the filename is still refused.
	(e, err) = caldev->write(st, "cal", "good", ics("../escape"));
	t.assert(e == nil && err != nil, "bad body uid refused");
	(ok, d) := sys->stat(escape);
	t.assert(ok < 0, "nothing created outside root");

	# A live lock is not considered stale early.
	writepath(root + "/lock", array of byte ("0 " + epoch() + "\n"));
	lc := chan of (int, string);
	spawn writer(st, "live", lc);
	sys->sleep(200);
	(lockdata, lockerr) := readfile_test(root + "/lock");
	t.assert(lockerr == nil && lockdata != nil, "live lock kept");
	sys->remove(root + "/lock");
	(lseq, lerr) := <-lc;
	t.assert(lerr == nil, "live lock writer: "+lerr);

	# Two contenders must not both break the same stale lock.
	writepath(root + "/lock", array of byte "0 0 0\n");
	sc := chan of (int, string);
	spawn writer(st, "race1", sc);
	spawn writer(st, "race2", sc);
	(r1, e1) := <-sc;
	(r2, e2) := <-sc;
	t.assert(e1 == nil && e2 == nil, "stale race writes");
	t.assert(r1 != r2, "stale race seqs differ");

	# Two open stores keep independent state.
	root2 := root + "-second";
	st2: ref Store;
	(st2, err) = caldev->initstore(root2);
	t.assert(st2 != nil && err == nil, "second store open");
	if(st2 != nil){
		(e, err) = caldev->write(st2, "cal", "z", ics("z"));
		t.assert(err == nil, "second store write: "+err);
		(e, err) = caldev->lookup(st, "cal", "z");
		t.assert(e == nil && err != nil, "stores are independent");
		(data, err) = caldev->read(st2, "cal", "z");
		t.assert(err == nil && data != nil, "second store read");
	}

	# GC: keep live, drop superseded older than grace, leave log/head alone.
	gs: ref Store;
	(gs, err) = caldev->initstore(root + "-gc");
	t.assert(gs != nil && err == nil, "gc store open");
	if(gs != nil){
		(e, err) = caldev->write(gs, "cal", "g1", ics("g1"));
		t.asserteq(int e.seq, 1, "gc seq1");
		(e, err) = caldev->write(gs, "cal", "g1", ics("g1"));
		t.asserteq(int e.seq, 2, "gc seq2");
		(e, err) = caldev->write(gs, "cal", "g2", ics("g2"));
		t.asserteq(int e.seq, 3, "gc seq3");
		(seq, err) = caldev->remove(gs, "cal", "g2");
		t.asserteq(int seq, 4, "gc del seq");
		groot := root + "-gc";
		base := groot + "/objects/cal/";
		# superseded g1 seq1 and deleted g2 seq3 are old; live g1 seq2 is old
		old := epochint() - 7200;
		d := sys->nulldir;
		d.mtime = old;
		sys->wstat(base + "g1/1.ics", d);
		sys->wstat(base + "g1/2.ics", d);
		sys->wstat(base + "g2/3.ics", d);
		h0 := caldev->head(gs);
		err = caldev->gc(gs, big 3600);
		t.assert(err == nil, "gc: "+err);
		t.asserteq(int caldev->head(gs), int h0, "gc keeps head");
		(ok, nil) := sys->stat(base + "g1/1.ics");
		t.assert(ok < 0, "gc drops superseded");
		(ok, nil) = sys->stat(base + "g1/2.ics");
		t.assert(ok >= 0, "gc keeps live even if old");
		(ok, nil) = sys->stat(base + "g2/3.ics");
		t.assert(ok < 0, "gc drops deleted");
		(data, err) = caldev->read(gs, "cal", "g1");
		t.assert(err == nil && eq(data, ics("g1")), "gc leaves live readable");
		# a fresh lock blocks gc until released; nothing is touched meanwhile
		(e, err) = caldev->write(gs, "cal", "g1", ics("g1"));
		t.assert(err == nil, "gc write third");
		d.mtime = old;
		sys->wstat(base + "g1/2.ics", d);
		writepath(groot + "/lock", array of byte ("0 " + epoch() + "\n"));
		gcch := chan of string;
		spawn gcthread(gs, gcch);
		sys->sleep(200);
		(ok, nil) = sys->stat(base + "g1/2.ics");
		t.assert(ok >= 0, "gc waits for live lock");
		sys->remove(groot + "/lock");
		gerr := <-gcch;
		t.assert(gerr == nil, "gc after lock: "+gerr);
		(ok, nil) = sys->stat(base + "g1/2.ics");
		t.assert(ok < 0, "gc runs after lock release");
	}

	# Compact creates a snapshot and truncates the log; reload replays it.
	cs: ref Store;
	(cs, err) = caldev->initstore(root + "-snap");
	t.assert(cs != nil && err == nil, "snap store open");
	if(cs != nil){
		(e, err) = caldev->write(cs, "cal", "s1", ics("s1"));
		(e, err) = caldev->write(cs, "cal", "s2", ics("s2"));
		(seq, err) = caldev->remove(cs, "cal", "s1");
		t.assert(err == nil, "snap setup: "+err);
		err = caldev->compact(cs);
		t.assert(err == nil, "compact: "+err);
		sroot := root + "-snap";
		(ok2, nil) := sys->stat(sroot + "/index.snapshot");
		t.assert(ok2 >= 0, "snapshot exists");
		(ok3, sd) := sys->stat(sroot + "/index.log");
		t.assert(ok3 >= 0 && sd.length == big 0, "log truncated");
		t.asserteq(int caldev->head(cs), 3, "compact head");
		(e, err) = caldev->lookup(cs, "cal", "s1");
		t.assert(e == nil && err != nil, "compact drops deleted");
		(data, err) = caldev->read(cs, "cal", "s2");
		t.assert(err == nil && eq(data, ics("s2")), "compact keeps live");
		# A pre-snapshot log record left by a crash is skipped.
		appendpath(sroot + "/index.log", array of byte "put cal stale 1 0 00 1\n");
		caldev->reload(cs);
		(e, err) = caldev->lookup(cs, "cal", "stale");
		t.assert(e == nil && err != nil, "pre-base log skipped");
		# replay after reload and after a new log record
		caldev->reload(cs);
		(data, err) = caldev->read(cs, "cal", "s2");
		t.assert(err == nil, "snapshot replay read");
		(e, err) = caldev->write(cs, "cal", "s3", ics("s3"));
		t.asserteq(int e.seq, 4, "post-compact seq");
		(ch, err) = caldev->changes(cs, "cal", big 3);
		t.assert(err == nil && len ch == 1, "post-compact changes");
		(ch, err) = caldev->changes(cs, "cal", big 1);
		t.assert(ch == nil && err != nil, "token below snapshot base");
		caldev->reload(cs);
		(e, err) = caldev->lookup(cs, "cal", "s3");
		t.assert(e != nil && err == nil, "snapshot+log replay");
	}

	finish(t);
}

writer(st: ref Store, uid: string, c: chan of (int, string))
{
	(e, err) := caldev->write(st, "cal", uid, ics(uid));
	if(e == nil)
		c <-= (0, err);
	else
		c <-= (int e.seq, err);
}

epochint(): int
{
	s := epoch();
	if(len s > 10)
		s = s[0:10];
	return int s;
}

gcthread(st: ref Store, c: chan of string)
{
	c <-= caldev->gc(st, big 3600);
}

finish(t: ref Testing->T)
{
	if(testing->done(t)){
		testing->summary(1, 0, 0);
		return;
	}
	testing->summary(1, 1, 0);
	raise "fail:store tests failed";
}
