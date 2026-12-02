# Avlu · Pansiyon yönetimi + QR menü

Küçük pansiyonlar için tarayıcıda çalışan ön büro ve QR sipariş uygulaması. Veriler Supabase'de.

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

## Supabase (canlı veri)

Uygulama `config.js` içindeki Supabase projesine bağlanır. İçi boşsa demo modunda çalışır ve verileri tarayıcıda tutar.

- **Proje:** `avlu` (Frankfurt, eu-central-1)
- **Şema:** `supabase/schema.sql` (tablolar, güvenlik kuralları, misafir fonksiyonları, başlangıç verisi)
- **Personel:** Panele yalnızca `staff` tablosundaki hesaplar girebilir. **İlk açılan hesap otomatik olarak yönetici olur.**
- **Misafir:** Giriş yapmaz, tablolara erişemez. Yalnızca üç fonksiyonu çağırabilir: `guest_menu` (menüyü okur), `place_order` (siparişi verir; fiyatı sunucu menüden hesaplar, 10 dakikada en fazla 15 sipariş), `order_status` (siparişin durumunu gösterir).
- **Canlı güncelleme:** Misafirin siparişi panele anında düşer ve sesli uyarı verir. Bağlantı koparsa panel verileri 30 saniyede bir yeniden çeker.

### Yeni personel eklemek

Kişi önce giriş ekranından "Hesap oluştur" ile kaydolur, sonra Supabase SQL Editor'de şu komut çalıştırılır:

```sql
insert into public.staff (user_id)
select id from auth.users where email = 'personel@ornek.com';
```

## Geliştirme

Kaynak `src/app.html`, kütüphaneler `vendor/` içinde. Değişiklikten sonra:

```
python3 build.py
```

`config.js` ve `vendor/supabase.js` ayrı dosya olarak yüklenir. Geri kalan her şey `index.html`'de birleşir.

## Bilinen sınırlar

- KBS ve e-Arşiv entegrasyonları yok; kimlik no yalnızca kaydediliyor.
- Tek pansiyon içindir; birden çok işletme (abonelik) için tablolara `hotel_id` eklenmesi gerekir.
- Odadan gelen sipariş, odada o an "İçeride" görünen rezervasyonun hesabına yazılır.

## Lisanslar

- [Lenis](https://github.com/darkroomengineering/lenis) — MIT
- [qrcode-generator](https://github.com/kazuhikoarase/qrcode-generator) — MIT
- [supabase-js](https://github.com/supabase/supabase-js) — MIT
- Arayüz stili Scrolltide AI Studio skill'inin ev stili ve kaydırma desenlerinden (MIT) uyarlandı.
