implement C9pAuth;

include "sys.m";
	sys: Sys;
include "draw.m";
include "caldev9p.m";
	c9p: Caldev9p;
	Mount: import c9p;

C9pAuth: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	c9p = load Caldev9p Caldev9p->PATH;
	if(c9p == nil)
		raise "fail:load";
	args = tl args;
	if(args == nil || tl args == nil || tl tl args == nil ||
	   tl tl tl args == nil)
		raise "fail:usage";
	action := hd args;
	addr := hd tl args;
	mnt := hd tl tl args;
	key := hd tl tl tl args;
	uid := "a";
	if(tl tl tl tl args != nil)
		uid = hd tl tl tl tl args;
	m := ref Mount(addr, "key=" + key, "none", 1);
	e := c9p->mount(m, mnt);
	if(e != nil){
		sys->print("auth mount failed: %s\n", e);
		raise "fail:mount";
	}
	if(action == "read"){
		fd := sys->open(mnt + "/calendars/local/cal/" + uid + ".ics",
			Sys->OREAD);
		if(fd == nil)
			raise "fail:open";
		buf := array[8192] of byte;
		n := sys->read(fd, buf, len buf);
		fd = nil;
		if(n <= 0)
			raise "fail:read";
		sys->print("%s\n", string buf[0:n]);
	}else if(action == "write"){
		body := array of byte ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"+
			"BEGIN:VEVENT\r\nUID:"+uid+"\r\n"+
			"DTSTAMP:20260101T000000Z\r\nDTSTART:20260115T090000Z\r\n"+
			"DTEND:20260115T100000Z\r\nSUMMARY:From auth B\r\n"+
			"END:VEVENT\r\nEND:VCALENDAR\r\n");
		fd := sys->create(mnt + "/calendars/local/cal/" + uid + ".ics",
			Sys->OWRITE, 8r666);
		if(fd == nil)
			raise "fail:create";
		sys->write(fd, body, len body);
		fd = nil;
		sys->print("auth write ok\n");
	}else
		raise "fail:action";
	c9p->unmount(mnt);
}
