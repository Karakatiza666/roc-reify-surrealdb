app [] {
	cbor: "https://github.com/Karakatiza666/roc-cbor/releases/download/0.6.1/CQgMCaiRV5p3V7ZfgUWCcS9Txk7ZszeWkGDUhKCrnruK.tar.zst",
	internal: "../src/internal.roc",
}

import cbor.Cbor
import internal.Encode
import internal.Surreal

# Wrappers around `create_new` and `insert_new`: a wrapper with the
# annotation (`{ ..new }` for the parameter and inside `Created`), and a
# wrapper without one. Both give the same script as a direct call.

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

ann_create : Surreal.Table({ id : Str, ..new }), { ..new } -> Surreal.Prepared(List(Surreal.Created({ id : Str, ..new }, { ..new }))) where [new.encoder_for : Encode.Format -> (new, Encode.State -> Try(Encode.State, [])), new.Cbor.Readable]
ann_create = |t, new| t.create_new(new)

ann_insert : Surreal.Table({ id : Str, ..new }), List({ ..new }) -> Surreal.Prepared(List(Surreal.Created({ id : Str, ..new }, { ..new }))) where [new.encoder_for : Encode.Format -> (new, Encode.State -> Try(Encode.State, [])), new.Cbor.Readable]
ann_insert = |t, new| t.insert_new(new)

un_create = |t, new| Surreal.Table.create_new(t, new)

un_insert = |t, new| Surreal.Table.insert_new(t, new)

over = |t, new| ann_create(t, new)

expect inlined(ann_create(products, { title: "Pen", price: 1 })) == Ok("CREATE product CONTENT { price: 1.0dec, title: 'Pen' } RETURN AFTER")
expect inlined(un_create(products, { title: "Pen", price: 1 })) == Ok("CREATE product CONTENT { price: 1.0dec, title: 'Pen' } RETURN AFTER")
expect inlined(over(products, { title: "Pen", price: 1 })) == Ok("CREATE product CONTENT { price: 1.0dec, title: 'Pen' } RETURN AFTER")
expect inlined(ann_create(owners, { name: "Ada" })) == Ok("CREATE owner CONTENT { name: 'Ada', tags: [] } RETURN AFTER")
expect inlined(un_create(owners, { name: "Ada" })) == Ok("CREATE owner CONTENT { name: 'Ada', tags: [] } RETURN AFTER")
expect inlined(ann_insert(products, [{ title: "Pen", price: 1 }])) == inlined(products.insert_new([{ title: "Pen", price: 1 }]))
expect inlined(un_insert(products, [{ title: "Pen", price: 1 }])) == inlined(products.insert_new([{ title: "Pen", price: 1 }]))
