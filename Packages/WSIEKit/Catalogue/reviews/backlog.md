# Review backlog

Open questions that no rule or gate waits on. The second allergen round (a2) and the data panel are not approval
gates (owner direction 2026-12-11), so this list is plain backlog: anyone may answer an item with a US source, then
edit the record and delete the item. Kitchen practice (which fat, which stock, which brand of base) is out of scope
by the same direction; the standing line "typical recipe; confirm with the restaurant" covers it.

## Checks

- A wrong class on an ingredient record passes every check, and every dish claim follows it: `NAME_CLASSES` in
  `tools/dish_check.py` guards only stocks, breads, batters and a few animals, so `parmesan` without `dairy` would
  fail only where a dish name holds a sentinel word (blind review 2026-12-11, G1). Needs a per-record class check.

## Records

- Over-blocks with no safety effect (blind review 2026-12-11): `sorbet` carries dairy and egg, `bagel` sesame,
  `maltose` and `papadum` gluten, `plant_based_burger` gluten. Narrow each when a US label read shows it.
- `baguette`: egg may-contain? Some bakery baguettes get an egg wash; the record carries gluten and soy only.
- `tater_tots`: the foodservice spec sheets and retail label read list no milk or egg; the record still carries
  dairy and egg may-contains. Drop them?
- `red_bean_paste`: do US dim sum kitchens fry the paste in lard? The only source is a recipe site.

## Dishes

- tofu-scramble (held, F-0857): butter as `sometimes`? Only recipes were found (vegan butter, dairy butter, oil only); no US
  restaurant source either way.
- spicy-miso-ramen: does a typical US miso ramen tare use sake? Opened US pages give mirin only; two snippets say
  sake. Held in `accountingExceptions` until answered.
- salmon-nigiri: sake in `sometimes` rests on one opened source (nikiri with sake). Enough?
- lentil-soup: `vegetable_stock` carries a dairy may-contain from common commercial bases. Is that the typical US
  soup base, or one brand's? Held (F-0856) at may-contain until a US label read settles it.
- lumpia-shanghai: the name needs a capital, "Lumpia Shanghai", since Shanghai is a proper noun. A rename makes the
  dish's safety review stale (`review-stale`), so it needs a new safety review in the same change, which also adds
  "Shanghai" to `termSpellings` in `enums.json` and changes the name in `dishes/_allocation.json`.

## Sides taken out for want of a US menu read

Each needs a US restaurant's own menu, opened, showing the side plated with the dish (`sources` kind `us_menu`).

- ackee-and-saltfish with fried dumplings (and butter in the dough).
- panna-cotta with a cookie.
- greek-salad with pita.
- escovitch-fish with festival.
- tortilla-espanola, caprese-salad and ratatouille with baguette.
- tostones with mojo dip.
- pimientos-de-padron with aioli.
