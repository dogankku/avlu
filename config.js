// Avlu · hangi pansiyonun veritabanına bağlanılacağı
//
// Her müşteri (pansiyon) kendi Supabase projesini kullanır. Adres:
//   https://dogankku.github.io/avlu/?p=<kısa-ad>            → personel paneli
//   https://dogankku.github.io/avlu/?p=<kısa-ad>#misafir-…  → misafir menüsü (QR kodları bunu taşır)
// Demo (tarayıcıda, sunucusuz):  https://dogankku.github.io/avlu/?demo
//
// "key" alanı herkese açık olacak şekilde tasarlanmış publishable anahtardır; veriler veritabanındaki
// güvenlik kurallarıyla (RLS) korunur. Gizli anahtarları (service_role, secret) ASLA buraya yazmayın.

// ?p= verilmezse kullanılan proje
window.AVLU_CONFIG = {
  url: 'https://yukkgvwcfevmujusyhfx.supabase.co',
  key: 'sb_publishable_yUQmvoDhUXf-_BmRmcwpng_XihzkdFE'
};

// Müşteriler: kısa ad (küçük harf, rakam, -) → proje bilgileri
window.AVLU_MUSTERILER = {
  'avlu': {
    ad: 'Avlu (ana proje)',
    url: 'https://yukkgvwcfevmujusyhfx.supabase.co',
    key: 'sb_publishable_yUQmvoDhUXf-_BmRmcwpng_XihzkdFE'
  }
  // 'ege-tasi': { ad: 'Ege Taşı Pansiyon', url: 'https://<ref>.supabase.co', key: 'sb_publishable_…', plan: 'pansiyon', bitis: '2026-12-16', deneme: true },
  //   plan:   'menu' | 'pansiyon' | 'pro'  (yazılmazsa 'pro')
  //   bitis:  aboneliğin ya da denemenin son günü (YYYY-AA-GG). Ertesi gün panel salt okunur olur, QR sipariş
  //           ve online rezervasyon kapanır, veri silinmez. 7 gün önceden uyarı çıkar. Yazılmazsa süresiz.
  //   deneme: true ise uyarılarda "deneme süresi" yazar.
  // Yeni müşteri eklemenin kolay yolu: python3 tools/yeni_musteri.py --help
};

// SENİN (Avlu'yu satanın) bilgilerin: ana sayfadaki İletişim bölümü, teklif formunun aydınlatma metni,
// müşterilerin abonelik uyarıları bunları kullanır. Her işletmenin kendi telefonu ise ilk girişte panelden girilir.
// Boş bırakılan alan gösterilmez.
window.AVLU_SATIS = {
  unvan: '',        // ana sayfadaki aydınlatma metninde veri sorumlusu olarak görünür: şirket unvanı ya da ad soyad
  adres: '',        // açık adres (KVKK başvuruları için)
  telefon: '',      // örn. '0532 000 00 00'
  whatsapp: '',     // ülke koduyla, örn. '905320000000'
  eposta: ''        // örn. 'satis@ornek.com'
};
