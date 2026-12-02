-- Avlu 001: kurulum
-- Yeni bir Supabase projesinde SQL Editor'e sırayla 001, 002 ... dosyalarını yapıştırıp Run'a bas.
-- Tekrar çalıştırmak güvenli değildir: tabloları yeniden kurmak için önce en alttaki "sıfırlama" bölümünü çalıştır.

create extension if not exists btree_gist with schema extensions;
create schema if not exists private;
revoke all on schema private from public, anon;
grant usage on schema private to authenticated;

-- ---------------------------------------------------------------- tablolar
create table public.settings (
  id    int primary key default 1 check (id = 1),
  hotel text not null default 'Pansiyonum',
  base  text not null default ''
);

create table public.rooms (
  no    text primary key check (no ~ '^[A-Za-z0-9-]{1,10}$'),
  type  text not null default '',
  price numeric(10,2) not null default 0 check (price >= 0),
  clean boolean not null default true,
  sort  int not null default 0
);

create table public.reservations (
  id        uuid primary key default gen_random_uuid(),
  guest     text not null check (length(guest) between 1 and 120),
  phone     text not null default '',
  idno      text not null default '',
  nation    text not null default 'TC',
  room      text not null references public.rooms (no) on update cascade on delete restrict,
  check_in  date not null,
  check_out date not null,
  pax       int  not null default 1 check (pax between 1 and 20),
  status    text not null default 'bekliyor' check (status in ('bekliyor','iceride','cikti')),
  note      text not null default '',
  extras    jsonb not null default '[]',
  created_at timestamptz not null default now(),
  check (check_out > check_in),
  -- aynı odaya çakışan iki rezervasyon olamaz (çıkış yapmış olanlar hariç)
  constraint no_overlap exclude using gist (room with =, daterange(check_in, check_out) with &&) where (status <> 'cikti')
);

create table public.menu_items (
  id        uuid primary key default gen_random_uuid(),
  cat       text not null,
  name      text not null,
  en        text not null default '',
  price     numeric(10,2) not null check (price >= 0),
  available boolean not null default true,
  sort      int not null default 0
);

create table public.seating (
  code  text primary key check (code ~ '^masa-[0-9]+$'),
  label text not null,
  sort  int not null default 0
);

create table public.orders (
  id         uuid primary key default gen_random_uuid(),
  src        text not null,
  items      jsonb not null,
  note       text not null default '',
  status     text not null default 'yeni' check (status in ('yeni','hazirlaniyor','teslim')),
  billed     boolean not null default false,
  total      numeric(10,2) not null default 0,
  created_at timestamptz not null default now()
);
create index orders_created_idx on public.orders (created_at desc);
create index orders_src_created_idx on public.orders (src, created_at desc);
create index reservations_room_idx on public.reservations (room);

-- ---------------------------------------------------------------- personel
-- Panele yalnızca bu tablodaki kullanıcılar girebilir. İlk kayıt olan kullanıcı otomatik eklenir.
create table public.staff (
  user_id uuid primary key references auth.users (id) on delete cascade,
  created_at timestamptz not null default now()
);

create or replace function private.is_staff() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.staff where user_id = auth.uid());
$$;

create or replace function private.first_user_is_staff() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.staff) then
    insert into public.staff (user_id) values (new.id);
  end if;
  return new;
end $$;

drop trigger if exists avlu_first_user_is_staff on auth.users;
create trigger avlu_first_user_is_staff after insert on auth.users
  for each row execute function private.first_user_is_staff();

-- ---------------------------------------------------------------- güvenlik (RLS)
alter table public.settings     enable row level security;
alter table public.rooms        enable row level security;
alter table public.reservations enable row level security;
alter table public.menu_items   enable row level security;
alter table public.seating      enable row level security;
alter table public.orders       enable row level security;
alter table public.staff        enable row level security;

create policy staff_all on public.settings     for all to authenticated using ((select private.is_staff())) with check ((select private.is_staff()));
create policy staff_all on public.rooms        for all to authenticated using ((select private.is_staff())) with check ((select private.is_staff()));
create policy staff_all on public.reservations for all to authenticated using ((select private.is_staff())) with check ((select private.is_staff()));
create policy staff_all on public.menu_items   for all to authenticated using ((select private.is_staff())) with check ((select private.is_staff()));
create policy staff_all on public.seating      for all to authenticated using ((select private.is_staff())) with check ((select private.is_staff()));
create policy staff_all on public.orders       for all to authenticated using ((select private.is_staff())) with check ((select private.is_staff()));
create policy staff_self on public.staff       for select to authenticated using (user_id = (select auth.uid()));
-- Misafirler (anon) hiçbir tabloyu doğrudan okuyamaz; yalnızca aşağıdaki üç fonksiyonu çağırabilir.

-- ---------------------------------------------------------------- misafir fonksiyonları
-- QR kodundaki adres için otel adı, oda/masa etiketi ve açık menü
create or replace function public.guest_menu(p_code text) returns json
language plpgsql stable security definer set search_path = public as $$
declare v_kind text; v_label text;
begin
  if p_code like 'oda-%' then
    select 'oda', no into v_kind, v_label from rooms where no = substr(p_code, 5);
  elsif p_code like 'masa-%' then
    select 'masa', label into v_kind, v_label from seating where code = p_code;
  end if;
  if v_label is null then return null; end if;
  return json_build_object(
    'hotel', (select hotel from settings where id = 1),
    'kind',  v_kind,
    'label', v_label,
    'items', coalesce((select json_agg(json_build_object('id', id, 'cat', cat, 'name', name, 'en', en, 'price', price) order by sort, cat, name)
                       from menu_items where available), '[]'::json));
end $$;

-- Sipariş: fiyatlar istemciden değil menüden alınır
create or replace function public.place_order(p_code text, p_items jsonb, p_note text default '') returns uuid
language plpgsql security definer set search_path = public as $$
declare v_items jsonb := '[]'; v_total numeric := 0; r record; v_id uuid;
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
  insert into orders (src, items, note, total)
    values (p_code, v_items, left(coalesce(p_note, ''), 300), v_total)
    returning id into v_id;
  return v_id;
end $$;

-- Misafirin kendi siparişini takip etmesi (yalnızca id'yi bilen görür)
create or replace function public.order_status(p_id uuid) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('status', status, 'items', items, 'src', src, 'total', total)
  from orders where id = p_id;
$$;

revoke all on function public.guest_menu(text), public.place_order(text, jsonb, text), public.order_status(uuid) from public, anon, authenticated;
grant execute on function public.guest_menu(text), public.place_order(text, jsonb, text), public.order_status(uuid) to anon, authenticated;
revoke all on function private.is_staff() from public, anon;
grant execute on function private.is_staff() to authenticated;
revoke all on function private.first_user_is_staff() from public, anon, authenticated;

-- ---------------------------------------------------------------- canlı güncelleme
alter publication supabase_realtime add table public.orders, public.reservations, public.rooms, public.menu_items, public.seating, public.settings;

-- ---------------------------------------------------------------- başlangıç verisi (düzenleyebilirsin)
insert into public.settings (id, hotel) values (1, 'Ege Taşı Pansiyon');

insert into public.rooms (no, type, price, sort) values
  ('101','Bahçe katı · çift',2400,1), ('102','Bahçe katı · çift',2400,2), ('103','Bahçe katı · üç kişilik',2900,3), ('104','Bahçe katı · çift',2400,4),
  ('201','Deniz manzaralı · çift',3200,5), ('202','Deniz manzaralı · çift',3200,6), ('203','Aile odası · 4 kişi',3800,7), ('204','Deniz manzaralı · balkonlu',3500,8);

insert into public.seating (code, label, sort) values
  ('masa-1','Bahçe 1',1), ('masa-2','Bahçe 2',2), ('masa-3','Bahçe 3',3), ('masa-4','Teras 1',4);

insert into public.menu_items (cat, name, en, price, sort) values
  ('Kahvaltı','Serpme kahvaltı (kişi)','Turkish breakfast (per person)',450,1),
  ('Kahvaltı','Menemen','Menemen (scrambled eggs, tomato)',220,2),
  ('Kahvaltı','Sahanda sucuklu yumurta','Fried eggs with sucuk',240,3),
  ('Sıcak içecekler','Çay','Turkish tea',40,4),
  ('Sıcak içecekler','Türk kahvesi','Turkish coffee',90,5),
  ('Sıcak içecekler','Filtre kahve','Filter coffee',110,6),
  ('Soğuk içecekler','Taze sıkma portakal','Fresh orange juice',130,7),
  ('Soğuk içecekler','Ayran','Ayran (yogurt drink)',50,8),
  ('Soğuk içecekler','Su 0,5 L','Water 0.5 L',25,9),
  ('Atıştırmalık','Peynirli gözleme','Cheese gözleme',190,10),
  ('Atıştırmalık','Meyve tabağı','Fruit plate',210,11),
  ('Akşam','Izgara levrek','Grilled sea bass',620,12),
  ('Akşam','Mevsim salata','Seasonal salad',180,13),
  ('Akşam','Ev yapımı baklava','Homemade baklava',230,14);

-- ---------------------------------------------------------------- sıfırlama (gerekirse, ayrı çalıştır)
-- drop trigger if exists avlu_first_user_is_staff on auth.users;
-- drop table if exists public.orders, public.reservations, public.menu_items, public.seating, public.rooms, public.settings, public.staff cascade;
-- drop function if exists public.guest_menu(text), public.place_order(text, jsonb, text), public.order_status(uuid), private.is_staff(), private.first_user_is_staff();
