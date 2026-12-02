implement Storeput;

include "sys.m";
	sys: Sys;
include "draw.m";
include "arg.m";
	arg: Arg;
include "caldev.m";
include "calsrv.m";
	calsrv: Calsrv;
	Server: import calsrv;

Storeput: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

event(uid, summary: string): array of byte
{
	return array of byte ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"+
		"PRODID:-//limbo-caldav//EN\r\nBEGIN:VEVENT\r\nUID:"+uid+"\r\n"+
		"DTSTAMP:20260101T000000Z\r\nDTSTART:20260115T090000Z\r\n"+
		"DTEND:20260115T100000Z\r\nSUMMARY:"+summary+"\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	calsrv = load Calsrv Calsrv->PATH;
	if(calsrv == nil)
		raise "fail:load";
	root := "/store";
	uid := "c";
	summary := "From HTTP";
	edit := 0;
	arg = load Arg Arg->PATH;
	arg->init(args);
	while((o := arg->opt()) != 0)
		case o {
		'r' => root = arg->arg();
		'u' => uid = arg->arg();
		's' => summary = arg->arg();
		'e' => edit = 1;
		* => ;
		}
	s: ref Server;
	e: string;
	(s, e) = calsrv->open(root, "http://127.0.0.1:5232");
	if(s == nil)
		raise "fail:open:" + e;
	cond := "*";
	if(edit)
		cond = "";
	r := s.put("local", "/calendars/local/cal/" + uid + ".ics",
		event(uid, summary), "", cond);
	sys->print("storeput %d\n", r.status);
	if(r.status != 201 && r.status != 204)
		raise "fail:put";
}
