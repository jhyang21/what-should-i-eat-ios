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

## 2. WSIEDesign, the gallery and the screenshot tour (Phase 6; not compiled yet)

The module builds in Swift 6 mode with `.defaultIsolation(MainActor.self)`.
Pure value types are marked `nonisolated` (SE-0449) so tests and any actor
can use them. For generated files, fix `scripts/gen_tokens.py` or
`scripts/gen_glyph_assets.py` and regenerate; never hand-edit.

### Tokens (`Tokens.generated.swift`)

1. `:16` and every token type — `public nonisolated enum` / `struct`
   (SE-0449, Swift 6.1). If rejected, drop `nonisolated` from the types and
   keep it on the free functions.
2. `:474` — `Color(uiColor: UIColor { traits in ... })`, the trailing-closure
   form of `UIColor(dynamicProvider:)`, inside a `nonisolated` helper so the
   closure is not inferred MainActor (UIKit may call it off the main
   thread). If the compiler wants `@Sendable in`, add it; it captures two
   `UInt32`s.
3. `Typography.swift:36` — `Font.custom(_:size:relativeTo:)` with
   a `Font.TextStyle`, the call that makes the bundled faces scale with
   Dynamic Type.
4. `:243-256` — the `Font.TextStyle` case list (`largeTitle` … `caption2`).
5. `:360` — `Animation.spring(duration:bounce:)` (iOS 17).
6. `:324` — `WSIEShadowStyle: Sendable, Hashable` holding a `Color`.
7. `:438` — `WSIEHapticEvent: CaseIterable` on a `nonisolated` enum, so the
   conformance is not main-actor-isolated.

### Views and modifiers

8. `Motion.swift:13` — `WSIEReduceMotion`, a `@propertyWrapper` that
   conforms to `DynamicProperty` and holds an `@Environment`. SwiftUI
   updates environment values nested in a dynamic property; if the wrapper
   reads a stale value, the tour's Reduce Motion screens will show it. If
   the conformance errors on isolation, mark the wrapper `@MainActor`.
9. `Motion.swift:167-210` — the `Transition` protocol (iOS 17):
   `body(content:phase:)`, `TransitionPhase` cases `.willAppear`,
   `.identity`, `.didDisappear` (the switch at `:168` must be exhaustive),
   and `extension Transition where Self == ...` static members for
   `.transition(.wsieDishReveal)`.
10. `Haptics.swift:20-31, :90` — `SensoryFeedback.impact(weight:intensity:)`,
    `.impact(flexibility:intensity:)`, `.selection`, `.success`,
    `.warning`, `.error`, and `.sensoryFeedback(_:trigger:)` (iOS 17).
    `@Observable` class at `:55`, read with
    `@Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?`
    (`RevealTimeline.swift:174`), the optional form that is nil with no
    host.
11. `AdaptiveLayout.swift:85-126` — a `nonisolated` struct conforming to
    `Layout`. If the compiler says the conformance crosses isolation, drop
    `nonisolated` from `WSIEFlowLayout` (the solver stays pure).
    `Components/Chips.swift:77` calls `WSIEFlowLayout() { ... }`, the
    `callAsFunction` form of a `Layout`.
12. `AdaptiveLayout.swift:11` — `DynamicTypeSize.isAccessibilitySize`;
    `:48-49` — `AnyLayout(VStackLayout(...))` / `AnyLayout(HStackLayout(...))`.
13. `Components/States.swift:98-101` — `ViewThatFits(in: .vertical)` and
    `.scrollBounceBehavior(.basedOnSize)`; `:105` —
    `UnevenRoundedRectangle(topLeadingRadius:topTrailingRadius:style:)` as
    a `background(_:in:)` shape; `:129-130` — `.presentationCornerRadius`
    and `.presentationBackground` (iOS 16.4); `:164` —
    `.safeAreaInset(edge: .bottom, spacing: 0)`.
14. `Components/Diet.swift:49` — `Text` interpolation of a styled `Text`
    (`Text("\(Text(subject).wsieStressed(...)) \(tail)")`). If the
    `LocalizedStringKey` interpolation rejects it, concatenate with `+`.
    `Typography.swift:44` — `wsieStressed` returns `Text`, so it relies on
    `Text.font(_:)` returning `Text`, not `some View`.
15. `Components/PressStyle.swift:8-46` — `ButtonStyle.makeBody` passing
    `configuration.label` into another view; `:105` — a `private
    nonisolated struct ... : EnvironmentKey` with a `static let
    defaultValue`.
16. `Components/Places.swift:90-96` — a `nonisolated` struct holding an
    `@escaping @MainActor () -> Void`; it is not `Sendable` and does not
    need to be.
17. `DishGlyph.swift:122` — `Image(_:bundle: .module)` for asset-catalog
    images in a package. `Package.swift:64` — `.process("Resources")` must
    compile `Glyphs.xcassets` into the package bundle. If the images are
    blank, check that the bundle has `Assets.car`.
18. `Gallery/ComponentGallery.swift:81, :120, :135` — `@ViewBuilder let
    content: Content` stored properties, with the memberwise init taking a
    trailing closure.
19. `Gallery/ComponentGallery.swift:24, :38, :50` —
    `.toolbar(.hidden, for: .navigationBar)`, `NavigationLink(value:)` and
    `.navigationDestination(for:)`.
20. `Gallery/GalleryPages.swift:24` — `UIFont(name:size:)` for the font
    check; `:310` and `RevealTimeline.swift:177-182` — `.task(id:)` with
    `Task.sleep(for: .seconds(...))`.
21. `App/RootView.swift:10-20` and every `Gallery/*.swift` file — the
    gallery sits under `#if DEBUG`. This needs Xcode to define `DEBUG` for
    the WSIEKit package targets in the Debug configuration (SwiftPM does
    for `swift build -c debug`; Xcode should pass the same for local
    packages). If it does not, the gallery is missing from Debug and the
    tour fails at once. `build-for-testing` builds Debug by default. The
    `ci.yml` step "Release build has no gallery" proves the Release side:
    it builds Release and searches the app for gallery type names, which
    Swift keeps in the binary as type metadata; it first checks the Debug
    app does contain them, so the search cannot pass by never matching.

### Screenshot tour

22. `UITests/ScreenshotTour.swift:116` —
    `XCUIApplication.performAccessibilityAudit(for: .all) { issue in ... }`
    (Xcode 15 / iOS 17), the handler returning `false` so every issue
    fails; `issue.element`, `compactDescription`, `detailedDescription`.
23. `UITests/ScreenshotTour.swift:102` —
    `press(forDuration:thenDragTo:withVelocity:thenHoldForDuration:)` with
    `.slow`.
24. `UITests/ScreenshotTour.swift:33` — settings arrive as `TEST_RUNNER_`
    prefixed variables on `xcodebuild test-without-building`
    (`scripts/screenshots/run_tour.sh`), which strips the prefix.
    `run_tour.sh` fails if no PNG arrives, so a lost variable shows as an
    error, not a green skip.
25. `UITests/ScreenshotTour.swift:134` — the test runner writes PNGs to a
    host path. Simulator processes can write to the Mac's file system; if
    they cannot on the runner, the same screenshots are in the result
    bundle as `keepAlways` attachments (`:88-90`; `xcrun xcresulttool
    export attachments`).
26. `UITests/ScreenshotTour.swift:43` — `-UIPreferredContentSizeCategoryName
    UICTContentSizeCategoryAccessibilityXL` as a launch argument sets AX3
    for the app under test.
27. `scripts/screenshots/pick_simulator.py:25` — reads screen size from each
    device type's `Contents/Resources/profile.plist` or
    `capabilities.plist`, searching at any depth for main screen width,
    height and scale keys in any spelling, and joins devices to types by
    `deviceTypeIdentifier` in `simctl list -j`. The first CI run showed
    `profile.plist` on the current Xcode has no `mainScreen*` keys. If no
    key is found, the script stops and prints the keys it did see.
28. `.github/workflows/screenshots.yml` — `simctl bootstatus -b`,
    `simctl status_bar <udid> override ...`; `run_tour.sh` —
    `simctl ui <udid> appearance`.

### Runtime checks the compiler will not make

29. **Font names.** `Font.custom` falls back to the system font silently.
    The four PostScript names (`WSIEFontFace.all`) were read with fontTools
    from `design/fonts/`. `App/Info.plist:25-31` lists the files under
    `UIAppFonts`; `project.yml` copies them as resources. The gallery type
    page reports whether `UIFont(name:size:)` finds each face, and the tour
    fails otherwise (`UITests/TourRegistry.swift:49`,
    `TourChecks.fontsLoaded`).
30. **Line height.** `lineSpacing` comes from each font's `hhea` metrics.
    If text looks too loose or tight in the tour, compare one paragraph
    against `design/directions/a/`.
31. **Tracking and line spacing are fixed points** and do not scale with
    Dynamic Type. The largest is 1 pt.
32. **Glyph SVGs.** Asset-catalog SVG import with "Preserve Vector Data"
    may not support group `opacity`. If a glyph renders wrong on the
    gallery glyph page, bake opacity into fills in `design/glyphs/`.
33. **Bold Text.** `WSIEBoldText` (`Typography.swift:51`) swaps each face
    one step heavier when `legibilityWeight == .bold`, on the belief that
    `Font.custom` does not follow Bold Text by itself. Check one tour run
    with Bold Text on; if the text doubles in weight, remove the swap.
