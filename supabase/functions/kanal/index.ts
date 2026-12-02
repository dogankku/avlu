// Avlu · kanal senkronu (Booking.com, Airbnb ve diğer iCal takvimleri)
//
// GET  /functions/v1/kanal?oda=101&t=<oda anahtarı>   → odanın doluluğu, .ics olarak (kanallara verilen link)
// POST /functions/v1/kanal  {"action":"sync"}           → kanal linklerini okuyup rezervasyonlara işler
//      yetki: personel oturumu (yönetici/resepsiyon) ya da zamanlanmış görevin x-cron-secret başlığı
import postgres from 'npm:postgres@3.4.5';

const sql = postgres(Deno.env.get('SUPABASE_DB_URL')!, { prepare: false, max: 3, idle_timeout: 20 });
const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
};
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });

const LABEL: Record<string, string> = { booking: 'Booking.com', airbnb: 'Airbnb', diger: 'Kanal' };
const MAX_EVENTS = 800;

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  try {
    if (req.method === 'GET') return await exportIcs(new URL(req.url));
    if (req.method === 'POST') {
      if (!(await authorize(req))) return json({ error: 'yetkisiz' }, 401);
      const body = await req.json().catch(() => ({}));
      const results = await syncAll(typeof body.channel_id === 'string' ? body.channel_id : null);
      return json({ ok: true, results });
    }
    return json({ error: 'desteklenmiyor' }, 405);
  } catch (e) {
    console.error(e);
    return json({ error: 'sunucu hatası' }, 500);
  }
});

// ------------------------------------------------------------------ dışa aktarma
async function exportIcs(u: URL) {
  const oda = u.searchParams.get('oda') ?? '';
  const t = u.searchParams.get('t') ?? '';
  if (!/^[A-Za-z0-9-]{1,10}$/.test(oda) || !/^[0-9a-f]{24}$/.test(t)) return new Response('Bulunamadı', { status: 404, headers: CORS });
  const [room] = await sql`select no from public.rooms where no = ${oda} and ical_token = ${t}`;
  if (!room) return new Response('Bulunamadı', { status: 404, headers: CORS });
  const rows = await sql`
    select id, to_char(check_in, 'YYYYMMDD') s, to_char(check_out, 'YYYYMMDD') e
    from public.reservations
    where room = ${oda} and status in ('talep', 'bekliyor', 'iceride') and check_out >= current_date - 30
    order by check_in`;
  const stamp = new Date().toISOString().replace(/[-:]/g, '').replace(/\.\d+Z$/, 'Z');
  const out = ['BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//Avlu//Pansiyon//TR', 'CALSCALE:GREGORIAN', 'METHOD:PUBLISH', `X-WR-CALNAME:Avlu Oda ${oda}`];
  for (const r of rows) {
    out.push('BEGIN:VEVENT', `UID:${r.id}@avlu`, `DTSTAMP:${stamp}`, `DTSTART;VALUE=DATE:${r.s}`, `DTEND;VALUE=DATE:${r.e}`, 'SUMMARY:Dolu (Avlu)', 'END:VEVENT');
  }
  out.push('END:VCALENDAR');
  return new Response(out.join('\r\n') + '\r\n', {
    headers: { ...CORS, 'Content-Type': 'text/calendar; charset=utf-8', 'Cache-Control': 'no-store' },
  });
}

// ------------------------------------------------------------------ yetki
async function authorize(req: Request): Promise<boolean> {
  const cron = req.headers.get('x-cron-secret');
  if (cron) {
    const [ok] = await sql`select 1 from private.secrets where name = 'kanal_cron' and value = ${cron}`;
    return !!ok;
  }
  const auth = req.headers.get('authorization');
  if (!auth?.startsWith('Bearer ')) return false;
  const apikey = Deno.env.get('SUPABASE_ANON_KEY') ?? req.headers.get('apikey') ?? '';
  const r = await fetch(`${Deno.env.get('SUPABASE_URL')}/auth/v1/user`, { headers: { Authorization: auth, apikey } });
  if (!r.ok) return false;
  const user = await r.json();
  if (!user?.id) return false;
  const [s] = await sql`select 1 from public.staff where user_id = ${user.id} and role in ('yonetici', 'resepsiyon')`;
  return !!s;
}

// ------------------------------------------------------------------ içe aktarma
type Ev = { uid: string; start: string; end: string; summary: string };

function ymd(v: string) {
  const m = v.match(/(\d{4})(\d{2})(\d{2})/);
  return m ? `${m[1]}-${m[2]}-${m[3]}` : '';
}
function addDay(d: string) {
  const x = new Date(d + 'T00:00:00Z');
  x.setUTCDate(x.getUTCDate() + 1);
  return x.toISOString().slice(0, 10);
}
function parseIcs(text: string): Ev[] {
  const lines = text.replace(/\r?\n[ \t]/g, '').split(/\r?\n/);
  const evs: Ev[] = [];
  let cur: Ev | null = null;
  for (const l of lines) {
    if (l === 'BEGIN:VEVENT') { cur = { uid: '', start: '', end: '', summary: '' }; continue; }
    if (l === 'END:VEVENT') { if (cur) evs.push(cur); cur = null; continue; }
    if (!cur) continue;
    const i = l.indexOf(':');
    if (i < 0) continue;
    const key = l.slice(0, i).split(';')[0].toUpperCase();
    const val = l.slice(i + 1).trim();
    if (key === 'UID') cur.uid = val.slice(0, 250);
    else if (key === 'DTSTART') cur.start = ymd(val);
    else if (key === 'DTEND') cur.end = ymd(val);
    else if (key === 'SUMMARY') cur.summary = val.replace(/\\([,;\\])/g, '$1').replace(/\\n/gi, ' ').slice(0, 200);
  }
  return evs;
}

async function syncAll(channelId: string | null) {
  const chans = channelId
    ? await sql`select * from public.channels where id = ${channelId}`
    : await sql`select * from public.channels where active order by created_at`;
  const results = [];
  for (const c of chans) results.push(await syncOne(c));
  return results;
}

async function overlapWith(room: string, ci: string, co: string) {
  const [o] = await sql`
    select guest, source, to_char(check_in, 'YYYY-MM-DD') ci, to_char(check_out, 'YYYY-MM-DD') co
    from public.reservations
    where room = ${room} and status in ('talep', 'bekliyor', 'iceride') and daterange(check_in, check_out) && daterange(${ci}::date, ${co}::date)
    limit 1`;
  return o ?? null;
}

// deno-lint-ignore no-explicit-any
async function syncOne(c: any) {
  const label = LABEL[c.kind] ?? 'Kanal';
  let text = '';
  try {
    const r = await fetch(c.url, { headers: { 'User-Agent': 'Avlu-iCal/1.0' }, signal: AbortSignal.timeout(20000), redirect: 'follow' });
    if (!r.ok) throw new Error(`HTTP ${r.status}`);
    text = await r.text();
    if (!text.includes('BEGIN:VCALENDAR')) throw new Error('Bu link bir iCal takvimi değil');
  } catch (e) {
    const msg = 'Hata: ' + (e instanceof Error ? e.message : String(e)).slice(0, 200);
    await sql`update public.channels set last_sync = now(), last_status = ${msg} where id = ${c.id}`;
    return { channel: c.id, room: c.room, error: msg };
  }

  const events = parseIcs(text).slice(0, MAX_EVENTS);
  const [{ today }] = await sql`select to_char(current_date, 'YYYY-MM-DD') today`;
  const s = { added: 0, updated: 0, removed: 0, echo: 0, skipped: 0, events: events.length };
  const conflicts: unknown[] = [];
  const seen = new Set<string>();

  for (const ev of events) {
    if (!ev.uid || !ev.start) { s.skipped++; continue; }
    // kendi gönderdiğimiz doluluk geri döndüyse ya da Airbnb'nin "müsait değil" kapatmasıysa alma
    if (ev.uid.endsWith('@avlu') || (c.kind === 'airbnb' && /not available/i.test(ev.summary))) { s.skipped++; continue; }
    const ci = ev.start;
    const co = ev.end && ev.end > ci ? ev.end : addDay(ci);
    seen.add(ev.uid);
    if (co < today) continue; // geçmiş

    const [ex] = await sql`
      select id, status, to_char(check_in, 'YYYY-MM-DD') ci, to_char(check_out, 'YYYY-MM-DD') co
      from public.reservations where channel_id = ${c.id} and ext_uid = ${ev.uid}`;
    if (ex) {
      if (ex.status === 'iceride' || ex.status === 'cikti' || ex.status === 'gelmedi') continue;
      if (ex.ci === ci && ex.co === co && ex.status === 'bekliyor') continue;
      try {
        await sql`update public.reservations set check_in = ${ci}, check_out = ${co}, status = 'bekliyor' where id = ${ex.id}`;
        s.updated++;
      } catch (e) {
        // deno-lint-ignore no-explicit-any
        if ((e as any).code === '23P01') conflicts.push({ uid: ev.uid, ci, co, with: await overlapWith(c.room, ci, co) });
        else throw e;
      }
      continue;
    }

    // yankı: aynı oda, aynı tarihler zaten başka kaynaktan var
    const [same] = await sql`
      select 1 from public.reservations
      where room = ${c.room} and check_in = ${ci} and check_out = ${co} and status in ('talep', 'bekliyor', 'iceride')`;
    if (same) { s.echo++; continue; }

    try {
      await sql`
        insert into public.reservations (guest, room, check_in, check_out, status, source, channel_id, ext_uid, note, pax)
        values (${label + ' rezervasyonu'}, ${c.room}, ${ci}, ${co}, 'bekliyor', ${c.kind}, ${c.id}, ${ev.uid},
                ${('Kanaldan otomatik geldi' + (ev.summary ? ' · ' + ev.summary : '')).slice(0, 250)}, 1)`;
      s.added++;
    } catch (e) {
      // deno-lint-ignore no-explicit-any
      if ((e as any).code === '23P01') conflicts.push({ uid: ev.uid, ci, co, with: await overlapWith(c.room, ci, co) });
      else throw e;
    }
  }

  // kanal takviminden kalkan (iptal edilen) gelecek rezervasyonlar
  const mine = await sql`
    select id, ext_uid from public.reservations
    where channel_id = ${c.id} and status = 'bekliyor' and check_in >= ${today}::date`;
  for (const m of mine) {
    if (seen.has(m.ext_uid)) continue;
    await sql`update public.reservations set status = 'iptal', note = left(trim(note || ' · Kanal takviminden kalktı'), 300) where id = ${m.id}`;
    s.removed++;
  }

  await sql`
    update public.channels
    set last_sync = now(), last_status = 'ok', last_summary = ${sql.json(s)}, last_conflicts = ${sql.json(conflicts)}
    where id = ${c.id}`;
  return { channel: c.id, room: c.room, ...s, conflicts: conflicts.length };
}
