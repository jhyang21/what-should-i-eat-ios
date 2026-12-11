# Fixtures

`yelp_search_pho.json` is **synthetic**. It was built by hand from the 200 response schema of
`GET /v3/businesses/search` in Yelp's published OpenAPI file, not captured from a live call: every business, ID, address
and phone number is invented. It exists to prove the allow-list, so it carries fields the function must drop (`alias`,
`image_url`, `phone`, `display_phone`, `transactions`, `attributes`, `location.city`, `region`, `total`, and a top-level
`_synthetic` note), one permanently closed business (`is_closed:
true`, which must be skipped), and `business_hours` in
both the documented array form and the object form Yelp's own example shows.

Once a real key exists, a live response may replace it, but only after every field outside the allow-list is checked
against what the tests assert. Do not keep live Yelp content in the repo longer than Yelp's terms allow.
