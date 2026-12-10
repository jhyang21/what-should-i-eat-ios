# Dish engine spec

The contract for `DishCatalogue`, `DishEngine`, `catalogue-lint` and `wsie-sim` in `Packages/WSIEKit`. Foundation only. Nothing reads the system clock or system RNG: the caller passes `now`, `TimeZone`, region and a seed (`SplitMix64`). Sort dictionary keys before iterating. Same inputs and seed → byte-identical trace.

Approach: a log-space Bayesian posterior over the dishes that pass a deterministic hard filter. Rejected: plain weighted scores (no principled next question or stop), fixed trees (break on noisy answers), on-device ML (no data, not explainable), an LLM picking the dish (not deterministic, cannot guarantee restrictions).

## 1. Catalogue

Source files: `Packages/WSIEKit/Catalogue/dishes/<cuisine>.json`, `enums.json`, `ingredients.json`, `questions.json`, `hidden-ingredients.json`, `sentinels.json`, `synonyms.json`. `catalogue-lint --merge` writes `catalogue.json` into the `DishCatalogue` resources.

Launch size: about 400 dishes, 24 cuisines, US market. Tier A = 12 cuisines × 20–30 dishes; Tier B = 12 × 8–12. Coverage tests, not headcount, guard breadth:

- every meal slot × each of {vegetarian, vegan, gluten-free} has ≥ 12 eligible dishes
- every slot has ≥ 6 cuisines
- every Tier A cuisine has ≥ 3 food formats (`drink` not counted), and dishes at price ≤ 2 and ≥ 3

### Dish

| Field | Values |
|---|---|
| `id` | slug `^[a-z0-9-]+$`, unique, stable |
| `name`, `aliases[]` | display text |
| `cuisines[]` | 1–2 of the `Cuisine` enum |
| `course` | main · side · snack · dessert · drink |
| `format` | bowl · noodles · noodle_soup · soup · rice · handheld · plate · salad · bread · shareable · pastry · drink (course `drink` ⇔ format `drink`) |
| `slots` | weight 0…1 per breakfast, brunch, lunch, afternoon, dinner, late; at least one ≥ 0.5 |
| `attr` | integers 0–4: `temp`, `spice`, `rich`, `fresh`, `familiar`, `speed`, `comfort`; `price` 1–4 |
| `textures[]`, `proteins[]` | enums |
| `seasons` | multiplier 0.5–1.5 per season, default 1 |
| `popularity` | 0…1 |
| `availability` | 1–5, how easy to find nearby in the US |
| `ingredients[]` | ids from `ingredients.json`; the typical restaurant recipe |
| `mayContain[]` | classes the recipe sometimes carries (some kitchens add it) |
| `crossContact[]` | classes reached through shared equipment (fryer, grill, wok, tandoor, scoop, tray) |
| `adaptable[]` | `{remove, note}` |
| `absentChecked[]` | ingredient ids the author confirms are not in the typical recipe |
| `claims[]` | double entry: exactly the preset ids the dish passes with the adaptable opt-in off, no more and no fewer; lint fails on any difference |
| `search` | `{term, alt[], fallback}`; `term` ≤ 4 words and specific; `fallback` a cuisine or category |
| `imageKey` | `dish/<id>` |
| `blurb` | ≤ 80 characters |
| `review` | `{status: draft|approved, allergenReviewer, date}` |

```json
{"id":"pho-bo","name":"Pho bo","aliases":["beef pho"],"cuisines":["vietnamese"],"course":"main","format":"noodle_soup",
 "slots":{"breakfast":0.6,"lunch":1,"dinner":0.8,"late":0.4},
 "attr":{"temp":4,"spice":1,"rich":2,"price":2,"fresh":3,"familiar":3,"speed":3,"comfort":4},
 "textures":["soupy"],"proteins":["beef"],
 "ingredients":["rice_noodle","beef","beef_bone_broth","fish_sauce","thai_basil","lime","bean_sprout"],
 "mayContain":["gluten","soy"],"adaptable":[],"absentChecked":[],"claims":["dairy_free","egg_free","shellfish_free","sesame_free","halal"],
 "seasons":{"winter":1.3,"summer":0.8},"popularity":0.8,"availability":4,
 "search":{"term":"pho","alt":["vietnamese noodle soup"],"fallback":"vietnamese"},
 "imageKey":"dish/pho-bo","blurb":"Fragrant beef broth over rice noodles",
 "review":{"status":"approved","allergenReviewer":"agent","date":"2026-12-10"}}
```

### Diet and allergen model

The vocabulary files under `Packages/WSIEKit/Catalogue/` are the source of truth; `README.md` there holds the full rules. This section states what the engine and lint must do with them.

Authors never set diet flags. Each vocabulary ingredient carries classes, e.g. `fish_sauce → [fish]`, `ghee → [dairy]`, `worcestershire → [fish, gluten]`, `honey → [animal_product]`. An ingredient may also carry `base: true` (stocks, broths, sauces, pastes, fats, doughs, batters): a kitchen cannot leave it out.

Classes (18, from `enums.json`): `gluten, dairy, egg, peanut, tree_nut, soy, fish, shellfish, sesame, meat, poultry, pork, beef, alcohol, animal_product, blood, nonkosher_fish, animal_rennet`. `meat` = flesh of any land animal other than poultry, including reptiles, amphibians and insects. Alcohol from natural fermentation (soy sauce, miso, vinegar) is not counted.

A class implies its parents, taken from the vocabulary's parent relation (`enums.json` `classImplies`, which lists direct edges), and their parents in turn. Wherever a dish fact names a class (an ingredient's classes or `mayContain`, a dish's `mayContain` or `crossContact`, a cuisine default), it names the parents there too, with the same source, so they get the same status unless an earlier status applies. The relation runs one way: it widens what a dish is known to hold, never what a restriction or custom entry excludes.

An ingredient named in a dish's `adaptable[].remove` is **removable**; every other listed ingredient is **kept**. Per dish and class the status is the first that applies:

1. **contains**: a kept ingredient carries the class.
2. **mayContain**: the dish's own `mayContain`, a `cuisineMayContain` default (`enums.json`) of any of the dish's cuisines, or the `mayContain` of a kept ingredient.
3. **adaptable**: a removable ingredient carries the class or lists it in its `mayContain`.
4. **crossContact**: the dish's own `crossContact`.
5. **absent**: only when `review.status == approved`.
6. **unknown**.

So a class that a removable and a kept ingredient both bring is **contains**, and a `mayContain` that comes only from a removable ingredient is **adaptable**.

A restriction passes a dish when each class in its `excludes` passes and no pair in its `excludesTogether` fails. Per excluded class:

- **absent** passes. **contains**, **mayContain** and **unknown** fail.
- **adaptable** passes only under a restriction with `adaptableAllowed: true` while the user has opted in. Every other restriction fails it, whatever the opt-in: all allergy presets, halal, kosher and custom class entries.
- **crossContact** fails restrictions with `allergy: true` and custom class entries, and passes the others.

A pair fails when both its classes are anything but **absent**; under a non-allergy restriction **crossContact** counts as absent. A draft dish (not approved) fails whenever any restriction or custom entry of any kind is active. With nothing active the filter passes it; keeping drafts out of the shipped catalogue is lint's job (item 6).

Restrictions are data (`enums.json` → `restrictions`), 12 presets. The engine hard-codes none of them. Fields:

| Field | Meaning |
|---|---|
| `excludes[]` | classes; the dish passes only when each is **absent** (or as allowed above) |
| `excludesTogether[][]` | class pairs; the dish fails when both classes of a pair are anything but **absent** (kosher: meat+dairy, poultry+dairy, meat+fish, poultry+fish) |
| `allergy` | true → `adaptable` never passes |
| `adaptableAllowed` | true (vegetarian, vegan) → `adaptable` passes when the user opts in |
| `searchQualifier` | word added to the place search |
| `disclosure` | text shown with every result while the restriction is active |
| `note` | settings-screen text on what is not counted |
| `notices[]` | `{class, text}`; shown when the class is anything but **absent** on the picked dish; never filters (vegetarian, halal and kosher + `animal_rennet`; kosher + `alcohol`) |

Presets: vegetarian, vegan, gluten_free, dairy_free, egg_free, soy_free, fish_free, shellfish_free, sesame_free, nut_free, halal, kosher. Halal and kosher never claim certification; no string says "halal" or "kosher" about a dish.

Custom free-text entries (`synonyms.json`):

1. Normalize: lower-case, fold accents, trim, collapse inner spaces.
2. Look up. On a miss, strip a leading "no " and one trailing " allergy", " intolerance", "-free" or " free", then look up again.
3. Two length floors, in characters. A lookup runs only on text of at least 2. A miss becomes a substring exclusion only with at least 3 left after stripping. So a known entry of 2 or more characters resolves at either lookup ("gf" can name a preset), while "no", "ox" and "no ox" miss and are rejected. A rejected entry never becomes an exclusion, shows no notice and counts as not active.
4. A hit yields any of: `ingredients` (ids; exclude dishes that list any of them, removable or not), `classes` (one or more; exclude like an allergy preset, so mayContain, adaptable, crossContact and unknown fail), `preset` (apply that preset whole, so "kosher" gets `excludesTogether`; it then counts as that preset everywhere, notices and disclosures included).
5. Any other miss (3 characters or more after stripping) becomes a substring exclusion with the stripped text on name, aliases and ingredient names, with case and accents folded on both sides.

A passing dish carries `notices`, in this order:

1. Restriction notices: for each active preset in preset order, each `notices[]` entry whose class is anything but **absent**. Each distinct text appears once, at its first place.
2. Cross-contact notices: one per class, in `allergenClasses` order, for each **crossContact** class that an active preset or custom class entry names in `excludes` or in an `excludesTogether` pair. The text is `crossContactNotice` from `enums.json` with `{class}` filled by that class's `sentenceLabel` (the lower-case form for use mid-sentence), not its display `label`. A class no active restriction names gets no notice.
3. Adaptable notes: the `note` of each `adaptable` entry whose ingredient brings an **adaptable** class that an active restriction excludes, in the dish's `adaptable` order. They appear only when the dish passes through the opt-in.
4. Custom miss notices, in entry order: "We can't check 'X'. Confirm with the restaurant.", X being the entry as typed, trimmed.

`disclosures` is a separate list: each active preset's `disclosure` once per distinct text, in preset order (a custom entry that resolves to a preset counts as that preset); then, when any custom class, ingredient or miss entry is active, `customDisclosure` from `enums.json`, once. With nothing active the list is empty. No API has a boolean "safe".

An ingredient id missing from `ingredients.json` is a catalogue load error, never a filter case.

Name matching for sentinels and hidden-ingredient `nameKeywords` (lint): fold accents; whole words; plurals `s`, `es`, `y → ies`; past forms `ed`, `d`, `y → ied`; exception phrases win.

### `catalogue-lint` (any error fails the build)

1. Schema, enums, ranges, unique ids.
2. Every ingredient id exists.
3. `claims` equals exactly the presets the dish passes with the adaptable opt-in off ("vegan" + `fish_sauce` is an error; so is "vegetarian" on a salad that passes only once the bacon is removed).
4. Sentinel words: if name, aliases or blurb contains shrimp, prawn, bacon, anchovy, paneer, butter, cheese, satay, katsuobushi, lard, ghee and the other words in `sentinels.json`, the matching class must be present.
5. Hidden-ingredient table (`hidden-ingredients.json`): Thai curry → fish sauce or shrimp paste; Japanese broth → dashi; kimchi → fish; Caesar → anchovy; refried beans → lard; etc. The dish must list the ingredient or name it in `absentChecked`.
6. Shipped dishes have `review.status == approved`.
7. Search term rules.
8. Sanity: soups `temp ≥ 3`; frozen desserts `temp == 0`.
9. Warnings: near-duplicates (similarity > 0.95 in a cuisine); questions with P(yes) < 5% over the catalogue.
10. Coverage tests above.
11. Diet fields. A class may not sit in both `mayContain` and `crossContact` of one dish. Neither field may name a class the dish already gets (implied parents included) from any listed ingredient (removable or kept), an ingredient's `mayContain` or a cuisine default. `adaptable[].remove` names an ingredient the dish lists that has no `base`. Each `adaptable` entry must matter: some preset with `adaptableAllowed: true` must pass the dish with the opt-in on, and fail it if that ingredient were kept. Otherwise the entry is pointless and fails (bacon next to pork belly; parmesan in a risotto whose stock may carry dairy; egg next to honey; any removal that brings no class those presets exclude). Items 3 and 11 read a draft dish's classes as if it were approved.

Authoring: a drafter writes one cuisine; lint runs; a second, adversarial reviewer checks every allergen field and writes a diff; the owner spot-checks a sheet at the TestFlight checkpoint.

## 2. Questions

About 40 in `questions.json`: `id`, `kind`, `axis`, `stage` (broad · mid · specific), `prompt`, `options[]` each with a match table, `imageKey`, `reasonPhrase` per answer, `reliability` ε (default 0.12).

Each option has a match m(d) ∈ [0,1], usually a lookup on an ordinal attribute (spicy: `[0, .1, .5, .9, 1]`).

**Ternary** (yes / no / not sure), normalised over the three:

- u_yes = ε + (1−2ε)·m
- u_no = ε + (1−2ε)·(1−m)
- u_ns = ν·(1 + β·4m(1−m)), ν = 0.15, β = 0.5

After "not sure" the axis is marked indifferent: never asked again, never cited.

**Pair** (A / B / either): P(A|d) ∝ ε + m_A; P(B|d) ∝ ε + m_B; P(either|d) ∝ ν + γ·min(m_A, m_B), γ = 0.5.

**Multi-choice** (cuisine family, protein, format, plus "surprise me"): P(oᵢ|d) ∝ ε + mᵢ(d); "surprise me" is constant. Cuisine options are built at run time: greedily pick 4 groups that maximise expected information gain, each with posterior mass ≥ 3%.

Seed the pair axes from the prototype's swipe deck: Light/Hearty, Warm/Cold, Mild/Spicy, Soft/Crunchy, Affordable/Treat, Healthy/Comfort, Classic/Adventurous, Fast/Don't mind waiting.

## 3. Engine

All in log space over D′ = hardFilter(D).

**Prior**

log π(d) = log pop(d) + α·log(avail(d)/5) + log slot(d,t) + w_dow·dow(d) + log season(d) + weather(d) + personal(d) − rep(d)

- Slot from local time: breakfast 05–10, brunch 10–12 (weekends), lunch 11–14:30, afternoon 14:30–17, dinner 17–21:30, late 21:30–05. Blend linearly within ±45 min of a boundary; floor 0.05.
- dow: weekend boosts brunch and price ≥ 3.
- Season: month + hemisphere from the region (default northern).
- weather(d) = w_wx·(temp(d)/4 − 0.5)·clamp((15 − T°C)/15, ±1); zero when temperature is nil (P0 always passes nil).
- rep(d) = λ_rep·e^(−Δdays/10)·(1 − 0.6·fav(d)) for the same dish, half that for the same family (cuisine + format); plus a 12-hour decaying penalty for dishes shown and not acted on.

**Update:** log w(d) += τ·log P(a | q, d); normalise with log-sum-exp. τ = 1.

**Next question:** score(q) = EIG(q) / seconds(q) × pacing(q); EIG(q) = H(p) − Σₐ P(a)·H(p|a). Seconds: pair 2.0, ternary 2.5, multi-choice 4.0. Ties within 5% break by the seeded RNG.

**Pacing:** first question is a broad pair; no axis twice; at most 2 of the same kind in a row; at most 1 cuisine question; × 0.7 for repeating last session's opener.

**Stop** (after at least 2 questions) when any holds: p₁ ≥ 0.35 and p₁/p₂ ≥ 1.5 · mass of the diverse top-4 ≥ 0.70 · best score < 0.05 bits/s · 6 questions asked.

**Alternatives:** primary = argmax p. Three more by maximal marginal relevance: argmax λ·p̃(d) − (1−λ)·max_s sim(d,s), λ = 0.7. sim = weighted cosine over `attr` + Jaccard on cuisine, format, protein. None with sim > 0.85 to a chosen dish; none in the primary's family. One slot is a **wildcard**: a cuisine not accepted in 30 days whose match with every answer is ≥ 0.5.

**Reason:** contribution cₖ = log P(aₖ|d*) − log Σ p_prev·P(aₖ|·). Cite at most 2 answers with c > 0 and m ≥ 0.6, plus the strongest context factor (slot, favourite, "not had in a while"). Templates only: "Warm and spicy, and quick enough for a Tuesday lunch." Each alternative gets a contrast line from its attribute difference ("Lighter", "Same feel, Korean").

**Tunable** (one `EngineConfig` struct): ε, ν, β, γ, τ, α, w_dow, w_wx, λ_rep, λ, stop thresholds, question cap.

## 4. Instant mode

Take the prior; temper to p^(1/T), T = 0.7; keep the top 30; sample with the seed (production seed = hash of day + counter). Hard rules: none of the last 3 dishes shown; no family repeat within 24 hours. Reason from context factors ("Lunchtime, and you liked Thai last week").

## 5. Refinement

Acts on the live posterior; keeps an undo stack.

- **Not this:** exclude d* for the session; log w += −1.0·sim(d, d*).
- **Lighter / cheaper / less spicy / warmer:** virtual ternary "yes" with m(d) = σ(s·(x* − x(d))), ε = 0.05, and × 0.1 on dishes with x ≥ x*. If nothing is strictly better, return `.noStrictImprovement` with the closest dish.
- **More like this:** log w += η·sim(d, d*); exclude d* and sim > 0.95.

The reason cites the operator ("Lighter than the ramen").

## 6. Learning

Stored by the app (the engine takes the log as input): append-only events `{dishId, type, timestamp, slot, mode}`, at most 1,000 or one year.

Signals: confirmedEaten +1.0 · saved +0.8 · directions +0.7 · accepted +0.5 · rejected −0.6 · impression 0. Impressions count only after the dish is on screen; accepted = explicit tap.

Recomputed from the log at session start:

θ̂_f = Σ rₑ·x_f(dₑ)·e^(−age/90d) / (n₀ + Σ e^(−age/90d)·x_f(dₑ)), n₀ = 3

for features (cuisine, format, protein, attribute buckets) and per dish. A rejection weighs 1.0 on the dish, 0.3 on its features.

personal(d) = clip(w_p·mean_f θ̂_f + w_d·θ̂_d, ±1.2), w_p = 1.0, w_d = 1.2. Favourite = eaten ≥ 2 times, no rejection.

Cold start: personal = 0. Bubble guards: the clip, decay, the wildcard slot, instant-mode sampling. Reset taste = delete the log (restrictions stay). Forget dish = delete that dish's events.

**P1 hook (define, do not wire up):** `CravingIntent` plain struct; each field becomes a virtual answer with ε = 0.15; a keyword parser stub using question synonyms, negation within 2 tokens.

## 7. Offline evaluation — `swift run wsie-sim --seed 42`

2,000 simulated users, each with a hidden target t drawn from the context prior at a random local time. Acceptable set A(t) = {d : sim(d,t) ≥ 0.8}. The simulator's answer noise differs from the engine's model: ε_sim ∈ {.05, .15, .25}, "not sure" 10–20%, perceived attributes off by ±1 with probability 0.2. Users have a latent taste vector for the learning tests.

Gates live in `eval-thresholds.json`. Starred values are set from the first baseline run, then ratcheted (no regression > 2 points).

| Check | Gate |
|---|---|
| Restriction violations: all 2¹² preset combinations × random custom entries × every mode and refinement | **exactly 0** |
| Median questions / 90th percentile | ≤ 5 / ≤ 6 |
| Primary in A(t) at ε = .15 | ≥ 55%* |
| Primary or an alternative in A(t) | ≥ 80%* |
| Instant: same dish within 3 picks; same family within 24 h | 0; 0 |
| Instant: distinct dishes per 20 picks; picks with slot fit ≥ 0.5 | ≥ 15; ≥ 90% |
| Alternatives: near-duplicate pairs; mean pairwise similarity | 0; ≤ 0.6 |
| Learning: lift after 10 sessions with feedback | ≥ 10 points* |
| Learning: an off-top-3 cuisine is shown | ≥ 1 in 5 sessions |
| Refinement: strictly better when possible; "not this" dish re-shown | 100%; 0 |
| Reasons cite only answers with m ≥ 0.6 | 100% |
| Same seed → byte-identical trace | required |
| One engine step, 1,000 dishes, Linux | < 5 ms |

## 8. Build stages and tests

0. **Skeleton:** RNG, injected clock. *Same seed → same stream.*
1. **Catalogue + lint** with a 40-dish test catalogue. *Vegan + fish sauce fails; "shrimp" in a name without shellfish fails; unknown ingredient fails; duplicate id fails; Thai curry without `absentChecked` fails.*
2. **Hard filter.** *Property test over all restriction combinations; mayContain excluded for every restriction that excludes the class; crossContact excluded for allergies only, with the notice for the others (pairs too: kosher passes chicken that shares a fryer with fish, with the notice); unknown excluded for every restriction; kosher fails chicken with fish sauce; "coriander" → cilantro; unmapped custom entry yields the notice; halal excludes pork and alcohol; kosher fails beef with cheese and beef with Worcestershire; "kosher" typed as custom equals the preset; "peanut allergy" → class `peanut`; vegetarian + parmesan passes with the rennet notice; `adaptable` naming a `base` ingredient fails lint.*
3. **Prior.** *07:30 Tuesday → ≥ 7 breakfast dishes in the top 10; the same instant in Tokyo and New York gives different slots; weekend brunch boost; recent-meal penalty; smaller penalty for favourites.*
4. **Likelihoods, update, EIG, stop, pacing.** *Two-dish toy case has EIG = 1 bit; identical likelihoods → 0; β = 0 "not sure" leaves the posterior unchanged; no axis repeats; stops at the cap.*
5. **Alternatives + reasons.** *No near-duplicates; disclosures present when a restriction is active.*
6. **Refinement**, then a first sim run.
7. **Instant mode.**
8. **Learning.** *Reset equals cold start; decay works; one rejection does not sink a cuisine.*
9. **Full sim gates.**
10. **Full catalogue** (drafted in parallel from stage 1) + coverage tests.
11. **P1 parser stub.**

## 9. Public API (what the app calls)

```swift
public struct Engine {
    public init(catalogue: Catalogue, config: EngineConfig = .default)
    public func startSession(context: SessionContext) -> Session   // restrictions, now, timeZone, region, history, seed
}
public struct Session {                       // value type; every step returns a new Session
    public var nextStep: Step                 // .ask(Question) | .recommend(Recommendation)
    public func answering(_ answer: Answer) -> Session
    public func undoing() -> Session?
    public func refining(_ op: Refinement) -> RefineResult
    public func recommendNow() -> Session     // instant mode, or "skip the rest"
}
public struct Recommendation {
    public let primary: DishPick              // dish, reason, searchTerms (with diet qualifier)
    public let alternatives: [DishPick]       // contrast line each; one flagged wildcard
    public let disclosures: [String]          // one per distinct active-preset disclosure, preset order, then customDisclosure (see Diet and allergen model)
    public let notices: [String]              // for the primary dish: restriction notices, cross-contact notices, adaptable notes, custom miss notices (see Diet and allergen model)
}
```

`Session` is `Sendable` and `Codable` so the app can restore a session after a relaunch.

## Risks

- **Allergen errors in the data** — the largest. Guards: derived classes, double-entry claims, sentinels, hidden-ingredient table, adversarial review, the standing wording.
- The simulator shares attributes with the engine, so it flatters the engine. A small human "think of a dish" test is needed in beta.
- "Light" and "cheap" mean different things to different people.
- Foundation on Linux differs on time zones: test both platforms.
- Dish names Yelp search cannot find: `availability` and the fallback term.
