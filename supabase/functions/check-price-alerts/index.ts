// Checks user price alerts, writes the in-app notification, and sends the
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

Deno.serve(async () => {
  const alerts = await rest(
    "price_alerts?triggered_at=is.null&select=id,user_id,symbol,target_price,direction");
  if (!alerts?.length) return Response.json({ ok: true, checked: 0, triggered: 0 });

  const mr = await fetch(`${SUPABASE_URL}/functions/v1/markets`, {
    method: "POST",
    headers,
    body: "{}",
  });
  const marketData = await mr.json();
  const prices: Record<string, number> = {};
  for (const m of marketData.markets || []) prices[m.symbol] = Number(m.price);

  let triggered = 0;
  for (const a of alerts) {
    const price = prices[a.symbol];
    if (!(price > 0)) continue;
    const hit = a.direction === "below"
      ? price <= Number(a.target_price)
      : price >= Number(a.target_price);
    if (!hit) continue;
    await rest(`price_alerts?id=eq.${a.id}`, {
      method: "PATCH",
      body: JSON.stringify({ triggered_at: new Date().toISOString(), triggered_price: price }),
    });
    const title = `${a.symbol} وصل إلى ${Number(a.target_price)} USDT`;
    const body = `السعر الحالي: ${price} USDT`;
    await rest("notifications", {
      method: "POST",
      body: JSON.stringify({
        user_id: a.user_id, type: "price_alert", title_ar: title, body_ar: body, link: "markets",
      }),
    });
    try { await sendPush(a.user_id, title, body); } catch { /* in-app copy already saved */ }
    triggered++;
  }
  return Response.json({ ok: true, checked: alerts.length, triggered });
});
