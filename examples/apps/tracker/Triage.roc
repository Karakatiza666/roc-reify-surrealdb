import surreal.Surreal
import cbor.Cbor
import Model

# A bulk edit from a file: one change per line. The issue changes go in one
# transaction, the edges in another; on an abort each change runs alone, so
# the user sees the error of each line.
Triage :: [].{
	Item : [
		Move(Str, Model.Status),
		Close(Str, Surreal.Datetime),
		Purge(Str),
		Label(Str, Str),
		Estimate(Str, Try(Dec, [Missing])),
		Priority(Str, U8),
		Points(Str, I16),
		Bump(Str, I16),
		Retitle(Str, Str),
		Reparent(Str, Str),
		Drop(Str),
		Create(Model.Issue),
		Import(Model.Issue),
		Block(Str, Str),
		Assign(Str, Str, Model.Role),
		Say(Str, Str, List(Str)),
		Follow(Str, Str),
	]

	NewAssign : { from : Surreal.Link(Model.Member), to : Surreal.Link(Model.Issue), role : Model.Role, hours : Dec }

	NewComment : { issue : Surreal.Link(Model.Issue), author : Surreal.Link(Model.Member), body : Str, mentions : List(Surreal.Link(Model.Member)), at : Surreal.Datetime }

	NewFollow : { from : Surreal.Link(Model.Member), to : Surreal.Link(Model.Issue), muted : Bool }

	Plan : {
		writes : List({ line : Str, write : Surreal.Prepared(List(Model.Issue)) }),
		blocks : List(Model.Blocks),
		assigns : List(Surreal.Prepared(List(Surreal.Created(Model.Assigned, NewAssign)))),
		notes : List(NewComment),
		follows : List(Surreal.Prepared(List(Surreal.Created(Model.Follows, NewFollow)))),
	}

	## One line of the file. `me` is the member that the session writes as.
	parse : Str, Str, Surreal.Datetime -> Try(Item, [BadLine(Str)])
	parse = |line, me, now| {
		bad = BadLine(line)
		words = line.trim().split_on(" ").drop_if(|w| w.is_empty())
		match words {
			[key, "move", "backlog"] => Ok(Move(key, Backlog))
			[key, "move", "doing"] => Ok(Move(key, InProgress({ since: now })))
			[key, "move", "review", pr] => Ok(Move(key, InReview({ pr: pr })))
			[key, "wontdo", .. as why] => Ok(Move(key, WontDo({ reason: Str.join_with(why, " ") })))
			[key, "close"] => Ok(Close(key, now))
			[key, "purge"] => Ok(Purge(key))
			[key, "label", label] => Ok(Label(key, label))
			[key, "estimate", "-"] => Ok(Estimate(key, Err(Missing)))
			[key, "estimate", n] => Dec.from_str(n).map_ok(|d| Estimate(key, Ok(d))).map_err(|_| bad)
			[key, "priority", n] => U8.from_str(n).map_ok(|p| Priority(key, p)).map_err(|_| bad)
			[key, "points", "+", n] => I16.from_str(n).map_ok(|p| Bump(key, p)).map_err(|_| bad)
			[key, "points", n] => I16.from_str(n).map_ok(|p| Points(key, p)).map_err(|_| bad)
			[key, "title", .. as title] => Ok(Retitle(key, Str.join_with(title, " ")))
			[key, "parent", parent] => Ok(Reparent(key, parent))
			[key, "drop"] => Ok(Drop(key))
			[key, "blocks", other] => Ok(Block(key, other))
			[key, "assign", who, "owner"] => Ok(Assign(key, who, Owner))
			[key, "assign", who, "review"] => Ok(Assign(key, who, Reviewer))
			[key, "assign", who, share] => U8.from_str(share).map_ok(|s| Assign(key, who, Helper({ share: s }))).map_err(|_| bad)
			[key, "follow", who] => Ok(Follow(key, who))
			[key, "say", .. as text] => Ok(Say(key, Str.join_with(text, " "), text.keep_if(|w| w.starts_with("@")).map(|w| w.drop_prefix("@"))))
			["new", project, key, n, .. as title] => U8.from_str(n).map_ok(|p| Create(fresh(project, key, p, Str.join_with(title, " "), me, now))).map_err(|_| bad)
			["import", project, key, n, .. as title] => U8.from_str(n).map_ok(|p| Import(fresh(project, key, p, Str.join_with(title, " "), me, now))).map_err(|_| bad)
			_ => Err(bad)
		}
	}

	key_of : Item -> Str
	key_of = |item| match item {
		Move(k, _) | Close(k, _) | Purge(k) | Label(k, _) | Estimate(k, _) | Priority(k, _) | Points(k, _) | Bump(k, _) | Retitle(k, _) | Reparent(k, _) | Drop(k) | Block(k, _) | Assign(k, _, _) | Say(k, _, _) | Follow(k, _) => k
		Create(row) | Import(row) => row.key
	}

	## The keys whose stored rows a line needs.
	needs : Item -> List(Str)
	needs = |item| match item {
		Close(key, _) | Purge(key) => [key]
		_ => []
	}

	## The current rows of the issues that `close` and `purge` replace.
	current : List(Str) -> Surreal.Prepared(List(Model.Issue))
	current = |keys| Surreal.from(Model.issues).filter_by(|p, i| p.keys.contains(i.key)).prepare({ keys: keys })

	plan : List({ line : Str, item : Item }), List(Model.Issue), Str, Surreal.Datetime -> Plan
	plan = |items, rows, me, now| {
		start = { writes: [], blocks: [], assigns: [], notes: [], follows: [] }
		items.fold(
			start,
			|acc, { line, item }| match item {
				Block(a, b) => { ..acc, blocks: acc.blocks.append({ id: "${a}_${b}", from: Model.issues.link(a), to: Model.issues.link(b), since: now, hard: Bool.True }) }
				Assign(key, who, role) => { ..acc, assigns: acc.assigns.append(Model.assignments.create_new({ from: Model.members.link(who), to: Model.issues.link(key), role, hours: 0.0 })) }
				Say(key, text, names) => { ..acc, notes: acc.notes.append({ issue: Model.issues.link(key), author: Model.members.link(me), body: text, mentions: names.map(|n| Model.members.link(n)), at: now }) }
				Follow(key, who) => { ..acc, follows: acc.follows.append(Model.follows.create_new({ from: Model.members.link(who), to: Model.issues.link(key), muted: Bool.False })) }
				_ =>
					match write(item, rows) {
						Ok(w) => { ..acc, writes: acc.writes.append({ line, write: w }) }
						Err(_) => acc
					}
			},
		)
	}

	## The issue changes as one transaction.
	issue_tx : Plan -> Surreal.Prepared(List(List(Model.Issue)))
	issue_tx = |p| Surreal.transaction(p.writes.map(|w| w.write))

	## The blocks and the assignments as one transaction.
	edge_tx : Plan -> Surreal.Prepared((List(Model.Blocks), List(List(Surreal.Created(Model.Assigned, NewAssign)))))
	edge_tx = |p| Model.blocks.insert(p.blocks).begin().then(Surreal.transaction(p.assigns)).commit()

	comments : Plan -> Surreal.Prepared(List(Surreal.Created(Model.Comment, NewComment)))
	comments = |p| Model.comments.insert_new(p.notes)

	## What went wrong, for every error the package gives.
	explain : Surreal.Error -> Str
	explain = |error| match error {
		Unsupported(why) => "not built: ${why}"
		BadSchema(why) => "bad schema: ${why}"
		Server(e) => refusal(e)
		Aborted({ at, error: e }) => "change ${(at + 1).to_str()} failed, nothing stored: ${refusal(e)}"
		Decode({ path, message }) => "unreadable reply at `${path}`: ${message}"
		Wire(why) => "protocol: ${why}"
		Transport(why) => "no answer over HTTP: ${why}"
		WebSocket(Closed(closure)) => "the server closed the socket: ${Str.inspect(closure)}"
		WebSocket(Closing) => "the socket is closing"
		WebSocket(Adapter(why)) => "socket: ${why}"
		Migration({ name, problem }) => "migration ${name}: ${migration_problem(problem)}"
	}
}

refusal : Surreal.ServerError -> Str
refusal = |e| match e {
	Exists({ name, .. }) => "${name} exists already"
	NotFound({ what, name, .. }) => "no ${what} ${name}"
	Unique({ table: "issue", fields: ["key"], value, .. }) => "the key ${value} is taken"
	Unique({ table: "assigned", record, .. }) => "already assigned (${record})"
	Unique({ table, fields, .. }) => "${table} has ${Str.join_with(fields, ", ")} already"
	Index({ index, value, .. }) => "${index} holds ${value}"
	Assert({ field: "priority", value, .. }) => "priority ${value} is not 1 to 4"
	Assert({ field: "points", .. }) => "an issue in review needs points"
	Assert({ table, field, value, .. }) => "${table}.${field} refuses ${value}"
	Type({ field, expected, found, .. }) => "${field} wants ${expected}, not ${found}"
	Check({ name, .. }) => "the rule ${name} refuses the change"
	Referenced({ record, by, .. }) => "${record} is still used by ${by}"
	Denied(why) => "not allowed: ${why}"
	Parse(why) | Invalid(why) => "bad statement: ${why}"
	Conflict(_) => "a concurrent change: run the file again"
	Timeout(_) => "the server timed out"
	Thrown({ text, .. }) => text
	Other({ kind, message }) => "${kind}: ${message}"
}

migration_problem : [Changed, OutOfOrder, Edit, Text(Str), Legacy, Level({ found : U64 }), Unplanned(List(Str))] -> Str
migration_problem = |problem| match problem {
	Changed => "the applied file changed"
	OutOfOrder => "a later file ran first"
	Edit => "the file asks for an edit"
	Text(why) => why
	Legacy => "a file for SurrealDB 3"
	Level({ found }) => "the database is at level ${found.to_str()}"
	Unplanned(statements) => "unplanned: ${Str.join_with(statements, "; ")}"
}

fresh : Str, Str, U8, Str, Str, Surreal.Datetime -> Model.Issue
fresh = |project, key, priority, title, me, now| {
	id: key,
	key,
	project: Model.projects.link(project),
	reporter: Model.members.link(me),
	title,
	body: "",
	status: Backlog,
	priority,
	points: 0,
	labels: ["triage"],
	embedding: [0, 0, 0, 1],
	created: now,
	sla_hours: 0,
}

## The issue write of a line, or `NoWrite` for an edge or a comment.
write : Triage.Item, List(Model.Issue) -> Try(Surreal.Prepared(List(Model.Issue)), [NoWrite])
write = |item, rows| match item {
	Move(key, to) => Ok(move(key, to))
	Close(key, at) => rows.find_first(|r| r.key == key).map_ok(|old| Model.issues.edit(Replace(old, { ..old, status: Done({ at: at }) }))).map_err(|_| NoWrite)
	Purge(key) => rows.find_first(|r| r.key == key).map_ok(|old| Model.issues.edit(Delete(old))).map_err(|_| NoWrite)
	Label(key, label) => Ok(labelled(key, label))
	Estimate(key, Ok(d)) => Ok(estimated(key, d))
	Estimate(key, Err(Missing)) => Ok(unestimated(key))
	Priority(key, p) => Ok(prioritized(key, p))
	Points(key, n) => Ok(Model.issues.merge_at(Model.issues.id(key), { points: n }))
	Bump(key, n) => Ok(bumped(key, n))
	Retitle(key, title) => Ok(Model.issues.patch_ops_at(Model.issues.id(key), [Replace(["title"], Cbor.Value.Text(title)), Add(["labels", "-"], Cbor.Value.Text("retitled"))]))
	Reparent(key, parent) => Ok(reparented(key, parent))
	Drop(key) => Ok(dropped(key))
	Create(row) => Ok(Model.issues.edit(Create(row)))
	Import(row) => Ok(Model.issues.insert_or_update([row], merged))
	Block(_, _) | Assign(_, _, _) | Say(_, _, _) | Follow(_, _) => Err(NoWrite)
}

move : Str, Model.Status -> Surreal.Prepared(List(Model.Issue))
move = |key, to| Model.issues.update_at(Model.issues.id(key), |i| { ..i, status: to }).ready()

labelled : Str, Str -> Surreal.Prepared(List(Model.Issue))
labelled = |key, label| Model.issues.update_at(Model.issues.id(key), |i| { ..i, labels: Surreal.Array.union(i.labels, [label]) }).ready()

# WORKAROUND(analysis/repro/capture_and_params.roc): the key goes as a parameter too.
estimated : Str, Dec -> Surreal.Prepared(List(Model.Issue))
estimated = |key, d| Model.issues.set_by(|p, i| i.key == p.key, set_estimate).prepare({ key, estimate: d })

set_estimate : { key : Str, estimate : Dec }, Model.Issue -> { estimate : Try(Dec, [Missing]) }
set_estimate = |p, _| { estimate: Ok(p.estimate) }

unestimated : Str -> Surreal.Prepared(List(Model.Issue))
unestimated = |key| Model.issues.set_at(Model.issues.id(key), no_estimate).ready()

no_estimate : Model.Issue -> { estimate : Try(Dec, [Missing]) }
no_estimate = |_| { estimate: Err(Missing) }

# WORKAROUND(analysis/repro/capture_and_params.roc): the key goes as a parameter too.
reparented : Str, Str -> Surreal.Prepared(List(Model.Issue))
reparented = |key, parent| Model.issues.set_by(|p, i| i.key == p.key, adopt).prepare({ key, under: Model.issues.link(parent) })

## More points, and a fresh revision stamp from the server.
bumped : Str, I16 -> Surreal.Prepared(List(Model.Issue))
bumped = |key, n| Model.issues.update_by(|p, i| i.key == p.key, |p, i| { ..i, points: i.points + p.by, body: "${i.body}\nrev ${Surreal.Rand.ulid()}" }).prepare({ key, by: n })

prioritized : Str, U8 -> Surreal.Prepared(List(Model.Issue))
prioritized = |key, p| Model.issues.set_by(|q, i| i.key == q.key, |q, _| { priority: q.priority }).prepare({ key, priority: p })

adopt : { key : Str, under : Surreal.Link(Model.Issue) }, Model.Issue -> { parent : Try(Surreal.Link(Model.Issue), [Missing]) }
adopt = |p, _| { parent: Ok(p.under) }

## Only a closed issue is dropped.
dropped : Str -> Surreal.Prepared(List(Model.Issue))
dropped = |key| Model.issues.delete_by(|p, i| i.key == p.key and !Model.open_row(i)).prepare({ key: key })

## An import keeps the stored row, with the new title and both label sets.
merged : Model.Issue, Model.Issue -> Model.Issue
merged = |new, old| { ..old, title: new.title, labels: Surreal.Array.union(old.labels, new.labels), priority: new.priority.min(old.priority) }

now_ : Surreal.Datetime
now_ = match Surreal.Datetime.from_unix_nanos(1_790_000_000_000_000_000) {
	Ok(at) => at
	Err(_) => crash "a time in range"
}

expect match Triage.parse("ENG-1 move review http://pr/1", "bot", now_) {
	Ok(Move("ENG-1", InReview({ pr: "http://pr/1" }))) => Bool.True
	_ => Bool.False
}
expect Triage.parse("ENG-1 estimate x", "bot", now_).is_err()
expect move("ENG-1", Backlog).checked().is_ok()
expect labelled("ENG-1", "ux").checked().is_ok()
expect estimated("ENG-1", 2.5).checked().is_ok()
expect unestimated("ENG-1").checked().is_ok()
expect prioritized("ENG-1", 2).checked().is_ok()
expect dropped("ENG-1").checked().is_ok()
expect bumped("ENG-1", 2).checked().is_ok()
expect Triage.current(["ENG-1"]).checked().is_ok()
expect write(Reparent("ENG-2", "ENG-1"), []).map_ok(|w| w.checked().is_ok()) == Ok(Bool.True)
expect write(Retitle("ENG-2", "New"), []).map_ok(|w| w.checked().is_ok()) == Ok(Bool.True)
expect write(Points("ENG-2", 3), []).map_ok(|w| w.checked().is_ok()) == Ok(Bool.True)
expect write(Import(fresh("ENG", "ENG-9", 2, "Imported", "bot", now_)), []).map_ok(|w| w.checked().is_ok()) == Ok(Bool.True)
expect {
	p = Triage.plan([{ line: "a", item: Block("ENG-1", "ENG-2") }, { line: "b", item: Assign("ENG-1", "ann", Reviewer) }, { line: "c", item: Say("ENG-1", "see @bob", ["bob"]) }], [], "bot", now_)
	Triage.edge_tx(p).checked().is_ok() and Triage.comments(p).checked().is_ok()
}
