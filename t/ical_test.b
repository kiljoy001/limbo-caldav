implement IcalTest;

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "icalendar.m";
	ical: Icalendar;
	Cal, Comp, Prop, Instance, Stamp, Param: import ical;
	DkLocal: import ical;

tz: Tz;

IcalTest: module {
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

stderr: ref Sys->FD;

kid(c: ref Comp, name: string): ref Comp
{
	for(k := c.kids; k != nil; k = tl k)
		if((hd k).name == name)
			return hd k;
	return nil;
}

count(inst: array of ref Instance): int
{
	return len inst;
}

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	testing = load Testing Testing->PATH;
	if(testing == nil){
		sys->fprint(stderr, "ical_test: cannot load %s: %r\n", Testing->PATH);
		raise "fail:load";
	}
	testing->init();
	ical = load Icalendar Icalendar->PATH;
	if(ical == nil){
		sys->fprint(stderr, "ical_test: cannot load %s: %r\n", Icalendar->PATH);
		raise "fail:load";
	}
	tz = load Tz Tz->PATH;
	if(tz == nil){
		sys->fprint(stderr, "ical_test: cannot load %s: %r\n", Tz->PATH);
		raise "fail:load";
	}
	tz->setpath("/lib/tzdata");

	t := testing->newT("icalendar");

	ics := "BEGIN:VCALENDAR\r\n"+
		"VERSION:2.0\r\n"+
		"PRODID:-//limbo-caldav//test//EN\r\n"+
		"BEGIN:VEVENT\r\n"+
		"UID:u1\r\n"+
		"DTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\n"+
		"DTEND:20260101T100000Z\r\n"+
		"SUMMARY:Hello\\, world\r\n"+
		"X-FOO;BAR=\"a:b\":v\r\n"+
		"END:VEVENT\r\n"+
		"END:VCALENDAR\r\n";

	cal: ref Cal;
	inst: array of ref Instance;
	err: string;
	(cal, err) = ical->parse(array of byte ics);
	t.assert(err == nil, "parse: "+err);
	if(cal == nil){
		finish(t);
		return;
	}
	ve := kid(cal.root, "VEVENT");
	t.assert(ve != nil, "VEVENT present");
	if(ve != nil){
		p := ve.get("SUMMARY");
		t.assert(p != nil, "SUMMARY present");
		if(p != nil)
			t.assertseq(p.text(), "Hello, world", "SUMMARY text");
		t.assert(ve.get("X-FOO") != nil, "unknown property kept");
	}
	out := string ical->serialize(cal);
	t.assert(strstr(out, "SUMMARY:Hello\\, world") >= 0, "serialized summary");
	t.assert(strstr(out, "X-FOO;BAR=\"a:b\":v") >= 0, "serialized unknown property");

	# Daily, COUNT=3.
	daily := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:d1\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"RRULE:FREQ=DAILY;COUNT=3\r\nSUMMARY:Daily\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte daily);
	t.assert(err == nil, "parse daily: "+err);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand daily: "+err);
		t.asserteq(len inst, 3, "daily count");
		if(len inst == 3){
			t.asserteq(int inst[0].start, 1767258000, "daily first");
			t.asserteq(int (inst[2].start-inst[0].start), 2*86400, "daily step");
		}
	}

	# Weekly MO,WE,FR, COUNT=6 from Monday 2026-01-05.
	weekly := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:w1\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260105T090000Z\r\nDTEND:20260105T100000Z\r\n"+
		"RRULE:FREQ=WEEKLY;BYDAY=MO,WE,FR;COUNT=6\r\nSUMMARY:Weekly\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte weekly);
	t.assert(err == nil, "parse weekly: "+err);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand weekly: "+err);
		t.asserteq(len inst, 6, "weekly count");
		if(len inst >= 2)
			t.asserteq(int (inst[1].end-inst[1].start), 3600, "weekly end 1h");
		if(len inst >= 3)
			t.asserteq(int (inst[2].end-inst[2].start), 3600, "weekly end 1h 2");
		if(len inst >= 2){
			(w2, e2) := ical->expand(cal, tz->utc(), inst[1].start + big 1800,
						 big 2000000000, 100);
			t.assert(e2 == nil, "window expand: "+e2);
			t.assert(len w2 >= 1 && w2[0].start == inst[1].start,
				 "window inside occurrence 2");
		}
	}

	# Monthly, last Friday, COUNT=3.
	monthly := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:m1\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260130T090000Z\r\nDTEND:20260130T100000Z\r\n"+
		"RRULE:FREQ=MONTHLY;BYDAY=-1FR;COUNT=3\r\nSUMMARY:Monthly\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte monthly);
	t.assert(err == nil, "parse monthly: "+err);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand monthly: "+err);
		t.asserteq(len inst, 3, "monthly count");
	}

	# EXDATE removes the second daily occurrence.
	ex := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:e1\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"RRULE:FREQ=DAILY;COUNT=3\r\n"+
		"EXDATE:20260102T090000Z\r\nSUMMARY:Ex\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte ex);
	t.assert(err == nil, "parse exdate: "+err);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand exdate: "+err);
		t.asserteq(len inst, 2, "exdate count");
		if(len inst == 2){
			t.asserteq(int inst[0].start, 1767258000, "exdate first");
			t.asserteq(int inst[1].start, 1767430800, "exdate skips second");
		}
	}

	# UNTIL is inclusive.
	until := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:u2\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"RRULE:FREQ=DAILY;UNTIL=20260103T090000Z\r\nSUMMARY:Until\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte until);
	t.assert(err == nil, "parse until: "+err);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand until: "+err);
		t.asserteq(len inst, 3, "until inclusive");
		if(len inst == 3){
			t.asserteq(int inst[0].start, 1767258000, "until first");
			t.asserteq(int inst[2].start, 1767430800, "until last inclusive");
		}
	}

	# BYSETPOS: first weekday of the month.
	setpos := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:s1\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"RRULE:FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=1;COUNT=3\r\n"+
		"SUMMARY:Setpos\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte setpos);
	t.assert(err == nil, "parse setpos: "+err);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand setpos: "+err);
		t.asserteq(len inst, 3, "setpos count");
	}

	# All-day event: DTEND is exclusive.
	allday := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:a1\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART;VALUE=DATE:20260101\r\nDTEND;VALUE=DATE:20260103\r\n"+
		"SUMMARY:Trip\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte allday);
	t.assert(err == nil, "parse allday: "+err);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand allday: "+err);
		t.asserteq(len inst, 1, "allday count");
		if(len inst == 1){
			t.asserteq(inst[0].allday, 1, "allday flag");
			t.asserteq(int inst[0].start, 1767225600, "allday start");
			t.asserteq(int inst[0].end, 1767398400, "allday end exclusive");
		}
	}

	# TZID recurrence crosses the spring-forward transition.
	tzid := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:t1\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART;TZID=America/New_York:20260307T090000\r\n"+
		"DTEND;TZID=America/New_York:20260307T100000\r\n"+
		"RRULE:FREQ=DAILY;COUNT=3\r\nSUMMARY:DST\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte tzid);
	t.assert(err == nil, "parse tzid: "+err);
	if(cal != nil){
		(z, zerr) := tz->zone("America/New_York");
		t.assert(zerr == nil, "zone: "+zerr);
		(inst, err) = ical->expand(cal, z, big 0, big 2000000000, 100);
		t.assert(err == nil, "expand tzid: "+err);
		t.asserteq(len inst, 3, "tzid count");
		if(len inst == 3)
			t.asserteq(int (inst[1].start-inst[0].start), 23*3600, "spring-forward step");
	}

	# Long line folds and parses back.
	long := "A very long summary that is deliberately longer than seventy-five octets so that it must be folded by the serializer";
	foldics := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:f1\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"SUMMARY:"+long+"\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte foldics);
	t.assert(err == nil, "parse fold: "+err);
	if(cal != nil){
		o := string ical->serialize(cal);
		(cal2, err2) := ical->parse(array of byte o);
		t.assert(err2 == nil, "reparse fold: "+err2);
		if(cal2 != nil){
			ve2 := kid(cal2.root, "VEVENT");
			if(ve2 != nil){
				sp2 := ve2.get("SUMMARY");
				if(sp2 != nil)
					t.assertseq(sp2.text(), long, "folded summary roundtrip");
			}
		}
	}

	# Exact instants for the rules above.
	(cal, err) = ical->parse(array of byte daily);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "daily exact: "+err);
		if(len inst == 3){
			t.asserteq(int inst[0].start, 1767258000, "daily exact 0");
			t.asserteq(int inst[1].start, 1767344400, "daily exact 1");
			t.asserteq(int inst[2].start, 1767430800, "daily exact 2");
		}
	}
	(cal, err) = ical->parse(array of byte weekly);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		if(len inst >= 3){
			t.asserteq(int inst[0].start, 1767603600, "weekly MO");
			t.asserteq(int inst[1].start, 1767776400, "weekly WE");
			t.asserteq(int inst[2].start, 1767949200, "weekly FR");
		}
	}
	(cal, err) = ical->parse(array of byte monthly);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		if(len inst == 3){
			t.asserteq(int inst[0].start, 1769763600, "monthly Jan");
			t.asserteq(int inst[1].start, 1772182800, "monthly Feb");
			t.asserteq(int inst[2].start, 1774602000, "monthly Mar");
		}
	}

	# RFC 5545 example: every other week, WKST=SU, TU/TH.
	rfc := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:rfc1\r\nDTSTAMP:19970901T000000Z\r\n"+
		"DTSTART:19970902T090000Z\r\nDTEND:19970902T100000Z\r\n"+
		"RRULE:FREQ=WEEKLY;INTERVAL=2;WKST=SU;BYDAY=TU,TH;COUNT=4\r\n"+
		"SUMMARY:TWICE PER WEEK\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte rfc);
	t.assert(err == nil, "parse rfc: "+err);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand rfc: "+err);
		t.asserteq(len inst, 4, "rfc count");
		if(len inst == 4){
			t.asserteq(int inst[0].start, 873190800, "rfc Sep2");
			t.asserteq(int inst[1].start, 873363600, "rfc Sep4");
			t.asserteq(int inst[2].start, 874400400, "rfc Sep16");
			t.asserteq(int inst[3].start, 874573200, "rfc Sep18");
		}
	}

	# RDATE adds an occurrence.
	rdate := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:rd1\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"RRULE:FREQ=DAILY;COUNT=2\r\n"+
		"RDATE:20260105T090000Z\r\nSUMMARY:RD\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte rdate);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand rdate: "+err);
		t.asserteq(len inst, 3, "rdate count");
		if(len inst == 3)
			t.asserteq(int inst[2].start, 1767603600, "rdate instant");
	}

	# RECURRENCE-ID overrides one instance.
	override := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:ov1\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"RRULE:FREQ=DAILY;COUNT=3\r\nSUMMARY:Base\r\n"+
		"END:VEVENT\r\n"+
		"BEGIN:VEVENT\r\n"+
		"UID:ov1\r\nRECURRENCE-ID:20260102T090000Z\r\n"+
		"DTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260102T100000Z\r\nDTEND:20260102T110000Z\r\n"+
		"SUMMARY:Moved\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte override);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand override: "+err);
		t.asserteq(len inst, 3, "override count");
		if(len inst == 3){
			t.asserteq(int inst[1].start, 1767348000, "override start");
			t.assertseq(inst[1].summary, "Moved", "override summary");
			t.assert(inst[1].recur != "", "override recur id");
		}
	}

	# UTF-8 folding and round-trip stability.
	utf := "Café — résumé — naïve — long enough to fold across the seventy-five octet line limit — end";
	utfics := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:u8\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"SUMMARY:"+utf+"\r\nX-KEEP:yes\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte utfics);
	t.assert(err == nil, "parse utf8: "+err);
	if(cal != nil){
		o1 := string ical->serialize(cal);
		(cal2, e2) := ical->parse(array of byte o1);
		t.assert(e2 == nil, "reparse utf8: "+e2);
		if(cal2 != nil){
			o2 := string ical->serialize(cal2);
			t.assertseq(o2, o1, "round-trip stable");
			ve2 := kid(cal2.root, "VEVENT");
			if(ve2 != nil){
				sp2 := ve2.get("SUMMARY");
				if(sp2 != nil)
					t.assertseq(sp2.text(), utf, "utf8 summary");
			}
		}
	}

	# Error cases.
	(cal, err) = ical->parse(array of byte "BEGIN:VCALENDAR\r\nSUMMARY\r\nEND:VCALENDAR\r\n");
	t.assert(cal == nil && err != nil, "malformed line refused");
	(rbad, rerr) := ical->parse_rrule("FREQ=NOPE");
	t.assert(rbad == nil && rerr != nil, "bad RRULE refused");
	(rbad, rerr) = ical->parse_rrule("COUNT=3");
	t.assert(rbad == nil && rerr != nil, "RRULE without FREQ refused");
	(rbad, rerr) = ical->parse_rrule("FREQ=DAILY;COUNT=3;UNTIL=20260102T090000Z");
	t.assert(rbad == nil && rerr != nil, "RRULE COUNT+UNTIL refused");
	(badstamp, berr) := ical->parse_stamp(ref Prop("DTSTART", nil, "2026", nil, 0), tz->utc());
	t.assert(badstamp == nil && berr != nil, "bad date refused");

	# RFC 5545 3.8.5.3: daily, interval, until, exact instants.
	rfc_daily := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:rd\r\nDTSTAMP:19970901T000000Z\r\n"+
		"DTSTART:19970902T090000Z\r\nDTEND:19970902T100000Z\r\n"+
		"RRULE:FREQ=DAILY;COUNT=10\r\nSUMMARY:Daily\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte rfc_daily);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.asserteq(len inst, 10, "rfc daily count");
		if(len inst == 10){
			t.asserteq(int inst[0].start, 873190800, "rfc daily first");
			t.asserteq(int inst[9].start, 873968400, "rfc daily last");
		}
	}
	interval := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:ri\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"RRULE:FREQ=DAILY;INTERVAL=2;COUNT=3\r\nSUMMARY:Every other\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte interval);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.asserteq(len inst, 3, "interval count");
		if(len inst == 3){
			t.asserteq(int inst[0].start, 1767258000, "interval 0");
			t.asserteq(int inst[1].start, 1767430800, "interval 1");
			t.asserteq(int inst[2].start, 1767603600, "interval 2");
			for(k := 0; k < 3; k++)
				t.asserteq(int (inst[k].end-inst[k].start), 3600, "interval end 1h");
		}
	}

	# BYSETPOS: last weekday of the month, exact.
	lastweekday := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:lw\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260130T090000Z\r\nDTEND:20260130T100000Z\r\n"+
		"RRULE:FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1;COUNT=3\r\n"+
		"SUMMARY:Last weekday\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte lastweekday);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.asserteq(len inst, 3, "lastweekday count");
		if(len inst == 3){
			t.asserteq(int inst[0].start, 1769763600, "lastweekday Jan");
			t.asserteq(int inst[1].start, 1772182800, "lastweekday Feb");
			t.asserteq(int inst[2].start, 1774947600, "lastweekday Mar");
		}
	}

	# BYWEEKNO=20, Monday, two years.
	weekno := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:wn\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260511T090000Z\r\nDTEND:20260511T100000Z\r\n"+
		"RRULE:FREQ=YEARLY;BYWEEKNO=20;BYDAY=MO;COUNT=2\r\nSUMMARY:Week 20\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte weekno);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.asserteq(len inst, 2, "byweekno count");
		if(len inst == 2){
			t.asserteq(int inst[0].start, 1778490000, "byweekno 2026");
			t.asserteq(int inst[1].start, 1810544400, "byweekno 2027");
		}
	}

	# BYYEARDAY=100, three years (leap year shifts the date).
	yearday := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:yd\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260410T090000Z\r\nDTEND:20260410T100000Z\r\n"+
		"RRULE:FREQ=YEARLY;BYYEARDAY=100;COUNT=3\r\nSUMMARY:Day 100\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte yearday);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.asserteq(len inst, 3, "byyearday count");
		if(len inst == 3){
			t.asserteq(int inst[0].start, 1775811600, "byyearday 2026");
			t.asserteq(int inst[1].start, 1807347600, "byyearday 2027");
			t.asserteq(int inst[2].start, 1838883600, "byyearday 2028");
		}
	}

	# RDATE with a PERIOD has its own end.
	rperiod := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:rp\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"RRULE:FREQ=DAILY;COUNT=1\r\n"+
		"RDATE;VALUE=PERIOD:20260105T090000Z/20260105T110000Z\r\n"+
		"SUMMARY:Period\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte rperiod);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.asserteq(len inst, 2, "rdate period count");
		if(len inst == 2){
			t.asserteq(int inst[1].start, 1767603600, "rdate period start");
			t.asserteq(int inst[1].end, 1767610800, "rdate period end");
		}
	}

	# EXDATE with TZID removes the DST day.
	extz := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:et\r\nDTSTAMP:20260301T000000Z\r\n"+
		"DTSTART;TZID=America/New_York:20260307T090000\r\n"+
		"DTEND;TZID=America/New_York:20260307T100000\r\n"+
		"RRULE:FREQ=DAILY;COUNT=3\r\n"+
		"EXDATE;TZID=America/New_York:20260308T090000\r\nSUMMARY:EX TZ\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte extz);
	(z, zerr) := tz->zone("America/New_York");
	if(cal != nil){
		(inst, err) = ical->expand(cal, z, big 0, big 2000000000, 100);
		t.asserteq(len inst, 2, "exdate tzid count");
		if(len inst == 2)
			t.asserteq(int inst[1].start, 1773061200, "exdate tzid next day");
	}

	# RRULE with TZID across fall-back (fold 0) and the spring gap.
	fall := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:fb\r\nDTSTAMP:20261001T000000Z\r\n"+
		"DTSTART;TZID=America/New_York:20261031T013000\r\n"+
		"DTEND;TZID=America/New_York:20261031T023000\r\n"+
		"RRULE:FREQ=DAILY;COUNT=3\r\nSUMMARY:Fall\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte fall);
	if(cal != nil){
		(inst, err) = ical->expand(cal, z, big 0, big 2000000000, 100);
		t.asserteq(len inst, 3, "fall count");
		if(len inst == 3){
			t.asserteq(int inst[0].start, 1793424600, "fall 0");
			t.asserteq(int inst[1].start, 1793511000, "fall fold0");
			t.asserteq(int inst[2].start, 1793601000, "fall next");
			for(k := 0; k < len inst; k++)
				t.asserteq(int (inst[k].end-inst[k].start), 3600, "fall end keeps the start's fold");
		}
	}
	gap := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:gp\r\nDTSTAMP:20260301T000000Z\r\n"+
		"DTSTART;TZID=America/New_York:20260307T023000\r\n"+
		"DTEND;TZID=America/New_York:20260307T033000\r\n"+
		"RRULE:FREQ=DAILY;COUNT=3\r\nSUMMARY:Gap\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte gap);
	if(cal != nil){
		(inst, err) = ical->expand(cal, z, big 0, big 2000000000, 100);
		t.asserteq(len inst, 3, "gap count");
		if(len inst == 3){
			t.asserteq(int inst[0].start, 1772868600, "gap 0");
			t.asserteq(int inst[1].start, 1772955000, "gap shifts forward");
			t.asserteq(int inst[2].start, 1773037800, "gap next");
		}
	}

	# Escaping of ; , \ and newline.
	esc := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:esc\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"SUMMARY:a\\;b\\,c\\\\d\\ne\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte esc);
	if(cal != nil){
		ve := kid(cal.root, "VEVENT");
		if(ve != nil){
			sp := ve.get("SUMMARY");
			if(sp != nil)
				t.assertseq(sp.text(), "a;b,c\\d\ne", "escaping");
		}
	}

	# A fold inside a multibyte character unfolds to the original.
	mb := "Café";
	split := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:mb\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"SUMMARY:"+mb[0:4]+"\r\n "+mb[4:]+"\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte split);
	if(cal != nil){
		ve := kid(cal.root, "VEVENT");
		if(ve != nil){
			sp := ve.get("SUMMARY");
			if(sp != nil)
				t.assertseq(sp.text(), mb, "unfold inside multibyte");
		}
	}

	# Round-trip corpus: VTIMEZONE, VALARM and unknown X- properties.
	corpus := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//x//EN\r\n"+
		"BEGIN:VTIMEZONE\r\nTZID:Custom\r\nBEGIN:STANDARD\r\n"+
		"DTSTART:19700101T000000\r\nTZOFFSETFROM:+0000\r\nTZOFFSETTO:+0000\r\n"+
		"TZNAME:UTC\r\nEND:STANDARD\r\nEND:VTIMEZONE\r\n"+
		"BEGIN:VEVENT\r\nUID:corpus\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"X-A;P=\"a:b;c\":v\r\n"+
		"BEGIN:VALARM\r\nACTION:DISPLAY\r\nTRIGGER:-PT15M\r\n"+
		"DESCRIPTION:Reminder\r\nEND:VALARM\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte corpus);
	t.assert(err == nil, "parse corpus: "+err);
	if(cal != nil){
		o1 := string ical->serialize(cal);
		(cal2, e2) := ical->parse(array of byte o1);
		t.assert(e2 == nil, "reparse corpus: "+e2);
		if(cal2 != nil){
			o2 := string ical->serialize(cal2);
			t.assertseq(o2, o1, "corpus byte stable");
		}
	}

	# DURATION alone sets the length; DTEND wins when both are present.
	dur := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:dur\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDURATION:PT1H30M\r\n"+
		"SUMMARY:Duration\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte dur);
	t.assert(err == nil, "parse duration: "+err);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 10);
		t.assert(err == nil, "expand duration: "+err);
		if(len inst == 1)
			t.asserteq(int (inst[0].end-inst[0].start), 5400, "duration length");
	}
	both := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:both\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"DURATION:PT2H\r\nSUMMARY:Both\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte both);
	t.assert(err == nil, "parse dtend+duration: "+err);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 10);
		t.assert(err == nil, "expand dtend+duration: "+err);
		if(len inst == 1)
			t.asserteq(int (inst[0].end-inst[0].start), 3600, "DTEND wins over DURATION");
	}

	# BOM and bare LF are accepted; serialization is canonical CRLF.
	bom := bomdata(array of byte ("BEGIN:VCALENDAR\nVERSION:2.0\nBEGIN:VEVENT\nUID:bom\n"+
		"DTSTAMP:20260101T000000Z\nDTSTART:20260101T090000Z\n"+
		"SUMMARY:BOM\nEND:VEVENT\nEND:VCALENDAR\n"));
	(cal, err) = ical->parse(bom);
	t.assert(err == nil, "parse BOM+bare LF: "+err);
	if(cal != nil){
		out := string ical->serialize(cal);
		t.assert(len out > 6 && out[0:6] == "BEGIN:", "BOM stripped in output");
		t.assert(strstr(out, "\r\n") >= 0, "serializer uses CRLF");
		t.assert(barelf(out) == 0, "serializer has no bare LF");
		(cal2, e2) := ical->parse(array of byte out);
		t.assert(e2 == nil, "reparse canonical: "+e2);
		if(cal2 != nil)
			t.assertseq(string ical->serialize(cal2), out, "canonical stable");
	}

	# Unknown TZID: keep the name, use UTC, mark and warn once.
	up := ref Prop("DTSTART", nil, "20260101T090000", "DTSTART;TZID=No/Such:20260101T090000", 0);
	up.params = ref Param("TZID", "No/Such") :: nil;
	st: ref Stamp;
	(st, err) = ical->parse_stamp(up, tz->utc());
	t.assert(err == nil, "unknown TZID accepted: "+err);
	if(st != nil){
		t.asserteq(int st.sec, 1767258000, "unknown TZID uses UTC");
		t.asserteq(st.kind, DkLocal, "unknown TZID stays local");
		t.asserteq(st.unknown, 1, "unknown TZID marked");
		t.assertseq(st.tzid, "No/Such", "unknown TZID kept");
	}
	kp := ref Prop("DTSTART", nil, "20260101T090000", "DTSTART;TZID=America/New_York:20260101T090000", 0);
	kp.params = ref Param("TZID", "America/New_York") :: nil;
	(st, err) = ical->parse_stamp(kp, tz->utc());
	t.assert(err == nil, "known TZID: "+err);
	if(st != nil)
		t.asserteq(st.unknown, 0, "known TZID not marked");

	# Error cases: unterminated, END mismatch, RRULE, limit.
	(cal, err) = ical->parse(array of byte "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\n");
	t.assert(cal == nil && err != nil, "unterminated refused");
	(cal, err) = ical->parse(array of byte "BEGIN:VCALENDAR\r\nEND:VEVENT\r\n");
	t.assert(cal == nil && err != nil, "END mismatch refused");
	(cal, err) = ical->parse(array of byte ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:lim\r\nDTSTART:20260101T090000Z\r\n"+
		"RRULE:FREQ=DAILY;COUNT=10\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"));
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 2);
		t.assert(err != nil && len inst == 2, "limit overflow returns error");
	}
	# Exact fit: two occurrences, limit two, no error.
	fit := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:fit\r\nDTSTART:20260101T090000Z\r\n"+
		"RRULE:FREQ=DAILY;COUNT=2\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte fit);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 2);
		t.assert(err == nil && len inst == 2, "limit exact fit");
	}

	# BYMONTHDAY=-1: last day of each month.
	bymd := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:bm\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260131T090000Z\r\nDTEND:20260131T100000Z\r\n"+
		"RRULE:FREQ=MONTHLY;BYMONTHDAY=-1;COUNT=3\r\nSUMMARY:Last day\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte bymd);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.asserteq(len inst, 3, "bymonthday count");
		if(len inst == 3){
			t.asserteq(int inst[0].start, 1769850000, "bymonthday Jan");
			t.asserteq(int inst[1].start, 1772269200, "bymonthday Feb");
			t.asserteq(int inst[2].start, 1774947600, "bymonthday Mar");
		}
	}

	# Multi-day all-day recurrence preserves its three-day length.
	multi := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:md\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART;VALUE=DATE:20260101\r\nDTEND;VALUE=DATE:20260104\r\n"+
		"RRULE:FREQ=WEEKLY;COUNT=2\r\nSUMMARY:Multi\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte multi);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.asserteq(len inst, 2, "multi allday count");
		if(len inst == 2){
			t.asserteq(int (inst[0].end-inst[0].start), 3*86400, "multi allday end 0");
			t.asserteq(int (inst[1].end-inst[1].start), 3*86400, "multi allday end 1");
			t.asserteq(int inst[1].start, 1767830400, "multi allday start 1");
			t.asserteq(int inst[1].end, 1768089600, "multi allday end 1");
		}
	}

	# BYHOUR expands within each day; BYSETPOS is applied to the
	# instances of the period, after the time expansion.
	bh := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:bh\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"RRULE:FREQ=DAILY;BYHOUR=9,17;COUNT=4\r\nSUMMARY:Hours\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte bh);
	t.assert(err == nil, "parse byhour: "+err);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand byhour: "+err);
		t.asserteq(len inst, 4, "byhour count");
		if(len inst == 4){
			t.asserteq(int inst[0].start, 1767258000, "byhour 09 day1");
			t.asserteq(int inst[1].start, 1767286800, "byhour 17 day1");
			t.asserteq(int inst[2].start, 1767344400, "byhour 09 day2");
			t.asserteq(int inst[3].start, 1767373200, "byhour 17 day2");
		}
	}

	bm := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:bm\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"RRULE:FREQ=DAILY;BYMINUTE=0,30;COUNT=3\r\nSUMMARY:Minutes\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte bm);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand byminute: "+err);
		t.asserteq(len inst, 3, "byminute count");
		if(len inst == 3){
			t.asserteq(int inst[0].start, 1767258000, "byminute 09:00");
			t.asserteq(int inst[1].start, 1767259800, "byminute 09:30");
			t.asserteq(int inst[2].start, 1767344400, "byminute next day");
		}
	}

	bs := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:bs\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"RRULE:FREQ=DAILY;BYSECOND=0,30;COUNT=2\r\nSUMMARY:Seconds\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte bs);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand bysecond: "+err);
		t.asserteq(len inst, 2, "bysecond count");
		if(len inst == 2){
			t.asserteq(int inst[0].start, 1767258000, "bysecond 00");
			t.asserteq(int inst[1].start, 1767258030, "bysecond 30");
		}
	}

	# BYSETPOS after BYHOUR: one instance per day.
	bsp := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:bsp\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"RRULE:FREQ=DAILY;BYHOUR=9,17;BYSETPOS=1;COUNT=2\r\nSUMMARY:First\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte bsp);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand setpos hours: "+err);
		t.asserteq(len inst, 2, "setpos hours count");
		if(len inst == 2){
			t.asserteq(int inst[0].start, 1767258000, "setpos hours day1");
			t.asserteq(int inst[1].start, 1767344400, "setpos hours day2");
		}
	}

	# BYSETPOS with BYMONTH: last weekday of January and March only.
	bm2 := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:bm2\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"RRULE:FREQ=MONTHLY;BYMONTH=1,3;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1;COUNT=2\r\n"+
		"SUMMARY:Last selected\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte bm2);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand setpos month: "+err);
		t.asserteq(len inst, 2, "setpos month count");
		if(len inst == 2){
			t.asserteq(int inst[0].start, 1769763600, "setpos Jan");
			t.asserteq(int inst[1].start, 1774947600, "setpos Mar");
		}
	}

	# BYSETPOS is applied before the DTSTART filter.
	bef := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:bef\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260106T090000Z\r\nDTEND:20260106T100000Z\r\n"+
		"RRULE:FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=1;COUNT=2\r\n"+
		"SUMMARY:After start\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte bef);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand setpos before start: "+err);
		t.asserteq(len inst, 2, "setpos before start count");
		if(len inst == 2){
			t.asserteq(int inst[0].start, 1770022800, "setpos Feb");
			t.asserteq(int inst[1].start, 1772442000, "setpos Mar");
		}
	}

	# A RECURRENCE-ID override carries DTEND, LOCATION and STATUS too.
	ov2 := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:ov2\r\nDTSTAMP:20260101T000000Z\r\nUID:ov2\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"RRULE:FREQ=DAILY;COUNT=3\r\nSUMMARY:Base\r\nEND:VEVENT\r\n"+
		"BEGIN:VEVENT\r\nUID:ov2\r\nDTSTAMP:20260101T000000Z\r\n"+
		"RECURRENCE-ID:20260102T090000Z\r\n"+
		"DTSTART:20260102T140000Z\r\nDTEND:20260102T153000Z\r\n"+
		"SUMMARY:Moved\r\nLOCATION:Room 2\r\nSTATUS:CONFIRMED\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte ov2);
	t.assert(err == nil, "parse override fields: "+err);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand override fields: "+err);
		t.asserteq(len inst, 3, "override fields count");
		if(len inst == 3){
			t.asserteq(int inst[1].start, 1767362400, "override start field");
			t.asserteq(int inst[1].end, 1767367800, "override end field");
			t.assertseq(inst[1].summary, "Moved", "override summary field");
			t.assertseq(inst[1].location, "Room 2", "override location field");
			t.assertseq(inst[1].status, "CONFIRMED", "override status field");
		}
	}

	# Embedded VTIMEZONE overrides tzdata for its TZID.
	vt := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VTIMEZONE\r\n"+
		"TZID:Custom/Fixed\r\nBEGIN:STANDARD\r\n"+
		"DTSTART:19700101T000000\r\nTZOFFSETFROM:+0530\r\n"+
		"TZOFFSETTO:+0530\r\nTZNAME:CST\r\nEND:STANDARD\r\n"+
		"END:VTIMEZONE\r\nBEGIN:VEVENT\r\nUID:vt\r\n"+
		"DTSTAMP:20260101T000000Z\r\n"+
		"DTSTART;TZID=Custom/Fixed:20260115T090000\r\n"+
		"DTEND;TZID=Custom/Fixed:20260115T100000\r\n"+
		"SUMMARY:Fixed zone\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte vt);
	t.assert(err == nil, "parse vtimezone fixed: "+err);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand vtimezone fixed: "+err);
		t.asserteq(len inst, 1, "vtimezone fixed count");
		if(len inst == 1){
			t.asserteq(int inst[0].start, 1768447800, "vtimezone fixed start");
			t.asserteq(int inst[0].end, 1768451400, "vtimezone fixed end");
		}
	}

	# A VTIMEZONE with yearly DST rules, not in tzdata.
	vtd := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VTIMEZONE\r\n"+
		"TZID:Custom/Eastern\r\nBEGIN:STANDARD\r\n"+
		"DTSTART:19701101T020000\r\nTZOFFSETFROM:-0400\r\n"+
		"TZOFFSETTO:-0500\r\nTZNAME:EST\r\n"+
		"RRULE:FREQ=YEARLY;BYMONTH=11;BYDAY=1SU\r\nEND:STANDARD\r\n"+
		"BEGIN:DAYLIGHT\r\nDTSTART:19700308T020000\r\n"+
		"TZOFFSETFROM:-0500\r\nTZOFFSETTO:-0400\r\nTZNAME:EDT\r\n"+
		"RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=2SU\r\nEND:DAYLIGHT\r\n"+
		"END:VTIMEZONE\r\nBEGIN:VEVENT\r\nUID:vtd\r\n"+
		"DTSTAMP:20260101T000000Z\r\n"+
		"DTSTART;TZID=Custom/Eastern:20260307T090000\r\n"+
		"DTEND;TZID=Custom/Eastern:20260307T100000\r\n"+
		"RRULE:FREQ=DAILY;COUNT=3\r\nSUMMARY:Custom DST\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte vtd);
	t.assert(err == nil, "parse vtimezone dst: "+err);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand vtimezone dst: "+err);
		t.asserteq(len inst, 3, "vtimezone dst count");
		if(len inst == 3){
			t.asserteq(int inst[0].start, 1772892000, "vtimezone dst pre");
			t.asserteq(int inst[1].start, 1772974800, "vtimezone dst post");
			t.asserteq(int inst[2].start, 1773061200, "vtimezone dst next");
		}
	}

	# An unknown TZID is not an error: UTC, the name kept, a warning.
	badtz := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:badtz\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART;TZID=No/Such_Zone:20260115T090000\r\n"+
		"DTEND;TZID=No/Such_Zone:20260115T100000\r\n"+
		"SUMMARY:Bad zone\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte badtz);
	t.assert(err == nil, "parse bad tzid: "+err);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "bad TZID expansion uses UTC: "+err);
		if(len inst == 1){
			t.asserteq(int inst[0].start, 1768467600, "bad TZID UTC start");
			t.asserteq(int (inst[0].end-inst[0].start), 3600, "bad TZID length");
		}else
			t.assert(0, "bad TZID instance count");
	}

	# A gen error with no starts (a zone with no transitions, used by an
	# RRULE over a UTC DTSTART) must be reported, not hidden by the
	# starts-empty case.
	badzone := ref tz->Zone("NoTransitions", nil, nil);
	genbad := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:genbad\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"RRULE:FREQ=DAILY;COUNT=2\r\nSUMMARY:No zone\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte genbad);
	t.assert(err == nil, "parse gen bad: "+err);
	if(cal != nil){
		(inst, err) = ical->expand(cal, badzone, big 0, big 2000000000, 100);
		t.assert(err != nil, "gen error with no starts is reported");
	}

	# RANGE=THISANDFUTURE moves this occurrence and the ones after it;
	# a later single override still wins for its instance.
	rtf := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:rtf\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"RRULE:FREQ=DAILY;COUNT=6\r\nSUMMARY:Base\r\nEND:VEVENT\r\n"+
		"BEGIN:VEVENT\r\nUID:rtf\r\nDTSTAMP:20260101T000000Z\r\n"+
		"RECURRENCE-ID;RANGE=THISANDFUTURE:20260103T090000Z\r\n"+
		"DTSTART:20260103T140000Z\r\nDTEND:20260103T150000Z\r\n"+
		"SUMMARY:Later\r\nLOCATION:Later room\r\nSTATUS:CONFIRMED\r\n"+
		"END:VEVENT\r\nBEGIN:VEVENT\r\nUID:rtf\r\n"+
		"DTSTAMP:20260101T000000Z\r\n"+
		"RECURRENCE-ID:20260105T090000Z\r\n"+
		"DTSTART:20260105T100000Z\r\nDTEND:20260105T110000Z\r\n"+
		"SUMMARY:One\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte rtf);
	t.assert(err == nil, "parse range future: "+err);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand range future: "+err);
		t.asserteq(len inst, 6, "range future count");
		if(len inst == 6){
			t.asserteq(int inst[0].start, 1767258000, "range before");
			t.asserteq(int inst[1].start, 1767344400, "range before 2");
			t.asserteq(int inst[2].start, 1767448800, "range at");
			t.asserteq(int inst[2].end, 1767452400, "range end");
			t.assertseq(inst[2].summary, "Later", "range summary");
			t.assertseq(inst[2].location, "Later room", "range location");
			t.assertseq(inst[2].status, "CONFIRMED", "range status");
			t.asserteq(int inst[3].start, 1767535200, "range after");
			t.assertseq(inst[3].summary, "Later", "range after summary");
			t.asserteq(int inst[4].start, 1767607200, "single after range");
			t.assertseq(inst[4].summary, "One", "single after range summary");
			t.asserteq(int inst[5].start, 1767708000, "range after single");
			t.assertseq(inst[5].summary, "Later", "range after single summary");
		}
	}

	# A later THISANDFUTURE supersedes an earlier one from its point.
	rtf2 := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n"+
		"UID:rtf2\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART:20260101T090000Z\r\nDTEND:20260101T100000Z\r\n"+
		"RRULE:FREQ=DAILY;COUNT=5\r\nSUMMARY:Base\r\nEND:VEVENT\r\n"+
		"BEGIN:VEVENT\r\nUID:rtf2\r\nDTSTAMP:20260101T000000Z\r\n"+
		"RECURRENCE-ID;RANGE=THISANDFUTURE:20260102T090000Z\r\n"+
		"DTSTART:20260102T100000Z\r\nDTEND:20260102T110000Z\r\n"+
		"SUMMARY:A\r\nEND:VEVENT\r\nBEGIN:VEVENT\r\nUID:rtf2\r\n"+
		"DTSTAMP:20260101T000000Z\r\n"+
		"RECURRENCE-ID;RANGE=THISANDFUTURE:20260104T090000Z\r\n"+
		"DTSTART:20260104T160000Z\r\nDTEND:20260104T170000Z\r\n"+
		"SUMMARY:B\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte rtf2);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand range two: "+err);
		t.asserteq(len inst, 5, "range two count");
		if(len inst == 5){
			t.asserteq(int inst[0].start, 1767258000, "range two base");
			t.asserteq(int inst[1].start, 1767348000, "range two A");
			t.assertseq(inst[1].summary, "A", "range two A summary");
			t.asserteq(int inst[2].start, 1767434400, "range two A next");
			t.asserteq(int inst[3].start, 1767542400, "range two B");
			t.assertseq(inst[3].summary, "B", "range two B summary");
			t.asserteq(int inst[4].start, 1767628800, "range two B next");
		}
	}

	# A POSIX tail extends a VTIMEZONE whose RRULEs stop after one year.
	tailz := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VTIMEZONE\r\n"+
		"TZID:Tail/Zone\r\nBEGIN:STANDARD\r\n"+
		"DTSTART:19701101T020000\r\nTZOFFSETFROM:-0400\r\n"+
		"TZOFFSETTO:-0500\r\nTZNAME:EST\r\n"+
		"RRULE:FREQ=YEARLY;BYMONTH=11;BYDAY=1SU;COUNT=1\r\n"+
		"END:STANDARD\r\nBEGIN:DAYLIGHT\r\n"+
		"DTSTART:19700308T020000\r\nTZOFFSETFROM:-0500\r\n"+
		"TZOFFSETTO:-0400\r\nTZNAME:EDT\r\n"+
		"RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=2SU;COUNT=1\r\n"+
		"END:DAYLIGHT\r\nEND:VTIMEZONE\r\nBEGIN:VEVENT\r\n"+
		"UID:tailz\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART;TZID=Tail/Zone:20260307T090000\r\n"+
		"DTEND;TZID=Tail/Zone:20260307T100000\r\n"+
		"RRULE:FREQ=DAILY;COUNT=3\r\nSUMMARY:Tail\r\n"+
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte tailz);
	t.assert(err == nil, "parse vtimezone tail: "+err);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand vtimezone tail: "+err);
		t.asserteq(len inst, 3, "vtimezone tail count");
		if(len inst == 3){
			t.asserteq(int inst[0].start, 1772892000, "tail before DST");
			t.asserteq(int inst[1].start, 1772974800, "tail after DST");
			t.asserteq(int inst[2].start, 1773061200, "tail next");
		}
	}

	# Two VTIMEZONE components with one TZID are merged.
	splitz := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"+
		"BEGIN:VTIMEZONE\r\nTZID:Split/Zone\r\nBEGIN:STANDARD\r\n"+
		"DTSTART:19701101T020000\r\nTZOFFSETFROM:-0400\r\n"+
		"TZOFFSETTO:-0500\r\nTZNAME:EST\r\n"+
		"RRULE:FREQ=YEARLY;BYMONTH=11;BYDAY=1SU\r\n"+
		"END:STANDARD\r\nEND:VTIMEZONE\r\n"+
		"BEGIN:VTIMEZONE\r\nTZID:Split/Zone\r\nBEGIN:DAYLIGHT\r\n"+
		"DTSTART:19700308T020000\r\nTZOFFSETFROM:-0500\r\n"+
		"TZOFFSETTO:-0400\r\nTZNAME:EDT\r\n"+
		"RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=2SU\r\n"+
		"END:DAYLIGHT\r\nEND:VTIMEZONE\r\n"+
		"BEGIN:VEVENT\r\nUID:sz1\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART;TZID=Split/Zone:20260115T090000\r\n"+
		"DTEND;TZID=Split/Zone:20260115T100000\r\n"+
		"SUMMARY:Winter\r\nEND:VEVENT\r\nBEGIN:VEVENT\r\n"+
		"UID:sz2\r\nDTSTAMP:20260101T000000Z\r\n"+
		"DTSTART;TZID=Split/Zone:20260715T090000\r\n"+
		"DTEND;TZID=Split/Zone:20260715T100000\r\n"+
		"SUMMARY:Summer\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
	(cal, err) = ical->parse(array of byte splitz);
	t.assert(err == nil, "parse vtimezone split: "+err);
	if(cal != nil){
		(inst, err) = ical->expand(cal, tz->utc(), big 0, big 2000000000, 100);
		t.assert(err == nil, "expand vtimezone split: "+err);
		t.asserteq(len inst, 2, "vtimezone split count");
		for(k := 0; k < len inst; k++)
			if(inst[k].summary == "Winter")
				t.asserteq(int inst[k].start, 1768485600, "split winter");
			else if(inst[k].summary == "Summer")
				t.asserteq(int inst[k].start, 1784120400, "split summer");
	}

	finish(t);
}

strstr(s, sub: string): int
{
	for(i := 0; i+len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return i;
	return -1;
}

bomdata(rest: array of byte): array of byte
{
	a := array[len rest + 3] of byte;
	a[0] = byte 16rEF;
	a[1] = byte 16rBB;
	a[2] = byte 16rBF;
	a[3:] = rest;
	return a;
}

barelf(s: string): int
{
	n := 0;
	for(i := 0; i < len s; i++)
		if(s[i] == '\n' && (i == 0 || s[i-1] != '\r'))
			n++;
	return n;
}

finish(t: ref Testing->T)
{
	if(testing->done(t)){
		testing->summary(1, 0, 0);
		return;
	}
	testing->summary(1, 1, 0);
	raise "fail:ical tests failed";
}
