implement Httpd;

# HTTP/1.x wire format: one request from a byte buffer and one response
# back.  No socket is opened here.

include "sys.m";
	sys: Sys;

include "daytime.m";
	daytime: Daytime;

include "tls.m";
	tlsmod: TLS;
	ServerConfig, Conn: import tlsmod;

include "httpd.m";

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

# Case-insensitive lookup; request headers keep their original case.
hdrval(r: ref Request, name: string): string
{
	want := lower(name);
	for(l := r.headers; l != nil; l = tl l)
		if(lower((hd l).name) == want)
			return (hd l).value;
	return nil;
}

htrim(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t'))
		j--;
	return s[i:j];
}

# Method and Content-Length from a complete header block, if present.
headinfo(data: array of byte): (string, int, int)
{
	s := string data;
	h := strstr(s, "\r\n\r\n");
	if(h < 0)
		return ("", -1, 0);
	hdr := s[0:h];
	sp := strstr(hdr, " ");
	if(sp <= 0)
		return ("", -1, 0);
	method := hdr[0:sp];
	cl := -1;
	p := strstr(hdr, "\r\n");
	if(p < 0)
		return (method, cl, 1);
	p += 2;
	while(p <= len hdr){
		e := strstr(hdr[p:], "\r\n");
		line := hdr[p:];
		if(e >= 0)
			line = hdr[p:p+e];
		c := strstr(line, ":");
		if(c > 0 && lower(htrim(line[0:c])) == "content-length"){
			v := htrim(line[c+1:]);
			n := 0;
			for(i := 0; i < len v; i++){
				if(v[i] < '0' || v[i] > '9')
					return (method, -1, 1);
				n = n*10 + int (v[i] - '0');
			}
			cl = n;
		}
		if(e < 0)
			break;
		p += e + 2;
	}
	return (method, cl, 1);
}

# 0: no expectation, 1: 100-continue, 2: anything else.
expecttype(data: array of byte): int
{
	s := string data;
	h := strstr(s, "\r\n\r\n");
	if(h < 0)
		return 0;
	hdr := s[0:h];
	p := strstr(hdr, "\r\n");
	if(p < 0)
		return 0;
	p += 2;
	while(p <= len hdr){
		e := strstr(hdr[p:], "\r\n");
		line := hdr[p:];
		if(e >= 0)
			line = hdr[p:p+e];
		c := strstr(line, ":");
		if(c > 0 && lower(htrim(line[0:c])) == "expect"){
			v := lower(htrim(line[c+1:]));
			if(v == "100-continue")
				return 1;
			return 2;
		}
		if(e < 0)
			break;
		p += e + 2;
	}
	return 0;
}

# Per-method body cap from a complete header block; 0 or 413.
prescan(data: array of byte): int
{
	(method, cl, ok) := headinfo(data);
	if(!ok || cl < 0)
		return 0;
	if(cl > 16*1024*1024)
		return 413;
	return checklength(method, cl);
}

token(s: string): int
{
	if(len s == 0)
		return 0;
	for(i := 0; i < len s; i++)
		if(s[i] <= ' ' || s[i] >= 127)
			return 0;
	return 1;
}

parse(data: array of byte, lim: ref Limits): (ref Request, int, string)
{
	linecap := 8192;
	hcap := 16384;
	ncap := 64;
	bcap := 16*1024*1024;
	if(lim != nil){
		if(lim.line > 0)
			linecap = lim.line;
		if(lim.headers > 0)
			hcap = lim.headers;
		if(lim.nheaders > 0)
			ncap = lim.nheaders;
		if(lim.body > 0)
			bcap = lim.body;
	}
	n := len data;
	# request line
	le := -1;
	for(i := 0; i+1 < n; i++)
		if(data[i] == byte '\r' && data[i+1] == byte '\n'){
			le = i;
			break;
		}
	if(le < 0)
		return (nil, 0, "incomplete request line");
	if(le > linecap)
		return (nil, 0, "request line too long");
	line := string data[0:le];
	sp1 := strstr(line, " ");
	if(sp1 <= 0)
		return (nil, 0, "bad request line");
	sp2 := strstr(line[sp1+1:], " ");
	if(sp2 < 0)
		return (nil, 0, "bad request line");
	sp2 += sp1+1;
	method := line[0:sp1];
	target := line[sp1+1:sp2];
	version := line[sp2+1:];
	if(!token(method) || !token(target) || target[0] == 0)
		return (nil, 0, "bad request line");
	if(version != "HTTP/1.1" && version != "HTTP/1.0")
		return (nil, 0, "unsupported HTTP version");

	# headers
	p := le+2;
	hstart := p;
	headers: list of ref Header;
	hcount := 0;
	hend := -1;
	while(p < n){
		e := -1;
		for(i := p; i+1 < n; i++)
			if(data[i] == byte '\r' && data[i+1] == byte '\n'){
				e = i;
				break;
			}
		if(e < 0)
			return (nil, 0, "incomplete headers");
		if(e == p){
			hend = e+2;
			break;
		}
		if(e - p > hcap || e+2 - hstart > hcap)
			return (nil, 0, "headers too large");
		if(hcount >= ncap)
			return (nil, 0, "too many headers");
		hline := string data[p:e];
		if(hline[0] == ' ' || hline[0] == '\t')
			return (nil, 0, "obsolete header folding");
		c := strstr(hline, ":");
		if(c <= 0)
			return (nil, 0, "bad header");
		for(q := 0; q < len hline; q++)
			if(int hline[q] == 0)
				return (nil, 0, "NUL in header");
		name := hline[0:c];
		if(!token(name))
			return (nil, 0, "bad header name");
		val := htrim(hline[c+1:]);
		headers = ref Header(name, val) :: headers;
		hcount++;
		p = e+2;
	}
	if(hend < 0)
		return (nil, 0, "incomplete headers");
	if(hend - hstart > hcap)
		return (nil, 0, "headers too large");

	req := ref Request(method, target, version, headers, nil, "", nil);
	hdups := 0;
	cl := -1;
	te := 0;
	for(l := req.headers; l != nil; l = tl l){
		ln := lower((hd l).name);
		if(ln == "content-length"){
			hdups++;
			v := (hd l).value;
			if(v == "")
				return (nil, 0, "bad content-length");
			cl = 0;
			for(i := 0; i < len v; i++){
				if(v[i] < '0' || v[i] > '9')
					return (nil, 0, "bad content-length");
				cl = cl*10 + int (v[i] - '0');
			}
		}
		if(ln == "transfer-encoding"){
			te = 1;
			if(lower((hd l).value) != "chunked")
				return (nil, 0, "unsupported transfer-encoding");
		}
	}
	if(hdups > 1)
		return (nil, 0, "duplicate content-length");
	if(te && cl >= 0)
		return (nil, 0, "content-length with transfer-encoding");

	body: array of byte;
	used := hend;
	if(te){
		body = nil;
		p = hend;
		for(;;){
			e := -1;
			for(i := p; i+1 < n; i++)
				if(data[i] == byte '\r' && data[i+1] == byte '\n'){
					e = i;
					break;
				}
			if(e < 0)
				return (nil, 0, "incomplete chunk");
			sz := string data[p:e];
			semi := strstr(sz, ";");
			if(semi >= 0)
				sz = sz[0:semi];
			if(len sz > 64)
				return (nil, 0, "chunk size too long");
			v := 0;
			for(q := 0; q < len sz; q++){
				c := sz[q];
				d := -1;
				if(c >= '0' && c <= '9')
					d = int c - '0';
				else if(c >= 'a' && c <= 'f')
					d = int c - 'a' + 10;
				else if(c >= 'A' && c <= 'F')
					d = int c - 'A' + 10;
				if(d < 0)
					return (nil, 0, "bad chunk size");
				v = v*16 + d;
			}
			p = e+2;
			if(v == 0){
				# trailers end at the next blank line
				for(;;){
					e = -1;
					for(i = p; i+1 < n; i++)
						if(data[i] == byte '\r' && data[i+1] == byte '\n'){
							e = i;
							break;
						}
					if(e < 0)
						return (nil, 0, "incomplete trailers");
					if(e == p)
						break;
					p = e+2;
				}
				used = p+2;
				break;
			}
			if(v > bcap - len body)
				return (nil, 0, "body too large");
			if(p+v+2 > n)
				return (nil, 0, "incomplete chunk data");
			chunk := data[p:p+v];
			nb := array[len body + len chunk] of byte;
			nb[0:] = body;
			nb[len body:] = chunk;
			body = nb;
			if(data[p+v] != byte '\r' || data[p+v+1] != byte '\n')
				return (nil, 0, "bad chunk terminator");
			p += v+2;
		}
	}else if(cl >= 0){
		if(cl > bcap)
			return (nil, 0, "body too large");
		if(hend + cl > n)
			return (nil, 0, "incomplete body");
		body = data[hend:hend+cl];
		used = hend + cl;
	}
	req.body = body;
	return (req, used, nil);
}

reason(status: int): string
{
	case status {
	200 => return "OK";
	201 => return "Created";
	204 => return "No Content";
	207 => return "Multi-Status";
	301 => return "Moved Permanently";
	302 => return "Found";
	304 => return "Not Modified";
	400 => return "Bad Request";
	401 => return "Unauthorized";
	403 => return "Forbidden";
	404 => return "Not Found";
	405 => return "Method Not Allowed";
	409 => return "Conflict";
	412 => return "Precondition Failed";
	413 => return "Payload Too Large";
	415 => return "Unsupported Media Type";
	417 => return "Expectation Failed";
	431 => return "Request Header Fields Too Large";
	500 => return "Internal Server Error";
	501 => return "Not Implemented";
	503 => return "Service Unavailable";
	}
	return "Status";
}

badheader(s: string): int
{
	for(i := 0; i < len s; i++)
		if(s[i] == '\r' || s[i] == '\n' || int s[i] == 0)
			return 1;
	return 0;
}

render(r: ref Response): array of byte
{
	sec := 0;
	if(daytime == nil)
		daytime = load Daytime Daytime->PATH;
	if(daytime != nil)
		sec = daytime->now();
	return renderat(r, 0, sec);
}

pad2(n: int): string
{
	if(n < 10)
		return "0" + string n;
	return string n;
}

date(sec: int): string
{
	if(daytime == nil)
		daytime = load Daytime Daytime->PATH;
	if(daytime == nil)
		return "";
	tm := daytime->gmt(sec);
	if(tm == nil)
		return "";
	wdays := array[] of {"Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"};
	mons := array[] of {"Jan", "Feb", "Mar", "Apr", "May", "Jun",
		"Jul", "Aug", "Sep", "Oct", "Nov", "Dec"};
	if(tm.wday < 0 || tm.wday > 6 || tm.mon < 0 || tm.mon > 11)
		return "";
	return wdays[tm.wday] + ", " + pad2(tm.mday) + " " + mons[tm.mon] +
		" " + string (tm.year + 1900) + " " + pad2(tm.hour) + ":" +
		pad2(tm.min) + ":" + pad2(tm.sec) + " GMT";
}

renderat(r: ref Response, keepalive: int, sec: int): array of byte
{
	if(r == nil)
		return nil;
	body := r.body;
	if(r.status == 204 || r.status == 304)
		body = nil;
	rs := r.reason;
	if(rs == "")
		rs = reason(r.status);
	out := "HTTP/1.1 " + string r.status + " " + rs + "\r\n";
	havecl := 0;
	haveserver := 0;
	havedate := 0;
	haveconn := 0;
	for(l := r.headers; l != nil; l = tl l){
		h := hd l;
		if(badheader(h.name) || badheader(h.value))
			continue;
		ln := lower(h.name);
		if(ln == "content-length")
			havecl = 1;
		if(ln == "server")
			haveserver = 1;
		if(ln == "date")
			havedate = 1;
		if(ln == "connection")
			haveconn = 1;
		out += h.name + ": " + h.value + "\r\n";
	}
	if(!haveserver)
		out += "Server: limbo-caldav\r\n";
	if(!havedate){
		d := date(sec);
		if(d != "")
			out += "Date: " + d + "\r\n";
	}
	if(!haveconn){
		conn := "close";
		if(keepalive)
			conn = "keep-alive";
		out += "Connection: " + conn + "\r\n";
	}
	if(!havecl)
		out += "Content-Length: " + string len body + "\r\n";
	out += "\r\n";
	if(body != nil)
		out += string body;
	return array of byte out;
}

bodycap(method: string): int
{
	case method {
	"PUT" => return 10*1024*1024;
	"POST" => return 64*1024;
	"PROPFIND" or "PROPPATCH" or "REPORT" or "MKCALENDAR" =>
		return 1024*1024;
	}
	return 0;
}

checklength(method: string, n: int): int
{
	cap := bodycap(method);
	if(cap > 0 && n > cap)
		return 413;
	return 0;
}

keepalive(version, connection: string, used, max: int): int
{
	if(used >= max)
		return 0;
	c := lower(connection);
	if(strstr(c, "close") >= 0)
		return 0;
	if(version == "HTTP/1.1")
		return 1;
	if(version == "HTTP/1.0" && strstr(c, "keep-alive") >= 0)
		return 1;
	return 0;
}

# ALPN protocol names are non-empty printable ASCII without a comma or
# space; config lists are comma separated and may have space around.
alpnname(s: string): int
{
	if(len s == 0 || len s > 255)
		return 0;
	for(i := 0; i < len s; i++){
		c := int s[i];
		if(c < 16r21 || c > 16r7E || c == ',')
			return 0;
	}
	return 1;
}

revstr(l: list of string): list of string
{
	r: list of string;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

alpnparse(s: string): (list of string, string)
{
	if(s == nil || s == "")
		return (nil, "alpn: no protocol");
	out: list of string;
	start := 0;
	for(i := 0; i <= len s; i++){
		if(i < len s && s[i] != ',')
			continue;
		p := htrim(s[start:i]);
		if(!alpnname(p))
			return (nil, "alpn: bad protocol");
		dup := 0;
		for(l := out; l != nil; l = tl l)
			if(hd l == p)
				dup = 1;
		if(!dup)
			out = p :: out;
		start = i + 1;
	}
	return (revstr(out), nil);
}

# The server's order wins: the first protocol it offers that the
# client also offers.  nil when they do not overlap.
alpnselect(client, server: list of string): string
{
	for(s := server; s != nil; s = tl s)
		for(c := client; c != nil; c = tl c)
			if(hd s == hd c)
				return hd s;
	return nil;
}

# The pure part of a TLS server configuration.  The certificate and
# key are read only at startup (Tls->checkserver); this checks the
# names and the ALPN policy, which serves HTTP/1.1 only.
tlsconf(certfile, keyfile, alpn: string): (ref Tlsconf, string)
{
	if(certfile == nil || certfile == "")
		return (nil, "tls: no certificate file");
	if(keyfile == nil || keyfile == "")
		return (nil, "tls: no key file");
	(al, e) := alpnparse(alpn);
	if(e != nil)
		return (nil, e);
	for(l := al; l != nil; l = tl l)
		if(hd l != "http/1.1")
			return (nil, "tls: unsupported ALPN " + hd l);
	return (ref Tlsconf(certfile, keyfile, al, nil, nil, 0), nil);
}

tlsinit(): string
{
	if(tlsmod != nil)
		return nil;
	if(sys == nil)
		sys = load Sys Sys->PATH;
	if(sys == nil)
		return "tls: no Sys";
	tlsmod = load TLS TLS->PATH;
	if(tlsmod == nil)
		return "tls: " + sys->sprint("%r");
	return tlsmod->init();
}

tlsload(certfile, keyfile, alpn: string): (ref Tlsconf, string)
{
	(conf, e) := tlsconf(certfile, keyfile, alpn);
	if(e != nil)
		return (nil, e);
	if(sys == nil)
		sys = load Sys Sys->PATH;
	if((e = tlsinit()) != nil)
		return (nil, e);
	(certpem, ce) := readpem(certfile);
	if(ce != nil)
		return (nil, "tls: certificate: " + ce);
	certs := tlsmod->pemblocks(string certpem, "CERTIFICATE");
	if(certs == nil)
		return (nil, "tls: certificate: no CERTIFICATE block");
	(keypem, ke) := readpem(keyfile);
	if(ke != nil)
		return (nil, "tls: key: " + ke);
	blocks := tlsmod->pemblocks(string keypem, "PRIVATE KEY");
	if(blocks == nil)
		blocks = tlsmod->pemblocks(string keypem, "EC PRIVATE KEY");
	if(blocks == nil)
		return (nil, "tls: key: no private key block");
	(key, kerr) := tlsmod->p256key(hd blocks);
	if(kerr != nil)
		return (nil, "tls: key: " + kerr);
	sc := ref ServerConfig(certs, key, conf.alpn, 0, nil, nil, nil, 0, nil);
	if((se := tlsmod->checkserver(sc)) != nil)
		return (nil, "tls: " + se);
	conf.certs = certs;
	conf.key = key;
	return (conf, nil);
}

Maxpem: con 1024*1024;

readpem(path: string): (array of byte, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("%r"));
	(ok, d) := sys->fstat(fd);
	if(ok < 0){
		fd = nil;
		return (nil, sys->sprint("%r"));
	}
	n := int d.length;
	if(n > Maxpem){
		fd = nil;
		return (nil, "file too large");
	}
	a := array[n] of byte;
	got := 0;
	while(got < n){
		m := sys->read(fd, a[got:], n-got);
		if(m <= 0){
			fd = nil;
			return (nil, "short read");
		}
		got += m;
	}
	fd = nil;
	return (a, nil);
}

appendbytes(a, b: array of byte): array of byte
{
	n := array[len a + len b] of byte;
	n[0:] = a;
	n[len a:] = b;
	return n;
}

Io: adt {
	rfd, wfd:	ref Sys->FD;
	conn:		ref TLS->Conn;	# nil: the fds above
	pid:		int;		# process group to end on idle; 0: none
	remote:	string;		# peer address for the front end
};

ioread(io: ref Io, buf: array of byte, n: int): int
{
	if(io.conn != nil)
		return io.conn.read(buf, n);
	return sys->read(io.rfd, buf, n);
}

iowrite(io: ref Io, buf: array of byte, n: int): int
{
	if(io.conn != nil)
		return io.conn.write(buf, n);
	return sys->write(io.wfd, buf, n);
}

writeall(io: ref Io, b: array of byte): int
{
	n := 0;
	while(n < len b){
		m := iowrite(io, b[n:], len b - n);
		if(m <= 0)
			return -1;
		n += m;
	}
	return n;
}

nowsec(): int
{
	if(daytime == nil)
		daytime = load Daytime Daytime->PATH;
	if(daytime == nil)
		return 0;
	return daytime->now();
}

serveconn(rfd, wfd: ref Sys->FD,
	  serve: ref fn(r: ref Request): ref Response,
	  l: ref Limits): string
{
	return serveconnremote(rfd, wfd, serve, l, "");
}

serveconnremote(rfd, wfd: ref Sys->FD,
	  serve: ref fn(r: ref Request): ref Response,
	  l: ref Limits, remote: string): string
{
	return serveio(ref Io(rfd, wfd, nil, 0, remote), serve, l);
}

sendstatus(io: ref Io, status: int, msg: string)
{
	r := ref Response(status, "", nil, array of byte msg);
	writeall(io, renderat(r, 0, nowsec()));
}

serveio(io: ref Io,
	serve: ref fn(r: ref Request): ref Response,
	l: ref Limits): string
{
	if(sys == nil)
		sys = load Sys Sys->PATH;
	maxreq := 100;
	if(l != nil && l.requests > 0)
		maxreq = l.requests;
	idle := Idlems;
	if(l != nil && l.idle > 0)
		idle = l.idle;
	buf: array of byte;
	used := 0;
	sent100 := 0;
	sess := ref Session(nil);
	for(;;){
		if(sent100 == 0){
			if(prescan(buf) == 413){
				sendstatus(io, 413, "Payload Too Large\n");
				return "request too large";
			}
			if(expecttype(buf) == 2){
				sendstatus(io, 417, "Expectation Failed\n");
				return "expectation failed";
			}
		}
		(req, consumed, err) := parse(buf, l);
		if(err != nil){
			if(strstr(err, "incomplete") == 0){
				if(sent100 == 0 && expecttype(buf) == 1){
					writeall(io,
						array of byte "HTTP/1.1 100 Continue\r\n\r\n");
					sent100 = 1;
				}
				tmp := array[8192] of byte;
				n := 0;
				if(io.pid > 0 && idle > 0){
					g := ref Gate(0);
					spawn idletimer(io.pid, idle, g);
					n = ioread(io, tmp, len tmp);
					g.done = 1;
				}else
					n = ioread(io, tmp, len tmp);
				if(n < 0)
					return sys->sprint("%r");
				if(n == 0){
					if(len buf == 0)
						return nil;
					return "incomplete request";
				}
				buf = appendbytes(buf, tmp[0:n]);
				continue;
			}
			if(strstr(err, "too large") >= 0){
				sendstatus(io, 413, "Payload Too Large\n");
				return err;
			}
			r := ref Response(400, "", nil, array of byte "bad request\n");
			writeall(io, renderat(r, 0, nowsec()));
			return err;
		}
		req.session = sess;
		req.remote = io.remote;
		resp := serve(req);
		if(resp == nil)
			resp = ref Response(500, "", nil, array of byte "server error\n");
		ka := keepalive(req.version, hdrval(req, "Connection"), used+1, maxreq);
		if(writeall(io, renderat(resp, ka, nowsec())) < 0)
			return sys->sprint("%r");
		used++;
		sent100 = 0;
		if(consumed >= len buf)
			buf = nil;
		else
			buf = buf[consumed:];
		if(!ka)
			return nil;
	}
}

capnew(l: ref Limits): ref Conncap
{
	total := 64;
	ps := 8;
	if(l != nil){
		if(l.total > 0)
			total = l.total;
		if(l.persource > 0)
			ps = l.persource;
	}
	return ref Conncap(total, ps, 0, nil);
}

Conncap.allow(c: self ref Conncap, ip: string): int
{
	if(c.active >= c.total)
		return 0;
	n := 0;
	for(l := c.srcs; l != nil; l = tl l)
		if((hd l).t0 == ip)
			n = (hd l).t1;
	if(n >= c.persource)
		return 0;
	ns: list of (string, int);
	for(l = c.srcs; l != nil; l = tl l)
		if((hd l).t0 != ip)
			ns = hd l :: ns;
	c.srcs = (ip, n+1) :: ns;
	c.active++;
	return 1;
}

Conncap.release(c: self ref Conncap, ip: string)
{
	n := 0;
	for(l := c.srcs; l != nil; l = tl l)
		if((hd l).t0 == ip)
			n = (hd l).t1;
	if(n <= 0)
		return;
	c.active--;
	if(c.active < 0)
		c.active = 0;
	ns: list of (string, int);
	for(l = c.srcs; l != nil; l = tl l)
		if((hd l).t0 != ip)
			ns = hd l :: ns;
	if(n > 1)
		ns = (ip, n-1) :: ns;
	c.srcs = ns;
}

# The peer address, without the port.
remoteof(dir: string): string
{
	fd := sys->open(dir + "/remote", Sys->OREAD);
	if(fd == nil)
		return "unknown";
	buf := array[128] of byte;
	n := sys->read(fd, buf, len buf);
	fd = nil;
	if(n <= 0)
		return "unknown";
	s := string buf[0:n];
	i := strstr(s, "!");
	if(i >= 0)
		s = s[0:i];
	return s;
}

refuse(nc: Sys->Connection)
{
	fd := sys->open(nc.dir + "/data", Sys->ORDWR);
	if(fd == nil)
		return;
	r := ref Response(503, "", nil, array of byte "Service Unavailable\n");
	writeall(ref Io(fd, fd, nil, 0, ""), renderat(r, 0, nowsec()));
}

serve(addr: string,
      servefn: ref fn(r: ref Request): ref Response,
      l: ref Limits): string
{
	if(sys == nil)
		sys = load Sys Sys->PATH;
	(ok, ac) := sys->announce(addr);
	if(ok < 0)
		return sys->sprint("%r");
	return acceptplain(ac, servefn, l);
}

acceptplain(ac: Sys->Connection,
	    servefn: ref fn(r: ref Request): ref Response,
	    l: ref Limits): string
{
	spawn acceptloop(ac, servefn, l);
	return nil;
}

acceptloop(ac: Sys->Connection,
	   servefn: ref fn(r: ref Request): ref Response,
	   l: ref Limits)
{
	cap := capnew(l);
	for(;;){
		(ok, nc) := sys->listen(ac);
		if(ok < 0)
			return;
		ip := remoteof(nc.dir);
		if(!cap.allow(ip)){
			refuse(nc);
			continue;
		}
		fd := sys->open(nc.dir + "/data", Sys->ORDWR);
		if(fd != nil)
			spawn servewrap(fd, fd, servefn, l, cap, ip);
		else
			cap.release(ip);
	}
}

servewrap(rfd, wfd: ref Sys->FD,
	  servefn: ref fn(r: ref Request): ref Response,
	  l: ref Limits, cap: ref Conncap, ip: string)
{
	serveconnremote(rfd, wfd, servefn, l, ip);
	cap.release(ip);
}

#
# TLS listener: the accepted fd is wrapped by Tls->server before any
# HTTP byte is read.  Each connection is its own process group so the
# handshake watchdog can end exactly that connection.
#

Handshakesecs: con 10;
Idlems: con 30*1000;

Gate: adt {
	done:	int;
};

servetls(addr: string, conf: ref Tlsconf,
	 servefn: ref fn(r: ref Request): ref Response,
	 l: ref Limits): string
{
	if(sys == nil)
		sys = load Sys Sys->PATH;
	if((e := tlsinit()) != nil)
		return e;
	if(conf == nil || conf.certs == nil || len conf.key != 32)
		return "tls: server configuration is not loaded";
	(ok, ac) := sys->announce(addr);
	if(ok < 0)
		return sys->sprint("%r");
	return accepttls(ac, conf, servefn, l);
}

accepttls(ac: Sys->Connection, conf: ref Tlsconf,
	  servefn: ref fn(r: ref Request): ref Response,
	  l: ref Limits): string
{
	return accepttlsconf(ac, ref Conf(conf), servefn, l);
}

accepttlsconf(ac: Sys->Connection, c: ref Conf,
	      servefn: ref fn(r: ref Request): ref Response,
	      l: ref Limits): string
{
	if(sys == nil)
		sys = load Sys Sys->PATH;
	if((e := tlsinit()) != nil)
		return e;
	if(c == nil || c.conf == nil || c.conf.certs == nil ||
	   len c.conf.key != 32)
		return "tls: server configuration is not loaded";
	spawn tlsaccept(ac, c, servefn, l);
	return nil;
}

tlsupdate(c: ref Conf, conf: ref Tlsconf)
{
	if(c != nil)
		c.conf = conf;
}

tlsaccept(ac: Sys->Connection, c: ref Conf,
	  servefn: ref fn(r: ref Request): ref Response,
	  l: ref Limits)
{
	cap := capnew(l);
	for(;;){
		(ok, nc) := sys->listen(ac);
		if(ok < 0)
			return;
		ip := remoteof(nc.dir);
		if(!cap.allow(ip)){
			fd := sys->open(nc.dir + "/data", Sys->ORDWR);
			fd = nil;
			continue;
		}
		fd := sys->open(nc.dir + "/data", Sys->ORDWR);
		cf := c.conf;
		if(fd != nil && cf != nil)
			spawn tlshandle(fd, cf, servefn, l, cap, ip);
		else
			cap.release(ip);
	}
}

tlshandle(fd: ref Sys->FD, conf: ref Tlsconf,
	  servefn: ref fn(r: ref Request): ref Response,
	  l: ref Limits, cap: ref Conncap, ip: string)
{
	secs := conf.handshake;
	if(secs <= 0)
		secs = Handshakesecs;
	sc := ref ServerConfig(conf.certs, conf.key, conf.alpn,
		0, nil, nil, nil, 0, nil);
	pid := sys->pctl(Sys->NEWPGRP, nil);
	if(pid < 0){
		# no group to end: the handshake still has maxhello, not time
		(conn, nil) := tlsmod->server(fd, sc);
		if(conn != nil)
			tlsserve(conn, 0, servefn, l, ip);
		cap.release(ip);
		return;
	}
	res := chan[1] of (ref TLS->Conn, string);
	spawn tlshello(fd, sc, res);
	g := ref Gate(0);
	tm := chan[1] of int;
	spawn tlssleep(tm, secs, g);
	alt {
	(conn, nil) := <-res =>
		g.done = 1;
		if(conn != nil)
			tlsserve(conn, pid, servefn, l, ip);
	<-tm =>
		killgrp(pid);
	}
	cap.release(ip);
}

tlshello(fd: ref Sys->FD, sc: ref ServerConfig,
	 res: chan of (ref TLS->Conn, string))
{
	(conn, e) := tlsmod->server(fd, sc);
	res <-= (conn, e);
}

tlssleep(tm: chan of int, secs: int, g: ref Gate)
{
	for(i := 0; i < secs * 10; i++){
		sys->sleep(100);
		if(g.done)
			return;
	}
	tm <-= 1;
}

# End a TLS connection's process group when a read waits longer than
# Limits.idle; the read's own completion sets the gate first.
idletimer(pid, ms: int, g: ref Gate)
{
	n := (ms + 99) / 100;
	for(i := 0; i < n; i++){
		sys->sleep(100);
		if(g.done)
			return;
	}
	killgrp(pid);
}

tlsserve(conn: ref TLS->Conn, pid: int,
	 servefn: ref fn(r: ref Request): ref Response,
	 l: ref Limits, remote: string)
{
	if(conn.alpn != nil && conn.alpn != "http/1.1"){
		conn.close();
		return;
	}
	serveio(ref Io(nil, nil, conn, pid, remote), servefn, l);
	conn.close();
}

killgrp(pid: int)
{
	fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
	if(fd == nil)
		fd = sys->open("#p/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "killgrp");
}
