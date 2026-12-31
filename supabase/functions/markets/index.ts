// Madar markets: real prices only, same multi-source coverage as the
// Sheets version (Binance, Binance US, MEXC, KuCoin for ALT, Kraken for TON).
const COINS = [["BTC", "Bitcoin"], ["PAXG", "GOLD(XAU)"], ["ETH", "Ethereum"], ["BNB", "BNB"], ["SOL", "Solana"], ["XRP", "XRP"], ["DOGE", "Dogecoin"], ["ADA", "Cardano"], ["TRX", "TRON"], ["LINK", "Chainlink"], ["AVAX", "Avalanche"], ["DOT", "Polkadot"], ["MATIC", "Polygon"], ["LTC", "Litecoin"], ["BCH", "Bitcoin Cash"], ["NEAR", "NEAR Protocol"], ["UNI", "Uniswap"], ["ATOM", "Cosmos"], ["XLM", "Stellar"], ["ETC", "Ethereum Classic"], ["FIL", "Filecoin"], ["APT", "Aptos"], ["ARB", "Arbitrum"], ["OP", "Optimism"], ["INJ", "Injective"], ["SUI", "Sui"], ["PEPE", "Pepe"], ["SHIB", "Shiba Inu"], ["ICP", "Internet Computer"], ["HBAR", "Hedera"], ["VET", "VeChain"], ["TON", "Toncoin"], ["HYPE", "Hyperliquid"], ["TAO", "Bittensor"], ["WLD", "Worldcoin"], ["ENA", "Ethena"], ["ONDO", "Ondo"], ["AAVE", "Aave"], ["ALGO", "Algorand"], ["QNT", "Quant"], ["CRV", "Curve DAO"], ["RUNE", "THORChain"], ["SAND", "The Sandbox"], ["MANA", "Decentraland"], ["AXS", "Axie Infinity"], ["GALA", "Gala"], ["IMX", "Immutable"], ["LDO", "Lido DAO"], ["SNX", "Synthetix"], ["COMP", "Compound"], ["1INCH", "1inch"], ["ENJ", "Enjin Coin"], ["CHZ", "Chiliz"], ["FLOW", "Flow"], ["KAVA", "Kava"], ["ZIL", "Zilliqa"], ["BAT", "Basic Attention Token"], ["DASH", "Dash"], ["ZEC", "Zcash"], ["EOS", "EOS"], ["XTZ", "Tezos"], ["THETA", "Theta Network"], ["EGLD", "MultiversX"], ["NEO", "Neo"], ["IOTA", "IOTA"], ["CELO", "Celo"], ["ROSE", "Oasis Network"], ["KSM", "Kusama"], ["ANKR", "Ankr"], ["STORJ", "Storj"], ["MINA", "Mina"], ["DYDX", "dYdX"], ["APE", "ApeCoin"], ["LRC", "Loopring"], ["ENS", "Ethereum Name Service"], ["GRT", "The Graph"], ["RENDER", "Render"], ["FET", "Artificial Superintelligence Alliance"], ["AR", "Arweave"], ["STX", "Stacks"], ["SEI", "Sei"], ["TIA", "Celestia"], ["JUP", "Jupiter"], ["PYTH", "Pyth Network"], ["WIF", "dogwifhat"], ["BONK", "Bonk"], ["FLOKI", "FLOKI"], ["ORDI", "Ordinals"], ["BTT", "BitTorrent"], ["HOT", "Holo"], ["JST", "JUST"], ["SUN", "Sun"], ["XAI", "Xai"], ["KAIA", "Kaia"], ["STRK", "Starknet"], ["ZK", "ZKsync"], ["MANTA", "Manta Network"], ["IO", "io.net"], ["ALT", "AltLayer"], ["PIXEL", "Pixels"], ["DYM", "Dymension"]] as [string, string][];
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

type Ticker = { lastPrice: string; priceChangePercent: string; quoteVolume: string; highPrice: string; lowPrice: string; _source?: string };

async function fetchTickers(): Promise<Record<string, Ticker>> {
  const by: Record<string, Ticker> = {};
  const purge = () => { for (const k of Object.keys(by)) if (!(Number(by[k].lastPrice) > 0)) delete by[k]; };
  const symbols = encodeURIComponent(JSON.stringify(COINS.map(([s]) => s + "USDT")));
  try {
    const r = await fetch(`https://data-api.binance.vision/api/v3/ticker/24hr?symbols=${symbols}`);
    if (r.ok) for (const t of await r.json()) by[t.symbol] = t;
    purge();
  } catch { /* fall through to alternates */ }
  /* Alternates in parallel (was a sequential chain: US, then MEXC, then
     KuCoin, then Kraken — the main cold-call cost). Priority is kept by
     applying results in order and only filling still-missing coins. */
  const missing = COINS.filter(([s]) => !by[s + "USDT"]);
  if (missing.length) {
    const [us, mexc, kucoin, kraken] = await Promise.all([
      (async () => { try {
        const r = await fetch("https://api.binance.us/api/v3/ticker/24hr", { signal: AbortSignal.timeout(3000) });
        return r.ok ? await r.json() : null;
      } catch { return null; } })(),
      Promise.all(missing.map(async ([sym]) => { try {
        const r = await fetch(`https://api.mexc.com/api/v3/ticker/24hr?symbol=${sym}USDT`, { signal: AbortSignal.timeout(3000) });
        return r.ok ? await r.json() : null;
      } catch { return null; } })),
      (async () => { try {
        if (by["ALTUSDT"]) return null;
        const r = await fetch("https://api.kucoin.com/api/v1/market/stats?symbol=ALT-USDT", { signal: AbortSignal.timeout(3000) });
        return r.ok ? (await r.json())?.data : null;
      } catch { return null; } })(),
      (async () => { try {
        if (by["TONUSDT"]) return null;
        const r = await fetch("https://api.kraken.com/0/public/Ticker?pair=TONUSD", { signal: AbortSignal.timeout(3000) });
        return r.ok ? (await r.json())?.result?.TONUSD : null;
      } catch { return null; } })(),
    ]);
    if (Array.isArray(us)) for (const t of us) if (!by[t.symbol]) by[t.symbol] = t;
    purge();
    for (const t of mexc) {
      if (t?.symbol && !by[t.symbol]) by[t.symbol] = { symbol: t.symbol, lastPrice: t.lastPrice,
        priceChangePercent: String(Number(t.priceChangePercent) * 100),
        quoteVolume: t.quoteVolume, highPrice: t.highPrice, lowPrice: t.lowPrice, _source: "MEXC" } as Ticker;
    }
    purge();
    if (!by["ALTUSDT"] && kucoin) by["ALTUSDT"] = { lastPrice: kucoin.last, priceChangePercent: String(Number(kucoin.changeRate) * 100),
      quoteVolume: kucoin.volValue, highPrice: kucoin.high, lowPrice: kucoin.low, _source: "KuCoin" };
    if (!by["TONUSDT"] && kraken) {
      const price = Number(kraken.c[0]), open = Number(kraken.o);
      by["TONUSDT"] = { lastPrice: String(price),
        priceChangePercent: String(open ? (price - open) / open * 100 : 0),
        quoteVolume: String(Number(kraken.v[1]) * price), highPrice: String(kraken.h[1]),
        lowPrice: String(kraken.l[1]), _source: "Kraken" };
    }
  }
  purge();
  return by;
}

async function sparklines(symbols: string[]): Promise<Record<string, number[]>> {
  const out: Record<string, number[]> = {};
  /* all in parallel on the fast vision host; sequential batches of 25
     were the main reason a cold markets call took several seconds */
  await Promise.all(symbols.map(async (s) => {
      try {
        const r = await fetch(`https://data-api.binance.vision/api/v3/klines?symbol=${s}USDT&interval=1h&limit=24`,
          { signal: AbortSignal.timeout(2500) });
        if (!r.ok) return;
        const kl = await r.json();
        const pts = (Array.isArray(kl) ? kl : []).map((k: unknown[]) => Number(k[4])).filter((v: number) => v > 0);
        if (pts.length >= 2) out[s] = pts;
      } catch { /* hidden in the UI rather than faked */ }
  }));
  return out;
}

let cache: { at: number; body: unknown } | null = null;

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  let payload: Record<string, unknown> = {};
  try { payload = await req.json(); } catch { /* markets list */ }

  if (payload.action === "history") {
    const symbol = String(payload.symbol || "").toUpperCase();
    const interval = String(payload.interval || "15m");
    const limit = Math.min(1000, Math.max(2, Number(payload.limit || 500)));
    const endTime = Number(payload.end_time || 0);
    if (!COINS.some(([s]) => s === symbol) || !["1m","15m","30m","1h","2h","4h","1d","1w"].includes(interval)) {
      return json({ ok: false, error: "INVALID_ASSET", candles: [], points: [] });
    }
    const qs = `symbol=${symbol}USDT&interval=${interval}&limit=${limit}` + (endTime ? `&endTime=${endTime}` : "");
    for (const host of ["https://data-api.binance.vision/api/v3/klines?", "https://api.binance.us/api/v3/klines?", "https://api.mexc.com/api/v3/klines?"]) {
      try {
        const r = await fetch(host + qs);
        if (!r.ok) continue;
        const kl = await r.json();
        if (!Array.isArray(kl) || !kl.length) continue;
        const candles = kl.map((k: unknown[]) => ({ time: Math.floor(Number(k[0]) / 1000),
          open: Number(k[1]), high: Number(k[2]), low: Number(k[3]), close: Number(k[4]), volume: Number(k[5]) }))
          .filter((c) => c.time > 0 && [c.open, c.high, c.low, c.close].every((v) => v > 0));
        if (candles.length) return json({ ok: true, symbol, period: payload.period || "1D", interval,
          source: host.includes("mexc") ? "MEXC" : "Binance", end_time: endTime || null,
          has_more: candles.length >= limit, updated_at: new Date().toISOString(), is_stale: false,
          candles, points: candles.map((c) => c.close) });
      } catch { /* next host */ }
    }
    return json({ ok: false, error: "HISTORY_UNAVAILABLE", candles: [], points: [] });
  }

  if (cache && Date.now() - cache.at < 600_000) {
    /* stale-while-revalidate: answer instantly from cache, refresh behind */
    if (Date.now() - cache.at >= 60_000) {
      const refresh = (async () => { try { await buildMarkets(); } catch { /* keep cache */ } })();
      try { (globalThis as any).EdgeRuntime?.waitUntil(refresh); } catch { /* ignore */ }
    }
    return json(cache.body);
  }
  return json(await buildMarkets());
});

let building: Promise<unknown> | null = null;
function buildMarkets() {
  if (!building) building = buildMarketsInner().finally(() => { building = null; });
  return building;
}
async function buildMarketsInner() {
  const by = await fetchTickers();
  const updatedAt = new Date().toISOString();
  const markets = COINS.flatMap(([symbol, name]) => {
    const t = by[symbol + "USDT"];
    if (!t) return [];
    return [{ symbol, name, pair: symbol + "USDT", price: String(t.lastPrice),
      change_24h_percent: String(t.priceChangePercent), volume_24h: String(t.quoteVolume),
      high_24h: String(t.highPrice), low_24h: String(t.lowPrice),
      source: t._source || "Binance", source_updated_at: updatedAt, is_stale: false, sparkline_24h: [] as number[] }];
  });
  if (!markets.length) return { ok: false, error: "MARKETS_UNAVAILABLE", markets: [] };
  const body = { ok: true, source: "Binance", updated_at: updatedAt, is_stale: false, markets };
  /* Cold start: never hold prices hostage to 101 sparkline calls. Answer
     with real prices as soon as tickers land (sparklines get a short
     grace window), then fill the cached copy in the background. */
  const sparksPromise = sparklines(markets.map((m) => m.symbol)).then((sparks) => {
    for (const m of markets) m.sparkline_24h = sparks[m.symbol] || [];
    if (cache && cache.body === body) cache.at = Date.now();
    return sparks;
  }).catch(() => ({}));
  await Promise.race([sparksPromise, new Promise((r) => setTimeout(r, 700))]);
  cache = { at: Date.now(), body };
  try { (globalThis as any).EdgeRuntime?.waitUntil(sparksPromise); } catch { /* ignore */ }
  return body;
}
