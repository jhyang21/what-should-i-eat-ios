# Compile risk: design tokens

`Packages/WSIEKit/Sources/WSIEDesign/Tokens.generated.swift` was written on
Windows and has never been compiled. These are the calls I wrote from memory
and was not sure of. Line numbers are in the generated file; the matching
code lives in `scripts/gen_tokens.py`, so fix it there and regenerate.

When the `scaffold` branch merges, move these entries into
`docs/compile-risk.md` (section 2) and delete this file. Each entry goes once
CI proves it.

The target is built with Swift 6 language mode, iOS 26, and
`.defaultIsolation(MainActor.self)` (scaffold `Package.swift`).

## Calls

1. `Tokens.generated.swift:16` and every other type: `public nonisolated enum`
   and `public nonisolated struct`. `nonisolated` on a type declaration comes
   from SE-0449 (Swift 6.1). It is there because the target defaults to
   MainActor, and tokens are plain values that any code may read. If the
   compiler rejects it, drop `nonisolated` from the types and keep it on the
   two free functions; views run on the main actor anyway.
2. `Tokens.generated.swift:406-410`: `Color(uiColor: UIColor { traits in ... })`.
   The trailing-closure form of `UIColor(dynamicProvider:)` compiles in Relora's
   `Palette.swift`, but there it is not inside a MainActor-default module. Under
   Swift 6, if the closure were inferred as MainActor-isolated, UIKit calling
   it off the main thread would trap at run time. The helper is `nonisolated`
   so the closure is too. If the compiler says the closure must be `@Sendable`,
   add `@Sendable in`; it captures only two `UInt32`s.
3. `Tokens.generated.swift:216`: `Font.custom(_:size:relativeTo:)` with a
   `Font.TextStyle`. iOS 14+. This is the call that makes the bundled faces
   scale with Dynamic Type; never swap it for the two-argument form.
4. `Tokens.generated.swift:221-234`: the `Font.TextStyle` case names
   (`largeTitle`, `title`, `title2`, `title3`, `headline`, `subheadline`,
   `body`, `callout`, `footnote`, `caption`, `caption2`). I believe the list is
   complete; Xcode will flag an exhaustiveness error if a newer SDK adds one
   (only `extraLargeTitle` on visionOS, which is unavailable on iOS).
5. `Tokens.generated.swift:333`: `Animation.spring(duration:bounce:)`. iOS 17+.
   The full signature also has `blendDuration:` with a default.
6. `Tokens.generated.swift:297`: `WSIEShadowStyle: Sendable, Hashable` holding
   a `Color`. `Color` is `Sendable` and `Hashable` in current SDKs; if
   `Hashable` fails, drop it from the struct.
7. `Tokens.generated.swift:371`: `WSIEHapticEvent: String, ..., CaseIterable`
   with `nonisolated`. Under MainActor default isolation, a conformance on a
   type that is not `nonisolated` would become a main-actor-isolated
   conformance (SE-0470) and fail in `Sendable` generic code. That is the
   second reason for item 1.

## Runtime risks the compiler will not catch

8. **Font names.** `Font.custom` falls back to the system font with no error
   when the PostScript name is not registered. The four names are
   `BricolageGrotesque-Regular`, `BricolageGrotesque-Medium`,
   `BricolageGrotesque-Bold` and `BricolageGrotesqueDisplay-Bold`, checked
   with fontTools on the files in `design/fonts/`. The app must list the four
   `.ttf` files under `UIAppFonts` in `Info.plist` (a Swift package cannot
   register fonts for the app). Add a debug-only check at launch that
   `UIFont(name:size:)` returns non-nil for each of `WSIEFontFace.all`, and a
   UI-test screenshot of the type scale.
9. **Line height.** `lineSpacing` values come from the font's `hhea` ascender,
   descender and line gap, which I believe is what CoreText uses for line
   height. If text looks too loose or too tight in the screenshot tour, the
   cause is this guess; compare one paragraph against the mockup.
10. **Tracking and line spacing are fixed points.** They do not scale with
    Dynamic Type. That is fine for the small values here (largest is 1 pt);
    a view that wants exact scaling can wrap them in `@ScaledMetric`.
11. **Glyph SVGs.** `design/glyphs/` SVGs are meant for an asset catalog with
    "Preserve Vector Data" on. They use only `path`, `circle`, `ellipse`,
    `rect`, `g`, `transform`, `fill-opacity`, `opacity` and strokes with round
    caps. Asset-catalog SVG import does not support every SVG feature; group
    `opacity` is the one I am least sure renders the same. If it does not, the
    build script can bake opacity into each fill.
12. **Bold Text.** I believe a face loaded with `Font.custom` does not get
    heavier when the user turns on Bold Text, unlike the system font.
    `DesignDoc.md` section 9 has WSIEDesign read
    `@Environment(\.legibilityWeight)` and swap to the next heavier face. If
    `Font.custom` does follow Bold Text, the swap would double up; check one
    screenshot with Bold Text on before building the swap.
