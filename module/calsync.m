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

	# A federation link for one local collection and one remote
	# collection.  State lives under <store>/federation/<name>/.
	Sync: adt {
		store:	ref Caldev->Store;
		client:	ref Caldav->Client;
		name:	string;
		coll:	string;
		token:	string;
		cursor:	big;
		base:	list of (string, string);	# uid, remote ETag
	};

	open:	fn(st: ref Caldev->Store, cl: ref Caldav->Client,
		   name, coll: string): (ref Sync, string);
	run:	fn(s: ref Sync): (ref Result, string);
};
