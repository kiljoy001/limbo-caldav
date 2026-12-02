implement Caldev9p;

# The client side of the 9P transport: dial, optionally authenticate
# with Auth->key/Auth->client, then mount the remote caldev tree.

include "sys.m";
	sys: Sys;

include "draw.m";

include "keyring.m";

include "security.m";
	auth: Auth;

include "caldev9p.m";

init(): string
{
	if(sys == nil){
		sys = load Sys Sys->PATH;
		if(sys == nil)
			return "caldev9p: cannot load Sys";
	}
	if(auth == nil){
		auth = load Auth Auth->PATH;
		if(auth == nil)
			return "caldev9p: cannot load Auth";
		if((e := auth->init()) != nil)
			return e;
	}
	return nil;
}

mount(m: ref Mount, mntpt: string): string
{
	if((e := init()) != nil)
		return e;
	if(m == nil || m.addr == nil || m.addr == "")
		return "caldev9p: no address";
	if(mntpt == nil || mntpt == "")
		return "caldev9p: no mount point";
	if(m.auth && (m.keyspec == nil || m.keyspec == ""))
		return "caldev9p: authentication needs a key";
	if(sys->create(mntpt, Sys->OREAD, 8r777|Sys->DMDIR) == nil){
		(ok, nil) := sys->stat(mntpt);
		if(ok < 0)
			return "caldev9p: mount point: " + sys->sprint("%r");
	}
	(ok, nc) := sys->dial(m.addr, nil);
	if(ok < 0)
		return "caldev9p: dial " + m.addr + ": " + sys->sprint("%r");
	fd := nc.dfd;
	if(fd == nil)
		return "caldev9p: no connection fd";
	if(m.auth){
		ai := auth->key(m.keyspec);
		if(ai == nil)
			return "caldev9p: cannot read key " + m.keyspec;
		(afd, id) := auth->client(m.alg, ai, fd);
		if(afd == nil)
			return "caldev9p: auth: " + id;
		fd = afd;
	}
	if(sys->mount(fd, nil, mntpt, Sys->MREPL|Sys->MCREATE, nil) < 0)
		return "caldev9p: mount " + mntpt + ": " + sys->sprint("%r");
	return nil;
}

unmount(mntpt: string): string
{
	if(init() != nil)
		return "caldev9p: cannot load Sys";
	if(mntpt == nil || mntpt == "")
		return "caldev9p: no mount point";
	if(sys->unmount(nil, mntpt) < 0)
		return "caldev9p: unmount " + mntpt + ": " + sys->sprint("%r");
	return nil;
}
