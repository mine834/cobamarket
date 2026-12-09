begin;
alter table public.shop_orders add column if not exists deleted_at timestamptz;
alter table public.shop_orders add column if not exists deleted_by uuid references auth.users(id);
create or replace function public.trash_shop_order(order_id uuid,restore boolean default false) returns boolean language plpgsql security definer set search_path='' as $$
declare o public.shop_orders%rowtype;
begin
 if not public.is_shop_admin() then raise exception 'Админ эрх шаардлагатай.' using errcode='42501';end if;
 if restore is null then raise exception 'Үйлдэл буруу байна.';end if;
 select * into o from public.shop_orders where id=order_id for update;
 if not found then raise exception 'Захиалга олдсонгүй.';end if;
 if not restore and o.status not in ('completed','cancelled') then raise exception 'Эхлээд захиалгыг дуусгах эсвэл цуцална уу.';end if;
 if (restore and o.deleted_at is null) or (not restore and o.deleted_at is not null) then return true;end if;
 update public.shop_orders set deleted_at=case when restore then null else now() end,deleted_by=case when restore then null else auth.uid() end,updated_at=now() where id=order_id;
 return true;
end;$$;
revoke all on function public.trash_shop_order(uuid,boolean) from public;
grant execute on function public.trash_shop_order(uuid,boolean) to authenticated;
notify pgrst,'reload schema';
commit;
