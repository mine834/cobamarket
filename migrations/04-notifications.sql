-- Telegram is opt-in. Secrets never enter public settings or browser bundles.
begin;
create extension if not exists http with schema extensions;
create extension if not exists pg_cron;
create schema if not exists coba_private;
revoke all on schema coba_private from public,anon,authenticated;
-- HTTP runs only in the background worker; no credential-bearing pg_net queue.
create table if not exists coba_private.telegram_config(id integer primary key check(id=1),enabled boolean not null default false,secret_id uuid,chat_id text);
insert into coba_private.telegram_config(id) values(1) on conflict do nothing;
create table if not exists coba_private.telegram_outbox(
 id bigint generated always as identity primary key,order_id uuid unique references public.shop_orders(id),message text not null,state text not null default 'pending' check(state in ('pending','sending','sent','failed')),attempts integer not null default 0,request_id bigint,last_code integer,next_attempt timestamptz not null default now(),updated_at timestamptz not null default now()
);
alter table coba_private.telegram_config enable row level security;
alter table coba_private.telegram_outbox enable row level security;
revoke all on all tables in schema coba_private from public,anon,authenticated;
create or replace function coba_private.flush_telegram() returns void language plpgsql security definer set search_path='' as $$
declare c coba_private.telegram_config%rowtype;r record;response record;secret text;ok boolean;
begin
 if not pg_try_advisory_xact_lock(83412071) then return;end if;
 select * into c from coba_private.telegram_config where id=1;
 if not c.enabled or c.secret_id is null then return;end if;
 select decrypted_secret into secret from vault.decrypted_secrets where id=c.secret_id;
 if secret is null then return;end if;
 perform set_config('http.curlopt_timeout_ms','5000',true);
 perform set_config('http.curlopt_connecttimeout_ms','2000',true);
 for r in select * from coba_private.telegram_outbox where state in ('pending','sending') and next_attempt<=now() order by id limit 3 for update skip locked loop
  begin
   select * into response from extensions.http_post('https://api.telegram.org/bot'||secret||'/sendMessage',jsonb_build_object('chat_id',c.chat_id,'text',r.message,'disable_web_page_preview',true)::text,'application/json');
   ok=false;
   if response.status=200 then ok=coalesce((response.content::jsonb->>'ok')::boolean,false);end if;
   update coba_private.telegram_outbox set state=case when ok then 'sent' when r.attempts>=4 or response.status in (400,401,403,404) then 'failed' else 'pending' end,attempts=attempts+1,last_code=response.status,next_attempt=now()+interval '2 minutes'*(r.attempts+1),updated_at=now() where id=r.id;
  exception when others then
   -- Never persist provider errors: they may contain a credential-bearing URL.
   update coba_private.telegram_outbox set state=case when attempts>=4 then 'failed' else 'pending' end,attempts=attempts+1,last_code=0,next_attempt=now()+interval '2 minutes'*(r.attempts+1),updated_at=now() where id=r.id;
  end;
 end loop;
end;$$;
revoke all on function coba_private.flush_telegram() from public,anon,authenticated;
create or replace function coba_private.order_alert() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from coba_private.telegram_config where id=1 and enabled and secret_id is not null) then
  insert into coba_private.telegram_outbox(order_id,message) values(new.id,'COBA MARKET · Шинэ захиалга'||E'\n'||new.order_number||' · '||new.total::text||'₮'||E'\nhttps://cobamarket.vercel.app/admin.html') on conflict(order_id) do nothing;
 end if;
 return new;
exception when others then return new; -- Alert failure must never roll back an accepted order.
end;$$;
revoke all on function coba_private.order_alert() from public,anon,authenticated;
drop trigger if exists coba_order_alert on public.shop_orders;
create trigger coba_order_alert after insert on public.shop_orders for each row execute function coba_private.order_alert();
create or replace function public.configure_order_telegram(bot_token text,chat_id text,enabled boolean) returns boolean language plpgsql security definer set search_path='' as $$
declare sid uuid;
begin
 if not public.is_shop_admin() then raise exception 'Админ эрх шаардлагатай.' using errcode='42501';end if;
 if enabled is null or coalesce(chat_id,'') !~ '^-?[0-9]{1,20}$' then raise exception 'Telegram chat ID буруу байна.';end if;
 select secret_id into sid from coba_private.telegram_config where id=1 for update;
 if coalesce(bot_token,'')<>'' then
  if bot_token !~ '^[0-9]{5,20}:[A-Za-z0-9_-]{25,100}$' then raise exception 'Bot token буруу байна.';end if;
  if sid is null then sid=vault.create_secret(bot_token,'coba_order_telegram');else perform vault.update_secret(sid,bot_token);end if;
 end if;
 if enabled and sid is null then raise exception 'Эхлээд bot token оруулна уу.';end if;
 update coba_private.telegram_config set secret_id=sid,chat_id=configure_order_telegram.chat_id,enabled=configure_order_telegram.enabled where id=1;
 return true;
end;$$;
create or replace function public.order_telegram_settings() returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
 if not public.is_shop_admin() then raise exception 'Админ эрх шаардлагатай.' using errcode='42501';end if;
 select jsonb_build_object('enabled',enabled,'configured',secret_id is not null,'chat_id',chat_id,'last',(select jsonb_build_object('state',state,'code',last_code,'at',updated_at) from coba_private.telegram_outbox order by id desc limit 1),'failed',(select count(*) from coba_private.telegram_outbox where state='failed')) into result from coba_private.telegram_config where id=1;
 return result;
end;$$;
create or replace function public.test_order_telegram() returns boolean language plpgsql security definer set search_path='' as $$
begin
 if not public.is_shop_admin() then raise exception 'Админ эрх шаардлагатай.' using errcode='42501';end if;
 if not exists(select 1 from coba_private.telegram_config where enabled and secret_id is not null) then raise exception 'Telegram холболтыг эхлээд хадгална уу.';end if;
 if exists(select 1 from coba_private.telegram_outbox where order_id is null and updated_at>now()-interval '1 minute') then raise exception 'Нэг минутын дараа дахин шалгана уу.';end if;
 insert into coba_private.telegram_outbox(message) values('COBA MARKET · Туршилтын мэдэгдэл. Telegram холболт ажиллаж байна.');
 return true;
end;$$;
revoke all on function public.configure_order_telegram(text,text,boolean),public.order_telegram_settings(),public.test_order_telegram() from public;
grant execute on function public.configure_order_telegram(text,text,boolean),public.order_telegram_settings(),public.test_order_telegram() to authenticated;
select cron.schedule('coba-order-telegram','10 seconds','select coba_private.flush_telegram()');
notify pgrst,'reload schema';
commit;
