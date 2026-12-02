Calsync: module
{
	PATH: con "/dis/lib/calsync.dis";

	# One run's counts.  pulled and removed are remote changes applied
	# locally; pushed and deleted are local changes applied remotely.
	Result: adt {
		pulled:		int;	# remote puts written locally
		pushed:		int;	# local puts sent
		deleted:	int;	# local deletes sent
		removed:	int;	# remote deletes applied locally
		conflicts:	int;	# a loser saved under federation/conflict
		token:		string;	# remote sync token after the run
	};

	# The five remote operations the engine uses, over HTTP/CalDAV or a
	# mounted caldev tree.  kind: 0 HTTP, 1 9P, 2 test stub.  No engine
	# logic here.
	Remote: adt {
		kind:		int;
		client:	ref Caldav->Client;
		mnt:		string;
		hrefbase:	string;
		# kind 2 only
		changes:	array of ref Caldav->Change;
		items:	array of ref Caldav->Item;
		failput:	int;
		failmultiget:	int;
		raiseget:	int;
		raiseput:	int;
		raisesync:	int;
		puts:		int;
		sync:	fn(r: self ref Remote, token: string):
				(array of ref Caldav->Change, string, string);
		multiget: fn(r: self ref Remote, hrefs: array of string):
				(array of ref Caldav->Item, string);
		get:	fn(r: self ref Remote, href: string):
				(ref Caldav->Item, string);
		put:	fn(r: self ref Remote, href: string, data: array of byte,
			   ifmatch: string): (string, string);
		delete:	fn(r: self ref Remote, href, ifmatch: string): string;
	};

	# A federation link for one local collection and one remote
	# collection.  State lives under <store>/federation/<name>/.
	Sync: adt {
		store:	ref Caldev->Store;
		remote:	ref Remote;
		name:	string;
		coll:	string;
		token:	string;
		cursor:	big;
		base:	list of (string, string);	# uid, remote ETag
	};

	open:	fn(st: ref Caldev->Store, cl: ref Caldav->Client,
		   name, coll: string): (ref Sync, string);
	opennine: fn(st: ref Caldev->Store, mnt: string,
		   name, coll: string): (ref Sync, string);
	openremote: fn(st: ref Caldev->Store, rem: ref Remote,
		    name, coll: string): (ref Sync, string);
	run:	fn(s: ref Sync): (ref Result, string);
};
