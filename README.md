# Avlu · Pansiyon ve otel yönetimi + QR menü

Pansiyonlar ve oteller (1–150 oda) için tarayıcıda çalışan ön büro ve QR sipariş uygulaması. Veriler Supabase'de.

- **Tanıtım:** https://dogankku.github.io/avlu/
- **Demo (sunucusuz, tarayıcıda):** https://dogankku.github.io/avlu/?demo
- **Bir pansiyonun paneli:** `https://dogankku.github.io/avlu/?p=<kısa-ad>` (QR kodları da bu adresi taşır)

## Ekranlar

| Adres | Ne var |
|---|---|
| `#giris` | Tanıtım sayfası, kaydırınca çizilen "misafirin yolu" |
| `#panel` | Bugün: doluluk, giriş/çıkış, temizlik, açık siparişler |
| `#takvim` | 14 günlük oda × gün takvimi, haftalık ileri/geri, oda tipi ve kat filtresi, günlük doluluk satırı, boş hücreden rezervasyon, çubuğu sürükleyip başka oda / tarihe taşıma |
| `#odalar` | Oda durumu (dolu / boş / temizlik), fiyat |
| `#rezervasyonlar` | Liste, arama, online talepleri onaylama, check-in (KBS bilgileri, refakatçiler), check-out (hesap), fatura bilgisi, WhatsApp mesajları |
| `#misafirler` | Misafir geçmişi: tekrar gelenler, harcama, VIP, not, yaklaşan doğum günleri |
| `#kbs` | KBS'ye bildirilecek giriş ve çıkışlar (her kişi ayrı), CSV / yazdır, "bildirildi" işareti |
| `#menu-qr` | Menü yönetimi (TR/EN/DE/RU): fotoğraf, kısa açıklama, 14 alerjen ve diyet etiketleri, seçenek grupları (porsiyon, şeker, ekstra; fiyat farklı, zorunlu/çoklu); her oda ve masa için QR kodu |
| `#siparisler` | Mutfak panosu: yeni → hazırlanıyor → teslim; 80 mm mutfak fişi, isteğe bağlı otomatik yazdırma |
| `#masalar` | Masa adisyonları: açık hesaplar, ödeme al (nakit/kart), eşit ya da kalem kalem böl, ikram, kapat, yazdır; garson çağrıları |
| `#fiyatlar` | Sezon / hafta sonu / oda bazlı fiyat kuralları, 14 günlük fiyat önizlemesi (yönetici) |
| `#raporlar` | Aylık doluluk, konaklama geliri, ortalama gecelik fiyat, oda başı gelir, kanal dağılımı, tahsilat, QR satışları, CSV (yönetici) |
| `#faturalar` | Ay ay çıkışlar; matrah, KDV ve konaklama vergisi ayrımı; e-Arşiv entegratörüne aktarım CSV'si (yönetici) |
| `#misafir-oda-201`, `#misafir-masa-1` | Misafirin QR ile açtığı menü (TR/EN/DE/RU), altta aydınlatma metni |
| `#rezervasyon` | Herkese açık online rezervasyon sayfası: müsaitlik, fiyat, talep (Ayarlar'dan açılır) |

Odadan gelen sipariş teslim edilince tutarı misafirin oda hesabına yazılır, check-out'ta gece ücretiyle birlikte görünür.

## Supabase (canlı veri)

Uygulama `config.js` içindeki Supabase projesine bağlanır. İçi boşsa demo modunda çalışır ve verileri tarayıcıda tutar.

- **Proje:** `avlu` (Frankfurt, eu-central-1)
- **Şema:** `supabase/migrations/` içindeki dosyalar, sırayla (001 kurulum, 002 ödemeler + döküm + roller, 003 kanal senkronu, 004 online ödeme, 005 cron adresi, 006 fiyat kuralları, 007 adisyon ve çağrılar)
- **Sunucu fonksiyonları:** `supabase/functions/kanal` (iCal dışa/içe aktarma) ve `supabase/functions/odeme` (PayTR/iyzico). İkisinde de JWT doğrulaması kapalıdır; her biri kendi yetki/imza kontrolünü yapar.
- **Personel ve roller:** Panele yalnızca `staff` tablosundaki hesaplar girebilir. **İlk açılan hesap otomatik olarak yönetici olur.**
  - *Yönetici:* her şey; silme, oda ve fiyat, ayarlar, personel
  - *Resepsiyon:* rezervasyon, check-in/out, ödeme alma, siparişler
  - *Mutfak:* siparişler ve menü; misafir, kimlik ve ödeme bilgilerini **göremez** (veritabanı kuralıyla)
- **Ödemeler:** kapora, ödeme ve iade kaydı; nakit, kart, havale. Bakiye rezervasyonda ve check-out'ta görünür. Ödemeyi yalnızca yönetici silebilir.
- **İptal / gelmedi:** oda boşalır, alınan kapora "alıkonan" olarak kalır.
- **Hesap dökümü:** rezervasyon penceresinden ya da check-out'tan yazdırılır (bilgi amaçlı, fatura yerine geçmez). İşletme bilgileri Ayarlar'dan girilir.
- **Kanal senkronu (Booking.com, Airbnb):** iCal ile iki yönlü. Her odanın gizli anahtarlı takvim linki kanala verilir; kanalın takvim linki Ayarlar → Kanallar'dan eklenir. `kanal` edge function'ı 15 dakikada bir (pg_cron) okur: yeni rezervasyonu ekler, tarihi değişeni günceller, kanaldan kalkanı iptal eder. Çakışan rezervasyon eklenmez, Bugün ekranında uyarı çıkar. Avlu'nun kendi gönderdiği doluluk geri gelirse (yankı) ve Airbnb'nin "Not available" kapatmaları atlanır.
- **QR'dan online ödeme (PayTR veya iyzico):** Her işletme Ayarlar → Online ödeme'den sağlayıcısını seçip kendi üye işyeri bilgilerini girer (anahtarlar yalnızca sunucuda, `private.pay_config`). Misafir siparişten sonra "Kartla öde" ile sağlayıcının güvenli sayfasına gider. Tutar her zaman veritabanındaki siparişten alınır. PayTR'de sonuç imzalı bildirimle (`odeme` fonksiyonu, Bildirim URL), iyzico'da dönüşte iyzico'dan sorgulanarak doğrulanır; tekrar gelen bildirimler bir kez işlenir. Kartla ödenen oda siparişi oda hesabına ayrıca yazılmaz; oda hesabına yazılmış sipariş kartla ödenemez.
- **Fiyat kuralları:** tarih aralığı, oda (ya da tümü), gece günleri; sabit gecelik fiyat ya da taban fiyata yüzde. Çakışan kurallarda önceliği yüksek olan geçerli. Rezervasyonun konaklama tutarı kayıt anında hesaplanıp kilitlenir (`stay_price`); resepsiyon elle değiştirebilir, erken çıkışta gece oranında düşer.
- **Raporlar:** ayın payı esasıyla (bir rezervasyonun yalnızca o aya düşen geceleri ve tutarı sayılır). CSV noktalı virgüllü, Türkçe Excel'de doğrudan açılır.
- **Adisyon:** masa siparişleri, hesap kapanana kadar o masanın açık adisyonunda toplanır (`tabs`). QR'dan kartla ödenen siparişler ödenmiş sayılır; kalan sıfırlanmadan hesap kapatılamaz (`tab_close`, veritabanında kontrol). Misafir menüden **Garson çağır**, **Hesap iste**, **Hesabı gör** kullanabilir; çağrılar panelde sesli uyarıyla düşer.
- **Oda siparişi:** mutfak teslim ettiğinde tutar, odada kalan misafirin hesabına veritabanında otomatik yazılır.
- **Misafir:** Giriş yapmaz, tablolara erişemez. Yalnızca üç fonksiyonu çağırabilir: `guest_menu` (menüyü okur), `place_order` (siparişi verir; fiyatı sunucu menüden hesaplar, 10 dakikada en fazla 15 sipariş), `order_status` (siparişin durumunu gösterir).
- **Canlı güncelleme:** Misafirin siparişi panele anında düşer ve sesli uyarı verir. Bağlantı koparsa panel verileri 30 saniyede bir yeniden çeker.

### Yeni personel eklemek

Kişi önce giriş ekranından "Hesap oluştur" ile kaydolup e-postasını onaylar. Sonra yönetici **Ayarlar → Personel** bölümünden e-postasını yazıp rolünü seçer.

## Geliştirme

Kaynak `src/app.html`, kütüphaneler `vendor/` içinde. Değişiklikten sonra:

```
python3 build.py
```

`config.js` ve `vendor/supabase.js` ayrı dosya olarak yüklenir. Geri kalan her şey `index.html`'de birleşir.

## Yeni müşteri kurulumu

Her pansiyon kendi Supabase projesini kullanır; uygulama tek adreste kalır, `?p=<kısa-ad>` hangi projeye bağlanılacağını seçer.

1. **Supabase projesi aç:** Pro plandaki organizasyonda, bölge `eu-central-1` (Frankfurt), ad `avlu-<kısa-ad>`. Ücretsiz planda en fazla 2 aktif proje olur ve hareketsiz projeler 1 hafta sonra durur; satılan kurulumlar için uygun değildir.
2. **Veritabanını kur:** `python3 tools/kurulum_sql.py --url https://<ref>.supabase.co --ad "Pansiyon Adı" > kurulum.sql` çıktısını projenin SQL Editor'ünde bir kez çalıştır. (`--ornek-veri-yok` ile örnek oda/menü eklenmez.)
3. **Sunucu fonksiyonlarını yükle:** `supabase/functions/kanal` ve `supabase/functions/odeme`, ikisi de **JWT doğrulaması kapalı** (CLI: `supabase functions deploy kanal --no-verify-jwt --project-ref <ref>`, aynısı `odeme` için).
4. **Giriş adresi:** Authentication → URL Configuration → Site URL: `https://dogankku.github.io/avlu/?p=<kısa-ad>`
5. **Uygulamaya tanıt:** `config.js` → `AVLU_MUSTERILER` içine `'<kısa-ad>': { ad, url, key, plan }` ekle (key: Settings → API Keys → publishable; plan: `'menu'`, `'pansiyon'` ya da `'pro'`, yazılmazsa `pro`). Push et.
6. **Teslim:** Pansiyon sahibi `https://dogankku.github.io/avlu/?p=<kısa-ad>` adresinde "Hesap oluştur" ile ilk hesabı açar; ilk hesap otomatik yönetici olur. Odaları, menüyü ve Ayarlar'ı kendisi düzenler.
7. İsterse: Ayarlar → Kanallar (Booking/Airbnb) ve Ayarlar → Online ödeme.

Maliyet kabaca: Pro plan ayda 25 $ (organizasyon başına) + her proje için yaklaşık 10 $ sunucu ücreti; planla gelen 10 $ kredi bir projeyi karşılar. Güncel fiyat için supabase.com/pricing.

## Satış planları

| Plan | Aylık | Yıllık (2 ay bedava) | Kimin için | Açılan ekranlar |
|---|---|---|---|---|
| Menü | 890 ₺ | 8.900 ₺ | Kafe, restoran, plaj barı | Menü ve QR (yalnız masalar), Siparişler, Masalar, Ayarlar; 3 personel |
| Pansiyon | 1.790 ₺ | 17.900 ₺ | 30 odaya kadar pansiyon, butik otel | + Bugün, Takvim, Odalar, Rezervasyonlar, Fiyatlar, Raporlar, oda QR'ı; 8 personel |
| Pro | 2.790 ₺ + 40 odanın üstünde oda başı 35 ₺/ay | 27.900 ₺ + aynı ek | Otel, tatil köyü, 150 odaya kadar (daha büyüğü teklifle) | + Booking.com/Airbnb senkronu, QR'dan online ödeme; sınırsız personel, öncelikli destek |

Örnek: 120 odalı otel Pro'da ayda 2.790 + 80 × 35 = 5.590 ₺. Kurulum 2.500 ₺ (yıllıkta ücretsiz), 14 gün deneme, fiyatlara KDV dahil değil. Fiyatlar 2026 sonu Türkiye pazarına göre (QR menü abonelikleri ayda yaklaşık 300–1.500 ₺; pansiyon programları ayda 10–15 $ / oda bandında) ve müşteri başına ~10 $/ay Supabase maliyeti düşülerek konuldu; değiştirmek için `src/app.html` içindeki `#fiyat` bölümü.

Plan, `config.js`'teki `plan` alanıyla müşteri başına seçilir. Kapalı ekranlar yöneticiye kilitli görünür ("Pansiyon" / "Pro" etiketi) ve yükseltme kartı gösterir; mutfak ve resepsiyon rolleri hiç görmez. Kısıt tarayıcı tarafındadır: veritabanı kurulumu her planda aynıdır, bu yüzden yükseltme yalnızca `plan` değerini değiştirip push etmektir. Oda ve personel sayısı sınırı yazılımda zorlanmaz, sözleşmede yer alır.

Demo: `?demo&plan=menu`, `?demo&plan=pansiyon`, `?demo&plan=pro` ya da paneldeki "Demo planı" seçimi.

## Online ödemeyi açmadan önce

1. Ayarlar → Online ödeme'de **Test modu açıkken** sağlayıcı bilgilerini gir.
2. PayTR: mağaza panelindeki Bildirim URL'sine `https://<proje>.supabase.co/functions/v1/odeme` adresini gir.
3. iyzico: test modunda sandbox anahtarları kullanılır (sandbox-merchant.iyzipay.com).
4. Bir masa QR'ından küçük bir sipariş verip sağlayıcının test kartıyla öde; panelde "Kartla ödendi" etiketini gör.
5. Ancak bundan sonra test modunu kapat.

## Menü: seçenekler, fotoğraf, alerjen

- **Seçenek grupları:** Ürün düzenle → Seçenekler. Her satıra bir seçenek: `Yarım | Half | -60` (ad, İngilizce ad, fiyat farkı). Grup "zorunlu" ya da "birden çok seçilebilir" olabilir. Fiyat ve sipariş adı ("Türk kahvesi (Orta)") sunucuda hesaplanır; misafir fiyatı değiştiremez.
- **Fotoğraf:** Ürün düzenle → Fotoğraf seç. Tarayıcıda 900 px'e küçültülüp Supabase Storage'daki herkese açık `menu` klasörüne yüklenir (yalnız yönetici ve mutfak yükleyebilir, dosya en çok 1 MB).
- **Alerjen:** AB'nin 14 alerjeni ve vegan / vejetaryen / glutensiz / acı etiketleri. Misafir "Alerjen filtresi"nden kaçındığı alerjenleri seçer, o ürünler işaretlenir.

## KVKK, KBS ve fatura

- **Aydınlatma metni:** Ayarlar → KVKK. Boşsa işletme bilgileriyle doldurulan şablon kullanılır; misafir menüsünde, online rezervasyonda ve imzalı yazdırılan formda çıkar. Şablon bir başlangıçtır, hukukçuya kontrol ettirilmeli.
- **Açık rıza:** Rezervasyonda "aydınlatma iletildi" ve "kampanya mesajı rızası" ayrı işaretlenir. WhatsApp'ta kampanya şablonu yalnızca rıza verenlerde açılır. Toplu ticari ileti göndermeden önce İYS kaydı gerekir.
- **Saklama süresi:** Ayarlar'daki süre (varsayılan 36 ay) dolan konaklamalarda "Süresi dolanları anonimleştir" kişisel veriyi siler; tutarlar raporlar için kalır, faturası kesilmiş kayıtların fatura bilgisi korunur (VUK).
- **KBS:** Avlu Emniyet/Jandarma KBS'ye bağlanmaz. Check-in için kimlik no, yabancıda doğum tarihi ve cinsiyet, odadaki diğer kişilerin bilgisi istenir; KBS ekranı bildirilecek herkesi listeler, girdikten sonra "Bildirildi" işaretlenir.
- **Fatura:** Avlu fatura kesmez. Faturalar ekranı vergiler dahil fiyatlardan matrahı ayırır (geceleme KDV %10, yiyecek %10, konaklama vergisi; 1 Mayıs – 31 Aralık 2026 geceleri için %1) ve entegratöre aktarım CSV'si verir. Fatura no rezervasyona yazılınca liste kapanır.

## Online rezervasyon

Ayarlar → Online rezervasyon'dan açılır; adres `…/?p=<kısa-ad>#rezervasyon`. Misafir tarih ve kişi seçer, aynı tipteki boş odalar tek kartta fiyatıyla görünür (fiyat sunucuda kurallardan hesaplanır). Talep odayı tutar ve panelde "Onay bekleyen online talepler"e düşer; onaylayınca WhatsApp/e-posta ile bildirilir, reddedilince oda açılır. Kötüye kullanıma karşı aynı numaradan günde 3, toplamda saatte 20 talep sınırı vardır. Odaların kişi kapasitesi Odalar → Düzenle'den girilir.

## Telefona kurulum (PWA)

Panel tarayıcıda "Ana ekrana ekle" ile uygulama gibi kurulur; açılınca en son kullanılan işletmeye döner. Uygulama kabuğu önbellekte tutulur, bu yüzden zayıf bağlantıda da açılır; veriler ve siparişler için internet gerekir.

## Bilinen sınırlar

- e-Arşiv faturası ve KBS bildirimi doğrudan gönderilmez; Avlu listeyi hazırlar, gönderim entegratör / KBS ekranından yapılır.
- Misafirler ekranındaki eşleştirme telefon numarasının son 10 hanesine (telefon yoksa ada) göre yapılır.
- iCal senkronu anlık değildir: Avlu 15 dakikada bir, kanallar kendi aralıklarıyla okur. Fiyat ve müsaitlik aktarımı (gerçek kanal yöneticisi API'si) yoktur; kanaldan gelen kayıtlarda misafir adı genelde bulunmaz.
- Her kurulum tek tesis içindir (150 odaya kadar denendi); birden çok tesisi tek panelde yönetmek için tablolara `hotel_id` eklenmesi gerekir.
- Online ödemede iade/iptal panelden yapılmaz; sağlayıcının kendi panelinden yapılır.
- iyzico alıcı bilgileri (T.C. kimlik no vb.) misafirden istenmez, yer tutucu değerlerle gönderilir.
- Odadan gelen sipariş, odada o an "İçeride" görünen rezervasyonun hesabına yazılır.

## Lisanslar

- [Lenis](https://github.com/darkroomengineering/lenis) — MIT
- [qrcode-generator](https://github.com/kazuhikoarase/qrcode-generator) — MIT
- [supabase-js](https://github.com/supabase/supabase-js) — MIT
- Arayüz stili Scrolltide AI Studio skill'inin ev stili ve kaydırma desenlerinden (MIT) uyarlandı.
