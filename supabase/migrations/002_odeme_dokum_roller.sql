-- Avlu 002: iptal/gelmedi, ödemeler, işletme bilgileri, personel rolleri

-- ---------------------------------------------------------------- 1. rezervasyon durumları
alter table public.reservations drop constraint reservations_status_check;
alter table public.reservations add constraint reservations_status_check
  check (status in ('bekliyor','iceride','cikti','iptal','gelmedi'));
-- iptal ve gelmedi odayı boşaltır: çakışma kuralı yalnızca aktif rezervasyonlara bakar
alter table public.reservations drop constraint no_overlap;
alter table public.reservations add constraint no_overlap
  exclude using gist (room with =, daterange(check_in, check_out) with &&) where (status in ('bekliyor','iceride'));

-- ---------------------------------------------------------------- 2. ödemeler (kapora, ödeme, iade)
create table public.payments (
  id         uuid primary key default gen_random_uuid(),
  res_id     uuid not null references public.reservations (id) on delete cascade,
  amount     numeric(10,2) not null check (amount > 0),
  method     text not null check (method in ('nakit','kart','havale','diger')),
  kind       text not null check (kind in ('kapora','odeme','iade')),
  note       text not null default '',
  created_by uuid default auth.uid() references auth.users (id) on delete set null,
  created_at timestamptz not null default now()
);
create index payments_res_idx on public.payments (res_id);
create index payments_created_by_idx on public.payments (created_by);
alter table public.payments enable row level security;

-- ---------------------------------------------------------------- 3. hesap dökümü için işletme bilgileri
alter table public.settings add column address text not null default '';
alter table public.settings add column phone   text not null default '';
alter table public.settings add column taxinfo text not null default '';

-- ---------------------------------------------------------------- 4. roller
-- mevcut personel yönetici olur; yeni eklenenler varsayılan olarak resepsiyon
alter table public.staff add column role text not null default 'yonetici' check (role in ('yonetici','resepsiyon','mutfak'));
alter table public.staff alter column role set default 'resepsiyon';

create or replace function private.has_role(variadic roles text[]) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.staff where user_id = auth.uid() and role = any (roles));
$$;
revoke all on function private.has_role(text[]) from public, anon;
grant execute on function private.has_role(text[]) to authenticated;

create or replace function private.first_user_is_staff() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.staff) then
    insert into public.staff (user_id, role) values (new.id, 'yonetici');
  end if;
  return new;
end $$;

-- eski "her personel her şeyi yapar" kuralları kalkıyor
drop policy staff_all on public.settings;
drop policy staff_all on public.rooms;
drop policy staff_all on public.reservations;
drop policy staff_all on public.menu_items;
drop policy staff_all on public.seating;
drop policy staff_all on public.orders;

-- ayarlar: herkes okur, yönetici yazar
create policy settings_read  on public.settings for select to authenticated using ((select private.is_staff()));
create policy settings_write on public.settings for insert to authenticated with check ((select private.has_role('yonetici')));
create policy settings_upd   on public.settings for update to authenticated using ((select private.has_role('yonetici'))) with check ((select private.has_role('yonetici')));

-- odalar: herkes okur (QR listesi için), resepsiyon temizlik durumunu günceller, yönetici ekler/siler
create policy rooms_read on public.rooms for select to authenticated using ((select private.is_staff()));
create policy rooms_ins  on public.rooms for insert to authenticated with check ((select private.has_role('yonetici')));
create policy rooms_upd  on public.rooms for update to authenticated using ((select private.has_role('yonetici','resepsiyon'))) with check ((select private.has_role('yonetici','resepsiyon')));
create policy rooms_del  on public.rooms for delete to authenticated using ((select private.has_role('yonetici')));

-- rezervasyonlar (kimlik bilgisi burada): mutfak göremez
create policy res_read on public.reservations for select to authenticated using ((select private.has_role('yonetici','resepsiyon')));
create policy res_ins  on public.reservations for insert to authenticated with check ((select private.has_role('yonetici','resepsiyon')));
create policy res_upd  on public.reservations for update to authenticated using ((select private.has_role('yonetici','resepsiyon'))) with check ((select private.has_role('yonetici','resepsiyon')));
create policy res_del  on public.reservations for delete to authenticated using ((select private.has_role('yonetici')));

-- ödemeler: resepsiyon kaydeder, yalnızca yönetici siler
create policy pay_read on public.payments for select to authenticated using ((select private.has_role('yonetici','resepsiyon')));
create policy pay_ins  on public.payments for insert to authenticated with check ((select private.has_role('yonetici','resepsiyon')));
create policy pay_del  on public.payments for delete to authenticated using ((select private.has_role('yonetici')));

-- menü: herkes okur, yönetici ve mutfak düzenler
create policy menu_read on public.menu_items for select to authenticated using ((select private.is_staff()));
create policy menu_ins  on public.menu_items for insert to authenticated with check ((select private.has_role('yonetici','mutfak')));
create policy menu_upd  on public.menu_items for update to authenticated using ((select private.has_role('yonetici','mutfak'))) with check ((select private.has_role('yonetici','mutfak')));
create policy menu_del  on public.menu_items for delete to authenticated using ((select private.has_role('yonetici','mutfak')));

-- masalar: herkes okur, yönetici düzenler
create policy seat_read on public.seating for select to authenticated using ((select private.is_staff()));
create policy seat_ins  on public.seating for insert to authenticated with check ((select private.has_role('yonetici')));
create policy seat_upd  on public.seating for update to authenticated using ((select private.has_role('yonetici'))) with check ((select private.has_role('yonetici')));
create policy seat_del  on public.seating for delete to authenticated using ((select private.has_role('yonetici')));

-- siparişler: tüm personel okur ve ilerletir, yönetici siler
create policy ord_read on public.orders for select to authenticated using ((select private.is_staff()));
create policy ord_ins  on public.orders for insert to authenticated with check ((select private.is_staff()));
create policy ord_upd  on public.orders for update to authenticated using ((select private.is_staff())) with check ((select private.is_staff()));
create policy ord_del  on public.orders for delete to authenticated using ((select private.has_role('yonetici')));

-- ---------------------------------------------------------------- 5. oda siparişi teslim edilince hesaba yaz
-- mutfak rezervasyonları göremediği için bu iş veritabanında yapılır
create or replace function private.bill_room_order() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_res uuid;
begin
  if old.billed then new.billed := true; end if;
  if new.status = 'teslim' and old.status <> 'teslim' and not new.billed and new.src like 'oda-%' then
    select id into v_res from reservations
      where room = substr(new.src, 5) and status = 'iceride'
      order by check_in desc limit 1;
    if v_res is not null then
      update reservations
        set extras = extras || coalesce((
          select jsonb_agg(jsonb_build_object('name', e->>'name', 'q', (e->>'q')::int, 'price', (e->>'price')::numeric, 'order', new.id))
          from jsonb_array_elements(new.items) e), '[]'::jsonb)
        where id = v_res;
      new.billed := true;
    end if;
  end if;
  return new;
end $$;
revoke all on function private.bill_room_order() from public, anon, authenticated;
create trigger avlu_bill_room_order before update on public.orders
  for each row execute function private.bill_room_order();

-- ---------------------------------------------------------------- 6. personel yönetimi (yalnızca yönetici)
create or replace function public.staff_list() returns table (user_id uuid, email text, role text, created_at timestamptz)
language sql stable security definer set search_path = public as $$
  select s.user_id, u.email::text, s.role, s.created_at
  from public.staff s join auth.users u on u.id = s.user_id
  where private.has_role('yonetici')
  order by s.created_at;
$$;

create or replace function public.staff_set(p_email text, p_role text) returns void
language plpgsql security definer set search_path = public as $$
declare v_user uuid;
begin
  if not private.has_role('yonetici') then raise exception 'forbidden'; end if;
  if p_role not in ('yonetici','resepsiyon','mutfak') then raise exception 'bad_role'; end if;
  select id into v_user from auth.users where lower(email) = lower(trim(p_email));
  if v_user is null then raise exception 'no_user'; end if;
  if p_role <> 'yonetici' and exists (select 1 from staff where user_id = v_user and role = 'yonetici')
     and (select count(*) from staff where role = 'yonetici') <= 1 then
    raise exception 'last_admin';
  end if;
  insert into staff (user_id, role) values (v_user, p_role)
    on conflict (user_id) do update set role = excluded.role;
end $$;

create or replace function public.staff_remove(p_user uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not private.has_role('yonetici') then raise exception 'forbidden'; end if;
  if p_user = auth.uid() then raise exception 'self'; end if;
  delete from staff where user_id = p_user;
end $$;

revoke all on function public.staff_list(), public.staff_set(text, text), public.staff_remove(uuid) from public, anon, authenticated;
grant execute on function public.staff_list(), public.staff_set(text, text), public.staff_remove(uuid) to authenticated;

alter publication supabase_realtime add table public.payments;
