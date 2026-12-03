-- 011: işletme iletişim bilgileri ve ilk kurulum adımı
-- Her yeni kurulumda yönetici ilk girişte işletme bilgilerini (unvan, telefon, WhatsApp, e-posta, adres) girer.
-- Bu bilgiler misafir menüsünde, online rezervasyonda ve KVKK aydınlatma metninde kullanılır.

alter table public.settings
  add column if not exists legal_name text not null default '',
  add column if not exists whatsapp   text not null default '',
  add column if not exists setup_done boolean not null default false;

-- Önceden bilgileri girilmiş kurulumlar kurulum adımını görmesin.
update public.settings set setup_done = true where phone <> '' and address <> '';

create or replace function public.guest_menu(p_code text) returns json
language plpgsql stable security definer set search_path = public as $$
declare v_kind text; v_label text; s settings%rowtype;
begin
  if p_code like 'oda-%' then
    select 'oda', no into v_kind, v_label from rooms where no = substr(p_code, 5);
  elsif p_code like 'masa-%' then
    select 'masa', label into v_kind, v_label from seating where code = p_code;
  end if;
  if v_label is null then return null; end if;
  select * into s from settings where id = 1;
  return json_build_object(
    'hotel', s.hotel, 'legal_name', s.legal_name, 'address', s.address, 'phone', s.phone,
    'whatsapp', s.whatsapp, 'email', s.email, 'kvkk', s.kvkk_text, 'months', s.retention_mo,
    'currency', s.currency, 'fx', s.fx,
    'kind',  v_kind,
    'label', v_label,
    'pay',   coalesce(private.pay_ready(), false),
    'items', coalesce((select json_agg(json_build_object('id', id, 'cat', cat, 'name', name, 'en', en, 'i18n', i18n, 'price', price,
                                                         'opts', opts, 'photo', photo, 'descr', descr, 'allergens', allergens, 'diet', diet)
                                       order by sort, cat, name)
                       from menu_items where available), '[]'::json));
end $$;

create or replace function public.booking_info() returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('hotel', hotel, 'legal_name', legal_name, 'on', booking_on, 'note', booking_note,
                           'address', address, 'phone', phone, 'whatsapp', whatsapp, 'email', email,
                           'kvkk', kvkk_text, 'months', retention_mo, 'currency', currency, 'fx', fx)
  from settings where id = 1
$$;
