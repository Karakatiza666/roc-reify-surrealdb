import surreal.Surreal
import Model
import IssueKey

# The read side: the report of a project, the searches and the duplicate
# check. Each query is a function, so its clauses read the arguments.
Report :: [].{
	Burn : { day : Surreal.Datetime, events : U64, closed : U64, points : I64 }

	Load : { who : Str, issues : U64, hours : Dec, reviews : U64, mean_hours : F64 }

	Late : { key : Str, title : Str, priority : U8, age : I64, breached : Bool, week : I64, opened : Str, due : Surreal.Date }

	Chain : { key : Str, stage : Str, blocked_by : List(Str), behind : List(Str), blocking : List(Str), open_blockers : U64 }

	Epic : { key : Str, parent : Str, grand : Str, children : U64, owners : List(Str) }

	Stale : { key : Str, title : Str, followers : U64 }

	Totals : { issues : U64, open : U64, points : I64, mean_priority : F64, spread : F64, estimate : Dec }

	Person : { handle : Str, assigned : U64, reviews : U64, following : U64 }

	Run : { name : Str, ends : Surreal.Datetime, issues : U64, open : U64, cutoff : Surreal.TimeOfDay, length : Surreal.Interval }

	Hit : { title : Str, project : Str, score : F64, marked : Str, spans : List({ start : I64, end : I64 }) }

	Near : { key : Str, title : Str, distance : F64 }

	Probe : { title : Str, embedding : List(F32) }

	burndown : Str, Surreal.Datetime, Surreal.Datetime -> Surreal.Prepared(List(Burn))
	burndown = |key, from, to|
		Surreal.from(Model.activities)
			.between(Model.projects.id(key), from, to)
			.group_by(|a| { day: Surreal.Time.floor(a.id.time(), Surreal.Time.days(1)) })
			.aggregate(|k, rows| { day: k.day, events: rows.len(), closed: rows.keep_if(closing).len(), points: rows.map(|a| a.points).sum() })
			.order_by(|b| b.day, Asc)
			.ready()

	## Hours per assignee of the open issues of a project, the busiest first.
	workload : Str -> Surreal.Prepared(List(Load))
	workload = |key|
		Surreal.from(Model.assignments)
			.filter(|a| a.to.get().project.get().key == key and Model.is_open(a.to.get().status))
			.group_by(|a| { who: a.from.get().handle })
			.aggregate(|k, rows| { who: k.who, issues: rows.len(), hours: rows.map(|a| a.hours).sum(), reviews: rows.keep_if(|a| a.role == Reviewer).len(), mean_hours: Surreal.Math.mean_dec(rows.map(|a| a.hours)) })
			.filter(|l| l.issues > 0)
			.query()
			.filter_by(|p, l| l.hours >= p.min_hours)
			.select(|l| l)
			.order_by(|l| l.hours, Desc)
			.limit(10)
			.prepare({ min_hours: 1 })

	overdue : Str, Surreal.Date -> Surreal.Prepared(List(Late))
	overdue = |key, today|
		Surreal.from(Model.issues)
			.filter(|i| Model.of_project(i, key) and Model.open_row(i))
			.filter(|i| Model.late(i, today) or Model.sla_breached_fn.call2(i.priority, Model.age_hours(i)))
			.select(
				|i| {
					key: i.key,
					title: i.title,
					priority: i.priority,
					age: Model.age_hours(i),
					breached: Model.sla_breached_fn.call2(i.priority, Model.age_hours(i)),
					week: Surreal.Time.week(i.created),
					opened: Surreal.Time.format(i.created, "%Y-%m-%d"),
					due: i.?due ?? today,
				},
			)
			.order_by(|l| l.priority, Asc)
			.order_by(|l| l.age, Desc)
			.ready()

	## Each open issue with its blockers, the blockers of those, and what it blocks.
	blockers : Str -> Surreal.Prepared(List(Chain))
	blockers = |key|
		Surreal.from(Model.issues)
			.filter(|i| Model.in_project(i, key) and Model.open_row(i))
			.filter(|i| Model.blocks.edges_to(i).any(|e| Model.is_open(e.from.get().status)))
			.select(
				|i| {
					key: i.key,
					stage: Model.stage_of(i.status),
					blocked_by: hard_blockers(Model.blocks.edges_to(i)),
					behind: second_hop(Model.blocks.edges_to(i)),
					blocking: Model.blocks.edges_from(i).drop_if(|e| !e.hard).map(|e| e.to.get().key),
					open_blockers: Model.blocks.edges_to(i).map(|e| e.from.get()).keep_if(|b| Model.open_row(b)).len(),
				},
			)
			.ready()

	epics : Str -> Surreal.Prepared(List(Epic))
	epics = |key|
		Surreal.from(Model.issue_reads)
			.filter(|i| i.project.key == key)
			.select(
				|i| {
					key: i.key,
					parent: i.?parent.map_ok(|p| p.key) ?? "-",
					grand: match i.?parent {
						Ok(p) => p.?parent.map_ok(|g| g.get().key) ?? "-"
						Err(_) => "-"
					},
					children: Model.issues.rows().count_if(|c| (c.?parent.map_ok(|p| p.id.key()) ?? "") == i.id),
					owners: i.assigned.list().keep_if(|a| a.role == Owner).map(|a| a.from.handle),
				},
			)
			.order_by(|e| e.key, Asc)
			.ready()

	## Open issues with no comment in two weeks.
	stale : Str -> Surreal.Prepared(List(Stale))
	stale = |key|
		Surreal.from(Model.issues)
			.filter(|i| Model.of_project(i, key) and Model.open_row(i))
			.filter(|i| i.created < Surreal.Time.minus(Surreal.Time.now(), Surreal.Time.days(14)))
			.filter(|i| !Model.comments.rows().any(|c| c.issue.id() == Model.issues.id(i.id) and c.at > Surreal.Time.minus(Surreal.Time.now(), Surreal.Time.weeks(2))))
			.select(|i| { key: i.key, title: i.title, followers: Model.follows.edges_to(i).drop_if(|f| f.muted).len() })
			.ready()

	totals : Str -> Surreal.Prepared(Totals)
	totals = |key|
		Surreal.from(Model.issues)
			.filter(|i| Model.of_project(i, key))
			.totals(
				|rows| {
					issues: rows.len(),
					open: rows.keep_if(|i| Model.open_row(i)).len(),
					points: rows.map(|i| i.points.to_i64()).sum(),
					mean_priority: Surreal.Math.mean(rows.map(|i| i.priority.to_f64())),
					spread: Surreal.Math.stddev(rows.map(|i| i.priority.to_f64())),
					estimate: rows.map(|i| i.?estimate ?? 0).sum(),
				},
			)
			.ready()

	## Who works on what: two edge tables from each member.
	people : Surreal.Prepared(List(Person))
	people =
		Surreal.from(Model.members)
			.filter(|m| !m.bot)
			.outgoing(Model.assignments)
			.and_outgoing(Model.follows)
			.filter(|(_, assigned, _)| assigned.len() > 0)
			.select(|(m, assigned, follows)| { handle: m.handle, assigned: assigned.len(), reviews: assigned.keep_if(|a| a.role == Reviewer).len(), following: follows.keep_if(|f| !f.muted).len() })
			.order_by(|p| p.assigned, Desc)
			.ready()

	## The running sprints: the end is built from the stored count of days.
	sprint : Str -> Surreal.Prepared(List(Run))
	sprint = |key|
		Surreal.from(Model.sprints)
			.filter(|s| Model.in_project(s, key) and s.start <= Surreal.Time.now())
			.filter(|s| Surreal.Time.plus(s.start, Surreal.Time.days(s.days.to_u64())) > Surreal.Time.now())
			.select(
				|s| {
					name: s.name,
					ends: Surreal.Time.plus(s.start, Surreal.Time.days(s.days.to_u64())),
					issues: s.issues.len(),
					open: s.issues.map(|l| l.get()).keep_if(|i| Model.open_row(i)).len(),
					cutoff: s.cutoff,
					length: s.length,
				},
			)
			.ready()

	stages : Str -> Surreal.Prepared(List(Model.StageCount))
	stages = |key| Surreal.from(Model.open_by_stage).filter(|s| s.project == Model.projects.id(key)).select(|s| s).order_by(|s| s.open, Desc).ready()

	## The wiki pages whose body has the terms, the best first.
	pages : Str -> Surreal.Prepared(List(Hit))
	pages = |terms|
		Surreal.from(Model.pages)
			.search(Model.page_bodies, terms)
			.filter(|(_, hit)| hit.score() > 0.1)
			.select(|(p, hit)| { title: p.title, project: p.project.get().key, score: hit.score(), marked: hit.highlight("[", "]"), spans: hit.offsets() })
			.order_by(|h| h.score, Desc)
			.limit(10)
			.ready()

	## Open issues whose title has the terms.
	titles : Str -> Surreal.Prepared(List(Hit))
	titles = |terms|
		Surreal.from(Model.issues)
			.filter(|i| Model.open_row(i))
			.search(Model.issue_titles, terms)
			.select(|(i, hit)| { title: i.title, project: i.project.get().key, score: hit.score(), marked: hit.highlight("*", "*"), spans: hit.offsets() })
			.order_by(|h| h.score, Desc)
			.ready()

	probe : Str -> Surreal.Prepared(Try(Probe, [NotFound]))
	probe = |key| Model.issues.at(Model.issues.id(key)).select(|i| { title: i.title, embedding: i.embedding }).ready_one()

	nearest : Str, List(F64) -> Surreal.Prepared(List(Near))
	# WORKAROUND(analysis/repro/capture_and_params.roc): the key is a parameter, as the probe is not fixed.
	nearest = |key, vector|
		Surreal.from(Model.issues)
			.filter_by(|p, i| i.key != p.key)
			.nearest(Model.issue_vectors, vector, Exact(5))
			.select(|(i, near)| { key: i.key, title: i.title, distance: near.distance() })
			.order_by(|n| n.distance, Asc)
			.prepare({ key: key })

	## The HNSW walk, kept to titles that read alike.
	approx : Str, Str, List(F64) -> Surreal.Prepared(List(Near))
	approx = |key, title, vector|
		Surreal.from(Model.issues)
			.nearest(Model.issue_vectors, vector, Approx({ k: 8, ef: 64 }))
			.filter_by(|p, (i, _)| i.key != p.key and Surreal.Text.similarity_jaro_winkler(i.title, p.title) > 0.6)
			.select(|(i, near)| { key: i.key, title: i.title, distance: near.distance() })
			.prepare({ key, title })

	## The same measure in a plain filter, with the issue key from its own type.
	alike : IssueKey, List(F64) -> Surreal.Prepared(List(Str))
	alike = |key, vector|
		Surreal.from(Model.issues)
			.filter_with([Model.key_ext], |i| IssueKey.of(i.key).prefix() == key.prefix())
			.filter(|i| Surreal.Vector.similarity_cosine(i.embedding.map(|x| x.to_f64()), vector) > 0.9 and Surreal.Vector.distance_euclidean(i.embedding.map(|x| x.to_f64()), vector) < 0.5)
			.select_value(|i| i.key)
			.ready()

	## The issues of the signed in member: reported, or assigned through an edge.
	mine : Surreal.Prepared(List(Str))
	mine = Surreal.from(Model.issues).filter(|i| i.reporter.id() == Model.members.auth() or Model.assignments.edges_to(i).any(|a| a.from.id() == Model.members.auth())).select_value(|i| i.key).ready()

	whoami : Surreal.Prepared(List({ handle : Str, seats : U16, access : Str, expires : I64 }))
	whoami = Surreal.from(Model.members).filter(|m| Model.members.id(m.id) == Model.members.auth()).select(|m| { handle: m.handle, seats: m.seats, access: Surreal.Auth.access(), expires: Surreal.Auth.expires() }).ready()

	## Every field of the urgent issues, with the project fetched.
	urgent : Surreal.Selected({}, Surreal.Unchecked.Row)
	urgent = Surreal.Unchecked.fetch(Surreal.Unchecked.select_star(Surreal.from(Model.issues).filter(|i| i.priority == 1 and Model.open_row(i))), "project")

	## One issue by its key in its own type, through the extension.
	by_key : IssueKey -> Surreal.Prepared(List(Model.Issue))
	by_key = |key| Surreal.from(Model.issues).filter_with([Model.key_ext], |i| IssueKey.of(i.key) == key).ready()
}

closing : Model.Activity -> Bool
closing = |a| a.kind == Closed

# WORKAROUND(analysis/repro/shared_lambda_paths.roc): the record key, not `e.from.get().key`, as `second_hop` ends in that lambda.
hard_blockers : List(Model.Blocks) -> List(Str)
hard_blockers = |edges| edges.keep_if(|e| e.hard).map(|e| e.from.id.key())

second_hop : List(Model.Blocks) -> List(Str)
second_hop = |edges| edges.join_map(|e| Model.blocks.edges_to(e.from.get())).map(|e| e.from.get().key)

moment : I128 -> Surreal.Datetime
moment = |nanos| match Surreal.Datetime.from_unix_nanos(nanos) {
	Ok(at) => at
	Err(_) => crash "a time in range"
}

expect Report.burndown("ENG", moment(0), moment(86_400_000_000_000)).checked().is_ok()
expect Report.workload("ENG").checked().is_ok()
expect Report.overdue("ENG", Surreal.Date.from_days(20_000)).checked().is_ok()
expect Report.blockers("ENG").checked().is_ok()
expect Report.epics("ENG").checked().is_ok()
expect Report.stale("ENG").checked().is_ok()
expect Report.totals("ENG").checked().is_ok()
expect Report.stages("ENG").checked().is_ok()
expect Report.pages("login timeout").checked().is_ok()
expect Report.titles("login").checked().is_ok()
expect Report.probe("ENG-1").checked().is_ok()
expect Report.nearest("ENG-1", [0.1, 0.2, 0.3, 0.4]).checked().is_ok()
expect Report.approx("ENG-1", "Login fails", [0.1, 0.2, 0.3, 0.4]).checked().is_ok()
expect Report.alike(IssueKey.of("ENG-1"), [0.1, 0.2, 0.3, 0.4]).checked().is_ok()
expect Report.by_key(IssueKey.of("ENG-1")).checked().is_ok()
expect Report.mine.checked().is_ok()
expect Report.people.checked().is_ok()
expect Report.sprint("ENG").checked().is_ok()
expect Report.whoami.checked().is_ok()
expect Report.urgent.to_surql().is_ok()
