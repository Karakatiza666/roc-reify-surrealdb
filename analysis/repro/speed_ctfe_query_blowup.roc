app [main!] {
	cbor: "https://github.com/Karakatiza666/roc-cbor/releases/download/0.6.0/BWQX6N63JpXQjThcHNgnRmiYp93ch2QTckFTxF98KAus.tar.zst",
	surreal: "../../src/main.roc",
}

import surreal.Surreal

# Reify compiler 8d2a5d2c79 (nightly 2026-11-30), package 0.0.8. From the repo root:
#   roc build --opt=speed --timings analysis/repro/speed_ctfe_query_blowup.roc
#   peak 3.1 GiB (cgroup memory.peak), 48 s: Shared Monotype Lowering 24 s
#   inside "Shared Lowering + Compile-Time Eval", 15.2M Monotype type-graph
#   nodes in 4144 graphs; then LLVM Optimize + Emit 22 s.
#   roc build --opt=dev: peak 94 MiB, 0.3 s, the same script.
# The one query's lambda reads a run-time value, so the chain that binds it
# is a compile-time root (check/code_roots.zig, `binds_inputs`). Under
# --specialize=yes, the --opt=speed default, compile-time evaluation runs the
# .lss evaluator (compile/coordinator.zig:4103 and 8562 pass the build's
# strategy), which Monotype-specializes the package's translator for the root.
# --opt=dev, --opt=size and --specialize=no use the .boxy evaluator and stay
# under 0.5 s (measured on the tracker modules). With --jobs=1 the peak drops
# about 3x at the same time: the parallel spec-job lanes each grow their own
# type store (postcheck/monotype/lower.zig:5602, 5735).
# Growth with the number of queries: speed_ctfe_query_growth.roc.

Medication : { id : Str, name : Str, unit_price : Dec, stock : U64 }

medications : Surreal.Table(Medication)
medications = Surreal.table("medication")

## A query with a lambda that reads a run-time value: the chain that binds
## it is a compile-time root (check/code_roots.zig), evaluated at build time.
cheap : U64 -> Surreal.Prepared(List(Medication))
cheap = |n| Surreal.from(medications).filter(|m| m.stock > n).ready()

main! = |args| {
	echo!(
		match cheap(args.len()).request().map_ok(|r| r.to_script()) {
			Ok(text) => text
			Err(e) => "error: ${Str.inspect(e)}"
		},
	)
	Ok({})
}
