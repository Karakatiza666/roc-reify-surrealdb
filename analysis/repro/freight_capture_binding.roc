app [main!] { surreal: "../../src/main.roc" }

# Minimal repro, reify compiler 8d2a5d2 (roc_nightly-reify-2026-11-30-8d2a5d2).
# `roc check analysis/repro/freight_capture_binding.roc` from the repo root.
# Each `bad_*` is refused with "cannot bind this captured value" (at the
# `select` lambda) or "cannot bind this value" (at `.limit(size)`); the `ok_*` twin differs in one point and is accepted.
# A captured value in a clause or in `limit` is refused when the same chain also passes a
# value known only at run time outside a lambda: the parameter record of
# `prepare(params)`, or the series and times of `between`. Each works alone
# (`ok_prepare` has the capture, `between` without a capture compiles). Case 4
# is the same with a captured key of `update_at_by` (also `set_at_by`).
# docs/queries.md ("Use values from around the function") allows a captured
# value in a clause of any step, and documents `prepare` and `between`.
import surreal.Surreal

Site : { id : Str, name : Str, at : Surreal.Point }

Ping : { id : Surreal.TimeKey(Surreal.Id(Site)), at : Surreal.Point, speed : F64 }

sites : Surreal.Table(Site)
sites = Surreal.table("site")

pings : Surreal.Table(Ping)
pings = Surreal.table("ping")

# 1. A captured value in the projection of a query that also takes `prepare(params)`.
bad_prepare : Surreal.Point, Str -> Surreal.Prepared(List({ name : Str, m : F64 }))
bad_prepare = |here, name| Surreal.from(sites).filter_by(|p, s| s.name == p.name).select(|s| { name: s.name, m: Surreal.Geo.distance(s.at, here) }).prepare({ name: name })

ok_prepare : Surreal.Point, Str -> Surreal.Prepared(List({ name : Str, m : F64 }))
ok_prepare = |here, name| Surreal.from(sites).filter(|s| s.name == name).select(|s| { name: s.name, m: Surreal.Geo.distance(s.at, here) }).ready()

# 2. A captured value in the projection after `between`.
bad_between : Str, Surreal.Datetime, Surreal.Datetime, Surreal.Point -> Surreal.Prepared(List({ m : F64 }))
bad_between = |site, from, to, home| Surreal.from(pings).between(sites.id(site), from, to).select(|p| { m: Surreal.Geo.distance(p.at, home) }).ready()

ok_between : Surreal.Point -> Surreal.Prepared(List({ m : F64 }))
ok_between = |home| Surreal.from(pings).select(|p| { m: Surreal.Geo.distance(p.at, home) }).ready()

# 3. A captured `limit` in a query that takes `prepare(params)`: refused at `.limit(size)`.
bad_limit : Str, U64 -> Surreal.Prepared(List(Site))
bad_limit = |name, size| Surreal.from(sites).filter_by(|p, s| s.name == p.name).select(|s| s).order_by(|s| s.name, Asc).limit(size).prepare({ name: name })

ok_limit : Str, U64 -> Surreal.Prepared(List(Site))
ok_limit = |name, size| Surreal.from(sites).filter(|s| s.name == name).select(|s| s).order_by(|s| s.name, Asc).limit(size).ready()

Stamp : { id : Str, at : Surreal.Datetime }

stamps : Surreal.Table(Stamp)
stamps = Surreal.table("stamp")

stamped : { at : Surreal.Datetime }, Stamp -> Stamp
stamped = |p, s| { ..s, at: p.at }

# 4. A captured key of `update_at_by` (a documented slot) with `prepare(params)`.
bad_key : Str, Surreal.Datetime -> Surreal.Prepared(List(Stamp))
bad_key = |key, at| stamps.update_at_by(stamps.id(key), stamped).prepare({ at: at })

ok_key : Surreal.Datetime -> Surreal.Prepared(List(Stamp))
ok_key = |at| stamps.update_at_by(stamps.id("fixed"), stamped).prepare({ at: at })

sh : Surreal.Prepared(a) -> Str
sh = |p| Str.inspect(p.statement().map_ok(|s| s.to_script()))

main! = |args| {
	n = args.len()
	t = Surreal.Datetime.from_unix_nanos(n.to_i128()) ?? crash "t"
	here = Surreal.point(n.to_f64(), 1.0)
	k = Str.repeat("s", n)
	lines = [
		sh(bad_prepare(here, k)),
		sh(ok_prepare(here, k)),
		sh(bad_between(k, t, t, here)),
		sh(ok_between(here)),
		sh(bad_limit(k, n)),
		sh(ok_limit(k, n)),
		sh(bad_key(k, t)),
		sh(ok_key(t)),
	]
	echo!(Str.join_with(lines, "\n"))
	Ok({})
}
