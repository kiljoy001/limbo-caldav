Authhttp: module
{
	PATH: con "/dis/lib/authhttp.dis";

	Result: adt { user, err: string; };

	init:	fn(authsrvaddr: string): string;
	# header is the Authorization value
	authorize: fn(header: string): Result;
	# the two fields after Basic decoding, for callers that decode early
	check:	fn(user, pass: string): Result;
	# the Basic challenge
	challenge: fn(): (string, string);

	# a clock for tests; nil restores the system clock
	setclock: fn(now: ref fn(): int);
};
