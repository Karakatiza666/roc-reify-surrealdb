# Freight: the HTTP API of a regional fulfilment company, on basic-webserver.
# Customers sign up and order; an order goes to the nearest warehouse whose
# service area holds the delivery point and that stocks every line. Couriers
# ping their position, dispatch ships, customers cancel and return, finance
# reads revenue, top customers, stock-outs and late orders. Each request opens
# its own SurrealDB session; FREIGHT_HTTP=1 picks HTTP over the WebSocket.
app [Context, program] {
	bws_ws: "https://github.com/Karakatiza666/roc-basic-webserver-websocket/releases/download/0.0.4/CVdw532jo8EfTqYFZjfGismeWHjfuVPTfj6ofaKGcAmU.tar.zst",
	cbor: "https://github.com/Karakatiza666/roc-cbor/releases/download/0.6.1/CQgMCaiRV5p3V7ZfgUWCcS9Txk7ZszeWkGDUhKCrnruK.tar.zst",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/roc-lang/basic-webserver/releases/download/0.22.0/BM2BUXA8mwbcoKPUfRV8cLtsUdnsSBPwjNLPRUJQAQ7Q.tar.zst",
	surreal: "../../../src/main.roc",
}

import pf.Server
import pf.Http
import pf.Env
import pf.UnixTime
import http.Request
import http.Response
import bws_ws.WsClient
import surreal.Surreal
import Model exposing [OrderLine]
import Queries
import Writes
import "db/schema.surql" as snapshot : Str
import "db/migrations/0001_init.surql" as m0001_init : Str
import "db/migrations/0002_restock_event.surql" as m0002_restock_event : Str

# ------------------------------------------------------------ sessions

Context : { http : Bool, scope : { ns : Str, db : Str }, url : Str }

http_client : Surreal.HttpClient
http_client = {
	post!: |post| {
		request = post.headers.fold(Request.from_method(POST).with_uri(post.uri).with_body(post.body), |r, h| r.add_header(h.name, h.value))
		response = Http.send!(request).map_err(|e| "post to SurrealDB: ${Str.inspect(e)}")?
		Ok({ status: response.status(), body: response.body() })
	},
}

transport : Context -> Surreal.Transport
transport = |ctx| if (ctx.http) Surreal.Transport.http(http_client, "http://${ctx.url}") else Surreal.Transport.websocket(WsClient.connect, WsClient.ops, "ws://${ctx.url}")

root : Context -> Surreal.Login
root = |ctx| Root({ ns: ctx.scope.ns, db: ctx.scope.db, user: "root", pass: "root" })

## A session that reads `Unique` errors with their fields.
open! : Context, Surreal.Login => Try(Surreal.Session, [SurrealErr(Surreal.Error)])
open! = |ctx, login| Surreal.Session.open!(transport(ctx), login).map_ok(|s| s.knowing(Model.defs))

migrations : Try(List(Surreal.Migration), [SurrealErr(Surreal.Error)])
migrations = [("0001_init", m0001_init), ("0002_restock_event", m0002_restock_event)].map_try(|(name, surql)| Surreal.migration(name, surql))

expect Surreal.check(snapshot, Model.defs).is_ok()
expect migrations.is_ok()

# ------------------------------------------------------------ errors

server_status : Surreal.ServerError -> U16
server_status = |e| match e {
	Exists(_) | Unique(_) | Index(_) | Conflict(_) => 409
	NotFound(_) => 404
	Assert(_) | Check(_) | Type(_) => 422
	Referenced(_) => 409
	Denied(_) => 401
	Parse(_) | Invalid(_) => 400
	Timeout(_) => 504
	Thrown(_) => 422
	Other(_) => 500
}

status_of : Surreal.Error -> U16
status_of = |e| match e {
	Unsupported(_) | BadSchema(_) => 500
	Server(se) => server_status(se)
	Aborted({ error, .. }) => server_status(error)
	Decode(_) | Wire(_) => 502
	Transport(_) | WebSocket(_) => 503
	Migration({ problem, .. }) =>
		match problem {
			Level(_) => 503
			Changed | OutOfOrder | Edit | Text(_) | Legacy | Unplanned(_) => 500
		}
}

why : Surreal.Error -> Str
why = |e| match e {
	Server(Unique({ table, fields, .. })) => "${table}: ${Str.join_with(fields, ", ")} is taken"
	Server(Assert({ field, value, .. })) => "${field} cannot be ${value}"
	Aborted({ at, error }) => "step ${at.to_str()} failed: ${error.message()}"
	Server(se) => se.message()
	Unsupported(t) | BadSchema(t) | Wire(t) | Transport(t) => t
	Decode({ path, message }) => "${path}: ${message}"
	WebSocket(w) => Str.inspect(w)
	Migration({ name, problem }) => "${name}: ${Str.inspect(problem)}"
}

Fail : [SurrealErr(Surreal.Error), BadRequest(Str), NoToken, NotFound]

fail : Fail -> Response.Response
fail = |f| match f {
	SurrealErr(e) => text(status_of(e), why(e))
	BadRequest(t) => text(400, t)
	NoToken => text(401, "sign in first")
	NotFound => text(404, "no such record")
}

text : U16, Str -> Response.Response
text = |status, body| Response.from_status(status).add_header("Content-Type", "text/plain; charset=utf-8").with_body("${body}\n".to_utf8())

json_try : Try(Str, _) -> Response.Response
json_try = |encoded| match encoded {
	Ok(body) => Response.from_status(200).add_header("Content-Type", "application/json").with_body(body.to_utf8())
	Err(e) => text(500, "not JSON: ${Str.inspect(e)}")
}

# ------------------------------------------------------------ requests

Params : List((Str, Str))

params_of : [Absent, Present(Str)] -> Params
params_of = |q| match q {
	Present(raw) =>
		raw.split_on("&").keep_oks(
			|pair| match pair.split_on("=") {
				[k, v] => Ok((k, v.replace_each("+", " ")))
				_ => Err(NoValue)
			},
		)
	Absent => []
}

param : Params, Str -> Str
param = |ps, name| ps.find_first(|(k, _)| k == name).map_ok(|(_, v)| v) ?? ""

num : Params, Str, U64 -> U64
num = |ps, name, fallback| U64.from_str(param(ps, name)) ?? fallback

dec : Params, Str, Dec -> Dec
dec = |ps, name, fallback| Dec.from_str(param(ps, name)) ?? fallback

time : Params, Str -> Try(Surreal.Datetime, Fail)
time = |ps, name| Surreal.datetime(param(ps, name)).map_err(|_| BadRequest("`${name}` is a UTC time such as 2026-11-01T00:00:00Z"))

point : Params -> Try(Surreal.Point, Fail)
point = |ps| match (F64.from_str(param(ps, "lon")), F64.from_str(param(ps, "lat"))) {
	(Ok(lon), Ok(lat)) => Ok(Surreal.point(lon, lat))
	_ => Err(BadRequest("give `lon` and `lat`"))
}

now! : () => Surreal.Datetime
now! = || Surreal.Datetime.from_unix_nanos(UnixTime.now!().nanos_since_epoch()) ?? crash "the clock is in range"

body! : Server.Request => Try(a, Fail) where [a.Encoding.Json.Parseable([InvalidJson(Str)])]
body! = |request| {
	bytes = request.body().with_limit(256 * 1024).read_all!().map_err(|_| BadRequest("unreadable body"))?
	raw = Str.from_utf8(bytes).map_err(|_| BadRequest("the body is not UTF-8"))?
	Encoding.Json.parse(raw).map_err(|InvalidJson(at)| BadRequest("bad JSON at ${at}"))
}

bearer : Server.Request -> Try(Surreal.Login, Fail)
bearer = |request| match request.headers().find_first(|h| h.name.caseless_ascii_equals("authorization")) {
	Ok(h) =>
		match h.value.drop_prefix("Bearer ").trim() {
			"" => Err(NoToken)
			t => Ok(Token(t))
		}
	Err(_) => Err(NoToken)
}

## The result of one statement on a session of its own.
once! : Context, Surreal.Login, Surreal.Prepared(out) => Try(out, Fail)
once! = |ctx, login, prepared| {
	built = prepared.checked()?
	session = open!(ctx, login)?
	session.run!(built).result.map_err(|e| e)
}

found : Try(Try(a, [NotFound]), Fail) -> Try(a, Fail)
found = |t| match t {
	Ok(Ok(a)) => Ok(a)
	Ok(Err(NotFound)) => Err(NotFound)
	Err(e) => Err(e)
}

# ------------------------------------------------------------ bodies

SignUpBody : { email : Str, pass : Str, name : Str, phone : Str, line : Str, city : Str, zip ?: Str, lon : F64, lat : F64, tags : List(Str) }

OrderBody : { customer : Str, lon : F64, lat : F64, promised : Str, note ?: Str, lines : List({ product : Str, qty : U16 }) }

ShipBody : { courier : Str, carrier : Str, tracking : Str, eta : Str, parcels : List({ weight_g : U32, label : Str }) }

PingBody : { lon : F64, lat : F64, speed : F32, heading : U16 }

Priced : { id : Str, price : Dec, weight_g : U32 }

wanted_product : { keys : List(Str) }, Model.Product -> Bool
wanted_product = |p, prod| p.keys.contains(prod.id) and Model.sellable(prod)

prices : List(Str) -> Surreal.Prepared(List(Priced))
prices = |keys| Surreal.from(Model.products).filter_by(wanted_product).select(|prod| { id: prod.id, price: prod.price, weight_g: prod.weight_g }).prepare({ keys: keys })

priced_lines : List({ product : Str, qty : U16 }), List(Priced) -> Try(List(Writes.LineIn), Fail)
priced_lines = |wanted, known|
	wanted.map_try(
		|w| match known.find_first(|k| k.id == w.product) {
			Ok(k) => Ok({ product: w.product, qty: w.qty, unit_price: k.price, weight_g: k.weight_g })
			Err(_) => Err(BadRequest("`${w.product}` is not for sale"))
		},
	)

po_of : { supplier : Str, warehouse : Str, lines : List({ product : Str, qty : U32 }), expected : Str }, Surreal.Datetime -> Try(Writes.NewPo, Fail)
po_of = |d, at| {
	expected = Surreal.date(d.expected).map_err(|_| BadRequest("`expected` is a date such as 2026-12-24"))?
	Ok({ supplier: Model.suppliers.link(d.supplier), warehouse: Model.warehouses.link(d.warehouse), lines: d.lines.map(|l| { product: Model.products.link(l.product), qty: l.qty }), state: Sent({ at: at }), expected })
}

# ------------------------------------------------------------ handlers

signup! : Context, SignUpBody => Try(Response.Response, Fail)
signup! = |ctx, b| {
	session = open!(ctx, Model.access.sign_up(ctx.scope, { email: b.email, pass: b.pass, name: b.name }))?
	token = session.token().map_err(|_| NoToken)?
	keyed = session.run!(Queries.account_key)
	key = keyed.result?.first().map_err(|_| NoToken)?
	address : Model.Address
	address = match b.?zip {
		Ok(zip) => { line: b.line, city: b.city, zip, at: Surreal.point(b.lon, b.lat) }
		Err(_) => { line: b.line, city: b.city, at: Surreal.point(b.lon, b.lat) }
	}
	made = keyed.session.run!(Writes.new_customer({ account: Model.accounts.link(key), name: b.name, phone: b.phone, address, tags: b.tags, joined: now!() })).result?
	match made {
		[c, ..] => Ok(text(201, "customer ${c.id.key()}\ntoken ${token}"))
		[] => Err(NotFound)
	}
}

signin! : Context, Model.Credentials => Try(Response.Response, Fail)
signin! = |ctx, b| {
	session = open!(ctx, Model.access.sign_in(ctx.scope, b))?
	Ok(text(200, session.token().map_err(|_| NoToken)?))
}

card_line : Queries.OrderCard -> Str
card_line = |c| "${c.id}\t${c.status}\t${Str.inspect(c.created)}\t${c.subtotal.to_str()} + ${c.fee.to_str()}\t${c.warehouse}\t${c.lines.to_str()} lines"

place! : Context, OrderBody => Try(Response.Response, Fail)
place! = |ctx, b| {
	session = open!(ctx, root(ctx))?
	known = session.run!(prices(b.lines.map(|l| l.product)))
	lines = priced_lines(b.lines, known.result?)?
	first = lines.first().map_err(|_| BadRequest("an order has lines"))?
	here = Surreal.point(b.lon, b.lat)
	promised = Surreal.datetime(b.promised).map_err(|_| BadRequest("`promised` is a UTC time"))?
	routed = known.session.run!(Queries.route(here, first.product, first.qty))
	nearest = routed.result?.first().map_err(|_| BadRequest("no warehouse serves this point with stock"))?
	order = {
		customer: Model.customers.link(b.customer),
		warehouse: Model.warehouses.link(nearest.id),
		status: Placed,
		deliver_to: here,
		created: now!(),
		promised,
		subtotal: Writes.subtotal(lines),
		weight_g: Writes.weight(lines),
		km: nearest.km,
		fee: 0,
		note: b.?note ?? "",
	}
	made = routed.session.run!(Writes.new_order(order))
	key = made.result?.first().map_err(|_| NotFound)?.id.key()
	filled = made.session.run!(Writes.fill(key, nearest.id, nearest.km, now!(), lines)).result?
	((stored, taken), _) = filled
	Ok(text(201, "order ${key}: ${stored.len().to_str()} lines from ${nearest.name}, ${taken.len().to_str()} stock rows taken"))
}

return! : Context, Str, Str => Try(Response.Response, Fail)
return! = |ctx, key, reason| {
	session = open!(ctx, root(ctx))?
	marked = session.run!(Writes.mark_returned(key, reason, now!()))
	order = marked.result?.first().map_err(|_| NotFound)?
	lines = marked.session.run!(Writes.lines_of_order(key))
	back = lines.session.run!(Writes.give_back(order.warehouse.id().key(), lines.result?)).result?
	Ok(text(200, "returned ${key}: ${back.len().to_str()} lines restocked"))
}

ship! : Context, Str, ShipBody => Try(Response.Response, Fail)
ship! = |ctx, key, b| {
	eta = Surreal.datetime(b.eta).map_err(|_| BadRequest("`eta` is a UTC time"))?
	shipment : Model.Shipment
	shipment = { id: key, order: Model.orders.link(key), courier: Model.couriers.link(b.courier), picked: now!(), eta, parcels: b.parcels }
	(made, _) = once!(ctx, root(ctx), Writes.ship(shipment, b.carrier, b.tracking))?
	heavy = if (made.any(|s| Writes.heavy_parcels(s.parcels))) " (heavy)" else ""
	Ok(text(200, "shipped ${key}${heavy}"))
}

deliver! : Context, Str, Str => Try(Response.Response, Fail)
deliver! = |ctx, key, signer| {
	(order, shipment) = once!(ctx, root(ctx), Writes.deliver(key, now!(), signer))?
	match (order, shipment) {
		(Ok([_, ..]), Ok(_)) => Ok(text(200, "delivered ${key}"))
		(Ok([]), _) => Err(NotFound)
		(Err(SurrealErr(e)), _) | (_, Err(SurrealErr(e))) => Err(SurrealErr(e))
	}
}

track! : Context, Str, Params => Try(Response.Response, Fail)
track! = |ctx, courier, ps| {
	from = time(ps, "from")?
	to = time(ps, "to")?
	home = point(ps) ?? Surreal.point(0, 0)
	session = open!(ctx, root(ctx))?
	slots = session.run!(Queries.track(courier, from, to))
	points = slots.session.run!(Queries.track_points(courier, from, to, home)).result?
	far = points.map(|p| p.from_home).max() ?? 0
	lines = slots.result?.map(|s| "${Str.inspect(s.slot)}\t${s.pings.to_str()} pings\t${Str.inspect(s.mean_speed)} km/h")
	Ok(text(200, "${Str.join_with(lines, "\n")}\nfarthest ${Str.inspect(far)} m, ${points.keep_if(|p| p.fast).len().to_str()} fast pings"))
}

dashboard! : Context => Try(Response.Response, Fail)
dashboard! = |ctx| {
	session = open!(ctx, root(ctx))?
	since = Surreal.Time.floor(now!(), Surreal.Time.days(30))
	a = session.send!(Queries.open_orders)?
	b = a.session.send!(Queries.low_stock)?
	c = b.session.send!(Queries.busy_couriers)?
	both = Queries.totals(since).then(Queries.late(5))
	d = c.session.send!(both)?
	couriers = d.session.await!(c.ticket, Queries.busy_couriers)
	low = couriers.session.await!(b.ticket, Queries.low_stock)
	open = low.session.await!(a.ticket, Queries.open_orders)
	pair = open.session.await!(d.ticket, both).result?
	(totals, late) = pair
	t = totals?
	lines = [
		"open orders: ${open.result?.len().to_str()}",
		"low stock: ${Str.join_with(low.result?.map(|l| "${l.sku}@${l.warehouse} ${l.stock.to_str()}/${l.reorder_at.to_str()}"), ", ")}",
		"busy couriers: ${Str.join_with(couriers.result?.map(|r| "${r.name} (${r.shipments.to_str()}, ${r.capacity_kg.to_str()} kg)"), ", ")}",
		"30 days: ${t.orders.to_str()} orders, ${t.revenue.to_str()} revenue, ${t.fees.to_str()} fees, ${t.late.to_str()} late",
		"latest late: ${Str.join_with(late?.map(|l| l.id), ", ")}",
	]
	Ok(text(200, Str.join_with(lines, "\n")))
}

stock! : Context, Params, List(Writes.StockIn) => Try(Response.Response, Fail)
stock! = |ctx, ps, rows| {
	written = match (param(ps, "mode"), rows) {
		("count", [one]) => once!(ctx, root(ctx), Writes.count(one))?
		("bin", [one]) => once!(ctx, root(ctx), Writes.move_bin(one.warehouse, one.product, one.?bin ?? "dock"))?
		("open", [one]) => once!(ctx, root(ctx), Writes.open_bin(one))?
		_ => once!(ctx, root(ctx), Writes.receive(rows))?
	}
	Ok(text(200, Str.join_with(written.map(|i| "${i.id}\t${i.stock.to_str()}${if (i.low) " low" else ""}"), "\n")))
}

edit! : Context, Str, Writes.ProductEdit => Try(Response.Response, Fail)
edit! = |ctx, key, e| {
	session = open!(ctx, root(ctx))?
	patched = session.run!(Writes.edit_product(key, e))
	rows = if (e.discontinue) patched.session.run!(Writes.discontinue(key, now!())).result? else patched.result?
	match rows {
		[p, ..] => Ok(text(200, "${p.sku}\t${p.name}\t${Model.category_label(p.category)}\t${Str.join_with(p.tags, ",")}"))
		[] => Err(NotFound)
	}
}

Statuses : { result : List({ status : Str }) }

sql! : Context, Str => Try(Response.Response, Fail)
sql! = |ctx, script| {
	session = open!(ctx, root(ctx))?
	done = Surreal.Unchecked.query!(session, script)?
	statuses : Try(Statuses, [SurrealErr(Surreal.Error)])
	statuses = Surreal.Unchecked.decode(done.reply)
	Ok(text(200, Str.join_with(statuses?.result.map(|s| s.status), "\n")))
}

OpenShipments : { result : List({ status : Str, result : List({ id : Surreal.Id(Model.Shipment), courier : { name : Str, vehicle : Model.Vehicle } }) }) }

open_shipments! : Context => Try(Response.Response, Fail)
open_shipments! = |ctx| {
	session = open!(ctx, root(ctx))?
	done = Surreal.Unchecked.query!(session, Queries.raw_open_shipments?)?
	read : Try(OpenShipments, [SurrealErr(Surreal.Error)])
	read = Surreal.Unchecked.decode(done.reply)
	rows = read?.result.join_map(|r| r.result)
	Ok(text(200, Str.join_with(rows.map(|r| "${r.id.key()}\t${r.courier.name}\t${Model.vehicle_capacity_kg(r.courier.vehicle).to_str()} kg"), "\n")))
}

migrate! : Context => Try(Response.Response, Fail)
migrate! = |ctx| {
	session = open!(ctx, root(ctx))?
	done = session.migrate!(migrations?)?
	Ok(text(200, "ran ${Str.join_with(done.applied.ran, ", ")}; adopted ${Str.join_with(done.applied.adopted, ", ")}; newer ${Str.join_with(done.applied.ahead, ", ")}"))
}

# ------------------------------------------------------------ routes

route! : Context, Server.Request => Try(Response.Response, Fail)
route! = |ctx, request| {
	(path, ps) = match request.target() {
		Resource({ raw_path, raw_query }) => (raw_path, params_of(raw_query))
		_ => ("", [])
	}
	segments = path.split_on("/").drop_if(|s| s.is_empty())
	match (request.method(), segments) {
		(POST, ["signup"]) => signup!(ctx, body!(request)?)
		(POST, ["signin"]) => signin!(ctx, body!(request)?)
		(GET, ["me", "orders"]) => {
			cards = once!(ctx, bearer(request)?, Queries.my_orders(num(ps, "start", 0), num(ps, "limit", 20).min(100)))?
			Ok(text(200, Str.join_with(cards.map(card_line), "\n")))
		}
		(GET, ["catalog"]) => {
			size = num(ps, "size", 24)
			wanted = { category: param(ps, "category"), q: param(ps, "q"), max_price: dec(ps, "max_price", 1_000_000), max_fee: dec(ps, "max_fee", 1_000) }
			items = once!(ctx, root(ctx), Queries.catalog(wanted, num(ps, "page", 0) * size, size))?
			Ok(json_try(Encoding.Json.to_str_try(items)))
		}
		(GET, ["orders", key]) => Ok(json_try(Encoding.Json.to_str_try(found(once!(ctx, root(ctx), Queries.order_detail(key)))?)))
		(POST, ["orders"]) => place!(ctx, body!(request)?)
		(POST, ["orders", key, "cancel"]) => {
			reason : { reason : Str }
			reason = body!(request)?
			rows = once!(ctx, root(ctx), Writes.cancel(key, reason.reason))?
			Ok(text(200, Str.join_with(rows.map(|o| Queries.status_label(o.status)), "\n")))
		}
		(POST, ["orders", key, "return"]) => {
			reason : { reason : Str }
			reason = body!(request)?
			return!(ctx, key, reason.reason)
		}
		(POST, ["orders", key, "ship"]) => ship!(ctx, key, body!(request)?)
		(POST, ["orders", key, "deliver"]) => deliver!(ctx, key, param(ps, "signed_by"))
		(GET, ["dispatch", "route"]) => {
			routes = once!(ctx, root(ctx), Queries.route(point(ps)?, param(ps, "product"), U16.from_str(param(ps, "qty")) ?? 1))?
			Ok(text(200, Str.join_with(routes.map(|r| "${r.id}\t${r.name}\t${Str.inspect(r.km)} km\t${r.doors.to_str()} doors\t${r.stock.to_str()}"), "\n")))
		}
		(POST, ["couriers", courier, "ping"]) => {
			b : PingBody
			b = body!(request)?
			_ = once!(ctx, root(ctx), Writes.ping(courier, now!(), Surreal.point(b.lon, b.lat), b.speed, b.heading))?
			Ok(text(202, "ok"))
		}
		(GET, ["couriers", courier, "track"]) => track!(ctx, courier, ps)
		(GET, ["reports", "revenue"]) => {
			rows = once!(ctx, root(ctx), Queries.revenue(time(ps, "from")?, num(ps, "days", 30)))?
			Ok(text(200, Str.join_with(rows.map(|r| "${r.warehouse}\t${Str.inspect(r.day)}\t${r.orders.to_str()}\t${r.revenue.to_str()}\t${r.fees.to_str()}\t${r.late.to_str()} late"), "\n")))
		}
		(GET, ["reports", "top-customers"]) => {
			rows = once!(ctx, root(ctx), Queries.top_customers(time(ps, "from")?, dec(ps, "least", 0)))?
			Ok(json_try(Encoding.Json.to_str_try(rows)))
		}
		(GET, ["reports", "stockouts"]) => Ok(json_try(Encoding.Json.to_str_try(once!(ctx, root(ctx), Queries.stockouts)?)))
		(GET, ["reports", "late"]) => Ok(json_try(Encoding.Json.to_str_try(once!(ctx, root(ctx), Queries.late(num(ps, "limit", 50)))?)))
		(GET, ["reports", "supply", product]) => {
			session = open!(ctx, root(ctx))?
			chain = session.run!(Queries.supply_chain(product))
			lead = found(Ok(chain.session.run!(Queries.lead_times(product)).result?))?
			Ok(json_try(Encoding.Json.to_str_try({ chain: chain.result?, lead })))
		}
		(GET, ["reports", "totals"]) => {
			t = once!(ctx, root(ctx), Queries.totals(time(ps, "from")?))?
			Ok(text(200, "${t.orders.to_str()} orders\t${t.revenue.to_str()}\t${t.fees.to_str()}\t${Str.inspect(t.mean_km)} km\t${t.late.to_str()} late"))
		}
		(GET, ["dashboard"]) => dashboard!(ctx)
		(PATCH, ["products", key]) => edit!(ctx, key, body!(request)?)
		(PUT, ["inventory"]) => stock!(ctx, ps, body!(request)?)
		(DELETE, ["customers", key]) => {
			gone = once!(ctx, root(ctx), Writes.forget_customer(key))?
			if (gone.is_empty()) Err(NotFound) else Ok(text(200, "deleted ${key} with its orders"))
		}
		(DELETE, ["orders"]) => {
			gone = once!(ctx, root(ctx), Writes.purge_cancelled(time(ps, "before")?))?
			Ok(text(200, "purged ${gone.len().to_str()} orders"))
		}
		(POST, ["admin", "tier-up"]) => {
			raised = once!(ctx, root(ctx), Writes.tier_up.prepare({ least: num(ps, "least", 5) }))?
			Ok(text(200, Str.join_with(raised.map(|c| "${c.name} ${c.tier.to_str()}"), "\n")))
		}
		(POST, ["admin", "expedite"]) => {
			sped = once!(ctx, root(ctx), Writes.expedite.prepare({ least: (num(ps, "least", 500)).to_i64_wrap() }))?
			Ok(text(200, "${sped.len().to_str()} orders expedited"))
		}
		(POST, ["admin", "sql"]) => {
			bytes = request.body().read_all!().map_err(|_| BadRequest("unreadable body"))?
			sql!(ctx, Str.from_utf8(bytes).map_err(|_| BadRequest("not UTF-8"))?)
		}
		(POST, ["admin", "migrate"]) => migrate!(ctx)
		(GET, ["reports", "warehouses"]) => Ok(json_try(Encoding.Json.to_str_try(once!(ctx, root(ctx), Queries.warehouse_load)?)))
		(GET, ["reports", "suppliers"]) => Ok(json_try(Encoding.Json.to_str_try(once!(ctx, root(ctx), Queries.supplier_reach)?)))
		(GET, ["admin", "shipments"]) => open_shipments!(ctx)
		(POST, ["purchase-orders"]) => {
			drafts : List({ supplier : Str, warehouse : Str, lines : List({ product : Str, qty : U32 }), expected : Str })
			drafts = body!(request)?
			at = now!()
			pos = drafts.map_try(|d| po_of(d, at))?
			made = once!(ctx, root(ctx), Writes.draft_refills(pos))?
			Ok(text(201, Str.join_with(made.map(|m| m.id.key()), "\n")))
		}
		(POST, ["couriers"]) => {
			hired : { id : Str, name : Str, home : Str, plate : Str }
			hired = body!(request)?
			vehicle = if (hired.plate.is_empty()) Bike else Van({ plate: hired.plate })
			made = once!(ctx, root(ctx), Writes.hire(Model.Courier.({ id: hired.id, name: hired.name, vehicle, home: Model.warehouses.link(hired.home) })))?
			Ok(text(201, "hired ${Str.join_with(made.map(|c| Model.vehicle_capacity_kg(c.vehicle).to_str()), ",")} kg"))
		}
		_ => Ok(text(404, "no such route"))
	}
}

# ------------------------------------------------------------ the server

program = { init!, respond!, shutdown! }

init! = || {
	use_http = Env.var_str!("FREIGHT_HTTP") ?? "" == "1"
	url = Env.var_str!("FREIGHT_SURREAL") ?? "127.0.0.1:8000"
	Ok({ config: Server.default_config.with_listen({ host: "127.0.0.1", port: 8002 }), context: { http: use_http, scope: { ns: "freight", db: "freight" }, url } })
}

respond! = |request, ctx| match route!(ctx, request) {
	Ok(response) => Ok(Server.respond(response))
	Err(f) => Ok(Server.respond(fail(f)))
}

shutdown! = |_reason, _ctx| Ok({})

# ------------------------------------------------------------ tests

expect status_of(Server(Unique({ table: "account", index: "account_email_unique", fields: ["email"], value: "'a@b'", record: "account:x", message: "" }))) == 409
expect status_of(Aborted({ at: 1, error: Assert({ table: "inventory", field: "stock", record: "inventory:x", value: "-1", condition: "", message: "" }) })) == 422
expect status_of(WebSocket(Closing)) == 503
expect param(params_of(Present("q=red+tape&page=2")), "q") == "red tape"
expect num(params_of(Present("page=x")), "page", 3) == 3

# Each statement builds: a clause with no SurrealQL form is an `Err` here.
day0 : Surreal.Datetime
day0 = Surreal.datetime("2026-11-01T00:00:00Z") ?? crash "a valid time"

oslo : Surreal.Point
oslo = Surreal.point(10.75, 59.91)

sample_lines : List(Writes.LineIn)
sample_lines = [{ product: "drill", qty: 2, unit_price: 49.5, weight_g: 1800 }, { product: "acid", qty: 1, unit_price: 12, weight_g: 1000 }]

builds : Surreal.Prepared(a) -> Bool
builds = |p| p.checked().is_ok()

expect builds(Queries.my_orders(0, 20))
expect builds(Queries.catalog({ category: "hazmat", q: "acid", max_price: 50, max_fee: 9 }, 0, 24))
expect builds(Queries.order_detail("o1"))
expect builds(Queries.route(oslo, "drill", 2))
expect builds(Queries.track("c1", day0, day0))
expect builds(Queries.track_points("c1", day0, day0, oslo))
expect builds(Queries.revenue(day0, 30))
expect builds(Queries.top_customers(day0, 100))
expect builds(Queries.stockouts)
expect builds(Queries.late(20))
expect builds(Queries.supply_chain("drill"))
expect builds(Queries.lead_times("drill"))
expect builds(Queries.totals(day0))
expect builds(Queries.open_orders)
expect builds(Queries.low_stock)
expect builds(Queries.busy_couriers)
expect builds(Queries.account_key)
expect builds(Queries.warehouse_load)
expect builds(Queries.supplier_reach)
expect Queries.raw_open_shipments.is_ok()
expect builds(prices(["drill", "acid"]))
expect builds(Writes.fill("o1", "oslo", 4.2, day0, sample_lines))
expect builds(Writes.cancel("o1", "changed my mind"))
expect builds(Writes.give_back("oslo", sample_lines.map_with_index(|l, n| Writes.line_row("o1", n, l))))
expect builds(Writes.mark_returned("o1", "broken", day0))
expect builds(Writes.deliver("o1", day0, "Ida"))
expect builds(Writes.ping("c1", day0, oslo, 31.5, 270))
expect builds(Writes.edit_product("drill", { name: "Drill X", add_tag: "tools", discontinue: Bool.False, restore: Bool.True }))
expect builds(Writes.discontinue("drill", day0))
expect builds(Writes.restock_product("drill"))
expect builds(Writes.receive([{ warehouse: "oslo", product: "drill", stock: 40, reorder_at: 10 }]))
expect builds(Writes.move_bin("oslo", "drill", "B-7"))
expect builds(Writes.forget_customer("ann"))
expect builds(Writes.purge_cancelled(day0))
expect builds(Writes.label_parcels("o1"))
expect builds(Writes.expedite.prepare({ least: 500 }))
expect builds(Writes.tier_up.prepare({ least: 5 }))
expect Writes.subtotal(sample_lines) == 111
expect Model.shipping_fee(2500, 50.0) == 8
expect Model.delivered_late(Delivered({ at: day0 }), Surreal.datetime("2026-10-31T00:00:00Z") ?? day0)
expect !Model.counts_as_revenue({ status: Cancelled({ reason: "x" }) })
expect Queries.status_label(Shipped({ carrier: "Bring", tracking: "T1" })) == "shipped by Bring (T1)"
