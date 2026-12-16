import surreal.Surreal
import IssueKey

# The rows, tables, database functions and schema of the tracker, and the
# helpers over open rows that the reports, the triage and the watches share.
Model :: [].{
	Member := {
		id : Str,
		email : Str,
		handle : Str,
		name : Str,
		pass : Str,
		joined : Surreal.Datetime,
		bot : Bool,
		seats : U16 ?? 1,
	}.{
		encoder_for : _
		parser_for : _
	}

	Team : { id : Str, name : Str, org : Str, budget : Surreal.BigDecimal, invite : Str }

	Project : { id : Str, key : Str, name : Str, team : Surreal.Link(Team), lead : Surreal.Link(Member), version : Str, wip_limit : U8 }

	Status : [Backlog, InProgress({ since : Surreal.Datetime }), InReview({ pr : Str }), Done({ at : Surreal.Datetime }), WontDo({ reason : Str })]

	Issue := {
		id : Str,
		key : Str,
		project : Surreal.Link(Project),
		parent ?: Surreal.Link(Issue),
		reporter : Surreal.Link(Member),
		title : Str,
		body : Str,
		status : Status,
		priority : U8,
		points : I16,
		estimate ?: Dec,
		due ?: Surreal.Date,
		labels : List(Str) ?? [],
		embedding : List(F32),
		created : Surreal.Datetime,
		sla_hours : I64,
	}.{
		encoder_for : _
		parser_for : _
	}

	Comment : { id : Str, issue : Surreal.Link(Issue), author : Surreal.Link(Member), body : Str, mentions : List(Surreal.Link(Member)), at : Surreal.Datetime }

	Page : { id : Str, project : Surreal.Link(Project), title : Str, body : Str, editor : Surreal.Link(Member), rev : Str, tags : List(Str) }

	Sprint : { id : Str, project : Surreal.Link(Project), name : Str, start : Surreal.Datetime, days : U16, length : Surreal.Interval, cutoff : Surreal.TimeOfDay, issues : List(Surreal.Link(Issue)), goal ?: Str }

	Blocks : { id : Str, from : Surreal.Link(Issue), to : Surreal.Link(Issue), since : Surreal.Datetime, hard : Bool }

	Role : [Owner, Reviewer, Helper({ share : U8 })]

	Assigned : { id : Str, from : Surreal.Link(Member), to : Surreal.Link(Issue), role : Role, hours : Dec }

	Follows : { id : Str, from : Surreal.Link(Member), to : Surreal.Link(Issue), muted : Bool }

	ActKind : [Opened, Moved({ to : Str }), Closed, Commented(Str)]

	Activity : { id : Surreal.TimeKey(Surreal.Id(Project)), actor : Surreal.Id(Member), issue : Surreal.Id(Issue), kind : ActKind, points : I64 }

	AssignedRead : { id : Str, from : Surreal.Linked(Member), to : Surreal.Link(Issue), role : Role, hours : Dec }

	## The read row of an issue: its project, parent and reporter as rows, and
	## its edges.
	IssueRead := {
		id : Str,
		key : Str,
		project : Surreal.Linked(Project),
		parent ?: Surreal.Linked(Issue),
		reporter : Surreal.Linked(Member),
		title : Str,
		body : Str,
		status : Status,
		priority : U8,
		points : I16,
		estimate ?: Dec,
		due ?: Surreal.Date,
		labels : List(Str) ?? [],
		embedding : List(F32),
		created : Surreal.Datetime,
		sla_hours : I64,
		blocks : Surreal.Out(Blocks),
		assigned : Surreal.In(AssignedRead),
	}.{
		parser_for : _
	}

	StageCount : { project : Surreal.Id(Project), stage : Str, open : U64, weighted : Dec }

	SignUp : { email : Str, handle : Str, name : Str, pass : Str }

	SignIn : { login : Str, pass : Str }

	members : Surreal.Table(Member)
	members = Surreal.table("member")

	teams : Surreal.Table(Team)
	teams = Surreal.table("team")

	projects : Surreal.Table(Project)
	projects = Surreal.table("project")

	issues : Surreal.Table(Issue)
	issues = Surreal.table("issue")

	issue_reads : Surreal.Table(IssueRead)
	issue_reads = Surreal.table("issue")

	comments : Surreal.Table(Comment)
	comments = Surreal.table("comment")

	pages : Surreal.Table(Page)
	pages = Surreal.table("page")

	sprints : Surreal.Table(Sprint)
	sprints = Surreal.table("sprint")

	blocks : Surreal.Table(Blocks)
	blocks = Surreal.relation("blocks", issues, issues)

	assignments : Surreal.Table(Assigned)
	assignments = Surreal.relation("assigned", members, issues)

	follows : Surreal.Table(Follows)
	follows = Surreal.relation("follows", members, issues)

	activities : Surreal.Table(Activity)
	activities = Surreal.table("activity")

	open_by_stage : Surreal.Table(StageCount)
	open_by_stage = Surreal.view("open_by_stage")

	member_access : Surreal.Access(SignUp, SignIn)
	member_access = Surreal.access("member_login")

	wiki : Surreal.Analyzer
	wiki = Surreal.analyzer("wiki", [Blank, Class, Camel], [Lowercase, Ascii, Snowball("english")])

	plain : Surreal.Analyzer
	plain = Surreal.analyzer("plain", [Blank, Class], [Lowercase])

	page_bodies : Surreal.FullText(Page)
	page_bodies = pages.text_index(|p| p.body, wiki)

	page_titles : Surreal.FullText(Page)
	page_titles = pages.text_index(|p| p.title, plain)

	issue_titles : Surreal.FullText(Issue)
	issue_titles = issues.text_index(|i| i.title, plain)

	issue_vectors : Surreal.VectorIndex(Issue)
	issue_vectors = issues.vector_index(|i| i.embedding, { dimension: 4, distance: Cosine })

	# ------------------------------------------------- database functions

	sla_hours : U8 -> I64
	sla_hours = |priority| if (priority <= 1) 24 else if (priority == 2) 72 else if (priority == 3) 168 else 720

	sla_hours_fn : Surreal.DbFn((U8 -> I64))
	sla_hours_fn = Surreal.db_fn("sla_hours", sla_hours)

	## An open issue older than the hours of its priority. Calls `fn::sla_hours`.
	sla_breached : U8, I64 -> Bool
	sla_breached = |priority, age| age > sla_hours_fn.call1(priority)

	sla_breached_fn : Surreal.DbFn((U8, I64 -> Bool))
	sla_breached_fn = Surreal.db_fn("sla_breached", sla_breached)

	## The estimate weighted by priority: priority 1 counts four times.
	weight : U8, Dec -> Dec
	weight = |priority, estimate| estimate * (5 - priority.to_dec())

	weight_fn : Surreal.DbFn((U8, Dec -> Dec))
	weight_fn = Surreal.db_fn("weight", weight)

	# ------------------------------------------------- shared helpers

	is_open : Status -> Bool
	is_open = |status| match status {
		Done(_) | WontDo(_) => Bool.False
		_ => Bool.True
	}

	stage_of : Status -> Str
	stage_of = |status| match status {
		Backlog => "backlog"
		InProgress(_) => "doing"
		InReview(_) => "review"
		Done(_) => "done"
		WontDo(_) => "wontdo"
	}

	open_row : { status : Status, ..r } -> Bool
	open_row = |r| Model.is_open(r.status)

	in_project : { project : Surreal.Link({ key : Str, ..p }), ..r }, Str -> Bool
	in_project = |r, key| r.project.get().key == key

	of_project : { project : Surreal.Link(Project), ..r }, Str -> Bool
	of_project = |r, key| r.project.id.key() == key

	age_hours : { created : Surreal.Datetime, ..r } -> I64
	age_hours = |r| (Surreal.Time.unix(Surreal.Time.now()) - Surreal.Time.unix(r.created)) // 3600

	late : { due ?: Surreal.Date, ..r }, Surreal.Date -> Bool
	late = |r, today| match r.?due {
		Ok(day) => day < today
		Err(_) => Bool.False
	}

	## The key extension: `IssueKey` is opaque, so a clause names its functions.
	key_ext : Surreal.Extension
	key_ext = Surreal.extension({
		prims: [
			{ prim: Code.prim(IssueKey.of), render: one_arg },
			{ prim: Code.prim(IssueKey.prefix), render: |call| one_arg(call).map_ok(|a| "string::split(${a}, '-')[0]") },
			{
				prim: Code.prim(IssueKey.is_eq),
				render: |call| match call.args {
					[a, b] => Ok("(${a} = ${b})")
					_ => Err("`==` takes two keys")
				},
			},
		],
	})

	# ------------------------------------------------- schema

	member_def : Surreal.Defined
	member_def =
		members.define()
			.unique(|m| m.email)
			.unique(|m| m.handle)
			.assert(|m| m.email, |e| Surreal.Text.is_email(e))
			.assert(|m| m.handle, |h| Surreal.Text.matches(h, "^[a-z][a-z0-9_]{2,15}$"))
			.default(|m| m.bot, Bool.False)
			.created_now(|m| m.joined)
			.comment(|m| m.handle, "shown in mentions")
			.permit([Select], |m| members.id(m.id) == members.auth() or !m.bot)
			.permit([Update], |m| members.id(m.id) == members.auth())
			.deny_field(|m| m.pass, [Select])
			.done()

	team_def : Surreal.Defined
	team_def = teams.define().unique(|t| t.name).default_by(|t| t.invite, |_| Surreal.Rand.uuid()).deny_field(|t| t.budget, [Select]).permit_full([Select]).done()

	project_def : Surreal.Defined
	project_def =
		projects.define()
			.unique(|p| p.key)
			.assert(|p| p.key, |k| Surreal.Text.matches(k, "^[A-Z]{2,5}$"))
			.assert(|p| p.version, |v| Surreal.Text.is_semver(v))
			.assert(|p| p.wip_limit, |w| w >= 1)
			.on_delete(teams, Cascade)
			.permit_full([Select])
			.done()

	issue_def : Surreal.Defined
	issue_def =
		issues.define()
			.unique(|i| i.key)
			.index(|i| { project: i.project, created: i.created })
			.readonly(|i| i.key)
			.created_now(|i| i.created)
			.assert(|i| i.priority, |p| p >= 1 and p <= 4)
			.assert_each(|i| i.labels, |l| !l.is_empty() and l.count_utf8_bytes() <= 24)
			.check(
				"review needs points",
				|i| match i.status {
					InReview(_) => i.points > 0
					_ => Bool.True
				},
			)
			.check(
				"not its own parent",
				|i| match i.?parent {
					Ok(p) => p.id.key() != i.id
					Err(_) => Bool.True
				},
			)
			.computed(|i| i.sla_hours, |i| sla_hours_fn.call1(i.priority))
			.on_delete(projects, Cascade)
			.on_delete_at(|i| i.?parent, Unset)
			.text_index(issue_titles)
			.vector_index(issue_vectors)
			.permit_full([Select])
			.permit([Create, Update], |i| i.reporter.id() == members.auth() or assignments.edges_to(i).any(|a| a.from.id() == members.auth()))
			.permit([Delete], |i| i.reporter.id() == members.auth())
			.done()

	comment_def : Surreal.Defined
	comment_def =
		comments.define()
			.default_by(|c| c.id, |_| Surreal.Rand.ulid())
			.created_now(|c| c.at)
			.on_delete(issues, Cascade)
			.on_delete_at(|c| c.mentions, Unset)
			.assert(|c| c.body, |b| !b.trim().is_empty())
			.permit_full([Select, Create])
			.permit([Update, Delete], |c| c.author.id() == members.auth())
			.permit_field(|c| c.body, [Update], |c| c.author.id() == members.auth())
			.done()

	page_def : Surreal.Defined
	page_def =
		pages.define()
			.default_by(|p| p.rev, |_| Surreal.Rand.uuid())
			.text_index(page_bodies)
			.text_index(page_titles)
			.on_delete(projects, Cascade)
			.permit_full([Select, Create, Update])
			.done()

	sprint_def : Surreal.Defined
	sprint_def =
		sprints.define()
			.assert(|s| s.days, |d| d >= 1 and d <= 28)
			.check("short goal", |s| (s.?goal ?? "").count_utf8_bytes() <= 140)
			.on_delete(projects, Cascade)
			.on_delete_at(|s| s.issues, Unset)
			.done()

	blocks_def : Surreal.Defined
	blocks_def = blocks.define().unique(|e| { from: e.from, to: e.to }).check("not itself", |e| e.from.id() != e.to.id()).done()

	assigned_def : Surreal.Defined
	assigned_def = assignments.define().unique(|e| { from: e.from, to: e.to }).assert(|e| e.hours, |h| h >= 0).done()

	follows_def : Surreal.Defined
	follows_def = follows.define().unique(|e| { from: e.from, to: e.to }).default(|e| e.muted, Bool.False).done()

	activity_def : Surreal.Defined
	activity_def = activities.define().changefeed(Surreal.Time.days(30)).done()

	stage_def : Surreal.Defined
	stage_def =
		open_by_stage.define_as(
			Surreal.from(issues).filter(|i| Model.open_row(i)).group_by(|i| { project: i.project.id(), stage: Model.stage_of(i.status) }),
			|k, rows| { project: k.project, stage: k.stage, open: rows.len(), weighted: rows.map(|i| weight_fn.call2(i.priority, i.?estimate ?? 0)).sum() },
		).done()

	access_def : Surreal.Defined
	access_def =
		member_access.define(
			members,
			|v| { email: v.email, handle: v.handle, name: v.name, pass: Surreal.Hash.argon2(v.pass), joined: Surreal.Time.now(), bot: Bool.False, seats: 1 },
			|v, m| (m.email == v.login or m.handle == v.login) and Surreal.Hash.argon2_matches(m.pass, v.pass),
		)
			.token_for(Surreal.Time.hours(8))
			.session_for(Surreal.Time.days(1))
			.done()

	schema : List(Surreal.Defined)
	schema = [
		Surreal.function(|_| sla_breached_fn),
		Surreal.function(|_| weight_fn),
		wiki.define(),
		plain.define(),
		member_def,
		team_def,
		project_def,
		issue_def,
		comment_def,
		page_def,
		sprint_def,
		blocks_def,
		assigned_def,
		follows_def,
		activity_def,
		stage_def,
		issue_reads.define_read(),
		access_def,
	]
}

one_arg : { args : List(Str), evidence : List(Code.Evidence) } -> Try(Str, Str)
one_arg = |call| match call.args {
	[a] => Ok(a)
	_ => Err("takes one argument")
}

expect Model.sla_breached(1, 30) and !Model.sla_breached(4, 30)
expect Model.plain.matches("Login fails on Safari", "login safari")
expect Surreal.schema(Model.schema).is_ok()
