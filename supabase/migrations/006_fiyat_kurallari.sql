-- Avlu 006: sezon / hafta sonu fiyat kuralları ve rezervasyona kilitlenen konaklama tutarı

create table public.rate_rules (
  id         uuid primary key default gen_random_uuid(),
  name       text not null check (length(name) between 1 and 80),
  date_from  date not null,
  date_to    date not null,                                     -- dahil
  room       text references public.rooms (no) on update cascade on delete cascade,  -- boş: tüm odalar
  weekdays   int[],                                             -- ISO: 1=Pzt … 7=Paz (gecenin başladığı gün); boş: her gün
  mode       text not null check (mode in ('fiyat','yuzde')),   -- sabit gecelik fiyat ya da taban fiyata yüzde
  value      numeric(10,2) not null,
  priority   int not null default 0,
  created_at timestamptz not null default now(),
  check (date_to >= date_from),
  check (weekdays is null or weekdays <@ array[1,2,3,4,5,6,7]),
  check (mode <> 'fiyat' or value >= 0),
  check (mode <> 'yuzde' or value between -90 and 500)
);
create index rate_rules_room_idx on public.rate_rules (room);
alter table public.rate_rules enable row level security;
create policy rate_read on public.rate_rules for select to authenticated using ((select private.has_role('yonetici','resepsiyon')));
create policy rate_ins  on public.rate_rules for insert to authenticated with check ((select private.has_role('yonetici')));
create policy rate_upd  on public.rate_rules for update to authenticated using ((select private.has_role('yonetici'))) with check ((select private.has_role('yonetici')));
create policy rate_del  on public.rate_rules for delete to authenticated using ((select private.has_role('yonetici')));

-- rezervasyon anındaki konaklama tutarı (sonradan fiyat değişse de korunur; boşsa kurallardan hesaplanır)
alter table public.reservations add column stay_price numeric(10,2) check (stay_price is null or stay_price >= 0);

alter publication supabase_realtime add table public.rate_rules;
