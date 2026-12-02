# Avlu · Pansiyon yönetimi + QR menü

Küçük pansiyonlar için tarayıcıda çalışan ön büro ve QR sipariş uygulaması (demo).

**Canlı:** https://dogankku.github.io/avlu/ (GitHub Pages açıldıktan sonra)

## Ekranlar

| Adres | Ne var |
|---|---|
| `#giris` | Tanıtım sayfası, kaydırınca çizilen "misafirin yolu" |
| `#panel` | Bugün: doluluk, giriş/çıkış, temizlik, açık siparişler |
| `#takvim` | 14 günlük oda × gün takvimi, boş hücreden rezervasyon |
| `#odalar` | Oda durumu (dolu / boş / temizlik), fiyat |
| `#rezervasyonlar` | Liste, arama, check-in (kimlik no), check-out (hesap) |
| `#menu-qr` | Menü yönetimi (TR/EN), her oda ve masa için QR kodu |
| `#siparisler` | Mutfak panosu: yeni → hazırlanıyor → teslim |
| `#misafir-oda-201`, `#misafir-masa-1` | Misafirin QR ile açtığı menü |

Odadan gelen sipariş teslim edilince tutarı misafirin oda hesabına yazılır, check-out'ta gece ücretiyle birlikte görünür.

## Geliştirme

Kaynak `src/app.html`, kütüphaneler `vendor/` içinde. Değişiklikten sonra:

```
python3 build.py
```

Bu komut her şeyi tek bir `index.html` dosyasında birleştirir. GitHub Pages bu dosyayı sunar.

## Bilinen sınırlar (demo)

- Veriler tarayıcının `localStorage`'ında durur. Misafirin telefonundan verilen sipariş, paneldeki cihaza **düşmez**; bunun için ortak bir veritabanı (Supabase / Firebase) gerekir.
- Kullanıcı girişi yok.
- KBS ve e-Arşiv entegrasyonları yok; kimlik no yalnızca kaydediliyor.

## Lisanslar

- [Lenis](https://github.com/darkroomengineering/lenis) — MIT
- [qrcode-generator](https://github.com/kazuhikoarase/qrcode-generator) — MIT
- Arayüz stili Scrolltide AI Studio skill'inin ev stili ve kaydırma desenlerinden (MIT) uyarlandı.
