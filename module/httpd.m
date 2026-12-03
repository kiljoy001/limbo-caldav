Httpd: module
{
	PATH: con "/dis/lib/httpd.dis";

	Header: adt { name, value: string; };
	Session: adt {
		user:	string;		# authenticated name, set by the front end
	};
	Request: adt {
		method, target, version:	string;
		headers:	list of ref Header;
		body:		array of byte;
		remote:		string;
		session:	ref Session;	# one per connection
	};
	Response: adt {
		status:	int;
		reason:	string;
		headers:	list of ref Header;
		body:		array of byte;
	};
	Limits: adt {
		line:	int;		# request line, default 8192
		headers:	int;		# bytes, default 16384
		nheaders:	int;		# default 64
		body:	int;		# default 16 MiB
		requests:	int;		# per connection, default 100
		idle:	int;		# ms, default 30000
		persource:	int;		# pre-auth connections per source, default 8
		total:	int;		# pre-auth connections in total, default 64
	};
	Conncap: adt {
		total, persource, active:	int;
		srcs:	list of (string, int);

		allow:	fn(c: self ref Conncap, ip: string): int;
		release:	fn(c: self ref Conncap, ip: string);
	};
	Tlsconf: adt {
		certfile, keyfile:	string;
		alpn:		list of string;	# only http/1.1 is served
		certs:		list of array of byte;	# DER chain, leaf first
		key:		array of byte;		# the leaf's P-256 scalar
		handshake:	int;			# seconds, 0 is 10
	};
	Conf: adt {
		conf:	ref Tlsconf;	# what the next connection uses
	};

	parse:	fn(data: array of byte, l: ref Limits): (ref Request, int, string);
	render:	fn(r: ref Response): array of byte;
	renderat:	fn(r: ref Response, keepalive: int, sec: int): array of byte;
	date:	fn(sec: int): string;
	bodycap:	fn(method: string): int;
	checklength:	fn(method: string, n: int): int;
	keepalive:	fn(version, connection: string, used, max: int): int;
	alpnparse:	fn(s: string): (list of string, string);
	alpnselect:	fn(client, server: list of string): string;
	tlsconf:	fn(certfile, keyfile, alpn: string): (ref Tlsconf, string);
	tlsload:	fn(certfile, keyfile, alpn: string): (ref Tlsconf, string);
	serveconn:	fn(rfd, wfd: ref Sys->FD,
			   serve: ref fn(r: ref Request): ref Response,
			   l: ref Limits): string;
	capnew:	fn(l: ref Limits): ref Conncap;
	serve:	fn(addr: string, serve: ref fn(r: ref Request): ref Response,
		   l: ref Limits): string;
	acceptplain:	fn(ac: Sys->Connection,
			   serve: ref fn(r: ref Request): ref Response,
			   l: ref Limits): string;
	servetls: fn(addr: string, conf: ref Tlsconf,
		     serve: ref fn(r: ref Request): ref Response,
		     l: ref Limits): string;
	accepttls: fn(ac: Sys->Connection, conf: ref Tlsconf,
		      serve: ref fn(r: ref Request): ref Response,
		      l: ref Limits): string;
	accepttlsconf: fn(ac: Sys->Connection, c: ref Conf,
			  serve: ref fn(r: ref Request): ref Response,
			  l: ref Limits): string;
	# replace what new connections use; open ones keep their keys
	tlsupdate: fn(c: ref Conf, conf: ref Tlsconf);
};
