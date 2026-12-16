app [] {}

# Reify compiler 8d2a5d2c79. `roc test analysis/repro/value_slot_params.roc`.
# The mechanism behind capture_and_params.roc and freight_capture_binding.roc,
# without the package. A chain that binds a captured value runs while the
# compiler runs (docs/langref/reifying.md "Captured Values"), so a run-time
# argument typed as a plain value (`prepare_plain`, like `Selected.prepare`,
# `between`, `nearest`) is refused (rule R9). The same argument typed
# `Code(P)` (rule R12, a value slot, like `limit` and the keys) is one more
# input slot, and the chain binds.
P : { name : Str, n : I64 }

Out :: Code.Bound(Str)

Q := { slots : U64 }.{
	from : {} -> Q
	from = |_| Q.({ slots: 0 })

	filter : Q, Code(I64 -> Bool) -> Q
	filter = |Q.(q), code| Q.({ slots: q.slots + code.graph().slots().len() })

	## Like `Selected.prepare`: the parameter record is a plain value.
	prepare_plain : Q, P -> Out
	prepare_plain = |Q.(q), p| Out.(Code.Bound.of("${q.slots.to_str()} ${p.name}"))

	## The parameter record as a value slot.
	prepare_slot : Q, Code(P) -> Out
	prepare_slot = |Q.(q), p| Out.(Code.Bound.of("${q.slots.to_str()} +${p.graph().slots().len().to_str()}"))
}

text : Out -> Str
text = |Out.(b)| "${b.value()} inputs ${b.inputs().len().to_str()}"

# A capture alone, and a plain run-time parameter alone: both work today.
ok_capture : I64 -> Str
ok_capture = |least| text(Q.from({}).filter(|x| x > least).prepare_plain({ name: "fixed", n: 1 }))

ok_plain : Str -> Str
ok_plain = |name| text(Q.from({}).filter(|x| x > 0).prepare_plain({ name, n: 1 }))

## Refused (R9): "cannot bind this captured value".
bad_both : I64, Str -> Str
bad_both = |least, name| text(Q.from({}).filter(|x| x > least).prepare_plain({ name, n: 1 }))

## The same with the parameter record as a value slot.
ok_slot_both : I64, Str -> Str
ok_slot_both = |least, name| text(Q.from({}).filter(|x| x > least).prepare_slot({ name, n: 1 }))

## A value slot alone: the chain is a root too.
ok_slot_alone : Str -> Str
ok_slot_alone = |name| text(Q.from({}).filter(|x| x > 0).prepare_slot({ name, n: 1 }))

expect ok_capture(3) == "1 fixed inputs 1"
expect ok_plain("a") == "0 a inputs 0"
expect bad_both(3, "a") == "1 a inputs 1"
expect ok_slot_both(3, "a") == "1 +1 inputs 2"
expect ok_slot_alone("a") == "0 +1 inputs 1"

# The cost of a value slot: the chain must be fixed while the compiler runs,
# so a query that the program builds and passes in (a fragment, a branch)
# cannot take run-time parameters any more. With `prepare_plain` it can.
ok_plain_receiver : Q, Str -> Str
ok_plain_receiver = |q, name| text(q.prepare_plain({ name, n: 1 }))

## Refused: the receiver is a run-time value.
bad_slot_receiver : Q, Str -> Str
bad_slot_receiver = |q, name| text(q.prepare_slot({ name, n: 1 }))

ok_plain_branch : Bool, Str -> Str
ok_plain_branch = |up, name| {
	q = if up Q.from({}).filter(|x| x > 0) else Q.from({})
	text(q.prepare_plain({ name, n: 1 }))
}

## Refused: a name and an `if` stop the chain.
bad_slot_branch : Bool, Str -> Str
bad_slot_branch = |up, name| {
	q = if up Q.from({}).filter(|x| x > 0) else Q.from({})
	text(q.prepare_slot({ name, n: 1 }))
}

expect ok_plain_receiver(Q.from({}), "a") == "0 a inputs 0"
expect bad_slot_receiver(Q.from({}), "a") == "0 +1 inputs 1"
expect ok_plain_branch(Bool.True, "a") == "0 a inputs 0"
expect bad_slot_branch(Bool.True, "a") == "0 +1 inputs 1"
