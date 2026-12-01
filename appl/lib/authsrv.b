implement Authsrv;

# The local password check service and its client.  The service reads
# the existing keyfs tree and returns only ok/deny/throttled plus an
# account version, never a secret.  The password is used for this call
# only; it is not cached or logged.

include "sys.m";
	sys: Sys;

include "daytime.m";
	daytime: Daytime;

include "keyring.m";
	keyring: Keyring;

include "security.m";
	login: Login;

include "authsrv.m";

addr := "/mnt/authsrv";

init(a: string): string
{
	if(sys == nil){
		sys = load Sys Sys->PATH;
		if(sys == nil)
			return "authsrv: no Sys";
	}
	if(a != nil && a != "")
		addr = a;
	return nil;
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

trim(s: string): string
{
	i := len s;
	while(i > 0){
		c := s[i-1];
		if(c != ' ' && c != '\t' && c != '\n' && c != '\r')
			break;
		i--;
	}
	j := 0;
	while(j < i){
		c := s[j];
		if(c != ' ' && c != '\t' && c != '\n' && c != '\r')
			break;
		j++;
	}
	return s[j:i];
}

isdigits(s: string): int
{
	if(s == "")
		return 0;
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return 0;
	return 1;
}

parsebig(s: string): (big, int)
{
	if(!isdigits(s))
		return (big 0, 0);
	v := big 0;
	for(i := 0; i < len s; i++)
		v = v * big 10 + big (int s[i] - '0');
	return (v, 1);
}

# one account name, as keyfs holds it: no path and no line break
okname(s: string): int
{
	if(s == "" || s == "." || s == ".." || len s > 255)
		return 0;
	for(i := 0; i < len s; i++){
		c := int s[i];
		if(c == 0 || c == '/' || c == '\n' || c == '\r')
			return 0;
	}
	return 1;
}

hasnewline(a: array of byte): int
{
	for(i := 0; i < len a; i++)
		if(a[i] == byte '\n' || a[i] == byte '\r')
			return 1;
	return 0;
}

# The account version: a hash of the secret keyfs holds.  It changes
# exactly when the secret does, which is what a credential cache checks.
accountver(s: array of byte): big
{
	h := int 16r811c9dc5;
	for(i := 0; i < len s; i++)
		h = (h ^ int s[i]) * 16r01000193;
	return big (h & 16r7FFFFFFF);
}

ask(req: string): (string, string)
{
	fd := sys->open(addr + "/userpasswd", Sys->ORDWR);
	if(fd == nil)
		return ("", "authsrv: " + sys->sprint("%r"));
	a := array of byte req;
	n := 0;
	while(n < len a){
		m := sys->write(fd, a[n:], len a - n);
		if(m <= 0){
			fd = nil;
			return ("", "authsrv write: " + sys->sprint("%r"));
		}
		n += m;
	}
	sys->seek(fd, big 0, Sys->SEEKSTART);
	buf := array[256] of byte;
	m := sys->read(fd, buf, len buf);
	fd = nil;
	if(m <= 0)
		return ("", "authsrv: no reply");
	return (trim(string buf[0:m]), nil);
}

parsereply(line: string): Reply
{
	(nf, f) := sys->tokenize(line, " ");
	if(nf < 1)
		return Reply(Deny, big 0, "authsrv: bad reply");
	kind := hd f;
	rest := "";
	if(nf >= 2)
		rest = line[len kind + 1:];
	if(kind == "ok" || kind == "version"){
		v := big 0;
		if(rest != ""){
			ok: int;
			(v, ok) = parsebig(rest);
			if(ok == 0)
				return Reply(Deny, big 0, "authsrv: bad version");
		}
		return Reply(Ok, v, nil);
	}
	if(kind == "throttled")
		return Reply(Throttled, big 0, rest);
	if(kind == "deny")
		return Reply(Deny, big 0, rest);
	return Reply(Deny, big 0, "authsrv: bad reply");
}

userpasswd(user: string, password: array of byte): Reply
{
	if(sys == nil){
		e := init(addr);
		if(e != nil)
			return Reply(Deny, big 0, e);
	}
	if(!okname(user))
		return Reply(Deny, big 0, "bad user name");
	if(hasnewline(password))
		return Reply(Deny, big 0, "bad password");
	(line, e) := ask(user + "\n" + string password + "\n");
	if(e != nil)
		return Reply(Deny, big 0, e);
	return parsereply(line);
}

version(user: string): Reply
{
	if(sys == nil){
		e := init(addr);
		if(e != nil)
			return Reply(Deny, big 0, e);
	}
	if(!okname(user))
		return Reply(Deny, big 0, "bad user name");
	(line, e) := ask("version " + user + "\n");
	if(e != nil)
		return Reply(Deny, big 0, e);
	return parsereply(line);
}

#
# service
#

Sreq: adt {
	fid:	int;
	buf:	string;
};

post(a, keydb: string): string
{
	if(sys == nil){
		e := init(a);
		if(e != nil)
			return e;
	}
	if(a == nil || a == "")
		return "authsrv: no address";
	if(keydb == nil || keydb == "")
		return "authsrv: no keydb";
	(ok, nil) := sys->stat(a);
	if(ok < 0)
		sys->create(a, Sys->OREAD, 8r777|Sys->DMDIR);
	if(sys->bind("#s", a, Sys->MREPL) < 0)
		return sys->sprint("authsrv: bind %s: %r", a);
	io := sys->file2chan(a, "userpasswd");
	if(io == nil)
		return sys->sprint("authsrv: file2chan: %r");
	spawn srvloop(io, keydb);
	return nil;
}

findreq(l: list of ref Sreq, fid: int): ref Sreq
{
	for(; l != nil; l = tl l)
		if((hd l).fid == fid)
			return hd l;
	return nil;
}

dropreq(l: list of ref Sreq, fid: int): list of ref Sreq
{
	out: list of ref Sreq;
	for(; l != nil; l = tl l)
		if((hd l).fid != fid)
			out = hd l :: out;
	return out;
}

srvloop(io: ref Sys->FileIO, keydb: string)
{
	l: list of ref Sreq;
	for(;;){
		alt {
		(nil, nil, fid, rc) := <-io.read =>
			if(rc == nil)
				continue;
			r := findreq(l, fid);
			if(r == nil || strstr(r.buf, "\n") < 0){
				rc <-= (array[0] of byte, nil);
				continue;
			}
			line := r.buf[0:strstr(r.buf, "\n")+1];
			t := trim(line);
			if(hasprefix(t, "version ")){
				user := trim(t[len "version ":]);
				l = dropreq(l, fid);
				rc <-= (array of byte versionreply(user, keydb), nil);
				continue;
			}
			rest := r.buf[len line:];
			if(strstr(rest, "\n") < 0){
				rc <-= (array[0] of byte, nil);
				continue;
			}
			l = dropreq(l, fid);
			rc <-= (array of byte reply(line, rest, keydb), nil);
		(nil, data, fid, wc) := <-io.write =>
			if(wc == nil)
				continue;
			r := findreq(l, fid);
			if(r == nil){
				r = ref Sreq(fid, "");
				l = r :: l;
			}
			r.buf += string data;
			wc <-= (len data, nil);
		}
	}
}

reply(first, rest: string, keydb: string): string
{
	user := trim(first);
	i := strstr(rest, "\n");
	password := rest;
	if(i >= 0)
		password = rest[0:i];
	return verify(user, password, keydb);
}

readfile(path: string): (array of byte, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("%r"));
	(ok, d) := sys->fstat(fd);
	if(ok < 0){
		fd = nil;
		return (nil, sys->sprint("%r"));
	}
	a := array[int d.length] of byte;
	n := sys->read(fd, a, len a);
	fd = nil;
	if(n < 0)
		return (nil, sys->sprint("%r"));
	return (a[0:n], nil);
}

writefile(path: string, a: array of byte)
{
	fd := sys->open(path, Sys->OWRITE);
	if(fd == nil)
		return;
	sys->write(fd, a, len a);
	fd = nil;
}

accountsecret(user, keydb: string): (array of byte, string)
{
	base := keydb + "/" + user;
	(st, e) := readfile(base + "/status");
	if(e != nil)
		return (nil, "no account");
	s := trim(string st);
	if(s != "" && s != "ok")
		return (nil, "account " + s);
	if(daytime == nil)
		daytime = load Daytime Daytime->PATH;
	if(daytime != nil){
		(xb, xe) := readfile(base + "/expire");
		if(xe == nil){
			xs := trim(string xb);
			if(xs != "" && xs != "never" && isdigits(xs)){
				(v, ok) := parsebig(xs);
				if(ok && v <= big daytime->now())
					return (nil, "account expired");
			}
		}
	}
	(secret, se) := readfile(base + "/secret");
	if(se != nil)
		return (nil, "no secret");
	return (secret, nil);
}

versionreply(user, keydb: string): string
{
	if(!okname(user))
		return "deny bad user name\n";
	if(login == nil){
		login = load Login Login->PATH;
		if(login == nil)
			return "deny no login module\n";
	}
	(secret, why) := accountsecret(user, keydb);
	if(why != nil)
		return "deny " + why + "\n";
	if(login->secretform(secret) == 0)
		return "deny bad secret form\n";
	return sys->sprint("version %bd\n", accountver(secret));
}

verify(user, password, keydb: string): string
{
	if(!okname(user))
		return "deny bad user name\n";
	if(login == nil){
		login = load Login Login->PATH;
		if(login == nil)
			return "deny no login module\n";
	}
	if(daytime == nil)
		daytime = load Daytime Daytime->PATH;

	# Count the attempt before the account is examined, so unknown
	# names are limited too.  A failure to keep the count is closed.
	(secs, cerr) := login->charge("authsrv", user);
	if(cerr != nil)
		return "deny rate limit unavailable\n";
	if(secs > 0)
		return sys->sprint("throttled %d\n", secs);

	base := keydb + "/" + user;
	(secret, why) := accountsecret(user, keydb);
	if(why != nil)
		return "deny " + why + "\n";
	form := login->secretform(secret);
	pw := array of byte password;
	if(form == Login->Oldform){
		if(!login->same(login->oldsecret(pw), secret)){
			pw = nil;
			return "deny\n";
		}
		# The next login of an old-form account gives it the new form.
		ns := login->secret(user, pw);
		writefile(base + "/secret", ns);
		secret = ns;
	}else if(form == Login->Newform){
		if(!login->same(login->secret(user, pw), secret)){
			pw = nil;
			return "deny\n";
		}
	}else{
		pw = nil;
		return "deny bad secret form\n";
	}
	pw = nil;
	login->cleared("authsrv", user);
	return sys->sprint("ok %bd\n", accountver(secret));
}
