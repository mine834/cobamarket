-- Preserve measured inventory precisely; orders still use whole selling units.
begin;
alter table public.products alter column stock type numeric(12,3) using stock::numeric(12,3);
notify pgrst,'reload schema';
commit;
