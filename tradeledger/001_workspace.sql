begin;
create table public.tradeledger_members (
 code text primary key check (code in ('01','02','03','04')),
 display_name text not null check (length(trim(display_name)) between 1 and 60),
 photo text check (length(photo) <= 180000 and photo ~ '^data:image/jpeg;base64,[A-Za-z0-9+/=]+$'),
 can_manage_settings boolean generated always as (code='01') stored
);
create schema tradeledger_private;
revoke all on schema tradeledger_private from public, anon, authenticated;
grant usage on schema tradeledger_private to authenticated;
create table public.tradeledger_devices (
 session_id uuid primary key default ((auth.jwt()->>'session_id')::uuid) references auth.sessions(id) on delete cascade,
 user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
 code text not null references public.tradeledger_members(code),
 status text not null default 'pending' check(status in ('pending','approved','revoked')),
 requested_at timestamptz not null default now()
);
alter table public.tradeledger_devices enable row level security;
revoke all on public.tradeledger_devices from public, anon, authenticated;
grant select(status,code,user_id,session_id),insert(code) on public.tradeledger_devices to authenticated;
create policy own_device_status on public.tradeledger_devices for select to authenticated using
 (user_id=(select auth.uid()) and session_id=((select auth.jwt())->>'session_id')::uuid);
create policy new_device_request on public.tradeledger_devices for insert to authenticated with check
 (user_id=(select auth.uid()) and session_id=((select auth.jwt())->>'session_id')::uuid and status='pending'
 and ((select auth.jwt())->>'is_anonymous')='true');
-- Project owner reviews the specific request in the project dashboard. No client has UPDATE.
create function tradeledger_private.device_transition() returns trigger language plpgsql set search_path='' as $$
begin
 if new.session_id<>old.session_id or new.user_id<>old.user_id or new.code<>old.code or new.requested_at<>old.requested_at
 or not ((old.status='pending' and new.status='approved' and old.requested_at>now()-interval '24 hours')
 or (old.status in ('pending','approved') and new.status='revoked')) then
 raise exception 'Invalid device approval transition'; end if;
 return new;
end $$;
create trigger check_device_transition before update on public.tradeledger_devices for each row execute function tradeledger_private.device_transition();
create function tradeledger_private.bound_member() returns text language sql stable security invoker set search_path='' as $$
 select code from public.tradeledger_devices where user_id=(select auth.uid()) and session_id=((select auth.jwt())->>'session_id')::uuid and status='approved'
$$;
revoke all on function tradeledger_private.bound_member() from public,anon;
grant execute on function tradeledger_private.bound_member() to authenticated;
create table public.tradeledger_orders (
 id uuid primary key default gen_random_uuid(),
 author uuid not null default auth.uid() references auth.users(id),
 product_id text not null check (product_id ~ '^[0-9]+-[0-9]$'),
 outlet text check (length(trim(outlet)) between 1 and 100),
 total numeric(14,2) check(total >= 0),
 quantity integer not null check (quantity > 0),
 created_at timestamptz not null default now()
);
create table public.tradeledger_chat (
 id uuid primary key default gen_random_uuid(),
 author uuid not null default auth.uid() references auth.users(id),
 body text not null check (length(trim(body)) between 1 and 2000),
 created_at timestamptz not null default now()
);
create table public.tradeledger_settings (
 id boolean primary key default true check (id),
 brand text not null default 'Member workspace' check (length(trim(brand)) between 1 and 60),
 labels jsonb not null default '{}' check (jsonb_typeof(labels)='object'),
 categories text[] not null default array[]::text[],
 tile_order text[] not null default array['Catalogue','Orders','Reports','Chat','Settings'],
 theme text not null default 'Forest' check (theme='Forest')
);
insert into public.tradeledger_settings default values;
alter table public.tradeledger_members enable row level security;
alter table public.tradeledger_orders enable row level security;
alter table public.tradeledger_chat enable row level security;
alter table public.tradeledger_settings enable row level security;
revoke all on public.tradeledger_members, public.tradeledger_orders, public.tradeledger_chat, public.tradeledger_settings from public, anon, authenticated;
grant select on public.tradeledger_members, public.tradeledger_orders, public.tradeledger_chat, public.tradeledger_settings to authenticated;
grant update (photo) on public.tradeledger_members to authenticated;
create policy own_photo on public.tradeledger_members for update to authenticated using (code=(select tradeledger_private.bound_member())) with check (code=(select tradeledger_private.bound_member()));
grant insert (product_id,quantity,outlet,total) on public.tradeledger_orders to authenticated;
grant insert (body) on public.tradeledger_chat to authenticated;
grant update (brand,labels,tile_order) on public.tradeledger_settings to authenticated;
create policy own_membership on public.tradeledger_members for select to authenticated using (code=(select tradeledger_private.bound_member()));
create policy orders_read on public.tradeledger_orders for select to authenticated using ((select tradeledger_private.bound_member()) is not null);
create policy orders_create on public.tradeledger_orders for insert to authenticated with check(author=(select auth.uid()) and (select tradeledger_private.bound_member()) is not null);
create policy chat_read on public.tradeledger_chat for select to authenticated using ((select tradeledger_private.bound_member()) is not null);
create policy chat_create on public.tradeledger_chat for insert to authenticated with check(author=(select auth.uid()) and (select tradeledger_private.bound_member()) is not null);
create policy settings_read on public.tradeledger_settings for select to authenticated using ((select tradeledger_private.bound_member()) is not null);
create policy settings_manage on public.tradeledger_settings for update to authenticated using ((select tradeledger_private.bound_member())='01') with check((select tradeledger_private.bound_member())='01');
create function public.tradeledger_today() returns table(sales numeric, count bigint, outlets bigint)
language sql stable security invoker set search_path='' as $$
 -- Collection events are required to report sales. An order total is not a receipt.
 select null::numeric, count(*),
 case when count(*)=count(outlet) then count(distinct lower(trim(outlet))) end
 from public.tradeledger_orders where created_at >= (date_trunc('day', now() at time zone 'Asia/Kuala_Lumpur') at time zone 'Asia/Kuala_Lumpur')
 having (select tradeledger_private.bound_member()) is not null
$$;
revoke all on function public.tradeledger_today() from public, anon;
grant execute on function public.tradeledger_today() to authenticated;
create table public.tradeledger_catalog (
 page integer not null check (page > 0), slot integer not null check (slot between 0 and 9),
 serial text not null, category text not null, ms text not null, en text not null, bn text not null,
 price numeric check(price >= 0), pack_size text, units_per_carton integer check(units_per_carton > 0), primary key(page,slot)
);
create table public.tradeledger_artwork (
 name text primary key, uri text not null check(uri ~ '^data:image/webp;base64,[A-Za-z0-9+/=]+$')
);
alter table public.tradeledger_catalog enable row level security;
alter table public.tradeledger_artwork enable row level security;
revoke all on public.tradeledger_catalog,public.tradeledger_artwork from public,anon,authenticated;
grant select on public.tradeledger_catalog,public.tradeledger_artwork to authenticated;
create policy member_catalog on public.tradeledger_catalog for select to authenticated using((select tradeledger_private.bound_member()) is not null);
create policy member_artwork on public.tradeledger_artwork for select to authenticated using((select tradeledger_private.bound_member()) is not null);
grant update (price) on public.tradeledger_catalog to authenticated;
create policy manage_prices on public.tradeledger_catalog for update to authenticated
 using((select tradeledger_private.bound_member())='01')
 with check((select tradeledger_private.bound_member())='01');
create function public.tradeledger_set_price(catalog_page integer, catalog_slot integer, new_price numeric)
returns numeric language plpgsql security invoker set search_path='' as $$
begin
 update public.tradeledger_catalog set price=new_price where page=catalog_page and slot=catalog_slot;
 if not found then raise exception 'Price update unavailable'; end if;
 return new_price;
end
$$;
revoke all on function public.tradeledger_set_price(integer,integer,numeric) from public, anon;
grant execute on function public.tradeledger_set_price(integer,integer,numeric) to authenticated;
commit;
