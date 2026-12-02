implement Syncshow;

include "sys.m";
	sys: Sys;
include "draw.m";
include "arg.m";
	arg: Arg;
include "caldev.m";
include "calsrv.m";
	calsrv: Calsrv;
	Server: import calsrv;

Syncshow: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	calsrv = load Calsrv Calsrv->PATH;
	if(calsrv == nil)
		raise "fail:load";
	root := "/store";
	token := "";
	arg = load Arg Arg->PATH;
	arg->init(args);
	while((o := arg->opt()) != 0)
		case o {
		'r' => root = arg->arg();
		't' => token = arg->arg();
		* => ;
		}
	s: ref Server;
	e: string;
	(s, e) = calsrv->open(root, "http://127.0.0.1:5232");
	if(s == nil)
		raise "fail:open:" + e;
	req := "<?xml version=\"1.0\"?><D:sync-collection xmlns:D=\"DAV:\">" +
		"<D:sync-token>" + token + "</D:sync-token>" +
		"<D:sync-level>1</D:sync-level><D:prop><D:getetag/></D:prop>" +
		"</D:sync-collection>";
	r := s.report("local", "/calendars/local/cal/", array of byte req);
	sys->print("%s\n", string r.body);
}
