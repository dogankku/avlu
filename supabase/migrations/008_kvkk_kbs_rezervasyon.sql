-- Avlu 008: KVKK, KBS kimlik alanları, fatura bilgisi, online rezervasyon talebi,
-- misafir profilleri (CRM), WhatsApp şablonları, oda kapasitesi, menü çevirileri (DE/RU)

-- ---------------------------------------------------------------- rezervasyon alanları
alter table public.reservations
  add column email      text not null default '',
  add column birth      date,
  add column gender     text not null default '' check (gender in ('','E','K')),
  add column doc_type   text not null default 'kimlik' check (doc_type in ('kimlik','pasaport')),
  add column companions jsonb not null default '[]' check (jsonb_typeof(companions) = 'array' and jsonb_array_length(companions) <= 19),
  add column kvkk       boolean not null default false,   -- aydınlatma metni iletildi
  add column mkt        boolean not null default false,   -- ticari ileti (WhatsApp/SMS/e-posta) açık rızası
  add column inv        jsonb,                            -- fatura bilgisi: {kind,name,taxno,office,address}
  add column inv_no     text not null default '',
  add column kbs_in     timestamptz,                      -- KBS'ye giriş bildirildi
  add column kbs_out    timestamptz;                      -- KBS'ye çıkış bildirildi

alter table public.reservations drop constraint reservations_status_check;
alter table public.reservations add constraint reservations_status_check
  check (status in ('talep','bekliyor','iceride','cikti','iptal','gelmedi'));
-- online talep, personel onaylayana kadar odayı tutar
alter table public.reservations drop constraint no_overlap;
alter table public.reservations add constraint no_overlap
  exclude using gist (room with =, daterange(check_in, check_out) with &&) where (status in ('talep','bekliyor','iceride'));

alter table public.reservations drop constraint reservations_source_check;
alter table public.reservations add constraint reservations_source_check
  check (source in ('direkt','booking','airbnb','diger','web'));

alter table public.rooms add column cap int not null default 2 check (cap between 1 and 20);
-- mevcut oda adlarından kapasite tahmini (sonra Odalar ekranından düzeltilebilir)
update public.rooms set cap = case when type ~* '(üç|3 kişi)' then 3 when type ~* '(aile|4 kişi)' then 4 else cap end;

alter table public.menu_items add column i18n jsonb not null default '{}' check (jsonb_typeof(i18n) = 'object');

-- ---------------------------------------------------------------- işletme ayarları
alter table public.settings
  add column email         text not null default '',
  add column kvkk_text     text not null default '',       -- boşsa uygulamadaki şablon kullanılır
  add column retention_mo  int  not null default 36 check (retention_mo between 6 and 120),
  add column wa_tpl        jsonb not null default '{}' check (jsonb_typeof(wa_tpl) = 'object'),
  add column booking_on    boolean not null default false,
  add column booking_note  text not null default '',
  add column kdv_room      numeric(4,1) not null default 10 check (kdv_room between 0 and 30),   -- geceleme KDV
  add column kdv_food      numeric(4,1) not null default 10 check (kdv_food between 0 and 30),   -- yiyecek-içecek KDV
  add column acc_tax       numeric(4,1) not null default 2  check (acc_tax between 0 and 10);    -- konaklama vergisi

-- ---------------------------------------------------------------- misafir profilleri
-- anahtar: telefonun son 10 hanesi, telefon yoksa "n:" + küçük harfli ad
create or replace function private.gkey(p_phone text, p_name text) returns text
language sql immutable set search_path = '' as $$
  select case when length(regexp_replace(coalesce(p_phone,''), '\D', '', 'g')) >= 7
              then right(regexp_replace(p_phone, '\D', '', 'g'), 10)
              else 'n:' || lower(btrim(coalesce(p_name,''))) end
$$;

create table public.guest_profiles (
  key        text primary key check (length(key) between 2 and 130),
  note       text not null default '' check (length(note) <= 2000),
  birth      date,
  vip        boolean not null default false,
  updated_at timestamptz not null default now()
);
alter table public.guest_profiles enable row level security;
create policy gp_read on public.guest_profiles for select to authenticated using ((select private.has_role('yonetici','resepsiyon')));
create policy gp_ins  on public.guest_profiles for insert to authenticated with check ((select private.has_role('yonetici','resepsiyon')));
create policy gp_upd  on public.guest_profiles for update to authenticated using ((select private.has_role('yonetici','resepsiyon'))) with check ((select private.has_role('yonetici','resepsiyon')));
create policy gp_del  on public.guest_profiles for delete to authenticated using ((select private.has_role('yonetici')));
alter publication supabase_realtime add table public.guest_profiles;

-- ---------------------------------------------------------------- KVKK: saklama süresi dolan kişisel veriyi anonimleştir
-- Faturası kesilmiş konaklamalarda fatura bilgisi (VUK saklama yükümlülüğü) korunur.
create or replace function public.anonymize_guests() returns int
language plpgsql security definer set search_path = public as $$
declare v_mo int; v_n int;
begin
  if not private.has_role('yonetici') then raise exception 'yetki yok' using errcode = '42501'; end if;
  select retention_mo into v_mo from settings where id = 1;
  update reservations set guest = 'Anonim misafir', phone = '', email = '', idno = '', birth = null, gender = '',
         companions = '[]', note = '', mkt = false, inv = case when inv_no <> '' then inv else null end
   where status in ('cikti','iptal','gelmedi')
     and check_out < current_date - make_interval(months => coalesce(v_mo, 36))
     and guest <> 'Anonim misafir';
  get diagnostics v_n = row_count;
  delete from guest_profiles gp
   where not exists (select 1 from reservations r where private.gkey(r.phone, r.guest) = gp.key);
  return v_n;
end $$;
revoke all on function public.anonymize_guests() from public, anon;
grant execute on function public.anonymize_guests() to authenticated;

-- ---------------------------------------------------------------- gecelik fiyat (uygulamadaki nightPrice ile aynı kural)
create or replace function private.night_price(p_room text, p_d date) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select case when r.mode = 'fiyat' then r.value else round(rm.price * (1 + r.value / 100)) end
       from rate_rules r
      where r.date_from <= p_d and p_d <= r.date_to
        and (r.room is null or r.room = p_room)
        and (r.weekdays is null or extract(isodow from p_d)::int = any (r.weekdays))
      order by r.priority desc, (r.room is not null) desc, (r.weekdays is not null) desc, r.created_at desc
      limit 1),
    rm.price)
  from rooms rm where rm.no = p_room
$$;

create or replace function private.stay_price(p_room text, p_in date, p_out date) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(sum(private.night_price(p_room, d::date)), 0)
  from generate_series(p_in, p_out - 1, interval '1 day') d
$$;

create or replace function private.room_free(p_room text, p_in date, p_out date) returns boolean
language sql stable security definer set search_path = public as $$
  select not exists (select 1 from reservations
                      where room = p_room and status in ('talep','bekliyor','iceride')
                        and daterange(check_in, check_out) && daterange(p_in, p_out))
$$;

-- ---------------------------------------------------------------- online rezervasyon (misafir, girişsiz)
create or replace function public.booking_info() returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('hotel', hotel, 'on', booking_on, 'note', booking_note, 'address', address,
                           'phone', phone, 'email', email, 'kvkk', kvkk_text)
  from settings where id = 1
$$;

create or replace function public.booking_search(p_in date, p_out date, p_pax int) returns json
language plpgsql stable security definer set search_path = public as $$
begin
  if not (select booking_on from settings where id = 1) then return null; end if;
  if p_in is null or p_out is null or p_out <= p_in or p_in < current_date
     or p_in > current_date + 400 or p_out - p_in > 30 or p_pax not between 1 and 20 then
    raise exception 'tarih ya da kişi sayısı geçersiz' using errcode = '22023';
  end if;
  return coalesce((
    select json_agg(t order by t.total)
    from (select rm.type, max(rm.cap) as cap, count(*) as free,
                 min(private.stay_price(rm.no, p_in, p_out)) as total
            from rooms rm
           where rm.cap >= p_pax and private.room_free(rm.no, p_in, p_out)
           group by rm.type) t), '[]'::json);
end $$;

create or replace function public.booking_request(p_in date, p_out date, p_pax int, p_type text,
  p_name text, p_phone text, p_email text, p_note text, p_kvkk boolean, p_mkt boolean) returns json
language plpgsql security definer set search_path = public as $$
declare v_room text; v_total numeric; v_id uuid; v_digits text := regexp_replace(coalesce(p_phone,''), '\D', '', 'g');
begin
  if not (select booking_on from settings where id = 1) then raise exception 'online rezervasyon kapalı' using errcode = '42501'; end if;
  if not coalesce(p_kvkk, false) then raise exception 'aydınlatma metni onaylanmalı' using errcode = '22023'; end if;
  if length(btrim(coalesce(p_name,''))) not between 3 and 120 or length(v_digits) not between 10 and 15
     or length(coalesce(p_email,'')) > 200 or length(coalesce(p_note,'')) > 500 then
    raise exception 'bilgiler eksik ya da hatalı' using errcode = '22023';
  end if;
  if p_in is null or p_out is null or p_out <= p_in or p_in < current_date
     or p_in > current_date + 400 or p_out - p_in > 30 or p_pax not between 1 and 20 then
    raise exception 'tarih ya da kişi sayısı geçersiz' using errcode = '22023';
  end if;
  -- kötüye kullanım sınırı: aynı numaradan günde 3, toplamda saatte 20 talep
  if (select count(*) from reservations where status = 'talep' and source = 'web'
        and right(regexp_replace(phone, '\D', '', 'g'), 10) = right(v_digits, 10)
        and created_at > now() - interval '1 day') >= 3
     or (select count(*) from reservations where source = 'web' and created_at > now() - interval '1 hour') >= 20 then
    raise exception 'çok fazla talep, lütfen telefonla ulaşın' using errcode = '54000';
  end if;
  perform pg_advisory_xact_lock(hashtext('avlu-booking'));
  select rm.no into v_room from rooms rm
   where rm.type = p_type and rm.cap >= p_pax and private.room_free(rm.no, p_in, p_out)
   order by private.stay_price(rm.no, p_in, p_out), rm.sort, rm.no limit 1;
  if v_room is null then raise exception 'bu tarihlerde uygun oda kalmadı' using errcode = 'P0002'; end if;
  v_total := private.stay_price(v_room, p_in, p_out);
  insert into reservations (guest, phone, email, room, check_in, check_out, pax, status, note, source, stay_price, kvkk, mkt)
  values (btrim(p_name), btrim(p_phone), btrim(coalesce(p_email,'')), v_room, p_in, p_out, p_pax, 'talep',
          left(coalesce(p_note,''), 500), 'web', v_total, true, coalesce(p_mkt, false))
  returning id into v_id;
  return json_build_object('ref', upper(left(v_id::text, 8)), 'total', v_total, 'nights', p_out - p_in);
end $$;

revoke all on function public.booking_info(), public.booking_search(date, date, int),
  public.booking_request(date, date, int, text, text, text, text, text, boolean, boolean) from public;
grant execute on function public.booking_info(), public.booking_search(date, date, int),
  public.booking_request(date, date, int, text, text, text, text, text, boolean, boolean) to anon, authenticated;

-- ---------------------------------------------------------------- misafir menüsü: çeviriler + aydınlatma metni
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
    'kvkk',  (select kvkk_text from settings where id = 1),
    'kind',  v_kind,
    'label', v_label,
    'pay',   coalesce(private.pay_ready(), false),
    'items', coalesce((select json_agg(json_build_object('id', id, 'cat', cat, 'name', name, 'en', en, 'i18n', i18n, 'price', price) order by sort, cat, name)
                       from menu_items where available), '[]'::json));
end $$;
