begin;
create or replace function public.delete_product_option(option_kind text,option_key text,expected_updated_at timestamptz)
returns void language plpgsql security definer set search_path='' as $$
declare current_stamp timestamptz;
begin
 if not public.is_shop_admin() then raise exception 'Админ эрх шаардлагатай.';end if;
 if option_kind='source' then
  select updated_at into current_stamp from public.shop_product_sources where source_key=option_key for update;
 elsif option_kind='status' then
  select updated_at into current_stamp from public.shop_product_statuses where status_key=option_key for update;
 else raise exception 'Төрөл буруу.';end if;
 if current_stamp is null then raise exception 'Энэ нэр аль хэдийн устсан байна.';end if;
 if current_stamp is distinct from expected_updated_at then raise exception 'CONCURRENT';end if;
 if option_kind='source' then
  update public.products set supplier_key=null where supplier_key=option_key;
  delete from public.shop_product_sources where source_key=option_key;
 else
  update public.products set custom_status_key=null where custom_status_key=option_key;
  delete from public.shop_product_statuses where status_key=option_key;
 end if;
end;$$;
revoke all on function public.delete_product_option(text,text,timestamptz) from public,anon;
grant execute on function public.delete_product_option(text,text,timestamptz) to authenticated;
notify pgrst,'reload schema';
commit;
