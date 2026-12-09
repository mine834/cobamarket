-- Private bank-transfer receipts. An uploaded image never confirms a payment.
begin;
alter table public.shop_orders add column if not exists payment_method text;
alter table public.shop_orders add column if not exists payment_status text;
alter table public.shop_orders add column if not exists payment_account jsonb;
alter table public.shop_orders add column if not exists payment_checked_at timestamptz;
alter table public.shop_orders add column if not exists payment_checked_by uuid references auth.users(id);
alter table public.shop_orders add column if not exists payment_rejection text;
create table if not exists public.shop_payment_receipts(
 order_id uuid primary key references public.shop_orders(id) on delete cascade,
 receipt_id uuid not null default gen_random_uuid(),
 image_data bytea not null check(octet_length(image_data) between 12 and 1048576),
 mime_type text not null check(mime_type in ('image/jpeg','image/png','image/webp')),
 submitted_at timestamptz not null default now(),
 attempts integer not null default 1 check(attempts between 1 and 10)
);
alter table public.shop_payment_receipts enable row level security;
revoke all on public.shop_payment_receipts from public,anon,authenticated;
create or replace function public.init_shop_bank_payment() returns trigger language plpgsql security definer set search_path='' as $$
declare cfg jsonb;
begin
 select site_content->'bank_transfer' into cfg from public.shop_settings where id=1;
 if new.payment_method is null then new.payment_method='cod';end if;
 if new.payment_method='cod' then
  if not coalesce((cfg->>'cod_enabled')::boolean,true) then raise exception 'Хүлээн авахдаа төлөх сонголт хаалттай байна.';end if;
  new.payment_status='unpaid';return new;
 end if;
 if new.payment_method<>'bank_transfer' or not coalesce((cfg->>'enabled')::boolean,false) then raise exception 'Дансаар төлөх сонголт хаалттай байна.';end if;
 if new.payment_method='bank_transfer' then
  if trim(coalesce(cfg->>'bank',''))='' or trim(coalesce(cfg->>'account',''))='' or trim(coalesce(cfg->>'holder',''))='' then raise exception 'Шилжүүлгийн дансны тохиргоо дутуу байна. Дэлгүүртэй холбогдоно уу.';end if;
  new.payment_method='bank_transfer';new.payment_status='awaiting_payment';
  new.payment_account=jsonb_build_object('bank',cfg->>'bank','account',cfg->>'account','holder',cfg->>'holder','instructions',cfg->>'instructions');
 end if;
 return new;
end;$$;
revoke all on function public.init_shop_bank_payment() from public;
drop trigger if exists init_shop_bank_payment on public.shop_orders;
create trigger init_shop_bank_payment before insert on public.shop_orders for each row execute function public.init_shop_bank_payment();
create or replace function public.get_order_payment(token text) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare o public.shop_orders%rowtype;r public.shop_payment_receipts%rowtype;
begin
 if token is null or token !~ '^[a-f0-9]{64}$' then raise exception 'Захиалгын холбоос буруу байна.';end if;
 select * into o from public.shop_orders where tracking_token=token;
 if not found then raise exception 'Захиалга олдсонгүй.';end if;
 if o.payment_method='cod' then return jsonb_build_object('method','cod','status',o.payment_status,'amount',o.total);end if;
 if o.payment_method is distinct from 'bank_transfer' then return jsonb_build_object('method',null);end if;
 select * into r from public.shop_payment_receipts where order_id=o.id;
 return jsonb_build_object('method',o.payment_method,'status',o.payment_status,'account',o.payment_account,'amount',o.total,'reference',o.order_number,'cancelled',o.status='cancelled','submitted_at',r.submitted_at,'checked_at',o.payment_checked_at,'rejection',o.payment_rejection);
end;$$;
create or replace function public.submit_payment_receipt(token text,image_base64 text,mime text) returns boolean language plpgsql security definer set search_path='' as $$
declare o public.shop_orders%rowtype;bytes bytea;hex text;old public.shop_payment_receipts%rowtype;
begin
 if token is null or token !~ '^[a-f0-9]{64}$' then raise exception 'Захиалгын холбоос буруу байна.';end if;
 if image_base64 is null or length(image_base64)>1398104 or mime is null or mime not in ('image/jpeg','image/png','image/webp') then raise exception 'JPG, PNG, WEBP зураг 1 MB хүртэл байна.';end if;
 bytes=decode(image_base64,'base64');hex=encode(substring(bytes from 1 for 12),'hex');
 if octet_length(bytes) not between 12 and 1048576 or not ((mime='image/jpeg' and left(hex,6)='ffd8ff') or (mime='image/png' and left(hex,16)='89504e470d0a1a0a') or (mime='image/webp' and left(hex,8)='52494646' and substring(hex from 17 for 8)='57454250')) then raise exception 'Зургийн файл буруу байна.';end if;
 select * into o from public.shop_orders where tracking_token=token for update;
 if not found or o.payment_method is distinct from 'bank_transfer' then raise exception 'Шилжүүлгийн захиалга олдсонгүй.';end if;
 if o.status='cancelled' or o.payment_status not in ('awaiting_payment','rejected') then raise exception 'Энэ төлөвт баримт оруулах боломжгүй.';end if;
 select * into old from public.shop_payment_receipts where order_id=o.id;
 if old.attempts>=10 then raise exception 'Баримт олон удаа илгээгдсэн байна. Дэлгүүртэй холбогдоно уу.';end if;
 insert into public.shop_payment_receipts(order_id,image_data,mime_type) values(o.id,bytes,mime)
 on conflict(order_id) do update set image_data=excluded.image_data,mime_type=excluded.mime_type,receipt_id=gen_random_uuid(),submitted_at=now(),attempts=shop_payment_receipts.attempts+1;
 update public.shop_orders set payment_status='checking',payment_rejection=null,payment_checked_at=null,payment_checked_by=null,updated_at=now() where id=o.id;
 return true;
end;$$;
create or replace function public.admin_payment_receipt(order_id uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare r public.shop_payment_receipts%rowtype;
begin
 if not public.is_shop_admin() then raise exception 'Админ эрх шаардлагатай.';end if;
 select * into r from public.shop_payment_receipts where shop_payment_receipts.order_id=admin_payment_receipt.order_id;
 if not found then return null;end if;
 return jsonb_build_object('receipt_id',r.receipt_id,'mime',r.mime_type,'base64',encode(r.image_data,'base64'),'submitted_at',r.submitted_at);
end;$$;
create or replace function public.review_bank_payment(order_id uuid,receipt_id uuid,approve boolean,reason text default '') returns boolean language plpgsql security definer set search_path='' as $$
declare o public.shop_orders%rowtype;r public.shop_payment_receipts%rowtype;
begin
 if not public.is_shop_admin() then raise exception 'Админ эрх шаардлагатай.';end if;
 if approve is null or char_length(coalesce(reason,''))>500 or (not approve and trim(coalesce(reason,''))='') then raise exception 'Буцаасан шалтгаанаа оруулна уу (500 тэмдэгт хүртэл).';end if;
 select * into o from public.shop_orders where id=order_id for update;
 select * into r from public.shop_payment_receipts where shop_payment_receipts.order_id=review_bank_payment.order_id;
 if o.id is null or o.status='cancelled' or o.payment_status is distinct from 'checking' or r.receipt_id is distinct from receipt_id then raise exception 'CONCURRENT: Баримт эсвэл төлөв өөрчлөгдсөн байна. Дахин нээнэ үү.';end if;
 update public.shop_orders set payment_status=case when approve then 'paid' else 'rejected' end,payment_checked_at=now(),payment_checked_by=auth.uid(),payment_rejection=case when approve then null else trim(reason) end,updated_at=now() where id=order_id;
 return true;
end;$$;
revoke all on function public.get_order_payment(text),public.submit_payment_receipt(text,text,text),public.admin_payment_receipt(uuid),public.review_bank_payment(uuid,uuid,boolean,text) from public;
grant execute on function public.get_order_payment(text),public.submit_payment_receipt(text,text,text) to anon,authenticated;
grant execute on function public.admin_payment_receipt(uuid),public.review_bank_payment(uuid,uuid,boolean,text) to authenticated;
create or replace function public.confirm_cod_payment(order_id uuid) returns boolean language plpgsql security definer set search_path='' as $$
begin
 if not public.is_shop_admin() then raise exception 'Админ эрх шаардлагатай.';end if;
 update public.shop_orders set payment_status='paid',payment_checked_at=now(),payment_checked_by=auth.uid(),updated_at=now() where id=order_id and payment_method='cod' and payment_status='unpaid' and status in ('shipping','completed');
 if not found then raise exception 'Хүргэлтэд гарсан эсвэл хүргэгдсэн, төлбөр хүлээж буй захиалга сонгоно уу.';end if;return true;
end;$$;
revoke all on function public.confirm_cod_payment(uuid) from public;
grant execute on function public.confirm_cod_payment(uuid) to authenticated;
-- Reuse admin content editor, preserving every existing section and revision checks.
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
 insert into public.shop_orders(customer_name,phone,address,note,items,subtotal,delivery_fee,total,request_key,request_hash,payment_method)
 values(trim(customer->>'name'),phone_value,trim(customer->>'address'),coalesce(customer->>'note',''),line_items,subtotal,fee,subtotal+fee,request_id,fingerprint,customer->>'payment_method') returning * into new_order;
 return jsonb_build_object('order_number',new_order.order_number,'total',new_order.total,'tracking_token',new_order.tracking_token);
end;$$;

create or replace function public.save_shop_content(section_key text,section_value jsonb,expected_revision bigint) returns bigint
language plpgsql security definer set search_path='' as $$
declare current_row public.shop_settings%rowtype;new_content jsonb;
begin
 if not public.is_shop_admin() then raise exception 'Админ эрх шаардлагатай.' using errcode='42501';end if;
 if section_key not in ('brand','announcement','navigation','hero','benefits','categories','catalog','promotion','footer','policies','checkout','bank_transfer','theme') or jsonb_typeof(section_value)<>'object' then raise exception 'Сайтын хэсэг буруу байна.';end if;
 if pg_column_size(section_value)>200000 then raise exception 'Контент хэт том байна.';end if;
 if section_key='checkout' and (coalesce((section_value->>'delivery_fee')::bigint,0)<0 or coalesce((section_value->>'delivery_fee')::bigint,0)>100000000) then raise exception 'Хүргэлтийн төлбөр буруу байна.';end if;
 if section_key='bank_transfer' and coalesce((section_value->>'enabled')::boolean,false) and (trim(coalesce(section_value->>'bank',''))='' or trim(coalesce(section_value->>'account',''))='' or trim(coalesce(section_value->>'holder',''))='') then raise exception 'Банк, данс, эзэмшигчийн нэрийг бүрэн оруулна уу.';end if;
 select * into current_row from public.shop_settings where id=1 for update;
 if current_row.content_revision<>expected_revision then raise exception 'CONCURRENT';end if;
 new_content=jsonb_set(coalesce(current_row.site_content,'{}'::jsonb),array[section_key],section_value,true);
 update public.shop_settings set site_content=new_content,content_revision=content_revision+1,
 store_name=case when section_key='brand' then coalesce(nullif(section_value->>'name',''),store_name) else store_name end,
 delivery_text=case when section_key='policies' then coalesce(nullif(section_value->>'delivery_text',''),delivery_text) else delivery_text end,
 ticker_text=case when section_key='announcement' then coalesce(nullif(section_value#>>'{messages,0,text}',''),ticker_text) else ticker_text end where id=1;
 return current_row.content_revision+1;
end;$$;
revoke all on function public.save_shop_content(text,jsonb,bigint) from public;
grant execute on function public.save_shop_content(text,jsonb,bigint) to authenticated;

notify pgrst,'reload schema';
commit;
