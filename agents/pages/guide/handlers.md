# Handlers

A handler is what one attempt at a job of a kind does. `Spool.handle` pairs
a kind with a function of the attempt and the payload, and the runner is
given the list:

```ocaml title="mail.ml"
(* A handler: what one attempt at a receipt does, and what its failure asks
   of the runner. runner.ml runs it. *)

let order =
  Wiretype.Object.map Fun.id
  |> Wiretype.Object.mem "order" Wiretype.string ~enc:Fun.id
  |> Wiretype.Object.finish

let receipt = Spool.Kind.make ~queue:"mail" "receipt.send" order

(* Stands for a mail service's client; [key] makes a repeated send one. *)
let send ~key order :
    (unit, [ `Busy | `Slow_down of Mtime.Span.t | `No_such_address ]) result =
  Printf.printf "Receipt for order %s sent, keyed %s.\n%!" order key;
  Ok ()

let send_receipt (job : Spool.job) order =
  match send ~key:(Spool.Id.to_string job.id) order with
  | Ok () -> Ok ()
  | Error `Busy -> Error (Spool.Retry "the mail service is busy")
  | Error (`Slow_down wait) ->
      Error (Spool.Retry_in (wait, "the mail service said wait"))
  | Error `No_such_address -> Error (Spool.Discard "no such address")
```

## What it answers

A handler answers `Ok ()`, `Retry reason` (after the kind's backoff),
`Retry_in (span, reason)` (after what an upstream said) or `Discard reason`
(never again, and no attempt used: it cannot succeed however long it
waits). The reason is in words for an operator, kept with the attempt in
the job's `errors`.

A failed attempt that was the job's last ends it: the job is failing, and
a runner settles it as discarded, as below.

## A raise, and a timeout

A raise is a retry whose reason names the exception's constructor, never
its argument; the log line carries the rest. An attempt past its kind's
timeout is cancelled and is a failure.

A job's payload has no log level: no line the queue writes, at any level,
carries it.

## The attempt

`Spool.job` is the attempt a handler is running: its `id`, its `attempt`,
counting from one, its `max_attempts` and its `inserted_at`.

## How a job ends

A job ends completed, or it fails: its attempts exhausted, discarded by its
handler, expired before it ran, or cancelled. A job that fails is
`Failing` until a runner settles it as `Discarded` or `Cancelled`; its
`info.ending` says which of the four it was, and keeps saying it.

## Recording how it ended

Where the application keeps its own record of the work -- an invoice's
PDF, an order's state -- `Spool.handle` takes what to write when the job
ends, and writes it in the transaction that ends the job, so the job and
the record commit together or not at all:

```ocaml
let render =
  Spool.handle invoice
    ~completed:(fun conn order url -> Invoices.set_pdf conn order url)
    ~failed:(fun conn order how -> Invoices.mark_failed conn order how)
    (fun _job order -> Pdf.render order)
```

`~completed` is given the work's answer, after the statement guarded by
the lease, so a runner whose lease was taken writes nothing. A write that
answers a failure rolls the completion back and is the attempt's failure.

`~failed` is given how the job ended, once, however it failed and in
whichever process: a cancel from the dashboard, an expiry the heartbeat
found, a lease that lapsed on the last attempt. A runner claims the
failing job, under a lease, runs `~failed` and settles the job in the same
transaction. If the runner dies first, another settles it. If `~failed`
answers `Retry`, `Retry_in` or raises, its write is rolled back and it is
run again later, the job failing until it commits; `Discard` settles the
job with nothing written, the application's own word that none is owed.
Without `~failed` a failing job settles as soon as a runner claims it.

Both are optional, and a handler without them reads as it always did. Each
write's connection is the runner's own, on the database the runner was
given, so the tables it writes are there.

## At least once

What a job runs is at least once and finished once. A write made with
`~completed` or `~failed` happens once; any other effect a handler has that must happen
once is idempotent, or keyed by the job -- as the handler above
gives the mail service the job's id, so a receipt sent twice is one.
