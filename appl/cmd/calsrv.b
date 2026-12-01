implement Calsrvcmd;

#
# calsrv: the CalDAV server.  It loads the store, the ACLs and the TLS
# pair, then accepts TLS connections and hands them to Calsrv.Front.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "arg.m";
	arg: Arg;

include "caldev.m";

include "calsrv.m";
	calsrv: Calsrv;

Calsrvcmd: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

stderr: ref Sys->FD;
root := "/";
base := "https://localhost:5232";
addr := "tcp!*!5232";
authaddr := "/mnt/authsrv";
certfile := "/tls/cert.pem";
keyfile := "/tls/key.pem";
alpn := "http/1.1";
handshake := 0;
cfgpath := "";

usage()
{
	sys->fprint(stderr, "usage: calsrv [-f config] [-r root] [-u base] " +
		"[-a addr] [-m authsrv] [-c cert] [-k key] [-A alpn] " +
		"[-t seconds]\n");
	raise "fail:usage";
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	if(sys == nil)
		raise "fail:no Sys";
	stderr = sys->fildes(2);
	calsrv = load Calsrv Calsrv->PATH;
	if(calsrv == nil){
		sys->fprint(stderr, "calsrv: can't load %s: %r\n", Calsrv->PATH);
		raise "fail:load";
	}
	arg = load Arg Arg->PATH;
	if(arg == nil){
		sys->fprint(stderr, "calsrv: can't load Arg: %r\n");
		raise "fail:load";
	}
	arg->init(args);
	while((o := arg->opt()) != 0)
		case o {
		'r' => root = arg->arg();
		'u' => base = arg->arg();
		'a' => addr = arg->arg();
		'm' => authaddr = arg->arg();
		'c' => certfile = arg->arg();
		'k' => keyfile = arg->arg();
		'A' => alpn = arg->arg();
		't' => handshake = int arg->arg();
		'f' => cfgpath = arg->arg();
		* => usage();
		}
	if(arg->argv() != nil)
		usage();
	if(root == nil || base == nil || addr == nil || authaddr == nil ||
	   certfile == nil || keyfile == nil || alpn == nil)
		usage();
	e: string;
	laddr: string;
	if(cfgpath != ""){
		(c, ce) := calsrv->config(cfgpath);
		if(c == nil){
			sys->fprint(stderr, "calsrv: %s\n", ce);
			raise "fail:config";
		}
		(e, laddr) = calsrv->servetlsconfig(c);
	}else
		(e, laddr) = calsrv->servetls(addr, root, base, authaddr,
			certfile, keyfile, alpn, handshake);
	if(e != nil){
		sys->fprint(stderr, "calsrv: %s\n", e);
		raise "fail:listen";
	}
	if(laddr != nil)
		sys->fprint(stderr, "calsrv: listening on %s\n", laddr);
	for(;;)
		sys->sleep(60*1000);
}
