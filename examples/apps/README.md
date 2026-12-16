# Compile-test apps

These two apps are tests of the reify compiler, not lessons. Read
`examples/README.md` to learn the package. `scripts/all_tests.sh` checks,
tests and builds both apps. It does not run them. A run would need a
server, and the purpose is that the compiler accepts real code and does
not crash on it.

Each app is a realistic application with a real business case. The code
uses as many package features as it can, in combinations that a real app
has: deep queries over several tables, helpers shared across modules,
unions with payloads in clauses, transactions built from lists, and
errors mapped to the answers of the app. The edge cases come from the
domain, so each one is reachable in practice. The code is kept short:
each line is there to exercise something.

| App | Platform | Business case |
| --- | --- | --- |
| `freight/` | basic-webserver | A regional fulfilment company. Customers order online; an order goes to the nearest warehouse whose service area holds the delivery point and that has stock; couriers send GPS pings; suppliers refill stock through purchase orders; finance reads revenue, top customers and stock-outs. An HTTP API, one SurrealDB session for each request. |
| `tracker/` | basic-cli | An engineering issue tracker with a wiki. Teams, projects, issues with sub-issues and blockers, comments, sprints, an activity log, duplicate detection by search and by vectors. A CLI with subcommands: migrations, reports, search, triage in bulk, and a live watch of a project. |

## Rules for changes

- A construct that crashes the compiler, or that the compiler refuses
  although the package documents it, is a finding. Put a minimal repro in
  `analysis/repro/`, report it, and keep the app on the documented form
  with a `# WORKAROUND(analysis/repro/<file>)` comment only when the suite
  must stay green before the fix.
- Do not remove a feature to make the app compile. Remove it only when
  the package documents it as not supported.
- The dependency URLs are the URLs of `server.roc` (freight) and
  `client.roc` (tracker), so a fresh cache downloads nothing new.
