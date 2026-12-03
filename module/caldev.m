Caldev: module
{
	PATH: con "/dis/lib/caldev.dis";

	KEvent, KTask: con iota;

	Meta: adt {
		displayname, description, color, order, timezone: string;
		comps:	list of string;
	};
	Entry: adt {
		collection, uid, etag: string;
		seq, mtime:	big;
		size:	int;
	};
	Change: adt {
		collection, uid, etag: string;
		seq, mtime:	big;
		deleted:	int;
	};
	State: adt {
		root:	string;
		lastseq:	big;
		base:	big;
		today:	string;
		shown:	array of string;	# display collections; nil: all
		live:	list of ref Entry;
	};
	Store: adt { root: string; st: ref State; };

	initstore:	fn(root: string): (ref Store, string);
	setday:	fn(s: ref Store, day: string): string;
	encuid:		fn(uid: string): string;
	decuid:		fn(name: string): string;
	validuid:	fn(uid: string): int;
	setdisplay:	fn(s: ref Store, names: array of string): string;
	display:	fn(s: ref Store): array of string;
	collections:	fn(s: ref Store): array of string;
	reload:	fn(s: ref Store): string;
	head:		fn(s: ref Store): big;
	collhead:	fn(s: ref Store, coll: string): big;
	lookup:	fn(s: ref Store, coll, uid: string): (ref Entry, string);
	ls:		fn(s: ref Store, coll: string): (array of ref Entry, string);
	changes:	fn(s: ref Store, coll: string, seq: big): (array of ref Change, string);
	read:		fn(s: ref Store, coll, uid: string): (array of byte, string);
	write:		fn(s: ref Store, coll, uid: string, data: array of byte): (ref Entry, string);
	remove:		fn(s: ref Store, coll, uid: string): (big, string);
	meta:		fn(s: ref Store, coll: string): (ref Meta, string);
	setmeta:	fn(s: ref Store, coll: string, m: ref Meta): string;
	delmeta:	fn(s: ref Store, coll: string): string;
	compact:	fn(s: ref Store): string;
	gc:		fn(s: ref Store, grace: big): string;

	index:	fn(s: ref Store): array of byte;
	day:	fn(s: ref Store, date: string): array of byte;
	status:	fn(s: ref Store): string;
	dayjson:fn(s: ref Store, date: string): array of byte;
	range:	fn(s: ref Store, from, t1: string): array of byte;
	taskindex: fn(s: ref Store): array of byte;
	taskday: fn(s: ref Store, date: string): array of byte;
	taskuids: fn(s: ref Store): array of string;
};
