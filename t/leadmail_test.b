implement LeadmailTest;

# Watcher and SMTP: a loopback stub captures the message, a lead is
# mailed exactly once, restart does not resend, and a failed submission
# stays NEEDS-ACTION with backoff then succeeds when the server returns.

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "caldev.m";
	caldev: Caldev;
	Store, Entry: import caldev;

include "leads.m";
	leads: Leads;

LeadmailTest: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

epoch(): string
{
	fd := sys->open("/dev/time", Sys->OREAD);
	if(fd == nil)
		return "0";
	buf := array[64] of byte;
	n := sys->read(fd, buf, len buf);
	s := string buf[0:n];
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return s[0:i];
	return s;
}

replacefirst(s, old, new: string): string
{
	i := strstr(s, old);
	if(i < 0)
		return s;
	return s[0:i] + new + s[i+len old:];
}

strstr(s, sub: string): int
{
	for(i := 0; i+len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return i;
	return -1;
}

hasprefix(s, p: string): int
{
	return len s >= len p && s[0:len p] == p;
}

readline(fd: ref Sys->FD): (string, int)
{
	buf := array[1] of byte;
	out := "";
	for(;;){
		n := sys->read(fd, buf, 1);
		if(n <= 0)
			return (nil, 0);
		if(buf[0] == byte '\n')
			break;
		if(buf[0] != byte '\r')
			out += string buf;
	}
	return (out, 1);
}

append(fd: ref Sys->FD, s: string)
{
	sys->write(fd, array of byte s, len s);
}

smtpconn(fd: ref Sys->FD, capture: string)
{
	append(fd, "220 stub ESMTP\r\n");
	for(;;){
		(line, lok) := readline(fd);
		if(!lok)
			break;
		if(hasprefix(line, "EHLO")){
			append(fd, "250-stub\r\n250-AUTH PLAIN\r\n250 OK\r\n");
		}else if(hasprefix(line, "AUTH PLAIN")){
			append(fd, "334 \r\n");
			(line, lok) = readline(fd);
			append(fd, "235 authenticated\r\n");
		}else if(hasprefix(line, "MAIL FROM")){
			append(fd, "250 ok\r\n");
		}else if(hasprefix(line, "RCPT TO")){
			append(fd, "250 ok\r\n");
		}else if(hasprefix(line, "DATA")){
			append(fd, "354 end with .\r\n");
			cfd := sys->create(capture, Sys->OWRITE|Sys->OTRUNC, 8r600);
			for(;;){
				(line, lok) = readline(fd);
				if(!lok || line == ".")
					break;
				if(cfd != nil)
					append(cfd, line + "\n");
			}
			if(cfd != nil)
				cfd = nil;
			append(fd, "250 queued\r\n");
		}else if(hasprefix(line, "QUIT")){
			append(fd, "221 bye\r\n");
			break;
		}else
			append(fd, "250 ok\r\n");
	}
}

smtpaccept(ac: Sys->Connection, capture: string)
{
	for(n := 0; n < 2; n++){
		(ok, nc) := sys->listen(ac);
		if(ok < 0)
			return;
		fd := sys->open(nc.dir + "/data", Sys->ORDWR);
		if(fd != nil){
			smtpconn(fd, capture);
			fd = nil;
		}
	}
}

localaddr(dir: string): string
{
	fd := sys->open(dir + "/local", Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[128] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	s := string buf[0:n];
	i := 0;
	while(i < len s && s[i] != '\n' && s[i] != '\r' && s[i] != ' ')
		i++;
	return s[0:i];
}

readfile(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return "";
	(ok, d) := sys->fstat(fd);
	if(ok < 0)
		return "";
	buf := array[int d.length + 1] of byte;
	n := sys->read(fd, buf, len buf);
	return string buf[0:n];
}

writecfg(path, root, coll, smtp, user, passfile: string)
{
	s := "root " + root + "\n" +
		"collection " + coll + "\n" +
		"recipient scott@rentonsoftworks.com\n" +
		"from Resume Site <leads@rentonsoftworks.com>\n" +
		"smtp " + smtp + "\n" +
		"smtpuser " + user + "\n" +
		"smtppassfile " + passfile + "\n" +
		"smtpmode clear\n" +
		"interval 1\n" +
		"maxbody 4096\n" +
		"ratewindow 600\n" +
		"ratemax 5\n";
	fd := sys->create(path, Sys->OWRITE, 8r600);
	sys->write(fd, array of byte s, len s);
	fd = nil;
}

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	caldev = load Caldev Caldev->PATH;
	leads = load Leads Leads->PATH;
	if(testing == nil || caldev == nil || leads == nil)
		raise "fail:load";
	testing->init();

	root := "/tmp/leadmail-" + epoch();
	sys->create(root, Sys->OREAD, 8r777|Sys->DMDIR);
	st: ref Store;
	e: string;
	(st, e) = caldev->initstore(root);
	if(st == nil)
		raise "fail:store:" + e;
	pf := root + "/smtp.pass";
	fd := sys->create(pf, Sys->OWRITE, 8r600);
	sys->write(fd, array of byte "secret", 6);
	fd = nil;

	# Loopback SMTP stub on a dynamic port.
	(ok, ac) := sys->announce("tcp!127.0.0.1!0");
	if(ok < 0)
		raise "fail:announce";
	smtpaddr := localaddr(ac.dir);
	capture := root + "/mail.txt";
	spawn smtpaccept(ac, capture);

	cfg1 := root + "/leads1.config";
	writecfg(cfg1, root, "leads", smtpaddr, "lead@example", pf);
	c1: ref Leads->Config;
	(c1, e) = leads->config(cfg1);
	if(c1 == nil)
		raise "fail:config:" + e;

	t := testing->newT("leads watcher");
	uid: string;
	(uid, e) = leads->create(st, c1, "Alice", "alice@example.com",
		"Hello Scott", "test");
	t.assert(uid != "", "create lead: " + e);

	sent, failed: int;
	(sent, failed, e) = leads->runonce(st, c1);
	t.asserteq(sent, 1, "one mail sent: " + e);
	t.asserteq(failed, 0, "no failures");
	mail := readfile(capture);
	t.assert(strstr(mail, "From: Resume Site <leads@rentonsoftworks.com>") >= 0,
		"from header");
	t.assert(strstr(mail, "To: scott@rentonsoftworks.com") >= 0, "to header");
	t.assert(strstr(mail, "Reply-To: alice@example.com") >= 0, "reply-to");
	t.assert(strstr(mail, "Subject: New resume lead: Alice") >= 0, "subject");
	t.assert(strstr(mail, "Hello Scott") >= 0, "body");
	t.assert(strstr(mail, "Name: Alice") >= 0, "body name");

	caldev->reload(st);
	es: array of ref Entry;
	(es, e) = caldev->ls(st, "leads");
	t.asserteq(len es, 1, "one lead");
	if(len es == 1){
		data: array of byte;
		(data, e) = caldev->read(st, "leads", es[0].uid);
		s := string data;
		t.assert(strstr(s, "STATUS:COMPLETED") >= 0, "lead completed");
		t.assert(strstr(s, "X-LIMBO-MAIL-STATE:sent") >= 0, "lead sent state");
	}

	# A second pass and a fresh Store do not resend.
	n0 := len mail;
	(sent, failed, e) = leads->runonce(st, c1);
	t.asserteq(sent, 0, "second pass sends nothing");
	st2: ref Store;
	(st2, e) = caldev->initstore(root);
	(sent, failed, e) = leads->runonce(st2, c1);
	t.asserteq(sent, 0, "restart sends nothing");
	t.asserteq(len readfile(capture), n0, "mail unchanged after restart");

	# A lead left 'sending' by a crash is never resent.
	uid3: string;
	(uid3, e) = leads->create(st2, c1, "Carol", "carol@example.com",
		"Crash", "test");
	t.assert(uid3 != "", "create crash lead: " + e);
	caldev->reload(st2);
	(d3, e3) := caldev->read(st2, "leads", uid3);
	s3 := string d3;
	s3 = replacefirst(s3, "X-LIMBO-MAIL-STATE:pending",
		"X-LIMBO-MAIL-STATE:sending");
	caldev->write(st2, "leads", uid3, array of byte s3);
	n1 := len readfile(capture);
	(sent, failed, e) = leads->runonce(st2, c1);
	t.asserteq(sent, 0, "sending lead not resent");
	t.asserteq(len readfile(capture), n1, "sending lead sent no mail");

	# A dead SMTP port fails into NEEDS-ACTION with backoff.
	cfg2 := root + "/leads2.config";
	writecfg(cfg2, root, "leads", "127.0.0.1!1", "lead@example", pf);
	c2: ref Leads->Config;
	(c2, e) = leads->config(cfg2);
	uid2: string;
	(uid2, e) = leads->create(st2, c2, "Bob", "bob@example.com",
		"Second", "test");
	t.assert(uid2 != "", "create second lead: " + e);
	(sent, failed, e) = leads->runonce(st2, c2);
	t.asserteq(sent, 0, "failed send sends none");
	t.asserteq(failed, 1, "failed send counted");
	caldev->reload(st2);
	(data2, e2) := caldev->read(st2, "leads", uid2);
	s2 := string data2;
	t.assert(strstr(s2, "STATUS:NEEDS-ACTION") >= 0, "failed stays needs-action");
	t.assert(strstr(s2, "X-LIMBO-MAIL-ATTEMPTS:1") >= 0, "attempts incremented");
	t.assert(strstr(s2, "X-LIMBO-MAIL-NEXT:0") < 0, "backoff set");

	# Clear the backoff by hand and let the good stub take it.
	i := strstr(s2, "X-LIMBO-MAIL-NEXT:");
	j := strstr(s2[i:], "\r\n");
	if(i >= 0 && j >= 0){
		s2 = s2[0:i] + "X-LIMBO-MAIL-NEXT:0" + s2[i+j:];
		caldev->write(st2, "leads", uid2, array of byte s2);
	}
	(sent, failed, e) = leads->runonce(st2, c1);
	t.asserteq(sent, 1, "retry sends once: " + e);
	caldev->reload(st2);
	(data2, e2) = caldev->read(st2, "leads", uid2);
	t.assert(strstr(string data2, "STATUS:COMPLETED") >= 0, "retry completed");

	testing->reap();
	finish(t);
}

finish(t: ref Testing->T)
{
	if(testing->done(t)){
		testing->summary(1, 0, 0);
		return;
	}
	if(t.skipped){
		testing->summary(0, 0, 1);
		return;
	}
	testing->summary(1, 1, 0);
	raise "fail:lead mail tests failed";
}
