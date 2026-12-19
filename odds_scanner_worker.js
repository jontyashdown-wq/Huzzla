/**
 * Huzzla's Circle — Live Odds & Arb Scanner Worker (Starter)
 * -----------------------------------------------------------
 * Polls The Odds API (region=au) to detect:
 *   1) Cross-book best prices vs consensus market average
 *   2) Opposing bookmaker pairs where 1/oddsA + 1/oddsB < 1 (arb/hedge window)
 *
 * Run locally or on a cron host (Render / Fly.io / Supabase Edge Function):
 *   export ODDS_API_KEY="your_the_odds_api_key"
 *   export SUPABASE_URL="https://xxxx.supabase.co"
 *   export SUPABASE_SERVICE_ROLE_KEY="your_service_role_key"
 *   node odds_scanner_worker.js
 */

const ODDS_API_KEY = process.env.ODDS_API_KEY;
const SUPABASE_URL = process.env.SUPABASE_URL;
const SUPABASE_KEY = process.env.SUPABASE_SERVICE_ROLE_KEY;

const SPORTS = [
  'aussierules_afl',
  'rugbyleague_nrl',
  'basketball_nba',
  'soccer_epl'
];

if (!ODDS_API_KEY || !SUPABASE_URL || !SUPABASE_KEY) {
  console.error('Missing ODDS_API_KEY, SUPABASE_URL, or SUPABASE_SERVICE_ROLE_KEY.');
  process.exit(1);
}

async function fetchSportOdds(sportKey) {
  const url = `https://api.the-odds-api.com/v4/sports/${sportKey}/odds/?regions=au&markets=h2h&oddsFormat=decimal&apiKey=${ODDS_API_KEY}`;
  const res = await fetch(url);
  if (!res.ok) throw new Error(`Odds API error ${res.status} for ${sportKey}`);
  return res.json();
}

function findBestH2HArbs(events) {
  const alerts = [];
  for (const ev of events) {
    if (!ev.bookmakers?.length) continue;
    let bestA = { price: 0, book: '', name: ev.home_team };
    let bestB = { price: 0, book: '', name: ev.away_team };

    for (const bm of ev.bookmakers) {
      const h2h = bm.markets?.find(m => m.key === 'h2h');
      if (!h2h) continue;
      for (const out of h2h.outcomes || []) {
        if (out.name === ev.home_team && out.price > bestA.price) {
          bestA = { price: out.price, book: bm.title, name: out.name };
        }
        if (out.name === ev.away_team && out.price > bestB.price) {
          bestB = { price: out.price, book: bm.title, name: out.name };
        }
      }
    }

    if (bestA.price > 1 && bestB.price > 1) {
      const implied = (1 / bestA.price) + (1 / bestB.price);
      if (implied < 1.0) {
        const arbPct = Number(((1 - implied) * 100).toFixed(2));
        alerts.push({
          signal_type: 'Live Arb / Hedge',
          sport: ev.sport_title || 'Sports',
          event_name: `${ev.home_team} vs ${ev.away_team}`,
          headline: `Cross-Book H2H Arb (${arbPct}%)`,
          book_a: bestA.book,
          side_a: `${bestA.name} H2H`,
          odds_a: bestA.price,
          book_b: bestB.book,
          side_b: `${bestB.name} H2H`,
          odds_b: bestB.price,
          arb_pct: arbPct,
          urgency: arbPct >= 3 ? 'CRITICAL' : 'HIGH',
          reason: `${bestA.book} (${bestA.price}) vs ${bestB.book} (${bestB.price}) implies ${(implied * 100).toFixed(1)}% combined probability.`,
          active: true
        });
      }
    }
  }
  return alerts;
}

async function insertAlerts(alerts) {
  if (!alerts.length) return;
  const res = await fetch(`${SUPABASE_URL}/rest/v1/radar_errors`, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      apikey: SUPABASE_KEY,
      Authorization: `Bearer ${SUPABASE_KEY}`,
      Prefer: 'return=minimal'
    },
    body: JSON.stringify(alerts)
  });
  if (!res.ok) throw new Error(`Supabase insert failed: ${res.status} ${await res.text()}`);
}

async function runScan() {
  let total = 0;
  for (const sport of SPORTS) {
    try {
      const events = await fetchSportOdds(sport);
      const arbs = findBestH2HArbs(events);
      await insertAlerts(arbs);
      total += arbs.length;
      console.log(`[${new Date().toISOString()}] ${sport}: ${events.length} events, ${arbs.length} arbs found`);
    } catch (err) {
      console.error(`Scan failed for ${sport}:`, err.message);
    }
  }
  console.log(`Scan complete. Total arb/hedge alerts inserted: ${total}`);
}

runScan();
