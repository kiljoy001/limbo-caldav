implement Leadsd;

# Watcher for the resume-site leads collection.  -f config, -o once.
# Sends one plain-text mail per NEEDS-ACTION lead through the tree's
# SMTP client; state lives in the VTODO, so a restart does not resend.

include "sys.m";
	sys: Sys;

include "draw.m";

include "arg.m";
	arg: Arg;

include "caldev.m";
	caldev: Caldev;
	Store: import caldev;

include "leads.m";
	leads: Leads;

Leadsd: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

usage()
{
	sys->fprint(sys->fildes(2), "usage: leadsd -f config [-o]\n");
	raise "fail:usage";
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	caldev = load Caldev Caldev->PATH;
	leads = load Leads Leads->PATH;
	arg = load Arg Arg->PATH;
	if(caldev == nil || leads == nil || arg == nil)
		raise "fail:load";
	cfgpath := "";
	once := 0;
	arg->init(args);
	while((o := arg->opt()) != 0)
		case o {
		'f' => cfgpath = arg->arg();
		'o' => once = 1;
		* => usage();
		}
	arg->argv();
	if(cfgpath == "")
		usage();
	e: string;
	c: ref Leads->Config;
	(c, e) = leads->config(cfgpath);
	if(c == nil)
		raise "fail:config: " + e;
	st: ref Store;
	(st, e) = caldev->initstore(c.root);
	if(st == nil)
		raise "fail:store: " + e;
	for(;;){
		(sent, failed, e2) := leads->runonce(st, c);
		e = e2;
		if(e != nil)
			sys->fprint(sys->fildes(2), "leadsd: %s\n", e);
		else
			sys->print("leadsd: sent %d failed %d\n", sent, failed);
		if(once)
			return;
		sys->sleep(c.interval * 1000);
	}
}
