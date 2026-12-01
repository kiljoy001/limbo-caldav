implement Authhttp;

# Basic verification through the local authsrv 9P file.  The password
# is used only for this call and is not cached or logged.

include "sys.m";
	sys: Sys;

include "authhttp.m";

include "authsrv.m";
	authsrv: Authsrv;

addr := "/mnt/authsrv";

init(a: string): string
{
	sys = load Sys Sys->PATH;
	if(sys == nil)
		return "authhttp: no Sys";
	if(a != nil && a != "")
		addr = a;
	authsrv = load Authsrv Authsrv->PATH;
	if(authsrv == nil)
		return "authhttp: no Authsrv";
	return authsrv->init(addr);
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
	r := authsrv->userpasswd(user, array of byte pass);
	if(r.status == Authsrv->Ok)
		return (user, "");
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
