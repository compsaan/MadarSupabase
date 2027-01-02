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
    ar: "إيداع ناجح", en: "Deposit successful", es: "Depósito exitoso",
    fr: "Dépôt réussi", de: "Einzahlung erfolgreich", tr: "Para yatırma başarılı",
    ru: "Пополнение успешно", pt: "Depósito bem-sucedido", zh: "充值成功",
    hi: "जमा सफल", ur: "ڈپازٹ کامیاب",
  },
  deposit_rejected: {
    ar: "فشل الإيداع", en: "Deposit failed", es: "Depósito fallido",
    fr: "Échec du dépôt", de: "Einzahlung fehlgeschlagen", tr: "Para yatırma başarısız",
    ru: "Пополнение не удалось", pt: "Falha no depósito", zh: "充值失败",
    hi: "जमा विफल", ur: "ڈپازٹ ناکام",
  },
  withdrawal_approved: {
    ar: "سحب ناجح", en: "Withdrawal successful", es: "Retiro exitoso",
    fr: "Retrait réussi", de: "Auszahlung erfolgreich", tr: "Para çekme başarılı",
    ru: "Вывод успешно выполнен", pt: "Saque bem-sucedido", zh: "提现成功",
    hi: "निकासी सफल", ur: "رقم نکلوانا کامیاب",
  },
  withdrawal_rejected: {
    ar: "فشل السحب", en: "Withdrawal failed", es: "Retiro fallido",
    fr: "Échec du retrait", de: "Auszahlung fehlgeschlagen", tr: "Para çekme başarısız",
    ru: "Вывод не удался", pt: "Falha no saque", zh: "提现失败",
    hi: "निकासी विफल", ur: "رقم نکلوانا ناکام",
  },
  transfer_approved: {
    ar: "تحويل ناجح", en: "Transfer successful", es: "Transferencia exitosa",
    fr: "Transfert réussi", de: "Überweisung erfolgreich", tr: "Transfer başarılı",
    ru: "Перевод успешно выполнен", pt: "Transferência bem-sucedida", zh: "转账成功",
    hi: "ट्रांसफ़र सफल", ur: "منتقلی کامیاب",
  },
  transfer_rejected: {
    ar: "فشل التحويل", en: "Transfer failed", es: "Transferencia fallida",
    fr: "Échec du transfert", de: "Überweisung fehlgeschlagen", tr: "Transfer başarısız",
    ru: "Перевод не удался", pt: "Falha na transferência", zh: "转账失败",
    hi: "ट्रांसफ़र विफल", ur: "منتقلی ناکام",
  },
  transfer_rejected_in: {
    ar: "فشل التحويل", en: "Transfer failed", es: "Transferencia fallida",
    fr: "Échec du transfert", de: "Überweisung fehlgeschlagen",
    tr: "Transfer başarısız", ru: "Перевод не удался",
    pt: "Falha na transferência", zh: "转账失败",
    hi: "ट्रांसफ़र विफل", ur: "منتقلی ناکام",
  },
  transfer_pending_in: {
    ar: "تحويل قيد المعالجة", en: "Transfer being processed",
    es: "Transferencia en proceso", fr: "Transfert en cours",
    de: "Überweisung in Bearbeitung", tr: "Transfer işleniyor",
    ru: "Перевод обрабатывается", pt: "Transferência em processamento",
    zh: "转账处理中", hi: "ट्रांसफ़र प्रक्रिया में है",
    ur: "منتقلی زیرِ کارروائی ہے",
  },
  reward_gift_approved: {
    ar: "هدية ناجحة", en: "Gift successful", es: "Regalo exitoso",
    fr: "Cadeau réussi", de: "Geschenk erfolgreich", tr: "Hediye başarılı",
    ru: "Подарок успешен", pt: "Presente bem-sucedido", zh: "礼物成功",
    hi: "उपहार सफल", ur: "تحفہ کامیاب",
  },
  reward_gift_rejected: {
    ar: "فشل الهدية", en: "Gift failed", es: "Regalo fallido",
    fr: "Cadeau échoué", de: "Geschenk fehlgeschlagen", tr: "Hediye başarısız",
    ru: "Подарок не удался", pt: "Presente falhou", zh: "礼物失败",
    hi: "उपहार विफल", ur: "تحفہ ناکام",
  },
  referral_reward: {
    ar: "مكافأة إحالة", en: "Referral reward",
    es: "Recompensa de referido", fr: "Récompense de parrainage",
    de: "Empfehlungsprämie", tr: "Davet ödülü",
    ru: "Реферальная награда", pt: "Recompensa de indicação",
    zh: "推荐奖励", hi: "रेफ़रल पुरस्कार", ur: "ریفرل انعام",
  },
  kyc_approved: {
    ar: "تم التحقق من الهوية", en: "Identity verified",
    es: "Identidad verificada", fr: "Identité vérifiée",
    de: "Identität verifiziert", tr: "Kimlik doğrulandı",
    ru: "Личность подтверждена", pt: "Identidade verificada",
    zh: "身份已验证", hi: "पहचान सत्यापित", ur: "شناخت تصدیق شدہ",
  },
  kyc_rejected: {
    ar: "لم يُقبل التحقق", en: "Verification not accepted",
    es: "Verificación no aceptada", fr: "Vérification non acceptée",
    de: "Verifizierung nicht akzeptiert", tr: "Doğrulama kabul edilmedi",
    ru: "Подтверждение не принято", pt: "Verificação não aceita",
    zh: "验证未通过", hi: "सत्यापन स्वीकार नहीं हुआ", ur: "تصدیق قبول نہیں ہوئی",
  },
  security_new_device: {
    ar: "تنبيه أمني", en: "Security alert", es: "Alerta de seguridad",
    fr: "Alerte de sécurité", de: "Sicherheitswarnung",
    tr: "Güvenlik uyarısı", ru: "Предупреждение безопасности",
    pt: "Alerta de segurança", zh: "安全提醒",
    hi: "सुरक्षा चेतावनी", ur: "سیکیورٹی الرٹ",
  },
  kyc_new: { ar: "طلب تحقق هوية جديد" },
  reward_gift_new: { ar: "طلب هدية جديد" },
  deposit_new: { ar: "طلب إيداع جديد" },
  withdrawal_new: { ar: "طلب سحب جديد" },
  transfer_new: { ar: "طلب تحويل جديد" },
};

// Short external bodies for KYC results. The bell row stores a structured
// body ("kyc:<doc_type>" or "kyc:<doc_type>|<rejection reason>"), so the
// push text is localized here instead of leaking that structure.
const KYC_BODIES: Record<string, Record<string, string>> = {
  kyc_approved: {
    ar: "حسابك موثّق الآن", en: "Your account is now verified",
    es: "Tu cuenta está verificada", fr: "Votre compte est vérifié",
    de: "Dein Konto ist verifiziert", tr: "Hesabın doğrulandı",
    ru: "Ваш аккаунт подтверждён", pt: "Sua conta está verificada",
    zh: "您的账户已验证", hi: "आपका खाता सत्यापित है",
    ur: "آپ کا اکاؤنٹ تصدیق شدہ ہے",
  },
  // Owner-approved (2027-01-01): the external rejection push shows
  // only "Tap for details" under the title; the rejection reason
  // itself stays inside the platform (bell + KYC screen).
  kyc_rejected: {
    ar: "انقر لمعرفة التفاصيل",
    en: "Tap for details",
    es: "Toca para ver detalles", fr: "Touchez pour les détails",
    de: "Tippen für Details",
    tr: "Ayrıntılar için dokun",
    ru: "Нажмите, чтобы узнать подробности",
    pt: "Toque para detalhes", zh: "点按查看详情",
    hi: "विवरण के लिए टैप करें",
    ur: "تفصیلات کے لیے تھپتھپائیں",
  },
};
function kycPushBody(type: string, lang: string, raw: string): string {
  return KYC_BODIES[type]?.[lang] || KYC_BODIES[type]?.ar || raw;
}

// Owner-approved security-alert body. Tapping it opens the change
// password screen; inside the bell, "Tap to change your password" is
// shown in blue. The bell row stores "security:<device model>" so the
// model can be shown inside the platform without changing this exact
// external text.
const SECURITY_BODIES: Record<string, string> = {
  ar: "تم تسجيل الدخول من جهاز جديد",
  en: "Signed in from a new device",
  es: "Se ha iniciado sesión desde un dispositivo nuevo",
  fr: "Vous vous êtes connecté depuis un nouvel appareil",
  de: "Anmeldung von einem neuen Gerät",
  tr: "Yeni bir cihazdan giriş yapıldı",
  ru: "Выполнен вход с нового устройства",
  pt: "Sessão iniciada num novo dispositivo",
  zh: "已从新设备登录",
  hi: "नए डिवाइस से साइन-इन किया गया",
  ur: "نئے ڈیوائس سے سائن ان کیا گیا",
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

async function sendToTokens(
  n: Record<string, string>, validateOnly: boolean,
): Promise<string> {
  const raw = Deno.env.get("FCM_SERVICE_ACCOUNT_JSON");
  if (!raw) return "fcm_secret_missing";
  // Routing (owner's rules): a NEW money request alerts the admin
  // app ONLY. The transfer recipient is alerted externally when the
  // request is created (transfer_pending_in) and again on the
  // decision; the sender/requester is alerted on the decision.
  const isAdminAlert = ["deposit_new", "withdrawal_new", "transfer_new", "reward_gift_new", "kyc_new"].includes(n.type);
  const tokens = isAdminAlert
    ? await rest(`admin_push_tokens?status=eq.active&select=push_token,language,updated_at&order=updated_at.desc`)
    : await rest(
        `push_tokens?user_id=eq.${n.user_id}&status=eq.active&select=push_token,language,updated_at,device_id&order=updated_at.desc`);
  // A new-device security alert goes to the primary / previously
  // known devices only. The new device that just signed in is
  // excluded by its stable device id; older tokens without a device
  // binding still receive it.
  const targetTokens = n.type === "security_new_device" && n.exclude_device_id
    ? (tokens || []).filter((row: Record<string, string>) =>
        !row.device_id || row.device_id !== n.exclude_device_id)
    : tokens;
  if (!targetTokens?.length) return isAdminAlert ? "no_admin_tokens" : "no_tokens";
  const sa = JSON.parse(raw);
  const access = await fcmAccessToken(sa);
  const generation = Number(n.push_generation || 0);
  let sent = 0;
  const errors: Record<string, number> = {};
  const seen = new Set<string>();
  for (const row of targetTokens) {
    if (!row.push_token || seen.has(row.push_token)) continue;
    seen.add(row.push_token);
    const lang = String(row.language || "ar");
    const title = (TITLES[n.type]?.[lang] || n.title_ar)
      .slice(0, n.type === "admin_message" ? 60 : 30);
    const body = (n.type === "security_new_device"
      ? (SECURITY_BODIES[lang] || SECURITY_BODIES.ar)
      : n.type === "kyc_approved" || n.type === "kyc_rejected"
      ? kycPushBody(n.type, lang, String(n.body_ar || ""))
      : String(n.body_ar || ""))
      .slice(0, n.type === "admin_message" ? 120 : n.type === "security_new_device" ? 60 : 35);
    const r = await fetch(
      `https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`,
      {
        method: "POST",
        headers: { Authorization: `Bearer ${access}`, "Content-Type": "application/json" },
        body: JSON.stringify({
          validate_only: validateOnly,
          message: {
            token: row.push_token,
            notification: { title, body },
            data: {
              // Tap destination: exact history tab for money, admin
              // requests for admin alerts, bell for admin messages.
              link: isAdminAlert ? "admin-requests"
                : n.type.startsWith("deposit") ? "history:deposit"
                : n.type.startsWith("withdrawal") ? "history:withdraw"
                : n.type.startsWith("transfer") ? "history:transfer"
                : n.type === "security_new_device" ? "change-password"
                : n.type.startsWith("kyc_") ? "kyc"
                : n.type === "admin_message" ? "notifications"
                : (n.link || "wallet"),
              // Per-event id: the same bell row pushes twice over its
              // life (pending, then result) and the app dedupes
              // externally by this id, so each event needs its own.
              notification_id: `${n.id}:${generation}`,
              type: n.type, title, body,
            },
            android: {
              // Money results must display immediately: highest FCM
              // transport priority plus max notification priority so
              // the device shows it heads-up instead of queueing it
              // behind battery/network batching.
              priority: "HIGH",
              ttl: "3600s",
              notification: {
                channel_id: isAdminAlert
                  ? "madar_admin_notifications" : "madar_notifications",
                icon: "ic_stat_madar",
                notification_priority: "PRIORITY_MAX",
                visibility: "PUBLIC",
                default_sound: true,
                default_vibrate_timings: true,
              },
            },
          },
        }),
      });
    if (r.ok) { sent++; continue; }
    // Record WHY each token failed (never the token itself) and
    // retire dead tokens so they stop masking the live device in
    // the accepted/total count.
    let code = `HTTP_${r.status}`;
    try {
      const err = (await r.json())?.error;
      code = err?.details?.find((d: Record<string, string>) => d.errorCode)
        ?.errorCode || err?.status || code;
    } catch { /* keep HTTP code */ }
    errors[code] = (errors[code] || 0) + 1;
    if (["UNREGISTERED", "SENDER_ID_MISMATCH"].includes(code)) {
      const table = isAdminAlert ? "admin_push_tokens" : "push_tokens";
      await rest(`${table}?push_token=eq.${encodeURIComponent(row.push_token)}`, {
        method: "PATCH",
        body: JSON.stringify({ status: "inactive", updated_at: new Date().toISOString() }),
      }).catch(() => {});
    }
  }
  const errText = Object.entries(errors)
    .map(([c, k]) => `${c}:${k}`).join(",");
  return `fcm_accepted:${sent}/${seen.size}` + (errText ? `;errors:${errText}` : "");
}

async function deliver(n: Record<string, string>): Promise<string> {
  // Claim once per push_generation: a concurrent or repeated call
  // for the same event gets no row and sends nothing, while the
  // next event on the same bell row (decision after pending) has a
  // higher generation and claims independently.
  const generation = Number(n.push_generation || 0);
  const stale = new Date(Date.now() - 2 * 60 * 1000).toISOString();
  const claimed = await rest(
    `notifications?id=eq.${n.id}&push_generation=eq.${generation}&push_sent_at=is.null&or=(push_claimed_at.is.null,push_claimed_at.lt.${stale})`,
    {
      method: "PATCH",
      headers: { Prefer: "return=representation" },
      body: JSON.stringify({ push_claimed_at: new Date().toISOString() }),
    });
  if (!claimed?.length) return "already_claimed_or_sent";

  let result: string;
  const attempts = Number(n.push_attempts || 0) + 1;
  try {
    result = await sendToTokens(n, false);
  } catch (e) {
    result = `error:${String(e).slice(0, 120)}`;
  }
  // A failed send is NOT marked sent: the per-minute sweep retries
  // it (claim goes stale after 2 minutes), up to 10 attempts. That
  // includes zero accepted (every token failed) and no token yet
  // (the device may register when the app is next opened). Only a
  // send FCM accepted for at least one token closes the event.
  // Finalising is generation-scoped so a slow pending-event send
  // can never overwrite the decision event that replaced it.
  const accepted = Number(result.match(/^fcm_accepted:(\d+)\//)?.[1] || 0);
  const failed = accepted === 0;
  await rest(`notifications?id=eq.${n.id}&push_generation=eq.${generation}`, {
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
  const types = "deposit_new,deposit_approved,deposit_rejected,withdrawal_new,withdrawal_approved,withdrawal_rejected,transfer_new,transfer_pending_in,transfer_approved,transfer_rejected,transfer_rejected_in,admin_message,reward_gift_new,reward_gift_approved,reward_gift_rejected,referral_reward,kyc_new,kyc_approved,kyc_rejected,security_new_device";
  const rows = body.notification_id
    ? await rest(`notifications?id=eq.${body.notification_id}&type=in.(${types})` +
        `&select=id,user_id,type,title_ar,body_ar,link,push_attempts,push_generation,exclude_device_id`)
    : await rest(`notifications?type=in.(${types})&push_sent_at=is.null` +
        `&select=id,user_id,type,title_ar,body_ar,link,push_attempts,push_generation,exclude_device_id&order=created_at.asc&limit=20`);
  const results: string[] = [];
  for (const n of rows || []) {
    results.push(body.validate_only
      ? await sendToTokens(n, true).catch((e) => `error:${String(e).slice(0, 120)}`)
      : await deliver(n));
  }
  return Response.json({ ok: true, checked: (rows || []).length, results });
});
