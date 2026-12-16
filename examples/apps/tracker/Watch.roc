import surreal.Surreal
import Model

# The live views of a project, and the Mirror's prediction of what the board
# of open issues must report for each stored change.
Watch :: [].{
	Card : { key : Str, title : Str, stage : Str, priority : U8 }

	Talk : { key : Str, comments : U64 }

	Board : { key : Str, project : Str, owners : List(Str), blocking : U64 }

	Note : { issue : Str, body : Str }

	keep : Str -> (Model.Issue -> Bool)
	keep = |project| |i| Model.of_project(i, project) and Model.open_row(i)

	card : Model.Issue -> Card
	card = |i| { key: i.key, title: i.title, stage: Model.stage_of(i.status), priority: i.priority }

	## The open issues of a project.
	cards : Str -> Surreal.Watch(Card)
	cards = |project| Surreal.from(Model.issues).filter_by(|p, i| Model.of_project(i, p.project) and Model.open_row(i)).select(card).live({ project: project }, Model.schema)

	## The issues that have comments: a filter over the rows of another table.
	talk : Str -> Surreal.Watch(Talk)
	talk = |project|
		Surreal.from(Model.issues)
			.filter_by(|p, i| Model.of_project(i, p.project))
			.filter(|i| Model.comments.rows().any(|c| c.issue.id() == Model.issues.id(i.id)))
			.select(|i| { key: i.key, comments: Model.comments.rows().count_if(|c| c.issue.id() == Model.issues.id(i.id)) })
			.live({ project: project }, Model.schema)

	## Owners and blocked issues through the read row.
	board : Str -> Surreal.Watch(Board)
	board = |project|
		Surreal.from(Model.issue_reads)
			.filter_by(|p, i| i.project.key == p.project)
			.select(|i| { key: i.key, project: i.project.name, owners: i.assigned.list().keep_if(|a| a.role == Owner).map(|a| a.from.handle), blocking: i.blocks.list().len() })
			.live({ project: project }, Model.schema)

	notes : Str -> Try(Surreal.RawWatch(Note), [SurrealErr(Surreal.Error)])
	notes = |project| Surreal.from(Model.comments).filter_by(|p, c| c.issue.get().project.id.key() == p.project).select(|c| { issue: c.issue.get().key, body: c.body }).live_raw({ project: project })

	patches : Str -> Try(Surreal.DiffWatch(Model.Issue), [SurrealErr(Surreal.Error)])
	patches = |project| Surreal.from(Model.issues).filter_by(|p, i| Model.of_project(i, p.project)).live_diff({ project: project })

	## What the board of cards must report for one patch, from the row before
	## it and the row after it.
	predict : Str, Surreal.Members, Try(Model.Issue, [Gone]), Try(Model.Issue, [Gone]) -> Try({ members : Surreal.Members, changes : List(Surreal.Change(Card)) }, [SurrealErr(Surreal.Error)])
	predict = |project, members, before, after| {
		edit = match (before, after) {
			(Err(_), Ok(new)) => Create(new)
			(Ok(old), Ok(new)) => Replace(old, new)
			(Ok(old), Err(_)) => Delete(old)
			(Err(_), Err(_)) => return Ok({ members, changes: [] })
		}
		notices = Surreal.Mirror.notices(Model.issues, edit, keep(project), card)?
		Ok(Surreal.Mirror.step_all(members, notices))
	}

	line : Surreal.Change(Card) -> Str
	line = |change| match change {
		Added(ref, c) => "+ ${ref.to_str()} ${c.key} ${c.stage}"
		Updated(ref, c) => "~ ${ref.to_str()} ${c.key} ${c.stage} p${c.priority.to_str()}"
		Removed(ref, c) => "- ${ref.to_str()} ${c.key}"
	}

	## The changes agree as a multiset of their lines.
	agree : List(Surreal.Change(Card)), List(Surreal.Change(Card)) -> Bool
	agree = |got, want| {
		a = got.map(line)
		b = want.map(line)
		a.len() == b.len() and b.all(|x| a.count_if(|y| y == x) == b.count_if(|y| y == x))
	}
}

expect Watch.cards("ENG").checked().is_ok()
expect Watch.talk("ENG").checked().is_ok()
expect Watch.board("ENG").checked().is_ok()
expect Watch.notes("ENG").is_ok()
expect Watch.patches("ENG").is_ok()
