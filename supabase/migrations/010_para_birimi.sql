-- Avlu 010: işletmenin ana para birimi, döviz kurları ve dövizle tahsilat
-- Tutarlar (amount) her zaman ana para biriminde tutulur; dövizle alınan ödemede alınan döviz ve kur ayrıca saklanır.

alter table public.settings
  add column currency text not null default 'TRY' check (currency in ('TRY','USD','EUR','GBP','SAR','AED','RUB')),
  add column fx       jsonb not null default '{}' check (jsonb_typeof(fx) = 'object'),   -- {"USD": 34.5, …}: 1 döviz = x ana para
  add column fx_at    timestamptz;

alter table public.payments
  add column cur       text check (cur in ('TRY','USD','EUR','GBP','SAR','AED','RUB')),
  add column fx_amount numeric(12,2) check (fx_amount > 0),
  add column fx_rate   numeric(14,6) check (fx_rate > 0),
  add constraint payments_fx_all check ((cur is null) = (fx_amount is null) and (cur is null) = (fx_rate is null));

alter table public.tab_payments
  add column cur       text check (cur in ('TRY','USD','EUR','GBP','SAR','AED','RUB')),
  add column fx_amount numeric(12,2) check (fx_amount > 0),
  add column fx_rate   numeric(14,6) check (fx_rate > 0),
  add constraint tab_payments_fx_all check ((cur is null) = (fx_amount is null) and (cur is null) = (fx_rate is null));

-- misafir menüsü ve online rezervasyon: para birimi ve kurlar (misafir fiyatları kendi para biriminde yaklaşık görebilir)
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
    'hotel',    (select hotel from settings where id = 1),
    'kvkk',     (select kvkk_text from settings where id = 1),
    'currency', (select currency from settings where id = 1),
    'fx',       (select fx from settings where id = 1),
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
  select json_build_object('hotel', hotel, 'on', booking_on, 'note', booking_note, 'address', address,
                           'phone', phone, 'email', email, 'kvkk', kvkk_text, 'currency', currency, 'fx', fx)
  from settings where id = 1
$$;
