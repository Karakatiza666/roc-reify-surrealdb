app [] {
	cbor: "https://github.com/Karakatiza666/roc-cbor/releases/download/0.6.0/BWQX6N63JpXQjThcHNgnRmiYp93ch2QTckFTxF98KAus.tar.zst",
	internal: "../src/internal.roc",
}

import internal.Surreal

# `create_new` and `insert_new` take the row without its `id`, and the
# compiler checks it (`Table({ id : Str, ..new }), new`). The records that
# must not compile are in `tests/refusals/create_new_*.roc`.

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

inlined = |p| p.statement().map_ok(|st| st.inlined)

# A bare number takes the type of the row: `2` is an I64, `1.5` a Dec.
expect inlined(purchased.create_new({ from: customers.link("ada"), to: products.link("pen"), quantity: 2 })) == Ok("RELATE customer:⟨ada⟩->purchased->product:⟨pen⟩ CONTENT { quantity: 2 } RETURN AFTER")
expect inlined(products.create_new({ title: "Pen", price: 1 })) == Ok("CREATE product CONTENT { price: 1.0dec, title: 'Pen' } RETURN AFTER")
expect inlined(products.insert_new([{ title: "Pen", price: 1.5 }, { title: "Mug", price: 4 }])) == Ok("BEGIN;\nINSERT INTO product [{ price: 1.5dec, title: 'Pen' }, { price: 4.0dec, title: 'Mug' }] RETURN AFTER;\nCOMMIT")
# An optional field may be left out.
expect inlined(customers.create_new({ name: "Ada", address: { city: "Oslo" } })) == Ok("CREATE customer CONTENT { address: { city: 'Oslo' }, name: 'Ada' } RETURN AFTER")
# A nominal row: its backing record without `id`; a defaulted field may be left out.
expect inlined(owners.create_new({ name: "Ada" })) == Ok("CREATE owner CONTENT { name: 'Ada', tags: [] } RETURN AFTER")
# A value bound first, with no annotation, gets its type from the call.
expect {
	pen = { title: "Pen", price: 2 }
	inlined(products.create_new(pen)) == Ok("CREATE product CONTENT { price: 2.0dec, title: 'Pen' } RETURN AFTER")
}

# The result of a nominal row: the key is an `Id(Owner)`.
owner_made : Surreal.Prepared(List({ id : Surreal.Id(Owner), fields : _ }))
owner_made = owners.create_new({ name: "Ada" })

expect inlined(owner_made) == Ok("CREATE owner CONTENT { name: 'Ada', tags: [] } RETURN AFTER")

product_made : Surreal.Prepared(List(Surreal.Created(Product, { title : Str, price : Dec })))
product_made = products.create_new({ title: "Pen", price: 3 })

expect inlined(product_made) == Ok("CREATE product CONTENT { price: 3.0dec, title: 'Pen' } RETURN AFTER")
