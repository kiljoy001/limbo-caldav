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
	};

	open:	fn(root, base: string): (ref Server, string);
	hdr:	fn(r: ref Response, name: string): string;
};
