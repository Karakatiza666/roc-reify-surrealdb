import surreal.Surreal
import cbor.Cbor
import Model exposing [Courier, Customer, Inventory, Order, OrderLine, Parcel, Ping, Product, Shipment, ShipsFrom, Status]

# The writes of the API: placement, cancel and return, dispatch, stock and
# catalog upkeep, deletes and the courier pings.
Writes :: {}.{
	LineIn : { product : Str, qty : U16, unit_price : Dec, weight_g : U32 }

	Take : { product : Surreal.Id(Product), qty : I32 }

	## `create_new` takes every field of the row but `id`. The server computes
	## `created` and `fee` (`VALUE`), so it replaces what the app sends.
	NewOrder : { customer : Surreal.Link(Customer), warehouse : Surreal.Link(Model.Warehouse), status : Status, deliver_to : Surreal.Point, created : Surreal.Datetime, promised : Surreal.Datetime, subtotal : Dec, weight_g : U32, km : F64, fee : Dec, note ?: Str }

	ProductEdit : { name ?: Str, add_tag ?: Str, price_text ?: Str, discontinue : Bool, restore : Bool }

	StockIn : { warehouse : Str, product : Str, stock : I32, reorder_at : I32, bin ?: Str }

	## The order without its key; the server makes the key.
	new_order : NewOrder -> Surreal.Prepared(List(Surreal.Created(Order, NewOrder)))
	new_order = |o| Model.orders.create_new(o)

	## The new row of a nominal row is its backing record without `id`. A type
	## alias cannot hold the defaults (`??`) of that record, so the annotation
	## leaves it to the compiler. `joined` is `VALUE time::now()`: the server
	## replaces it. `tier` has a default and `referred_by` is optional.
	new_customer : _ -> Surreal.Prepared(List({ id : Surreal.Id(Customer), fields : _ }))
	new_customer = |c| Model.customers.create_new(c)

	subtotal : List(LineIn) -> Dec
	subtotal = |lines| lines.map(|l| Model.line_total(l.qty, l.unit_price)).sum()

	weight : List(LineIn) -> U32
	weight = |lines| lines.map(|l| l.weight_g * l.qty.to_u32()).sum()

	line_row : Str, U64, LineIn -> OrderLine
	line_row = |order, n, l| {
		id: "${order}-${n.to_str()}",
		order: Model.orders.link(order),
		product: Model.products.link(l.product),
		qty: l.qty,
		unit_price: l.unit_price,
		total: Model.line_total(l.qty, l.unit_price),
	}

	takes : List(LineIn) -> List(Take)
	takes = |lines| lines.map(|l| { product: Model.products.id(l.product), qty: l.qty.to_i32() })

	## One update for all lines: each stock row of the warehouse loses the
	## quantity of its line. The `ASSERT stock >= 0` aborts a short take.
	take_stock : Surreal.Write({ warehouse : Surreal.Id(Model.Warehouse), takes : List(Take) }, Inventory)
	take_stock =
		Model.inventory.update_by(
			|p, i| i.warehouse.id() == p.warehouse and p.takes.any(|t| t.product == i.product.id()),
			|p, i| { ..i, stock: i.stock - (p.takes.find_first(|t| t.product == i.product.id()).map_ok(|t| t.qty) ?? 0) },
		)

	## The lines, the stock and the edge to the warehouse, all or nothing.
	fill : Str, Str, F64, Surreal.Datetime, List(LineIn) -> Surreal.Prepared(((List(OrderLine), List(Inventory)), List(ShipsFrom)))
	fill = |order, warehouse, km, at, lines|
		Model.order_lines.insert(lines.map_with_index(|l, n| Writes.line_row(order, n, l)))
			.begin()
			.then(Writes.take_stock.prepare({ warehouse: Model.warehouses.id(warehouse), takes: Writes.takes(lines) }))
			.then(Model.ships_from.create({ id: order, from: Model.orders.link(order), to: Model.warehouses.link(warehouse), km, at }))
			.commit()

	cancel_patch : Str -> (Order -> { status : Status })
	cancel_patch = |reason| |_| { status: Cancelled({ reason: reason }) }

	## The status alone changes; the event of migration 0002 puts the stock back.
	cancel : Str, Str -> Surreal.Prepared(List(Order))
	cancel = |key, reason| Model.orders.set_at(Model.orders.id(key), |o| { status: if (Model.is_open(o.status)) Cancelled({ reason: reason }) else o.status }).ready()

	restock_one : Str, OrderLine -> Surreal.Prepared(List(Inventory))
	restock_one = |warehouse, line| Writes.restock(Model.warehouses.id(warehouse), line.product.id(), line.qty.to_i32())

	## Captured values, not parameters: each statement of the transaction
	## gets its own slots, where a parameter name would be bound twice.
	restock : Surreal.Id(Model.Warehouse), Surreal.Id(Product), I32 -> Surreal.Prepared(List(Inventory))
	restock = |warehouse, product, qty| Model.inventory.update(|i| i.warehouse.id() == warehouse and i.product.id() == product, |i| { ..i, stock: i.stock + qty }).ready()

	## A return marks the order and puts each line back, one statement per
	## line in one transaction.
	give_back : Str, List(OrderLine) -> Surreal.Prepared(List(List(Inventory)))
	give_back = |warehouse, lines| Surreal.transaction(lines.map(|l| Writes.restock_one(warehouse, l)))

	mark_returned : Str, Str, Surreal.Datetime -> Surreal.Prepared(List(Order))
	mark_returned = |key, reason, at| Model.orders.update_at(Model.orders.id(key), |o| { ..o, status: Returned({ reason, at }), note: "returned" }).ready()

	lines_of_order : Str -> Surreal.Prepared(List(OrderLine))
	lines_of_order = |key| Surreal.from(Model.order_lines).filter(|l| l.order.id() == Model.orders.id(key)).ready()

	ship : Shipment, Str, Str -> Surreal.Prepared((List(Shipment), List(Order)))
	ship = |shipment, carrier, tracking|
		Model.shipments.create(shipment)
			.begin()
			.then(Model.orders.update_at(shipment.order.id(), |o| { ..o, status: Shipped({ carrier, tracking }) }).ready())
			.commit()

	deliver : Str, Surreal.Datetime, Str -> Surreal.Prepared((Try(List(Order), [SurrealErr(Surreal.Error)]), Try(List(Shipment), [SurrealErr(Surreal.Error)])))
	deliver = |key, at, signer| Writes.mark_delivered(key, at, signer).then(Writes.close_shipment(key, at))

	mark_delivered : Str, Surreal.Datetime, Str -> Surreal.Prepared(List(Order))
	mark_delivered = |key, at, signer| Model.orders.update_at(Model.orders.id(key), |o| { ..o, status: Delivered({ at, signed_by: signer }) }).ready()

	close_shipment : Str, Surreal.Datetime -> Surreal.Prepared(List(Shipment))
	close_shipment = |key, at| Model.shipments.set_by(|p, s| s.order.id() == p.order, Writes.delivered_at).prepare({ order: Model.orders.id(key), at })

	delivered_at : { order : Surreal.Id(Order), at : Surreal.Datetime }, Shipment -> { delivered : Try(Surreal.Datetime, [Missing]) }
	delivered_at = |p, _| { delivered: Ok(p.at) }

	ping : Str, Surreal.Datetime, Surreal.Point, F32, U16 -> Surreal.Prepared(List(Ping))
	ping = |courier, at, here, speed, heading| Model.pings.create({ id: Surreal.time_key(Model.couriers.id(courier), at), at: here, speed_kmh: speed, heading })

	edit_ops : ProductEdit -> List(Surreal.Op)
	edit_ops = |e| {
		named = e.?name.map_ok(|n| [Replace(["name"], Cbor.Value.Text(n))]) ?? []
		tagged = e.?add_tag.map_ok(|t| [Add(["tags", "-"], Cbor.Value.Text(t))]) ?? []
		gone = if (e.restore) [Remove(["discontinued_at"])] else []
		named.concat(tagged).concat(gone)
	}

	edit_product : Str, ProductEdit -> Surreal.Prepared(List(Product))
	edit_product = |key, e| Model.products.patch_ops_at(Model.products.id(key), Writes.edit_ops(e))

	discontinue : Str, Surreal.Datetime -> Surreal.Prepared(List(Product))
	# WORKAROUND(analysis/repro/freight_capture_binding.roc): `set_by` on the key as a parameter, since `set_at_by` with a captured key refuses `prepare`.
	discontinue = |key, at| Model.products.set_by(|p, pr| Model.products.id(pr.id) == p.key, Writes.ended).prepare({ key: Model.products.id(key), at })

	ended : { key : Surreal.Id(Product), at : Surreal.Datetime }, Product -> { discontinued_at : Try(Surreal.Datetime, [Missing]) }
	ended = |p, _| { discontinued_at: Ok(p.at) }

	restore : Product -> { discontinued_at : Try(Surreal.Datetime, [Missing]) }
	restore = |_| { discontinued_at: Err(Missing) }

	restock_product : Str -> Surreal.Prepared(List(Product))
	restock_product = |key| Model.products.set_at(Model.products.id(key), Writes.restore).ready()

	stock_key : Str, Str -> Str
	stock_key = |warehouse, product| "${warehouse}_${product}"

	stock_row : StockIn -> Inventory
	stock_row = |s| {
		id: Writes.stock_key(s.warehouse, s.product),
		warehouse: Model.warehouses.link(s.warehouse),
		product: Model.products.link(s.product),
		stock: s.stock,
		reorder_at: s.reorder_at,
		low: Model.low_stock(s),
		bin: s.?bin ?? "",
	}

	## A delivery adds to the stock that is there; a new pair starts with it.
	receive : List(StockIn) -> Surreal.Prepared(List(Inventory))
	receive = |rows| Model.inventory.insert_or_update(rows.map(Writes.stock_row), |new, old| { ..old, stock: old.stock + new.stock, reorder_at: new.reorder_at })

	count : StockIn -> Surreal.Prepared(List(Inventory))
	count = |s| Model.inventory.upsert(Writes.stock_row(s))

	move_bin : Str, Str, Str -> Surreal.Prepared(List(Inventory))
	move_bin = |warehouse, product, bin| Model.inventory.merge_at(Model.inventory.id(Writes.stock_key(warehouse, product)), { bin: bin })

	open_bin : StockIn -> Surreal.Prepared(List(Inventory))
	open_bin = |s| Model.inventory.upsert_merge_at(Model.inventory.id(Writes.stock_key(s.warehouse, s.product)), { warehouse: Model.warehouses.link(s.warehouse), product: Model.products.link(s.product), stock: s.stock, reorder_at: s.reorder_at, bin: s.?bin ?? "" })

	forget_customer : Str -> Surreal.Prepared(List(Customer))
	forget_customer = |key| Model.customers.delete_at(Model.customers.id(key)).ready()

	purge_cancelled : Surreal.Datetime -> Surreal.Prepared(List(Order))
	purge_cancelled = |cutoff| Model.orders.delete_by(|p, o| o.created < p.cutoff and !Model.counts_as_revenue(o)).prepare({ cutoff: cutoff })

	retire_courier : Courier -> Surreal.Prepared(List(Courier))
	retire_courier = |c| Model.couriers.edit(Delete(c))

	reassign : Courier, Courier -> Surreal.Prepared(List(Courier))
	reassign = |old, new| Model.couriers.edit(Replace(old, new))

	label_parcels : Str -> Surreal.Prepared(List(Shipment))
	label_parcels = |key| Model.shipments.update(|s| s.order.id() == Model.orders.id(key), |s| { ..s, parcels: s.parcels.map(|p| { ..p, label: p.label.trim().with_ascii_uppercased() }) }).ready()

	heavy_parcels : List(Parcel) -> Bool
	heavy_parcels = |parcels| parcels.any(|p| p.weight_g > 20000)

	expedite : Surreal.Write({ least : I64 }, Order)
	expedite = Model.orders.update_by(|p, o| Model.is_open(o.status) and o.subtotal.to_i64_try() ?? 0 >= p.least, |_, o| { ..o, promised: Surreal.Time.minus(o.promised, Surreal.Time.hours(12)) })

	tier_up : Surreal.Write({ least : U64 }, Customer)
	tier_up = Model.customers.set_by(|p, c| Model.orders.rows().count_if(|o| o.customer.id() == Model.customers.id(c.id) and Model.counts_as_revenue(o)) >= p.least, |_, c| { tier: (c.tier + 1).min(3) })

	NewPo : { supplier : Surreal.Link(Model.Supplier), warehouse : Surreal.Link(Model.Warehouse), lines : List(Model.PoLine), state : [Draft, Sent({ at : Surreal.Datetime }), Received({ at : Surreal.Datetime, short : U32 })], expected : Surreal.Date }

	## Refill orders for each low stock row, one per supplier, keyed by the server.
	draft_refills : List(NewPo) -> Surreal.Prepared(List(Surreal.Created(Model.PurchaseOrder, NewPo)))
	draft_refills = |pos| Model.purchase_orders.insert_new(pos)

	hire : Courier -> Surreal.Prepared(List(Courier))
	hire = |c| Model.couriers.edit(Create(c))
}
