app [] { surreal: "../../src/main.roc" }

import surreal.Surreal

# Reify compiler 8d2a5d2c79 (nightly 2026-11-30). `roc test capture_and_params.roc` (`roc check` also asks for a main!):
#   "cannot bind this value" at `rows.id(key)` of `relabel_both` (line 32), and
#   "cannot bind this captured value" at the filter of `near_but` (line 40).
# A chain that reads a value from around its function (a key, or a value in a
# filter) cannot also take a value that the program computes outside a lambda:
# the parameter record of `prepare`, or the probe of `nearest`. Each one alone
# compiles. The message says why (the translator runs while the compiler runs),
# but docs/queries.md "Use values from around the function" and the `nearest`
# and `prepare` docs do not say that the two do not mix. Found while writing
# examples/apps/tracker (Triage.estimated, Report.nearest).
Row : { id : Str, label : Str, v : List(F64) }

rows : Surreal.Table(Row)
rows = Surreal.table("row")

vectors : Surreal.VectorIndex(Row)
vectors = rows.vector_index(|r| r.v, { dimension: 2, distance: Cosine })

relabel_fixed : Str -> Surreal.Prepared(List(Row))
relabel_fixed = |key| rows.update_at(rows.id(key), |r| { ..r, label: "x" }).ready()

relabel_param : Str -> Surreal.Prepared(List(Row))
relabel_param = |label| rows.update_at_by(rows.id("a"), |p, r| { ..r, label: p.label }).prepare({ label: label })

## Refused: a captured key and a parameter record.
relabel_both : Str, Str -> Surreal.Prepared(List(Row))
relabel_both = |key, label|
	rows.update_at_by(rows.id(key), |p, r| { ..r, label: p.label }).prepare({ label: label })

near : List(F64) -> Surreal.Prepared(List(Str))
near = |probe| Surreal.from(rows).nearest(vectors, probe, Exact(2)).select_value(|(r, _)| r.id).ready()

## Refused: a captured value in a filter and a probe of the program.
near_but : Str, List(F64) -> Surreal.Prepared(List(Str))
near_but = |key, probe|
	Surreal.from(rows).filter(|r| r.id != key).nearest(vectors, probe, Exact(2)).select_value(|(r, _)| r.id).ready()

expect relabel_fixed("a").checked().is_ok()
expect relabel_param("b").checked().is_ok()
expect relabel_both("a", "b").checked().is_ok()
expect near([1.0, 0.0]).checked().is_ok()
expect near_but("a", [1.0, 0.0]).checked().is_ok()
