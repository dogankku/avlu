#!/usr/bin/env python3
"""Avlu · yeni müşteri kurulumu, tek komutla.

Ne yapar:
  1. Supabase'de yeni proje açar (avlu-<kısa-ad>, Frankfurt)
  2. Proje hazır olana kadar bekler
  3. Veritabanını kurar (tools/kurulum_sql.py ile aynı SQL; tablolar, güvenlik kuralları, örnek veri)
  4. Giriş ayarlarını yapar: site adresi, yönlendirme izni, en az 10 karakter ve harf+rakam içeren şifre,
     sızdırılmış şifre koruması (yalnızca ücretli Supabase planında açılır)
  5. Sunucu fonksiyonlarını (kanal, odeme) Supabase CLI ile yükler
  6. config.js'e müşteriyi ekler (plan, deneme bitiş tarihi)

Gerekenler:
  SUPABASE_ACCESS_TOKEN   supabase.com/dashboard/account/tokens adresinden alınan kişisel anahtar (sbp_ ile başlar).
                          Ortam değişkeni yerine .kurulum/token dosyasına tek satır olarak da yazılabilir (git'e girmez).
  SUPABASE_ORG            organizasyonun kısa adı (slug); --org ile de verilebilir
  Supabase CLI (npx supabase) fonksiyon yüklemek için; yoksa komutlar ekrana yazılır

Örnek:
  export SUPABASE_ACCESS_TOKEN=sbp_…
  python3 tools/yeni_musteri.py --kisa deniz-kizi --ad "Deniz Kızı Pansiyon" --plan pansiyon
  python3 tools/yeni_musteri.py --kisa mavi-otel --ad "Mavi Otel" --plan pro --bitis 2027-12-31 --ornek-veri-yok
  python3 tools/yeni_musteri.py --kisa deneme --ad "Deneme" --kuru     # hiçbir şey yapmadan planı gösterir

Veritabanı şifresi .kurulum/<kısa-ad>.txt dosyasına yazılır (git'e girmez). Bir şifre yöneticisine taşıyın.
"""
import argparse

PW_CHARS = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ:0123456789'   # harf ve rakam
import datetime as dt
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / 'tools'))
from kurulum_sql import build_sql  # noqa: E402

PLANS = ('menu', 'pansiyon', 'pro')


class ApiError(Exception):
    def __init__(self, status, body):
        super().__init__(f'HTTP {status}: {body[:400]}')
        self.status, self.body = status, body


class Api:
    def __init__(self, base, token):
        self.base, self.token = base.rstrip('/'), token

    def call(self, method, path, body=None, ok=(200, 201, 204)):
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(self.base + path, data=data, method=method, headers={
            'Authorization': f'Bearer {self.token}', 'Content-Type': 'application/json', 'User-Agent': 'avlu-kurulum/1'})
        try:
            with urllib.request.urlopen(req, timeout=120) as r:
                raw = r.read().decode() or 'null'
                if r.status not in ok:
                    raise ApiError(r.status, raw)
                return json.loads(raw)
        except urllib.error.HTTPError as e:
            raise ApiError(e.code, e.read().decode(errors='replace')) from None


def step(n, msg):
    print(f'\n[{n}/6] {msg}', flush=True)


def add_to_config(cfg: Path, slug: str, entry: dict) -> None:
    s = cfg.read_text(encoding='utf-8')
    if re.search(rf"^\s*'{re.escape(slug)}'\s*:", s, re.M):
        raise SystemExit(f"config.js'te '{slug}' zaten var.")
    start = s.index('window.AVLU_MUSTERILER = {')
    end = s.index('\n};', start)
    block = s[start:end]
    # son gerçek girişin sonuna virgül koy, yorum satırlarını yerinde bırak
    lines = block.split('\n')
    last = max(i for i, l in enumerate(lines) if l.strip() and not l.strip().startswith('//'))
    if not lines[last].rstrip().endswith(('{', ',')):
        lines[last] = lines[last].rstrip() + ','
    body = ',\n'.join(f'    {k}: {json.dumps(v, ensure_ascii=False)}' for k, v in entry.items())
    lines.insert(last + 1, f"  '{slug}': {{\n{body}\n  }}")
    cfg.write_text(s[:start] + '\n'.join(lines) + s[end:], encoding='utf-8')


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--kisa', required=True, help='adresteki kısa ad: küçük harf, rakam, - (ör. deniz-kizi)')
    ap.add_argument('--ad', required=True, help='işletmenin adı (misafir menüsünde görünür)')
    ap.add_argument('--plan', choices=PLANS, default='pansiyon')
    ap.add_argument('--bitis', help='abonelik son günü YYYY-AA-GG; verilmezse bugünden itibaren --deneme-gun kadar deneme')
    ap.add_argument('--deneme-gun', type=int, default=14)
    ap.add_argument('--org', default=os.environ.get('SUPABASE_ORG', ''), help='Supabase organizasyon slug')
    ap.add_argument('--bolge', default='eu-central-1', help='Supabase bölgesi (varsayılan Frankfurt)')
    ap.add_argument('--site', default='https://dogankku.github.io/avlu/', help='uygulamanın yayın adresi')
    ap.add_argument('--ornek-veri-yok', action='store_true', help='örnek oda, masa ve menüyü ekleme')
    ap.add_argument('--fonksiyon-yok', action='store_true', help='sunucu fonksiyonlarını yükleme (sonra elle)')
    ap.add_argument('--kuru', action='store_true', help='hiçbir şey yapma, yalnızca planı göster')
    ap.add_argument('--api', default='https://api.supabase.com', help=argparse.SUPPRESS)
    ap.add_argument('--config', default=str(ROOT / 'config.js'), help=argparse.SUPPRESS)
    ap.add_argument('--bekle', type=int, default=600, help=argparse.SUPPRESS)
    a = ap.parse_args()

    slug = a.kisa.strip().lower()
    if not re.fullmatch(r'[a-z0-9](?:[a-z0-9-]{0,28}[a-z0-9])?', slug):
        sys.exit('Kısa ad yalnızca küçük harf, rakam ve - içerebilir (en çok 30).')
    name = a.ad.strip()
    if not 1 <= len(name) <= 120:
        sys.exit('İşletme adı 1-120 karakter olmalı.')
    today = dt.date.today()
    if a.bitis:
        try:
            end = dt.date.fromisoformat(a.bitis)
        except ValueError:
            sys.exit('--bitis YYYY-AA-GG biçiminde olmalı.')
        trial = False
    else:
        end, trial = today + dt.timedelta(days=a.deneme_gun), True
    site = a.site if a.site.endswith('/') else a.site + '/'
    cfg = Path(a.config)
    if re.search(rf"^\s*'{re.escape(slug)}'\s*:", cfg.read_text(encoding='utf-8'), re.M):
        sys.exit(f"config.js'te '{slug}' zaten var.")

    print(f'Müşteri: {name}  ·  adres: {site}?p={slug}')
    print(f'Plan: {a.plan}  ·  {"deneme" if trial else "abonelik"} son günü: {end.isoformat()}')
    print(f'Supabase projesi: avlu-{slug} ({a.bolge}), örnek veri: {"hayır" if a.ornek_veri_yok else "evet"}')
    if a.kuru:
        print('\n--kuru: hiçbir şey yapılmadı.')
        return

    token = os.environ.get('SUPABASE_ACCESS_TOKEN', '').strip()
    tfile = ROOT / '.kurulum' / 'token'
    if not token and tfile.exists():
        token = tfile.read_text(encoding='utf-8').strip()
    if not token:
        sys.exit('Supabase erişim anahtarı yok. supabase.com/dashboard/account/tokens adresinden "Generate new token" ile\n'
                 'oluştur, sonra ya SUPABASE_ACCESS_TOKEN ortam değişkenine ya da .kurulum/token dosyasına yaz.')
    if not token.startswith('sbp_'):
        sys.exit('Erişim anahtarı sbp_ ile başlamalı. Proje anahtarını (anon/publishable) değil, hesap anahtarını kullan.')
    if not a.org:
        sys.exit('Organizasyon belirtilmedi: --org <slug> ya da SUPABASE_ORG.')
    api = Api(a.api, token)

    # 1 ── proje
    step(1, 'Supabase projesi açılıyor')
    db_pass = secrets.token_urlsafe(24)
    body = {'name': f'avlu-{slug}', 'organization_slug': a.org, 'db_pass': db_pass,
            'region_selection': {'type': 'specific', 'code': a.bolge}}
    try:
        proj = api.call('POST', '/v1/projects', body)
    except ApiError as e:
        if e.status != 400:
            raise
        body.pop('region_selection')
        body['region'] = a.bolge                     # eski API biçimi
        proj = api.call('POST', '/v1/projects', body)
    ref = proj['ref'] if 'ref' in proj else proj['id']
    url = f'https://{ref}.supabase.co'
    secret_dir = ROOT / '.kurulum'
    secret_dir.mkdir(exist_ok=True)
    (secret_dir / f'{slug}.txt').write_text(f'{name}\nproje: {ref}\nadres: {url}\nveritabanı şifresi: {db_pass}\n', encoding='utf-8')
    print(f'   proje {ref} açıldı; veritabanı şifresi .kurulum/{slug}.txt')

    # 2 ── hazır olmasını bekle
    step(2, 'Proje hazırlanıyor (genelde 1-3 dakika)')
    t0 = time.time()
    while True:
        st = api.call('GET', f'/v1/projects/{ref}').get('status')
        if st == 'ACTIVE_HEALTHY':
            break
        if time.time() - t0 > a.bekle:
            sys.exit(f'Proje {a.bekle} sn içinde hazır olmadı (durum: {st}). Supabase panelinden bakın; sonra '
                     f'tools/kurulum_sql.py ile devam edilebilir.')
        print(f'   durum: {st} …', flush=True)
        time.sleep(10)

    # 3 ── veritabanı
    step(3, 'Veritabanı kuruluyor')
    sql = build_sql(url, name, not a.ornek_veri_yok)
    for attempt in range(3):
        try:
            api.call('POST', f'/v1/projects/{ref}/database/query', {'query': sql})
            break
        except ApiError as e:
            if attempt == 2 or e.status < 500:
                raise
            time.sleep(15)                          # yeni projede veritabanı birkaç saniye geç açılabiliyor
    print('   tablolar, güvenlik kuralları ve zamanlanmış senkron hazır')

    # 4 ── giriş ayarları
    step(4, 'Giriş ayarları yapılıyor')
    auth = {'site_url': f'{site}?p={slug}', 'uri_allow_list': f'{site}**', 'password_min_length': 10,
            'password_required_characters': PW_CHARS, 'password_hibp_enabled': True}
    try:
        api.call('PATCH', f'/v1/projects/{ref}/config/auth', auth)
    except ApiError as e:
        if e.status not in (400, 402, 403):
            raise
        auth.pop('password_hibp_enabled')            # sızdırılmış şifre koruması yalnızca ücretli planda
        try:
            api.call('PATCH', f'/v1/projects/{ref}/config/auth', auth)
        except ApiError as e2:
            if e2.status != 400:
                raise
            auth.pop('password_required_characters')  # uygulama harf+rakam kuralını kendisi de uygular
            api.call('PATCH', f'/v1/projects/{ref}/config/auth', auth)
        print('   not: sızdırılmış şifre koruması bu planda açılamadı (Supabase Pro gerekir)')
    print(f'   site adresi {site}?p={slug}')

    # 5 ── fonksiyonlar
    step(5, 'Sunucu fonksiyonları yükleniyor')
    cmds = [['supabase', 'functions', 'deploy', fn, '--project-ref', ref, '--no-verify-jwt', '--use-api'] for fn in ('kanal', 'odeme')]
    cli = shutil.which('supabase') or (shutil.which('npx') and 'npx')
    if a.fonksiyon_yok or not cli:
        print('   atlandı. Elle yüklemek için:')
        for c in cmds:
            print('     ' + ' '.join(c))
    else:
        for c in cmds:
            run = (['npx', '--yes'] + c) if cli == 'npx' else c
            r = subprocess.run(run, cwd=ROOT, env={**os.environ, 'SUPABASE_ACCESS_TOKEN': token})
            if r.returncode:
                print('   yüklenemedi; sonra elle çalıştırın: ' + ' '.join(c))

    # 6 ── config.js
    step(6, "config.js'e ekleniyor")
    keys = api.call('GET', f'/v1/projects/{ref}/api-keys?reveal=false')
    pub = next((k.get('api_key') for k in keys if k.get('type') == 'publishable' and k.get('api_key')), None) \
        or next((k.get('api_key') for k in keys if k.get('name') == 'anon' and k.get('api_key')), None)
    if not pub:
        sys.exit('Publishable anahtar alınamadı; Supabase → Settings → API Keys\'ten kopyalayıp config.js\'e elle ekleyin.')
    entry = {'ad': name, 'url': url, 'key': pub, 'plan': a.plan, 'bitis': end.isoformat()}
    if trial:
        entry['deneme'] = True
    add_to_config(cfg, slug, entry)

    print(f"""
Bitti. Sırada:
  1. git add config.js && git commit -m "Yeni müşteri: {name}" && git push
  2. Müşteriye ver: {site}?p={slug}
     İlk "Hesap oluştur" diyen kişi yönetici olur; diğer personeli Ayarlar → Personel'den ekler.
  3. QR kodları Menü ve QR ekranından yazdırılır.
  4. {"Deneme" if trial else "Abonelik"} {end.isoformat()} günü biter; uzatmak için config.js'te bitis'i değiştirip push edin.
""")


if __name__ == '__main__':
    try:
        main()
    except ApiError as e:
        sys.exit(f'Supabase hata verdi: {e}')
