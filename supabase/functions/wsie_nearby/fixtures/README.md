# Fixtures

`yelp_search_pho.json` is **synthetic**. It was built by hand from the 200 response schema of
`GET /v3/businesses/search` in Yelp's published OpenAPI file, not captured from a live call: every business, ID, address
and phone number is invented. It exists to prove the allow-list, so it carries fields the function must drop (`alias`,
`image_url`, `phone`, `display_phone`, `transactions`, `attributes`, `location.city`, `region`, `total`, and a top-level
`_synthetic` note), one permanently closed business (`is_closed:
true`, which must be skipped), and `business_hours` in
both the documented array form and the object form Yelp's own example shows.

`yelp_business_details.json` is also **synthetic**: written by hand from the 200 response schema of
`GET /v3/businesses/{business_id_or_alias}` in Yelp's API reference, not recorded from a live call. Its business is the
first one in `yelp_search_pho.json`, as if the app had saved that id from a search. It carries the details-only fields
the function must drop (`photos`, `special_hours`, `messaging`, `is_claimed`, and the search ones above) and `hours` in
the documented array form; the reference's own example shows `hours` as an object, which the tests cover inline. It has
no `distance`: a lookup has no origin. Whether a live details answer has this shape is not proven (see
`supabase/README.md`, "Not proven").

Once a real key exists, a live response may replace either, but only after every field outside the allow-list is checked
against what the tests assert. Do not keep live Yelp content in the repo longer than Yelp's terms allow.
