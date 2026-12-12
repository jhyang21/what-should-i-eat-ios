// wsie_event: anonymous product metrics for What Should I Eat?
//
// The app batches events and posts them here; each becomes one row in
// `wsie_events`. The schema is closed on purpose: every field is an enum, a
// bounded integer, a timestamp or a catalogue dish ID, and unknown fields are
// refused. There is no way to send a location or free text.
//
// Idempotency: an optional `batchId` (UUID) marks a batch. Each row stores it
// with its index, under a unique index, so a retry after a lost answer stores
// nothing twice and answers `accepted: 0`.
//
// Function secrets, read through `deps.env` inside the handler:
//   WSIE_IP_HASH_KEY   keys the HMACs of install IDs and IPs. Absent means
//                      `not_configured`.
//   WSIE_IP_PROBE      `on` only during the post-deploy header check
//                      (supabase/README.md, setup step 4).
// SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are injected by the platform.
//
// No App Attest here. Events are cheap, and an assertion's counter must rise
// with every request, so attesting both functions would make the app
// serialize its event uploads with its searches. Strict validation and the
// limits below carry the load instead.

import { enforceRates, type GuardDeps, identify } from '../_shared_wsie/guard.ts';
import {
  dayKey,
  errorName,
  isInt,
  isPlainObject,
  isUuid,
  type JsonObject,
  jsonResponse,
  logError,
  minuteKey,
  onlyKeys,
  readBody,
  servePost,
  WsieError,
} from '../_shared_wsie/http.ts';
import { productionGuardDeps, serviceClient } from '../_shared_wsie/db.ts';
import catalogueDishIds from './dish_ids.json' with { type: 'json' };

const TAG = 'wsie_event';

export const MAX_EVENTS = 50;
const MAX_BODY_BYTES = 64 * 1024;
export const INSTALL_PER_MINUTE = 10;
export const IP_PER_MINUTE = 60;

/**
 * Day caps count events, not requests. The global cap bounds what a flood
 * spread over many addresses can write to the shared database: at about 200
 * bytes a row, 50,000 events is some 10 MB a day. A real session sends a few
 * dozen events, so it is also room for a thousand or more active installs a
 * day. One IP may take a tenth of it and one install a twenty-fifth, so no
 * single caller can fill the day for everyone. The other caps derive from
 * this one; the README gives the same reasoning.
 *
 * Owner: the edge-function owner. What changes it: daily active installs
 * nearing a thousand (logs show `e:g` refusals), or the shared project's
 * storage plan changing.
 */
export const EVENTS_PER_DAY = 50_000;
export const GLOBAL_EVENTS_KEY = 'e:g';
export const IP_EVENTS_PER_DAY = Math.floor(EVENTS_PER_DAY / 10);
export const INSTALL_EVENTS_PER_DAY = Math.floor(EVENTS_PER_DAY / 25);

/** How old a queued event may be (the app uploads late when offline) and how
 * far ahead of server time a device clock may run. */
export const MAX_AGE_MS = 30 * 24 * 60 * 60 * 1000;
export const MAX_FUTURE_MS = 5 * 60 * 1000;

/** Ranges of the optional numbers. `ms` is at most a day; `rung` indexes
 * `wsie_nearby`'s terms, so it ends at that function's `MAX_TERMS - 1`
 * (contract_test.ts checks the two agree). */
export const MAX_MS = 86_400_000;
export const MAX_QUESTIONS = 50;
export const MAX_RUNG = 3;
export const MODES = ['guided', 'instant'] as const;
export const SOURCES = ['yelp', 'apple'] as const;

export const EVENT_TYPES = [
  'session_started',
  'question_answered',
  'dish_shown',
  'dish_accepted',
  'dish_rejected',
  'dish_refined',
  'guided_completed',
  'guided_abandoned',
  'places_shown',
  'place_opened',
  'directions_opened',
  'meal_saved',
  'meal_confirmed',
] as const;
export type EventType = typeof EVENT_TYPES[number];

/** The metric views split these by mode, so they must say which. */
export const MODE_REQUIRED: readonly EventType[] = ['dish_shown', 'dish_accepted'];

export const BODY_FIELDS = ['installId', 'appVersion', 'batchId', 'events'] as const;
export const EVENT_FIELDS = ['type', 'ts', 'dishId', 'mode', 'ms', 'questions', 'rung', 'source', 'first'] as const;

/** "1.2.3", optionally with the build number: "1.2.3 (45)". */
const APP_VERSION_PATTERN = /^\d{1,4}(\.\d{1,4}){0,3}( \(\d{1,7}\))?$/;
/** ISO 8601 in UTC, as Swift's `.iso8601` strategy writes it, with optional
 * milliseconds. The calendar check is in `normalizeTs`. */
const TS_PATTERN = /^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\.(\d{1,3}))?Z$/;
/** Catalogue dish IDs are slugs (docs/engine-spec.md). */
const DISH_ID_PATTERN = /^[a-z0-9-]{1,48}$/;

/**
 * The catalogue's dish IDs, from `dish_ids.json` beside this file. While the
 * list is empty only the pattern applies; once the catalogue fills it, any
 * other ID is refused, which closes the last field a modified client could
 * write words into.
 *
 * Owner: the edge-function owner. Removal condition for the empty list: fill
 * it once the catalogue is approved. After that it must hold every dish ID of
 * every build in use (README, `wsie_event`).
 */
export const CATALOGUE_DISH_IDS: ReadonlySet<string> = new Set(
  (catalogueDishIds as unknown[]).filter((id): id is string => typeof id === 'string'),
);

/** One row of `wsie_events`. */
export interface EventRow {
  /** HMAC of the install ID, never the ID itself. */
  install_id: string;
  app_version: string;
  batch_id: string | null;
  seq: number;
  type: EventType;
  ts: string;
  dish_id: string | null;
  mode: typeof MODES[number] | null;
  ms: number | null;
  questions: number | null;
  rung: number | null;
  source: typeof SOURCES[number] | null;
  is_first: boolean | null;
}

export interface Deps extends GuardDeps {
  /** Inserts the rows, skipping any whose (batch_id, seq) is already stored.
   * Returns how many were new. */
  insertEvents(rows: EventRow[]): Promise<number>;
  /** Overrides CATALOGUE_DISH_IDS; only tests set it. */
  dishIds?: ReadonlySet<string>;
}

// ---------------------------------------------------------------------------
// Validation
// ---------------------------------------------------------------------------

/**
 * Returns the timestamp in the form `Date.toISOString` writes, or null if it
 * names no real instant. `Date.parse` rolls impossible dates over
 * (2026-11-31 becomes 2026-12-01, T24:00 the next day); Postgres refuses
 * them, which would fail the whole batch on every retry. So the parsed value
 * must print back as exactly what was sent.
 */
export function normalizeTs(ts: string): string | null {
  const match = TS_PATTERN.exec(ts);
  if (!match) return null;
  const expected = `${match[1]}.${(match[2] ?? '').padEnd(3, '0')}Z`;
  const at = Date.parse(ts);
  if (!Number.isFinite(at)) return null;
  const iso = new Date(at).toISOString();
  return iso === expected ? iso : null;
}

type BaseRow = Pick<EventRow, 'install_id' | 'app_version' | 'batch_id'>;

function parseEvent(raw: unknown, seq: number, base: BaseRow, now: Date, dishIds: ReadonlySet<string>): EventRow {
  const bad = (detail: string) => new WsieError('bad_request', detail);
  if (!isPlainObject(raw)) throw bad('event');
  onlyKeys(raw, EVENT_FIELDS, 'event');
  const { type, ts, dishId, mode, ms, questions, rung, source, first } = raw;

  if (!(EVENT_TYPES as readonly unknown[]).includes(type)) throw bad('type');
  const eventType = type as EventType;
  const normalized = typeof ts === 'string' ? normalizeTs(ts) : null;
  if (!normalized) throw bad('ts');
  const at = Date.parse(normalized);
  if (at < now.getTime() - MAX_AGE_MS || at > now.getTime() + MAX_FUTURE_MS) throw bad('ts');
  if (dishId !== undefined) {
    if (typeof dishId !== 'string' || !DISH_ID_PATTERN.test(dishId)) throw bad('dishId');
    if (dishIds.size > 0 && !dishIds.has(dishId)) throw bad('dishId');
  }
  if (mode !== undefined && !(MODES as readonly unknown[]).includes(mode)) throw bad('mode');
  if (mode === undefined && MODE_REQUIRED.includes(eventType)) throw bad('mode');
  if (ms !== undefined && !isInt(ms, 0, MAX_MS)) throw bad('ms');
  if (questions !== undefined && !isInt(questions, 0, MAX_QUESTIONS)) throw bad('questions');
  if (rung !== undefined && !isInt(rung, 0, MAX_RUNG)) throw bad('rung');
  if (source !== undefined && !(SOURCES as readonly unknown[]).includes(source)) throw bad('source');
  if (first !== undefined && (typeof first !== 'boolean' || eventType !== 'dish_shown')) throw bad('first');

  return {
    ...base,
    seq,
    type: eventType,
    ts: normalized,
    dish_id: (dishId as string | undefined) ?? null,
    mode: (mode as EventRow['mode'] | undefined) ?? null,
    ms: (ms as number | undefined) ?? null,
    questions: (questions as number | undefined) ?? null,
    rung: (rung as number | undefined) ?? null,
    source: (source as EventRow['source'] | undefined) ?? null,
    is_first: (first as boolean | undefined) ?? null,
  };
}

interface ParsedBatch {
  installId: string;
  appVersion: string;
  batchId: string | null;
  events: unknown[];
}

/** The envelope only. Events are parsed after the caller is hashed, because
 * each row stores the hash. */
function parseEnvelope(body: JsonObject): ParsedBatch {
  onlyKeys(body, BODY_FIELDS, 'request');
  const { installId, appVersion, batchId, events } = body;
  if (!isUuid(installId)) throw new WsieError('bad_request', 'installId');
  if (typeof appVersion !== 'string' || !APP_VERSION_PATTERN.test(appVersion)) {
    throw new WsieError('bad_request', 'appVersion');
  }
  if (batchId !== undefined && !isUuid(batchId)) throw new WsieError('bad_request', 'batchId');
  if (!Array.isArray(events) || events.length < 1 || events.length > MAX_EVENTS) {
    throw new WsieError('bad_request', 'events');
  }
  return { installId, appVersion, batchId: batchId ?? null, events };
}

/** All or nothing: one bad event refuses the batch, so a client bug shows up
 * as a 400 instead of as quietly missing data. */
function parseEvents(
  batch: ParsedBatch,
  installHash: string,
  now: Date,
  dishIds: ReadonlySet<string> = CATALOGUE_DISH_IDS,
): EventRow[] {
  const base: BaseRow = { install_id: installHash, app_version: batch.appVersion, batch_id: batch.batchId };
  return batch.events.map((event, seq) => parseEvent(event, seq, base, now, dishIds));
}

// ---------------------------------------------------------------------------
// Handler
// ---------------------------------------------------------------------------

export function handleRequest(req: Request, deps: Deps): Promise<Response> {
  return servePost(TAG, req, { user: 'none' }, async (fields) => {
    const { json } = await readBody(req, MAX_BODY_BYTES);
    const now = deps.now();
    const batch = parseEnvelope(json);
    const caller = await identify(req, deps, batch.installId, fields);
    fields.user = caller.tag;
    const rows = parseEvents(batch, caller.install, now, deps.dishIds);

    // One all-or-nothing charge: a refused batch spends nothing of any limit
    // (see `consumeRules`). Day caps count events. The order picks which
    // full rule is reported: IP, then install, then the global cap.
    await enforceRates(deps, TAG, caller, [
      { prefix: 'e:ip', by: 'ip', window: minuteKey(now), limit: IP_PER_MINUTE },
      { prefix: 'e:ipd', by: 'ip', window: dayKey(now), limit: IP_EVENTS_PER_DAY, cost: rows.length },
      { prefix: 'e:i', by: 'install', window: minuteKey(now), limit: INSTALL_PER_MINUTE },
      { prefix: 'e:id', by: 'install', window: dayKey(now), limit: INSTALL_EVENTS_PER_DAY, cost: rows.length },
      { prefix: GLOBAL_EVENTS_KEY, window: dayKey(now), limit: EVENTS_PER_DAY, cost: rows.length },
    ]);

    let accepted: number;
    try {
      accepted = await deps.insertEvents(rows);
    } catch (error) {
      logError(TAG, {
        event: 'insert_failed',
        user: caller.tag,
        message: errorName(error),
      });
      throw new WsieError('upstream', 'insert');
    }

    fields.accepted = accepted;
    return jsonResponse({ ok: true, accepted }, 200);
  });
}

// ---------------------------------------------------------------------------
// Production wiring
// ---------------------------------------------------------------------------

if (import.meta.main) {
  const deps: Deps = {
    ...productionGuardDeps(),
    async insertEvents(rows) {
      // ON CONFLICT (batch_id, seq) DO NOTHING; only new rows come back. Rows
      // without a batch ID have a null batch_id and never conflict.
      const { data, error } = await serviceClient()
        .from('wsie_events')
        .upsert(rows, { onConflict: 'batch_id,seq', ignoreDuplicates: true })
        .select('id');
      if (error) throw new Error(error.message);
      return Array.isArray(data) ? data.length : 0;
    },
  };
  Deno.serve((req) => handleRequest(req, deps));
}
