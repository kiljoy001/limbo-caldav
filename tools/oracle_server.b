implement OracleServer;

# Test-only plain HTTP holder for the Radicale oracle diff.  It is the
# same Calsrv.Front and httpd.serve the product uses, without TLS and
# with a fixed verifier, so the oracle compares CalDAV semantics.

include "sys.m";
	sys: Sys;

include "draw.m";

include "arg.m";
	arg: Arg;

include "caldev.m";
	caldev: Caldev;
	Store, Entry: import caldev;

include "calsrv.m";
	calsrv: Calsrv;
	Server, Front, Acl: import calsrv;

httpd: Httpd;

OracleServer: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

stderr: ref Sys->FD;
gfront: ref Front;

verify(user, pass: string): int
{
	return pass == "secret" && (user == "ann" || user == "bob");
}

servefront(r: ref Httpd->Request): ref Httpd->Response
{
	return gfront.serve(r);
}

event(uid, summary: string): array of byte
{
	return array of byte ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"+
		"PRODID:-//limbo-caldav//EN\r\nBEGIN:VEVENT\r\nUID:"+uid+"\r\n"+
		"DTSTAMP:20260101T000000Z\r\nDTSTART:20260115T090000Z\r\n"+
		"DTEND:20260115T100000Z\r\nSUMMARY:"+summary+"\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n");
}

usage()
{
	sys->fprint(stderr, "usage: oracle_server -a addr -r root\n");
	raise "fail:usage";
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	caldev = load Caldev Caldev->PATH;
	calsrv = load Calsrv Calsrv->PATH;
	httpd = load Httpd Httpd->PATH;
	if(caldev == nil || calsrv == nil || httpd == nil)
		raise "fail:load";
	addr := "tcp!127.0.0.1!52341";
	root := "/tmp/oracle-store";
	arg = load Arg Arg->PATH;
	arg->init(args);
	while((o := arg->opt()) != 0)
		case o {
		'a' => addr = arg->arg();
		'r' => root = arg->arg();
		* => usage();
		}
	if(arg->argv() != nil)
		usage();
	sys->create(root, Sys->OREAD, 8r777|Sys->DMDIR);
	st: ref Store;
	e: string;
	(st, e) = caldev->initstore(root);
	if(st == nil)
		raise "fail:store:" + e;
	se: ref Entry;
	(se, e) = caldev->write(st, "cal", "a", event("a", "Seed"));
	if(e != nil)
		raise "fail:seed:" + e;
	afd := sys->create(root + "/acl", Sys->OWRITE, 8r600);
	if(afd != nil){
		sys->fprint(afd, "ann cal rw\nbob cal r\n");
		afd = nil;
	}
	a: ref Acl;
	(a, e) = calsrv->loadacl(root);
	srv: ref Server;
	(srv, e) = calsrv->open(root, "http://127.0.0.1:52341");
	if(srv == nil)
		raise "fail:open:" + e;
	gfront = calsrv->front(srv, a, verify);
	if((e = httpd->serve(addr, servefront, nil)) != nil)
		raise "fail:serve:" + e;
	for(;;)
		sys->sleep(60*1000);
}
