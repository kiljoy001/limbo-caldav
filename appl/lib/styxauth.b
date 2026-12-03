implement Styxauth;

# Announce a TCP address and, for each connection, run the Inferno
# station-to-station authentication before handing the fd to the caller.
# With auth=0 the connection is passed through (the -A loopback mode).
# An auth handshake that sends nothing is cut at authtimeout seconds;
# failed handshakes from one source are counted and lock that source for
# locksecs after maxfail, like the authsrv/keyfs lockout.
#
# The per-source counters live in one state process per listener: a
# handler is a separate process and a plain module-global list would be
# private to it.

include "sys.m";
	sys: Sys;

include "draw.m";

include "keyring.m";

include "security.m";
	authmod: Auth;

include "styxauth.m";

ai:	ref Keyring->Authinfo;
algs:	list of string;
useauth:	int;
authtimeout:	int;
maxfail:	int;
locksecs:	int;

Fail: adt {
	ip:	string;
	n:	int;
	until:	big;
};

# (ip, event, reply); event 0 is a check, -1 a failure, 1 a success.
Req: adt {
	ip:	string;
	ev:	int;
	reply:	chan of int;
};

init(keyfile: string, algs0: list of string, auth: int): string
{
	sys = load Sys Sys->PATH;
	authmod = load Auth Auth->PATH;
	if(sys == nil || authmod == nil)
		return "styxauth: cannot load Auth";
	algs = algs0;
	useauth = auth;
	authtimeout = 10;
	maxfail = 10;
	locksecs = 60;
	if(!auth)
		return nil;
	spec := keyfile;
	if(len spec > 0 && spec[0] == '/')
		spec = "key=" + spec;
	ai = authmod->key(spec);
	if(ai == nil)
		return "styxauth: cannot read key " + keyfile;
	return nil;
}

# Test and deployment knobs.  Set them before listenaddr: a listener
# copies the limits into its state process.
settimeout(sec: int)
{
	if(sec > 0)
		authtimeout = sec;
}

setlimits(n, secs: int)
{
	if(n > 0)
		maxfail = n;
	if(secs > 0)
		locksecs = secs;
}

nowsec(): big
{
	fd := sys->open("/dev/time", Sys->OREAD);
	if(fd == nil)
		return big 0;
	buf := array[64] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return big 0;
	s := string buf[0:n];
	v := big 0;
	for(i := 0; i < len s; i++){
		if(s[i] < '0' || s[i] > '9')
			break;
		v = v*big 10 + big (int s[i] - '0');
	}
	# /dev/time is microseconds in this emu.
	return v / big 1000000;
}

stateproc(req: chan of Req, maxf, locks: int)
{
	fails: list of ref Fail;
	for(;;){
		r := <-req;
		if(r.ev == 0){
			ok := 1;
			for(l := fails; l != nil; l = tl l)
				if((hd l).ip == r.ip){
					if((hd l).until > nowsec())
						ok = 0;
					else if((hd l).until != big 0){
						(hd l).until = big 0;
						(hd l).n = 0;
					}
				}
			r.reply <-= ok;
			continue;
		}
		if(r.ev > 0){
			n: list of ref Fail;
			for(l := fails; l != nil; l = tl l)
				if((hd l).ip != r.ip)
					n = hd l :: n;
			fails = n;
			continue;
		}
		f: ref Fail;
		for(l := fails; l != nil; l = tl l)
			if((hd l).ip == r.ip)
				f = hd l;
		if(f == nil){
			f = ref Fail(r.ip, 0, big 0);
			fails = f :: fails;
		}
		f.n++;
		if(f.n >= maxf){
			f.n = 0;
			f.until = nowsec() + big locks;
		}
	}
}

localaddr(dir: string): string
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

listen(addr: string, serve: ref fn(fd: ref Sys->FD, user: string): string): string
{
	(e, nil) := listenaddr(addr, serve);
	return e;
}

listenaddr(addr: string, serve: ref fn(fd: ref Sys->FD, user: string): string):
	(string, string)
{
	(ok, ac) := sys->announce(addr);
	if(ok < 0)
		return ("styxauth: announce: " + sys->sprint("%r"), nil);
	req := chan of Req;
	spawn stateproc(req, maxfail, locksecs);
	spawn accept(ac, serve, req);
	return (nil, localaddr(ac.dir));
}

accept(ac: Sys->Connection,
       serve: ref fn(fd: ref Sys->FD, user: string): string,
       req: chan of Req)
{
	for(;;){
		(ok, nc) := sys->listen(ac);
		if(ok < 0)
			return;
		ip := remoteof(nc.dir);
		if(useauth){
			reply := chan[1] of int;
			req <-= Req(ip, 0, reply);
			if(<-reply == 0){
				fd := sys->open(nc.dir + "/data", Sys->ORDWR);
				fd = nil;
				continue;
			}
		}
		fd := sys->open(nc.dir + "/data", Sys->ORDWR);
		if(fd != nil)
			spawn serveconn(fd, serve, ip, req);
	}
}

remoteof(dir: string): string
{
	fd := sys->open(dir + "/remote", Sys->OREAD);
	if(fd == nil)
		return "unknown";
	buf := array[128] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return "unknown";
	s := string buf[0:n];
	i := 0;
	while(i < len s && s[i] != '!')
		i++;
	return s[0:i];
}

Gate: adt { done: int; };

killgrp(pid: int)
{
	fd := sys->open("#p/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "killgrp");
}

authsleep(tm: chan of int, secs: int, g: ref Gate)
{
	for(i := 0; i < secs * 10; i++){
		sys->sleep(100);
		if(g.done)
			return;
	}
	tm <-= 1;
}

authworker(fd: ref Sys->FD, res: chan of (ref Sys->FD, string),
	   pidc: chan of int)
{
	pid := sys->pctl(Sys->NEWPGRP, nil);
	pidc <-= pid;
	(afd, id) := authmod->server(algs, ai, fd, 0);
	res <-= (afd, id);
}

serveconn(fd: ref Sys->FD, serve: ref fn(fd: ref Sys->FD, user: string): string,
	  ip: string, req: chan of Req)
{
	user := "";
	if(useauth){
		if(authtimeout <= 0){
			(afd, id) := authmod->server(algs, ai, fd, 0);
			if(afd == nil){
				req <-= Req(ip, -1, nil);
				return;
			}
			fd = afd;
			user = id;
		}else{
			res := chan[1] of (ref Sys->FD, string);
			pidc := chan[1] of int;
			spawn authworker(fd, res, pidc);
			pid := <-pidc;
			g := ref Gate(0);
			tm := chan[1] of int;
			spawn authsleep(tm, authtimeout, g);
			ok := 0;
			alt {
			(afd, id) := <-res =>
				g.done = 1;
				if(afd != nil){
					fd = afd;
					user = id;
					ok = 1;
				}
			<-tm =>
				if(pid >= 0)
					killgrp(pid);
			}
			if(!ok){
				req <-= Req(ip, -1, nil);
				return;
			}
		}
		req <-= Req(ip, 1, nil);
	}
	serve(fd, user);
}
