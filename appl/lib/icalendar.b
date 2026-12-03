implement Icalendar;

include "sys.m";
	sys: Sys;

include "icalendar.m";
	Zone: import tz;

stderr: ref Sys->FD;
tz: Tz;

# VTIMEZONE components in the calendar being expanded override tzdata
# for their TZID.  The list is rebuilt at each expand.  expand is not
# re-entrant: it fills this module-global list, so two expansions on one
# module instance must not overlap.  The single-threaded disvm runs one
# at a time; a future concurrent server would make the list a parameter.
customzones: list of (string, ref Tz->Zone);
warnedzones: list of string;

zonefor(name: string): (ref Tz->Zone, string)
{
	for(l := customzones; l != nil; l = tl l)
		if((hd l).t0 == name)
			return ((hd l).t1, nil);
	return tz->zone(name);
}

warnzone(name: string)
{
	for(l := warnedzones; l != nil; l = tl l)
		if(hd l == name)
			return;
	warnedzones = name :: warnedzones;
	if(sys == nil)
		init();
	if(sys != nil)
		sys->fprint(sys->fildes(2),
			"icalendar: unknown TZID %s; using UTC\n", name);
}
outbuf: string;

init()
{
	sys = load Sys Sys->PATH;
	tz = load Tz Tz->PATH;
}

#
# Lists are immutable; these append helpers keep source order.
#
stridx(s, sub: string): int
{
	for(i := 0; i+len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return i;
	return -1;
}

addprop(c: ref Comp, p: ref Prop)
{
	c.props = appprop(c.props, p);
}

appprop(l: list of ref Prop, p: ref Prop): list of ref Prop
{
	if(l == nil)
		return p :: nil;
	return (hd l) :: appprop(tl l, p);
}

addkid(c: ref Comp, k: ref Comp)
{
	c.kids = appkid(c.kids, k);
}

appkid(l: list of ref Comp, k: ref Comp): list of ref Comp
{
	if(l == nil)
		return k :: nil;
	return (hd l) :: appkid(tl l, k);
}

addstr(a: array of string, s: string): array of string
{
	n := array[len a + 1] of string;
	n[0:] = a;
	n[len a] = s;
	return n;
}

addinst(a: array of ref Instance, x: ref Instance): array of ref Instance
{
	n := array[len a + 1] of ref Instance;
	n[0:] = a;
	n[len a] = x;
	return n;
}

addbig(a: array of big, x: big): array of big
{
	n := array[len a + 1] of big;
	n[0:] = a;
	n[len a] = x;
	return n;
}

addint(a: array of int, x: int): array of int
{
	n := array[len a + 1] of int;
	n[0:] = a;
	n[len a] = x;
	return n;
}

parse(data: array of byte): (ref Cal, string)
{
	if(sys == nil)
		init();
	s := string data;
	# A UTF-8 BOM before BEGIN: is not part of the content.
	bi := stridx(s, "BEGIN:");
	if(bi > 0 && bi <= 3)
		s = s[bi:];
	# unfold
	lines: array of string;
	start := 0;
	for(i := 0; i <= len s; i++){
		if(i == len s || s[i] == '\n'){
			line := s[start:i];
			if(len line > 0 && line[len line-1] == '\r')
				line = line[0:len line-1];
			if(len line > 0 && (line[0] == ' ' || line[0] == '\t') && len lines > 0){
				lines[len lines-1] += line[1:];
			}else{
				lines = addstr(lines, line);
			}
			start = i+1;
		}
	}
	root: ref Comp;
	stack: list of ref Comp;
	for(i = 0; i < len lines; i++){
		line := lines[i];
		if(len line == 0)
			continue;
		if(len line >= 6 && line[0:6] == "BEGIN:"){
			c := ref Comp(line[6:], nil, nil);
			if(root == nil)
				root = c;
			else if(stack != nil)
				addkid(hd stack, c);
			stack = c :: stack;
		}else if(len line >= 4 && line[0:4] == "END:"){
			name := line[4:];
			if(stack == nil || (hd stack).name != name)
				return (nil, "icalendar: END mismatch: "+name);
			stack = tl stack;
		}else{
			(p, err) := parseprop(line);
			if(err != nil)
				return (nil, err);
			if(stack != nil)
				addprop(hd stack, p);
		}
	}
	if(root == nil)
		return (nil, "icalendar: no component");
	if(stack != nil)
		return (nil, "icalendar: unterminated component: "+(hd stack).name);
	return (ref Cal(root), nil);
}

parsefile(path: string): (ref Cal, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, "icalendar: "+path+": "+sys->sprint("%r"));
	(ok, d) := sys->fstat(fd);
	if(ok < 0)
		return (nil, "icalendar: stat: "+sys->sprint("%r"));
	a := array[int d.length] of byte;
	n := sys->read(fd, a, len a);
	if(n < 0)
		return (nil, "icalendar: read: "+sys->sprint("%r"));
	return parse(a[0:n]);
}

parseprop(line: string): (ref Prop, string)
{
	inq := 0;
	colon := -1;
	for(i := 0; i < len line; i++){
		c := line[i];
		if(c == '"')
			inq = 1 - inq;
		else if(c == ':' && !inq){
			colon = i;
			break;
		}
	}
	if(colon < 0)
		return (nil, "icalendar: no colon: "+line);
	head := line[0:colon];
	val := line[colon+1:];
	# split head by ; outside quotes
	toks: array of string;
	last := 0;
	inq = 0;
	for(i = 0; i <= len head; i++){
		if(i == len head || (head[i] == ';' && !inq)){
			toks = addstr(toks, head[last:i]);
			last = i+1;
		}else if(head[i] == '"')
			inq = 1 - inq;
	}
	if(len toks == 0)
		return (nil, "icalendar: empty property");
	name := toks[0];
	params: list of ref Param;
	for(i = 1; i < len toks; i++){
		eq := -1;
		for(j := 0; j < len toks[i]; j++)
			if(toks[i][j] == '='){
				eq = j;
				break;
			}
		if(eq < 0)
			params = ref Param(toks[i], "") :: params;
		else{
			v := toks[i][eq+1:];
			if(len v >= 2 && v[0] == '"' && v[len v-1] == '"')
				v = v[1:len v-1];
			params = ref Param(toks[i][0:eq], v) :: params;
		}
	}
	# reverse params to source order
	rp: list of ref Param;
	for(; params != nil; params = tl params)
		rp = hd params :: rp;
	return (ref Prop(name, rp, val, line, 0), nil);
}

Prop.text(p: self ref Prop): string
{
	s := p.value;
	out := "";
	for(i := 0; i < len s; i++){
		if(s[i] != '\\' || i+1 >= len s){
			out += s[i:i+1];
			continue;
		}
		i++;
		case s[i] {
		'n' or 'N' => out[len out] = '\n';
		* => out[len out] = s[i];
		}
	}
	return out;
}

Prop.param(p: self ref Prop, name: string): string
{
	for(l := p.params; l != nil; l = tl l)
		if((hd l).name == name)
			return (hd l).value;
	return nil;
}

Comp.get(c: self ref Comp, name: string): ref Prop
{
	for(l := c.props; l != nil; l = tl l)
		if((hd l).name == name)
			return hd l;
	return nil;
}

Comp.all(c: self ref Comp, name: string): list of ref Prop
{
	r: list of ref Prop;
	for(l := c.props; l != nil; l = tl l)
		if((hd l).name == name)
			r = hd l :: r;
	# source order
	rr: list of ref Prop;
	for(; r != nil; r = tl r)
		rr = hd r :: rr;
	return rr;
}

serialize(c: ref Cal): array of byte
{
	if(c == nil)
		return nil;
	outbuf = "";
	emit(c.root);
	return array of byte outbuf;
}

emit(c: ref Comp)
{
	outbuf += "BEGIN:" + c.name + "\r\n";
	for(l := c.props; l != nil; l = tl l)
		fold(propline(hd l));
	for(k := c.kids; k != nil; k = tl k)
		emit(hd k);
	outbuf += "END:" + c.name + "\r\n";
}

propline(p: ref Prop): string
{
	if(p.raw != nil)
		return p.raw;
	s := p.name;
	for(l := p.params; l != nil; l = tl l){
		v := (hd l).value;
		quote := 0;
		for(i := 0; i < len v; i++)
			if(v[i] == ';' || v[i] == ':' || v[i] == ',' ||
			   v[i] == ' ' || v[i] == '"')
				quote = 1;
		s += ";" + (hd l).name + "=";
		if(quote)
			s += "\"" + v + "\"";
		else
			s += v;
	}
	return s + ":" + p.value;
}

fold(s: string)
{
	while(len s > 75){
		n := 75;
		# do not split a UTF-8 continuation byte
		while(n > 0 && (s[n] & 16rC0) == 16r80)
			n--;
		if(n == 0)
			n = 75;
		outbuf += s[0:n] + "\r\n ";
		s = s[n:];
	}
	outbuf += s + "\r\n";
}

#
# Dates
#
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

leap(y: int): int
{
	return (y % 4 == 0 && (y % 100 != 0 || y % 400 == 0));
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

civil(z: int): (int, int, int)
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
	return (y, m, d);
}

weekday(day: int): int
{
	w := (day + 3) % 7;
	if(w < 0)
		w += 7;
	return w;
}

parse_stamp(p: ref Prop, zone: ref Tz->Zone): (ref Stamp, string)
{
	if(p == nil)
		return (nil, "icalendar: missing date");
	if(tz == nil)
		init();
	v := p.value;
	tzid := p.param("TZID");
	kind := DkLocal;
	if(p.param("VALUE") == "DATE" || len v == 8){
		if(len v != 8)
			return (nil, "icalendar: bad DATE "+v);
		y := int v[0:4];
		mo := int v[4:6];
		d := int v[6:8];
		return (ref Stamp(DkDate, big days(y, mo, d) * big 86400,
				  y, mo, d, 0, 0, 0, tzid, 0), nil);
	}
	if(len v < 15 || v[8] != 'T')
		return (nil, "icalendar: bad date-time "+v);
	y := int v[0:4];
	mo := int v[4:6];
	d := int v[6:8];
	h := int v[9:11];
	mi := int v[11:13];
	s := int v[13:15];
	if(len v > 15 && v[15] == 'Z'){
		kind = DkUtc;
		return (ref Stamp(kind, big days(y,mo,d)*big 86400 +
				  big (h*3600+mi*60+s), y,mo,d,h,mi,s, nil, 0), nil);
	}
	if(tzid != nil){
		z: ref Tz->Zone;
		zerr: string;
		(z, zerr) = zonefor(tzid);
		if(zerr != nil){
			# DESIGN 10.4: unknown TZID uses UTC, keeps the name,
			# marks the stamp and warns once.
			warnzone(tzid);
			(sec, err) := tz->utc().local2utc(y, mo, d, h, mi, s, 0);
			if(err != nil)
				return (nil, err);
			return (ref Stamp(DkLocal, sec, y,mo,d,h,mi,s, tzid, 1), nil);
		}
		(sec, err) := z.local2utc(y, mo, d, h, mi, s, 0);
		if(err != nil)
			return (nil, err);
		return (ref Stamp(DkLocal, sec, y,mo,d,h,mi,s, tzid, 0), nil);
	}
	kind = DkFloating;
	if(zone == nil)
		zone = tz->utc();
	(sec, err) := zone.local2utc(y, mo, d, h, mi, s, 0);
	if(err != nil)
		return (nil, err);
	return (ref Stamp(kind, sec, y,mo,d,h,mi,s, nil, 0), nil);
}

stampsec(c: ref Comp, name: string, zone: ref Tz->Zone): (big, string)
{
	p := c.get(name);
	if(p == nil)
		return (big 0, "missing "+name);
	(s, err) := parse_stamp(p, zone);
	if(err != nil)
		return (big 0, err);
	return (s.sec, nil);
}

duration(c: ref Comp): big
{
	p := c.get("DURATION");
	if(p == nil)
		return big 0;
	s := p.value;
	neg := 0;
	i := 0;
	if(i < len s && s[i] == '-'){
		neg = 1;
		i++;
	}
	if(i >= len s || s[i] != 'P')
		return big 0;
	i++;
	total := 0;
	cur := 0;
	for(; i < len s; i++){
		c := s[i];
		if(c >= '0' && c <= '9'){
			cur = cur*10 + (int c - '0');
			continue;
		}
		case c {
		'W' => total += cur*7*86400;
		'D' => total += cur*86400;
		'T' => ;
		'H' => total += cur*3600;
		'M' => total += cur*60;
		'S' => total += cur;
		}
		cur = 0;
	}
	if(neg)
		total = -total;
	return big total;
}

parse_rrule(s: string): (ref Rrule, string)
{
	r := ref Rrule(0, 1, 0, nil, 0, nil, nil, nil, nil, nil, nil, nil, nil, nil);
	parts: array of string;
	last := 0;
	for(i := 0; i <= len s; i++)
		if(i == len s || s[i] == ';'){
			parts = addstr(parts, s[last:i]);
			last = i+1;
		}
	for(i = 0; i < len parts; i++){
		eq := -1;
		for(j := 0; j < len parts[i]; j++)
			if(parts[i][j] == '='){
				eq = j;
				break;
			}
		if(eq < 0)
			continue;
		key := parts[i][0:eq];
		val := parts[i][eq+1:];
		case key {
		"FREQ" =>
			case val {
			"DAILY" => r.freq = 1;
			"WEEKLY" => r.freq = 2;
			"MONTHLY" => r.freq = 3;
			"YEARLY" => r.freq = 4;
			* => return (nil, "icalendar: bad FREQ "+val);
			}
		"INTERVAL" => r.interval = int val;
		"COUNT" => r.count = int val;
		"WKST" => r.wkst = wday(val);
		"UNTIL" =>
			p := ref Prop("UNTIL", nil, val, nil, 0);
			(st, err) := parse_stamp(p, tz->utc());
			if(err != nil)
				return (nil, err);
			r.until = st;
		"BYDAY" => r.byday = byday(val);
		"BYMONTHDAY" => r.bymday = intlist(val);
		"BYYEARDAY" => r.byyday = intlist(val);
		"BYWEEKNO" => r.byweekno = intlist(val);
		"BYMONTH" => r.bymonth = intlist(val);
		"BYSETPOS" => r.bysetpos = intlist(val);
		"BYHOUR" => r.byhour = intlist(val);
		"BYMINUTE" => r.bymin = intlist(val);
		"BYSECOND" => r.bysec = intlist(val);
		}
	}
	if(r.freq == 0)
		return (nil, "icalendar: RRULE has no FREQ");
	if(r.count > 0 && r.until != nil)
		return (nil, "icalendar: COUNT and UNTIL together");
	return (r, nil);
}

wday(s: string): int
{
	case s {
	"MO" => return 0;
	"TU" => return 1;
	"WE" => return 2;
	"TH" => return 3;
	"FR" => return 4;
	"SA" => return 5;
	"SU" => return 6;
	}
	return 0;
}

intlist(s: string): array of int
{
	a: array of int;
	last := 0;
	for(i := 0; i <= len s; i++)
		if(i == len s || s[i] == ','){
			a = addint(a, int s[last:i]);
			last = i+1;
		}
	return a;
}

byday(s: string): array of (int, int)
{
	a: array of (int, int);
	last := 0;
	for(i := 0; i <= len s; i++)
		if(i == len s || s[i] == ','){
			t := s[last:i];
			last = i+1;
			if(len t < 2)
				continue;
			wd := wday(t[len t-2:]);
			ord := 0;
			if(len t > 2)
				ord = int t[0:len t-2];
			a = appendday(a, (ord, wd));
		}
	return a;
}

appendday(a: array of (int, int), x: (int, int)): array of (int, int)
{
	n := array[len a + 1] of (int, int);
	n[0:] = a;
	n[len a] = x;
	return n;
}

#
# Recurrence
#
inarray(a: array of int, v: int): int
{
	for(i := 0; i < len a; i++)
		if(a[i] == v)
			return 1;
	return 0;
}

monthdayok(y, m, d: int, bm: array of int): int
{
	if(len bm == 0)
		return 1;
	md := monthdays(y, m);
	for(i := 0; i < len bm; i++){
		v := bm[i];
		if(v > 0 && v == d)
			return 1;
		if(v < 0 && md + v + 1 == d)
			return 1;
	}
	return 0;
}

dayok(y, m, d, wd: int, bd: array of (int, int)): int
{
	if(len bd == 0)
		return 1;
	for(i := 0; i < len bd; i++){
		(ord, dw) := bd[i];
		if(dw != wd)
			continue;
		if(ord == 0)
			return 1;
		if(ord > 0){
			if((d-1)/7 + 1 == ord)
				return 1;
		}else{
			md := monthdays(y, m);
			if((md-d)/7 + 1 == -ord)
				return 1;
		}
	}
	return 0;
}

ydayok(y, yd: int, by: array of int): int
{
	if(len by == 0)
		return 1;
	mdays := 365 + leap(y);
	for(i := 0; i < len by; i++){
		v := by[i];
		if(v > 0 && v == yd+1)
			return 1;
		if(v < 0 && mdays + v == yd)
			return 1;
	}
	return 0;
}

gen(r: ref Rrule, start: ref Stamp, zone: ref Tz->Zone,
    t1: big, limit: int): (array of big, string)
{
	res: array of big;
	(dy, dm, dd) := (start.y, start.mo, start.d);
	h := start.h;
	mi := start.mi;
	se := start.s;
	day0 := days(dy, dm, dd);
	emitn := 0;
	period := 0;
	i, j, t: int;
	for(;;){
		if(period > 5000 || len res >= limit)
			break;
		cands: array of int;	# day numbers
		case r.freq {
		1 =>
			cands = addint(cands, day0 + period*r.interval);
		2 =>
			# week start (WKST)
			ws := day0 - ((weekday(day0) - r.wkst + 7) % 7);
			base := ws + period*7*r.interval;
			if(len r.byday == 0)
				cands = addint(cands, base + ((weekday(day0)-r.wkst+7)%7));
			else
				for(i = 0; i < 7; i++)
					for(j = 0; j < len r.byday; j++)
						if(r.byday[j].t1 == (r.wkst+i)%7)
							cands = addint(cands, base+i);
		3 or 4 =>
			# month index for monthly, year+month for yearly
			if(r.freq == 3){
				total := (dy*12 + (dm-1)) + period*r.interval;
				y := total/12;
				m := total%12 + 1;
				cands = monthcands(r, y, m, dd);
			}else{
				y := dy + period*r.interval;
				if(len r.bymonth == 0){
					cands = yearcands(r, y, dm, dd);
				}else{
					for(k := 0; k < len r.bymonth; k++)
						cands = concatint(cands, yearcands(r, y, r.bymonth[k], dd));
				}
			}
		* =>
			break;
		}
		# BYMONTH filter
		if(len r.bymonth > 0){
			f: array of int;
			for(i = 0; i < len cands; i++){
				(y, m, d) := civil(cands[i]);
				if(inarray(r.bymonth, m))
					f = addint(f, cands[i]);
			}
			cands = f;
		}
		# day filters come before the times: BYSETPOS is applied to
		# the instances of the period, after BYHOUR/BYMINUTE/BYSECOND.
		daysel: array of int;
		for(i = 0; i < len cands; i++){
			day := cands[i];
			(y, m, d) := civil(day);
			wd := weekday(day);
			if(!monthdayok(y, m, d, r.bymday))
				continue;
			if(!dayok(y, m, d, wd, r.byday))
				continue;
			yd := day - days(y,1,1);
			if(!ydayok(y, yd, r.byyday))
				continue;
			daysel = addint(daysel, day);
		}
		hs := r.byhour;
		if(len hs == 0){
			hs = array[1] of int;
			hs[0] = start.h;
		}
		ms := r.bymin;
		if(len ms == 0){
			ms = array[1] of int;
			ms[0] = start.mi;
		}
		ss := r.bysec;
		if(len ss == 0){
			ss = array[1] of int;
			ss[0] = start.s;
		}
		insts: array of big;
		for(i = 0; i < len daysel; i++){
			(y, m, d) := civil(daysel[i]);
			for(hi := 0; hi < len hs; hi++)
				for(mi := 0; mi < len ms; mi++)
					for(si := 0; si < len ss; si++){
						(sec, zerr) := zone.local2utc(y, m, d,
							hs[hi], ms[mi], ss[si], 0);
						if(zerr != nil)
							return (res, zerr);
						insts = addbig(insts, sec);
					}
		}
		for(i = 0; i < len insts; i++)
			for(j = i+1; j < len insts; j++)
				if(insts[j] < insts[i]){
					t := insts[i]; insts[i] = insts[j]; insts[j] = t;
				}
		if(len r.bysetpos > 0 && len insts > 0){
			sel: array of big;
			for(i = 0; i < len r.bysetpos; i++){
				p := r.bysetpos[i];
				idx := p-1;
				if(p < 0)
					idx = len insts + p;
				if(idx >= 0 && idx < len insts)
					sel = addbig(sel, insts[idx]);
			}
			insts = sel;
			for(i = 0; i < len insts; i++)
				for(j = i+1; j < len insts; j++)
					if(insts[j] < insts[i]){
						t := insts[i]; insts[i] = insts[j]; insts[j] = t;
					}
		}
		for(i = 0; i < len insts; i++){
			sec := insts[i];
			if(sec < start.sec)
				continue;
			if(r.until != nil && sec > r.until.sec)
				break;
			if(sec >= t1 && r.count == 0)
				break;
			res = addbig(res, sec);
			emitn++;
			if(r.count > 0 && emitn >= r.count)
				return (res, nil);
		}
		period++;
		if(r.count == 0 && len cands > 0 && cands[len cands-1] > day0+100000)
			break;
	}
	return (res, nil);
}

concatint(a: array of int, b: array of int): array of int
{
	for(i := 0; i < len b; i++)
		a = addint(a, b[i]);
	return a;
}

monthcands(r: ref Rrule, y, m, startday: int): array of int
{
	a: array of int;
	md := monthdays(y, m);
	if(len r.bymday > 0){
		for(i := 0; i < len r.bymday; i++){
			v := r.bymday[i];
			d := v;
			if(v < 0)
				d = md + v + 1;
			if(d >= 1 && d <= md)
				a = addint(a, days(y,m,d));
		}
		return a;
	}
	if(len r.byday > 0){
		for(d := 1; d <= md; d++){
			wd := weekday(days(y,m,d));
			if(dayok(y,m,d,wd,r.byday))
				a = addint(a, days(y,m,d));
		}
		return a;
	}
	if(startday <= md)
		a = addint(a, days(y,m,startday));
	return a;
}

week1(year, wkst: int): int
{
	jan4 := days(year, 1, 4);
	return jan4 - ((weekday(jan4) - wkst + 7) % 7);
}

yearcands(r: ref Rrule, y, m, startday: int): array of int
{
	if(len r.byweekno > 0){
		a: array of int;
		w1 := week1(y, r.wkst);
		weeks := (week1(y+1, r.wkst) - w1)/7;
		for(i := 0; i < len r.byweekno; i++){
			v := r.byweekno[i];
			w := v;
			if(v < 0)
				w = weeks + v + 1;
			if(w < 1 || w > weeks)
				continue;
			start := w1 + (w-1)*7;
			for(d := 0; d < 7; d++){
				day := start + d;
				(y2, m2, d2) := civil(day);
				if(y2 != y)
					continue;
				wd := weekday(day);
				if(len r.byday > 0 && !dayok(y2, m2, d2, wd, r.byday))
					continue;
				a = addint(a, day);
			}
		}
		return a;
	}
	if(len r.byyday > 0){
		a: array of int;
		mdays := 365 + leap(y);
		for(i := 0; i < len r.byyday; i++){
			v := r.byyday[i];
			d := v-1;
			if(v < 0)
				d = mdays + v;
			if(d >= 0 && d < mdays)
				a = addint(a, days(y,1,1)+d);
		}
		return a;
	}
	return monthcands(r, y, m, startday);
}

parseduration(s: string): big
{
	i := 0;
	if(i < len s && s[i] == 'P')
		i++;
	total := 0;
	cur := 0;
	for(; i < len s; i++){
		c := s[i];
		if(c >= '0' && c <= '9'){
			cur = cur*10 + (int c - '0');
			continue;
		}
		case c {
		'W' => total += cur*7*86400;
		'D' => total += cur*86400;
		'H' => total += cur*3600;
		'M' => total += cur*60;
		'S' => total += cur;
		}
		cur = 0;
	}
	return big total;
}

tzoffset(v: string): (int, string)
{
	if(len v < 5)
		return (0, "icalendar: bad TZOFFSET " + v);
	i := 0;
	sign := 1;
	if(v[0] == '+' || v[0] == '-'){
		if(v[0] == '-')
			sign = -1;
		i = 1;
	}
	n := len v - i;
	if(n != 4 && n != 6)
		return (0, "icalendar: bad TZOFFSET " + v);
	for(k := i; k < len v; k++)
		if(v[k] < '0' || v[k] > '9')
			return (0, "icalendar: bad TZOFFSET " + v);
	hh := int v[i:i+2];
	mm := int v[i+2:i+4];
	ss := 0;
	if(n == 6)
		ss = int v[i+4:i+6];
	return (sign*(hh*3600 + mm*60 + ss), nil);
}

addtrans(a: array of ref Tz->Transition, t: ref Tz->Transition): array of ref Tz->Transition
{
	n := array[len a + 1] of ref Tz->Transition;
	n[0:] = a;
	n[len a] = t;
	return n;
}

# Build a Zone from each VTIMEZONE in the calendar.  STANDARD/DAYLIGHT
# DTSTART is wall time in TZOFFSETFROM; an optional yearly RRULE and
# RDATE expand the transitions through the year after t1.
loadvtimezones(cal: ref Cal, t1: big)
{
	customzones = nil;
	if(cal == nil || cal.root == nil)
		return;
	parts: list of ref ZPart;
	for(l := cal.root.kids; l != nil; l = tl l){
		c := hd l;
		if(c.name != "VTIMEZONE")
			continue;
		tp := c.get("TZID");
		if(tp == nil)
			continue;
		tzid := tp.value;
		trans: array of ref Tz->Transition;
		for(kl := c.kids; kl != nil; kl = tl kl){
			sc := hd kl;
			if(sc.name != "STANDARD" && sc.name != "DAYLIGHT")
				continue;
			sp := sc.get("DTSTART");
			fo := sc.get("TZOFFSETFROM");
			top := sc.get("TZOFFSETTO");
			if(sp == nil || fo == nil || top == nil)
				continue;
			base: ref Stamp;
			berr: string;
			(base, berr) = parse_stamp(sp, tz->utc());
			if(berr != nil)
				continue;
			foff: int;
			ferr: string;
			toff: int;
			terr: string;
			(foff, ferr) = tzoffset(fo.value);
			(toff, terr) = tzoffset(top.value);
			if(ferr != nil || terr != nil)
				continue;
			isdst := 0;
			tname := "STD";
			if(sc.name == "DAYLIGHT"){
				isdst = 1;
				tname = "DST";
			}
			np := sc.get("TZNAME");
			if(np != nil)
				tname = np.text();
			trans = addtrans(trans, ref Tz->Transition(
				base.sec - big foff, toff, isdst, tname));
			rp := sc.get("RRULE");
			if(rp != nil){
				(r, rerr) := parse_rrule(rp.value);
				if(rerr == nil){
					(civ, cerr) := tz->utc().utc2local(t1);
					if(cerr == nil){
						end := big days(civ.y + 2, 1, 1) * big 86400;
						(ls, gerr) := gen(r, base, tz->utc(), end, 5000);
						if(gerr == nil)
							for(q := 0; q < len ls; q++)
								trans = addtrans(trans, ref Tz->Transition(
									ls[q] - big foff, toff, isdst, tname));
					}
				}
			}
			for(rl := sc.all("RDATE"); rl != nil; rl = tl rl){
				p := hd rl;
				last := 0;
				for(q := 0; q <= len p.value; q++)
					if(q == len p.value || p.value[q] == ','){
						val := p.value[last:q];
						last = q+1;
						if(val == "")
							continue;
						vp := ref Prop("RDATE", p.params, val, nil, 0);
						(rs, rerr) := parse_stamp(vp, tz->utc());
						if(rerr == nil)
							trans = addtrans(trans, ref Tz->Transition(
								rs.sec - big foff, toff, isdst, tname));
					}
			}
		}
		if(len trans == 0)
			continue;
		found := 0;
		for(pl := parts; pl != nil; pl = tl pl)
			if((hd pl).name == tzid){
				(hd pl).trans = concattrans((hd pl).trans, trans);
				found = 1;
			}
		if(!found)
			parts = ref ZPart(tzid, trans) :: parts;
	}
	for(pl := parts; pl != nil; pl = tl pl){
		a := (hd pl).trans;
		for(i := 0; i < len a; i++)
			for(j := i+1; j < len a; j++)
				if(a[j].at < a[i].at){
					tt := a[i]; a[i] = a[j]; a[j] = tt;
				}
		# DTSTART plus an RRULE's first occurrence is the same
		# transition; keep one so the previous offset is right.
		u: array of ref Tz->Transition;
		for(i = 0; i < len a; i++)
			if(len u == 0 || a[i].at != u[len u-1].at)
				u = addtrans(u, a[i]);
		customzones = ((hd pl).name,
			ref Tz->Zone((hd pl).name, u, maketail(u))) :: customzones;
	}
}

ZPart: adt {
	name:	string;
	trans:	array of ref Tz->Transition;
};

concattrans(a, b: array of ref Tz->Transition): array of ref Tz->Transition
{
	for(i := 0; i < len b; i++)
		a = addtrans(a, b[i]);
	return a;
}

posixname(s, def: string): string
{
	if(len s >= 3){
		ok := 1;
		for(i := 0; i < len s; i++)
			if(!((s[i] >= 'A' && s[i] <= 'Z') ||
			     (s[i] >= 'a' && s[i] <= 'z')))
				ok = 0;
		if(ok)
			return s;
	}
	return def;
}

posixoff(off: int): string
{
	v := -off;
	sign := "";
	if(v < 0){
		sign = "-";
		v = -v;
	}
	h := v / 3600;
	m := (v / 60) % 60;
	ss := v % 60;
	out := sign + string h;
	if(m != 0 || ss != 0){
		if(m < 10)
			out += ":0" + string m;
		else
			out += ":" + string m;
	}
	if(ss != 0){
		if(ss < 10)
			out += ":0" + string ss;
		else
			out += ":" + string ss;
	}
	return out;
}

# One POSIX M rule from a transition: its local time in the offset
# before it gives month, week, weekday and wall time.
mrule(at: big, before: int): string
{
	lt := at + big before;
	day := int (lt / big 86400);
	rem := int (lt - big day * big 86400);
	if(rem < 0){
		rem += 86400;
		day--;
	}
	(y, mo, d) := civil(day);
	md := monthdays(y, mo);
	week := (d-1)/7 + 1;
	if(d + 7 > md)
		week = 5;
	wd := (weekday(day) + 1) % 7;	# POSIX: 0 is Sunday
	hh := rem / 3600;
	mi := (rem / 60) % 60;
	t := string hh;
	if(mi != 0){
		if(mi < 10)
			t += ":0" + string mi;
		else
			t += ":" + string mi;
	}
	return "M" + string mo + "." + string week + "." + string wd + "/" + t;
}

# A POSIX tail from the last STANDARD and DAYLIGHT transitions.  The
# rule repeats the last observed week/day pattern, which covers zones
# whose DST rules are stable (the common case); an irregular last year
# would need a full rule model instead.
maketail(trans: array of ref Tz->Transition): string
{
	if(len trans == 0)
		return nil;
	sidx := -1;
	didx := -1;
	for(i := 0; i < len trans; i++)
		if(trans[i].isdst)
			didx = i;
		else
			sidx = i;
	if(sidx < 0 || didx < 0){
		last := trans[len trans-1];
		return posixname(last.abbr, "STD") + posixoff(last.off);
	}
	sbefore := trans[sidx].off;
	if(sidx > 0)
		sbefore = trans[sidx-1].off;
	else if(didx >= 0)
		sbefore = trans[didx].off;
	dbefore := trans[didx].off;
	if(didx > 0)
		dbefore = trans[didx-1].off;
	else if(sidx >= 0)
		dbefore = trans[sidx].off;
	srule := mrule(trans[sidx].at, sbefore);
	drule := mrule(trans[didx].at, dbefore);
	if(srule == nil || drule == nil)
		return nil;
	return posixname(trans[sidx].abbr, "STD") + posixoff(trans[sidx].off) +
		posixname(trans[didx].abbr, "DST") + posixoff(trans[didx].off) +
		"," + drule + "," + srule;
}

RangeX: adt {
	uid:	string;
	rec:	big;
	delta:	big;
	dur:	big;
	hasdur:	int;
	allday:	int;
	c:	ref Comp;
};

expand(cal: ref Cal, zone: ref Tz->Zone,
       from, t1: big, limit: int): (array of ref Instance, string)
{
	if(sys == nil)
		init();
	if(zone == nil)
		zone = tz->utc();
	res: array of ref Instance;
	if(cal == nil || cal.root == nil)
		return (res, nil);
	loadvtimezones(cal, t1);
	# collect masters and exceptions
	masters: list of ref Comp;
	excs: list of ref Comp;
	ranges: list of ref RangeX;
	for(l := cal.root.kids; l != nil; l = tl l){
		c := hd l;
		if(c.name != "VEVENT" && c.name != "VTODO")
			continue;
		if(c.get("RECURRENCE-ID") != nil){
			rp := c.get("RECURRENCE-ID");
			if(rp.param("RANGE") == "THISANDFUTURE"){
				(rid, e1) := parse_stamp(rp, zone);
				if(e1 != nil)
					return (res, e1);
				sp2 := c.get("DTSTART");
				if(sp2 == nil)
					continue;
				(ns, e2) := parse_stamp(sp2, zone);
				if(e2 != nil)
					return (res, e2);
				rdur := big 0;
				hasdur := 0;
				if(c.get("DTEND") != nil){
					(e3, e4) := stampsec(c, "DTEND", zone);
					if(e4 != nil)
						return (res, e4);
					rdur = e3 - ns.sec;
					hasdur = 1;
				}else if(c.get("DURATION") != nil){
					rdur = duration(c);
					hasdur = 1;
				}
				ranges = ref RangeX(uid(c), rid.sec, ns.sec-rid.sec,
					rdur, hasdur, ns.kind == DkDate, c) :: ranges;
			}else
				excs = c :: excs;
		}
		else
			masters = c :: masters;
	}
	for(ml := masters; ml != nil; ml = tl ml){
		c := hd ml;
		sp := c.get("DTSTART");
		if(sp == nil)
			continue;
		(st, err) := parse_stamp(sp, zone);
		if(err != nil)
			return (res, err);
		allday := (st.kind == DkDate);
		ezone := zone;
		if(sp.param("TZID") != nil){
			(z2, zerr2) := zonefor(sp.param("TZID"));
			if(zerr2 == nil)
				ezone = z2;
		}
		end := big 0;
		if(c.get("DTEND") != nil){
			(end, err) = stampsec(c, "DTEND", zone);
			if(err != nil)
				return (res, err);
		}else if(c.get("DURATION") != nil){
			end = st.sec + duration(c);
		}else if(allday)
			end = st.sec + big 86400;
		else
			end = st.sec;
		dur := end - st.sec;
		# base occurrence list and per-occurrence end
		starts: array of big;
		ends: array of big;
		rp := c.get("RRULE");
		if(rp != nil){
			r: ref Rrule;
			(r, err) = parse_rrule(rp.value);
			if(err != nil)
				return (res, err);
			(starts, err) = gen(r, st, ezone, t1 + big 86400, limit+1);
			if(err != nil)
				return (res, err);
		}else
			starts = addbig(starts, st.sec);
		for(j := 0; j < len starts; j++)
			ends = addbig(ends, starts[j] + dur);
		# RDATE
		for(rl := c.all("RDATE"); rl != nil; rl = tl rl){
			p := hd rl;
			vals: array of string;
			last := 0;
			for(i := 0; i <= len p.value; i++)
				if(i == len p.value || p.value[i] == ','){
					vals = addstr(vals, p.value[last:i]);
					last = i+1;
				}
			for(i = 0; i < len vals; i++){
				val := vals[i];
				rde := end;
				rddur := big -1;
				slash := -1;
				for(j := 0; j < len val; j++)
					if(val[j] == '/'){
						slash = j;
						break;
					}
				if(slash >= 0){
					rgt := val[slash+1:];
					val = val[0:slash];
					if(len rgt > 0 && rgt[0] == 'P'){
						rddur = parseduration(rgt);
					}else{
						rp2 := ref Prop("RDATE", p.params, rgt, nil, 0);
						(rs2, rerr2) := parse_stamp(rp2, zone);
						if(rerr2 == nil)
							rde = rs2.sec;
					}
				}
				vp := ref Prop("RDATE", p.params, val, nil, 0);
				(rs, rerr) := parse_stamp(vp, zone);
				if(rerr == nil){
					if(rddur >= big 0)
						rde = rs.sec + rddur;
					else if(slash < 0)
						rde = rs.sec + dur;
					starts = addbig(starts, rs.sec);
					ends = addbig(ends, rde);
				}
			}
		}
		# EXDATE
		ex: array of big;
		for(el := c.all("EXDATE"); el != nil; el = tl el){
			p := hd el;
			vals: array of string;
			last := 0;
			for(i := 0; i <= len p.value; i++)
				if(i == len p.value || p.value[i] == ','){
					vals = addstr(vals, p.value[last:i]);
					last = i+1;
				}
			for(i = 0; i < len vals; i++){
				vp := ref Prop("EXDATE", p.params, vals[i], nil, 0);
				(rs, rerr) := parse_stamp(vp, zone);
				if(rerr == nil)
					ex = addbig(ex, rs.sec);
			}
		}
		for(i := 0; i < len starts; i++){
			origStart := starts[i];
			origEnd := ends[i];
			dup := 0;
			for(k := 0; k < len ex; k++)
				if(ex[k] == origStart)
					dup = 1;
			if(dup)
				continue;
			# single exception?
			ec: ref Comp;
			for(xl := excs; xl != nil; xl = tl xl){
				rp2 := (hd xl).get("RECURRENCE-ID");
				if(rp2 == nil || uid(hd xl) != uid(c))
					continue;
				(rs2, rerr) := parse_stamp(rp2, zone);
				if(rerr == nil && rs2.sec == origStart){
					ec = hd xl;
					break;
				}
			}
			# latest THISANDFUTURE whose start is at or before this one
			rx: ref RangeX;
			for(rl := ranges; rl != nil; rl = tl rl){
				r := hd rl;
				if(r.uid != uid(c) || r.rec > origStart)
					continue;
				if(rx == nil || r.rec > rx.rec)
					rx = r;
			}
			start := origStart;
			useend := origEnd;
			use := c;
			useallday := allday;
			recur := "";
			if(rx != nil){
				start = origStart + rx.delta;
				use = rx.c;
				useallday = rx.allday;
				if(rx.hasdur)
					useend = start + rx.dur;
				else
					useend = start + dur;
			}
			if(ec != nil){
				use = ec;
				sp2 := ec.get("DTSTART");
				if(sp2 != nil){
					(s2, e2) := parse_stamp(sp2, zone);
					if(e2 == nil){
						start = s2.sec;
						useallday = (s2.kind == DkDate);
					}
				}
				if(ec.get("DTEND") != nil){
					(e3, e4) := stampsec(ec, "DTEND", zone);
					if(e4 == nil)
						useend = e3;
				}else
					useend = start + dur;
				rg := ec.get("RECURRENCE-ID");
				if(rg != nil)
					recur = rg.value;
			}
			iend := useend;
			if(iend == start)
				iend = start + big 1;
			if(start >= t1)
				continue;
			if(iend <= from)
				continue;
			if(len res >= limit)
				return (res, "icalendar: limit exceeded");
			ins := ref Instance(uid(use), recur, start, iend, useallday,
					    textof(use, "SUMMARY"), textof(use, "LOCATION"),
					    textof(use, "STATUS"), nil);
			res = addinst(res, ins);
		}
	}
	return (res, nil);
}

uid(c: ref Comp): string
{
	p := c.get("UID");
	if(p == nil)
		return "";
	return p.value;
}

textof(c: ref Comp, name: string): string
{
	p := c.get(name);
	if(p == nil)
		return "";
	return p.text();
}
