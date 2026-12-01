implement Authhttp;

# Basic verification through the local authsrv 9P file.  The password
# is used only for this call and is not cached or logged.

include "sys.m";
	sys: Sys;

include "authhttp.m";

include "authsrv.m";
	authsrv: Authsrv;

include "keyring.m";
	kr: Keyring;

include "daytime.m";
	daytime: Daytime;

addr := "/mnt/authsrv";

# A successful check is kept for ten minutes, up to 256 entries.  The
# key is a hash of the credential, never the password; an entry also
# holds the authsrv account version, which a password change alters.
Cachettl: con 10*60;
Cachek: con 256;

Ent: adt {
	key:	string;
	version:	big;
	expires:	int;
};

cache: list of ref Ent;
ncache: int;
nowfn: ref fn(): int;

init(a: string): string
{
	sys = load Sys Sys->PATH;
	if(sys == nil)
		return "authhttp: no Sys";
	if(a != nil && a != "")
		addr = a;
	kr = load Keyring Keyring->PATH;
	if(kr == nil)
		return "authhttp: no Keyring";
	authsrv = load Authsrv Authsrv->PATH;
	if(authsrv == nil)
		return "authhttp: no Authsrv";
	cache = nil;
	ncache = 0;
	return authsrv->init(addr);
}

setclock(f: ref fn(): int)
{
	nowfn = f;
}

now(): int
{
	if(nowfn != nil)
		return nowfn();
	if(daytime == nil)
		daytime = load Daytime Daytime->PATH;
	if(daytime == nil)
		return 0;
	return daytime->now();
}

countl(l: list of ref Ent): int
{
	n := 0;
	for(; l != nil; l = tl l)
		n++;
	return n;
}

revl(l: list of ref Ent): list of ref Ent
{
	r: list of ref Ent;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

droplast(l: list of ref Ent): list of ref Ent
{
	if(l == nil || tl l == nil)
		return nil;
	return revl(tl revl(l));
}

# dropped entries are those whose time is up
cacheget(key: string, t: int): (big, int)
{
	nl: list of ref Ent;
	ver := big 0;
	found := 0;
	for(l := cache; l != nil; l = tl l){
		e := hd l;
		if(e.expires <= t)
			continue;
		nl = e :: nl;
		if(!found && e.key == key){
			ver = e.version;
			found = 1;
		}
	}
	cache = revl(nl);
	ncache = countl(cache);
	return (ver, found);
}

cachedrop(key: string)
{
	nl: list of ref Ent;
	for(l := cache; l != nil; l = tl l)
		if((hd l).key != key)
			nl = hd l :: nl;
	cache = revl(nl);
	ncache = countl(cache);
}

cacheput(key: string, ver: big, t: int)
{
	nl: list of ref Ent;
	for(l := cache; l != nil; l = tl l)
		if((hd l).key != key)
			nl = hd l :: nl;
	cache = ref Ent(key, ver, t + Cachettl) :: revl(nl);
	ncache = countl(cache);
	while(ncache > Cachek){
		cache = droplast(cache);
		ncache--;
	}
}

keyhash(user, pass: string): string
{
	b := array of byte (user + "\n" + pass);
	d := array[Keyring->SHA256dlen] of byte;
	kr->sha256(b, len b, d, nil);
	s := "";
	for(i := 0; i < len d; i++)
		s += sys->sprint("%.2ux", int d[i]);
	return s;
}

strstr(s, sub: string): int
{
	for(i := 0; i+len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return i;
	return -1;
}

lower(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++){
		c := int s[i];
		if(c >= 'A' && c <= 'Z')
			c += 'a' - 'A';
		b := array[1] of byte;
		b[0] = byte c;
		out += string b;
	}
	return out;
}

base64val(c: int): int
{
	if(c >= 'A' && c <= 'Z')
		return c - 'A';
	if(c >= 'a' && c <= 'z')
		return c - 'a' + 26;
	if(c >= '0' && c <= '9')
		return c - '0' + 52;
	if(c == '+')
		return 62;
	if(c == '/')
		return 63;
	return -1;
}

basicdecode(hdr: string): (string, string, int)
{
	if(hdr == nil || len hdr < 6 || lower(hdr[0:6]) != "basic ")
		return ("", "", 0);
	s := hdr[6:];
	out := array[len s + 1] of byte;
	n := 0;
	acc := 0;
	nb := 0;
	for(i := 0; i < len s; i++){
		if(s[i] == '=')
			break;
		v := base64val(s[i]);
		if(v < 0)
			return ("", "", 0);
		acc = (acc << 6) | v;
		nb += 6;
		if(nb >= 8){
			nb -= 8;
			out[n] = byte ((acc >> nb) & 16rFF);
			n++;
		}
	}
	dec := string out[0:n];
	c := strstr(dec, ":");
	if(c < 0)
		return ("", "", 0);
	return (dec[0:c], dec[c+1:], 1);
}

check(user, pass: string): Result
{
	if(sys == nil){
		e := init(addr);
		if(e != nil)
			return ("", e);
	}
	if(user == "" || strstr(user, "\n") >= 0 || strstr(pass, "\n") >= 0)
		return ("", "authhttp: bad credential");
	h := keyhash(user, pass);
	t := now();
	(v, hit) := cacheget(h, t);
	if(hit){
		vr := authsrv->version(user);
		if(vr.status == Authsrv->Ok && vr.version == v)
			return (user, "");
		cachedrop(h);
	}
	r := authsrv->userpasswd(user, array of byte pass);
	if(r.status == Authsrv->Ok){
		cacheput(h, r.version, t);
		return (user, "");
	}
	why := r.why;
	if(why == nil || why == "")
		why = "denied";
	if(r.status == Authsrv->Throttled)
		return ("", "authhttp: throttled " + why);
	if(r.status == Authsrv->Deny)
		return ("", "authhttp: " + why);
	return ("", "authhttp: bad reply");
}

authorize(header: string): Result
{
	if(sys == nil){
		e := init(addr);
		if(e != nil)
			return ("", e);
	}
	user, pass: string;
	ok: int;
	(user, pass, ok) = basicdecode(header);
	if(ok == 0)
		return ("", "authhttp: bad Basic header");
	return check(user, pass);
}

challenge(): (string, string)
{
	return ("WWW-Authenticate", "Basic realm=\"limbo-caldav\"");
}
