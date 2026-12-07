-- Coba Market v2 — одоогийн Coba Market төсөл дээр нэг удаа ажиллуулна.
-- Өмнөх админ хэрэглэгч, бараа, мэдээллийг устгахгүй.
begin;
create or replace function public.is_shop_admin() returns boolean
language sql stable security definer set search_path = ''
as $$ select exists(select 1 from public.admin_users where id=(select auth.uid())); $$;
revoke all on function public.is_shop_admin() from public;
grant execute on function public.is_shop_admin() to anon,authenticated;

alter table public.products add column if not exists subcategory text not null default '';
alter table public.products add column if not exists source_id text;
alter table public.products add column if not exists source_url text;
alter table public.products add column if not exists source_checked_at timestamptz;
alter table public.products add column if not exists source_meta jsonb not null default '{}'::jsonb;
alter table public.products add column if not exists updated_at timestamptz not null default now();
alter table public.products alter column stock drop not null;
alter table public.products alter column stock drop default;
create unique index if not exists products_source_id_key on public.products(source_id);
create index if not exists products_active_category_idx on public.products(active,subcategory);
alter table public.products enable row level security;
revoke all on public.products from anon,authenticated;
grant select on public.products to anon,authenticated;
grant insert,update on public.products to authenticated;
grant usage,select on sequence public.products_id_seq to authenticated;
drop policy if exists products_read on public.products;
create policy products_read on public.products for select to anon,authenticated using(active or public.is_shop_admin());
drop policy if exists products_add on public.products;
create policy products_add on public.products for insert to authenticated with check(public.is_shop_admin());
drop policy if exists products_edit on public.products;
create policy products_edit on public.products for update to authenticated using(public.is_shop_admin()) with check(public.is_shop_admin());
create or replace function public.shop_updated_at() returns trigger language plpgsql set search_path='' as $$ begin new.updated_at=now();return new;end; $$;
drop trigger if exists shop_product_updated_at on public.products;
create trigger shop_product_updated_at before update on public.products for each row execute function public.shop_updated_at();

alter table public.shop_settings add column if not exists site_content jsonb;
alter table public.shop_settings add column if not exists content_revision bigint not null default 0;
create or replace function public.save_shop_content(section_key text,section_value jsonb,expected_revision bigint) returns bigint
language plpgsql security definer set search_path='' as $$
declare current_row public.shop_settings%rowtype;new_content jsonb;
begin
 if not public.is_shop_admin() then raise exception 'Админ эрх шаардлагатай.' using errcode='42501';end if;
 if section_key not in ('brand','announcement','navigation','hero','benefits','categories','catalog','promotion','footer','policies','checkout','theme') or jsonb_typeof(section_value)<>'object' then raise exception 'Сайтын хэсэг буруу байна.';end if;
 if pg_column_size(section_value)>200000 then raise exception 'Контент хэт том байна.';end if;
 if section_key='checkout' and (coalesce((section_value->>'delivery_fee')::bigint,0)<0 or coalesce((section_value->>'delivery_fee')::bigint,0)>100000000) then raise exception 'Хүргэлтийн төлбөр буруу байна.';end if;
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
create or replace function public.initialize_shop_content(initial_content jsonb) returns boolean language plpgsql security definer set search_path='' as $$
begin
 if not public.is_shop_admin() then raise exception 'Админ эрх шаардлагатай.' using errcode='42501';end if;
 if jsonb_typeof(initial_content)<>'object' or pg_column_size(initial_content)>1000000 then raise exception 'Контент буруу байна.';end if;
 update public.shop_settings set site_content=initial_content,content_revision=content_revision+1 where id=1 and site_content is null;
 return found;
end;$$;
revoke all on function public.initialize_shop_content(jsonb) from public;
grant execute on function public.initialize_shop_content(jsonb) to authenticated;

-- Өмнөх кодын жишээ бараануудыг устгахгүй, нийтлэхээ зогсооно.
update public.products set active=false where source_id is null and img like 'https://images.unsplash.com/%' and name in
('Шинэхэн авокадо','Чийгшүүлэх нүүрний серум','Олон зориулалтын цэвэрлэгч','Эко аяга таваг угаагч','Шинэхэн гүзээлзгэнэ','Шинэхэн талх','Өглөөний гранола','Арьс арчилгааны тос','Гар арчилгааны шингэн саван','Зөөлөн даавуун алчуур','Шүүслэг амтат жүрж');

-- Сайтын бүх зурагт нэг bucket. Зөвхөн админ файл нэмнэ.
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types) values('product-images','product-images',true,5242880,array['image/jpeg','image/png','image/webp']) on conflict(id) do nothing;
drop policy if exists coba_image_add on storage.objects;
create policy coba_image_add on storage.objects for insert to authenticated with check(bucket_id='product-images' and public.is_shop_admin());

create sequence if not exists public.shop_order_number_seq start 1001;
create table if not exists public.shop_orders(
 id uuid primary key default gen_random_uuid(),
 order_number text not null unique default ('CB-'||nextval('public.shop_order_number_seq')::text),
 customer_name text not null,phone text not null,address text not null,note text not null default '',
 items jsonb not null,subtotal bigint not null check(subtotal>0),delivery_fee bigint not null check(delivery_fee>=0),total bigint not null check(total=subtotal+delivery_fee),
 status text not null default 'new' check(status in ('new','confirmed','shipping','completed','cancelled')),
 created_at timestamptz not null default now(),updated_at timestamptz not null default now()
);
create index if not exists shop_orders_phone_created_idx on public.shop_orders(phone,created_at);
alter table public.shop_orders enable row level security;
revoke all on public.shop_orders from anon,authenticated;
grant select on public.shop_orders to authenticated;
drop policy if exists shop_orders_admin_read on public.shop_orders;
create policy shop_orders_admin_read on public.shop_orders for select to authenticated using(public.is_shop_admin());

create or replace function public.place_shop_order(customer jsonb,items jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare cfg jsonb;request record;p public.products%rowtype;line_items jsonb='[]'::jsonb;subtotal bigint=0;fee bigint;new_order public.shop_orders%rowtype;phone_value text;payload_items jsonb=items;
begin
 select site_content into cfg from public.shop_settings where id=1;
 if not coalesce((cfg#>>'{checkout,enabled}')::boolean,false) then raise exception 'Захиалга хүлээн авах тохиргоо хаалттай байна.';end if;
 if jsonb_typeof(customer)<>'object' or jsonb_typeof(payload_items)<>'array' or jsonb_array_length(payload_items) not between 1 and 50 then raise exception 'Захиалгын мэдээлэл буруу байна.';end if;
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
 insert into public.shop_orders(customer_name,phone,address,note,items,subtotal,delivery_fee,total)
 values(trim(customer->>'name'),phone_value,trim(customer->>'address'),coalesce(customer->>'note',''),line_items,subtotal,fee,subtotal+fee) returning * into new_order;
 return jsonb_build_object('order_number',new_order.order_number,'total',new_order.total);
end;$$;
revoke all on function public.place_shop_order(jsonb,jsonb) from public;
grant execute on function public.place_shop_order(jsonb,jsonb) to anon,authenticated;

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
 (o.status='confirmed' and next_status in ('shipping','cancelled')) or
 (o.status='shipping' and next_status in ('completed','cancelled'))
 ) then raise exception 'Захиалгын төлөвийг энэ дарааллаар солих боломжгүй.';end if;
 if next_status='cancelled' then
 for request in select (x->>'id')::bigint as product_id,(x->>'quantity')::integer as quantity from jsonb_array_elements(o.items) x order by (x->>'id')::bigint loop
 update public.products set stock=coalesce(stock,0)+request.quantity where id=request.product_id;
 end loop;
 end if;
 update public.shop_orders set status=next_status,updated_at=now() where id=order_id;
 return true;
end;$$;
revoke all on function public.set_shop_order_status(uuid,text,text) from public;
grant execute on function public.set_shop_order_status(uuid,text,text) to authenticated;
update public.shop_settings set site_content=jsonb_set(jsonb_set('{"brand":{"name":"Coba Market","tagline":"ӨДӨР БҮР, ТАНТАЙ","logo":"","search_placeholder":"Өнөөдөр танд юу хэрэгтэй вэ?"},"announcement":{"visible":true,"messages":[{"text":"Хүнсний бүтээгдэхүүнүүдтэй танилцаарай","target":"Бүгд"},{"text":"Хүргэлтийн нөхцөлтэй танилцаарай","target":"Хүргэлт"},{"text":"Шинээр ирсэн бүтээгдэхүүнүүд","target":"Шинэ"}]},"navigation":{"items":[{"label":"Бүх ангилал","target":"Бүгд"},{"label":"Хүнс","target":"Хүнс"},{"label":"Шинээр ирсэн","target":"Шинэ"},{"label":"Хямдрал","target":"Хямдрал"}],"right_text":"Таны сонголтыг, таны үүдэнд"},"hero":{"visible":true,"slides":[{"eyebrow":"ӨДӨР БҮРИЙГ ИЛҮҮ ХЯЛБАР","title":"Танд хэрэгтэй бүхэн.","accent":"Нэг дор.","description":"Хүнсний бүтээгдэхүүнээ нэр, ангилал, үнээр нь хялбархан сонгоорой.","button":"Бүтээгдэхүүн үзэх","target":"Бүгд","image1":"https://cdn.emartmall.mn/Resource/product_webp/024973cf-1395-4923-be40-2a93b4deddfa.webp","image2":"https://cdn.emartmall.mn/Resource/product_webp/78b00fa8-c901-4803-97e4-f600d617d44e.webp","label1":"Өдөр бүрийн сонголт","caption1":"Хэрэгтэй бүхнийг нэг дороос","label2":"Хүнсний бүтээгдэхүүнүүд","caption2":"Өөрт тохирох сонголтоо олоорой","background":"#f0edfb"}]},"benefits":{"visible":true,"items":[{"icon":"truck","title":"Хүргэлтийн мэдээлэл","subtitle":"Бүс, нөхцөлтэй танилцаарай","target":"Хүргэлт"},{"icon":"leaf","title":"Хүнсний олон сонголт","subtitle":"Ангиллаар нь хялбархан хай","target":"Бүгд"},{"icon":"shield","title":"Бүтээгдэхүүний мэдээлэл","subtitle":"Нэр, савлагаа, үнийг харьцуул","target":"Бүгд"},{"icon":"bag","title":"Танд зориулсан сагс","subtitle":"Сонголтоо хадгалаад үргэлжлүүл","target":"Сагс"}]},"categories":{"visible":true,"title":"Юу хайж байна вэ?","subtitle":"Хэрэгцээгээ ангиллаар нь сонгоорой.","link_text":"Бүх бүтээгдэхүүн","items":[{"title":"Жимс, хүнсний ногоо","subtitle":"Өдөр тутмын хүнс","image":"https://cdn.emartmall.mn/Resource/product_webp/024973cf-1395-4923-be40-2a93b4deddfa.webp","target":"Жимс, хүнсний ногоо","background":"#f3f0e8","visible":true},{"title":"Өдөр тутмын шинэ хүнс","subtitle":"Сүү, сүүн бүтээгдэхүүн болон бусад","image":"https://cdn.emartmall.mn/Resource/product_webp/78b00fa8-c901-4803-97e4-f600d617d44e.webp","target":"Өдөр тутмын шинэ хүнс","background":"#edf1f6","visible":true},{"title":"Амттан","subtitle":"Амтат сонголтууд","image":"https://cdn.emartmall.mn/Resource/product_webp/65a3a4ef-35ba-4796-9e1b-1ba673cbfb1a.webp","target":"Амттан","background":"#f8edef","visible":true}]},"catalog":{"visible":true,"title":"Хүнсний бүтээгдэхүүнүүд","subtitle":"Нэр, ангилал, үнээр нь сонгоорой.","new_title":"Шинээр ирсэн","sale_title":"Хямдралтай бүтээгдэхүүн","page_size":24,"show_source":false},"promotion":{"visible":true,"title":"Таны сонголт. Таны үүдэнд.","description":"Хүргэлтийн бүс болон захиалгын нөхцөлтэй танилцаарай.","button":"Хүргэлтийн мэдээлэл","target":"Хүргэлт","background":"#f0edfb"},"footer":{"description":"Өдөр бүрийн хэрэгцээ, нэг дор.","copyright":"© Coba Market","contact_label":"Холбоо барих","phone":"","email":"","address":"","hours":"","facebook":"","instagram":"","notice":""},"policies":{"delivery_title":"Хүргэлтийн мэдээлэл","delivery_text":"Хүргэлтийн нөхцөл ороогүй байна.","about_title":"Бидний тухай","about_text":"","returns_title":"Буцаалтын нөхцөл","returns_text":"Буцаалтын нөхцөл ороогүй байна."},"checkout":{"enabled":false,"title":"Захиалга илгээх","message":"Захиалга хүлээн авах тохиргоо одоогоор хийгдээгүй байна. Холбоо барих мэдээллээр лавлаарай.","delivery_fee":0},"theme":{"primary":"#5433eb","ink":"#242328","background":"#ffffff","card_radius":22}}'::jsonb,'{brand,name}',to_jsonb(store_name)),'{policies,delivery_text}',to_jsonb(delivery_text)),content_revision=content_revision+1 where id=1 and site_content is null;
commit;
