// Sends the external push for one deposit notification (or sweeps unsent
// ones when called with {} by the per-minute cron). Each notification is
// claimed once in the database, so the external push is exactly-once and
// the bell row already exists. Called by a DB trigger via pg_net with the
// publishable key; it only ever sends the stored title/body to the owning
// user, so knowing a notification UUID cannot spam anyone.
const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const secretKeys = Deno.env.get("SUPABASE_SECRET_KEYS");
const SERVICE_KEY = secretKeys
  ? JSON.parse(secretKeys)["default"]
  : Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const headers = {
  apikey: SERVICE_KEY,
  Authorization: `Bearer ${SERVICE_KEY}`,
  "Content-Type": "application/json",
};

const TITLES: Record<string, Record<string, string>> = {
  deposit_approved: {
    ar: "تم اعتماد الإيداع", en: "Deposit approved", es: "Depósito aprobado",
    fr: "Dépôt approuvé", de: "Einzahlung genehmigt", tr: "Para yatırma onaylandı",
    ru: "Депозит одобрен", pt: "Depósito aprovado", zh: "充值已批准",
    hi: "जमा स्वीकृत", ur: "ڈپازٹ منظور ہو گیا",
  },
  deposit_rejected: {
    ar: "تم رفض الإيداع", en: "Deposit rejected", es: "Depósito rechazado",
    fr: "Dépôt refusé", de: "Einzahlung abgelehnt", tr: "Para yatırma reddedildi",
    ru: "Депозит отклонён", pt: "Depósito recusado", zh: "充值被拒绝",
    hi: "जमा अस्वीकृत", ur: "ڈپازٹ مسترد ہو گیا",
  },
  deposit_new: { ar: "طلب إيداع جديد" },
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

async function deliver(n: Record<string, string>): Promise<string> {
  // Claim once: a concurrent or repeated call gets no row and sends nothing.
  const stale = new Date(Date.now() - 2 * 60 * 1000).toISOString();
  const claimed = await rest(
    `notifications?id=eq.${n.id}&push_sent_at=is.null&or=(push_claimed_at.is.null,push_claimed_at.lt.${stale})`,
    {
      method: "PATCH",
      headers: { Prefer: "return=representation" },
      body: JSON.stringify({ push_claimed_at: new Date().toISOString() }),
    });
  if (!claimed?.length) return "already_claimed_or_sent";

  let result = "no_tokens";
  const attempts = Number(n.push_attempts || 0) + 1;
  try {
    const raw = Deno.env.get("FCM_SERVICE_ACCOUNT_JSON");
    if (!raw) {
      result = "fcm_secret_missing";
    } else {
      // New-deposit alerts go to the admin app when it has a registered
      // device; until then they reach the owner's phone through his
      // platform account (the alert recipient). Never both.
      let tokens = n.type === "deposit_new"
        ? await rest(`admin_push_tokens?status=eq.active&select=push_token,language`)
        : null;
      if (!tokens?.length) {
        tokens = await rest(
          `push_tokens?user_id=eq.${n.user_id}&status=eq.active&select=push_token,language`);
      }
      if (tokens?.length) {
        const sa = JSON.parse(raw);
        const access = await fcmAccessToken(sa);
        let sent = 0;
        for (const row of tokens) {
          const lang = String(row.language || "ar");
          const title = TITLES[n.type]?.[lang] || n.title_ar;
          const r = await fetch(
            `https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`,
            {
              method: "POST",
              headers: { Authorization: `Bearer ${access}`, "Content-Type": "application/json" },
              body: JSON.stringify({ message: {
                token: row.push_token,
                notification: { title: title.slice(0, 30), body: String(n.body_ar || "").slice(0, 35) },
                data: { link: n.link || "wallet" },
              } }),
            });
          if (r.ok) sent++;
        }
        result = `fcm_accepted:${sent}/${tokens.length}`;
      }
    }
  } catch (e) {
    result = `error:${String(e).slice(0, 120)}`;
  }
  // A failed send is NOT marked sent: the per-minute sweep retries it
  // (claim goes stale after 2 minutes), up to 10 attempts. Only a
  // delivered / no-token outcome closes the notification.
  const failed = result.startsWith("error:") || result === "fcm_secret_missing";
  await rest(`notifications?id=eq.${n.id}`, {
    method: "PATCH",
    body: JSON.stringify({
      push_attempts: attempts,
      push_result: result,
      push_sent_at: failed && attempts < 10 ? null : new Date().toISOString(),
    }),
  });
  return result;
}

Deno.serve(async (req) => {
  let body: Record<string, string> = {};
  try { body = await req.json(); } catch { /* sweep */ }
  const types = "deposit_new,deposit_approved,deposit_rejected";
  const rows = body.notification_id
    ? await rest(`notifications?id=eq.${body.notification_id}&type=in.(${types})` +
        `&select=id,user_id,type,title_ar,body_ar,link,push_attempts`)
    : await rest(`notifications?type=in.(${types})&push_sent_at=is.null` +
        `&select=id,user_id,type,title_ar,body_ar,link,push_attempts&order=created_at.asc&limit=20`);
  const results: string[] = [];
  for (const n of rows || []) results.push(await deliver(n));
  return Response.json({ ok: true, checked: (rows || []).length, results });
});
