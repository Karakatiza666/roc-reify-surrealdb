app [] { surreal: "../../src/main.roc" }

import surreal.Surreal

# Reify compiler 8d2a5d2c79 (nightly 2026-11-30), package 0.0.8. `roc test shared_lambda_paths.roc`:
#   `both` fails: checked() is
#   Err(SurrealErr(Unsupported("in `select`: a function in a clause means something only as the argument of a list operation")))
# One projection has two graph paths that end in the same lambda,
# `|e| e.from.get().key`: one after `edges_to(n).map`, one after
# `edges_to(n).join_map(..).map`. Each path alone builds (`first`, `second`),
# and so does the pair when the second lambda reads another field
# (`renamed_field`). Renaming the lambda's variable does not help, so the
# two lambdas look like one shared node of the description, and the second
# use is read as a function value. Found in examples/apps/tracker
# (Report.blockers: the blockers and the blockers of the blockers).
Node : { id : Str, key : Str, title : Str }

Edge : { id : Str, from : Surreal.Link(Node), to : Surreal.Link(Node) }

nodes : Surreal.Table(Node)
nodes = Surreal.table("node")

edges : Surreal.Table(Edge)
edges = Surreal.relation("edge", nodes, nodes)

first : Surreal.Prepared(List({ x : List(Str) }))
first = Surreal.from(nodes).select(|n| { x: edges.edges_to(n).map(|e| e.from.get().key) }).ready()

second : Surreal.Prepared(List({ y : List(Str) }))
second = Surreal.from(nodes).select(|n| { y: edges.edges_to(n).join_map(|e| edges.edges_to(e.from.get())).map(|e| e.from.get().key) }).ready()

both : Surreal.Prepared(List({ x : List(Str), y : List(Str) }))
both = Surreal.from(nodes).select(|n| { x: edges.edges_to(n).map(|e| e.from.get().key), y: edges.edges_to(n).join_map(|e| edges.edges_to(e.from.get())).map(|z| z.from.get().key) }).ready()

renamed_field : Surreal.Prepared(List({ x : List(Str), y : List(Str) }))
renamed_field = Surreal.from(nodes).select(|n| { x: edges.edges_to(n).map(|e| e.from.get().key), y: edges.edges_to(n).join_map(|e| edges.edges_to(e.from.get())).map(|e| e.from.get().title) }).ready()

expect first.checked().is_ok()
expect second.checked().is_ok()
expect renamed_field.checked().is_ok()
expect both.checked().is_ok()
