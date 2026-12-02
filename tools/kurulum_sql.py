#!/usr/bin/env python3
"""Yeni müşteri için tek parça kurulum SQL'i üretir.

Kullanım:
  python3 tools/kurulum_sql.py --url https://<ref>.supabase.co --ad "Deniz Kızı Pansiyon" > kurulum.sql
  python3 tools/kurulum_sql.py --url https://<ref>.supabase.co --ad "…" --ornek-veri-yok > kurulum.sql

Çıktıyı yeni Supabase projesinin SQL Editor'üne yapıştırıp bir kez çalıştırın.
supabase/migrations/ içindeki dosyaları sırayla birleştirir ve projenin adresini ekler.
"""
import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MIG = ROOT / 'supabase' / 'migrations'


def sql_str(v: str) -> str:
    return "'" + v.replace("'", "''") + "'"


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--url', required=True, help='Supabase proje adresi, ör. https://abcd.supabase.co')
    ap.add_argument('--ad', required=True, help='Pansiyonun adı (misafir menüsünde görünür)')
    ap.add_argument('--ornek-veri-yok', action='store_true', help='Örnek oda, masa ve menüyü ekleme')
    a = ap.parse_args()

    try:
        sys.stdout.write(build_sql(a.url, a.ad, not a.ornek_veri_yok))
    except ValueError as e:
        sys.exit(str(e))


# örnek menü ürünlerinin çizimleri (GitHub Pages'te duruyor)
PHOTO_BASE = 'https://dogankku.github.io/avlu/img/menu/'
PHOTOS = {'Serpme kahvaltı (kişi)': 'kahvalti', 'Menemen': 'menemen', 'Sahanda sucuklu yumurta': 'sucuk', 'Çay': 'cay',
          'Türk kahvesi': 'turkkahvesi', 'Filtre kahve': 'filtre', 'Taze sıkma portakal': 'portakal', 'Ayran': 'ayran',
          'Su 0,5 L': 'su', 'Peynirli gözleme': 'gozleme', 'Meyve tabağı': 'meyve', 'Izgara levrek': 'levrek',
          'Mevsim salata': 'salata', 'Ev yapımı baklava': 'baklava'}


def build_sql(url: str, name: str, sample: bool = True) -> str:
    """Tüm göçleri tek işlemde birleştirir. Hatalı girdide ValueError."""
    url = url.rstrip('/')
    if not re.fullmatch(r'https://[a-z0-9]{10,40}\.supabase\.co', url):
        raise ValueError('Adres https://<ref>.supabase.co biçiminde olmalı.')
    name = name.strip()
    if not name or len(name) > 120:
        raise ValueError('İşletme adı 1-120 karakter olmalı.')

    files = sorted(p for p in MIG.glob('[0-9][0-9][0-9]_*.sql'))
    if not files or not files[0].name.startswith('001_'):
        raise ValueError('supabase/migrations bulunamadı.')

    out = [f'-- Avlu kurulum · {name} · {url}', '-- tools/kurulum_sql.py ile üretildi; bir kez çalıştırın.', 'begin;']
    for f in files:
        s = f.read_text(encoding='utf-8')
        if f.name.startswith('001_'):
            head, sep, seed = s.partition('-- ---------------------------------------------------------------- başlangıç verisi')
            seed = seed.split('-- ---------------------------------------------------------------- sıfırlama')[0]
            seed = seed.replace("values (1, 'Ege Taşı Pansiyon')", f'values (1, {sql_str(name)})')
            if not sample:
                seed = '\n' + f'insert into public.settings (id, hotel) values (1, {sql_str(name)});\n'
            s = head + sep + seed
        out.append(f'\n-- ================================================================ {f.name}\n' + s.strip())
    out.append('\n-- ================================================================ proje adresi (zamanlanmış senkron için)')
    out.append(f"insert into private.secrets (name, value) values ('project_url', {sql_str(url)})\n"
               "  on conflict (name) do update set value = excluded.value;")
    if sample:
        out.append('\n-- ================================================================ örnek menü çizimleri')
        out += [f"update public.menu_items set photo = {sql_str(PHOTO_BASE + f + '.webp')} where name = {sql_str(n)} and photo = '';"
                for n, f in PHOTOS.items()]
    out.append('commit;')
    return '\n'.join(out) + '\n'


if __name__ == '__main__':
    main()
