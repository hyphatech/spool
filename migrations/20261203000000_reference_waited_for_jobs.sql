-- reference_waited_for_jobs: a job something waits for stays until nothing
-- does, so how it ended is its own row's state, never guessed from its
-- absence.

-- A wait on a job already gone was counted completed: it is dropped, and a
-- job that waited on nothing else not completed is released.
delete from spool_dependencies d
  where not exists (select 1 from spool_jobs j where j.id = d.on_job);

update spool_jobs j set state = 'available'
  where j.state = 'blocked'
    and not exists (select 1 from spool_dependencies d
      join spool_jobs o on o.id = d.on_job
      where d.job = j.id and o.state <> 'completed');

alter table spool_dependencies
  add constraint spool_dependencies_on_job
  foreign key (on_job) references spool_jobs (id);

comment on table spool_dependencies is 'A job waiting for another: its job blocked until every on_job completed, and cancelled once one cannot.';
comment on column spool_dependencies.on_job is 'The job waited for, which is kept while this row is: pruned, deleted or emptied only once nothing waits for it.';
