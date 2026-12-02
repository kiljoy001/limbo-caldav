implement C9pClient;

# Test client for the two-emu no-auth smoke: mount a remote caldev tree
# with caldev9p, then write, read or list one object.

include "sys.m";
	sys: Sys;

include "draw.m";

include "caldev9p.m";
	c9p: Caldev9p;
	Mount: import c9p;

C9pClient: module {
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

listlen(l: list of string): int
{
	n := 0;
	for(; l != nil; l = tl l)
		n++;
	return n;
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	c9p = load Caldev9p Caldev9p->PATH;
	if(sys == nil || c9p == nil)
		raise "fail:load";
	args = tl args;
	if(args == nil)
		raise "fail:usage";
	action := hd args;
	args = tl args;
	if(listlen(args) < 3)
		raise "fail:usage";
	addr := hd args;
	mnt := hd tl args;
	coll := hd tl tl args;
	m := ref Mount(addr, "", "", 0);
	if((e := c9p->mount(m, mnt)) != nil){
		sys->print("c9p mount failed: %s\n", e);
		raise "fail:mount:" + e;
	}
	err: string;
	case action {
	"write" =>
		if(listlen(args) < 5)
			raise "fail:usage";
		uid := hd tl tl tl args;
		summary := hd tl tl tl tl args;
		path := mnt + "/calendars/local/" + coll + "/" + uid + ".ics";
		fd := sys->create(path, Sys->OWRITE, 8r666);
		if(fd == nil)
			err = "create: " + sys->sprint("%r");
		else{
			body := event(uid, summary);
			if(sys->write(fd, body, len body) != len body)
				err = "write: " + sys->sprint("%r");
			fd = nil;
		}
	"read" =>
		if(listlen(args) < 4)
			raise "fail:usage";
		uid := hd tl tl tl args;
		path := mnt + "/calendars/local/" + coll + "/" + uid + ".ics";
		fd := sys->open(path, Sys->OREAD);
		if(fd == nil)
			err = "open: " + sys->sprint("%r");
		else{
			buf := array[8192] of byte;
			n := sys->read(fd, buf, len buf);
			fd = nil;
			if(n <= 0)
				err = "read: " + sys->sprint("%r");
			else
				sys->print("%s\n", string buf[0:n]);
		}
	"list" =>
		fd := sys->open(mnt + "/calendars/local/" + coll, Sys->OREAD);
		if(fd == nil)
			err = "list: " + sys->sprint("%r");
		else{
			for(;;){
				(n, dirs) := sys->dirread(fd);
				if(n <= 0)
					break;
				for(i := 0; i < n; i++)
					sys->print("%s\n", dirs[i].name);
			}
			fd = nil;
		}
	"etag" =>
		if(listlen(args) < 4)
			raise "fail:usage";
		uid := hd tl tl tl args;
		fd := sys->open(mnt + "/calendars/local/" + coll + "/" +
			uid + ".etag", Sys->OREAD);
		if(fd == nil)
			err = "etag: " + sys->sprint("%r");
		else{
			buf := array[256] of byte;
			n := sys->read(fd, buf, len buf);
			fd = nil;
			if(n <= 0)
				err = "etag read: " + sys->sprint("%r");
			else
				sys->print("%s", string buf[0:n]);
		}
	"lock" =>
		if(listlen(args) < 4)
			raise "fail:usage";
		uid := hd tl tl tl args;
		fd := sys->create(mnt + "/calendars/local/" + coll + "/" +
			uid + ".lock", Sys->OWRITE|Sys->OEXCL, 8r666);
		if(fd == nil)
			err = "lock: " + sys->sprint("%r");
		else{
			fd = nil;
			sys->print("lock ok\n");
			# hold the mount open while the peer tries the lock
			sys->sleep(30000);
		}
	* =>
		err = "unknown action " + action;
	}
	c9p->unmount(mnt);
	if(err != nil){
		sys->print("c9p %s failed: %s\n", action, err);
		raise "fail:" + err;
	}
	sys->print("c9p %s ok\n", action);
}
