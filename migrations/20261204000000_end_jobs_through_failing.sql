-- end_jobs_through_failing: a job that ends without completing names how
-- it ended, and passes through failing, where a runner runs its kind's
-- failed callback and settles it, the write and the settling in one
-- transaction; and a job may wait for others to end, however they end.

alter table spool_jobs drop constraint spool_jobs_state;
alter table spool_jobs add constraint spool_jobs_state check (state in
  ('available', 'blocked', 'running', 'failing', 'completed', 'discarded',
   'cancelled'));

alter table spool_jobs
  add column ending text,
  add column waits_until text not null default 'completed',
  add constraint spool_jobs_ending check
    (ending in ('exhausted', 'discarded', 'expired', 'cancelled')),
  add constraint spool_jobs_waits_until check
    (waits_until in ('completed', 'ended'));

-- How each job already ended, from what its errors say.
update spool_jobs set ending = case
    when state = 'cancelled' then 'cancelled'
    when errors -> -1 ->> 'reason' = 'expired' then 'expired'
    when attempt >= max_attempts then 'exhausted'
    else 'discarded' end
  where state in ('discarded', 'cancelled');

alter table spool_jobs
  add constraint spool_jobs_ended check
    (state not in ('failing', 'discarded', 'cancelled') or ending is not null),
  add constraint spool_jobs_ending_state check
    (ending is null or state in ('failing', 'running', 'discarded', 'cancelled'));

drop index spool_jobs_due;
create index spool_jobs_due on spool_jobs (queue, priority, scheduled_at, id)
  where state in ('available', 'failing');

comment on column spool_jobs.state is 'available, blocked, running, failing, completed, discarded or cancelled: failing is a job ended without completing whose failed callback has not yet been run and committed.';
comment on column spool_jobs.ending is 'How a job ended without completing: exhausted, discarded, expired or cancelled; set as it fails, kept while its failed callback runs and after it settles.';
comment on column spool_jobs.waits_until is 'What a blocked job waits for of the jobs it waits for: every one completed, or every one ended, however.';
