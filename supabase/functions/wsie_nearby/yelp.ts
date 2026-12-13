// Yelp business search: building the request and reducing the response to
// the allow-list. Import-safe and pure; the handler owns fetch and secrets.
//
// Yelp terms this file serves: nothing from Yelp is stored or cached, and only
// the fields below leave this function. No photos, no review text, no phone.

const YELP_SEARCH_URL = 'https://api.yelp.com/v3/businesses/search';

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

/** Yelp documents `business_hours` as an array but its own example shows an
 * object, so both are read. Unknown is null, not "open". */
function closedNow(value: unknown): boolean | null {
  const hours = Array.isArray(value) ? value[0] : value;
  if (hours === null || typeof hours !== 'object') return null;
  const isOpen = (hours as { is_open_now?: unknown }).is_open_now;
  return typeof isOpen === 'boolean' ? !isOpen : null;
}

/**
 * One Yelp business reduced to the allow-list, or null when it lacks an id or
 * a name, Yelp marks it permanently closed, or it lacks what Yelp's display
 * rules require the app to show: a yelp.com link, the star rating and the
 * review count. A place the app cannot attribute is a place it cannot show.
 */
function toPlace(raw: unknown): Place | null {
  if (raw === null || typeof raw !== 'object' || Array.isArray(raw)) return null;
  const b = raw as Record<string, unknown>;
  if (typeof b.id !== 'string' || b.id.length === 0 || typeof b.name !== 'string' || b.name.length === 0) return null;
  if (b.is_closed === true) return null;
  const url = yelpUrlOrNull(b.url);
  const rating = finiteOrNull(b.rating);
  const reviewCount = finiteOrNull(b.review_count);
  if (url === null || rating === null || reviewCount === null) return null;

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
    name: b.name,
    rating,
    reviewCount: Math.round(reviewCount),
    price: typeof b.price === 'string' && /^\${1,4}$/.test(b.price) ? b.price : null,
    distanceM: distance === null ? null : Math.round(distance),
    lat: finiteOrNull(coordinates.latitude),
    lng: finiteOrNull(coordinates.longitude),
    address: displayAddress.length > 0 ? displayAddress.join(', ') : null,
    categories,
    url,
    isClosedNow: closedNow(b.business_hours),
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
    if (place) places.push(place);
    if (places.length >= limit) break;
  }
  return places;
}
