implement Lockwrite;

include "sys.m";
	sys: Sys;
include "draw.m";
include "arg.m";
	arg: Arg;

Lockwrite: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

stderr: ref Sys->FD;

readfile(path: string): array of byte
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	(ok, d) := sys->fstat(fd);
	if(ok < 0){
		fd = nil;
		return nil;
	}
	a := array[int d.length] of byte;
	n := sys->read(fd, a, len a);
	fd = nil;
	if(n <= 0)
		return nil;
	return a[0:n];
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

writefile(path: string, a: array of byte): string
{
	fd := sys->create(path, Sys->OWRITE, 8r600);
	if(fd == nil)
		return sys->sprint("%r");
	n := sys->write(fd, a, len a);
	fd = nil;
	if(n != len a)
		return sys->sprint("%r");
	return nil;
}

ensuredir(path: string)
{
	if(sys->open(path, Sys->OREAD) != nil)
		return;
	sys->create(path, Sys->OREAD, 8r777|Sys->DMDIR);
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	store, mnt, coll, uid, bodyfile, basefile, name: string;
	arg = load Arg Arg->PATH;
	if(arg == nil)
		raise "fail:arg";
	arg->init(args);
	while((o := arg->opt()) != 0)
		case o {
		's' => store = arg->arg();
		'm' => mnt = arg->arg();
		'c' => coll = arg->arg();
		'u' => uid = arg->arg();
		'b' => bodyfile = arg->arg();
		'e' => basefile = arg->arg();
		'n' => name = arg->arg();
		* => ;
		}
	if(store == nil || mnt == nil || coll == nil || uid == nil ||
	   bodyfile == nil || basefile == nil || name == nil){
		sys->fprint(stderr, "usage: lockwrite -s store -m mount -c coll -u uid -b body -e base -n name\n");
		raise "fail:usage";
	}
	base := trim(string readfile(basefile));
	cur := trim(string readfile(mnt + "/calendars/local/" + coll +
		"/" + uid + ".etag"));
	lock := mnt + "/calendars/local/" + coll + "/" + uid + ".lock";
	probe := 0;
	(probe, nil) = sys->stat(lock);
	if(probe == 0)
		sys->print("lockprobe present\n");
	else
		sys->print("lockprobe absent\n");
	if(base == "" || cur == "")
		raise "fail:no-etag";
	fd := sys->create(lock, Sys->OWRITE|Sys->OEXCL, 8r666);
	if(fd != nil){
		body := readfile(bodyfile);
		wfd := sys->create(mnt + "/calendars/local/" + coll + "/" +
			uid + ".ics", Sys->OWRITE, 8r666);
		if(wfd != nil){
			sys->write(wfd, body, len body);
			wfd = nil;
		}
		fd = nil;
		sys->remove(lock);
		sys->print("won\n");
		return;
	}
	if(cur == base){
		sys->print("locked but etag unchanged\n");
		return;
	}
	lb := readfile(bodyfile);
	remote := readfile(mnt + "/calendars/local/" + coll + "/" +
		uid + ".ics");
	cdir := store + "/federation/conflict/" + name;
	ensuredir(store + "/federation");
	ensuredir(store + "/federation/conflict");
	ensuredir(cdir);
	e1 := writefile(cdir + "/" + uid + ".local.ics", lb);
	e2 := writefile(cdir + "/" + uid + ".remote.ics", remote);
	if(e1 != nil || e2 != nil){
		sys->fprint(stderr, "lockwrite: conflict: %s %s\n", e1, e2);
		raise "fail:conflict-write";
	}
	sys->print("lost conflict base=%s now=%s\n", base, cur);
}
