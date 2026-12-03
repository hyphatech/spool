# The dashboard

Watch and steer the queue, live, from a page of your own application.

`spool-dashboard` is a live page for the queue, served by your own Spindle
application at `/spool`. Operators see what runs, what waits and what
failed, and act on it, as far as your application allows.

## What you see

Everything updates live, once a second; a switch on the page pauses it.

| Part | What it shows |
|---|---|
| **States** | How many jobs wait, are blocked, run and are failing, exactly; how many completed and were discarded in the last 24 hours. Choosing one filters the job list. |
| **Queues** | Each queue, paused or not, and the limits it holds. |
| **Schedules** | Each schedule's expression, zone and next tick. |
| **Runners** | Each runner running: its host, its queues and slots, when it was last seen. |
| **Chart** | Attempts finished each minute over the last hour: completed, retried and discarded. A minute chosen lists its jobs. |
| **Jobs** | Newest first, by state, queue and kind, a page at a time. |

## What you can do

| Action | On | What it does |
|---|---|---|
| **Retry** | a job, or a selection | Runs a discarded or cancelled job again from its first attempt. |
| **Cancel** | a job, or a selection | Stops a job not yet ended; its kind's `~failed` runs for it. |
| **Delete** | a job, or a selection | Removes a job that has settled. |
| **Run again** | a job | Enqueues a copy of it, and opens the copy. |
| **Pause, resume** | a queue | No runner claims from a paused queue. |
| **Set limits** | a queue | How many of its jobs run at once, and how many begin in a period, across every runner. |
| **Run now** | a schedule | Enqueues its job now, beside its ticks. |

An operator sees only the actions they are allowed: the rest are hidden, as
[who may do what](#who-may-do-what) sets.

## Job detail

Clicking a job opens its detail:

- Its state, queue, attempts, and when it was queued, scheduled and
  finished.
- How it ended, if it failed: attempts exhausted, discarded, expired or
  cancelled.
- Each attempt in order, and why each failed.
- Its payload, or *Hidden* for a kind made `~sensitive`.
- Its workflow: the jobs it waits for and those waiting on it, each opened
  from there.

## Try it

In a clone of spool's repository:

1. Set up, once:

   ```sh
   make setup
   ```

2. Serve the example -- two runners, a schedule and a stream of work that
   sometimes fails -- on the test Postgres:

   ```sh
   make dashboard-serve
   ```

3. Open `http://localhost:4400/spool`.

## Add it to your application

```sh
opam install spool-dashboard
```

Add its routes to your Spindle server's, saying who calls and what they may
do:

```ocaml
let operator = Spindle.Access.principal ~id:Auth.user_id Auth.signed_in

let may (user : Auth.user) (action : Spool_dashboard.action) :
    Spindle.Access.decision =
  match (user.role, action) with
  | (Support | Admin), View | Admin, _ -> Allow
  | Support, _ -> Deny "support only looks"
  | Customer, _ -> Deny "not an operator"

let routes =
  Routes.routes
  @ Spool_dashboard.routes ~operator ~may ~pool:db ~mono_clock ()
```

The page is compiled into the package: nothing is built, fetched or reached
where it runs, and it works behind any prefix a proxy puts it under.

## Who may do what

Your application decides, and there is no default.

- **`operator`** is who calls, as your application knows them: its own
  user, from a session or a token. Nobody signed in gets a `401`.
- **`may`** answers `Allow` or `Deny` for that user and an action: `View`,
  `Cancel`, `Retry`, `Delete`, `Run_again`, `Pause`, `Resume`,
  `Set_limits` or `Run_schedule`. Read it from a role or a flag, so access
  is a change to a user's row, not to code.

Every route asks before it reads or does anything; a denial is a `403`,
logged on `spindle.access` with the caller and the reason.

The live stream ends after `?stream_for`, a minute unless given, and the
page asks again at once, so someone whose access is taken away sees the
queue no longer than that.

## How it works

- **Through spool alone.** It reads by `Spool.jobs`, `Spool.find` and
  `Spool.workflow`, and acts by `Spool.cancel`, `Spool.retry` and their
  siblings, so it can do nothing your code cannot.
- **Logged.** Each action is a line on the `spool-dashboard` source, with
  its request's id.
- **One reader a process.** One fiber reads the queue's state once a
  second while anyone watches, and sends each viewer what changed, over
  Server-Sent Events at `GET /spool/api/live`.
- **Sensitive payloads stay hidden**, since spool answers none.

## The example in full

```ocaml title="dashboard.ml"
(* The dashboard in an application: Spindle serving it at /spool beside two
   runners, a schedule every minute, a queue limited per customer, an import
   whose summary waits for its rows, a kind whose payload is a secret, and a
   stream of work that sometimes fails, so there is something to watch.

     make dashboard-serve *)

open Spindle.Syntax
module Pg = Rowtype_postgres

let database =
  Option.value
    (Sys.getenv_opt "DATABASE_URL")
    ~default:"postgres://postgres:postgres@localhost:5432/postgres"

let port = 4400

let one name ty =
  Wiretype.Object.map Fun.id
  |> Wiretype.Object.mem name ty ~enc:Fun.id
  |> Wiretype.Object.finish

let receipt =
  Spool.Kind.make ~queue:"mail" "receipt.send" (one "order" Wiretype.string)

(* One customer's syncs at a time, the customers taken in turns. *)
let sync =
  Spool.Kind.make ~queue:"partner" ~max_attempts:5 ~partition:Fun.id
    "partner.sync"
    (one "customer" Wiretype.string)

let charge =
  Spool.Kind.make ~queue:"payments" ~sensitive:true "card.charge"
    (one "card" Wiretype.string)

let row =
  Spool.Kind.make ~queue:"imports" "import.row" (one "line" Wiretype.int)

let summary =
  Spool.Kind.make ~queue:"imports" "import.summary" (one "file" Wiretype.string)

let report =
  Spool.Kind.make ~queue:"reports" "report.minute" (one "day" Wiretype.string)

let every_minute =
  Spool.Schedule.make ~name:"report.every-minute" ~cron:"* * * * *" ~zone:"UTC"
    report "today"

(* Who calls and what they may do: here, a caller is their address, and
   whoever is on this machine may do anything. An application's caller is its
   own user, from its sessions or tokens, and [may] reads their role. *)
let operator = Spindle.Access.principal ~id:Fun.id Spindle.client_ip

let may ip (_ : Spool_dashboard.action) : Spindle.Access.decision =
  match ip with "127.0.0.1" | "::1" -> Allow | _ -> Deny "not on this machine"

let db : Spindle_postgres.Pool.t Spindle.Dep.t =
  Spindle.Dep.of_resource "database"

(* Work that takes a moment and fails now and then, some of it for good. *)
let work ~clock ~random ~up_to_ms ~fails _job _payload =
  let took = Random.State.int random up_to_ms in
  Eio.Time.Mono.sleep_span clock Mtime.Span.(took * ms);
  let draw = Random.State.int random 100 in
  if draw < fails then Error (Spool.Retry "the partner did not answer")
  else if draw < fails + 2 then
    Error (Spool.Discard "the order no longer exists")
  else Ok ()

(* Each queue's kinds and how they go, for a runner of the queue. *)
let handlers ~clock ~random queue =
  let work ~up_to_ms ~fails = work ~clock ~random ~up_to_ms ~fails in
  match queue with
  | "mail" -> [ Spool.handle receipt (work ~up_to_ms:400 ~fails:10) ]
  | "partner" -> [ Spool.handle sync (work ~up_to_ms:1500 ~fails:20) ]
  | "payments" -> [ Spool.handle charge (work ~up_to_ms:300 ~fails:5) ]
  | "imports" ->
      [
        Spool.handle row (work ~up_to_ms:200 ~fails:3);
        Spool.handle summary (work ~up_to_ms:500 ~fails:0);
      ]
  | "reports" -> [ Spool.handle report (work ~up_to_ms:800 ~fails:0) ]
  | _ -> []

let runner ~sw env ~random ~queues conninfo =
  let clock = Eio.Stdenv.mono_clock env in
  match
    Spool.Runner.create ~sw ~net:(Eio.Stdenv.net env) ~mono_clock:clock
      ~now:Ptime_clock.now ~schedules:[ every_minute ] ~queues
      (List.concat_map (fun (queue, _) -> handlers ~clock ~random queue) queues)
      conninfo
  with
  | Ok r ->
      Spool.Runner.start r;
      Ok r
  | Error refused -> Error (Spool.Runner.refused_to_string refused)

let enqueued = function
  | Ok _ -> ()
  | Error (#Rowtype.error as e) -> prerr_endline (Rowtype.error_to_string e)
  | Error (`Unencodable e) -> prerr_endline (Wiretype.Unwritable.to_string e)
  | Error (`Bad_priority p) -> prerr_endline ("priority " ^ string_of_int p)
  | Error (`Unknown_jobs _) -> prerr_endline "waits for a job not in the table"

(* An import: a job a row, and a summary once every row completed. *)
let import conn ~file =
  let now = Ptime_clock.now () in
  enqueued
    (let* rows = Spool.enqueue_many conn ~now row (List.init 8 Fun.id) in
     Spool.enqueue_after conn ~now ~waits_for:rows summary file)

(* Something to watch: a few jobs every second, of every kind. *)
let rec generate env pool ~random n : [ `Stop_daemon ] =
  let customers = [| "acme"; "globex"; "initech"; "umbrella" |] in
  let now = Ptime_clock.now () in
  (match
     Spindle_postgres.Pool.use pool (fun conn ->
         enqueued (Spool.enqueue conn ~now receipt ("A-" ^ string_of_int n));
         enqueued
           (Spool.enqueue conn ~now sync
              customers.(Random.State.int random (Array.length customers)));
         if n mod 3 = 0 then
           enqueued (Spool.enqueue conn ~now charge "4242 4242 4242 4242");
         if n mod 20 = 0 then
           import conn ~file:("orders-" ^ string_of_int n ^ ".csv");
         Ok ())
   with
  | Ok () -> ()
  | Error e -> prerr_endline (Spindle_postgres.error_to_string e));
  Eio.Time.Mono.sleep_span (Eio.Stdenv.mono_clock env) Mtime.Span.(700 * ms);
  generate env pool ~random (n + 1)

let () =
  Spindle.Log.setup ();
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let random = Random.State.make_self_init () in
  match Pg.Conninfo.of_string database with
  | Error e -> prerr_endline e
  | Ok conninfo -> (
      let net = Eio.Stdenv.net env and mono_clock = Eio.Stdenv.mono_clock env in
      match Spindle_postgres.Pool.create ~sw ~net ~mono_clock conninfo with
      | Error e -> prerr_endline (Rowtype.error_to_string e)
      | Ok pool -> (
          let limited =
            Spindle_postgres.Pool.use pool (fun conn ->
                Spool.Queue.set_limits conn ~now:(Ptime_clock.now ())
                  ~running:(Some 1) ~rate:None ~per_partition:true "partner")
          in
          (match limited with
          | Ok () -> ()
          | Error (`Bad_limit why) -> prerr_endline why
          | Error (#Spindle_postgres.error as e) ->
              prerr_endline (Spindle_postgres.error_to_string e));
          let first =
            runner ~sw env ~random
              ~queues:[ ("mail", 4); ("partner", 4); ("imports", 2) ]
              conninfo
          and second =
            runner ~sw env ~random
              ~queues:
                [ ("mail", 2); ("payments", 2); ("imports", 2); ("reports", 1) ]
              conninfo
          in
          match (first, second) with
          | Error e, _ | _, Error e -> prerr_endline e
          | Ok first, Ok second ->
              Eio.Fiber.fork_daemon ~sw (fun () -> generate env pool ~random 0);
              Spindle.serve env ~port
                ~resources:[ Spindle.Dep.resource db pool ]
                ~ready:(fun _ ->
                  print_endline
                    ("The dashboard: http://localhost:" ^ string_of_int port
                   ^ "/spool"))
                (Spool_dashboard.routes ~operator ~may ~pool:db ~mono_clock ());
              Spool.Runner.stop first;
              Spool.Runner.stop second))
```
