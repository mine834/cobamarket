-- Editable supplier labels and custom product states. No changes to stock or prices.
begin;
create table if not exists public.shop_product_sources(
 source_key text primary key default gen_random_uuid()::text,
 label text not null check(char_length(btrim(label)) between 1 and 80),
 updated_at timestamptz not null default now()
);
create table if not exists public.shop_product_statuses(
 status_key text primary key default gen_random_uuid()::text,
 label text not null check(char_length(btrim(label)) between 1 and 80),
 updated_at timestamptz not null default now()
);
create unique index if not exists shop_product_sources_label on public.shop_product_sources(lower(btrim(label)));
create unique index if not exists shop_product_statuses_label on public.shop_product_statuses(lower(btrim(label)));
insert into public.shop_product_sources(source_key,label) values('nomin','Nomin'),('emart','Emartmall'),('own','Өөрийн бараа') on conflict(source_key) do nothing;
alter table public.shop_product_sources enable row level security;
alter table public.shop_product_statuses enable row level security;
revoke all on public.shop_product_sources,public.shop_product_statuses from public,anon,authenticated;
grant select,insert,update on public.shop_product_sources,public.shop_product_statuses to authenticated;
drop policy if exists shop_sources_admin on public.shop_product_sources;
create policy shop_sources_admin on public.shop_product_sources for all to authenticated using(public.is_shop_admin()) with check(public.is_shop_admin());
drop policy if exists shop_statuses_admin on public.shop_product_statuses;
create policy shop_statuses_admin on public.shop_product_statuses for all to authenticated using(public.is_shop_admin()) with check(public.is_shop_admin());
drop trigger if exists shop_sources_updated on public.shop_product_sources;
create trigger shop_sources_updated before update on public.shop_product_sources for each row execute function public.shop_updated_at();
drop trigger if exists shop_statuses_updated on public.shop_product_statuses;
create trigger shop_statuses_updated before update on public.shop_product_statuses for each row execute function public.shop_updated_at();
alter table public.products add column if not exists supplier_key text references public.shop_product_sources(source_key);
alter table public.products add column if not exists custom_status_key text references public.shop_product_statuses(status_key);
notify pgrst,'reload schema';
commit;
