-- Staged ledger. Apply after the approved-device schema, before deploying this client.
begin;
create table public.tradeledger_invoices(
 id uuid primary key, author text not null references public.tradeledger_members(code),
 outlet text not null check(length(trim(outlet)) between 1 and 100), request_items jsonb not null, issued_at timestamptz not null default now()
);
create table public.tradeledger_invoice_lines(
 invoice uuid not null references public.tradeledger_invoices(id), line_no integer not null,
 product_page integer not null, product_slot integer not null, product_name text not null,
 unit text not null check(unit in ('piece','carton')), quantity integer not null check(quantity>0),
 pieces_per_unit integer not null check(pieces_per_unit>0), selling_per_piece numeric(14,2) not null check(selling_per_piece>=0),
 primary key(invoice,line_no)
);
create table tradeledger_private.sourcing(
 page integer,slot integer,cost_per_piece numeric(14,2) not null check(cost_per_piece>=0),
 primary key(page,slot), foreign key(page,slot) references public.tradeledger_catalog(page,slot)
);
create table tradeledger_private.invoice_costs(
 invoice uuid,line_no integer,cost_per_piece numeric(14,2),primary key(invoice,line_no),
 foreign key(invoice,line_no) references public.tradeledger_invoice_lines(invoice,line_no)
);
create table public.tradeledger_cash_events(
 id uuid primary key, invoice uuid not null references public.tradeledger_invoices(id), author text not null references public.tradeledger_members(code),
 kind text not null check(kind in ('delivery','collection')), amount numeric(14,2) not null check(amount>=0), recorded_at timestamptz not null default now()
);
create unique index tradeledger_one_delivery on public.tradeledger_cash_events(invoice) where kind='delivery';
create table public.tradeledger_expenses(
 id uuid primary key, author text not null references public.tradeledger_members(code),
 description text not null check(length(trim(description)) between 1 and 200), amount numeric(14,2) not null check(amount>0), recorded_at timestamptz not null default now()
);
alter table public.tradeledger_invoices enable row level security;
alter table public.tradeledger_invoice_lines enable row level security;
alter table public.tradeledger_cash_events enable row level security;
alter table public.tradeledger_expenses enable row level security;
alter table tradeledger_private.sourcing enable row level security;
alter table tradeledger_private.invoice_costs enable row level security;
revoke all on public.tradeledger_invoices,public.tradeledger_invoice_lines,public.tradeledger_cash_events,public.tradeledger_expenses,tradeledger_private.sourcing,tradeledger_private.invoice_costs from public,anon,authenticated;
grant select on public.tradeledger_invoices,public.tradeledger_invoice_lines,public.tradeledger_cash_events,public.tradeledger_expenses to authenticated;
create policy invoices_team on public.tradeledger_invoices for select to authenticated using ((select tradeledger_private.bound_member()) is not null);
create policy line_team on public.tradeledger_invoice_lines for select to authenticated using ((select tradeledger_private.bound_member()) is not null);
create policy cash_team on public.tradeledger_cash_events for select to authenticated using ((select tradeledger_private.bound_member()) is not null);
create policy expenses_team on public.tradeledger_expenses for select to authenticated using ((select tradeledger_private.bound_member()) is not null);
create function public.tradeledger_save_cost(product_page integer,product_slot integer,amount numeric) returns void
language plpgsql security definer set search_path='' as $$
begin
 if tradeledger_private.bound_member() is distinct from '01' then raise exception 'Management access required';end if;
 insert into tradeledger_private.sourcing values(product_page,product_slot,amount)
 on conflict(page,slot) do update set cost_per_piece=excluded.cost_per_piece;
end $$;
create function public.tradeledger_issue_invoice(request_id uuid,shop text,items jsonb) returns uuid
language plpgsql security definer set search_path='' as $$
declare actor text:=tradeledger_private.bound_member(); entry jsonb; product public.tradeledger_catalog; idx integer:=0; multiplier integer;
begin
 if actor is null then raise exception 'Device approval required';end if;
 if jsonb_typeof(items) is distinct from 'array' or jsonb_array_length(items) not between 1 and 100 then raise exception 'Invalid invoice';end if;
 insert into public.tradeledger_invoices(id,author,outlet,request_items) values(request_id,actor,trim(shop),items) on conflict(id) do nothing;
 if not found then
 if not exists(select from public.tradeledger_invoices where id=request_id and author=actor and outlet=trim(shop) and request_items=items) then raise exception 'Reference conflict';end if;
 return request_id;end if;
 for entry in select value from jsonb_array_elements(items) loop
 select * into strict product from public.tradeledger_catalog where page=(entry->>'page')::integer and slot=(entry->>'slot')::integer for share;
 if product.price is null then raise exception 'Set a selling price before ordering';end if;
 multiplier:=case entry->>'unit' when 'piece' then 1 when 'carton' then product.units_per_carton end;
 if multiplier is null then raise exception 'Verified carton size required';end if;
 idx:=idx+1;
 insert into public.tradeledger_invoice_lines values(request_id,idx,product.page,product.slot,product.en,entry->>'unit',(entry->>'quantity')::integer,multiplier,product.price);
 insert into tradeledger_private.invoice_costs values(request_id,idx,(select cost_per_piece from tradeledger_private.sourcing where page=product.page and slot=product.slot));
 end loop;
 return request_id;
end $$;
create function public.tradeledger_record_cash(request_id uuid,invoice_id uuid,event_kind text,collected numeric) returns uuid
language plpgsql security definer set search_path='' as $$
declare actor text:=tradeledger_private.bound_member(); billed numeric; paid numeric; delivered boolean;
begin
 if actor is null then raise exception 'Device approval required';end if;
 perform 1 from public.tradeledger_invoices where id=invoice_id for update;
 if not found then raise exception 'Invoice unavailable';end if;
 if exists(select from public.tradeledger_cash_events where id=request_id and invoice=invoice_id and author=actor and kind=event_kind and amount=collected) then return request_id;end if;
 select sum(quantity::numeric*pieces_per_unit*selling_per_piece) into billed from public.tradeledger_invoice_lines where invoice=invoice_id;
 select coalesce(sum(amount),0),coalesce(bool_or(kind='delivery'),false) into paid,delivered from public.tradeledger_cash_events where invoice=invoice_id;
 if collected is null or collected<>round(collected,2) or collected<0 or collected>billed-paid or (event_kind='delivery' and delivered) or (event_kind='collection' and (not delivered or collected=0)) then raise exception 'Invalid receipt';end if;
 insert into public.tradeledger_cash_events(id,invoice,author,kind,amount) values(request_id,invoice_id,actor,event_kind,collected);
 return request_id;
end $$;
create function public.tradeledger_record_expense(request_id uuid,memo text,spent numeric) returns uuid
language plpgsql security definer set search_path='' as $$
declare actor text:=tradeledger_private.bound_member();
begin
 if actor is null then raise exception 'Device approval required';end if;
 insert into public.tradeledger_expenses(id,author,description,amount) values(request_id,actor,trim(memo),spent) on conflict(id) do nothing;
 if not found and not exists(select from public.tradeledger_expenses where id=request_id and author=actor and description=trim(memo) and amount=spent) then raise exception 'Reference conflict';end if;
 return request_id;
end $$;
create or replace function public.tradeledger_today() returns table(sales numeric,count bigint,outlets bigint)
language sql stable security invoker set search_path='' as $$
 with boundary as(select date_trunc('day',now() at time zone 'Asia/Kuala_Lumpur') at time zone 'Asia/Kuala_Lumpur' as start_time)
 select (select coalesce(sum(amount),0) from public.tradeledger_cash_events,boundary where recorded_at>=start_time),
 count(*),count(distinct lower(trim(outlet))) from public.tradeledger_invoices,boundary where issued_at>=start_time having (select tradeledger_private.bound_member()) is not null
$$;
revoke all on function public.tradeledger_save_cost(integer,integer,numeric), public.tradeledger_issue_invoice(uuid,text,jsonb), public.tradeledger_record_cash(uuid,uuid,text,numeric), public.tradeledger_record_expense(uuid,text,numeric) from public,anon;
grant execute on function public.tradeledger_save_cost(integer,integer,numeric), public.tradeledger_issue_invoice(uuid,text,jsonb), public.tradeledger_record_cash(uuid,uuid,text,numeric), public.tradeledger_record_expense(uuid,text,numeric) to authenticated;
commit;
