# AGENTS.md

spool is an OCaml library of Hypha Stack: a durable job queue in an
application's own Postgres, for OCaml 5 and Eio. This file is for anyone
changing it, human or agent. Users start at [README.md](README.md) and the
documentation site, [docs/](docs/src/content/docs/index.mdx).

## Commands

```sh
make setup   # once: the switch spool, all dependencies
make test    # starts the test Postgres in Podman, runs every test
make lint    # formatting, odoc, the release build, Hypha's rules by litany, and the dashboard's bundle rebuilt and compared
make fmt     # format in place
make dashboard  # the dashboard's page built into dashboard/assets, to commit
make dashboard-serve  # the dashboard's example on the test Postgres, at localhost:4400/spool
make docs    # the documentation site into _build/docs, as Pages publishes it, and
             # agents/ from its pages; docs-serve serves it
make release VERSION=1.2.3  # tag and release
```

`make test` needs `podman compose`, and `make docs`, `make dashboard` and
so `make lint` Bun 1.3 or later.
Without `SPOOL_TEST_PG` the cases that need a server are skipped, and the
test output says so. CI runs `make lint` and `make test` on OCaml 5.5.
`docs.yml` builds the site on every pull request and publishes it to GitHub
Pages from `main`.

## Layout

```
src/          the queue: spool.ml and its interface
migrations/   the table's migrations, plain SQL, installed with the package
dashboard/    spool-dashboard: its routes, their wire, the live stream;
              web/ is the page's source, assets/ its committed build
docs/         the documentation site; agents/ is generated from its pages
examples/     the programs the site shows, each built
test/         the queue against a real Postgres, and every example a page shows
```

A user-visible change updates its page in `docs/`.

## Rules that must hold

Each a design rule the code alone does not show, and the test that guards it.

- **A job is claimed, run and finished in three transactions, and the work
  is in none of them**, so a long job holds no connection. `test_spool`
  runs more jobs at once than the pool has connections.
- **A finish counts only under its lease, and a lease is renewed or its
  job stopped**, by a watchdog that asks the database nothing, since the
  renewal is what may hang. The suite takes a lease mid-job, and hangs a
  renewal.
- **The table is the queue and memory is a cache**: a notification is a
  hint the poll makes good, and a runner killed loses only its leases'
  time. The suite kills the listener, and a runner without `stop`.
- **A queue's settings live in its row, a runner's concurrency in its
  code.** The suite pauses a queue and no runner claims from it.
- **A limit holds across runners**, counted under the queue's advisory
  lock. The suite runs two runners on a queue limited to two.
- **A tick is enqueued once**, by the update of `next_at` guarded by the
  value read. The suite holds one schedule in three runners.
- **A job waited for is kept while anything waits for it, and read `for
  share`**, so a wait never guesses how a job gone ended, nor misses one
  ending as it is written. The suite ends a job as a wait on it is written.
- **A sensitive kind's payload reaches no answer**: every read returns
  NULL for it in SQL. `test_spool` and `test_dashboard` search every
  answer.
- **The dashboard acts only through `Spool`'s public functions, and every
  route asks the application's `may` first**, with no default. Symptom:
  SQL or a table named in `dashboard/`; `test_dashboard` asks every route
  as a stranger and as a viewer.
- **Where Hypha's rules are relaxed**: `invalid_arg` only in
  `src/spool.ml` (`Kind.make`, `Schedule.make`) and
  `dashboard/web/src/main.ml`, each for a constant written in source; and
  the `litany` file's two `per-path`s, `dashboard/web/printer/`, a
  build-time program, and `dashboard/web/src/api.ml`, which Spindle's
  printer writes.
