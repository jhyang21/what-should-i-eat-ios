# Compile risk — things written from memory

This repo is authored on Windows with no Xcode. Every SDK call, manifest
API or build setting written from memory gets an entry here (file:line).
Delete an entry once CI proves it compiles or runs. Work top to bottom when
a run fails; fix every error from one run in one commit.

## 0. Get it building

```sh
xcodegen generate
cp Config/Secrets.example.xcconfig Config/Secrets.xcconfig
```

Fix errors package-first, in dependency order: DishCatalogue → DishEngine →
WSIEData → WSIEServices → WSIEDesign → WSIEFeatures → app target → tests.
CI uploads a `diagnostics` artifact on every macOS run
(`gh run download <id> -n diagnostics`): xcresult build and test summaries
plus the raw xcodebuild logs.

## Runner and Xcode

`.github/macos.env` is the one place that picks the macOS runner and Xcode
for every workflow: `MACOS_RUNNER=xcode-27`, `XCODE_VERSION=27.2` (exact).
`macos-target.yml` reads the runner label for `ci.yml`, `screenshots.yml`
and `testflight.yml`;
`scripts/ci/select-xcode.sh` reads the Xcode values on the runner. The
deployment target stays iOS 26.0.

The fallback (`macos-26` + newest Xcode 26.x, at least 26.4), its owner and
the condition for switching are written in `.github/macos.env`. That path
ran green in run 48609165407 (Xcode 26.6). A queued `xcode-27` job that gets
no runner is cancelled by GitHub after 15 minutes ("not acquired by Runner
of type hosted"); rerun the failed job once before switching.

## Proven by CI

The scaffold's manifest (`.iOS(.v26)`, `.defaultIsolation(MainActor.self)`,
`swiftLanguageModes`, executables in the `WSIEKit-Package` scheme), GRDB
7.11.1, the app-hosted Swift Testing bundle, the UI launch test, the
privacy-manifest check, Xcode selection, simulator discovery and
`xcresulttool` first ran green in run 48609165407 (`macos-26`, Xcode 26.6)
and on `xcode-27` in run 48617825932 (Xcode 27.2 build 27B52, iPhone 18 Pro
on iOS 27.2, no Swift warnings). No open entries there.

## 1. TestFlight path (not run yet; signing secrets are not set)

1. `project.yml:58` — `PROVISIONING_PROFILE_SPECIFIER: match AppStore
   com.immform.whatshouldieat` (Release only) must match the profile name
   match mints.
2. `Fastfile:42` — `build_app` export mapping via
   `ENV["sigh_<bundle id>_appstore_profile-name"]`.
3. `Fastfile:24` — match is read-only unless `MATCH_CREATE_PROFILE` is
   `"true"` (`testflight.yml:82`, from the `create_profile` input). The
   first run needs `create_profile=true`.
4. `testflight.yml:60` — the `://` → `:/$()/` escape; confirm the value
   that lands in `Bundle.main` under `SupabaseURL` (`Info.plist:36`).
5. `Gemfile.lock` — locked on Windows with `arm64-darwin` and
   `x86_64-darwin` added (fastlane 2.242.0, bundler 4.0.6). Every locked gem
   allows Ruby 3.3, but no macOS `bundle install` has used it yet.

## 2. WSIEDesign, the gallery and the screenshot tour (Phase 6)

Compiled in CI run 48661784130 (Xcode 27.2, no Swift warnings): WSIEDesign
under Swift 6 with `.defaultIsolation(MainActor.self)` and `nonisolated`
value types, the generated tokens, the components, the gallery, the tour
and their tests (40 Swift Testing tests). The same run proved the
Debug-only gallery: the Debug app holds gallery type names and the Release
app holds none. Run 48665437270 proved the simulator pick (screen size
from the device-type plists), `simctl bootstatus`, `status_bar` and
`ui appearance`, and that `TEST_RUNNER_WSIE_TOUR_*` variables reach the
tour. The entries left are behavior the compiler cannot check; the tour
proves or disproves each one.

### Screenshot tour

1. `UITests/ScreenshotTour.swift:118` — `performAccessibilityAudit(for:
   .all)` with a handler returning `false`, so every issue fails the state.
2. `UITests/ScreenshotTour.swift:104` —
   `press(forDuration:thenDragTo:withVelocity:thenHoldForDuration:)` with
   `.slow`: screens should overlap, not skip content.
3. `UITests/ScreenshotTour.swift:136` — the test runner writes PNGs to a
   host path. If the runner blocks it, read the result bundle's
   `keepAlways` attachments in `contact_sheet.py` instead and remove the
   host-path route.
4. `UITests/ScreenshotTour.swift:43` — `-UIPreferredContentSizeCategoryName
   UICTContentSizeCategoryAccessibilityXL` as a launch argument sets AX3
   for the app under test.

### Views

5. `Motion.swift:13` — `WSIEReduceMotion` holds an `@Environment` inside a
   `DynamicProperty`; if it reads a stale value, the Reduce Motion screens
   show it.
6. `DishGlyph.swift:122` — `Image(_:bundle: .module)`. If glyphs are blank
   in the tour, check that the package bundle has `Assets.car`.

### Runtime checks the compiler will not make

7. **Font names.** `Font.custom` falls back to the system font silently.
   The four PostScript names (`WSIEFontFace.all`) were read with fontTools
   from `design/fonts/`. `App/Info.plist:25-31` lists the files under
   `UIAppFonts`; `project.yml` copies them as resources. The gallery type
   page reports whether `UIFont(name:size:)` finds each face, and the tour
   fails otherwise (`UITests/TourRegistry.swift:49`,
   `TourChecks.fontsLoaded`).
8. **Line height.** `lineSpacing` comes from each font's `hhea` metrics.
   If text looks too loose or tight in the tour, compare one paragraph
   against `design/directions/a/`.
9. **Tracking and line spacing are fixed points** and do not scale with
   Dynamic Type. The largest is 1 pt.
10. **Glyph SVGs.** Asset-catalog SVG import with "Preserve Vector Data"
    may not support group `opacity`. If a glyph renders wrong on the
    gallery glyph page, bake opacity into fills in `design/glyphs/`.
11. **Bold Text.** `WSIEBoldText` (`Typography.swift:51`) swaps each face
    one step heavier when `legibilityWeight == .bold`, on the belief that
    `Font.custom` does not follow Bold Text by itself. Check one tour run
    with Bold Text on; if the text doubles in weight, remove the swap.
