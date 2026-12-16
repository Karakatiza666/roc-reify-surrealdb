app [main!] {
	cbor: "https://github.com/Karakatiza666/roc-cbor/releases/download/0.6.0/BWQX6N63JpXQjThcHNgnRmiYp93ch2QTckFTxF98KAus.tar.zst",
	surreal: "../../src/main.roc",
}

import surreal.Surreal

# Reify compiler 8d2a5d2c79 (nightly 2026-11-30), package 0.0.8. From the repo root:
#   roc build --opt=speed --timings analysis/repro/speed_ctfe_query_growth.roc
#   8 queries, each over its own 4-field row type:
#   peak 9.0 GiB, 56 s (Shared Monotype Lowering 29 s), 42.3M type-graph nodes.
#   The same with 2 queries: 3.8 GiB, 19.1M nodes; with 1 query
#   (speed_ctfe_query_blowup.roc): 3.1 GiB, 15.2M nodes. Each further query
#   over a distinct row type adds about 0.9 GiB and 3.9M nodes: linear, but
#   from a large base, and multiplied by the worker lanes:
#   with --jobs=1, 8 queries peak at 1.4 GiB and 11.5M nodes in 53 s.
# The compile-test apps have a few dozen such queries over richer rows
# (links, opaque rows with derived codecs): freight peaks at 15.1 GiB, and
# tracker passes 16 GiB. scripts/build_budget.sh does not catch it: its 400
# queries are 4 shapes over one row type, so the specializations are shared
# (1 query 3.3 GiB, 10: 5.5, 100: 6.2, 400: 6.1 GiB).

R0 : { id : Str, name : Str, stock : U64, f0 : Str }

t0 : Surreal.Table(R0)
t0 = Surreal.table("t0")

q0 : U64 -> Surreal.Prepared(List(R0))
q0 = |n| Surreal.from(t0).filter(|r| r.stock > n).ready()

R1 : { id : Str, name : Str, stock : U64, f1 : Str }

t1 : Surreal.Table(R1)
t1 = Surreal.table("t1")

q1 : U64 -> Surreal.Prepared(List(R1))
q1 = |n| Surreal.from(t1).filter(|r| r.stock > n).ready()

R2 : { id : Str, name : Str, stock : U64, f2 : Str }

t2 : Surreal.Table(R2)
t2 = Surreal.table("t2")

q2 : U64 -> Surreal.Prepared(List(R2))
q2 = |n| Surreal.from(t2).filter(|r| r.stock > n).ready()

R3 : { id : Str, name : Str, stock : U64, f3 : Str }

t3 : Surreal.Table(R3)
t3 = Surreal.table("t3")

q3 : U64 -> Surreal.Prepared(List(R3))
q3 = |n| Surreal.from(t3).filter(|r| r.stock > n).ready()

R4 : { id : Str, name : Str, stock : U64, f4 : Str }

t4 : Surreal.Table(R4)
t4 = Surreal.table("t4")

q4 : U64 -> Surreal.Prepared(List(R4))
q4 = |n| Surreal.from(t4).filter(|r| r.stock > n).ready()

R5 : { id : Str, name : Str, stock : U64, f5 : Str }

t5 : Surreal.Table(R5)
t5 = Surreal.table("t5")

q5 : U64 -> Surreal.Prepared(List(R5))
q5 = |n| Surreal.from(t5).filter(|r| r.stock > n).ready()

R6 : { id : Str, name : Str, stock : U64, f6 : Str }

t6 : Surreal.Table(R6)
t6 = Surreal.table("t6")

q6 : U64 -> Surreal.Prepared(List(R6))
q6 = |n| Surreal.from(t6).filter(|r| r.stock > n).ready()

R7 : { id : Str, name : Str, stock : U64, f7 : Str }

t7 : Surreal.Table(R7)
t7 = Surreal.table("t7")

q7 : U64 -> Surreal.Prepared(List(R7))
q7 = |n| Surreal.from(t7).filter(|r| r.stock > n).ready()

script : Surreal.Prepared(out) -> Str
script = |prepared| match prepared.request().map_ok(|r| r.to_script()) {
	Ok(text) => text
	Err(e) => "error: ${Str.inspect(e)}"
}

main! = |args| {
	u = args.len()
	echo!(script(q0(u)))
	echo!(script(q1(u)))
	echo!(script(q2(u)))
	echo!(script(q3(u)))
	echo!(script(q4(u)))
	echo!(script(q5(u)))
	echo!(script(q6(u)))
	echo!(script(q7(u)))
	Ok({})
}
