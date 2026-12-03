// Avlu · QR'dan online ödeme (PayTR veya iyzico; işletme Ayarlar'dan seçer)
//
// POST {"action":"start","order_id":"…","return_url":"https://…#misafir-masa-1","lang":"tr"}
//      → misafiri sağlayıcının güvenli ödeme sayfasına göndermek için {url}
// POST (form) merchant_oid,status,total_amount,hash  → PayTR bildirimi (Bildirim URL). Yanıt: "OK"
// POST ?p=iyzico&i=<intent>  (form) token            → iyzico dönüşü; sonucu iyzico'dan sorgular, misafiri geri yönlendirir
//
// Tutar her zaman veritabanındaki siparişten alınır; misafirin gönderdiği tutar kullanılmaz.
import postgres from 'npm:postgres@3.4.5';
import { encodeBase64 } from 'jsr:@std/encoding@1/base64';

const sql = postgres(Deno.env.get('SUPABASE_DB_URL')!, { prepare: false, max: 3, idle_timeout: 20 });
const SUPABASE_URL = Deno.env.get('SUPABASE_URL')!;
const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });
const text = (t: string, status = 200) => new Response(t, { status, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const enc = new TextEncoder();
const IYZICO = { live: 'https://api.iyzipay.com', test: 'https://sandbox-api.iyzipay.com' };

export async function hmacSha256(key: string, msg: string, out: 'base64' | 'hex') {
  const k = await crypto.subtle.importKey('raw', enc.encode(key), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const sig = new Uint8Array(await crypto.subtle.sign('HMAC', k, enc.encode(msg)));
  return out === 'hex' ? Array.from(sig, (b) => b.toString(16).padStart(2, '0')).join('') : encodeBase64(sig);
}
function safeEqual(a: string, b: string) {
  if (a.length !== b.length) return false;
  let r = 0;
  for (let i = 0; i < a.length; i++) r |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return r === 0;
}
const cents = (v: unknown) => Math.round(Number(v) * 100);
const fmt = (c: number) => (c / 100).toFixed(2);
// iyzico SDK'sıyla aynı biçim: 12.5, 12.0
export const iyziPrice = (c: number) => { const v = String(c / 100); return v.includes('.') ? v : v + '.0'; };

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  if (req.method !== 'POST') return json({ error: 'desteklenmiyor' }, 405);
  const u = new URL(req.url);
  try {
    if (u.searchParams.get('p') === 'iyzico') return await iyzicoReturn(req, u);
    const ct = req.headers.get('content-type') ?? '';
    if (ct.includes('application/x-www-form-urlencoded') || ct.includes('multipart/form-data')) {
      const f = await req.formData();
      if (f.get('merchant_oid')) return await paytrNotify(f);
      return text('bad request', 400);
    }
    const body = await req.json().catch(() => null);
    if (body?.action === 'start') return await start(req, body);
    return json({ error: 'bilinmeyen istek' }, 400);
  } catch (e) {
    console.error(e);
    return json({ error: 'sunucu hatası' }, 500);
  }
});

// ------------------------------------------------------------------ ödeme başlat
// deno-lint-ignore no-explicit-any
async function start(req: Request, body: any) {
  const [cfg] = await sql`select *, private.pay_ready() ready from private.pay_config where id = 1`;
  if (!cfg?.ready) return json({ error: 'Online ödeme şu an kapalı.' }, 400);

  const orderId = String(body.order_id ?? '');
  if (!UUID.test(orderId)) return json({ error: 'Geçersiz sipariş' }, 400);
  const [o] = await sql`
    select id, src, items, total, paid, billed from public.orders
    where id = ${orderId} and created_at > now() - interval '1 day'`;
  if (!o) return json({ error: 'Sipariş bulunamadı' }, 404);
  if (o.paid) return json({ error: 'Bu sipariş zaten ödendi.' }, 409);
  if (o.billed) return json({ error: 'Bu sipariş oda hesabına yazıldı; ödemesi çıkışta alınır.' }, 409);
  const [{ n }] = await sql`select count(*)::int n from public.payment_intents where order_id = ${o.id}`;
  if (n >= 10) return json({ error: 'Çok fazla ödeme denemesi. Lütfen personele haber verin.' }, 429);

  const [st] = await sql`select hotel, address, phone, base, currency from public.settings where id = 1`;
  // PayTR ve iyzico'nun kabul ettiği para birimleri (işletmenin ana para birimi)
  const CUR = String(st?.currency || 'TRY');
  const PAYTR_CUR: Record<string, string> = { TRY: 'TL', USD: 'USD', EUR: 'EUR', GBP: 'GBP', RUB: 'RUB' };
  if (!PAYTR_CUR[CUR]) return json({ error: `${CUR} ile online ödeme desteklenmiyor` }, 400);
  const ret = String(body.return_url ?? '');
  let retUrl: URL;
  try { retUrl = new URL(ret); } catch { return json({ error: 'Geçersiz dönüş adresi' }, 400); }
  const local = retUrl.protocol === 'http:' && retUrl.hostname === 'localhost';
  if ((retUrl.protocol !== 'https:' && !local) || ret.length > 400) return json({ error: 'Geçersiz dönüş adresi' }, 400);
  if (st?.base && !ret.startsWith(String(st.base).split('#')[0])) return json({ error: 'Dönüş adresi işletmenin adresiyle uyuşmuyor' }, 400);

  // deno-lint-ignore no-explicit-any
  const items = (o.items as any[]).map((i, k) => ({ id: String(i.id ?? k), name: String(i.name ?? 'Ürün'), price: cents(i.price), q: Math.max(1, Number(i.q) || 1) }));
  const totalC = items.reduce((t, i) => t + i.price * i.q, 0);
  if (!(totalC > 0) || totalC !== cents(o.total)) return json({ error: 'Sipariş tutarı doğrulanamadı' }, 400);

  let label = '';
  if (String(o.src).startsWith('oda-')) label = 'Oda ' + String(o.src).slice(4);
  else { const [s] = await sql`select label from public.seating where code = ${o.src}`; label = s?.label ?? 'Masa'; }

  const oid = 'AVLU' + crypto.randomUUID().replace(/-/g, '').slice(0, 28);
  const [it] = await sql`
    insert into public.payment_intents (oid, order_id, provider, amount, test_mode, return_url)
    values (${oid}, ${o.id}, ${cfg.provider}, ${fmt(totalC)}, ${cfg.test_mode}, ${ret}) returning id`;
  const ip = (req.headers.get('x-forwarded-for') ?? '').split(',')[0].trim() || '127.0.0.1';
  const mail = /^[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]{1,180}\.[A-Za-z]{2,}$/.test(String(body.email ?? '')) ? String(body.email) : `misafir@${retUrl.hostname}`;
  const lang = body.lang === 'en' ? 'en' : 'tr';
  const address = String(st?.address || st?.hotel || 'Türkiye').slice(0, 300);

  const fail = async (reason: string) => {
    await sql`update public.payment_intents set status = 'basarisiz', fail_reason = ${reason.slice(0, 300)}, finished_at = now() where id = ${it.id}`;
    return json({ error: 'Ödeme sayfası açılamadı: ' + reason }, 502);
  };

  if (cfg.provider === 'paytr') {
    const basket = encodeBase64(enc.encode(JSON.stringify(items.map((i) => [i.name.slice(0, 100), fmt(i.price), i.q]))));
    const amount = String(totalC);
    const test = cfg.test_mode ? '1' : '0', noInst = '1', maxInst = '0', cur = PAYTR_CUR[CUR];
    const hashStr = cfg.paytr_merchant_id + ip + oid + mail + amount + basket + noInst + maxInst + cur + test;
    const token = await hmacSha256(cfg.paytr_key, hashStr + cfg.paytr_salt, 'base64');
    const form = new URLSearchParams({
      merchant_id: cfg.paytr_merchant_id, user_ip: ip, merchant_oid: oid, email: mail, payment_amount: amount,
      paytr_token: token, user_basket: basket, debug_on: test, no_installment: noInst, max_installment: maxInst,
      user_name: ('Misafir ' + label).slice(0, 60), user_address: address,
      user_phone: (String(st?.phone ?? '').replace(/[^\d+]/g, '') || '05000000000').slice(0, 20),
      merchant_ok_url: ret, merchant_fail_url: ret, timeout_limit: '30', currency: cur, test_mode: test, lang,
    });
    const r = await fetch('https://www.paytr.com/odeme/api/get-token', { method: 'POST', body: form, signal: AbortSignal.timeout(20000) });
    const j = await r.json().catch(() => null);
    if (j?.status !== 'success' || !j.token) return await fail(String(j?.reason ?? `PayTR yanıtı alınamadı (HTTP ${r.status})`));
    await sql`update public.payment_intents set provider_token = ${j.token} where id = ${it.id}`;
    return json({ url: 'https://www.paytr.com/odeme/guvenli/' + j.token });
  }

  // iyzico Checkout Form
  const base = cfg.test_mode ? IYZICO.test : IYZICO.live;
  const contact = ('Misafir ' + label).slice(0, 100);
  const reqBody = {
    locale: lang, conversationId: it.id, price: iyziPrice(totalC), paidPrice: iyziPrice(totalC), currency: CUR,
    basketId: o.id, paymentGroup: 'PRODUCT', enabledInstallments: [1],
    callbackUrl: `${SUPABASE_URL}/functions/v1/odeme?p=iyzico&i=${it.id}`,
    buyer: {
      id: 'misafir-' + o.src, name: 'Misafir', surname: label.slice(0, 50) || 'Avlu', identityNumber: '11111111111',
      email: mail, gsmNumber: '+905000000000', registrationAddress: address, ip, city: 'Türkiye', country: 'Turkey',
    },
    billingAddress: { contactName: contact, city: 'Türkiye', country: 'Turkey', address },
    basketItems: items.map((i) => ({ id: i.id.slice(0, 50), name: i.name.slice(0, 100), category1: 'Yiyecek ve içecek', itemType: 'VIRTUAL', price: iyziPrice(i.price * i.q) })),
  };
  const r = await iyzicoPost(cfg, base, '/payment/iyzipos/checkoutform/initialize/auth/ecom', reqBody);
  if (r?.status !== 'success' || !r.paymentPageUrl) return await fail(String(r?.errorMessage ?? 'iyzico yanıtı alınamadı'));
  await sql`update public.payment_intents set provider_token = ${String(r.token ?? '')} where id = ${it.id}`;
  return json({ url: r.paymentPageUrl });
}

// iyzico IYZWSv2: imza = hex(HMAC-SHA256(secret, randomKey + path + body)); başlık base64("apiKey:..&randomKey:..&signature:..")
// deno-lint-ignore no-explicit-any
export async function iyzicoAuth(apiKey: string, secret: string, path: string, payload: string, rnd: string) {
  const signature = await hmacSha256(secret, rnd + path + payload, 'hex');
  return 'IYZWSv2 ' + encodeBase64(enc.encode(`apiKey:${apiKey}&randomKey:${rnd}&signature:${signature}`));
}
// deno-lint-ignore no-explicit-any
async function iyzicoPost(cfg: any, base: string, path: string, bodyObj: unknown) {
  const payload = JSON.stringify(bodyObj);
  const rnd = Date.now().toString() + crypto.randomUUID().replace(/-/g, '').slice(0, 8);
  const r = await fetch(base + path, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: await iyzicoAuth(cfg.iyzico_api_key, cfg.iyzico_secret, path, payload, rnd), 'x-iyzi-rnd': rnd },
    body: payload, signal: AbortSignal.timeout(20000),
  });
  return await r.json().catch(() => ({ status: 'failure', errorMessage: `HTTP ${r.status}` }));
}

// ------------------------------------------------------------------ sonuç işleme (bir kez)
// deno-lint-ignore no-explicit-any
async function finish(it: any, ok: boolean, ref: string, reason: string) {
  await sql.begin(async (t) => {
    const [upd] = await t`
      update public.payment_intents
      set status = ${ok ? 'basarili' : 'basarisiz'}, provider_ref = ${ref.slice(0, 120)}, fail_reason = ${reason.slice(0, 300)}, finished_at = now()
      where id = ${it.id} and status = 'bekliyor' returning id`;
    if (upd && ok) {
      await t`update public.orders set paid = true, paid_at = now(), paid_ref = ${(it.provider + ':' + ref).slice(0, 140)} where id = ${it.order_id}`;
    }
  });
}

// ------------------------------------------------------------------ PayTR bildirimi
async function paytrNotify(f: FormData) {
  const oid = String(f.get('merchant_oid') ?? ''), status = String(f.get('status') ?? '');
  const total = String(f.get('total_amount') ?? ''), hash = String(f.get('hash') ?? '');
  const [cfg] = await sql`select paytr_key, paytr_salt from private.pay_config where id = 1`;
  if (!cfg?.paytr_key) return text('PAYTR notification failed: not configured', 400);
  const expect = await hmacSha256(cfg.paytr_key, oid + cfg.paytr_salt + status + total, 'base64');
  if (!safeEqual(expect, hash)) return text('PAYTR notification failed: bad hash', 400);
  const [it] = await sql`select * from public.payment_intents where oid = ${oid} and provider = 'paytr'`;
  if (!it || it.status !== 'bekliyor') return text('OK'); // bilinmeyen ya da daha önce işlenmiş bildirim
  const ok = status === 'success' && Number(total) >= cents(it.amount);
  const reason = ok ? '' : String(f.get('failed_reason_msg') ?? f.get('failed_reason_code') ?? (status === 'success' ? 'tutar uyuşmuyor' : 'başarısız'));
  await finish(it, ok, oid, reason);
  return text('OK');
}

// ------------------------------------------------------------------ iyzico dönüşü
async function iyzicoReturn(req: Request, u: URL) {
  const id = u.searchParams.get('i') ?? '';
  if (!UUID.test(id)) return text('Geçersiz istek', 400);
  let token = '';
  const ct = req.headers.get('content-type') ?? '';
  if (ct.includes('form')) token = String((await req.formData()).get('token') ?? '');
  else token = String((await req.json().catch(() => ({})))?.token ?? '');
  const [it] = await sql`select * from public.payment_intents where id = ${id} and provider = 'iyzico'`;
  if (!it) return text('Ödeme bulunamadı', 404);
  if (it.status === 'bekliyor' && token && safeEqual(token, it.provider_token)) {
    const [cfg] = await sql`select iyzico_api_key, iyzico_secret from private.pay_config where id = 1`;
    const r = await iyzicoPost(cfg, it.test_mode ? IYZICO.test : IYZICO.live, '/payment/iyzipos/checkoutform/auth/ecom/detail', { locale: 'tr', conversationId: it.id, token });
    const ok = r?.status === 'success' && r.paymentStatus === 'SUCCESS' && r.conversationId === it.id
      && r.basketId === it.order_id && cents(r.paidPrice) >= cents(it.amount);
    await finish(it, ok, String(r?.paymentId ?? ''), ok ? '' : String(r?.errorMessage ?? r?.paymentStatus ?? 'ödeme tamamlanmadı'));
  }
  return new Response(null, { status: 303, headers: { Location: it.return_url } });
}
