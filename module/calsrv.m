include "httpd.m";
include "leads.m";

Calsrv: module
{
	PATH: con "/dis/lib/calsrv.dis";

	Header: adt { name, value: string; };
	Response: adt {
		status:	int;
		headers:	list of ref Header;
		body:	array of byte;
	};

	Server: adt {
		store:	ref Caldev->Store;
		base:	string;

		# The write/sync path, exposed for tests and for an HTTP front end.
		get:	fn(s: self ref Server, user, path: string): ref Response;
		put:	fn(s: self ref Server, user, path: string, body: array of byte,
			   ifmatch, ifnonematch: string): ref Response;
		delete:	fn(s: self ref Server, user, path, ifmatch: string): ref Response;
		options:	fn(s: self ref Server, user: string): ref Response;
		propfind:	fn(s: self ref Server, user, path: string,
				   depth: int, body: array of byte): ref Response;
		homepropfind:	fn(s: self ref Server, user: string, depth: int,
				   body: array of byte, acl: ref Acl): ref Response;
		mkcalendar:	fn(s: self ref Server, user, path: string,
				   body: array of byte): ref Response;
		proppatch:	fn(s: self ref Server, user, path: string,
				   body: array of byte): ref Response;
		report:	fn(s: self ref Server, user, path: string,
			   body: array of byte): ref Response;
	};

	open:	fn(root, base: string): (ref Server, string);
	hdr:	fn(r: ref Response, name: string): string;

	# Pure authentication/ACL binding for an HTTP front end.
	Acl: adt {
		present:	int;
		entries:	list of (string, string, string);	# user, collection, r|rw
	};

	basicuser:	fn(hdr: string): (string, string, int);
	loadacl:	fn(root: string): (ref Acl, string);
	bind:	fn(a: ref Acl, user, path, method: string): int;

	# HTTP front end: Basic decode, ACL bind, then the calsrv method.
	Front: adt {
		srv:	ref Server;
		acl:	ref Acl;
		verify:	ref fn(user, pass: string): int;
		leads:	ref Leads->Config;

		serve:	fn(f: self ref Front, r: ref Httpd->Request): ref Httpd->Response;
	};
	front:	fn(srv: ref Server, acl: ref Acl,
		   verify: ref fn(user, pass: string): int): ref Front;
	frontauth:	fn(srv: ref Server, acl: ref Acl,
			   authsrvaddr: string): ref Front;
	setleads:	fn(f: ref Front, c: ref Leads->Config);

	# Start a TLS listener: store, ACL, authsrv and PEM loading, then
	# Httpd.servetls.  Returns the error and the announced address.
	servetls:	fn(addr, root, base, authsrvaddr,
			   certfile, keyfile, alpn: string, handshake: int):
				(string, string);
	# A listener's startup values, from a config file or flags.
	Config: adt {
		addr, root, base, authsrv:	string;
		certfile, keyfile, alpn:	string;
		handshake:	int;
		leads:	string;	# path to leads.config, or empty
	};
	config:	fn(path: string): (ref Config, string);
	servetlsconfig:	fn(c: ref Config): (string, string);
	# hang up the listeners started by servetls
	stoptls:	fn();
};
