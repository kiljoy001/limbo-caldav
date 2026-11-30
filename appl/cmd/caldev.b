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
	Store, Entry: import caldev;

Caldevcmd: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

stderr: ref Sys->FD;
store: ref Store;
colls: array of string;
objs: array of ref Entry;
todos: array of ref Entry;
vers: int;

Qroot, Qctl, Qstatus, Qcalendar, Qindex, Qcalstatus, Qcalendars,
Quser, Qcolldir, Qobj, Qetag, Qdaydir, Qdayfile, Qdayjson, Qrangedir,
Qrangefile, Qtasksdir, Qtaskindex, Qtaskdate, Qtaskobjdir, Qtaskobj,
Qtasketag: con iota;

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
}

usage()
{
	sys->fprint(stderr, "usage: caldev [-D] [-r root] [-m mount] [-T YYYY-MM-DD]\n");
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
	arg->init(args);
	arg->setusage("caldev [-D] [-r root] [-m mount] [-T date]");
	while((o := arg->opt()) != 0)
		case o {
		'D' => styxservers->traceset(1);
		'r' => root = arg->earg();
		'm' => mountpt = arg->earg();
		'T' => today = arg->earg();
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

	styx = load Styx Styx->PATH;
	if(styx == nil)
		raise "fail:load";
	styx->init();
	styxservers = load Styxservers Styxservers->PATH;
	if(styxservers == nil)
		raise "fail:load";
	styxservers->init(styx);

	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0)
		raise "fail:pipe";
	navops := chan of ref Navop;
	spawn navigator(navops);
	(tchan, srv) := Styxserver.new(fds[0], Navigator.new(navops), qpath(Qroot, 0, 0));
	srv.msize = 65536 + Styx->IOHDRSZ;
	fds[0] = nil;
	pidc := chan of int;
	spawn serveloop(tchan, srv, pidc);
	<-pidc;

	ensuredir(mountpt);
	if(sys->mount(fds[1], nil, mountpt, Sys->MREPL|Sys->MCREATE, nil) < 0)
		raise "fail:mount";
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

navigator(navops: chan of ref Navop)
{
	while((m := <-navops) != nil){
		pick n := m {
		Stat =>
			n.reply <-= dirgen(n.path);
		Walk =>
			(d, err) := walk(n.path, n.name);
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
					ents = appendq(ents, qpath(Qcolldir, i, 0));
			Qcolldir =>
				ci := qa(n.path);
				for(i := 0; i < len objs; i++)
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

walk(parent: big, name: string): (ref Sys->Dir, string)
{
	t := qtype(parent);
	if(name == ".."){
		case t {
		Qroot => return dirgen(parent);
		Qcalendar or Qcalendars or Qdaydir or Qrangedir => return dirgen(qpath(Qroot,0,0));
		Qcolldir or Quser => return dirgen(qpath(Qcalendars,0,0));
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
		"calendar" => return dirgen(qpath(Qcalendar,0,0));
		"calendar.status" => return dirgen(qpath(Qcalstatus,0,0));
		"calendars" => return dirgen(qpath(Qcalendars,0,0));
		"day" => return dirgen(qpath(Qdaydir,0,0));
		"range" => return dirgen(qpath(Qrangedir,0,0));
		"tasks" => return dirgen(qpath(Qtasksdir,0,0));
		}
	Qcalendar =>
		if(name == "index")
			return dirgen(qpath(Qindex,0,0));
		d := daynum(name);
		if(d >= 0)
			return dirgen(qpath(Qdayfile, d, 0));
	Qcalendars =>
		if(name == "local")
			return dirgen(qpath(Quser,0,0));
	Quser =>
		for(i := 0; i < len colls; i++)
			if(colls[i] == name)
				return dirgen(qpath(Qcolldir, i, 0));
	Qcolldir =>
		ci := qa(parent);
		for(i := 0; i < len objs; i++)
			if(objs[i] != nil && objs[i].collection == colls[ci]){
				if(name == objs[i].uid + ".ics")
					return dirgen(qpath(Qobj, i, 0));
				if(name == objs[i].uid + ".etag")
					return dirgen(qpath(Qetag, i, 0));
			}
	Qtasksdir =>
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
		d := daynum(name);
		if(d >= 0)
			return dirgen(qpath(Qdayjson, d, 0));
	Qrangedir =>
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
	case t {
	Qroot => isdir = 1; mode = 8r555;
	Qctl => name = "ctl"; mode = 8r666;
	Qstatus => name = "status";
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
		name = objs[i].uid + ".ics"; mode = 8r666;
	Qetag =>
		i := qa(path);
		if(i >= len objs || objs[i] == nil)
			return (nil, Enotfound);
		name = objs[i].uid + ".etag";
	Qtasksdir => name = "tasks"; isdir = 1; mode = 8r555;
	Qtaskindex => name = "index";
	Qtaskdate => name = datestr(qa(path));
	Qtaskobjdir => name = "objects"; isdir = 1; mode = 8r555;
	Qtaskobj =>
		i := qa(path);
		if(i >= len todos || todos[i] == nil)
			return (nil, Enotfound);
		name = todos[i].uid + ".ics";
	Qtasketag =>
		i := qa(path);
		if(i >= len todos || todos[i] == nil)
			return (nil, Enotfound);
		name = todos[i].uid + ".etag";
	Qdaydir => name = "day"; isdir = 1; mode = 8r555;
	Qdayfile or Qdayjson => name = datestr(qa(path));
	Qrangedir => name = "range"; isdir = 1; mode = 8r555;
	Qrangefile => name = datestr(qa(path)) + "-" + datestr(qb(path));
	}
	d := ref sys->zerodir;
	d.name = name;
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
	"sync" =>
		# queue a sync request; calsync is external
		ensuredir(store.root + "/sync");
		fd := sys->create(store.root + "/sync/request", Sys->OWRITE, 8r666);
		if(fd == nil)
			return sys->sprint("%r");
		fd = nil;
		return nil;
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

serveloop(tchan: chan of ref Tmsg, srv: ref Styxserver, pidc: chan of int)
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
			if((gm.perm & Sys->DMDIR) || !issuffix(gm.name, ".ics")){
				srv.reply(ref Rmsg.Error(gm.tag, Ebadarg));
				continue;
			}
			uid := gm.name[0:len gm.name-4];
			if(!validname(uid)){
				srv.reply(ref Rmsg.Error(gm.tag, Ebadarg));
				continue;
			}
			ci := qa(c.path);
			if(ci >= len colls){
				srv.reply(ref Rmsg.Error(gm.tag, Enotfound));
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
			if(omode != Sys->OREAD && t != Qctl && t != Qobj){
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
			if(t == Qctl){
				cerr := ctlcmd(string gm.data);
				if(cerr != nil){
					srv.reply(ref Rmsg.Error(gm.tag, cerr));
					continue;
				}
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
			if(c == nil || qtype(c.path) != Qobj){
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
	Qstatus or Qcalstatus => return array of byte caldev->status(store);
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
