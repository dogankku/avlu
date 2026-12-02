-- Avlu satış talepleri (yalnızca satıcının ana projesinde; müşteri kurulumlarına girmez)
-- Ana sayfadaki "Kurulum için yazın" formu buraya yazar. Panelde Ayarlar → Satış talepleri'nde görünür.
create table if not exists public.leads (
  id         uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  business   text not null check (length(business) between 2 and 120),
  city       text not null default '' check (length(city) <= 60),
  rooms      int  check (rooms between 0 and 2000),
  plan       text not null default '' check (plan in ('','menu','pansiyon','pro','buyuk')),
  name       text not null check (length(name) between 2 and 120),
  phone      text not null check (length(phone) between 7 and 30),
  email      text not null default '' check (length(email) <= 200),
  note       text not null default '' check (length(note) <= 1000),
  status     text not null default 'yeni' check (status in ('yeni','arandi','kuruldu','olmadi'))
);
alter table public.leads enable row level security;
drop policy if exists leads_read on public.leads;
drop policy if exists leads_upd on public.leads;
create policy leads_read on public.leads for select to authenticated using ((select private.has_role('yonetici')));
create policy leads_upd  on public.leads for update to authenticated using ((select private.has_role('yonetici'))) with check ((select private.has_role('yonetici')));

create or replace function public.lead_create(p_business text, p_city text, p_rooms int, p_plan text,
  p_name text, p_phone text, p_email text, p_note text, p_kvkk boolean) returns boolean
language plpgsql security definer set search_path = public as $$
declare v_digits text := regexp_replace(coalesce(p_phone,''), '\D', '', 'g');
begin
  if not coalesce(p_kvkk, false) then raise exception 'kvkk' using errcode = '22023'; end if;
  if length(v_digits) not between 10 and 15 then raise exception 'telefon' using errcode = '22023'; end if;
  if (select count(*) from leads where regexp_replace(phone, '\D', '', 'g') = v_digits and created_at > now() - interval '1 day') >= 3
     or (select count(*) from leads where created_at > now() - interval '1 hour') >= 30 then
    raise exception 'cok_fazla' using errcode = '54000';
  end if;
  insert into leads (business, city, rooms, plan, name, phone, email, note)
  values (btrim(p_business), btrim(coalesce(p_city,'')), p_rooms, coalesce(nullif(p_plan,''), ''), btrim(p_name), btrim(p_phone),
          btrim(coalesce(p_email,'')), left(coalesce(p_note,''), 1000));
  return true;
end $$;
revoke all on function public.lead_create(text, text, int, text, text, text, text, text, boolean) from public;
grant execute on function public.lead_create(text, text, int, text, text, text, text, text, boolean) to anon, authenticated;
