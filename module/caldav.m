Caldav: module
{
	PATH: con "/dis/lib/caldav.dis";

	Collection: adt { name, url, key: string; };
	Cred: adt { user, pass: string; };
	Change: adt { href, etag: string; deleted: int; };
	Item: adt { href, etag: string; data: array of byte; };
	Info: adt { url, displayname, ctag, token: string; };

	Client: adt {
		col:	ref Collection;
		cred:	ref Cred;
		ms:	int;		# whole-exchange deadline, 0: none
		auth:	string;		# Authorization header value

		discover:	fn(c: self ref Client): (string, string);
		calendars:	fn(c: self ref Client): (array of ref Info, string);
		query:		fn(c: self ref Client, comp: string): (array of ref Change, string);
		queryrange:	fn(c: self ref Client, comp, start, end: string,
				   expand: int): (array of ref Item, string);
		multiget:	fn(c: self ref Client, hrefs: array of string): (array of ref Item, string);
		sync:		fn(c: self ref Client, token: string): (array of ref Change, string, string);
		get:		fn(c: self ref Client, href: string): (ref Item, string);
		put:		fn(c: self ref Client, href: string, data: array of byte,
				   ifmatch: string): (string, string);
		putexists:	fn(c: self ref Client, href: string,
				   data: array of byte): (string, string);
		delete:		fn(c: self ref Client, href, ifmatch: string): string;
	};
	open:	fn(col: ref Collection, cred: ref Cred, ms: int): (ref Client, string);
	Eok, Eoffline, Eauth, Econflict, Eparse, Eproto, Estorage: con iota;
	errclass: fn(err: string): int;
};
