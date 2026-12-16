app [main!] { surreal: "../../src/main.roc" }

# Minimal repro, reify compiler 8d2a5d2 (roc_nightly-reify-2026-11-30-8d2a5d2).
# `roc analysis/repro/freight_twin_edge_path.roc` from the repo root prints
# the statements. `bad` gives Err(SurrealErr(Unsupported("in `select`: a
# function in a clause means something only as the argument of a list
# operation"))). Its two columns are graph paths from one helper, `upstream`,
# and each one alone builds (`ok_one`, `ok_two`). The same two columns with a
# different last `map` in each also build (`ok_mixed`).
import surreal.Surreal

Supplier : { id : Str, name : Str, country : Str }

Product : { id : Str, name : Str }

Supplies : { id : Str, from : Surreal.Link(Supplier), to : Surreal.Link(Product) }

BuysFrom : { id : Str, from : Surreal.Link(Supplier), to : Surreal.Link(Supplier), part : Str }

suppliers : Surreal.Table(Supplier)
suppliers = Surreal.table("supplier")

products : Surreal.Table(Product)
products = Surreal.table("product")

supplies : Surreal.Table(Supplies)
supplies = Surreal.relation("supplies", suppliers, products)

buys_from : Surreal.Table(BuysFrom)
buys_from = Surreal.relation("buys_from", suppliers, suppliers)

upstream : List(Supplies) -> List(BuysFrom)
upstream = |edges| edges.join_map(|e| buys_from.edges_from(e.from.get()))

bad : Surreal.Prepared(List({ one : List(Str), two : List(Str) }))
bad = Surreal.from(products).select(|p| { one: upstream(supplies.edges_to(p)).map(|e| e.to.get().name), two: upstream(supplies.edges_to(p)).join_map(|e| buys_from.edges_from(e.to.get())).map(|e| e.to.get().name) }).ready()

ok_one : Surreal.Prepared(List({ one : List(Str) }))
ok_one = Surreal.from(products).select(|p| { one: upstream(supplies.edges_to(p)).map(|e| e.to.get().name) }).ready()

ok_two : Surreal.Prepared(List({ two : List(Str) }))
ok_two = Surreal.from(products).select(|p| { two: upstream(supplies.edges_to(p)).join_map(|e| buys_from.edges_from(e.to.get())).map(|e| e.to.get().name) }).ready()

ok_mixed : Surreal.Prepared(List({ one : List(Str), two : List(Str) }))
ok_mixed = Surreal.from(products).select(|p| { one: upstream(supplies.edges_to(p)).map(|e| e.to.get().country), two: upstream(supplies.edges_to(p)).join_map(|e| buys_from.edges_from(e.to.get())).map(|e| e.to.get().name) }).ready()

sh : Str, Surreal.Prepared(a) -> Str
sh = |name, p| "${name}: ${Str.inspect(p.statement().map_ok(|s| s.to_script()))}"

main! = |_args| {
	echo!(Str.join_with([sh("bad", bad), sh("ok_one", ok_one), sh("ok_two", ok_two), sh("ok_mixed", ok_mixed)], "\n"))
	Ok({})
}
