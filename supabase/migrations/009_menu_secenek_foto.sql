-- Avlu 009: ürün seçenekleri (porsiyon, şeker…), ürün fotoğrafı, açıklama, alerjen ve diyet etiketleri

-- opts: [{"n":"Porsiyon","en":"Portion","req":true,"multi":false,"ch":[{"n":"Tam","en":"Full","p":0},{"n":"Yarım","en":"Half","p":-60}]}]
alter table public.menu_items
  add column opts      jsonb  not null default '[]' check (jsonb_typeof(opts) = 'array' and jsonb_array_length(opts) <= 8),
  add column photo     text   not null default '' check (photo = '' or photo ~ '^https://'),
  add column descr     jsonb  not null default '{}' check (jsonb_typeof(descr) = 'object'),   -- {tr,en,de,ru}
  add column allergens text[] not null default '{}' check (allergens <@ array['gluten','kabuklu','yumurta','balik','yerfistigi','soya','sut','kuruyemis','kereviz','hardal','susam','sulfit','acibakla','yumusakca']),
  add column diet      text[] not null default '{}' check (diet <@ array['vegan','vejetaryen','glutensiz','aci']);

-- misafir menüsü: yeni alanlarla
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
    'items', coalesce((select json_agg(json_build_object('id', id, 'cat', cat, 'name', name, 'en', en, 'i18n', i18n, 'price', price,
                                                         'opts', opts, 'photo', photo, 'descr', descr, 'allergens', allergens, 'diet', diet)
                                       order by sort, cat, name)
                       from menu_items where available), '[]'::json));
end $$;

-- sipariş: p_items = [{"id":…, "q":2, "o":[[grup, seçenek], …]}]; fiyat ve ad sunucuda hesaplanır
create or replace function public.place_order(p_code text, p_items jsonb, p_note text default '') returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_items jsonb := '[]'; v_total numeric := 0; v_id uuid; v_tab uuid;
  e jsonb; m record; g jsonb; c jsonb; q int; gi int; ci int; sel int[]; v_extra numeric; v_lbl text[]; v_lbl_en text[]; v_price numeric;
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
  for e in select value from jsonb_array_elements(p_items) loop
    select id, name, en, price, opts into m from menu_items where id = (e->>'id')::uuid and available;
    if not found then continue; end if;
    q := (e->>'q')::int;
    if q is null or q < 1 or q > 20 then raise exception 'bad_qty'; end if;
    if e ? 'o' and (jsonb_typeof(e->'o') <> 'array' or jsonb_array_length(e->'o') > 30) then raise exception 'bad_opt'; end if;
    if exists (select 1 from jsonb_array_elements(coalesce(e->'o', '[]')) x
                where jsonb_typeof(x) <> 'array' or (x->>0)::int < 0 or (x->>0)::int >= jsonb_array_length(m.opts)) then
      raise exception 'bad_opt';
    end if;
    v_extra := 0; v_lbl := '{}'; v_lbl_en := '{}';
    for gi in 0 .. jsonb_array_length(m.opts) - 1 loop
      g := m.opts->gi;
      select array_agg((x->>1)::int) into sel from jsonb_array_elements(coalesce(e->'o', '[]')) x where (x->>0)::int = gi;
      if coalesce(array_length(sel, 1), 0) = 0 then
        if coalesce((g->>'req')::boolean, false) then raise exception 'opt_required'; end if;
        continue;
      end if;
      if array_length(sel, 1) <> (select count(distinct s) from unnest(sel) s) then raise exception 'bad_opt'; end if;
      if not coalesce((g->>'multi')::boolean, false) and array_length(sel, 1) > 1 then raise exception 'bad_opt'; end if;
      foreach ci in array sel loop
        c := g->'ch'->ci;
        if c is null or ci < 0 then raise exception 'bad_opt'; end if;
        v_extra := v_extra + coalesce((c->>'p')::numeric, 0);
        v_lbl := v_lbl || (c->>'n');
        v_lbl_en := v_lbl_en || coalesce(nullif(c->>'en', ''), c->>'n');
      end loop;
    end loop;
    v_price := greatest(0, m.price + v_extra);
    v_items := v_items || jsonb_build_array(jsonb_build_object(
      'id', m.id,
      'name', m.name || case when cardinality(v_lbl) > 0 then ' (' || array_to_string(v_lbl, ', ') || ')' else '' end,
      'en', coalesce(nullif(m.en, ''), m.name) || case when cardinality(v_lbl_en) > 0 then ' (' || array_to_string(v_lbl_en, ', ') || ')' else '' end,
      'price', v_price, 'q', q));
    v_total := v_total + v_price * q;
  end loop;
  if jsonb_array_length(v_items) = 0 then raise exception 'bad_items'; end if;
  if p_code like 'masa-%' then v_tab := private.open_tab(p_code); end if;
  insert into orders (src, items, note, total, tab_id)
    values (p_code, v_items, left(coalesce(p_note, ''), 300), v_total, v_tab)
    returning id into v_id;
  return v_id;
end $$;

-- ürün fotoğrafları: herkese açık "menu" klasörü, yalnızca yönetici ve mutfak yükler
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('menu', 'menu', true, 1048576, array['image/webp', 'image/jpeg', 'image/png'])
on conflict (id) do nothing;
create policy menu_foto_ins on storage.objects for insert to authenticated
  with check (bucket_id = 'menu' and (select private.has_role('yonetici', 'mutfak')));
create policy menu_foto_upd on storage.objects for update to authenticated
  using (bucket_id = 'menu' and (select private.has_role('yonetici', 'mutfak')));
create policy menu_foto_del on storage.objects for delete to authenticated
  using (bucket_id = 'menu' and (select private.has_role('yonetici', 'mutfak')));
