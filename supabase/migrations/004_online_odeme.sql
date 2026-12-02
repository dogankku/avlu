-- Avlu 004: QR'dan online ödeme (PayTR veya iyzico; işletme kendisi seçer)

-- ---------------------------------------------------------------- ödeme ayarları (anahtarlar API'de görünmez)
create table private.pay_config (
  id                int primary key default 1 check (id = 1),
  enabled           boolean not null default false,
  provider          text not null default 'paytr' check (provider in ('paytr','iyzico')),
  test_mode         boolean not null default true,
  paytr_merchant_id text not null default '',
  paytr_key         text not null default '',
  paytr_salt        text not null default '',
  iyzico_api_key    text not null default '',
  iyzico_secret     text not null default '',
  updated_at        timestamptz not null default now()
);
insert into private.pay_config default values;
revoke all on private.pay_config from public, anon, authenticated;

create or replace function private.pay_ready() returns boolean
language sql stable security definer set search_path = public as $$
  select enabled and case provider
    when 'paytr'  then paytr_merchant_id <> '' and paytr_key <> '' and paytr_salt <> ''
    when 'iyzico' then iyzico_api_key <> '' and iyzico_secret <> ''
  end
  from private.pay_config where id = 1;
$$;
revoke all on function private.pay_ready() from public, anon, authenticated;

-- yönetici: ayarları gör (anahtarlar gizli) ve kaydet (boş bırakılan anahtar değişmez)
create or replace function public.pay_config_get() returns json
language plpgsql stable security definer set search_path = public as $$
begin
  if not private.has_role('yonetici') then raise exception 'forbidden'; end if;
  return (select json_build_object(
    'enabled', enabled, 'provider', provider, 'test_mode', test_mode,
    'paytr_merchant_id', paytr_merchant_id, 'paytr_key_set', paytr_key <> '', 'paytr_salt_set', paytr_salt <> '',
    'iyzico_api_key', case when iyzico_api_key = '' then '' else left(iyzico_api_key, 12) || '…' end,
    'iyzico_api_key_set', iyzico_api_key <> '', 'iyzico_secret_set', iyzico_secret <> '',
    'ready', private.pay_ready())
    from private.pay_config where id = 1);
end $$;

create or replace function public.pay_config_set(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not private.has_role('yonetici') then raise exception 'forbidden'; end if;
  if p ? 'provider' and p->>'provider' not in ('paytr','iyzico') then raise exception 'bad_provider'; end if;
  update private.pay_config set
    enabled           = coalesce((p->>'enabled')::boolean, enabled),
    provider          = coalesce(p->>'provider', provider),
    test_mode         = coalesce((p->>'test_mode')::boolean, test_mode),
    paytr_merchant_id = coalesce(nullif(trim(p->>'paytr_merchant_id'), ''), paytr_merchant_id),
    paytr_key         = coalesce(nullif(trim(p->>'paytr_key'), ''), paytr_key),
    paytr_salt        = coalesce(nullif(trim(p->>'paytr_salt'), ''), paytr_salt),
    iyzico_api_key    = coalesce(nullif(trim(p->>'iyzico_api_key'), ''), iyzico_api_key),
    iyzico_secret     = coalesce(nullif(trim(p->>'iyzico_secret'), ''), iyzico_secret),
    updated_at        = now()
  where id = 1;
end $$;
revoke all on function public.pay_config_get(), public.pay_config_set(jsonb) from public, anon, authenticated;
grant execute on function public.pay_config_get(), public.pay_config_set(jsonb) to authenticated;

-- ---------------------------------------------------------------- siparişin ödeme durumu ve ödeme denemeleri
alter table public.orders
  add column paid     boolean not null default false,
  add column paid_at  timestamptz,
  add column paid_ref text not null default '';

create table public.payment_intents (
  id             uuid primary key default gen_random_uuid(),
  oid            text not null unique check (oid ~ '^[A-Za-z0-9]{1,64}$'),
  order_id       uuid not null references public.orders (id) on delete cascade,
  provider       text not null check (provider in ('paytr','iyzico')),
  amount         numeric(10,2) not null check (amount > 0),
  status         text not null default 'bekliyor' check (status in ('bekliyor','basarili','basarisiz')),
  test_mode      boolean not null default false,
  provider_token text not null default '',
  provider_ref   text not null default '',
  fail_reason    text not null default '',
  return_url     text not null default '',
  created_at     timestamptz not null default now(),
  finished_at    timestamptz
);
create index payment_intents_order_idx on public.payment_intents (order_id);
alter table public.payment_intents enable row level security;
create policy intents_read on public.payment_intents for select to authenticated using ((select private.has_role('yonetici','resepsiyon')));

-- ---------------------------------------------------------------- misafir fonksiyonları: ödeme bilgisi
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
    'pay',   coalesce(private.pay_ready(), false),
    'items', coalesce((select json_agg(json_build_object('id', id, 'cat', cat, 'name', name, 'en', en, 'price', price) order by sort, cat, name)
                       from menu_items where available), '[]'::json));
end $$;

create or replace function public.order_status(p_id uuid) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('status', status, 'items', items, 'src', src, 'total', total, 'paid', paid)
  from orders where id = p_id;
$$;

-- kartla ödenmiş oda siparişi ayrıca oda hesabına yazılmaz
create or replace function private.bill_room_order() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_res uuid;
begin
  if old.billed then new.billed := true; end if;
  if new.status = 'teslim' and old.status <> 'teslim' and not new.billed and not new.paid and new.src like 'oda-%' then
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

alter publication supabase_realtime add table public.payment_intents;
