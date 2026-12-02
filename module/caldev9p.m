Caldev9p: module
{
	PATH: con "/dis/lib/caldev9p.dis";

	Mount: adt {
		addr, keyspec, alg: string;
		auth:	int;		# 0: no Auth, loopback tests
	};
	mount:	fn(m: ref Mount, mntpt: string): string;
	unmount: fn(mntpt: string): string;
};
