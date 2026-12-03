Leads: module
{
	PATH: con "/dis/lib/leads.dis";

	Config: adt {
		root, collection:	string;
		recipient, from:	string;
		smtp, smtpuser, passfile, smtpmode:	string;
		interval, maxbody, ratewindow, ratemax:	int;
	};

	config:	fn(path: string): (ref Config, string);
	nowms:	fn(): big;
	nowstamp:	fn(): string;
	validate:	fn(c: ref Config, name, email, message, honey, ts: string): string;
	ratecheck:	fn(c: ref Config, source: string): int;
	create:	fn(st: ref Caldev->Store, c: ref Config,
		   name, email, message, source: string): (string, string);

	# Watcher: send every due NEEDS-ACTION lead; returns
	# (sent, failed, error).
	runonce:	fn(st: ref Caldev->Store, c: ref Config): (int, int, string);
};
