Styxauth: module
{
	PATH: con "/dis/lib/styxauth.dis";

	# serve one accepted connection; user is the authenticated id, or
	# nil under auth=0.  It owns fd until it returns.
	listen:	fn(addr: string,
		   serve: ref fn(fd: ref Sys->FD, user: string): string): string;
	init:	fn(keyfile: string, algs: list of string, auth: int): string;
};
