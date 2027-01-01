// Checks user price alerts and automatic important market moves, writes
// the in-app notification, and sends the
// external push when FCM_SERVICE_ACCOUNT_JSON is set as an Edge Function
// secret by the owner. Schedule this function every minute in the Supabase
// Dashboard (Edge Functions > check-price-alerts > Schedule / Cron).
// SUPABASE_URL and the secret key are provided by Supabase itself;
// the secret key must never be put in the repo or the browser.

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const secretKeys = Deno.env.get("SUPABASE_SECRET_KEYS");
const SERVICE_KEY = secretKeys
  ? JSON.parse(secretKeys)["default"]
  : Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const headers = {
  apikey: SERVICE_KEY,
  "Content-Type": "application/json",
};

async function rest(path: string, init: RequestInit = {}) {
  const r = await fetch(`${SUPABASE_URL}/rest/v1/${path}`, {
    ...init,
    headers: { ...headers, ...(init.headers || {}) },
  });
  if (!r.ok) throw new Error(`REST ${path}: ${r.status} ${await r.text()}`);
  const text = await r.text();
  return text ? JSON.parse(text) : null;
}

function b64url(data: Uint8Array | string): string {
  const bytes = typeof data === "string" ? new TextEncoder().encode(data) : data;
  let bin = "";
  bytes.forEach((b) => (bin += String.fromCharCode(b)));
  return btoa(bin).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function fcmAccessToken(sa: Record<string, string>): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  const unsigned = `${b64url(JSON.stringify({ alg: "RS256", typ: "JWT" }))}.${b64url(JSON.stringify({
    iss: sa.client_email,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: "https://oauth2.googleapis.com/token",
    iat: now,
    exp: now + 3600,
  }))}`;
  const pem = sa.private_key.replace(/-----BEGIN PRIVATE KEY-----|-----END PRIVATE KEY-----|\s/g, "");
  const der = Uint8Array.from(atob(pem), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey(
    "pkcs8", der, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
  const sig = new Uint8Array(await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(unsigned)));
  const r = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion: `${unsigned}.${b64url(sig)}`,
    }),
  });
  const data = await r.json();
  if (!data.access_token) throw new Error("FCM token exchange failed");
  return data.access_token;
}

async function sendPush(userId: string, title: string, body: string, symbol = "") {
  const raw = Deno.env.get("FCM_SERVICE_ACCOUNT_JSON");
  if (!raw) return { sent: 0, skipped: "FCM secret not set" };
  const sa = JSON.parse(raw);
  const tokens = await rest(
    `push_tokens?user_id=eq.${userId}&status=eq.active&select=push_token`);
  if (!tokens?.length) return { sent: 0, skipped: "no tokens" };
  const access = await fcmAccessToken(sa);
  let sent = 0;
  for (const row of tokens) {
    const r = await fetch(
      `https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`,
      {
        method: "POST",
        headers: { Authorization: `Bearer ${access}`, "Content-Type": "application/json" },
        body: JSON.stringify({ message: {
          token: row.push_token,
          notification: { title: title.slice(0, 30), body: body.slice(0, 35) },
          data: { link: symbol ? `markets:${symbol}` : "markets", type: "price_alert", title, body },
          android: { priority: "HIGH", ttl: "3600s", notification: { channel_id: "madar_notifications", icon: "ic_stat_madar", notification_priority: "PRIORITY_MAX", visibility: "PUBLIC", default_sound: true, default_vibrate_timings: true } },
        } }),
      });
    if (r.ok) sent++;
  }
  return { sent };
}

// ---- Owner rules (2026-12-31): important price notifications only ----
// * Hard cap: 8 price notifications per user per day (Asia/Damascus day),
//   counting user-set and automatic ones together. 5-8 is the target band;
//   nothing forces a minimum when no important move happens.
// * One batch, one notification: if two or more price notifications would
//   fire together for the same user, only the most important is shown and
//   the rest are deleted, never deferred to a later hour. Automatic moves
//   are therefore evaluated in hourly batches (top of the hour); user-set
//   alerts are checked every minute and, when several hit in the same
//   minute, the losers are closed without a notification.
// * Sharp-move exception (owner, 2026-12-31): the big linked coins
//   (BTC, gold GOLD(XAU)/PAXG, ETH, SOL) are "sharp" at an hourly move of
//   at least 3% -- three times their normal 1% threshold. When two or
//   more of them are sharp in the same batch, up to three notifications
//   may go out, spaced one minute apart (now, +1 min, +2 min) through
//   price_notification_queue. A queued one is NEVER sent with its old
//   price: at send time the price and hourly percentage are recomputed
//   from live market data, and if the sharp move no longer holds
//   (|hourly move| < 3% or direction flipped) it is deleted unsent.
//   Non-sharp extras are still deleted as above.
// * Priority: a user-set alert always beats an automatic one; among
//   automatic moves the important coins come first (BTC, gold, ETH, SOL,
//   then the other popular coins), then the largest move wins.
//   Only one price notification per user is sent per run.
// * Automatic moves (only for users who turned "price notifications" on):
//   top-10 coins at |move| >= 1% over the last hour, the rest at >= 3%,
//   4-hour cooldown per coin per user, and none at night (23:00-07:00
//   Asia/Damascus). User-set alerts are exempt from the night rule.
// * The hourly move comes from the markets function's real hourly candles
//   (sparkline_24h): latest point vs the previous hourly close.
const DAILY_CAP = 8;
const BIG4 = new Set(["BTC", "PAXG", "ETH", "SOL"]);
const SHARP_PCT = 3; // sharp = >=3% in an hour for a big coin (3x normal)
const SHARP_MAX = 3; // at most three sharp notifications per batch
const SHARP_GAP_MS = 60 * 1000; // one minute between them
const SYMBOL_COOLDOWN_MS = 4 * 60 * 60 * 1000;
// Importance order (owner, 2026-12-31): Bitcoin, gold, Ethereum, Solana
// and the other popular coins first; the rest by move size.
const IMPORTANT = ["BTC", "PAXG", "ETH", "SOL", "BNB", "XRP", "DOGE", "ADA", "TRX", "LINK"];
const TOP10 = new Set(IMPORTANT);
const rank = (symbol: string) => {
  const i = IMPORTANT.indexOf(symbol);
  return i === -1 ? IMPORTANT.length : i;
};
const TZ = "Asia/Damascus";

function tzParts(d: Date) {
  const p = new Intl.DateTimeFormat("en-CA", {
    timeZone: TZ, year: "numeric", month: "2-digit", day: "2-digit",
    hour: "2-digit", minute: "2-digit", second: "2-digit", hourCycle: "h23",
  }).formatToParts(d);
  const get = (t: string) => Number(p.find((x) => x.type === t)?.value || 0);
  return { y: get("year"), mo: get("month"), d: get("day"), h: get("hour"), mi: get("minute"), s: get("second") };
}
function tzOffsetMs(d: Date): number {
  const p = tzParts(d);
  return Date.UTC(p.y, p.mo - 1, p.d, p.h, p.mi, p.s) - Math.floor(d.getTime() / 1000) * 1000;
}
function dayStartUtc(now: Date): Date {
  const p = tzParts(now);
  const guess = Date.UTC(p.y, p.mo - 1, p.d);
  return new Date(guess - tzOffsetMs(new Date(guess)));
}

type Candidate = {
  userId: string; kind: "user" | "auto"; symbol: string; score: number;
  title: string; body: string; alertId?: string; price: number;
  sharp?: boolean; change?: number; delayMs?: number;
};

// Live hourly move for one market row, same scale guard as the batch scan.
function hourlyMove(m: any): { price: number; change: number } | null {
  const pts: number[] = Array.isArray(m?.sparkline_24h) ? m.sparkline_24h : [];
  if (pts.length < 2) return null;
  const prev = Number(pts[pts.length - 2]);
  const last = Number(pts[pts.length - 1]);
  const price = Number(m.price);
  if (!(prev > 0) || !(price > 0) || !(last > 0)) return null;
  const scale = price / last;
  if (scale < 0.5 || scale > 2) return null;
  return { price, change: (price - prev) / prev * 100 };
}

Deno.serve(async (req) => {
  let dryRun = new URL(req.url).searchParams.get("dry") === "1";
  try {
    const payload = await req.clone().json().catch(() => ({}));
    if (payload?.dry_run === true) dryRun = true;
  } catch { /* cron sends {} */ }

  const now = new Date();
  const hour = tzParts(now).h;
  const night = hour >= 23 || hour < 7;
  const since = new Date(Math.min(dayStartUtc(now).getTime(), now.getTime() - SYMBOL_COOLDOWN_MS));

  const [alerts, history, prefsRows, profiles, queue] = await Promise.all([
    rest("price_alerts?triggered_at=is.null&select=id,user_id,symbol,target_price,direction"),
    rest(`notifications?type=eq.price_alert&created_at=gte.${since.toISOString()}` +
      "&select=user_id,title_ar,created_at&order=created_at.desc&limit=5000"),
    rest("user_preferences?select=user_id,prefs"),
    rest("profiles?select=id,account_status"),
    rest("price_notification_queue?select=id,user_id,symbol,direction,send_after" +
      "&order=send_after.asc&limit=500"),
  ]);

  // Per-user state from today's / recent price notifications.
  const dayStart = dayStartUtc(now).getTime();
  const state = new Map<string, { today: number; lastAt: number; symbolAt: Map<string, number> }>();
  for (const n of history || []) {
    let st = state.get(n.user_id);
    if (!st) { st = { today: 0, lastAt: 0, symbolAt: new Map() }; state.set(n.user_id, st); }
    const at = Date.parse(n.created_at);
    if (at >= dayStart) st.today++;
    if (at > st.lastAt) st.lastAt = at;
    const sym = String(n.title_ar || "").split(/\s+/)[0];
    if (sym && at > (st.symbolAt.get(sym) || 0)) st.symbolAt.set(sym, at);
  }
  const eligible = (userId: string) => {
    const st = state.get(userId);
    if (st && st.today >= DAILY_CAP) return "daily_cap";
    return null;
  };

  // Due queued sharp notifications: refresh price/percentage at send
  // time; delete unsent if the sharp move no longer holds. At most one
  // queued notification per user per run, so spacing survives delays.
  const dueQueue = (queue || []).filter(
    (q: any) => Date.parse(q.send_after) <= now.getTime());
  const queuedUsers = new Set<string>();
  let queueSent = 0, queueDropped = 0;
  const queuePlan: any[] = [];
  if (dueQueue.length) {
    const mr0 = await fetch(`${SUPABASE_URL}/functions/v1/markets`, {
      method: "POST", headers, body: "{}",
    });
    const bySymbol = new Map<string, any>(
      ((await mr0.json()).markets || []).map((m: any) => [m.symbol, m]));
    for (const q of dueQueue) {
      if (queuedUsers.has(q.user_id)) continue; // next minute, spacing kept
      const mv = hourlyMove(bySymbol.get(q.symbol));
      const stillSharp = mv && Math.abs(mv.change) >= SHARP_PCT &&
        Math.sign(mv.change) === q.direction;
      const st = state.get(q.user_id);
      if (!stillSharp || (st && st.today >= DAILY_CAP)) {
        queuePlan.push({ id: q.id, symbol: q.symbol, action: "drop" });
        if (!dryRun) {
          await rest(`price_notification_queue?id=eq.${q.id}`, { method: "DELETE" });
          queueDropped++;
        }
        continue;
      }
      queuedUsers.add(q.user_id);
      const dir = mv.change >= 0 ? "ارتفع" : "انخفض";
      const title = `${q.symbol} ${dir} ${Math.abs(mv.change).toFixed(1)}% خلال ساعة`;
      const body = `السعر الحالي: ${mv.price} USDT`;
      queuePlan.push({ id: q.id, symbol: q.symbol, action: "send", title });
      if (!dryRun) {
        await rest(`price_notification_queue?id=eq.${q.id}`, { method: "DELETE" });
        await rest("notifications", {
          method: "POST",
          body: JSON.stringify({
            user_id: q.user_id, type: "price_alert",
            title_ar: title, body_ar: body, link: `markets:${q.symbol}`,
          }),
        });
        try { await sendPush(q.user_id, title, body, q.symbol); } catch { /* in-app copy saved */ }
        queueSent++;
        let s2 = state.get(q.user_id);
        if (!s2) { s2 = { today: 0, lastAt: 0, symbolAt: new Map() }; state.set(q.user_id, s2); }
        s2.today++; s2.symbolAt.set(q.symbol, now.getTime());
      }
    }
  }

  const autoBatch = dryRun || tzParts(now).mi === 0;
  const autoUsers = new Set<string>();
  if (!night && autoBatch) {
    const active = new Set((profiles || [])
      .filter((p: any) => !p.account_status || p.account_status === "active")
      .map((p: any) => p.id));
    // Price notifications are on by default: only an explicit false
    // (the user switched them off) excludes an account. A missing
    // preference row or key means it was never changed, so it is on.
    const prefsByUser = new Map(
      (prefsRows || []).map((r: any) => [r.user_id, r.prefs]));
    for (const id of active) {
      if (prefsByUser.get(id)?.notification_prefs?.prices !== false) {
        autoUsers.add(id);
      }
    }
  }

  const hasUserAlerts = (alerts || []).length > 0;
  if (!hasUserAlerts && !autoUsers.size) {
    return Response.json({ ok: true, checked: 0, triggered: 0, auto_users: 0, night, dry_run: dryRun, queue_sent: queueSent, queue_dropped: queueDropped, queue_plan: dryRun ? queuePlan : undefined });
  }

  const mr = await fetch(`${SUPABASE_URL}/functions/v1/markets`, {
    method: "POST", headers, body: "{}",
  });
  const marketData = await mr.json();
  const markets: any[] = marketData.markets || [];
  const prices: Record<string, number> = {};
  for (const m of markets) prices[m.symbol] = Number(m.price);

  const candidates: Candidate[] = [];
  let deferred = 0;

  // User-set alerts: highest priority, allowed at night.
  for (const a of alerts || []) {
    const price = prices[a.symbol];
    if (!(price > 0)) continue;
    const target = Number(a.target_price);
    const hit = a.direction === "below" ? price <= target : price >= target;
    if (!hit) continue;
    if (eligible(a.user_id)) { deferred++; continue; }
    const overshoot = a.direction === "below" ? target / price - 1 : price / target - 1;
    candidates.push({
      userId: a.user_id, kind: "user", symbol: a.symbol, score: 10000 + overshoot,
      title: `${a.symbol} وصل إلى ${target} USDT`,
      body: `السعر الحالي: ${price} USDT`,
      alertId: a.id, price,
    });
  }

  // Automatic important moves for opted-in users.
  let autoCandidates = 0;
  if (autoUsers.size) {
    const moves: { symbol: string; price: number; change: number; ratio: number; sharp: boolean }[] = [];
    for (const m of markets) {
      const pts: number[] = Array.isArray(m.sparkline_24h) ? m.sparkline_24h : [];
      if (pts.length < 2) continue;
      const prev = Number(pts[pts.length - 2]);
      const last = Number(pts[pts.length - 1]);
      const price = Number(m.price);
      if (!(prev > 0) || !(price > 0) || !(last > 0)) continue;
      const scale = price / last;
      if (scale < 0.5 || scale > 2) continue;
      const change = (price - prev) / prev * 100;
      const threshold = TOP10.has(m.symbol) ? 1 : 3;
      if (Math.abs(change) < threshold) continue;
      moves.push({ symbol: m.symbol, price, change, ratio: Math.abs(change) / threshold,
        sharp: BIG4.has(m.symbol) && Math.abs(change) >= SHARP_PCT });
    }
    moves.sort((x, y) => rank(x.symbol) - rank(y.symbol) || y.ratio - x.ratio);
    for (const userId of autoUsers) {
      if (eligible(userId)) continue;
      const st = state.get(userId);
      const fresh = moves.filter((mv) =>
        now.getTime() - (st?.symbolAt.get(mv.symbol) || 0) >= SYMBOL_COOLDOWN_MS &&
        !(queue || []).some((q: any) => q.user_id === userId && q.symbol === mv.symbol));
      const sharpMoves = fresh.filter((mv) => mv.sharp);
      // Two or more sharp big coins together: up to three may go out,
      // spaced a minute apart. Otherwise only the single best move.
      const picked = sharpMoves.length >= 2
        ? sharpMoves.slice(0, SHARP_MAX)
        : fresh.slice(0, 1);
      for (const move of picked) {
        autoCandidates++;
        const dir = move.change >= 0 ? "ارتفع" : "انخفض";
        candidates.push({
          userId, kind: "auto", symbol: move.symbol,
          score: (IMPORTANT.length - rank(move.symbol)) * 10 + Math.min(move.ratio, 9),
          title: `${move.symbol} ${dir} ${Math.abs(move.change).toFixed(1)}% خلال ساعة`,
          body: `السعر الحالي: ${move.price} USDT`,
          price: move.price, sharp: move.sharp, change: move.change,
        });
      }
    }
  }

  // One per user per batch, except a sharp big-coin cluster: up to three,
  // spaced one minute apart. Non-sharp extras are deleted, never deferred.
  // A user who just received a queued sharp notification gets nothing
  // else this minute, so spacing is never broken.
  const grouped = new Map<string, Candidate[]>();
  for (const c of candidates) {
    if (queuedUsers.has(c.userId)) continue;
    const list = grouped.get(c.userId) || [];
    list.push(c); grouped.set(c.userId, list);
  }
  const chosen: Candidate[] = [];
  for (const [userId, list] of grouped) {
    list.sort((a, b) => b.score - a.score);
    const sharpCluster = list.filter((c) => c.sharp).length >= 2;
    const room = DAILY_CAP - (state.get(userId)?.today || 0);
    let taken = 0;
    for (const c of list) {
      if (taken >= room) break;
      if (taken === 0 || (sharpCluster && c.sharp && taken < SHARP_MAX)) {
        c.delayMs = taken * SHARP_GAP_MS;
        chosen.push(c); taken++;
      }
    }
  }
  const discarded = candidates.filter((c) => !chosen.includes(c));

  if (dryRun) {
    return Response.json({
      ok: true, dry_run: true, night, checked: (alerts || []).length,
      auto_users: autoUsers.size, auto_candidates: autoCandidates,
      deferred, discarded: discarded.length,
      queue_plan: queuePlan,
      would_send: chosen.map((c) => ({ kind: c.kind, symbol: c.symbol, title: c.title, sharp: !!c.sharp, delay_seconds: (c.delayMs || 0) / 1000 })),
    });
  }

  // Same-batch losers are deleted: user-set ones are closed silently,
  // automatic ones simply never become a notification.
  for (const c of discarded) {
    if (c.alertId) {
      await rest(`price_alerts?id=eq.${c.alertId}`, {
        method: "PATCH",
        body: JSON.stringify({ triggered_at: new Date().toISOString(), triggered_price: c.price }),
      });
    }
  }
  let triggered = 0, queued = 0;
  for (const c of chosen) {
    if ((c.delayMs || 0) > 0) {
      // Sharp extra: queue it; price/percentage are refreshed at send
      // time and it is dropped if the sharp move no longer holds.
      await rest("price_notification_queue", {
        method: "POST",
        body: JSON.stringify({
          user_id: c.userId, symbol: c.symbol,
          direction: Math.sign(c.change || 0) || 1,
          send_after: new Date(now.getTime() + (c.delayMs || 0)).toISOString(),
        }),
      });
      queued++;
      continue;
    }
    if (c.alertId) {
      await rest(`price_alerts?id=eq.${c.alertId}`, {
        method: "PATCH",
        body: JSON.stringify({ triggered_at: new Date().toISOString(), triggered_price: c.price }),
      });
    }
    await rest("notifications", {
      method: "POST",
      body: JSON.stringify({
        user_id: c.userId, type: "price_alert", title_ar: c.title, body_ar: c.body, link: `markets:${c.symbol}`,
      }),
    });
    try { await sendPush(c.userId, c.title, c.body, c.symbol); } catch { /* in-app copy already saved */ }
    triggered++;
  }
  return Response.json({
    ok: true, checked: (alerts || []).length, triggered, queued,
    queue_sent: queueSent, queue_dropped: queueDropped,
    auto_users: autoUsers.size, deferred, discarded: discarded.length, night,
  });
});
