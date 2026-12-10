// wsie_event: anonymous product metrics for What Should I Eat?
//
// The app batches events and posts them here; each becomes one row in
// `wsie_events`. The schema is closed on purpose: every field is an enum, a
// bounded integer, a timestamp or a catalogue dish ID, and unknown fields are
// refused. There is no way to send a location or free text.
//
// Function secrets, read through `deps.env` inside the handler:
//   WSIE_IP_HASH_KEY   keys the per-IP rate-limit bucket. Absent skips the IP
//                      limit and logs `ip_limit_unconfigured` once.
// SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are injected by the platform.
//
// No App Attest here. Events are cheap, and an assertion's counter must rise
// with every request, so attesting both functions would make the app
// serialize its event uploads with its searches.

import { enforceRates, type GuardDeps, log, logError } from '../_shared_wsie/guard.ts';
import {
  errorResponse,
  INSTALL_ID_PATTERN,
  installTag,
  isInt,
  isPlainObject,
  type JsonObject,
  jsonResponse,
  minuteKey,
  onlyKeys,
  readBody,
  WsieError,
} from '../_shared_wsie/http.ts';
import { productionGuardDeps, serviceClient } from '../_shared_wsie/db.ts';

const TAG = 'wsie_event';

export const MAX_EVENTS = 50;
const MAX_BODY_BYTES = 64 * 1024;
export const INSTALL_PER_MINUTE = 10;
export const IP_PER_MINUTE = 60;

/** How old a queued event may be (the app uploads late when offline) and how
 * far ahead of server time a device clock may run. */
const MAX_AGE_MS = 30 * 24 * 60 * 60 * 1000;
const MAX_FUTURE_MS = 5 * 60 * 1000;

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

const BODY_FIELDS = ['installId', 'appVersion', 'events'] as const;
const EVENT_FIELDS = ['type', 'ts', 'dishId', 'mode', 'ms', 'questions', 'rung', 'source'] as const;

/** "1.2.3", optionally with the build number: "1.2.3 (45)". */
const APP_VERSION_PATTERN = /^\d{1,4}(\.\d{1,4}){0,3}( \(\d{1,7}\))?$/;
/** ISO 8601 in UTC, as Swift's `.iso8601` strategy writes it, with optional
 * milliseconds. */
const TS_PATTERN = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,3})?Z$/;
/** Catalogue dish IDs are slugs (docs/engine-spec.md). */
const DISH_ID_PATTERN = /^[a-z0-9-]{1,64}$/;

/** One row of `wsie_events`. */
export interface EventRow {
  install_id: string;
  app_version: string;
  type: EventType;
  ts: string;
  dish_id: string | null;
  mode: 'guided' | 'instant' | null;
  ms: number | null;
  questions: number | null;
  rung: number | null;
  source: 'yelp' | 'apple' | null;
}

export interface Deps extends GuardDeps {
  insertEvents(rows: EventRow[]): Promise<void>;
}

// ---------------------------------------------------------------------------
// Validation
// ---------------------------------------------------------------------------

function parseEvent(raw: unknown, base: { install_id: string; app_version: string }, now: Date): EventRow {
  const bad = (detail: string) => new WsieError('bad_request', detail);
  if (!isPlainObject(raw)) throw bad('event');
  onlyKeys(raw, EVENT_FIELDS, 'event');
  const { type, ts, dishId, mode, ms, questions, rung, source } = raw;

  if (!(EVENT_TYPES as readonly unknown[]).includes(type)) throw bad('type');
  if (typeof ts !== 'string' || !TS_PATTERN.test(ts)) throw bad('ts');
  const at = Date.parse(ts);
  if (!Number.isFinite(at) || at < now.getTime() - MAX_AGE_MS || at > now.getTime() + MAX_FUTURE_MS) throw bad('ts');
  if (dishId !== undefined && (typeof dishId !== 'string' || !DISH_ID_PATTERN.test(dishId))) throw bad('dishId');
  if (mode !== undefined && mode !== 'guided' && mode !== 'instant') throw bad('mode');
  if (ms !== undefined && !isInt(ms, 0, 86_400_000)) throw bad('ms');
  if (questions !== undefined && !isInt(questions, 0, 50)) throw bad('questions');
  if (rung !== undefined && !isInt(rung, 0, 3)) throw bad('rung');
  if (source !== undefined && source !== 'yelp' && source !== 'apple') throw bad('source');

  return {
    ...base,
    type: type as EventType,
    ts,
    dish_id: (dishId as string | undefined) ?? null,
    mode: (mode as EventRow['mode'] | undefined) ?? null,
    ms: (ms as number | undefined) ?? null,
    questions: (questions as number | undefined) ?? null,
    rung: (rung as number | undefined) ?? null,
    source: (source as EventRow['source'] | undefined) ?? null,
  };
}

/** The whole body, all or nothing: one bad event refuses the batch, so a
 * client bug shows up as a 400 instead of as quietly missing data. */
export function parseBatch(body: JsonObject, now: Date): { installId: string; rows: EventRow[] } {
  onlyKeys(body, BODY_FIELDS, 'request');
  const { installId, appVersion, events } = body;
  if (typeof installId !== 'string' || !INSTALL_ID_PATTERN.test(installId)) {
    throw new WsieError('bad_request', 'installId');
  }
  if (typeof appVersion !== 'string' || !APP_VERSION_PATTERN.test(appVersion)) {
    throw new WsieError('bad_request', 'appVersion');
  }
  if (!Array.isArray(events) || events.length < 1 || events.length > MAX_EVENTS) {
    throw new WsieError('bad_request', 'events');
  }
  const base = { install_id: installId, app_version: appVersion };
  return { installId, rows: events.map((event) => parseEvent(event, base, now)) };
}

// ---------------------------------------------------------------------------
// Handler
// ---------------------------------------------------------------------------

export async function handleRequest(req: Request, deps: Deps): Promise<Response> {
  const startedAt = Date.now();
  let status = 500;
  let code: string | undefined;
  let user = 'none';
  let accepted: number | undefined;

  try {
    if (req.method === 'OPTIONS') {
      status = 204;
      return new Response(null, { status });
    }
    if (req.method !== 'POST') throw new WsieError('bad_request', 'method');

    const { json } = await readBody(req, MAX_BODY_BYTES);
    const now = deps.now();
    const { installId, rows } = parseBatch(json, now);
    user = await installTag(installId);

    await enforceRates(req, deps, TAG, installId, [
      { prefix: 'e:i', by: 'install', window: minuteKey(now), limit: INSTALL_PER_MINUTE },
      { prefix: 'e:ip', by: 'ip', window: minuteKey(now), limit: IP_PER_MINUTE },
    ]);

    try {
      await deps.insertEvents(rows);
    } catch (error) {
      logError(TAG, { event: 'insert_failed', user, message: String(error) });
      throw new WsieError('upstream', 'insert');
    }

    accepted = rows.length;
    status = 200;
    return jsonResponse({ ok: true, accepted }, 200);
  } catch (error) {
    if (error instanceof WsieError) {
      code = error.code;
      const response = errorResponse(error.code);
      status = response.status;
      return response;
    }
    logError(TAG, { event: 'unhandled', error: error instanceof Error ? error.name : typeof error });
    code = 'upstream';
    const response = errorResponse('upstream');
    status = response.status;
    return response;
  } finally {
    log(TAG, {
      ms: Date.now() - startedAt,
      status,
      user,
      ...(code ? { code } : {}),
      ...(accepted ? { accepted } : {}),
    });
  }
}

// ---------------------------------------------------------------------------
// Production wiring
// ---------------------------------------------------------------------------

if (import.meta.main) {
  const deps: Deps = {
    ...productionGuardDeps(),
    async insertEvents(rows) {
      const { error } = await serviceClient().from('wsie_events').insert(rows);
      if (error) throw new Error(error.message);
    },
  };
  Deno.serve((req) => handleRequest(req, deps));
}
