implement Styxauth;

# Announce a TCP address and, for each connection, run the Inferno
# station-to-station authentication before handing the fd to the caller.
# With auth=0 the connection is passed through (the -A loopback mode).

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

init(keyfile: string, algs0: list of string, auth: int): string
{
	sys = load Sys Sys->PATH;
	authmod = load Auth Auth->PATH;
	if(sys == nil || authmod == nil)
		return "styxauth: cannot load Auth";
	algs = algs0;
	useauth = auth;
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

listen(addr: string, serve: ref fn(fd: ref Sys->FD, user: string): string): string
{
	(ok, ac) := sys->announce(addr);
	if(ok < 0)
		return "styxauth: announce: " + sys->sprint("%r");
	spawn accept(ac, serve);
	return nil;
}

accept(ac: Sys->Connection, serve: ref fn(fd: ref Sys->FD, user: string): string)
{
	for(;;){
		(ok, nc) := sys->listen(ac);
		if(ok < 0)
			return;
		fd := sys->open(nc.dir + "/data", Sys->ORDWR);
		if(fd != nil)
			spawn serveconn(fd, serve);
	}
}

serveconn(fd: ref Sys->FD, serve: ref fn(fd: ref Sys->FD, user: string): string)
{
	user := "";
	if(useauth){
		(afd, id) := authmod->server(algs, ai, fd, 0);
		if(afd == nil)
			return;
		fd = afd;
		user = id;
	}
	serve(fd, user);
}
