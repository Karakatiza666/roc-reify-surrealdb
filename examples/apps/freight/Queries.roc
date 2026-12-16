import surreal.Surreal
import Model exposing [BuysFrom, Category, Inventory, Order, OrderLine, Ping, Product, Status, Supplies]

# The reads of the API. Each one is a function from the request values to a
# Prepared, so the clauses capture those values as statement slots.
Queries :: {}.{
	OrderCard : { id : Str, status : Str, created : Surreal.Datetime, subtotal : Dec, fee : Dec, warehouse : Str, lines : U64 }

	CatalogParams : { category : Str, q : Str, max_price : Dec, max_fee : Dec }

	CatalogItem : { id : Str, sku : Str, name : Str, category : Str, price : Dec, fee_nearby : Dec, tags : List(Str), suppliers : U64, on_hand : I64 }

	LineView : { product : Str, qty : U16, total : Dec }

	LegView : { warehouse : Str, km : F64 }

	OrderDetail : { id : Str, customer : Str, city : Str, referrer : Str, warehouse : Str, status : Str, open : Bool, legs : List(LegView), lines : List(LineView), note : Str }

	Route : { id : Str, name : Str, km : F64, doors : U8, stock : I32 }

	TrackSlot : { slot : Surreal.Datetime, pings : U64, mean_speed : F64 }

	TrackPoint : { at : Surreal.Datetime, lon : F64, lat : F64, from_home : F64, fast : Bool }

	RevenueRow : { warehouse : Str, day : Surreal.Datetime, orders : U64, revenue : Dec, fees : Dec, late : U64 }

	TopCustomer : { customer : Str, city : Str, orders : U64, spent : Dec }

	Stockout : { sku : Str, name : Str, low_sites : U64, waiting_qty : I64, suppliers : List(Str) }

	LateOrder : { id : Str, customer : Str, promised : Str, hours_late : I64, delivered_late : Bool }

	SupplyChain : { name : Str, direct : List(Str), upstream : List(Str), second_tier : List(Str), countries : List(Str) }

	Totals : { orders : U64, revenue : Dec, fees : Dec, mean_km : F64, late : U64 }

	LowStock : { warehouse : Str, sku : Str, stock : I32, reorder_at : I32 }

	# ------------------------------------------------------------ helpers

	status_label : Status -> Str
	status_label = |s| match s {
		Placed => "placed"
		Packed(_) => "packed"
		Shipped(sh) => "shipped by ${sh.carrier} (${sh.tracking})"
		Delivered(d) => "delivered, signed by ${d.?signed_by ?? "nobody"}"
		Cancelled(c) => "cancelled: ${c.reason}"
		Returned(r) => "returned: ${r.reason}"
	}

	category_key : Category -> Str
	category_key = |c| match c {
		Perishable(_) => "perishable"
		Hazmat(_) => "hazmat"
		Standard => "standard"
	}

	in_category : { category : Str, ..p }, { category : Category, ..r } -> Bool
	in_category = |p, prod| p.category == "" or Queries.category_key(prod.category) == p.category

	matches_text : { q : Str, ..p }, { name : Str, tags : List(Str), ..r } -> Bool
	matches_text = |p, prod| p.q == "" or prod.name.with_ascii_lowercased().contains(p.q.with_ascii_lowercased()) or prod.tags.contains(p.q) or Surreal.Text.similarity_jaro_winkler(prod.name, p.q) > 0.92

	lines_of : List(OrderLine), Str -> List(OrderLine)
	lines_of = |rows, key| rows.keep_if(|l| l.order.id() == Model.orders.id(key))

	stock_of : List(Inventory), Str -> List(Inventory)
	stock_of = |rows, key| rows.keep_if(|i| i.product.id() == Model.products.id(key))

	primary_names : List(Supplies) -> List(Str)
	primary_names = |edges| edges.keep_if(|e| e.primary).map(|e| e.from.get().name)

	upstream_of : List(Supplies) -> List(BuysFrom)
	upstream_of = |edges| edges.join_map(|e| Model.buys_from.edges_from(e.from.get()))

	by_newest : Surreal.Selected(p, { created : Surreal.Datetime, ..r }) -> Surreal.Selected(p, { created : Surreal.Datetime, ..r })
	by_newest = |s| s.order_by(|r| r.created, Desc)

	since : Surreal.Query({ since : Surreal.Datetime, ..p }, { created : Surreal.Datetime, ..r }) -> Surreal.Query({ since : Surreal.Datetime, ..p }, { created : Surreal.Datetime, ..r })
	since = |q| q.filter_by(|p, o| o.created >= p.since)

	order_card : Order -> OrderCard
	order_card = |o| {
		id: o.id,
		status: Queries.status_label(o.status),
		created: o.created,
		subtotal: o.subtotal,
		fee: o.fee,
		warehouse: o.warehouse.get().name,
		lines: Queries.lines_of(Model.order_lines.rows(), o.id).len(),
	}

	# ------------------------------------------------------------ queries

	## The orders of the signed in customer, newest first, one page.
	my_orders : U64, U64 -> Surreal.Prepared(List(OrderCard))
	my_orders = |skip, size|
		Queries.by_newest(Surreal.from(Model.orders).filter(|o| o.customer.get().account.id() == Model.accounts.auth()).select(Queries.order_card))
			.start(skip)
			.limit(size)
			.ready()

	catalog : CatalogParams, U64, U64 -> Surreal.Prepared(List(CatalogItem))
	catalog = |params, skip, size|
		Surreal.from(Model.products)
			.filter(Model.sellable)
			# WORKAROUND(analysis/repro/freight_capture_binding.roc): the request is a captured record, not `prepare(params)`, beside a captured page.
			.filter(|prod| Queries.in_category(params, prod) and Queries.matches_text(params, prod))
			.filter(|prod| prod.price <= params.max_price and Model.fee_fn.call2(prod.weight_g, 10.0) <= params.max_fee)
			.select(
				|prod| {
					id: prod.id,
					sku: prod.sku,
					name: prod.name,
					category: Model.category_label(prod.category),
					price: prod.price,
					fee_nearby: Model.fee_fn.call2(prod.weight_g, 10.0),
					tags: Surreal.Array.distinct(prod.tags),
					suppliers: Model.supplies.edges_to(prod).len(),
					on_hand: Queries.stock_of(Model.inventory.rows(), prod.id).map(|i| i.stock.to_i64()).sum(),
				},
			)
			.order_by(|r| r.price, Asc)
			.start(skip)
			.limit(size)
			.ready()

	order_detail : Str -> Surreal.Prepared(Try(OrderDetail, [NotFound]))
	order_detail = |key|
		Model.order_reads.at(Model.order_reads.id(key))
			.select(
				|o| {
					id: o.id,
					customer: o.customer.name,
					city: o.customer.address.city,
					referrer: o.customer.?referred_by.map_ok(|r| r.get().name) ?? "-",
					warehouse: o.warehouse.name,
					status: Queries.status_label(o.status),
					open: Model.is_open(o.status),
					legs: o.ships_from.list().map(|e| { warehouse: e.to.name, km: e.km }),
					lines: Queries.lines_of(Model.order_lines.rows(), o.id).map(|l| { product: l.product.get().name, qty: l.qty, total: l.total }),
					note: o.?note ?? "",
				},
			)
			.ready_one()

	## The warehouses whose area holds the point and that stock `qty` of the
	## product, nearest first.
	route : Surreal.Point, Str, U16 -> Surreal.Prepared(List(Route))
	route = |here, product, qty|
		Surreal.from(Model.warehouses)
			# WORKAROUND(analysis/repro/freight_capture_binding.roc): captured values, not `prepare`, since the projection captures `here`.
			.filter(|w| Surreal.Geo.inside(here.to_geometry(), w.area.to_geometry()))
			.filter(|w| Model.inventory.rows().any(|i| i.warehouse.id() == Model.warehouses.id(w.id) and i.product.id() == Model.products.id(product) and Model.covers(i, qty)))
			.select(
				|w| {
					id: w.id,
					name: w.name,
					km: Surreal.Geo.distance(w.location, here) / 1000.0,
					doors: w.dock_doors,
					stock: Model.inventory.rows().keep_if(|i| i.warehouse.id() == Model.warehouses.id(w.id)).map(|i| i.stock).first() ?? 0,
				},
			)
			.order_by(|r| r.km, Asc)
			.ready()

	track : Str, Surreal.Datetime, Surreal.Datetime -> Surreal.Prepared(List(TrackSlot))
	track = |courier, from, to|
		Surreal.from(Model.pings)
			.between(Model.couriers.id(courier), from, to)
			.filter(|p| p.speed_kmh > 0.5)
			.group_by(|p| { slot: Surreal.Time.floor(p.id.time(), Surreal.Time.mins(5)) })
			.aggregate(|k, rows| { slot: k.slot, pings: rows.len(), mean_speed: Surreal.Math.mean(rows.map(|r| r.speed_kmh.to_f64())) })
			.order_by(|r| r.slot, Asc)
			.ready()

	track_points : Str, Surreal.Datetime, Surreal.Datetime, Surreal.Point -> Surreal.Prepared(List(TrackPoint))
	track_points = |courier, from, to, home|
		Surreal.from(Model.pings)
			# WORKAROUND(analysis/repro/freight_capture_binding.roc): a key filter, not `between`, since the projection captures `home`.
			.filter(|p| p.id.series() == Model.couriers.id(courier) and p.id.time() >= from and p.id.time() < to)
			.select(|p| { at: p.id.time(), lon: p.at.lon(), lat: p.at.lat(), from_home: Surreal.Geo.distance(p.at, home), fast: p.speed_kmh > 90.0 })
			.order_by(|r| r.at, Asc)
			.ready()

	revenue : Surreal.Datetime, U64 -> Surreal.Prepared(List(RevenueRow))
	revenue = |from, size|
		Surreal.from(Model.revenue_daily)
			.filter(|r| r.day >= from)
			.select(|r| { warehouse: r.warehouse.key(), day: r.day, orders: r.orders, revenue: r.revenue, fees: r.fees, late: r.late })
			.order_by(|r| r.day, Desc)
			.limit(size)
			.ready()

	top_customers : Surreal.Datetime, Dec -> Surreal.Prepared(List(TopCustomer))
	top_customers = |from, least|
		Queries.since(Surreal.from(Model.orders))
			.filter(Model.counts_as_revenue)
			.group_by(|o| { customer: o.customer.get().name, city: o.customer.get().address.city })
			.aggregate(|k, rows| { customer: k.customer, city: k.city, orders: rows.len(), spent: rows.map(|o| o.subtotal).sum() })
			.filter(|r| r.orders >= 2)
			.query()
			.filter_by(|p, r| r.spent >= p.least)
			.select(|r| r)
			.order_by(|r| r.spent, Desc)
			# WORKAROUND(analysis/repro/freight_capture_binding.roc): a fixed page, since `prepare(params)` refuses a captured limit.
			.limit(25)
			.prepare({ since: from, least })

	stockouts : Surreal.Prepared(List(Stockout))
	stockouts =
		Surreal.from(Model.products)
			.filter(Model.sellable)
			.filter(|p| !Model.inventory.rows().any(|i| i.product.id() == Model.products.id(p.id) and i.stock > 0))
			.select(
				|p| {
					sku: p.sku,
					name: p.name,
					low_sites: Model.inventory.rows().count_if(|i| i.product.id() == Model.products.id(p.id) and i.low),
					waiting_qty: Model.order_lines.rows().keep_if(|l| l.product.id() == Model.products.id(p.id) and Model.is_open(l.order.get().status)).map(|l| l.qty.to_i64()).sum(),
					suppliers: Queries.primary_names(Model.supplies.edges_to(p)),
				},
			)
			.ready()

	late : U64 -> Surreal.Prepared(List(LateOrder))
	late = |size|
		Surreal.from(Model.orders)
			.filter(|o| Model.late_fn.call2(o.status, o.promised) or (Model.is_open(o.status) and o.promised < Surreal.Time.now()))
			.select(
				|o| {
					id: o.id,
					customer: o.customer.get().name,
					promised: Surreal.Time.format(o.promised, "%Y-%m-%d %H:%M"),
					hours_late: (Surreal.Time.unix(Surreal.Time.now()) - Surreal.Time.unix(o.promised)) // 3600,
					delivered_late: Model.late_fn.call2(o.status, o.promised),
				},
			)
			.order_by(|r| r.hours_late, Desc)
			.limit(size)
			.ready()

	supply_chain : Str -> Surreal.Prepared(List(SupplyChain))
	supply_chain = |key|
		Surreal.from(Model.products)
			.filter(|p| p.id == key)
			.select(
				|p| {
					name: p.name,
					direct: Queries.primary_names(Model.supplies.edges_to(p)),
					upstream: Queries.upstream_of(Model.supplies.edges_to(p)).map(|e| e.to.get().name),
					# WORKAROUND(analysis/repro/freight_twin_edge_path.roc): the last map differs from the one of `upstream`.
					second_tier: Queries.upstream_of(Model.supplies.edges_to(p)).join_map(|e| Model.buys_from.edges_from(e.to.get())).keep_if(|e| e.part != "").map(|e| "${e.to.get().name}: ${e.part}"),
					countries: Surreal.Array.distinct(Queries.upstream_of(Model.supplies.edges_to(p)).map(|e| e.to.get().country)),
				},
			)
			.ready()

	lead_times : Str -> Surreal.Prepared(Try({ name : Str, suppliers : List(Str), fastest : U16 }, [NotFound]))
	lead_times = |key|
		Model.product_reads.at(Model.product_reads.id(key))
			.select(|p| { name: p.name, suppliers: p.supplies.list().map(|e| e.from.name), fastest: p.supplies.list().map(|e| e.lead_days).min() ?? 0 })
			.ready_one()

	totals : Surreal.Datetime -> Surreal.Prepared(Totals)
	totals = |from|
		Queries.since(Surreal.from(Model.orders))
			.filter(Model.counts_as_revenue)
			.totals(
				|rows| {
					orders: rows.len(),
					revenue: rows.map(|o| o.subtotal).sum(),
					fees: rows.map(|o| o.fee).sum(),
					mean_km: Surreal.Math.mean(rows.map(|o| o.km)),
					late: rows.keep_if(|o| Model.late_fn.call2(o.status, o.promised)).len(),
				},
			)
			.prepare({ since: from })

	open_orders : Surreal.Prepared(List(OrderCard))
	open_orders = Queries.by_newest(Surreal.from(Model.orders).filter(|o| Model.is_open(o.status)).select(Queries.order_card)).limit(50).ready()

	low_stock : Surreal.Prepared(List(LowStock))
	low_stock =
		Surreal.from(Model.inventory)
			.filter(Model.low_stock)
			.select(|i| { warehouse: i.warehouse.get().name, sku: i.product.get().sku, stock: i.stock, reorder_at: i.reorder_at })
			.order_by(|r| r.stock, Asc)
			.limit(20)
			.ready()

	busy_couriers : Surreal.Prepared(List({ name : Str, capacity_kg : U32, shipments : U64 }))
	busy_couriers =
		Surreal.from(Model.couriers)
			.select(|c| { name: c.name, capacity_kg: Model.vehicle_capacity_kg(c.vehicle), shipments: Model.shipments.rows().count_if(|s| s.courier.id() == Model.couriers.id(c.id) and !s.?delivered.is_ok()) })
			.filter(|r| r.shipments > 0)
			.ready()

	account_key : Surreal.Prepared(List(Str))
	account_key = Surreal.from(Model.accounts).filter(|a| Model.accounts.id(a.id) == Model.accounts.auth()).select_value(|a| a.id).ready()

	warehouse_load : Surreal.Prepared(List({ name : Str, legs : U64, far : U64 }))
	warehouse_load = Surreal.from(Model.warehouses).incoming(Model.ships_from).select(|(w, legs)| { name: w.name, legs: legs.len(), far: legs.keep_if(|e| e.km > 40.0).len() }).ready()

	supplier_reach : Surreal.Prepared(List({ name : Str, products : U64, primary : U64, buyers : List(Str) }))
	supplier_reach =
		Surreal.from(Model.suppliers)
			.outgoing(Model.supplies)
			.and_incoming(Model.buys_from)
			.filter(|(_s, sold, _b)| sold.len() > 0)
			.select(|(s, sold, bought)| { name: s.name, products: sold.len(), primary: sold.keep_if(|e| e.primary).len(), buyers: bought.map(|e| e.from.get().name) })
			.ready()

	## Every field of the open shipments, with each courier row in place of its link.
	raw_open_shipments : Try(Str, [SurrealErr(Surreal.Error)])
	raw_open_shipments = Surreal.Unchecked.fetch(Surreal.Unchecked.select_star(Surreal.from(Model.shipments).filter(|s| !s.?delivered.is_ok())), "courier").to_surql()
}
