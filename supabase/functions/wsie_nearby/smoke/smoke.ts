// Live smoke run for wsie_nearby: sends about 30 dish ladders to the deployed
// function and prints, per dish, which rung matched and how many places came
// back. Nothing else is printed: no names, no addresses, no ratings, so the
// output holds no Yelp content and is safe to paste into a PR.
//
// First it checks the gateway: one empty body to each function, with the key
// on `apikey` only, as the app sends it. A function answers that with its own
// `bad_request`; a 401 that is not the function's `attest_failed` is the
// gateway refusing the key, and the run stops there.
//
// Spends real Yelp calls (up to four per dish), so it refuses to run without
// SMOKE_LIVE=1. It works only while WSIE_ATTEST_MODE is `grace` or `off`,
// because it sends no App Attest assertion.
//
//   SMOKE_LIVE=1 WSIE_FUNCTIONS_URL=https://<ref>.supabase.co/functions/v1 \
//   WSIE_ANON_KEY=<anon or publishable key> \
//   deno run --allow-net --allow-env supabase/functions/wsie_nearby/smoke/smoke.ts \
//     [--lat 37.7880 --lng -122.4075] [--id pho --id tacos]
//
// The default location is Union Square, San Francisco: a public landmark,
// never your own position.

interface Ladder {
  id: string;
  terms: string[];
  qualifiers?: string[];
}

// The same shape the app builds from the catalogue: the dish's own name
// first, then broader names, then the cuisine.
const LADDERS: Ladder[] = [
  { id: 'pho', terms: ['pho', 'vietnamese noodle soup', 'vietnamese'] },
  { id: 'ramen', terms: ['ramen', 'japanese noodle soup', 'japanese'] },
  { id: 'tacos', terms: ['tacos', 'taqueria', 'mexican'] },
  { id: 'burrito', terms: ['burrito', 'taqueria', 'mexican'] },
  { id: 'pad-thai', terms: ['pad thai', 'thai noodles', 'thai'] },
  { id: 'green-curry', terms: ['green curry', 'thai curry', 'thai'] },
  { id: 'margherita-pizza', terms: ['margherita pizza', 'neapolitan pizza', 'pizza'] },
  { id: 'cheeseburger', terms: ['cheeseburger', 'burgers'] },
  { id: 'sushi', terms: ['sushi', 'japanese'] },
  { id: 'poke-bowl', terms: ['poke bowl', 'poke', 'hawaiian'] },
  { id: 'chicken-tikka-masala', terms: ['chicken tikka masala', 'indian curry', 'indian'] },
  { id: 'butter-chicken', terms: ['butter chicken', 'indian curry', 'indian'] },
  { id: 'bibimbap', terms: ['bibimbap', 'korean'] },
  { id: 'korean-fried-chicken', terms: ['korean fried chicken', 'fried chicken', 'korean'] },
  { id: 'dim-sum', terms: ['dim sum', 'cantonese', 'chinese'] },
  { id: 'xiao-long-bao', terms: ['xiao long bao', 'soup dumplings', 'dumplings', 'chinese'] },
  { id: 'mapo-tofu', terms: ['mapo tofu', 'sichuan', 'chinese'] },
  { id: 'falafel-wrap', terms: ['falafel', 'middle eastern', 'mediterranean'] },
  { id: 'chicken-shawarma', terms: ['chicken shawarma', 'shawarma', 'middle eastern'], qualifiers: ['halal'] },
  { id: 'gyro', terms: ['gyro', 'greek'] },
  { id: 'carbonara', terms: ['carbonara', 'pasta', 'italian'] },
  { id: 'lasagna', terms: ['lasagna', 'italian'] },
  { id: 'banh-mi', terms: ['banh mi', 'vietnamese sandwich', 'vietnamese'] },
  { id: 'fish-and-chips', terms: ['fish and chips', 'seafood'] },
  { id: 'clam-chowder', terms: ['clam chowder', 'seafood'] },
  { id: 'caesar-salad', terms: ['caesar salad', 'salad'] },
  { id: 'avocado-toast', terms: ['avocado toast', 'brunch', 'breakfast'] },
  { id: 'pancakes', terms: ['pancakes', 'breakfast'] },
  { id: 'bagel-lox', terms: ['bagel and lox', 'bagels'], qualifiers: ['kosher'] },
  { id: 'injera', terms: ['injera', 'ethiopian'] },
  { id: 'arepa', terms: ['arepas', 'venezuelan', 'latin american'] },
  { id: 'jollof-rice', terms: ['jollof rice', 'west african', 'african'] },
];

const GAP_MS = 2_100; // stays under the 30-a-minute per-IP limit

/** True when a 401 came from the gateway, not from the function: the
 * function's only 401 is its own `attest_failed` envelope. */
function gatewayRefused(status: number, json: unknown): boolean {
  return status === 401 && (json as { error?: unknown } | null)?.error !== 'attest_failed';
}

/** Posts `body` with the key on `apikey` only: the app sends no
 * `Authorization` header (supabase/README.md, "Contract"). */
async function post(url: string, key: string, body: unknown): Promise<{ status: number; json: unknown }> {
  const response = await fetch(url, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', apikey: key },
    body: JSON.stringify(body),
  });
  const json = await response.json().catch(() => null);
  return { status: response.status, json };
}

interface Args {
  lat: number;
  lng: number;
  ids: string[];
}

function parseArgs(argv: string[]): Args {
  const args: Args = { lat: 37.788, lng: -122.4075, ids: [] };
  for (let i = 0; i < argv.length; i++) {
    const flag = argv[i];
    const value = argv[++i];
    if (value === undefined) throw new Error(`missing value for ${flag}`);
    if (flag === '--lat') args.lat = Number(value);
    else if (flag === '--lng') args.lng = Number(value);
    else if (flag === '--id') args.ids.push(value);
    else throw new Error(`unknown argument: ${flag}`);
  }
  if (!Number.isFinite(args.lat) || !Number.isFinite(args.lng)) throw new Error('--lat and --lng must be numbers');
  return args;
}

if (import.meta.main) {
  if (Deno.env.get('SMOKE_LIVE') !== '1') {
    console.error('refusing to run: set SMOKE_LIVE=1 (this run spends real Yelp calls)');
    Deno.exit(1);
  }
  const base = Deno.env.get('WSIE_FUNCTIONS_URL');
  const anonKey = Deno.env.get('WSIE_ANON_KEY');
  if (!base || !anonKey) {
    console.error('refusing to run: set WSIE_FUNCTIONS_URL and WSIE_ANON_KEY');
    Deno.exit(1);
  }

  const args = parseArgs(Deno.args);
  const ladders = args.ids.length > 0 ? LADDERS.filter((l) => args.ids.includes(l.id)) : LADDERS;
  if (ladders.length === 0) {
    console.error('no ladders matched');
    Deno.exit(1);
  }

  // The function makes one Yelp call per rung and stops at the first rung
  // that finds places, so a ladder costs at most its own length.
  const ceiling = ladders.reduce((sum, ladder) => sum + ladder.terms.length, 0);
  console.log(`${ladders.length} ladders, at most ${ceiling} Yelp calls`);

  const functions = base.replace(/\/+$/, '');
  for (const name of ['wsie_nearby', 'wsie_event']) {
    const { status, json } = await post(`${functions}/${name}`, anonKey, {});
    if (gatewayRefused(status, json)) {
      console.error(
        `GATEWAY REFUSED the key on apikey for ${name} (HTTP 401). Fallback: verify_jwt = false for both ` +
          'functions plus a check of the apikey header in code (supabase/README.md, "Contract").',
      );
      Deno.exit(1);
    }
    console.log(`gateway ok for ${name} (HTTP ${status})`);
  }

  const endpoint = `${functions}/wsie_nearby`;
  const rungs = new Map<string, number>();
  let failures = 0;

  for (const [index, ladder] of ladders.entries()) {
    if (index > 0) await new Promise((resolve) => setTimeout(resolve, GAP_MS));
    // A fresh install ID per call keeps every call in its own install window.
    const body = {
      installId: crypto.randomUUID(),
      lat: args.lat,
      lng: args.lng,
      terms: ladder.terms,
      ...(ladder.qualifiers ? { qualifiers: ladder.qualifiers } : {}),
    };
    const started = Date.now();
    let row: string;
    try {
      const { status, json } = await post(endpoint, anonKey, body) as {
        status: number;
        json: { error?: string; rung: number | null; places: unknown[] } | null;
      };
      const ms = Date.now() - started;
      if (status !== 200 || json === null) {
        failures++;
        row = `${ladder.id.padEnd(22)} HTTP ${status} ${json?.error ?? ''} ${ms}ms`;
      } else {
        const rung = json.rung === null ? 'none' : `rung ${json.rung}`;
        rungs.set(rung, (rungs.get(rung) ?? 0) + 1);
        row = `${ladder.id.padEnd(22)} ${rung.padEnd(7)} ${String(json.places.length).padStart(2)} places ${ms}ms`;
      }
    } catch (error) {
      failures++;
      row = `${ladder.id.padEnd(22)} ERROR ${error instanceof Error ? error.name : 'unknown'}`;
    }
    console.log(row);
  }

  const tally = [...rungs.entries()].sort().map(([rung, n]) => `${rung}: ${n}`).join(', ');
  console.log(`\n${ladders.length} ladders; ${tally || 'no successes'}; ${failures} failed`);
  if (failures > 0) Deno.exit(1);
}
