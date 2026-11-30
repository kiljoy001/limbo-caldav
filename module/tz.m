Tz: module
{
	PATH: con "/dis/lib/tz.dis";

	Transition: adt {
		at:	big;
		off:	int;
		isdst:	int;
		abbr:	string;
	};

	Civil: adt {
		y, mo, d, h, mi, s, wday, yday:	int;
		off:	int;
		abbr:	string;
	};

	Zone: adt {
		name:	string;
		trans:	array of ref Transition;
		tail:	string;

		local2utc: fn(z: self ref Zone, y, mo, d, h, mi, s: int,
			      fold: int): (big, string);
		utc2local: fn(z: self ref Zone, t: big): (ref Civil, string);
		offset:    fn(z: self ref Zone, t: big): int;
	};

	zone:	fn(name: string): (ref Zone, string);
	utc:	fn(): ref Zone;
	version: fn(): string;
	setpath: fn(path: string): string;
};
