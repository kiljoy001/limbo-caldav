implement SeedStore;

include "sys.m";
	sys: Sys;
include "draw.m";
include "caldev.m";
	caldev: Caldev;
	Store, Entry, Meta: import caldev;

SeedStore: module {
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
	caldev = load Caldev Caldev->PATH;
	if(caldev == nil)
		raise "fail:caldev";
	if(args == nil || tl args == nil)
		raise "fail:args";
	root := hd tl args;
	sys->create(root, Sys->OREAD, 8r777|Sys->DMDIR);
	st: ref Store;
	e: string;
	(st, e) = caldev->initstore(root);
	if(st == nil)
		raise "fail:store:" + e;
	e = caldev->setmeta(st, "cal",
		ref Meta("cal", "", "", "", "", "VEVENT" :: nil));
	if(e != nil)
		raise "fail:meta:" + e;
	se: ref Entry;
	(se, e) = caldev->write(st, "cal", "a", event("a", "Seed"));
	if(e != nil)
		raise "fail:seed:" + e;
	sys->print("seeded %s\n", root);
}
