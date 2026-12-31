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

async function sendPush(userId: string, title: string, body: string) {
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
          data: { link: "markets" },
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
};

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

  const [alerts, history, prefsRows, profiles] = await Promise.all([
    rest("price_alerts?triggered_at=is.null&select=id,user_id,symbol,target_price,direction"),
    rest(`notifications?type=eq.price_alert&created_at=gte.${since.toISOString()}` +
      "&select=user_id,title_ar,created_at&order=created_at.desc&limit=5000"),
    rest("user_preferences?select=user_id,prefs"),
    rest("profiles?select=id,account_status"),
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

  const autoBatch = dryRun || tzParts(now).mi === 0;
  const autoUsers = new Set<string>();
  if (!night && autoBatch) {
    const active = new Set((profiles || [])
      .filter((p: any) => !p.account_status || p.account_status === "active")
      .map((p: any) => p.id));
    for (const row of prefsRows || []) {
      if (active.has(row.user_id) && row.prefs?.notification_prefs?.prices === true) {
        autoUsers.add(row.user_id);
      }
    }
  }

  const hasUserAlerts = (alerts || []).length > 0;
  if (!hasUserAlerts && !autoUsers.size) {
    return Response.json({ ok: true, checked: 0, triggered: 0, auto_users: 0, night, dry_run: dryRun });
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
    const moves: { symbol: string; price: number; change: number; ratio: number }[] = [];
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
      moves.push({ symbol: m.symbol, price, change, ratio: Math.abs(change) / threshold });
    }
    moves.sort((x, y) => rank(x.symbol) - rank(y.symbol) || y.ratio - x.ratio);
    for (const userId of autoUsers) {
      if (eligible(userId)) continue;
      const st = state.get(userId);
      const move = moves.find((mv) =>
        now.getTime() - (st?.symbolAt.get(mv.symbol) || 0) >= SYMBOL_COOLDOWN_MS);
      if (!move) continue;
      autoCandidates++;
      const dir = move.change >= 0 ? "ارتفع" : "انخفض";
      candidates.push({
        userId, kind: "auto", symbol: move.symbol,
        score: (IMPORTANT.length - rank(move.symbol)) * 10 + Math.min(move.ratio, 9),
        title: `${move.symbol} ${dir} ${Math.abs(move.change).toFixed(1)}% خلال ساعة`,
        body: `السعر الحالي: ${move.price} USDT`,
        price: move.price,
      });
    }
  }

  // One per user per run: the most important candidate wins, the rest wait.
  const byUser = new Map<string, Candidate>();
  for (const c of candidates) {
    const cur = byUser.get(c.userId);
    if (!cur || c.score > cur.score) byUser.set(c.userId, c);
  }
  const chosen = [...byUser.values()];
  const discarded = candidates.filter((c) => byUser.get(c.userId) !== c);

  if (dryRun) {
    return Response.json({
      ok: true, dry_run: true, night, checked: (alerts || []).length,
      auto_users: autoUsers.size, auto_candidates: autoCandidates,
      deferred, discarded: discarded.length,
      would_send: chosen.map((c) => ({ kind: c.kind, symbol: c.symbol, title: c.title })),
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
  let triggered = 0;
  for (const c of chosen) {
    if (c.alertId) {
      await rest(`price_alerts?id=eq.${c.alertId}`, {
        method: "PATCH",
        body: JSON.stringify({ triggered_at: new Date().toISOString(), triggered_price: c.price }),
      });
    }
    await rest("notifications", {
      method: "POST",
      body: JSON.stringify({
        user_id: c.userId, type: "price_alert", title_ar: c.title, body_ar: c.body, link: "markets",
      }),
    });
    try { await sendPush(c.userId, c.title, c.body); } catch { /* in-app copy already saved */ }
    triggered++;
  }
  return Response.json({
    ok: true, checked: (alerts || []).length, triggered,
    auto_users: autoUsers.size, deferred, discarded: discarded.length, night,
  });
});
