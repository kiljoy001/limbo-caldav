include "tz.m";

Icalendar: module
{
	PATH: con "/dis/lib/icalendar.dis";

	Param: adt {
		name:	string;
		value:	string;
	};

	Prop: adt {
		name:	string;
		params:	list of ref Param;
		value:	string;
		raw:	string;
		line:	int;

		text:	fn(p: self ref Prop): string;
		param:	fn(p: self ref Prop, name: string): string;
	};

	Comp: adt {
		name:	string;
		props:	list of ref Prop;
		kids:	list of ref Comp;

		get:	fn(c: self ref Comp, name: string): ref Prop;
		all:	fn(c: self ref Comp, name: string): list of ref Prop;
	};

	Cal: adt {
		root:	ref Comp;
	};

	DkDate, DkLocal, DkUtc, DkFloating: con iota;
	Stamp: adt {
		kind:	int;
		sec:	big;
		y, mo, d, h, mi, s: int;
		tzid:	string;
		unknown:	int;	# TZID not in VTIMEZONE or tzdata
	};

	Rrule: adt {
		freq:	int;
		interval:	int;
		count:	int;
		until:	ref Stamp;
		wkst:	int;
		bysec, bymin, byhour:	array of int;
		byday:	array of (int, int);
		bymday, byyday, byweekno, bymonth, bysetpos: array of int;
	};

	Instance: adt {
		uid:	string;
		recur:	string;
		start:	big;
		end:	big;
		allday:	int;
		summary:	string;
		location:	string;
		status:	string;
		tzid:	string;
	};

	parse:		fn(data: array of byte): (ref Cal, string);
	parsefile:	fn(path: string): (ref Cal, string);
	serialize:	fn(c: ref Cal): array of byte;
	parse_rrule:	fn(s: string): (ref Rrule, string);
	parse_stamp:	fn(p: ref Prop, zone: ref Tz->Zone): (ref Stamp, string);
	expand:		fn(cal: ref Cal, zone: ref Tz->Zone,
			   from, t1: big, limit: int): (array of ref Instance, string);
};
