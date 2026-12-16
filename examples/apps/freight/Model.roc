import surreal.Surreal

# The rows, tables, database functions and schema of the fulfilment company,
# and the rules over open rows that the schema, the queries and the writes share.
Model :: {}.{
	Account : { id : Str, email : Str, pass : Str, name : Str, opened : Surreal.Datetime }

	SignUpVars : { email : Str, pass : Str, name : Str }

	Credentials : { email : Str, pass : Str }

	Address : { line : Str, city : Str, zip ?: Str, at : Surreal.Point }

	Customer := {
		id : Str,
		account : Surreal.Link(Account),
		name : Str,
		phone ?: Str,
		address : Address,
		tags : List(Str) ?? [],
		tier : U8 ?? 0,
		referred_by ?: Surreal.Link(Customer),
		joined : Surreal.Datetime,
	}.{
		encoder_for : _
		parser_for : _
	}

	Warehouse : { id : Str, name : Str, location : Surreal.Point, area : Surreal.Polygon, opens : Surreal.TimeOfDay, closes : Surreal.TimeOfDay, dock_doors : U8 }

	Category : [Perishable({ max_days : U8 }), Hazmat({ class : Str }), Standard]

	Product := {
		id : Str,
		sku : Str,
		name : Str,
		category : Category,
		weight_g : U32,
		price : Dec,
		cost : Dec,
		discontinued_at ?: Surreal.Datetime,
		tags : List(Str) ?? [],
	}.{
		encoder_for : _
		parser_for : _
	}

	Inventory : { id : Str, warehouse : Surreal.Link(Warehouse), product : Surreal.Link(Product), stock : I32, reorder_at : I32, low : Bool, bin ?: Str }

	Status : [
		Placed,
		Packed({ at : Surreal.Datetime }),
		Shipped({ carrier : Str, tracking : Str }),
		Delivered({ at : Surreal.Datetime, signed_by ?: Str }),
		Cancelled({ reason : Str }),
		Returned({ reason : Str, at : Surreal.Datetime }),
	]

	Order : {
		id : Str,
		customer : Surreal.Link(Customer),
		warehouse : Surreal.Link(Warehouse),
		status : Status,
		deliver_to : Surreal.Point,
		created : Surreal.Datetime,
		promised : Surreal.Datetime,
		subtotal : Dec,
		weight_g : U32,
		km : F64,
		fee : Dec,
		note ?: Str,
	}

	OrderLine : { id : Str, order : Surreal.Link(Order), product : Surreal.Link(Product), qty : U16, unit_price : Dec, total : Dec }

	ShipsFrom : { id : Str, from : Surreal.Link(Order), to : Surreal.Link(Warehouse), km : F64, at : Surreal.Datetime }

	Supplier : { id : Str, name : Str, country : Str, rating : U8 }

	Supplies : { id : Str, from : Surreal.Link(Supplier), to : Surreal.Link(Product), lead_days : U16, unit_cost : Dec, primary : Bool }

	BuysFrom : { id : Str, from : Surreal.Link(Supplier), to : Surreal.Link(Supplier), part : Str, lead : Surreal.Interval }

	PoLine : { product : Surreal.Link(Product), qty : U32 }

	PurchaseOrder : {
		id : Str,
		supplier : Surreal.Link(Supplier),
		warehouse : Surreal.Link(Warehouse),
		lines : List(PoLine),
		state : [Draft, Sent({ at : Surreal.Datetime }), Received({ at : Surreal.Datetime, short : U32 })],
		expected : Surreal.Date,
	}

	Vehicle : [Bike, Van({ plate : Str }), Truck({ plate : Str, axles : U8 })]

	Courier := { id : Str, name : Str, vehicle : Vehicle, home : Surreal.Link(Warehouse), backup ?: Surreal.Link(Courier) }.{
		encoder_for : _
		parser_for : _
	}

	Ping : { id : Surreal.TimeKey(Surreal.Id(Courier)), at : Surreal.Point, speed_kmh : F32, heading : U16 }

	Parcel : { weight_g : U32, label : Str }

	Shipment : { id : Str, order : Surreal.Link(Order), courier : Surreal.Link(Courier), picked : Surreal.Datetime, eta : Surreal.Datetime, delivered ?: Surreal.Datetime, parcels : List(Parcel) }

	# Read rows: an order with its customer, warehouse and outgoing edges; a
	# product with the suppliers that ship it.
	ShipsFromRead : { id : Str, from : Surreal.Link(Order), to : Surreal.Linked(Warehouse), km : F64, at : Surreal.Datetime }

	OrderRead : {
		id : Str,
		customer : Surreal.Linked(Customer),
		warehouse : Surreal.Linked(Warehouse),
		status : Status,
		deliver_to : Surreal.Point,
		created : Surreal.Datetime,
		promised : Surreal.Datetime,
		subtotal : Dec,
		weight_g : U32,
		km : F64,
		fee : Dec,
		note ?: Str,
		ships_from : Surreal.Out(ShipsFromRead),
	}

	SuppliesRead : { id : Str, from : Surreal.Linked(Supplier), to : Surreal.Link(Product), lead_days : U16, unit_cost : Dec, primary : Bool }

	ProductRead : {
		id : Str,
		sku : Str,
		name : Str,
		category : Category,
		weight_g : U32,
		price : Dec,
		cost : Dec,
		discontinued_at ?: Surreal.Datetime,
		tags : List(Str),
		supplies : Surreal.In(SuppliesRead),
	}

	RevenueKey : { warehouse : Surreal.Id(Warehouse), day : Surreal.Datetime }

	Revenue : { warehouse : Surreal.Id(Warehouse), day : Surreal.Datetime, orders : U64, revenue : Dec, fees : Dec, late : U64, mean_basket : F64 }

	# ------------------------------------------------------------- tables

	accounts : Surreal.Table(Account)
	accounts = Surreal.table("account")

	customers : Surreal.Table(Customer)
	customers = Surreal.table("customer")

	warehouses : Surreal.Table(Warehouse)
	warehouses = Surreal.table("warehouse")

	products : Surreal.Table(Product)
	products = Surreal.table("product")

	inventory : Surreal.Table(Inventory)
	inventory = Surreal.table("inventory")

	orders : Surreal.Table(Order)
	orders = Surreal.table("order")

	order_lines : Surreal.Table(OrderLine)
	order_lines = Surreal.table("order_line")

	ships_from : Surreal.Table(ShipsFrom)
	ships_from = Surreal.relation("ships_from", Model.orders, Model.warehouses)

	suppliers : Surreal.Table(Supplier)
	suppliers = Surreal.table("supplier")

	supplies : Surreal.Table(Supplies)
	supplies = Surreal.relation("supplies", Model.suppliers, Model.products)

	buys_from : Surreal.Table(BuysFrom)
	buys_from = Surreal.relation("buys_from", Model.suppliers, Model.suppliers)

	purchase_orders : Surreal.Table(PurchaseOrder)
	purchase_orders = Surreal.table("purchase_order")

	couriers : Surreal.Table(Courier)
	couriers = Surreal.table("courier")

	pings : Surreal.Table(Ping)
	pings = Surreal.table("ping")

	shipments : Surreal.Table(Shipment)
	shipments = Surreal.table("shipment")

	order_reads : Surreal.Table(OrderRead)
	order_reads = Surreal.table("order")

	product_reads : Surreal.Table(ProductRead)
	product_reads = Surreal.table("product")

	revenue_daily : Surreal.Table(Revenue)
	revenue_daily = Surreal.view("revenue_daily")

	access : Surreal.Access(SignUpVars, Credentials)
	access = Surreal.access("shopper")

	# -------------------------------------------------------------- rules

	## The fee for a parcel of `grams` driven `km`: a base, a rate per kg, and a far zone.
	shipping_fee : U32, F64 -> Dec
	shipping_fee = |grams, km| 3.5 + grams.to_dec() / 1000 * 0.8 + (if (km > 40.0) 2.5 else 0)

	fee_fn : Surreal.DbFn((U32, F64 -> Dec))
	fee_fn = Surreal.db_fn("shipping_fee", Model.shipping_fee)

	line_total : U16, Dec -> Dec
	line_total = |qty, price| qty.to_dec() * price

	line_total_fn : Surreal.DbFn((U16, Dec -> Dec))
	line_total_fn = Surreal.db_fn("line_total", Model.line_total)

	## An order delivered after its promise.
	delivered_late : Status, Surreal.Datetime -> Bool
	delivered_late = |status, promised| match status {
		Delivered(d) => d.at > promised
		_ => Bool.False
	}

	late_fn : Surreal.DbFn((Status, Surreal.Datetime -> Bool))
	late_fn = Surreal.db_fn("delivered_late", Model.delivered_late)

	is_open : Status -> Bool
	is_open = |status| match status {
		Placed | Packed(_) | Shipped(_) => Bool.True
		_ => Bool.False
	}

	counts_as_revenue : { status : Status, ..r } -> Bool
	counts_as_revenue = |o| match o.status {
		Cancelled(_) | Returned(_) => Bool.False
		_ => Bool.True
	}

	low_stock : { stock : I32, reorder_at : I32, ..r } -> Bool
	low_stock = |i| i.stock < i.reorder_at

	covers : { stock : I32, ..r }, U16 -> Bool
	covers = |i, qty| i.stock >= qty.to_i32()

	sellable : Product -> Bool
	sellable = |p| !p.?discontinued_at.is_ok() and p.price > 0

	category_label : Category -> Str
	category_label = |c| match c {
		Perishable(p) => "perishable, ${p.max_days.to_str()} days"
		Hazmat(h) => "hazmat class ${h.class}"
		Standard => "standard"
	}

	vehicle_capacity_kg : Vehicle -> U32
	vehicle_capacity_kg = |v| match v {
		Bike => 15
		Van(_) => 800
		Truck(t) => 4000 * t.axles.to_u32()
	}

	sane_status : Status -> Bool
	sane_status = |s| match s {
		Shipped(sh) => sh.carrier != "" and sh.tracking != ""
		Cancelled(c) => c.reason != ""
		Returned(r) => r.reason != ""
		_ => Bool.True
	}

	valid_email : Str -> Bool
	valid_email = |e| e.contains("@") and !e.starts_with("@") and !e.ends_with("@")

	sku_shape : Str -> Bool
	sku_shape = |s| s.starts_with("SKU-") and s.count_utf8_bytes() >= 8

	# ------------------------------------------------------------- schema

	account_def : Surreal.Defined
	account_def =
		Model.accounts.define()
			.assert(|a| a.email, Model.valid_email)
			.unique(|a| a.email)
			.created_now(|a| a.opened)
			.deny_field(|a| a.pass, [Select])
			.permit([Select, Update], |a| Model.accounts.id(a.id) == Model.accounts.auth())
			.done()

	customer_def : Surreal.Defined
	customer_def =
		Model.customers.define()
			.unique(|c| c.account)
			.index(|c| c.address.city)
			.assert_each(|c| c.tags, |t| t != "" and !t.contains(","))
			.on_delete(Model.accounts, Cascade)
			.on_delete_at(|c| c.?referred_by, Unset)
			.created_now(|c| c.joined)
			.readonly(|c| c.account)
			.comment(|c| c.tier, "0 retail, 1 to 3 business tiers")
			.permit([Select, Update], |c| c.account.id() == Model.accounts.auth())
			.permit_full([Create])
			.permit_field(|c| c.tier, [Create, Update], |_| Surreal.Auth.access() != "shopper")
			.done()

	warehouse_def : Surreal.Defined
	warehouse_def =
		Model.warehouses.define()
			.check("opens before it closes", |w| w.opens < w.closes)
			.assert(|w| w.dock_doors, |d| d > 0)
			.permit_full([Select])
			.done()

	product_def : Surreal.Defined
	product_def =
		Model.products.define()
			.unique(|p| p.sku)
			.assert(|p| p.sku, Model.sku_shape)
			.check("priced above cost", |p| p.price >= p.cost)
			.assert(
				|p| p.category,
				|c| match c {
					Perishable(x) => x.max_days > 0
					Hazmat(h) => h.class != ""
					Standard => Bool.True
				},
			)
			.index(|p| p.category)
			.deny_field(|p| p.cost, [Select])
			.permit_full([Select])
			.done()

	inventory_def : Surreal.Defined
	inventory_def =
		Model.inventory.define()
			.unique(|i| { warehouse: i.warehouse, product: i.product })
			.assert(|i| i.stock, |s| s >= 0)
			.assert(|i| i.reorder_at, |r| r >= 0)
			.computed(|i| i.low, Model.low_stock)
			.on_delete(Model.warehouses, Cascade)
			.on_delete(Model.products, Cascade)
			.default(|i| i.reorder_at, 10)
			.done()

	order_def : Surreal.Defined
	order_def =
		Model.orders.define()
			.created_now(|o| o.created)
			.readonly(|o| o.customer)
			.assert(|o| o.status, Model.sane_status)
			.check("promised after created", |o| o.promised > o.created)
			.computed(|o| o.fee, |o| Model.fee_fn.call2(o.weight_g, o.km))
			.index(|o| o.status)
			.on_delete(Model.customers, Cascade)
			.on_delete(Model.warehouses, Reject)
			.permit([Select], |o| o.customer.get().account.id() == Model.accounts.auth())
			.done()

	order_line_def : Surreal.Defined
	order_line_def =
		Model.order_lines.define()
			.unique(|l| { order: l.order, product: l.product })
			.assert(|l| l.qty, |q| q > 0)
			.computed(|l| l.total, |l| Model.line_total_fn.call2(l.qty, l.unit_price))
			.on_delete(Model.orders, Cascade)
			.on_delete(Model.products, Reject)
			.permit([Select], |l| l.order.get().customer.get().account.id() == Model.accounts.auth())
			.done()

	ships_from_def : Surreal.Defined
	ships_from_def = Model.ships_from.define().unique(|e| { from: e.from, to: e.to }).assert(|e| e.km, |k| k >= 0.0).done()

	supplier_def : Surreal.Defined
	supplier_def = Model.suppliers.define().assert(|s| s.rating, |r| r <= 5).done()

	supplies_def : Surreal.Defined
	supplies_def = Model.supplies.define().unique(|e| { from: e.from, to: e.to }).check("costs something", |e| e.unit_cost > 0).done()

	buys_from_def : Surreal.Defined
	buys_from_def = Model.buys_from.define().check("no self supply", |e| e.from.id() != e.to.id()).done()

	purchase_order_def : Surreal.Defined
	purchase_order_def =
		Model.purchase_orders.define()
			.assert_each(|p| p.lines, |l| l.qty > 0)
			.on_delete(Model.warehouses, Cascade)
			.on_delete_at(|p| p.lines.map(|l| l.product), Ignore)
			.done()

	courier_def : Surreal.Defined
	courier_def = Model.couriers.define().on_delete(Model.warehouses, Reject).on_delete_at(|c| c.?backup, Unset).done()

	ping_def : Surreal.Defined
	ping_def = Model.pings.define().changefeed(Surreal.Time.days(3)).assert(|p| p.heading, |h| h < 360).done()

	shipment_def : Surreal.Defined
	shipment_def =
		Model.shipments.define()
			.unique(|s| s.order)
			.check("eta after pickup", |s| s.eta > s.picked)
			.on_delete(Model.orders, Cascade)
			.on_delete(Model.couriers, Reject)
			.done()

	revenue_key : Order -> RevenueKey
	revenue_key = |o| { warehouse: o.warehouse.id(), day: Surreal.Time.floor(o.created, Surreal.Time.days(1)) }

	revenue_line : RevenueKey, List(Order) -> Revenue
	revenue_line = |k, rows| {
		warehouse: k.warehouse,
		day: k.day,
		orders: rows.len(),
		revenue: rows.map(|o| o.subtotal).sum(),
		fees: rows.map(|o| o.fee).sum(),
		late: rows.keep_if(|o| Model.late_fn.call2(o.status, o.promised)).len(),
		mean_basket: Surreal.Math.mean_dec(rows.map(|o| o.subtotal)),
	}

	revenue_def : Surreal.Defined
	revenue_def = Model.revenue_daily.define_as(Surreal.from(Model.orders).filter(Model.counts_as_revenue).group_by(Model.revenue_key), Model.revenue_line).done()

	access_def : Surreal.Defined
	access_def =
		Model.access.define(
			Model.accounts,
			|v| { email: v.email, pass: Surreal.Hash.argon2(v.pass), name: v.name, opened: Surreal.Time.now() },
			|v, a| a.email == v.email and Surreal.Hash.argon2_matches(a.pass, v.pass),
		)
			.token_for(Surreal.Time.hours(2))
			.session_for(Surreal.Time.days(1))
			.done()

	defs : List(Surreal.Defined)
	defs = [
		Surreal.function(|_| Model.fee_fn),
		Surreal.function(|_| Model.line_total_fn),
		Surreal.function(|_| Model.late_fn),
		Model.account_def,
		Model.customer_def,
		Model.warehouse_def,
		Model.product_def,
		Model.inventory_def,
		Model.order_def,
		Model.order_line_def,
		Model.ships_from_def,
		Model.supplier_def,
		Model.supplies_def,
		Model.buys_from_def,
		Model.purchase_order_def,
		Model.courier_def,
		Model.ping_def,
		Model.shipment_def,
		Model.revenue_def,
		Model.order_reads.define_read(),
		Model.product_reads.define_read(),
		Model.access_def,
	]
}
