implement Authsrvcmd;

#
# authsrv: the local password check service.  It posts one file,
# userpasswd, at addr and verifies credentials against the keyfs tree
# keydb.  It returns ok/deny/throttled and an account version, never a
# secret.  It must run as the keyfs owner, like logind, because keyfs
# serves only the user that started it.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "arg.m";
	arg: Arg;

include "authsrv.m";
	authsrv: Authsrv;

Authsrvcmd: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

stderr: ref Sys->FD;
addr := "/mnt/authsrv";
keydb := "/mnt/keys";

usage()
{
	sys->fprint(stderr, "usage: authsrv [-m addr] [-k keydb]\n");
	raise "fail:usage";
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	if(sys == nil)
		raise "fail:no Sys";
	stderr = sys->fildes(2);
	authsrv = load Authsrv Authsrv->PATH;
	if(authsrv == nil){
		sys->fprint(stderr, "authsrv: can't load %s: %r\n", Authsrv->PATH);
		raise "fail:load";
	}
	arg = load Arg Arg->PATH;
	if(arg == nil){
		sys->fprint(stderr, "authsrv: can't load Arg: %r\n");
		raise "fail:load";
	}
	arg->init(args);
	while((o := arg->opt()) != 0)
		case o {
		'm' => addr = arg->arg();
		'k' => keydb = arg->arg();
		* => usage();
		}
	if(arg->argv() != nil)
		usage();
	e := authsrv->post(addr, keydb);
	if(e != nil){
		sys->fprint(stderr, "authsrv: %s\n", e);
		raise "fail:post";
	}
	for(;;)
		sys->sleep(60*1000);
}
