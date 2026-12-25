// Holds both functions to supabase/contract.json. ContractTests.swift holds
// the app to the same file, so a change on one side that the other lacks
// fails a test instead of a request.

import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import contract from '../../contract.json' with { type: 'json' };
import { ERROR_STATUS, UPSTREAM_REASONS } from './http.ts';
import { ASSERTION_HEADER, ATTEST_FIELDS, KEY_ID_HEADER } from './guard.ts';
import {
  MAX_LIMIT,
  MAX_PRICE,
  MAX_RADIUS_M,
  MAX_TERMS,
  MIN_PLACES,
  NEARBY_FIELDS,
  PLACE_FIELDS,
  PLACE_ID_PATTERN,
  PLACE_OP,
  QUALIFIERS,
  TERM_PATTERN,
} from '../wsie_nearby/index.ts';
import { SORTS } from '../wsie_nearby/yelp.ts';
import {
  BODY_FIELDS,
  EVENT_FIELDS,
  EVENT_TYPES,
  MAX_AGE_MS,
  MAX_EVENTS,
  MAX_FUTURE_MS,
  MAX_MS,
  MAX_QUESTIONS,
  MAX_RUNG,
  MODE_REQUIRED,
  MODES,
  SOURCES,
} from '../wsie_event/index.ts';

Deno.test('the error codes and statuses are the contract', () => {
  assertEquals(ERROR_STATUS, contract.errors);
});

Deno.test("the reasons a lookup's upstream may carry are the contract", () => {
  assertEquals([...UPSTREAM_REASONS], contract.place.upstreamReasons);
});

Deno.test('wsie_nearby search takes the contract fields, words and limits', () => {
  const search = contract.search;
  assertEquals([...NEARBY_FIELDS], search.fields);
  assertEquals([...QUALIFIERS], search.qualifiers);
  assertEquals([...SORTS], search.sorts);
  assertEquals(MAX_TERMS, search.maxTerms);
  assertEquals(MAX_LIMIT, search.maxLimit);
  assertEquals(MAX_RADIUS_M, search.maxRadiusM);
  assertEquals(MAX_PRICE, search.maxPrice);
  assertEquals(MIN_PLACES, search.minPlacesPerRung);
  assert(TERM_PATTERN.test('a'.repeat(search.maxTermLength)));
  assert(!TERM_PATTERN.test('a'.repeat(search.maxTermLength + 1)));
});

Deno.test('wsie_nearby place lookup takes the contract op, fields and id pattern', () => {
  assertEquals(PLACE_OP, contract.place.op);
  assertEquals([...PLACE_FIELDS], contract.place.fields);
  assertEquals(PLACE_ID_PATTERN.source, contract.place.idPattern);
  assertEquals(PLACE_ID_PATTERN.flags, '');
});

Deno.test('wsie_nearby registration takes the contract fields and headers', () => {
  assertEquals([...ATTEST_FIELDS], contract.attest.fields);
  assertEquals(KEY_ID_HEADER, contract.attest.keyIdHeader);
  assertEquals(ASSERTION_HEADER, contract.attest.assertionHeader);
});

Deno.test('wsie_event takes the contract fields, types and ranges', () => {
  const event = contract.event;
  assertEquals([...BODY_FIELDS], event.bodyFields);
  assertEquals([...EVENT_FIELDS], event.eventFields);
  assertEquals([...EVENT_TYPES], event.eventTypes);
  assertEquals([...MODE_REQUIRED], event.modeRequired);
  assertEquals([...MODES], event.modes);
  assertEquals([...SOURCES], event.sources);
  assertEquals(MAX_EVENTS, event.maxEvents);
  assertEquals(MAX_AGE_MS, event.maxAgeMs);
  assertEquals(MAX_FUTURE_MS, event.maxFutureMs);
  assertEquals(MAX_MS, event.maxMs);
  assertEquals(MAX_QUESTIONS, event.maxQuestions);
  assertEquals(MAX_RUNG, event.maxRung);
});

Deno.test('an event rung indexes a search term', () => {
  assertEquals(contract.event.maxRung, contract.search.maxTerms - 1);
});
