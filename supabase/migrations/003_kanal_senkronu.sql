-- Avlu 003: Booking.com / Airbnb iCal senkronu

-- ---------------------------------------------------------------- kanallar (dışarıdan alınan iCal linkleri)
create table public.channels (
  id             uuid primary key default gen_random_uuid(),
  room           text not null references public.rooms (no) on update cascade on delete cascade,
  kind           text not null check (kind in ('booking','airbnb','diger')),
  url            text not null check (url ~ '^https://' and length(url) < 2000),
  active         boolean not null default true,
  last_sync      timestamptz,
  last_status    text not null default '',
  last_summary   jsonb not null default '{}',
  last_conflicts jsonb not null default '[]',
  created_at     timestamptz not null default now()
);
create index channels_room_idx on public.channels (room);
alter table public.channels enable row level security;
create policy chan_read on public.channels for select to authenticated using ((select private.has_role('yonetici','resepsiyon')));
create policy chan_ins  on public.channels for insert to authenticated with check ((select private.has_role('yonetici')));
create policy chan_upd  on public.channels for update to authenticated using ((select private.has_role('yonetici'))) with check ((select private.has_role('yonetici')));
create policy chan_del  on public.channels for delete to authenticated using ((select private.has_role('yonetici')));

-- ---------------------------------------------------------------- rezervasyonun nereden geldiği
alter table public.reservations
  add column source     text not null default 'direkt' check (source in ('direkt','booking','airbnb','diger')),
  add column channel_id uuid references public.channels (id) on delete set null,
  add column ext_uid    text;
create unique index reservations_channel_uid on public.reservations (channel_id, ext_uid) where channel_id is not null;

-- ---------------------------------------------------------------- her odanın dışa aktarma linki için gizli anahtar
alter table public.rooms add column ical_token text not null default encode(extensions.gen_random_bytes(12), 'hex');

-- ---------------------------------------------------------------- zamanlanmış senkron için sır (yalnızca veritabanı içinde)
create table private.secrets (name text primary key, value text not null);
revoke all on private.secrets from public, anon, authenticated;
insert into private.secrets (name, value) values ('kanal_cron', encode(extensions.gen_random_bytes(24), 'hex'));

alter publication supabase_realtime add table public.channels;

-- ---------------------------------------------------------------- 15 dakikada bir senkron
create extension if not exists pg_net with schema extensions;
create extension if not exists pg_cron;
select cron.schedule('avlu-kanal-senkron', '*/15 * * * *', $job$
  select net.http_post(
    url := 'https://yukkgvwcfevmujusyhfx.supabase.co/functions/v1/kanal',
    headers := jsonb_build_object('Content-Type', 'application/json',
                                  'x-cron-secret', (select value from private.secrets where name = 'kanal_cron')),
    body := '{"action":"sync"}'::jsonb,
    timeout_milliseconds := 60000);
$job$);
