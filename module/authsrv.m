Authsrv: module
{
	PATH: con "/dis/lib/authsrv.dis";

	Ok, Deny, Throttled: con iota;
	Reply: adt { status: int; version: big; why: string; };

	init:	fn(addr: string): string;
	# verify user and password against keyfs; version identifies the
	# account secret, so a password change changes it
	userpasswd: fn(user: string, password: array of byte): Reply;
	# the account version alone, without checking a password
	version: fn(user: string): Reply;

	# service side: post userpasswd at addr, serving the keyfs tree
	# keydb.  Runs as the keyfs owner; returns nil or why.
	post:	fn(addr, keydb: string): string;
};
