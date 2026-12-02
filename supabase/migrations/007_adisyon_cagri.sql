-- Avlu 007: masa adisyonu (hesap), masa ödemeleri, garson çağır / hesap iste

-- ---------------------------------------------------------------- adisyon
create table public.tabs (
  id         uuid primary key default gen_random_uuid(),
  src        text not null check (src like 'masa-%'),
  status     text not null default 'acik' check (status in ('acik','kapali')),
  discount   numeric(10,2) not null default 0 check (discount >= 0),
  note       text not null default '',
  opened_at  timestamptz not null default now(),
  closed_at  timestamptz,
  closed_by  uuid references auth.users (id) on delete set null
);
create unique index tabs_one_open on public.tabs (src) where status = 'acik';
create index tabs_closed_idx on public.tabs (closed_at desc);

create table public.tab_payments (
  id         uuid primary key default gen_random_uuid(),
  tab_id     uuid not null references public.tabs (id) on delete cascade,
  amount     numeric(10,2) not null check (amount > 0),
  method     text not null check (method in ('nakit','kart','diger')),
  note       text not null default '',
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid() references auth.users (id) on delete set null
);
create index tab_payments_tab_idx on public.tab_payments (tab_id);
create index tab_payments_created_idx on public.tab_payments (created_at);

alter table public.orders add column tab_id uuid references public.tabs (id) on delete set null;
create index orders_tab_idx on public.orders (tab_id);

alter table public.tabs enable row level security;
alter table public.tab_payments enable row level security;
-- masa hesabında misafir bilgisi yok: tüm personel görür, ödeme alır; yalnızca yönetici ödeme siler
create policy tabs_read on public.tabs for select to authenticated using ((select private.is_staff()));
create policy tabs_ins  on public.tabs for insert to authenticated with check ((select private.is_staff()));
create policy tabs_upd  on public.tabs for update to authenticated using ((select private.is_staff()) and status = 'acik') with check ((select private.is_staff()));
create policy tpay_read on public.tab_payments for select to authenticated using ((select private.is_staff()));
create policy tpay_ins  on public.tab_payments for insert to authenticated with check ((select private.is_staff()) and exists (select 1 from public.tabs t where t.id = tab_id and t.status = 'acik'));
create policy tpay_del  on public.tab_payments for delete to authenticated using ((select private.has_role('yonetici')));

-- açık adisyonu getir ya da aç
create or replace function private.open_tab(p_src text) returns uuid
language plpgsql security definer set search_path = public as $$
declare v uuid;
begin
  insert into tabs (src) values (p_src) on conflict (src) where status = 'acik' do nothing;
  select id into v from tabs where src = p_src and status = 'acik';
  return v;
end $$;
revoke all on function private.open_tab(text) from public, anon, authenticated;

-- adisyonun özeti: sipariş toplamı, kartla ödenen, alınan ödemeler, indirim, kalan
create or replace function private.tab_totals(p_tab uuid)
returns table (total numeric, online numeric, paid numeric, discount numeric, remaining numeric)
language sql stable security definer set search_path = public as $$
  select t.total, t.online, t.paid, t.discount, greatest(t.total - t.online - t.paid - t.discount, 0)
  from (select
    coalesce((select sum(o.total) from orders o where o.tab_id = p_tab), 0) total,
    coalesce((select sum(o.total) from orders o where o.tab_id = p_tab and o.paid), 0) online,
    coalesce((select sum(p.amount) from tab_payments p where p.tab_id = p_tab), 0) paid,
    (select discount from tabs where id = p_tab) discount) t;
$$;
revoke all on function private.tab_totals(uuid) from public, anon;
grant execute on function private.tab_totals(uuid) to authenticated;

-- hesabı kapat: kalan sıfır olmalı (indirim/ikram dahil)
create or replace function public.tab_close(p_tab uuid, p_discount numeric default 0, p_note text default '') returns void
language plpgsql security definer set search_path = public as $$
declare r record;
begin
  if not private.is_staff() then raise exception 'forbidden'; end if;
  if coalesce(p_discount, 0) < 0 then raise exception 'bad_discount'; end if;
  update tabs set discount = coalesce(p_discount, 0), note = left(coalesce(p_note, ''), 200) where id = p_tab and status = 'acik';
  if not found then raise exception 'not_open'; end if;
  select * into r from private.tab_totals(p_tab);
  if r.total - r.online - r.paid - r.discount > 0.009 then raise exception 'remaining:%', r.total - r.online - r.paid - r.discount; end if;
  update tabs set status = 'kapali', closed_at = now(), closed_by = auth.uid() where id = p_tab;
end $$;
revoke all on function public.tab_close(uuid, numeric, text) from public, anon, authenticated;
grant execute on function public.tab_close(uuid, numeric, text) to authenticated;

-- ---------------------------------------------------------------- garson çağır / hesap iste
create table public.calls (
  id         uuid primary key default gen_random_uuid(),
  src        text not null,
  kind       text not null check (kind in ('garson','hesap')),
  created_at timestamptz not null default now(),
  done_at    timestamptz,
  done_by    uuid references auth.users (id) on delete set null
);
create index calls_open_idx on public.calls (created_at) where done_at is null;
alter table public.calls enable row level security;
create policy calls_read on public.calls for select to authenticated using ((select private.is_staff()));
create policy calls_upd  on public.calls for update to authenticated using ((select private.is_staff())) with check ((select private.is_staff()));

create or replace function public.guest_call(p_code text, p_kind text) returns text
language plpgsql security definer set search_path = public as $$
begin
  if p_kind not in ('garson','hesap') then raise exception 'bad_kind'; end if;
  if not ((p_code like 'oda-%' and exists (select 1 from rooms where no = substr(p_code, 5)))
          or exists (select 1 from seating where code = p_code)) then raise exception 'bad_code'; end if;
  if p_kind = 'hesap' and p_code not like 'masa-%' then raise exception 'bad_kind'; end if;
  if exists (select 1 from calls where src = p_code and kind = p_kind and done_at is null) then return 'zaten'; end if;
  if (select count(*) from calls where src = p_code and created_at > now() - interval '10 minutes') >= 6 then raise exception 'too_many'; end if;
  insert into calls (src, kind) values (p_code, p_kind);
  return 'ok';
end $$;

-- misafirin masa hesabını görmesi (yalnızca o masanın açık adisyonu; kişisel bilgi yok)
create or replace function public.guest_tab(p_code text) returns json
language plpgsql stable security definer set search_path = public as $$
declare v uuid; r record;
begin
  if p_code not like 'masa-%' then return null; end if;
  select id into v from tabs where src = p_code and status = 'acik';
  if v is null then return json_build_object('open', false); end if;
  select * into r from private.tab_totals(v);
  return json_build_object('open', true, 'total', r.total, 'paid', r.online + r.paid, 'discount', r.discount, 'remaining', r.remaining,
    'items', coalesce((select json_agg(json_build_object('name', e->>'name', 'en', e->>'en', 'q', (e->>'q')::int, 'price', (e->>'price')::numeric))
                       from orders o, jsonb_array_elements(o.items) e where o.tab_id = v), '[]'::json));
end $$;

revoke all on function public.guest_call(text, text), public.guest_tab(text) from public, anon, authenticated;
grant execute on function public.guest_call(text, text), public.guest_tab(text) to anon, authenticated;

-- ---------------------------------------------------------------- masa siparişi açık adisyona bağlanır
create or replace function public.place_order(p_code text, p_items jsonb, p_note text default '') returns uuid
language plpgsql security definer set search_path = public as $$
declare v_items jsonb := '[]'; v_total numeric := 0; r record; v_id uuid; v_tab uuid;
begin
  if not ((p_code like 'oda-%' and exists (select 1 from rooms where no = substr(p_code, 5)))
          or exists (select 1 from seating where code = p_code)) then
    raise exception 'bad_code';
  end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) not between 1 and 30 then
    raise exception 'bad_items';
  end if;
  if (select count(*) from orders where src = p_code and created_at > now() - interval '10 minutes') >= 15 then
    raise exception 'too_many';
  end if;
  for r in
    select m.id, m.name, m.en, m.price, (e->>'q')::int as q
    from jsonb_array_elements(p_items) e
    join menu_items m on m.id = (e->>'id')::uuid and m.available
  loop
    if r.q is null or r.q < 1 or r.q > 20 then raise exception 'bad_qty'; end if;
    v_items := v_items || jsonb_build_array(jsonb_build_object('id', r.id, 'name', r.name, 'en', r.en, 'price', r.price, 'q', r.q));
    v_total := v_total + r.price * r.q;
  end loop;
  if jsonb_array_length(v_items) = 0 then raise exception 'bad_items'; end if;
  if p_code like 'masa-%' then v_tab := private.open_tab(p_code); end if;
  insert into orders (src, items, note, total, tab_id)
    values (p_code, v_items, left(coalesce(p_note, ''), 300), v_total, v_tab)
    returning id into v_id;
  return v_id;
end $$;

alter publication supabase_realtime add table public.tabs, public.tab_payments, public.calls;
