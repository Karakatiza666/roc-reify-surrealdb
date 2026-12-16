# An issue key such as `ENG-123`: the key of a project, a dash and a number.
# Opaque, as a key package of its own would declare it: a clause that calls
# its functions needs the extension `Model.key_ext`.
IssueKey :: Str.{
	parse : Str -> Try(IssueKey, [BadKey(Str)])
	parse = |text| match text.split_first("-") {
		Ok({ before, after }) if !before.is_empty() and U32.from_str(after).is_ok() => Ok(IssueKey.(text))
		_ => Err(BadKey(text))
	}

	of : Str -> IssueKey
	of = |text| IssueKey.(text)

	to_str : IssueKey -> Str
	to_str = |IssueKey.(text)| text

	prefix : IssueKey -> Str
	prefix = |IssueKey.(text)| match text.split_first("-") {
		Ok({ before, .. }) => before
		Err(_) => text
	}

	is_eq : IssueKey, IssueKey -> Bool
	is_eq = |IssueKey.(a), IssueKey.(b)| a == b

	encoder_for : _
}

expect IssueKey.parse("ENG-12").map_ok(IssueKey.prefix) == Ok("ENG")
expect IssueKey.parse("ENG-x").is_err()
