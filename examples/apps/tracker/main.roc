# An engineering issue tracker with a wiki, used from the command line.
# Teams own projects; projects have issues with sub-issues, blockers,
# assignees, comments, sprints and an activity log. Members sign in as record
# users; a bot writes with a token (TRACKER_TOKEN).
#   tracker [--http] migrate plan NAME | migrate check | migrate up | signup EMAIL HANDLE NAME PASS
#     | signin LOGIN PASS | report KEY | search TEXT.. | dupes ISSUE | triage FILE | watch KEY [--follow] | admin stats
app [main!] {
	cbor: "https://github.com/Karakatiza666/roc-cbor/releases/download/0.6.0/BWQX6N63JpXQjThcHNgnRmiYp93ch2QTckFTxF98KAus.tar.zst",
	cli_ws: "https://github.com/Karakatiza666/roc-basic-cli-websocket/releases/download/0.0.5/AZpgG3RszEahBa67zc9yCJcAKe4MKw5HucDouNpi727b.tar.zst",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	surreal: "../../../src/main.roc",
}

import pf.Env
import pf.Http
import pf.OsStr
import pf.Path
import pf.Stdout
import pf.Utc
import cli_ws.WsClient
import http.Request
import surreal.Surreal
import Model
import Report
import Triage
import Watch
import IssueKey
import "db/schema.surql" as snapshot : Str
import "db/migrations/0001_init.surql" as m0001_init : Str

Opts : { http : Bool, host : Str }

transport : Opts -> Surreal.Transport
transport = |o|
	if o.http {
		Surreal.Transport.http(http_client, "http://${o.host}")
	} else {
		Surreal.Transport.websocket_timed(WsClient.connect, WsClient.ops, "ws://${o.host}")
	}

http_client : Surreal.HttpClient
http_client = {
	post!: |post| {
		request = post.headers.fold(Request.from_method(POST).with_uri(post.uri).with_body(post.body), |r, h| r.add_header(h.name, h.value))
		response = Http.send!(request, {}).map_err(Str.inspect)?
		Ok({ status: response.status(), body: response.body() })
	},
}

scope : { ns : Str, db : Str }
scope = { ns: "eng", db: "tracker" }

env! : Str => Try(Str, [Unset])
env! = |name| Env.var_str!(OsStr.from_str(name)).map_err(|_| Unset)

## The bot's token when it is set, else the root user.
login! : {} => Surreal.Login
login! = |{}| match env!("TRACKER_TOKEN") {
	Ok(token) => Token(token)
	Err(Unset) => Root({ ns: scope.ns, db: scope.db, user: "root", pass: env!("TRACKER_ROOT_PASS") ?? "root" })
}

fail : [SurrealErr(Surreal.Error)] -> Str
fail = |err| match err {
	SurrealErr(e) => Triage.explain(e)
}

open! : Opts => Try(Surreal.Session, Str)
open! = |o| {
	session = Surreal.Session.open!(transport(o), login!({})).map_err(fail)?
	Ok(session.knowing(Model.schema))
}

say! : Str => Try({}, Str)
say! = |line| Stdout.line!(line).map_err(Str.inspect)

show! : Str, Try(a, [SurrealErr(Surreal.Error)]) => Try({}, Str)
show! = |name, result| match result {
	Ok(value) => say!("${name}: ${Str.inspect(value)}")
	Err(e) => say!("${name} failed: ${fail(e)}")
}

now! : {} => Surreal.Datetime
now! = |{}| at_nanos(Utc.now!().to_nanos_since_epoch())

at_nanos : I128 -> Surreal.Datetime
at_nanos = |nanos| match Surreal.Datetime.from_unix_nanos(nanos) {
	Ok(at) => at
	Err(_) => crash "a time in range"
}

day_nanos : I128
day_nanos = 86_400_000_000_000

# ------------------------------------------------------------- migrations

folder : Str
folder = "examples/apps/tracker/db"

migrations : Try(List(Surreal.Migration), [SurrealErr(Surreal.Error)])
migrations = [("0001_init", m0001_init)].map_try(|(name, text)| Surreal.migration(name, text))

expect Surreal.check(snapshot, Model.schema).is_ok()
expect migrations.is_ok()

checked : Try({ pending_drops : List(Str) }, [SurrealErr(Surreal.Error)]) -> Try(Str, Str)
checked = |result| match result {
	Ok(agreed) => Ok("ok, pending drops: ${Str.join_with(agreed.pending_drops, ", ")}")
	Err(e) => Err(fail(e))
}

migrate! : Opts, List(Str) => Try({}, Str)
migrate! = |o, args| match args {
	["plan", name] => {
		planned = Surreal.plan(snapshot, Model.schema).map_err(fail)?
		if planned.is_empty(KeepData) {
			return say!("the snapshot is the schema")
		}
		file = "${folder}/migrations/${name}.surql"
		Path.unix(file).write_utf8!(planned.to_file(name, KeepData)).map_err(Str.inspect)?
		Path.unix("${folder}/schema.surql").write_utf8!(planned.snapshot(KeepData)).map_err(Str.inspect)?
		planned.warnings().for_each!(|w| say!("warning: ${Str.inspect(w)}") ?? {})
		say!("wrote ${file}; dropped: ${Str.join_with(planned.dropped(), ", ")}")
	}
	["check"] => say!(checked(Surreal.check(snapshot, Model.schema))?)
	["up"] => {
		session = open!(o)?
		done = session.migrate!(migrations.map_err(fail)?).map_err(fail)?
		say!("ran ${Str.inspect(done.applied.ran)}, adopted ${Str.inspect(done.applied.adopted)}, ahead ${Str.inspect(done.applied.ahead)}")
	}
	_ => Err("migrate plan NAME | check | up")
}

# ------------------------------------------------------------- members

signup! : Opts, Model.SignUp => Try({}, Str)
signup! = |o, vars| {
	session = Surreal.Session.open!(transport(o), Model.member_access.sign_up(scope, vars)).map_err(fail)?
	as_member!(session)
}

signin! : Opts, Model.SignIn => Try({}, Str)
signin! = |o, vars| {
	session = Surreal.Session.open!(transport(o), Model.member_access.sign_in(scope, vars)).map_err(fail)?
	as_member!(session)
}

## Saves the token, shows who signed in and their issues, then signs out.
as_member! : Surreal.Session => Try({}, Str)
as_member! = |session| {
	token = session.token() ?? ""
	Path.unix(".tracker-token").write_utf8!(token).map_err(Str.inspect)?
	me = session.run!(Report.whoami)
	show!("member", me.result)?
	mine = me.session.run!(Report.mine)
	show!("issues", mine.result)?
	nobody = mine.session.invalidate!().map_err(fail)?
	after = nobody.run!(Report.mine)
	match after.result {
		Err(SurrealErr(Server(Denied(_)))) => say!("signed out; the token stays valid until it expires")
		other => show!("after sign out", other)
	}
}

# ------------------------------------------------------------- report

report! : Opts, Str => Try({}, Str)
report! = |o, key| {
	session = open!(o)?
	at = now!({})
	day = Surreal.Date.from_days((at.to_unix_nanos() // day_nanos).to_i32_try() ?? 0)
	burn = Report.burndown(key, at_nanos(at.to_unix_nanos() - 14 * day_nanos), at)
	load = Report.workload(key)
	# Both in flight together; the replies come back in any order.
	sent_burn = session.send!(burn).map_err(fail)?
	sent_load = sent_burn.session.send!(load).map_err(fail)?
	got_load = sent_load.session.await!(sent_load.ticket, load)
	got_burn = got_load.session.await!(sent_burn.ticket, burn)
	show!("burndown", got_burn.result)?
	show!("workload", got_load.result)?
	pair = got_burn.session.run!(Report.overdue(key, day).then(Report.blockers(key)))
	match pair.result {
		Ok((late, chains)) => {
			show!("overdue", late)?
			show!("blockers", chains)?
		}
		Err(e) => say!("overdue and blockers: ${fail(e)}")?
	}
	tree = pair.session.run!(Report.epics(key))
	show!("epics", tree.result)?
	idle = tree.session.run!(Report.stale(key).then(Report.stages(key)))
	show!("stale and stages", idle.result)?
	team = idle.session.run!(Report.people.then(Report.sprint(key)))
	show!("people and sprint", team.result)?
	sum = team.session.run!(Report.totals(key))
	show!("totals", sum.result)
}

# ------------------------------------------------------------- search

search! : Opts, Str => Try({}, Str)
search! = |o, terms| {
	session = open!(o)?
	both = session.run!(Report.pages(terms).then(Report.titles(terms)))
	match both.result {
		Ok((pages, titles)) => {
			show!("wiki", pages)?
			show!("issues", titles)
		}
		Err(e) => Err(fail(e))
	}
}

dupes! : Opts, Str => Try({}, Str)
dupes! = |o, key| {
	id = IssueKey.parse(key).map_err(|_| "not an issue key: ${key}")?
	session = open!(o)?
	got = session.run!(Report.probe(key))
	match got.result {
		Ok(Ok(probe)) => {
			vector = probe.embedding.map(|x| x.to_f64())
			all = got.session.run!(Report.nearest(key, vector).then(Report.approx(key, probe.title, vector)).then(Report.alike(id, vector)))
			show!("look alike", all.result)?
			same = all.session.run!(Report.by_key(id))
			show!("the issue", same.result.map_ok(|rows| rows.map(|i| i.title)))
		}
		Ok(Err(NotFound)) => Err("no issue ${key}")
		Err(e) => Err(fail(e))
	}
}

# ------------------------------------------------------------- triage

triage! : Opts, Str => Try({}, Str)
triage! = |o, file| {
	text = Path.unix(file).read_utf8!().map_err(Str.inspect)?
	me = env!("TRACKER_AS") ?? "bot"
	at = now!({})
	lines = text.split_on("\n").map(Str.trim).drop_if(|l| l.is_empty() or l.starts_with("#"))
	parsed = lines.map(|line| (line, Triage.parse(line, me, at)))
	for (line, item) in parsed {
		match item {
			Err(BadLine(_)) => say!("skip ${line}: not a change")?
			Ok(_) => {}
		}
	}
	items = parsed.keep_oks(|(line, item)| item.map_ok(|i| { line, item: i }))
	session = open!(o)?
	current = session.run!(Triage.current(items.join_map(|x| Triage.needs(x.item))))
	plan = Triage.plan(items, current.result.map_err(fail)?, me, at)
	var $session = current.session
	if !plan.writes.is_empty() {
		# The changes, then the rows as stored, in one request.
		done = $session.run!(Triage.issue_tx(plan).then(Triage.current(items.map(|x| Triage.key_of(x.item)))))
		$session = done.session
		match done.result {
			Ok((Ok(stored), _)) => say!("stored ${stored.len().to_str()} changes")?
			Ok((Err(SurrealErr(Aborted({ at: part, error }))), _)) => {
				say!("line ${(part + 1).to_str()} failed the transaction: ${Triage.explain(Aborted({ at: part, error }))}")?
				$session = one_by_one!($session, plan.writes)?
			}
			Ok((Err(e), _)) => say!(fail(e))?
			Err(e) => say!(fail(e))?
		}
	}
	$session = edges!($session, plan)?
	notes!($session, plan)
}

## Each change on its own, all in flight, then each reply.
one_by_one! : Surreal.Session, List({ line : Str, write : Surreal.Prepared(List(Model.Issue)) }) => Try(Surreal.Session, Str)
one_by_one! = |session, writes| {
	var $session = session
	var $sent = []
	for w in writes {
		s = $session.send!(w.write).map_err(fail)?
		$session = s.session
		$sent = $sent.append({ line: w.line, write: w.write, ticket: s.ticket })
	}
	for s in $sent {
		got = $session.await!(s.ticket, s.write)
		$session = got.session
		match got.result {
			Ok(rows) => say!("ok   ${s.line}: ${rows.len().to_str()} row(s)")?
			Err(e) => say!("FAIL ${s.line}: ${fail(e)}")?
		}
	}
	Ok($session)
}

edges! : Surreal.Session, Triage.Plan => Try(Surreal.Session, Str)
edges! = |session, plan|
	if plan.blocks.is_empty() and plan.assigns.is_empty() {
		Ok(session)
	} else if plan.assigns.is_empty() {
		done = session.run!(Model.blocks.insert(plan.blocks))
		show!("blocks", done.result.map_ok(|rows| rows.len()))?
		Ok(done.session)
	} else if plan.blocks.is_empty() {
		done = session.run!(Surreal.transaction(plan.assigns))
		show!("assigned", done.result.map_ok(|made| made.join().map(|m| m.id.key())))?
		Ok(done.session)
	} else {
		done = session.run!(Triage.edge_tx(plan))
		show!("blocks and assigned", done.result.map_ok(|(bl, made)| (bl.len(), made.len())))?
		Ok(done.session)
	}

## The comments and the follows, sent together.
notes! : Surreal.Session, Triage.Plan => Try({}, Str)
notes! = |session, plan| {
	var $session = session
	if !plan.notes.is_empty() {
		comments = Triage.comments(plan)
		sent = $session.send!(comments).map_err(fail)?
		var $tickets = []
		$session = sent.session
		for f in plan.follows {
			s = $session.send!(f).map_err(fail)?
			$session = s.session
			$tickets = $tickets.append((s.ticket, f))
		}
		got = $session.await!(sent.ticket, comments)
		$session = got.session
		show!("comments", got.result.map_ok(|made| made.map(|c| "${c.id.key()} on ${c.fields.issue.id.key()}")))?
		for (ticket, f) in $tickets {
			done = $session.await!(ticket, f)
			$session = done.session
			show!("follow", done.result.map_ok(|made| made.map(|m| m.id.table_name())))?
		}
	}
	Ok({})
}

# ------------------------------------------------------------- watch

watch! : Opts, Str, Bool => Try({}, Str)
watch! = |o, project, follow| {
	session = open!(o)?
	if !session.pushes() {
		return Err("a watch needs a WebSocket: drop --http")
	}
	cards = session.live!(Watch.cards(project)).map_err(fail)?
	say!("${cards.view.rows().len().to_str()} open issues")?
	talk = cards.session.live!(Watch.talk(project)).map_err(fail)?
	board = talk.session.live!(Watch.board(project)).map_err(fail)?
	diff = board.session.live!(Watch.patches(project).map_err(fail)?).map_err(fail)?
	raw = diff.session.live!(Watch.notes(project).map_err(fail)?).map_err(fail)?
	var $session = raw.session
	var $cards = cards.live
	var $diff = diff.live
	var $rows = diff.view
	var $left = 20
	while $left > 0 {
		$left = $left - 1
		got = $session.next_within!($diff, 5_000).map_err(fail)?
		$session = got.session
		$diff = got.live
		match got.next {
			Got(patch) => {
				before = $rows.get(patch.ref()).map_err(|_| Gone)
				$rows = $rows.apply(patch) ?? $rows
				after = $rows.get(patch.ref()).map_err(|_| Gone)
				stage = patch.field(|i| i.status).map_err(fail)?
				want = Watch.predict(project, $cards.members(), before, after).map_err(fail)?
				seen = $session.next_within!($cards, 2_000).map_err(fail)?
				$session = seen.session
				$cards = seen.live
				verdict = match seen.next {
					Got(changes) if Watch.agree(changes, want.changes) => "agrees"
					Got(changes) => "differs: ${Str.join_with(changes.map(Watch.line), "; ")}"
					TimedOut if want.changes.is_empty() => "agrees, no change"
					TimedOut => "missing: ${Str.join_with(want.changes.map(Watch.line), "; ")}"
					Ended => "ended"
					Unread(e) => Triage.explain(e)
				}
				say!("${Str.inspect(patch.action())} ${patch.ref().to_str()} status ${Str.inspect(stage)}: ${verdict}")?
			}
			TimedOut => say!("quiet for 5 s")?
			Ended => break
			Unread(e) => say!(Triage.explain(e))?
		}
	}
	chat = $session.next_within!(talk.live, 1_000).map_err(fail)?
	show!("talk", Ok(chat.next))?
	$session = chat.session
	$session = if (follow) follow!($session, board.live, raw.live)? else $session
	$session = $session.kill!($cards.lives()).map_err(fail)?
	$session = $session.kill!($diff.lives()).map_err(fail)?
	$session = $session.kill!(chat.live.lives()).map_err(fail)?
	$session = $session.kill!(board.live.lives()).map_err(fail)?
	_ = $session.kill!(raw.live.lives()).map_err(fail)?
	Ok({})
}

## The next board changes and comment events, read as streams with no deadline.
follow! : Surreal.Session, Surreal.Live(Watch.Board), Surreal.RawLive(Watch.Note) => Try(Surreal.Session, Str)
follow! = |session, board, raw| {
	var $session = session
	for step in $session.stream(board).take_first(3).collect!() {
		match step {
			Ok({ item, session: next, .. }) => {
				$session = next
				say!("board ${Str.inspect(item)}")?
			}
			Err(e) => say!(fail(e))?
		}
	}
	for step in $session.stream(raw).take_first(3).collect!() {
		match step {
			Ok({ item: Created(_, n), session: next, .. }) | Ok({ item: Updated(_, n), session: next, .. }) => {
				$session = next
				say!("${n.issue}: ${n.body}")?
			}
			Ok({ item: Deleted(ref, _), session: next, .. }) => {
				$session = next
				say!("deleted ${ref.to_str()}")?
			}
			Err(e) => say!(fail(e))?
		}
	}
	Ok($session)
}

# ------------------------------------------------------------- admin

Statuses : { result : List({ status : Str }) }

Urgent : { result : List({ status : Str, result : List({ id : Surreal.Id(Model.Issue), key : Str, project : { key : Str, name : Str } }) }) }

admin! : Opts => Try({}, Str)
admin! = |o| {
	session = open!(o)?
	info = Surreal.Unchecked.query!(session, "INFO FOR DB; SHOW CHANGES FOR TABLE activity SINCE 1 LIMIT 20;").map_err(fail)?
	statuses : Try(Statuses, [SurrealErr(Surreal.Error)])
	statuses = Surreal.Unchecked.decode(info.reply)
	show!("statements", statuses.map_ok(|s| s.result.map(|r| r.status)))?
	star = Surreal.Unchecked.query!(info.session, Report.urgent.to_surql().map_err(fail)?).map_err(fail)?
	urgent : Try(Urgent, [SurrealErr(Surreal.Error)])
	urgent = Surreal.Unchecked.decode(star.reply)
	show!("urgent", urgent.map_ok(|u| u.result.join_map(|r| r.result.map(|i| "${i.id.key()} ${i.project.name}"))))?
	eng : Surreal.Id(Model.Project)
	eng = Surreal.Unchecked.id("project", "ENG")
	counted = Surreal.Unchecked.send!(star.session, Surreal.Request.with_vars("SELECT count() AS n FROM issue WHERE project = $project GROUP ALL;", { project: eng }).map_err(fail)?).map_err(fail)?
	count : Try({ result : List({ result : List({ n : I64 }) }) }, [SurrealErr(Surreal.Error)])
	count = Surreal.Unchecked.decode(counted.reply)
	show!("issues of ENG", count)?
	totals = Report.totals("ENG")
	say!(totals.request().map_ok(|r| r.to_script()) ?? "the totals are not built")?
	sent = Surreal.Unchecked.send!(counted.session, totals.request().map_err(fail)?).map_err(fail)?
	show!("totals", Surreal.Unchecked.result(sent.session, totals, sent.reply))
}

# ------------------------------------------------------------- main

usage : Str
usage = "tracker [--http] migrate plan NAME|check|up | signup EMAIL HANDLE NAME PASS | signin LOGIN PASS | report KEY | search TEXT | dupes ISSUE | triage FILE | watch KEY [--follow] | admin stats"

main! = |args| {
	texts = args.keep_oks(
		|arg| match arg.to_raw() {
			Utf8(text) => Ok(text)
			UnixBytes(bytes) => Str.from_utf8(bytes)
			WindowsU16s(_) => Err(NotText)
		},
	).drop_first(1)
	o = { http: texts.contains("--http"), host: env!("TRACKER_HOST") ?? "127.0.0.1:8000" }
	done = match texts.drop_if(|t| t == "--http") {
		["migrate", .. as more] => migrate!(o, more)
		["signup", email, handle, name, pass] => signup!(o, { email, handle, name, pass })
		["signin", login, pass] => signin!(o, { login, pass })
		["report", project] => report!(o, project)
		["search", .. as terms] if !terms.is_empty() => search!(o, Str.join_with(terms, " "))
		["dupes", key] => dupes!(o, key)
		["triage", file] => triage!(o, file)
		["watch", project] => watch!(o, project, Bool.False)
		["watch", project, "--follow"] => watch!(o, project, Bool.True)
		["admin", "stats"] => admin!(o)
		_ => Err(usage)
	}
	match done {
		Ok({}) => Ok({})
		Err(problem) => {
			Stdout.line!("error: ${problem}")?
			Err(Exit(1))
		}
	}
}
