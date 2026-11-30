implement Tz;

include "sys.m";
	sys: Sys;

include "tz.m";

tzfile := "/lib/tzdata";
data: array of byte;
loaded := 0;
ver: string;
nzones: int;
zonenames: array of string;
zoneoff: array of int;
zonelen: array of int;

Cache: adt {
	z: ref Zone;
};
cache: list of ref Cache;

setpath(p: string): string
{
	if(sys == nil)
		sys = load Sys Sys->PATH;
	tzfile = p;
	loaded = 0;
	data = nil;
	cache = nil;
	return nil;
}

getu16(a: array of byte, o: int): int
{
	return (int a[o] << 8) | int a[o+1];
}

getu32(a: array of byte, o: int): int
{
	return (int a[o] << 24) | (int a[o+1] << 16) | (int a[o+2] << 8) | int a[o+3];
}

get32(a: array of byte, o: int): int
{
	return getu32(a, o);
}

get64(a: array of byte, o: int): big
{
	v := big 0;
	for(i := 0; i < 8; i++)
		v = (v << 8) | big a[o+i];
	return v;
}

readall(path: string): array of byte
{
	(ok, d) := sys->stat(path);
	if(ok < 0)
		return nil;
	n := int d.length;
	buf := array[n] of byte;
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	off := 0;
	while(off < n){
		m := sys->read(fd, buf[off:], n-off);
		if(m <= 0)
			break;
		off += m;
	}
	if(off != n)
		return nil;
	return buf;
}

loaddata(): string
{
	if(sys == nil)
		sys = load Sys Sys->PATH;
	if(loaded)
		return nil;
	data = readall(tzfile);
	if(data == nil)
		return "tz: cannot read " + tzfile;
	if(len data < 28 || string data[0:4] != "TZDB")
		return "tz: bad magic";
	ver = string data[4:20];
	# strip NUL padding
	for(i := 0; i < len ver; i++)
		if(ver[i] == 0){
			ver = ver[0:i];
			break;
		}
	nzones = getu32(data, 20);
	io := getu32(data, 24);
	if(io < 28 || io > len data)
		return "tz: bad index";
	zonenames = array[nzones] of string;
	zoneoff = array[nzones] of int;
	zonelen = array[nzones] of int;
	o := io;
	for(i = 0; i < nzones; i++){
		if(o+2 > len data)
			return "tz: short index";
		n := getu16(data, o);
		o += 2;
		if(o+n+8 > len data)
			return "tz: short index";
		zonenames[i] = string data[o:o+n];
		o += n;
		zoneoff[i] = getu32(data, o);
		zonelen[i] = getu32(data, o+4);
		o += 8;
		if(zoneoff[i] < 0 || zonelen[i] < 0 ||
		   zoneoff[i]+zonelen[i] > len data)
			return "tz: bad zone offset";
	}
	loaded = 1;
	return nil;
}

version(): string
{
	if(loaddata() != nil)
		return nil;
	return ver;
}

zone(name: string): (ref Zone, string)
{
	if(loaddata() != nil)
		return (nil, loaddata());
	for(c := cache; c != nil; c = tl c)
		if((hd c).z.name == name)
			return ((hd c).z, nil);
	for(i := 0; i < nzones; i++)
		if(zonenames[i] == name){
			(z, err) := parsezone(name, zoneoff[i], zonelen[i]);
			if(err != nil)
				return (nil, err);
			cache = ref Cache(z) :: cache;
			return (z, nil);
		}
	return (nil, "tz: unknown zone " + name);
}

parsezone(name: string, off: int, length: int): (ref Zone, string)
{
	o := off;
	end := off + length;
	if(o+8 > end)
		return (nil, "tz: short zone");
	nt := getu32(data, o);
	flags := getu32(data, o+4);
	o += 8;
	if(nt <= 0 || nt > 100000)
		return (nil, "tz: bad transition count");
	trans := array[nt] of ref Transition;
	for(i := 0; i < nt; i++){
		if(o+14 > end)
			return (nil, "tz: short transition");
		at := get64(data, o);
		uoff := get32(data, o+8);
		isdst := int data[o+12];
		al := int data[o+13];
		o += 14;
		if(o+al > end)
			return (nil, "tz: short abbreviation");
		ab := string data[o:o+al];
		o += al;
		trans[i] = ref Transition(at, uoff, isdst, ab);
	}
	tail := "";
	if(flags & 1){
		if(o+6 > end)
			return (nil, "tz: short tail");
		o += 4;		# tail standard offset
		o += 1;		# isdst
		al := int data[o];
		o += 1;
		if(o+al+2 > end)
			return (nil, "tz: short tail");
		o += al;	# abbreviation
		tlen := getu16(data, o);
		o += 2;
		if(o+tlen > end)
			return (nil, "tz: short tail string");
		tail = string data[o:o+tlen];
	}
	return (ref Zone(name, trans, tail), nil);
}

utc(): ref Zone
{
	tr := array[1] of ref Transition;
	tr[0] = ref Transition(big 0, 0, 0, "UTC");
	return ref Zone("UTC", tr, nil);
}

Zone.offset(z: self ref Zone, t: big): int
{
	if(len z.trans == 0)
		return 0;
	lo := 0;
	hi := len z.trans;
	while(lo < hi){
		mid := (lo+hi)/2;
		if(z.trans[mid].at <= t)
			lo = mid+1;
		else
			hi = mid;
	}
	if(lo == 0)
		return z.trans[0].off;
	if(lo == len z.trans && z.tail != nil)
		return tailoffset(z.tail, t);
	return z.trans[lo-1].off;
}

Zone.utc2local(z: self ref Zone, t: big): (ref Civil, string)
{
	off := z.offset(t);
	lt := t + big off;
	days := int (lt / big 86400);
	rem := int (lt - big days * big 86400);
	if(rem < 0){
		rem += 86400;
		days--;
	}
	c := civil(days);
	c.h = rem / 3600;
	c.mi = (rem / 60) % 60;
	c.s = rem % 60;
	c.off = off;
	c.abbr = "UTC";
	for(i := len z.trans - 1; i >= 0; i--)
		if(z.trans[i].at <= t){
			c.abbr = z.trans[i].abbr;
			break;
		}
	return (c, nil);
}

Zone.local2utc(z: self ref Zone, y, mo, d, h, mi, s: int,
	       fold: int): (big, string)
{
	local := big days(y, mo, d) * big 86400 +
		big (h*3600 + mi*60 + s);
	# Candidate offsets that map this local time to a real UTC time.
	cands: array of big;
	n := 0;
	seen: array of int;
	offs: array of int;
	for(q := 0; q < len z.trans; q++)
		offs = appendint(offs, z.trans[q].off);
	if(z.tail != nil){
		(so, doff) := tailoffs(z.tail);
		offs = appendint(offs, so);
		offs = appendint(offs, doff);
	}
	for(i := 0; i < len offs; i++){
		off := offs[i];
		dup := 0;
		for(j := 0; j < n; j++)
			if(seen[j] == off)
				dup = 1;
		if(dup)
			continue;
		seen = appendint(seen, off);
		t := local - big off;
		if(z.offset(t) == off){
			cands = appendbig(cands, t);
			n++;
		}
	}
	if(n == 1)
		return (cands[0], nil);
	if(n >= 2){
		t0 := cands[0];
		t1 := cands[1];
		if(t0 > t1){
			t0 = cands[1];
			t1 = cands[0];
		}
		if(fold)
			return (t1, nil);
		return (t0, nil);
	}
	# A gap: the local time does not exist.  Use the offset before it.
	if(z.tail != nil){
		before := z.offset(local - big 86400);
		t := local - big before;
		c := (z.utc2local(t)).t0;
		if(c.h != h || c.mi != mi || c.d != d || c.mo != mo)
			return (t, nil);
	}
	for(k := 1; k < len z.trans; k++){
		before := z.trans[k-1].off;
		after := z.trans[k].off;
		if(after <= before)
			continue;
		gs := z.trans[k].at + big before;
		ge := z.trans[k].at + big after;
		if(local >= gs && local < ge)
			return (local - big before, nil);
	}
	return (big 0, "tz: no offset for local time");
}

appendbig(a: array of big, v: big): array of big
{
	n := array[len a + 1] of big;
	n[0:] = a;
	n[len a] = v;
	return n;
}

appendint(a: array of int, v: int): array of int
{
	n := array[len a + 1] of int;
	n[0:] = a;
	n[len a] = v;
	return n;
}

days(y, m, d: int): int
{
	yy := y;
	if(m <= 2)
		yy--;
	era := yy / 400;
	if(yy < 0 && yy % 400 != 0)
		era--;
	yoe := yy - era*400;
	mp := m - 3;
	if(m <= 2)
		mp = m + 9;
	doy := (153*mp + 2)/5 + d - 1;
	doe := yoe*365 + yoe/4 - yoe/100 + doy;
	return era*146097 + doe - 719468;
}

civil(z: int): ref Civil
{
	zz := z + 719468;
	era := zz / 146097;
	if(zz < 0 && zz % 146097 != 0)
		era--;
	doe := zz - era*146097;
	yoe := (doe - doe/1460 + doe/36524 - doe/146096) / 365;
	y := yoe + era*400;
	doy := doe - (365*yoe + yoe/4 - yoe/100);
	mp := (5*doy + 2)/153;
	d := doy - (153*mp + 2)/5 + 1;
	m := mp + 3;
	if(mp >= 10)
		m = mp - 9;
	if(m <= 2)
		y++;
	w := (z + 3) % 7;
	if(w < 0)
		w += 7;
	return ref Civil(y, m, d, 0, 0, 0, w, 0, 0, nil);
}

#
# POSIX TZ tail.  Enough for the common "STDoffsetDSToffset,Mm.w.d,Mm.w.d"
# and the no-DST forms; the explicit transitions cover the recent past.
#
tailoffs(s: string): (int, int)
{
	(name, rest) := tzname(s, 0);
	if(name == nil)
		return (0, 0);
	(soff, rest2) := tzoff(rest);
	stdoff := -soff;
	if(rest2 == nil || rest2 == "")
		return (stdoff, stdoff);
	(dname, rest3) := tzname(rest2, 0);
	if(dname == nil)
		return (stdoff, stdoff);
	doff := stdoff + 3600;
	if(rest3 != nil && len rest3 > 0 && rest3[0] != ','){
		(d, nil) := tzoff(rest3);
		doff = -d;
	}
	return (stdoff, doff);
}

tailoffset(s: string, t: big): int
{
	(name, rest) := tzname(s, 0);
	if(name == nil)
		return 0;
	(soff, rest2) := tzoff(rest);
	stdoff := -soff;	# POSIX offsets are positive west
	if(rest2 == nil || rest2 == "")
		return stdoff;
	(dname, rest3) := tzname(rest2, 0);
	if(dname == nil)
		return stdoff;
	doff := stdoff + 3600;
	rest4 := rest3;
	if(rest3 != nil && len rest3 > 0 && rest3[0] != ','){
		(d, r) := tzoff(rest3);
		doff = -d;
		rest4 = r;
	}
	if(rest4 == nil || len rest4 == 0 || rest4[0] != ',')
		return stdoff;
	lt := t + big stdoff;
	ndays := int (lt / big 86400);
	c := civil(ndays);
	(start, send) := rule(c.y, rest4[1:]);
	if(start < big 0 || send < big 0)
		return stdoff;
	startu := start - big stdoff;
	endu := send - big doff;
	if(startu < endu){
		if(t >= startu && t < endu)
			return doff;
	}else{
		if(t >= startu || t < endu)
			return doff;
	}
	return stdoff;
}

tzname(s: string, i: int): (string, string)
{
	if(i >= len s)
		return (nil, nil);
	if(s[i] == '<'){
		j := i+1;
		while(j < len s && s[j] != '>')
			j++;
		if(j >= len s)
			return (nil, nil);
		return (s[i+1:j], s[j+1:]);
	}
	j := i;
	while(j < len s && ((s[j] >= 'A' && s[j] <= 'Z') ||
			    (s[j] >= 'a' && s[j] <= 'z')))
		j++;
	if(j == i)
		return (nil, nil);
	return (s[i:j], s[j:]);
}

# POSIX offsets are positive west of GMT.
tzoff(s: string): (int, string)
{
	i := 0;
	sign := 1;
	if(i < len s && (s[i] == '+' || s[i] == '-')){
		if(s[i] == '-')
			sign = -1;
		i++;
	}
	h := 0;
	for(; i < len s && s[i] >= '0' && s[i] <= '9'; i++)
		h = h*10 + (int s[i] - '0');
	mi := 0;
	se := 0;
	if(i < len s && s[i] == ':'){
		i++;
		for(; i < len s && s[i] >= '0' && s[i] <= '9'; i++)
			mi = mi*10 + (int s[i] - '0');
		if(i < len s && s[i] == ':'){
			i++;
			for(; i < len s && s[i] >= '0' && s[i] <= '9'; i++)
				se = se*10 + (int s[i] - '0');
		}
	}
	return (sign*(h*3600 + mi*60 + se), s[i:]);
}

ruletime(s: string): (big, string)
{
	i := 0;
	if(i < len s && s[i] == '/')
		i++;
	h := 0;
	for(; i < len s && s[i] >= '0' && s[i] <= '9'; i++)
		h = h*10 + (int s[i] - '0');
	mi := 0;
	se := 0;
	if(i < len s && s[i] == ':'){
		i++;
		for(; i < len s && s[i] >= '0' && s[i] <= '9'; i++)
			mi = mi*10 + (int s[i] - '0');
		if(i < len s && s[i] == ':'){
			i++;
			for(; i < len s && s[i] >= '0' && s[i] <= '9'; i++)
				se = se*10 + (int s[i] - '0');
		}
	}
	return (big (h*3600 + mi*60 + se), s[i:]);
}

rule(year: int, s: string): (big, big)
{
	(a, rest) := onerule(year, s);
	if(a < big 0)
		return (a, big -1);
	if(rest == nil || rest == "")
		return (a, big -1);
	(b, nil) := onerule(year, rest[1:]);
	return (a, b);
}

onerule(year: int, s: string): (big, string)
{
	if(s == nil || s == "")
		return (big -1, nil);
	if(s[0] == 'M'){
		i := 1;
		m := 0;
		for(; i < len s && s[i] >= '0' && s[i] <= '9'; i++)
			m = m*10 + (int s[i] - '0');
		if(i >= len s || s[i] != '.')
			return (big -1, nil);
		i++;
		w := 0;
		for(; i < len s && s[i] >= '0' && s[i] <= '9'; i++)
			w = w*10 + (int s[i] - '0');
		if(i >= len s || s[i] != '.')
			return (big -1, nil);
		i++;
		d := 0;
		for(; i < len s && s[i] >= '0' && s[i] <= '9'; i++)
			d = d*10 + (int s[i] - '0');
		time := big (2*3600);
		r := s[i:];
		if(i < len s && s[i] == '/'){
			(tm, rr) := ruletime(s[i:]);
			time = tm;
			r = rr;
		}
		first := days(year, m, 1);
		wday := (first + 3) % 7;	# 0=Mon
		target := (d + 6) % 7;		# POSIX 0=Sun
		delta := target - wday;
		if(delta < 0)
			delta += 7;
		day := 1 + delta + (w-1)*7;
		mdays := monthdays(year, m);
		while(day > mdays)
			day -= 7;
		return (big (days(year, m, day))*big 86400 + time, r);
	}
	if(s[0] == 'J' || (s[0] >= '0' && s[0] <= '9')){
		julian := 0;
		i := 0;
		if(s[0] == 'J')
			i = 1;
		for(; i < len s && s[i] >= '0' && s[i] <= '9'; i++)
			julian = julian*10 + (int s[i] - '0');
		time := big (2*3600);
		r := s[i:];
		if(i < len s && s[i] == '/'){
			(tm, rr) := ruletime(s[i:]);
			time = tm;
			r = rr;
		}
		d := julian - 1;
		if(s[0] != 'J' && julian > 59)
			d++;
		return (big (days(year, 1, 1)+d)*big 86400 + time, r);
	}
	return (big -1, nil);
}

monthdays(y, m: int): int
{
	case m {
	2 =>
		if(leap(y))
			return 29;
		return 28;
	4 or 6 or 9 or 11 =>
		return 30;
	* =>
		return 31;
	}
}

leap(y: int): int
{
	return (y % 4 == 0 && (y % 100 != 0 || y % 400 == 0));
}
