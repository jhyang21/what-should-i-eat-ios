// Yelp business search and business details: building the request and
// reducing the response to the allow-list. Import-safe and pure; the handler
// owns fetch and secrets.
//
// Yelp terms this file serves: nothing from Yelp is stored or cached, and only
// the fields below leave this function. No photos, no review text, no phone.

const YELP_SEARCH_URL = 'https://api.yelp.com/v3/businesses/search';
const YELP_BUSINESS_URL = 'https://api.yelp.com/v3/businesses/';

export const SORTS = ['best_match', 'distance', 'rating'] as const;
export type Sort = typeof SORTS[number];

/** The filters one search carries, already validated. */
export interface SearchFilters {
  lat: number;
  lng: number;
  radiusM?: number;
  priceMax?: number;
  openNow?: boolean;
  sort?: Sort;
  limit: number;
}

/** One place as the app receives it. Every field is ours to name. */
export interface Place {
  id: string;
  name: string;
  rating: number;
  reviewCount: number;
  price: string | null;
  distanceM: number | null;
  lat: number | null;
  lng: number | null;
  address: string | null;
  categories: string[];
  url: string;
  isClosedNow: boolean | null;
}

export function searchUrl(term: string, filters: SearchFilters): string {
  const params = new URLSearchParams();
  params.set('term', term);
  // Fixed notation: String(5e-7) is "5e-7", which Yelp may refuse. Six
  // places is about 11 cm.
  params.set('latitude', filters.lat.toFixed(6));
  params.set('longitude', filters.lng.toFixed(6));
  params.set('categories', 'restaurants,food');
  params.set('limit', String(filters.limit));
  if (filters.radiusM !== undefined) params.set('radius', String(Math.round(filters.radiusM)));
  if (filters.priceMax !== undefined) {
    // Yelp's price filter is a list of levels, so "at most $$" is "1,2".
    params.set('price', Array.from({ length: filters.priceMax }, (_, i) => i + 1).join(','));
  }
  if (filters.openNow === true) params.set('open_now', 'true');
  if (filters.sort !== undefined) params.set('sort_by', filters.sort);
  return `${YELP_SEARCH_URL}?${params.toString()}`;
}

/** The details URL for one business. The handler only passes ids that match
 * its own pattern, but the id is still encoded, so no id can change the path. */
export function businessUrl(id: string): string {
  return YELP_BUSINESS_URL + encodeURIComponent(id);
}

/** Thrown when Yelp's body is not the documented shape. */
class MalformedYelpResponse extends Error {}

function finiteOrNull(value: unknown): number | null {
  return typeof value === 'number' && Number.isFinite(value) ? value : null;
}

/** Only a Yelp page on https passes; anything else becomes null rather than a
 * link the app would open. */
function yelpUrlOrNull(value: unknown): string | null {
  if (typeof value !== 'string') return null;
  try {
    const url = new URL(value);
    const host = url.hostname;
    if (url.protocol !== 'https:' || !(host === 'yelp.com' || host.endsWith('.yelp.com'))) return null;
    return url.toString();
  } catch {
    return null;
  }
}

/** Search documents `business_hours` and details documents `hours`. Each is
 * an array in Yelp's schema but an object in Yelp's own example, so both
 * names and both shapes are read. Unknown is null, not "open". */
function closedNow(value: unknown): boolean | null {
  const hours = Array.isArray(value) ? value[0] : value;
  if (hours === null || typeof hours !== 'object') return null;
  const isOpen = (hours as { is_open_now?: unknown }).is_open_now;
  return typeof isOpen === 'boolean' ? !isOpen : null;
}

/** Text with something in it once Unicode White_Space is trimmed from both
 * ends, or null. The app's rule for ids and names (`TextShape.isBlank`)
 * uses the same property, so a name the function sends is never one the
 * app drops. */
function trimmedOrNull(value: unknown): string | null {
  if (typeof value !== 'string') return null;
  const trimmed = value.replace(/^\p{White_Space}+|\p{White_Space}+$/gu, '');
  return trimmed.length > 0 ? trimmed : null;
}

/** Why a Yelp business gives no place:
 * - `invalid`: not an object, or no id or no name (blank counts as none).
 * - `closed`: Yelp marks it permanently closed.
 * - `not_showable`: it lacks what Yelp's display rules require the app to
 *   show: a yelp.com link, the star rating and the review count. A place the
 *   app cannot attribute is a place it cannot show. */
export type NoPlace = 'invalid' | 'closed' | 'not_showable';

/**
 * One Yelp business, from search or from details, reduced to the allow-list,
 * or the reason it gives no place. The only allow-list: search and the id
 * lookup both go through it.
 */
export function toPlace(raw: unknown): Place | NoPlace {
  if (raw === null || typeof raw !== 'object' || Array.isArray(raw)) return 'invalid';
  const b = raw as Record<string, unknown>;
  const name = trimmedOrNull(b.name);
  if (typeof b.id !== 'string' || trimmedOrNull(b.id) === null || name === null) return 'invalid';
  if (b.is_closed === true) return 'closed';
  const url = yelpUrlOrNull(b.url);
  const rating = finiteOrNull(b.rating);
  const reviewCount = finiteOrNull(b.review_count);
  if (url === null || rating === null || reviewCount === null) return 'not_showable';

  const coordinates = (b.coordinates ?? {}) as Record<string, unknown>;
  const location = (b.location ?? {}) as Record<string, unknown>;
  const displayAddress = Array.isArray(location.display_address)
    ? location.display_address.filter((line): line is string => typeof line === 'string' && line.length > 0)
    : [];
  const categories = Array.isArray(b.categories)
    ? b.categories
      .map((c) => (c !== null && typeof c === 'object' ? (c as { title?: unknown }).title : undefined))
      .filter((title): title is string => typeof title === 'string')
    : [];
  const distance = finiteOrNull(b.distance);

  return {
    id: b.id,
    name,
    rating,
    reviewCount: Math.round(reviewCount),
    price: typeof b.price === 'string' && /^\${1,4}$/.test(b.price) ? b.price : null,
    distanceM: distance === null ? null : Math.round(distance),
    lat: finiteOrNull(coordinates.latitude),
    lng: finiteOrNull(coordinates.longitude),
    address: displayAddress.length > 0 ? displayAddress.join(', ') : null,
    categories,
    url,
    isClosedNow: closedNow(b.hours) ?? closedNow(b.business_hours),
  };
}

/** The whole response body reduced to places. Throws when `businesses` is
 * missing or not an array: that is a broken upstream, not an empty area. */
export function toPlaces(body: unknown, limit: number): Place[] {
  const businesses = body !== null && typeof body === 'object'
    ? (body as { businesses?: unknown }).businesses
    : undefined;
  if (!Array.isArray(businesses)) throw new MalformedYelpResponse('businesses is not an array');
  const places: Place[] = [];
  for (const raw of businesses) {
    const place = toPlace(raw);
    if (typeof place === 'object') places.push(place);
    if (places.length >= limit) break;
  }
  return places;
}
