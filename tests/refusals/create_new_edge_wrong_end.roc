# refused-at: 38
# message: type mismatch
app [] {
	cbor: "https://github.com/Karakatiza666/roc-cbor/releases/download/0.6.0/BWQX6N63JpXQjThcHNgnRmiYp93ch2QTckFTxF98KAus.tar.zst",
	internal: "../../src/internal.roc",
}

import internal.Surreal

Address : { city : Str, zip ?: Str }

Customer : { id : Str, name : Str, address : Address }

Product : { id : Str, title : Str, price : Dec }

Purchased : { id : Str, from : Surreal.Link(Customer), to : Surreal.Link(Product), quantity : I64 }

Owner := { id : Str, name : Str, phone ?: Str, tags : List(Str) ?? [] }.{
	encoder_for : _
	parser_for : _
}

customers : Surreal.Table(Customer)
customers = Surreal.table("customer")

products : Surreal.Table(Product)
products = Surreal.table("product")

purchased : Surreal.Table(Purchased)
purchased = Surreal.relation("purchased", customers, products)

owners : Surreal.Table(Owner)
owners = Surreal.table("owner")

# Must not compile (`run.sh`): `create_new` and `insert_new` take the row
# without its `id`, and the compiler checks it. Here: an edge whose `from` links to the wrong table.
inlined = |p| p.statement().map_ok(|st| st.inlined)
expect inlined(purchased.create_new({ from: products.link("x"), to: products.link("pen"), quantity: 2 })) == Ok("")
