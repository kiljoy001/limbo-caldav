implement Caldevcmd;

include "sys.m";
	sys: Sys;
	Dir: import Sys;

include "draw.m";

include "arg.m";
	arg: Arg;

include "daytime.m";
	daytime: Daytime;

include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;

include "styxservers.m";
	styxservers: Styxservers;
	Fid, Styxserver, Navigator, Navop: import styxservers;
	Enotfound, Eperm, Ebadarg, Eexists: import styxservers;

include "caldev.m";
	caldev: Caldev;
	Store, Entry, Meta: import caldev;

include "caldav.m";
	caldav: Caldav;
	Client, Collection, Cred: import caldav;

include "calsync.m";
	calsync: Calsync;
	Sync, Result: import calsync;

include "caldev9p.m";
	c9p: Caldev9p;
	Mount: import c9p;

include "styxauth.m";
	styxauth: Styxauth;

include "factotum.m";
	factotum: Factotum;

Caldevcmd: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

stderr: ref Sys->FD;
store: ref Store;
colls: array of string;
objs: array of ref Entry;
todos: array of ref Entry;
vers: int;
navops: chan of ref Navop;

Link: adt {
	name, coll, url: string;
	user, pass: string;
};

Lockent: adt {
	coll, uid: string;
};

links: array of ref Link;
locks: array of ref Lockent;
lastsync: string;
lasterr: string;

AclEnt: adt {
	user, coll, perm: string;
};

acl: list of ref AclEnt;
aclset: int;
shown: array of string;
listen9p: string;
cmdlisten: string;
authoff: int;
keypath: string;
tlsgen: int;

Qroot, Qctl, Qstatus, Qcalendar, Qindex, Qcalstatus, Qcalendars,
Quser, Qcolldir, Qobj, Qetag, Qdaydir, Qdayfile, Qdayjson, Qrangedir,
Qrangefile, Qtasksdir, Qtaskindex, Qtaskdate, Qtaskobjdir, Qtaskobj,
Qtasketag, Qconfig, Qcollections, Qcollmeta, Qmeta, Qlock: con iota;

qpath(typ, a, b: int): big
{
	return (big typ << 56) | (big (a & 16rFFFF) << 32) | big (b & 16rFFFF);
}

qtype(p: big): int { return int (p >> 56); }
qa(p: big): int { return int ((p >> 32) & big 16rFFFF); }
qb(p: big): int { return int (p & big 16rFFFF); }

issuffix(s, suf: string): int
{
	return len s >= len suf && s[len s-len suf:] == suf;
}

datestr(d: int): string
{
	y, m, dd: int;
	zz := d + 719468;
	era := zz / 146097;
	if(zz < 0 && zz % 146097 != 0)
		era--;
	doe := zz - era*146097;
	yoe := (doe - doe/1460 + doe/36524 - doe/146096) / 365;
	y = yoe + era*400;
	doy := doe - (365*yoe + yoe/4 - yoe/100);
	mp := (5*doy + 2)/153;
	dd = doy - (153*mp + 2)/5 + 1;
	m = mp + 3;
	if(mp >= 10)
		m = mp - 9;
	if(m <= 2)
		y++;
	pad := "";
	if(m < 10) pad = "0";
	mm := pad + string m;
	pad = "";
	if(dd < 10) pad = "0";
	return string y + "-" + mm + "-" + pad + string dd;
}

daynum(s: string): int
{
	if(len s != 10 || s[4] != '-' || s[7] != '-')
		return -1;
	for(i := 0; i < len s; i++)
		if(i != 4 && i != 7 && (s[i] < '0' || s[i] > '9'))
			return -1;
	y := int s[0:4];
	m := int s[5:7];
	d := int s[8:10];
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

validname(s: string): int
{
	if(len s == 0 || len s > 255 || s == "." || s == ".." || s[0] == '.')
		return 0;
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c == '/' || c == 0 || c < 32 || c == 127)
			return 0;
	}
	return 1;
}

dirnames(path: string): array of string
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
			a = appendstr(a, ds[i].name);
	}
	return a;
}

lockpath(coll, uid: string): string
{
	return store.root + "/locks/" + coll + "/" + caldev->encuid(uid);
}

appendlock(coll, uid: string): int
{
	locks = appendlockent(locks, ref Lockent(coll, uid));
	return len locks - 1;
}

appendlockent(a: array of ref Lockent, l: ref Lockent): array of ref Lockent
{
	n := array[len a + 1] of ref Lockent;
	n[0:] = a;
	n[len a] = l;
	return n;
}

findlock(coll, uid: string): int
{
	for(i := 0; i < len locks; i++)
		if(locks[i] != nil && locks[i].coll == coll && locks[i].uid == uid)
			return i;
	return -1;
}

metatext(coll: string): array of byte
{
	m: ref Meta;
	(m, nil) = caldev->meta(store, coll);
	if(m == nil)
		m = ref Meta(coll, "", "", "", "", nil);
	dn := m.displayname;
	if(dn == nil || dn == "")
		dn = coll;
	cs := "VEVENT,VTODO";
	if(m.comps != nil){
		cs = "";
		for(l := m.comps; l != nil; l = tl l){
			if(cs != "")
				cs += ",";
			cs += hd l;
		}
	}
	s := "displayname=" + dn + "\ncomponents=" + cs + "\n";
	if(m.description != nil && m.description != "")
		s += "description=" + m.description + "\n";
	if(m.color != nil && m.color != "")
		s += "color=" + m.color + "\n";
	if(m.order != nil && m.order != "")
		s += "order=" + m.order + "\n";
	if(m.timezone != nil && m.timezone != "")
		s += "timezone=" + m.timezone + "\n";
	return array of byte s;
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

rebuild()
{
	colls = caldev->collections(store);
	objs = nil;
	for(i := 0; i < len colls; i++){
		(es, e) := caldev->ls(store, colls[i]);
		if(e != nil)
			continue;
		for(j := 0; j < len es; j++)
			objs = appendobj(objs, es[j]);
	}
	todos = nil;
	tuids := caldev->taskuids(store);
	for(k := 0; k < len tuids; k++)
		for(j := 0; j < len objs; j++)
			if(objs[j].uid == tuids[k]){
				todos = appendobj(todos, objs[j]);
				break;
			}
	locks = nil;
	for(i = 0; i < len colls; i++){
		names := dirnames(store.root + "/locks/" + colls[i]);
		for(j := 0; j < len names; j++)
			if(validname(names[j]))
				locks = appendlockent(locks, ref Lockent(colls[i], names[j]));
	}
}

usage()
{
	sys->fprint(stderr, "usage: caldev [-D] [-r root] [-m mount] [-f links] [-T YYYY-MM-DD] [-l addr [-A]] [-k keyfile]\n");
	raise "fail:usage";
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	caldev = load Caldev Caldev->PATH;
	if(caldev == nil)
		raise "fail:load";
	arg = load Arg Arg->PATH;
	daytime = load Daytime Daytime->PATH;
	if(arg == nil || daytime == nil)
		raise "fail:load";
	root := "/usr/inferno/calendar";
	mountpt := "/mnt/cal";
	today := "";
	linksfile := "";
	arg->init(args);
	arg->setusage("caldev [-D] [-r root] [-m mount] [-f links] [-T date] [-l addr [-A]] [-k keyfile]");
	while((o := arg->opt()) != 0)
		case o {
		'D' => styxservers->traceset(1);
		'r' => root = arg->earg();
		'm' => mountpt = arg->earg();
		'f' => linksfile = arg->earg();
		'T' => today = arg->earg();
		'l' => cmdlisten = arg->earg();
		'A' => authoff = 1;
		'k' => keypath = arg->earg();
		* => usage();
		}
	arg = nil;

	s := ref Store;
	err: string;
	(s, err) = caldev->initstore(root);
	if(s == nil)
		raise "fail:" + err;
	store = s;
	datearg = today;
	if(today != "")
		if((err = caldev->setday(store, today)) != nil)
			raise "fail:" + err;
	loadacl();
	if(linksfile != ""){
		terr := readlinks(linksfile);
		if(terr != nil)
			raise "fail:" + terr;
		caldav = load Caldav Caldav->PATH;
		calsync = load Calsync Calsync->PATH;
		c9p = load Caldev9p Caldev9p->PATH;
		if(caldav == nil || calsync == nil || c9p == nil)
			raise "fail:load sync";
	}

	colls = caldev->collections(store);
	for(i := 0; i < len colls; i++){
		(es, e) := caldev->ls(store, colls[i]);
		if(e != nil)
			continue;
		for(j := 0; j < len es; j++)
			objs = appendobj(objs, es[j]);
	}
	tuids := caldev->taskuids(store);
	for(k := 0; k < len tuids; k++)
		for(j := 0; j < len objs; j++)
			if(objs[j].uid == tuids[k]){
				todos = appendobj(todos, objs[j]);
				break;
			}
	loadconfig();
	if(cmdlisten != "")
		listen9p = cmdlisten;
	if(len shown > 0){
		keep: array of string;
		for(i = 0; i < len shown; i++)
			for(j = 0; j < len colls; j++)
				if(colls[j] == shown[i]){
					keep = appendstr(keep, shown[i]);
					break;
				}
		shown = keep;
		if(len shown > 0){
			terr := caldev->setdisplay(store, shown);
			if(terr != nil)
				raise "fail:" + terr;
		}
	}

	styx = load Styx Styx->PATH;
	if(styx == nil)
		raise "fail:load";
	styx->init();
	styxservers = load Styxservers Styxservers->PATH;
	styxauth = load Styxauth Styxauth->PATH;
	if(styxservers == nil || styxauth == nil)
		raise "fail:load";
	styxservers->init(styx);

	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0)
		raise "fail:pipe";
	navops = chan of ref Navop;
	spawn navigator(navops, "");
	(tchan, srv) := Styxserver.new(fds[0], Navigator.new(navops), qpath(Qroot, 0, 0));
	srv.msize = 65536 + Styx->IOHDRSZ;
	fds[0] = nil;
	pidc := chan of int;
	spawn serveloop(tchan, srv, pidc, "");
	<-pidc;

	ensuredir(mountpt);
	if(sys->mount(fds[1], nil, mountpt, Sys->MREPL|Sys->MCREATE, nil) < 0)
		raise "fail:mount";
	if(listen9p != ""){
		addr := listen9p;
		listen9p = "";
		terr := start9p(addr);
		if(terr != nil)
			lasterr = terr;
	}
}

appendobj(a: array of ref Entry, e: ref Entry): array of ref Entry
{
	n := array[len a + 1] of ref Entry;
	n[0:] = a;
	n[len a] = e;
	return n;
}

appendq(a: array of big, q: big): array of big
{
	n := array[len a + 1] of big;
	n[0:] = a;
	n[len a] = q;
	return n;
}

ensuredir(path: string)
{
	if(sys->open(path, Sys->OREAD) != nil)
		return;
	sys->create(path, Sys->OREAD, 8r777|Sys->DMDIR);
}

navigator(navops: chan of ref Navop, user: string)
{
	while((m := <-navops) != nil){
		pick n := m {
		Stat =>
			n.reply <-= dirgen(n.path);
		Walk =>
			(d, err) := walk(n.path, n.name, user);
			if(d == nil)
				n.reply <-= (nil, err);
			else
				n.reply <-= dirgen(d.qid.path);
		Readdir =>
			ents: array of big;
			t := qtype(n.path);
			case t {
			Qroot =>
				ents = appendq(ents, qpath(Qctl,0,0));
				ents = appendq(ents, qpath(Qstatus,0,0));
				ents = appendq(ents, qpath(Qcalendar,0,0));
				ents = appendq(ents, qpath(Qcalstatus,0,0));
				ents = appendq(ents, qpath(Qcalendars,0,0));
				ents = appendq(ents, qpath(Qdaydir,0,0));
				ents = appendq(ents, qpath(Qrangedir,0,0));
				ents = appendq(ents, qpath(Qtasksdir,0,0));
				ents = appendq(ents, qpath(Qcollections,0,0));
			Qcalendar =>
				ents = appendq(ents, qpath(Qindex,0,0));
				# date entries are generated on demand; list a year
				# around the store's today.
				td := daynum(todayof());
				for(d := td-365; d <= td+365; d++)
					ents = appendq(ents, qpath(Qdayfile, d, 0));
			Qcalendars =>
				ents = appendq(ents, qpath(Quser,0,0));
			Quser =>
				for(i := 0; i < len colls; i++)
					if(canreadcoll(user, colls[i]))
						ents = appendq(ents, qpath(Qcolldir, i, 0));
			Qcollections =>
				for(i := 0; i < len colls; i++)
					if(canreadcoll(user, colls[i]))
						ents = appendq(ents, qpath(Qcollmeta, i, 0));
			Qcolldir =>
				ci := qa(n.path);
				if(ci >= len colls || !canreadcoll(user, colls[ci]))
					continue;
				ents = appendq(ents, qpath(Qmeta, ci, 0));
				for(i := 0; i < len locks; i++)
					if(locks[i] != nil && locks[i].coll == colls[ci])
						ents = appendq(ents, qpath(Qlock, i, ci));
				for(i = 0; i < len objs; i++)
					if(objs[i] != nil && objs[i].collection == colls[ci]){
						ents = appendq(ents, qpath(Qobj, i, 0));
						ents = appendq(ents, qpath(Qetag, i, 0));
					}
			Qtasksdir =>
				ents = appendq(ents, qpath(Qtaskindex,0,0));
				ents = appendq(ents, qpath(Qtaskobjdir,0,0));
				td := daynum(todayof());
				for(d := td-365; d <= td+365; d++)
					ents = appendq(ents, qpath(Qtaskdate, d, 0));
			Qtaskobjdir =>
				for(i := 0; i < len todos; i++){
					if(todos[i] == nil || !canreadcoll(user, todos[i].collection))
						continue;
					ents = appendq(ents, qpath(Qtaskobj, i, 0));
					ents = appendq(ents, qpath(Qtasketag, i, 0));
				}
			Qdaydir =>
				td := daynum(todayof());
				for(d := td-365; d <= td+365; d++)
					ents = appendq(ents, qpath(Qdayjson, d, 0));
			Qrangedir =>
				td := daynum(todayof());
				for(d := td-365; d+6 <= td+365; d++)
					ents = appendq(ents, qpath(Qrangefile, d, d+6));
			}
			i := 0;
			for(j := 0; j < len ents && n.count > 0; j++){
				if(i >= n.offset){
					(d, derr) := dirgen(ents[j]);
					if(d != nil){
						n.reply <-= (d, nil);
						n.count--;
					}else if(derr != nil)
						;
				}
				i++;
			}
			n.reply <-= (nil, nil);
		}
	}
}

pad2(n: int): string
{
	if(n < 10)
		return "0" + string n;
	return string n;
}

todayof(): string
{
	if(datearg != "")
		return datearg;
	tm := daytime->local(daytime->now());
	return string (tm.year+1900) + "-" + pad2(tm.mon+1) + "-" + pad2(tm.mday);
}

datearg := "";

walk(parent: big, name: string, user: string): (ref Sys->Dir, string)
{
	t := qtype(parent);
	if(name == ".."){
		case t {
		Qroot => return dirgen(parent);
		Qcalendar or Qcalendars or Qdaydir or Qrangedir => return dirgen(qpath(Qroot,0,0));
		Qcollections => return dirgen(qpath(Qroot,0,0));
		Qcolldir or Quser => return dirgen(qpath(Qcalendars,0,0));
		Qcollmeta => return dirgen(qpath(Qcollections,0,0));
		Qmeta => return dirgen(qpath(Qcolldir, qa(parent), 0));
		Qlock => return dirgen(qpath(Qcolldir, qb(parent), 0));
		Qindex or Qcalstatus => return dirgen(qpath(Qcalendar,0,0));
		Qobj or Qetag => return dirgen(qpath(Qcolldir, qa(parent), 0));
		Qdayfile => return dirgen(qpath(Qroot,0,0));
		* => return dirgen(qpath(Qroot,0,0));
		}
	}
	case t {
	Qroot =>
		case name {
		"ctl" => return dirgen(qpath(Qctl,0,0));
		"status" => return dirgen(qpath(Qstatus,0,0));
		"config" => return dirgen(qpath(Qconfig,0,0));
		"calendar" => return dirgen(qpath(Qcalendar,0,0));
		"calendar.status" =>
			if(!allread(user))
				return (nil, Eperm);
			return dirgen(qpath(Qcalstatus,0,0));
		"calendars" => return dirgen(qpath(Qcalendars,0,0));
		"day" => return dirgen(qpath(Qdaydir,0,0));
		"range" => return dirgen(qpath(Qrangedir,0,0));
		"tasks" => return dirgen(qpath(Qtasksdir,0,0));
		"collections" => return dirgen(qpath(Qcollections,0,0));
		}
	Qcalendar =>
		if(!allread(user))
			return (nil, Eperm);
		if(name == "index")
			return dirgen(qpath(Qindex,0,0));
		d := daynum(name);
		if(d >= 0)
			return dirgen(qpath(Qdayfile, d, 0));
	Qcollections =>
		for(i := 0; i < len colls; i++)
			if(name == colls[i] && canreadcoll(user, colls[i]))
				return dirgen(qpath(Qcollmeta, i, 0));
	Qcalendars =>
		if(name == "local")
			return dirgen(qpath(Quser,0,0));
	Quser =>
		for(i := 0; i < len colls; i++)
			if(colls[i] == name && canreadcoll(user, colls[i]))
				return dirgen(qpath(Qcolldir, i, 0));
	Qcolldir =>
		ci := qa(parent);
		if(ci >= len colls)
			return (nil, Enotfound);
		i: int;
		if(issuffix(name, ".lock")){
			if(!canwritecoll(user, colls[ci]))
				return (nil, Eperm);
		}else if(!canreadcoll(user, colls[ci]))
			return (nil, Eperm);
		if(name == ".meta")
			return dirgen(qpath(Qmeta, ci, 0));
		for(i = 0; i < len locks; i++)
			if(locks[i] != nil && locks[i].coll == colls[ci] &&
			   name == caldev->encuid(locks[i].uid) + ".lock")
				return dirgen(qpath(Qlock, i, ci));
		for(i = 0; i < len objs; i++)
			if(objs[i] != nil && objs[i].collection == colls[ci]){
				en := caldev->encuid(objs[i].uid);
				if(name == en + ".ics")
					return dirgen(qpath(Qobj, i, 0));
				if(name == en + ".etag")
					return dirgen(qpath(Qetag, i, 0));
			}
	Qtasksdir =>
		if(!allread(user))
			return (nil, Eperm);
		if(name == "index")
			return dirgen(qpath(Qtaskindex,0,0));
		if(name == "objects")
			return dirgen(qpath(Qtaskobjdir,0,0));
		d := daynum(name);
		if(d >= 0)
			return dirgen(qpath(Qtaskdate, d, 0));
	Qtaskobjdir =>
		for(i := 0; i < len todos; i++){
			if(todos[i] == nil)
				continue;
			if(name == todos[i].uid + ".ics")
				return dirgen(qpath(Qtaskobj, i, 0));
			if(name == todos[i].uid + ".etag")
				return dirgen(qpath(Qtasketag, i, 0));
		}
	Qdaydir =>
		if(!allread(user))
			return (nil, Eperm);
		d := daynum(name);
		if(d >= 0)
			return dirgen(qpath(Qdayjson, d, 0));
	Qrangedir =>
		if(!allread(user))
			return (nil, Eperm);
		# <from>-<to>, fixed widths
		if(len name == 21 && name[10] == '-'){
			d0 := daynum(name[0:10]);
			d1 := daynum(name[11:21]);
			if(d0 >= 0 && d1 >= d0)
				return dirgen(qpath(Qrangefile, d0, d1));
		}
	}
	return (nil, Enotfound);
}

dirgen(path: big): (ref Sys->Dir, string)
{
	t := qtype(path);
	name := "/";
	mode := 8r444;
	isdir := 0;
	dlen := big 0;
	case t {
	Qroot => isdir = 1; mode = 8r555;
	Qctl => name = "ctl"; mode = 8r666;
	Qstatus => name = "status";
	Qconfig => name = "config";
	Qcollections => name = "collections"; isdir = 1; mode = 8r555;
	Qcollmeta =>
		i := qa(path);
		if(i >= len colls)
			return (nil, Enotfound);
		name = colls[i]; mode = 8r444;
	Qmeta => name = ".meta";
	Qlock =>
		i := qa(path);
		if(i >= len locks || locks[i] == nil)
			return (nil, Enotfound);
		name = caldev->encuid(locks[i].uid) + ".lock"; mode = 8r666;
	Qcalendar => name = "calendar"; isdir = 1; mode = 8r555;
	Qindex => name = "index";
	Qcalstatus => name = "calendar.status";
	Qcalendars => name = "calendars"; isdir = 1; mode = 8r555;
	Quser => name = "local"; isdir = 1; mode = 8r555;
	Qcolldir =>
		ci := qa(path);
		if(ci >= len colls)
			return (nil, Enotfound);
		name = colls[ci]; isdir = 1; mode = 8r777;
	Qobj =>
		i := qa(path);
		if(i >= len objs || objs[i] == nil)
			return (nil, Enotfound);
		name = caldev->encuid(objs[i].uid) + ".ics"; mode = 8r666;
		dlen = big objs[i].size;
	Qetag =>
		i := qa(path);
		if(i >= len objs || objs[i] == nil)
			return (nil, Enotfound);
		name = caldev->encuid(objs[i].uid) + ".etag";
		dlen = big (len(objs[i].etag) + 1);
	Qtasksdir => name = "tasks"; isdir = 1; mode = 8r555;
	Qtaskindex => name = "index";
	Qtaskdate => name = datestr(qa(path));
	Qtaskobjdir => name = "objects"; isdir = 1; mode = 8r555;
	Qtaskobj =>
		i := qa(path);
		if(i >= len todos || todos[i] == nil)
			return (nil, Enotfound);
		name = caldev->encuid(todos[i].uid) + ".ics";
		dlen = big todos[i].size;
	Qtasketag =>
		i := qa(path);
		if(i >= len todos || todos[i] == nil)
			return (nil, Enotfound);
		name = caldev->encuid(todos[i].uid) + ".etag";
		dlen = big (len(todos[i].etag) + 1);
	Qdaydir => name = "day"; isdir = 1; mode = 8r555;
	Qdayfile or Qdayjson => name = datestr(qa(path));
	Qrangedir => name = "range"; isdir = 1; mode = 8r555;
	Qrangefile => name = datestr(qa(path)) + "-" + datestr(qb(path));
	}
	d := ref sys->zerodir;
	d.name = name;
	d.length = dlen;
	d.uid = "inferno";
	d.gid = "inferno";
	d.mode = mode;
	if(isdir)
		d.mode |= Sys->DMDIR;
	qt := Sys->QTFILE;
	if(isdir)
		qt = Sys->QTDIR;
	d.qid = Sys->Qid(path, vers, qt);
	return (d, nil);
}

commit(c: ref Fid): string
{
	i := qa(c.path);
	if(i >= len objs || objs[i] == nil)
		return Enotfound;
	if(len c.data == 0)
		return "empty object";
	(e, err) := caldev->write(store, objs[i].collection, objs[i].uid, c.data);
	if(err != nil){
		# A failed create leaves no object behind; drop its listing.
		(ex, _) := caldev->lookup(store, objs[i].collection, objs[i].uid);
		if(ex == nil)
			objs[i] = nil;
		return err;
	}
	objs[i] = e;
	for(j := 0; j < len todos; j++)
		if(todos[j] != nil && todos[j].uid == e.uid)
			todos[j] = e;
	return nil;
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

cfgpath(): string
{
	return store.root + "/config";
}

loadconfig()
{
	(data, err) := slurp(cfgpath());
	if(err != nil || data == nil)
		return;
	(nl, lines) := sys->tokenize(string data, "\n");
	nl = nl;
	for(; lines != nil; lines = tl lines){
		line := hd lines;
		if(len line == 0 || line[0] == '#')
			continue;
		f := split(line);
		if(len f < 2)
			continue;
		case f[0] {
		"display" =>
			shown = nil;
			for(i := 1; i < len f; i++)
				shown = appendstr(shown, f[i]);
		"listen" =>
			if(len f >= 3 && f[1] == "9p")
				listen9p = f[2];
		"key" => keypath = f[1];
		"tlsgen" => tlsgen = int f[1];
		}
	}
}

saveconfig(): string
{
	s := "";
	if(len shown > 0){
		s += "display";
		for(i := 0; i < len shown; i++)
			s += " " + shown[i];
		s += "\n";
	}
	if(listen9p != "")
		s += "listen 9p " + listen9p + "\n";
	if(keypath != "")
		s += "key " + keypath + "\n";
	if(tlsgen > 0)
		s += "tlsgen " + string tlsgen + "\n";
	return writewhole(cfgpath(), array of byte s);
}

slurp(path: string): (array of byte, string)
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

appendlink(a: array of ref Link, l: ref Link): array of ref Link
{
	n := array[len a + 1] of ref Link;
	n[0:] = a;
	n[len a] = l;
	return n;
}

# Lines: <name> <collection> <url> [<user> <pass>].  Blank lines and
# lines starting with # are skipped.  The file is not in the store.
readlinks(path: string): string
{
	(data, err) := slurp(path);
	if(err != nil)
		return "links: " + err;
	(_, lines) := sys->tokenize(string data, "\n");
	for(; lines != nil; lines = tl lines){
		line := hd lines;
		if(len line == 0 || line[0] == '#')
			continue;
		f := split(line);
		if(len f == 0)
			continue;
		if(len f < 3)
			return "links: bad line: " + line;
		if(!validname(f[0]) || !validname(f[1]))
			return "links: bad name: " + line;
		l := ref Link(f[0], f[1], f[2], "", "");
		if(len f >= 5){
			l.user = f[3];
			l.pass = f[4];
		}
		links = appendlink(links, l);
	}
	if(len links == 0)
		return "links: no links in " + path;
	return nil;
}

configtext(): array of byte
{
	s := "root " + store.root + "\n";
	for(i := 0; i < len colls; i++)
		s += "collection " + colls[i] + "\n";
	for(i = 0; i < len links; i++)
		s += "link " + links[i].name + " " + links[i].coll + " " +
			links[i].url + "\n";
	if(len shown > 0){
		s += "display";
		for(i = 0; i < len shown; i++)
			s += " " + shown[i];
		s += "\n";
	}
	if(listen9p != "")
		s += "listen 9p " + listen9p + "\n";
	if(keypath != "")
		s += "key " + keypath + "\n";
	if(tlsgen > 0)
		s += "tlsgen " + string tlsgen + "\n";
	return array of byte s;
}

statustext(): array of byte
{
	s := "serving " + string len colls + " collections";
	if(lastsync != "")
		s += "; " + lastsync;
	if(lasterr != "")
		s += "; last error: " + lasterr;
	return array of byte (s + "\n");
}

strstr(s, sub: string): int
{
	for(i := 0; i+len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return i;
	return -1;
}

urlhost(url: string): string
{
	i := strstr(url, "://");
	if(i < 0)
		return url;
	j := i+3;
	k := j;
	while(k < len url && url[k] != '/' && url[k] != ':')
		k++;
	return url[j:k];
}

loadacl()
{
	acl = nil;
	aclset = 0;
	(data, err) := slurp(store.root + "/acl");
	if(err != nil || data == nil)
		return;
	aclset = 1;
	(nl, lines) := sys->tokenize(string data, "\n");
	nl = nl;
	for(; lines != nil; lines = tl lines){
		line := hd lines;
		if(len line == 0 || line[0] == '#')
			continue;
		f := split(line);
		if(len f < 3)
			continue;
		acl = ref AclEnt(f[0], f[1], f[2]) :: acl;
	}
}

aclperm(user, coll: string): string
{
	if(user == "" || user == "local")
		return "rw";
	best := "";
	for(l := acl; l != nil; l = tl l){
		e := hd l;
		if((e.user == "*" || e.user == user) &&
		   (e.coll == "*" || e.coll == coll)){
			if(strstr(e.perm, "w") >= 0)
				return "rw";
			best = "r";
		}
	}
	return best;
}

canreadcoll(user, coll: string): int
{
	return strstr(aclperm(user, coll), "r") >= 0;
}

canwritecoll(user, coll: string): int
{
	return strstr(aclperm(user, coll), "w") >= 0;
}

allread(user: string): int
{
	for(i := 0; i < len colls; i++)
		if(!canreadcoll(user, colls[i]))
			return 0;
	return 1;
}

readable(user: string, path: big): int
{
	t := qtype(path);
	i := qa(path);
	case t {
	Qobj or Qetag =>
		if(i >= len objs || objs[i] == nil)
			return 0;
		return canreadcoll(user, objs[i].collection);
	Qmeta =>
		if(i >= len colls)
			return 0;
		return canreadcoll(user, colls[i]);
	Qlock =>
		j := qb(path);
		if(j >= len colls)
			return 0;
		return canreadcoll(user, colls[j]);
	Qtaskobj or Qtasketag =>
		if(i >= len todos || todos[i] == nil)
			return 0;
		return canreadcoll(user, todos[i].collection);
	Qindex or Qcalstatus or Qdayfile or Qdayjson or Qrangefile or
	Qtaskindex or Qtaskdate =>
		return allread(user);
	Qconfig or Qstatus =>
		return user == "" || user == "local";
	}
	return 1;
}

writable(user: string, path: big): int
{
	t := qtype(path);
	i := qa(path);
	case t {
	Qobj =>
		if(i >= len objs || objs[i] == nil)
			return 0;
		return canwritecoll(user, objs[i].collection);
	Qlock =>
		j := qb(path);
		if(j >= len colls)
			return 0;
		return canwritecoll(user, colls[j]);
	Qtaskobj =>
		if(i >= len todos || todos[i] == nil)
			return 0;
		return canwritecoll(user, todos[i].collection);
	Qctl =>
		return user == "" || user == "local";
	}
	return 0;
}

refresh(): string
{
	terr := caldev->reload(store);
	if(terr != nil)
		return terr;
	rebuild();
	return nil;
}

# With links configured, ctl sync runs the sync layer here; without
# them it keeps the old request-file behaviour for an external calsync.
dosync(name: string): string
{
	if(len links == 0){
		ensuredir(store.root + "/sync");
		fd := sys->create(store.root + "/sync/request", Sys->OWRITE, 8r666);
		if(fd == nil)
			return sys->sprint("%r");
		fd = nil;
		return nil;
	}
	if(caldav == nil || calsync == nil)
		return "calsync: sync modules are not loaded";
	summary := "";
	found := 0;
	fac: Factotum;
	for(i := 0; i < len links; i++){
		l := links[i];
		if(name != "" && l.name != name)
			continue;
		found++;
		serr: string;
		if(len l.url > 3 && l.url[0:3] == "9p!"){
			mnt := "/mnt/calsync-" + l.name;
			addr := l.url[3:];
			auth := 0;
			keyspec := "";
			if(keypath != ""){
				auth = 1;
				keyspec = "key=" + keypath;
			}
			me := c9p->mount(ref Mount(addr, keyspec, "none", auth), mnt);
			if(me != nil){
				# The mount is gone, but calsync still owns the
				# pending local changes: let run stage them into the
				# outbox before reporting the transport error.
				m9: ref Sync;
				mr: ref Result;
				(m9, serr) = calsync->opennine(store,
					mnt + "/calendars/local/" + l.coll,
					l.name, l.coll);
				if(m9 != nil){
					(mr, serr) = calsync->run(m9);
					mr = mr;
				}
				lasterr = "sync " + l.name + ": " + me;
				refresh();
				return lasterr;
			}
			s9: ref Sync;
			r9: ref Result;
			(s9, serr) = calsync->opennine(store, mnt + "/calendars/local/" +
				l.coll, l.name, l.coll);
			(r9, serr) = calsync->run(s9);
			c9p->unmount(mnt);
			if(r9 == nil){
				lasterr = "sync " + l.name + ": " + serr;
				refresh();
				return lasterr;
			}
			if(summary != "")
				summary += ", ";
			summary += "sync " + l.name + " pulled=" + string r9.pulled +
				" pushed=" + string r9.pushed + " deleted=" + string r9.deleted +
				" removed=" + string r9.removed +
				" conflicts=" + string r9.conflicts;
			continue;
		}
		user := l.user;
		pass := l.pass;
		if(user == ""){
			if(fac == nil)
				fac = load Factotum Factotum->PATH;
			if(fac == nil){
				lasterr = "sync " + l.name + ": factotum is not installed";
				return lasterr;
			}
			fac->init();
			host := urlhost(l.url);
			(user, pass) = fac->getuserpasswd("proto=pass service=caldav server=" + host);
			if(user == nil){
				lasterr = "sync " + l.name + ": no factotum key for " + host;
				return lasterr;
			}
		}
		cl: ref Client;
		(cl, serr) = caldav->open(ref Collection(l.coll, l.url, ""),
			ref Cred(user, pass), 30000);
		if(cl == nil){
			lasterr = "sync " + l.name + ": " + serr;
			return lasterr;
		}
		sy: ref Sync;
		(sy, serr) = calsync->open(store, cl, l.name, l.coll);
		if(sy == nil){
			lasterr = "sync " + l.name + ": " + serr;
			return lasterr;
		}
		rr: ref Result;
		(rr, serr) = calsync->run(sy);
		if(rr == nil){
			lasterr = "sync " + l.name + ": " + serr;
			refresh();
			return lasterr;
		}
		if(summary != "")
			summary += ", ";
		summary += "sync " + l.name + " pulled=" + string rr.pulled +
			" pushed=" + string rr.pushed + " deleted=" + string rr.deleted +
			" removed=" + string rr.removed +
			" conflicts=" + string rr.conflicts;
	}
	if(found == 0){
		lasterr = "sync: no link " + name;
		return lasterr;
	}
	lastsync = summary;
	lasterr = "";
	terr := refresh();
	if(terr != nil){
		lasterr = terr;
		return terr;
	}
	return nil;
}

ctlcmd(s: string): string
{
	if(len s > 0 && s[len s-1] == '\n')
		s = s[0:len s-1];
	f := split(s);
	if(len f == 0)
		return "empty command";
	case f[0] {
	"reload" =>
		terr: string;
		terr = caldev->reload(store);
		if(terr != nil)
			return terr;
		loadacl();
		rebuild();
		return nil;
	"compact" =>
		terr: string;
		terr = caldev->compact(store);
		if(terr != nil)
			return terr;
		rebuild();
		return nil;
	"gc" =>
		grace := big 3600;
		if(len f > 1)
			grace = big f[1];
		terr: string;
		terr = caldev->gc(store, grace);
		if(terr != nil)
			return terr;
		return nil;
	"collections" =>
		names: array of string;
		for(i := 1; i < len f; i++)
			names = appendstr(names, f[i]);
		terr: string;
		terr = caldev->setdisplay(store, names);
		if(terr != nil)
			return terr;
		shown = names;
		terr = saveconfig();
		if(terr != nil)
			return "config: " + terr;
		return nil;
	"listen" =>
		if(len f < 3)
			return "usage: listen 9p tcp!127.0.0.1!port";
		if(f[1] == "http")
			return "listen: HTTP server is not built; httpd/calsrv are missing (DESIGN 5)";
		if(f[1] != "9p")
			return "usage: listen 9p tcp!127.0.0.1!port";
		return start9p(f[2]);
	"key" =>
		if(len f < 2){
			keypath = "";
		}else{
			if(sys->open(f[1], Sys->OREAD) == nil)
				return "key: cannot read " + f[1];
			keypath = f[1];
		}
		terr: string;
		terr = saveconfig();
		if(terr != nil)
			return "config: " + terr;
		return nil;
	"tls" =>
		if(len f < 2 || f[1] != "reload")
			return "usage: tls reload";
		(cd, cerr) := slurp(store.root + "/tls/cert.pem");
		(kd, kerr) := slurp(store.root + "/tls/key.pem");
		if(cerr != nil || kerr != nil || cd == nil || kd == nil)
			return "tls: cert.pem and key.pem are required";
		tlsgen++;
		terr: string;
		terr = saveconfig();
		if(terr != nil)
			return "config: " + terr;
		return nil;
	"sync" =>
		name := "";
		if(len f > 1)
			name = f[1];
		return dosync(name);
	}
	return "unknown ctl command";
}

split(s: string): array of string
{
	a: array of string;
	last := 0;
	for(i := 0; i <= len s; i++)
		if(i == len s || s[i] == ' ' || s[i] == '\t'){
			if(i > last)
				a = appendstr(a, s[last:i]);
			last = i+1;
		}
	return a;
}

appendstr(a: array of string, s: string): array of string
{
	n := array[len a + 1] of string;
	n[0:] = a;
	n[len a] = s;
	return n;
}

loopback(addr: string): int
{
	prefix: con "tcp!127.0.0.1!";
	return len addr > len prefix && addr[0:len prefix] == prefix;
}

# With a key, styxauth authenticates every connection and any address is
# allowed; without one only tcp!127.0.0.1! is, in the unauthenticated
# -A mode.
start9p(addr: string): string
{
	if(listen9p != "")
		return "listen: already listening on " + listen9p;
	auth := 0;
	if(authoff){
		if(!loopback(addr))
			return "listen: -A is loopback only";
	}else if(keypath != "")
		auth = 1;
	else if(!loopback(addr))
		return "listen: non-loopback needs a key (ctl key)";
	terr := styxauth->init(keypath, nil, auth);
	if(terr != nil)
		return terr;
	terr = styxauth->listen(addr, serve9p);
	if(terr != nil)
		return terr;
	listen9p = addr;
	terr = saveconfig();
	if(terr != nil)
		return "config: " + terr;
	return nil;
}

serve9p(fd: ref Sys->FD, user: string): string
{
	navops := chan of ref Navop;
	spawn navigator(navops, user);
	(tchan, srv) := Styxserver.new(fd, Navigator.new(navops), qpath(Qroot, 0, 0));
	srv.msize = 65536 + Styx->IOHDRSZ;
	pidc := chan of int;
	spawn serveloop(tchan, srv, pidc, user);
	<-pidc;
	return nil;
}

serveloop(tchan: chan of ref Tmsg, srv: ref Styxserver, pidc: chan of int, user: string)
{
	pidc <-= sys->pctl(0, nil);
	while((m := <-tchan) != nil){
		pick gm := m {
		Readerror => return;
		Attach => srv.attach(gm);
		Walk => srv.walk(gm);
		Create =>
			c := srv.getfid(gm.fid);
			if(c == nil || qtype(c.path) != Qcolldir){
				srv.reply(ref Rmsg.Error(gm.tag, Eperm));
				continue;
			}
			ci := qa(c.path);
			if(ci >= len colls){
				srv.reply(ref Rmsg.Error(gm.tag, Enotfound));
				continue;
			}
			if(!canwritecoll(user, colls[ci])){
				srv.reply(ref Rmsg.Error(gm.tag, Eperm));
				continue;
			}
			if(gm.perm & Sys->DMDIR){
				srv.reply(ref Rmsg.Error(gm.tag, Ebadarg));
				continue;
			}
			# <uid>.lock is the OEXCL conditional-write lock.
			if(issuffix(gm.name, ".lock")){
				uid := caldev->decuid(gm.name[0:len gm.name-5]);
				if(!caldev->validuid(uid)){
					srv.reply(ref Rmsg.Error(gm.tag, Ebadarg));
					continue;
				}
				ensuredir(store.root + "/locks");
				ensuredir(store.root + "/locks/" + colls[ci]);
				path := lockpath(colls[ci], uid);
				if(sys->open(path, Sys->OREAD) != nil){
					srv.reply(ref Rmsg.Error(gm.tag, Eexists));
					continue;
				}
				fd := sys->create(path, Sys->OWRITE|Sys->OEXCL, 8r666);
				if(fd == nil){
					srv.reply(ref Rmsg.Error(gm.tag, Eexists));
					continue;
				}
				content := string sys->pctl(0, nil) + " " + nowstr() + "\n";
				sys->write(fd, array of byte content, len content);
				fd = nil;
				idx := appendlock(colls[ci], uid);
				q := qpath(Qlock, idx, ci);
				c.path = q;
				c.qtype = Sys->QTFILE;
				c.data = nil;
				c.open(Sys->OWRITE, Sys->Qid(q, 0, Sys->QTFILE));
				srv.reply(ref Rmsg.Create(gm.tag, Sys->Qid(q, 0, Sys->QTFILE), srv.iounit()));
				continue;
			}
			if(!issuffix(gm.name, ".ics")){
				srv.reply(ref Rmsg.Error(gm.tag, Ebadarg));
				continue;
			}
			uid := caldev->decuid(gm.name[0:len gm.name-4]);
			if(!caldev->validuid(uid)){
				srv.reply(ref Rmsg.Error(gm.tag, Ebadarg));
				continue;
			}
			exists := 0;
			for(i := 0; i < len objs; i++)
				if(objs[i] != nil && objs[i].collection == colls[ci] && objs[i].uid == uid)
					exists = 1;
			if(exists){
				srv.reply(ref Rmsg.Error(gm.tag, Eexists));
				continue;
			}
			idx := len objs;
			objs = appendobj(objs, ref Entry(colls[ci], uid, "", big 0, big 0, 0));
			q := qpath(Qobj, idx, 0);
			c.path = q;
			c.qtype = Sys->QTFILE;
			c.data = array[0] of byte;
			c.open(Sys->OWRITE, Sys->Qid(q, 0, Sys->QTFILE));
			srv.reply(ref Rmsg.Create(gm.tag, Sys->Qid(q, 0, Sys->QTFILE), srv.iounit()));
		Open =>
			c := srv.getfid(gm.fid);
			if(c == nil){
				srv.open(gm);
				continue;
			}
			omode := styxservers->openmode(gm.mode);
			if(omode < 0){
				srv.reply(ref Rmsg.Error(gm.tag, Eperm));
				continue;
			}
			t := qtype(c.path);
			if(omode != Sys->OREAD && t != Qctl && t != Qobj && t != Qlock){
				srv.reply(ref Rmsg.Error(gm.tag, Eperm));
				continue;
			}
			if(omode != Sys->OREAD && !writable(user, c.path)){
				srv.reply(ref Rmsg.Error(gm.tag, Eperm));
				continue;
			}
			if(t == Qobj && omode != Sys->OREAD)
				c.data = array[0] of byte;
			c.open(omode, Sys->Qid(c.path, 0, c.qtype));
			srv.reply(ref Rmsg.Open(gm.tag, Sys->Qid(c.path, 0, c.qtype), srv.iounit()));
		Clunk =>
			c := srv.getfid(gm.fid);
			if(c != nil && qtype(c.path) == Qobj && (c.mode & 3) != Sys->OREAD){
				cerr: string;
				cerr = commit(c);
				if(cerr != nil){
					srv.reply(ref Rmsg.Error(gm.tag, cerr));
					srv.delfid(c);
					continue;
				}
			}
			srv.clunk(gm);
		Stat => srv.stat(gm);
		Read =>
			(c, err) := srv.canread(gm);
			if(c == nil){
				srv.reply(ref Rmsg.Error(gm.tag, err));
				continue;
			}
			if(c.qtype & Sys->QTDIR){
				srv.read(gm);
				continue;
			}
			if(!readable(user, c.path)){
				srv.reply(ref Rmsg.Error(gm.tag, Eperm));
				continue;
			}
			data := readfile(c.path);
			if(data == nil){
				srv.reply(ref Rmsg.Error(gm.tag, Enotfound));
				continue;
			}
			srv.reply(styxservers->readbytes(gm, data));
		Write =>
			(c, err) := srv.canwrite(gm);
			if(c == nil){
				srv.reply(ref Rmsg.Error(gm.tag, err));
				continue;
			}
			t := qtype(c.path);
			if(!writable(user, c.path)){
				srv.reply(ref Rmsg.Error(gm.tag, Eperm));
				continue;
			}
			if(t == Qctl){
				cerr := ctlcmd(string gm.data);
				if(cerr != nil){
					srv.reply(ref Rmsg.Error(gm.tag, cerr));
					continue;
				}
				srv.reply(ref Rmsg.Write(gm.tag, len gm.data));
				continue;
			}
			if(t == Qlock){
				i := qa(c.path);
				if(i >= len locks || locks[i] == nil){
					srv.reply(ref Rmsg.Error(gm.tag, Enotfound));
					continue;
				}
				fd := sys->open(lockpath(locks[i].coll, locks[i].uid),
					Sys->OWRITE|Sys->OTRUNC);
				if(fd == nil){
					srv.reply(ref Rmsg.Error(gm.tag, Enotfound));
					continue;
				}
				sys->write(fd, gm.data, len gm.data);
				fd = nil;
				srv.reply(ref Rmsg.Write(gm.tag, len gm.data));
				continue;
			}
			if(t != Qobj){
				srv.reply(ref Rmsg.Error(gm.tag, Eperm));
				continue;
			}
			if(int gm.offset != len c.data){
				srv.reply(ref Rmsg.Error(gm.tag, Ebadarg));
				continue;
			}
			n := array[len c.data + len gm.data] of byte;
			n[0:] = c.data;
			n[len c.data:] = gm.data;
			c.data = n;
			srv.reply(ref Rmsg.Write(gm.tag, len gm.data));
		Remove =>
			c := srv.getfid(gm.fid);
			if(c == nil){
				srv.reply(ref Rmsg.Error(gm.tag, Eperm));
				continue;
			}
			if(qtype(c.path) == Qlock){
				if(!writable(user, c.path)){
					srv.reply(ref Rmsg.Error(gm.tag, Eperm));
					continue;
				}
				i := qa(c.path);
				if(i >= len locks || locks[i] == nil){
					srv.reply(ref Rmsg.Error(gm.tag, Enotfound));
					continue;
				}
				sys->remove(lockpath(locks[i].coll, locks[i].uid));
				locks[i] = nil;
				srv.reply(ref Rmsg.Remove(gm.tag));
				continue;
			}
			if(qtype(c.path) != Qobj || !writable(user, c.path)){
				srv.reply(ref Rmsg.Error(gm.tag, Eperm));
				continue;
			}
			i := qa(c.path);
			if(i >= len objs || objs[i] == nil){
				srv.reply(ref Rmsg.Error(gm.tag, Enotfound));
				continue;
			}
			(_, rerr) := caldev->remove(store, objs[i].collection, objs[i].uid);
			if(rerr != nil){
				srv.reply(ref Rmsg.Error(gm.tag, rerr));
				continue;
			}
			uid := objs[i].uid;
			objs[i] = nil;
			for(j := 0; j < len todos; j++)
				if(todos[j] != nil && todos[j].uid == uid)
					todos[j] = nil;
			srv.reply(ref Rmsg.Remove(gm.tag));
		* => srv.default(gm);
		}
	}
}

readfile(path: big): array of byte
{
	t := qtype(path);
	case t {
	Qctl => return array of byte "ok\n";
	Qstatus => return statustext();
	Qcalstatus => return array of byte caldev->status(store);
	Qconfig => return configtext();
	Qcollmeta or Qmeta =>
		i := qa(path);
		if(i >= len colls)
			return nil;
		return metatext(colls[i]);
	Qlock =>
		i := qa(path);
		if(i >= len locks || locks[i] == nil)
			return nil;
		(data, err) := slurp(lockpath(locks[i].coll, locks[i].uid));
		if(err != nil)
			return nil;
		return data;
	Qindex => return caldev->index(store);
	Qobj =>
		i := qa(path);
		if(i >= len objs || objs[i] == nil)
			return nil;
		(data, err) := caldev->read(store, objs[i].collection, objs[i].uid);
		if(err != nil)
			return nil;
		return data;
	Qetag =>
		i := qa(path);
		if(i >= len objs || objs[i] == nil)
			return nil;
		(e, err) := caldev->lookup(store, objs[i].collection, objs[i].uid);
		if(e == nil)
			return nil;
		return array of byte (e.etag + "\n");
	Qdayfile =>
		return caldev->day(store, datestr(qa(path)));
	Qdayjson =>
		return caldev->dayjson(store, datestr(qa(path)));
	Qtaskindex =>
		return caldev->taskindex(store);
	Qtaskdate =>
		return caldev->taskday(store, datestr(qa(path)));
	Qtaskobj =>
		i := qa(path);
		if(i >= len todos || todos[i] == nil)
			return nil;
		(data, err) := caldev->read(store, todos[i].collection, todos[i].uid);
		if(err != nil)
			return nil;
		return data;
	Qtasketag =>
		i := qa(path);
		if(i >= len todos || todos[i] == nil)
			return nil;
		(e, err) := caldev->lookup(store, todos[i].collection, todos[i].uid);
		if(e == nil)
			return nil;
		return array of byte (e.etag + "\n");
	Qrangefile =>
		return caldev->range(store, datestr(qa(path)), datestr(qb(path)));
	}
	return nil;
}
