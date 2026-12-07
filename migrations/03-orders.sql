-- Coba Market: inventory-safe checkout, private tracking and delivered-order reviews.
begin;
alter table public.shop_orders drop constraint if exists shop_orders_status_check;
alter table public.shop_orders add constraint shop_orders_status_check check(status in ('new','confirmed','preparing','shipping','completed','cancelled'));
alter table public.shop_orders add column if not exists tracking_token text not null default replace(gen_random_uuid()::text||gen_random_uuid()::text,'-','');
alter table public.shop_orders add column if not exists request_key uuid unique;
alter table public.shop_orders add column if not exists request_hash text;
alter table public.shop_orders add column if not exists estimated_delivery_at timestamptz;
alter table public.shop_orders add column if not exists dispatched_at timestamptz;
alter table public.shop_orders add column if not exists delivered_at timestamptz;
alter table public.shop_orders add column if not exists status_history jsonb not null default '[]';
alter table public.shop_orders alter column status_history set default jsonb_build_array(jsonb_build_object('status','new','at',now()));
create unique index if not exists shop_orders_tracking_idx on public.shop_orders(tracking_token);
update public.shop_orders set status_history=jsonb_build_array(jsonb_build_object('status',status,'at',updated_at)) where status_history='[]';
create or replace function public.place_shop_order_v2(customer jsonb,items jsonb,request_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare cfg jsonb;request record;p public.products%rowtype;line_items jsonb='[]'::jsonb;subtotal bigint=0;fee bigint;new_order public.shop_orders%rowtype;phone_value text;payload_items jsonb=items; fingerprint text=md5(jsonb_build_object('customer',customer,'items',items)::text); prior public.shop_orders%rowtype;
begin
 if request_id is null then raise exception 'Захиалгын хүсэлтийн дугаар шаардлагатай.';end if;
 perform pg_advisory_xact_lock(hashtextextended(request_id::text,1));
 select * into prior from public.shop_orders where request_key=request_id;
 if found then
  if prior.request_hash is distinct from fingerprint then raise exception 'Хүсэлт өөрчлөгдсөн байна. Дахин илгээнэ үү.';end if;
  return jsonb_build_object('order_number',prior.order_number,'total',prior.total,'tracking_token',prior.tracking_token);
 end if;
 select site_content into cfg from public.shop_settings where id=1;
 if not coalesce((cfg#>>'{checkout,enabled}')::boolean,false) then raise exception 'Захиалга хүлээн авах тохиргоо хаалттай байна.';end if;
 if coalesce(jsonb_typeof(customer),'null')<>'object' or coalesce(jsonb_typeof(payload_items),'null')<>'array' or jsonb_array_length(payload_items) not between 1 and 50 then raise exception 'Захиалгын мэдээлэл буруу байна.';end if;
 phone_value=regexp_replace(coalesce(customer->>'phone',''),'[^0-9+]','','g');
 if char_length(trim(coalesce(customer->>'name',''))) not between 1 and 100 or char_length(phone_value) not between 8 and 20 or char_length(trim(coalesce(customer->>'address',''))) not between 5 and 1000 or char_length(coalesce(customer->>'note',''))>1000 then raise exception 'Нэр, утас, хаягаа шалгана уу.';end if;
 -- Нэг утаснаас зэрэг ирсэн хүсэлтүүдийг цуваалж шалгана.
 perform pg_advisory_xact_lock(hashtextextended(phone_value,0));
 if (select count(*) from public.shop_orders where phone=phone_value and created_at>now()-interval '1 hour')>=5 then raise exception 'Захиалга олон удаа илгээгдсэн байна. Дэлгүүртэй холбогдоно уу.';end if;
 if (select count(distinct x->>'id') from jsonb_array_elements(payload_items) x)<>jsonb_array_length(payload_items) then raise exception 'Бүтээгдэхүүн давхардсан байна.';end if;
 for request in select (x->>'id')::bigint as product_id,(x->>'quantity')::integer as quantity from jsonb_array_elements(payload_items) x order by (x->>'id')::bigint loop
  if request.quantity is null or request.quantity not between 1 and 50 then raise exception 'Тоо ширхэг буруу байна.';end if;
  select * into p from public.products where id=request.product_id for update;
  if not found or not p.active then raise exception 'Бүтээгдэхүүн худалдаанд байхгүй байна.';end if;
  if p.stock is null or p.stock<request.quantity then raise exception 'Бүтээгдэхүүний үлдэгдэл хүрэлцэхгүй эсвэл баталгаажаагүй байна: %',p.name;end if;
  update public.products set stock=stock-request.quantity where id=p.id;
  subtotal=subtotal+p.price::bigint*request.quantity;
  line_items=line_items||jsonb_build_array(jsonb_build_object('id',p.id,'name',p.name,'price',p.price,'quantity',request.quantity,'unit',p.unit));
 end loop;
 fee=coalesce((cfg#>>'{checkout,delivery_fee}')::bigint,0);
 if fee<0 or fee>100000000 or subtotal+fee>2000000000 then raise exception 'Захиалгын үнийн дүн буруу байна.';end if;
 insert into public.shop_orders(customer_name,phone,address,note,items,subtotal,delivery_fee,total,request_key,request_hash)
 values(trim(customer->>'name'),phone_value,trim(customer->>'address'),coalesce(customer->>'note',''),line_items,subtotal,fee,subtotal+fee,request_id,fingerprint) returning * into new_order;
 return jsonb_build_object('order_number',new_order.order_number,'total',new_order.total,'tracking_token',new_order.tracking_token);
end;$$;

revoke all on function public.place_shop_order_v2(jsonb,jsonb,uuid) from public;
grant execute on function public.place_shop_order_v2(jsonb,jsonb,uuid) to anon,authenticated;
-- Keep existing clients safe during deployment.
create or replace function public.place_shop_order(customer jsonb,items jsonb) returns jsonb language sql security definer set search_path='' as $$ select public.place_shop_order_v2(customer,items,gen_random_uuid()); $$;
create or replace function public.set_shop_order_status(order_id uuid,next_status text,expected_status text) returns boolean
language plpgsql security definer set search_path='' as $$
declare o public.shop_orders%rowtype;request record;
begin
 if not public.is_shop_admin() then raise exception 'Админ эрх шаардлагатай.' using errcode='42501';end if;
 select * into o from public.shop_orders where id=order_id for update;
 if not found then raise exception 'Захиалга олдсонгүй.';end if;
 if o.status<>expected_status then raise exception 'CONCURRENT';end if;
 if next_status=o.status then return true;end if;
 if o.status in ('completed','cancelled') or not (
 (o.status='new' and next_status in ('confirmed','cancelled')) or
 (o.status='confirmed' and next_status in ('preparing','cancelled')) or
 (o.status='preparing' and next_status in ('shipping','cancelled')) or
 (o.status='shipping' and next_status in ('completed','cancelled'))
 ) then raise exception 'Захиалгын төлөвийг энэ дарааллаар солих боломжгүй.';end if;
 if next_status='cancelled' then
 for request in select (x->>'id')::bigint as product_id,(x->>'quantity')::integer as quantity from jsonb_array_elements(o.items) x order by (x->>'id')::bigint loop
 update public.products set stock=coalesce(stock,0)+request.quantity where id=request.product_id;
 end loop;
 end if;
 update public.shop_orders set status=next_status,updated_at=now(),status_history=status_history||jsonb_build_array(jsonb_build_object('status',next_status,'at',now())),dispatched_at=case when next_status='shipping' then now() else dispatched_at end,delivered_at=case when next_status='completed' then now() else delivered_at end where id=order_id;
 return true;
end;$$;

create or replace function public.set_order_eta(order_id uuid,minutes integer,expected_updated_at timestamptz) returns boolean language plpgsql security definer set search_path='' as $$
begin
 if not public.is_shop_admin() then raise exception 'Админ эрх шаардлагатай.' using errcode='42501';end if;
 if minutes is null or minutes not between 1 and 1440 then raise exception 'Хугацаа 1–1440 минут байна.';end if;
 update public.shop_orders set estimated_delivery_at=now()+make_interval(mins=>minutes),updated_at=now() where id=order_id and updated_at=expected_updated_at and status not in ('completed','cancelled');
 if not found then raise exception 'CONCURRENT';end if;return true;
end;$$;
revoke all on function public.set_order_eta(uuid,integer,timestamptz) from public;
grant execute on function public.set_order_eta(uuid,integer,timestamptz) to authenticated;
create table if not exists public.order_reviews(
 order_id uuid primary key references public.shop_orders(id),rating integer not null check(rating between 1 and 5),comment text not null default '' check(char_length(comment)<=1000),created_at timestamptz not null default now()
);
alter table public.order_reviews enable row level security;
revoke all on public.order_reviews from anon,authenticated;
grant select on public.order_reviews to authenticated;
drop policy if exists order_reviews_admin on public.order_reviews;
create policy order_reviews_admin on public.order_reviews for select to authenticated using(public.is_shop_admin());
create or replace function public.get_order_tracking(token text) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare o public.shop_orders%rowtype;r public.order_reviews%rowtype;
begin
 if token is null or token !~ '^[a-f0-9]{64}$' then raise exception 'Захиалгын холбоос буруу байна.';end if;
 select * into o from public.shop_orders where tracking_token=token;
 if not found then raise exception 'Захиалга олдсонгүй. Холбоосоо шалгана уу.';end if;
 select * into r from public.order_reviews where order_id=o.id;
 return jsonb_build_object('order_number',o.order_number,'status',o.status,'total',o.total,'created_at',o.created_at,'updated_at',o.updated_at,'server_time',now(),'estimated_delivery_at',o.estimated_delivery_at,'dispatched_at',o.dispatched_at,'delivered_at',o.delivered_at,'history',o.status_history,'review',case when r.order_id is not null then jsonb_build_object('rating',r.rating,'comment',r.comment) else null end);
end;$$;
create or replace function public.submit_order_review(token text,rating integer,comment text) returns boolean language plpgsql security definer set search_path='' as $$
declare o public.shop_orders%rowtype;
begin
 if token is null or token !~ '^[a-f0-9]{64}$' then raise exception 'Захиалгын холбоос буруу байна.';end if;
 if rating is null or rating not between 1 and 5 or char_length(coalesce(comment,''))>1000 then raise exception 'Үнэлгээ 1–5, тайлбар 1000 тэмдэгт хүртэл байна.';end if;
 select * into o from public.shop_orders where tracking_token=token for update;
 if not found or o.status<>'completed' then raise exception 'Зөвхөн хүргэгдсэн захиалгад үнэлгээ өгнө.';end if;
 insert into public.order_reviews(order_id,rating,comment) values(o.id,rating,trim(coalesce(comment,''))) on conflict(order_id) do nothing;
 if not found then raise exception 'Энэ захиалгад үнэлгээ өгсөн байна.';end if;return true;
end;$$;
revoke all on function public.get_order_tracking(text),public.submit_order_review(text,integer,text) from public;
grant execute on function public.get_order_tracking(text),public.submit_order_review(text,integer,text) to anon,authenticated;
-- New orders can only reserve real, confirmed stock. No stock is invented here.
update public.shop_settings set site_content=jsonb_set(site_content,'{checkout,enabled}','true'),content_revision=content_revision+1 where id=1 and not coalesce((site_content#>>'{checkout,enabled}')::boolean,false);
notify pgrst,'reload schema';
commit;
