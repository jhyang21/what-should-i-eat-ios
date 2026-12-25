import Foundation

/// What the screenshot tour does with the findings of one accessibility
/// audit type. The policy is data in `AuditPolicy.types`, keyed by the
/// type's name; `UITests/ScreenshotTour.swift` maps each name to its
/// `XCUIAccessibilityAuditType` (DesignDoc.md, section 9).
public enum AuditRule: Sendable, Equatable {
    /// Every finding fails the tour.
    case failing
    /// A finding fails unless `UITests/AuditBaseline.json` lists it for the
    /// state and configuration. A listed finding the state no longer shows
    /// is stale and fails too, so the list only shrinks by hand.
    case ratcheted(AuditExemption)
    /// As `.ratcheted`, except on capped text (`AuditPolicy.lineLimited`,
    /// at default text sizes; `.wsieLineLimit` lifts the cap at
    /// accessibility sizes): there a finding fails unless an
    /// `AuditWaivers.json` entry names the element.
    case ratchetedUnlessCapped(AuditExemption)

    var exemption: AuditExemption? {
        switch self {
        case .failing: nil
        case .ratcheted(let exemption), .ratchetedUnlessCapped(let exemption): exemption
        }
    }
}

/// Why an audit type is checked against a baseline instead of failing on
/// every finding, what gates the same risk as well, and when it goes back
/// to failing.
public struct AuditExemption: Sendable, Equatable {
    public let reason: String
    /// The checks that fail besides the baseline.
    public let gate: String
    public let owner: String
    public let removeWhen: String
    /// The Xcode whose audit showed the behavior in `reason`. The design lint
    /// fails when `.github/macos.env` names another XCODE_VERSION, and the
    /// tour fails when it runs on another Xcode, until someone reruns the
    /// probe there and updates this.
    public let probedOnXcode: String
}

/// One audit type and its rule.
public struct AuditTypePolicy: Sendable {
    public let name: String
    public let rule: AuditRule
    /// True when a finding depends on what lies behind the element where the
    /// audit measured it. The audit scrolls the page before it measures, and
    /// in screenshots run 49000989956 it measured 30 of 34 new contrast
    /// findings under the status bar or at the window's bottom edge ('Lotus
    /// Thai' at y 2.7, under the clock). Such a finding is judged on the
    /// spot only when the frame the audit reports shows whole in the clear
    /// part; otherwise it is owed like a finding on an element the screen
    /// does not show whole (DesignDoc.md, section 9). Owner: design module.
    /// Removal rule: DesignDoc.md, section 9.
    public let judgedWhereMeasured: Bool

    init(name: String, rule: AuditRule, judgedWhereMeasured: Bool = false) {
        self.name = name
        self.rule = rule
        self.judgedWhereMeasured = judgedWhereMeasured
    }
}

/// Two colour tokens a component draws one on the other, with the contrast
/// ratio its PNG measured in each appearance. The design lint computes the
/// ratio again from `design/tokens.json` (WCAG relative luminance) and fails
/// when it is under the bar or is not the one stated here.
public struct MeasuredPair: Sendable {
    /// What WCAG 2.2 asks of the pair: 4.5:1 for text and 3:1 for large text
    /// (SC 1.4.3), 3:1 for a control's edge (SC 1.4.11).
    public enum Bar: Sendable {
        case text, largeText, ui
    }

    public let foreground: String
    public let background: String
    public let bar: Bar
    /// Nil in an appearance the rule does not cover.
    public let light: Double?
    public let dark: Double?

    init(foreground: String, background: String, bar: Bar, light: Double? = nil, dark: Double? = nil) {
        self.foreground = foreground
        self.background = background
        self.bar = bar
        self.light = light
        self.dark = dark
    }
}

/// A finding the tour accepts on every state, keyed on the component that
/// draws it rather than on a state: one audit type, on one element type,
/// whose accessibility identifier is `identifierPrefix` or starts with it
/// and a dot, in the configurations listed. Any other finding on the same
/// screen is judged as before. The finding names the element, not the
/// colours it measured, so the rule states the pairs the component draws
/// (`measured`) and the design lint keeps them over their bars; neither sees
/// a component that starts to draw another pair (DesignDoc.md, section 9). The tour writes how many findings each rule
/// accepted to `components.txt`.
public struct AcceptedComponentFinding: Sendable {
    /// What the tour's reports call it.
    public let name: String
    /// An `AuditPolicy.types` name whose rule is ratcheted.
    public let type: String
    /// `AuditElementKey.element`, "button".
    public let element: String
    /// A copy of the component's identifier prefix, which this target does
    /// not import; the design lint checks the two match.
    public let identifierPrefix: String
    /// Tour configurations, light or dark. The design lint asks `measured`
    /// for a text ratio in each appearance they run in.
    public let configs: Set<String>
    public let measured: [MeasuredPair]
    public let reason: String
    public let owner: String
    public let removeWhen: String

    /// True when the rule accepts a finding of `type` on `element`; the
    /// ledger keeps only the rules for its configuration.
    public func accepts(_ element: AuditElementKey, type: String) -> Bool {
        type == self.type && element.element == self.element
            && (element.identifier == identifierPrefix || element.identifier.hasPrefix(identifierPrefix + "."))
    }
}

/// The domain and code of the error an audit call ended with, read from the
/// `NSError` the call throws.
public struct AuditCallError: Equatable, Sendable {
    public let domain: String
    public let code: Int

    public init(domain: String, code: Int) {
        self.domain = domain
        self.code = code
    }

    /// The call ran past XCTest's time limit: the calls that did not run in
    /// screenshots runs 49098849350 (all five) and 49104220515 threw `Error
    /// Domain=com.apple.xcode.xctest.accessibilityAudit Code=-56 "Audit
    /// failed to complete in time"`. Only this error can match an
    /// `AuditTimeout`. Probed on Xcode 27.2, like the timeouts.
    public static let timeLimit = AuditCallError(domain: "com.apple.xcode.xctest.accessibilityAudit", code: -56)
}

/// An audit call that may end without running (`AuditCallError.timeLimit`)
/// on any screen of one state: the tour reports such a call instead of
/// failing, and a call that runs there is never a fault. Every other call
/// that does not run fails the tour. The floor is in `contact_sheet.py`:
/// across the configurations of one run, each screen of the state must run
/// the call in at least one configuration that has the screen, or the run
/// fails (DesignDoc.md, section 9).
public struct AuditTimeout: Sendable {
    /// A `TourState` name.
    public let state: String
    /// An `AuditPolicy.types` name.
    public let type: String
    /// Tour configurations where the call may end without running.
    public let configs: Set<String>
    /// Screens where the call has not run in any run so far, whatever the
    /// load; the floor does not count them.
    public let knownNonRuns: [KnownNonRun]
    public let reason: String
    public let owner: String
    public let removeWhen: String
    public let probedOnXcode: String
}

/// A screen of an `AuditTimeout`'s state, in one configuration, whose call
/// has not run in any run so far, whatever the load. The floor in
/// `contact_sheet.py` does not count it; the run summary lists it every run
/// as not judged by the audit, with the text contrast measured by hand from
/// its PNG, and reports a run where its call runs, so the list can shrink.
/// A non-run on any other screen of the state still falls under the floor.
/// Owner: design module maintainer. Removal: a probe finds the cause and the
/// page or the tour changes, or two full screenshot runs in a row run the
/// call on the screen (DesignDoc.md, section 9).
public struct KnownNonRun: Sendable {
    public let config: String
    /// The PNG stem, `<state>-<nn>`.
    public let screen: String
    /// The screenshots run whose PNG was measured.
    public let measuredInRun: String
    /// Every text shown whole below the status bar, its glyph pixels against
    /// the commonest colour of its frame.
    public let measured: String
}

public enum AuditPolicy {
    /// One audit call per type, in this order. A single `.all` call ran past
    /// XCTest's time limit ("Audit failed to complete in time") on
    /// gallery-places-02 in three of four configurations, retry included
    /// (screenshots run 48714540114); type by type, every call on that page
    /// ended in under 6 s in all four (run 48719310864).
    public static let types: [AuditTypePolicy] = [
        AuditTypePolicy(name: "contrast", rule: .ratcheted(AuditExemption(
            reason: """
                This audit samples pixels at a scroll position it picks and flags pairs we compute at \
                7 to 15:1 (screenshots runs 48708700729 and 48714540114). Its findings repeat run to \
                run once labels are compared without case (runs 48758382196 and 48764898174: 107 \
                findings each, all shared), so a baseline can hold them.
                """,
            gate: """
                gen_tokens.py --check on every declared color pair (text 4.5:1, edges and marks 3:1); \
                the design lint fails a view that draws an undeclared pair.
                """,
            owner: "design module",
            removeWhen: """
                a probe on a newer Xcode shows no contrast finding on a pair our math passes; then the \
                type fails on every finding and its baseline entries go
                """,
            probedOnXcode: "27.2"
        )), judgedWhereMeasured: true),
        AuditTypePolicy(name: "elementDetection", rule: .failing),
        AuditTypePolicy(name: "hitRegion", rule: .failing),
        AuditTypePolicy(name: "sufficientElementDescription", rule: .failing),
        AuditTypePolicy(name: "dynamicType", rule: .failing),
        AuditTypePolicy(name: "textClipped", rule: .ratchetedUnlessCapped(AuditExemption(
            reason: """
                The audit predicts clipping at larger sizes; the tour measures it. It flags uncapped \
                text that wraps in full at AX3 and fits its frame at default sizes (shaped widths \
                equal the frames). Probe in screenshots run 48734451280: the same eyebrow string is \
                flagged in any position, in the system font, and as its own element, and clears with \
                tracking or uppercase off, while other strings in the same style are not flagged. \
                Every element flagged in run 48723806209 has nonzero tracking, but most tracked text \
                is not flagged.
                """,
            gate: """
                the AX3 configuration of this tour; the design lint refusing .lineLimit, \
                .truncationMode and fixed heights on text containers.
                """,
            owner: "design module",
            removeWhen: """
                a probe on a newer Xcode shows no finding on uncapped text that the PNGs show whole
                """,
            probedOnXcode: "27.2"
        ))),
        AuditTypePolicy(name: "trait", rule: .failing),
    ]

    /// Identifiers of the elements `.wsieLineLimit` caps at default text
    /// sizes: a copy of `WSIELineLimitID` in WSIEDesign, which this target
    /// does not import. The design lint checks that the two match.
    public static let lineLimited: Set<String> = ["place.row.meta", "place.row.name"]

    /// Calls the tour reports, rather than fails, when they do not run.
    /// An entry covers every screen of its state; its reason gives the
    /// cause, the runner's load or the page.
    public static let timeouts: [AuditTimeout] = [
        AuditTimeout(
            state: "gallery-places",
            type: "contrast",
            configs: ["large-light", "large-dark", "small-default", "small-ax3"],
            knownNonRuns: [],
            reason: """
                The contrast call ends with "Audit failed to complete in time" (Code=-56) on screens that \
                change from run to run: on gallery-places-02 in three configurations of runs 48758382196 \
                and 48764898174, and run 49195459523 ran it there in all three. The runners are loaded \
                far past their 3 CPUs: the pre-tour checks of run 49195618368 read load averages of 323 \
                to 561 with 69 to 77 MB free. That load was on every configuration's runner, so the entry \
                names small-ax3 too, though no run has yet timed out there on this state.
                """,
            owner: "design module maintainer",
            removeWhen: """
                the cause of the runners' load is found and fixed, or two full screenshot runs in a row \
                end with no audit call that did not run
                """,
            probedOnXcode: "27.2"
        ),
        AuditTimeout(
            state: "gallery-longPlaces",
            type: "contrast",
            configs: ["large-light", "large-dark", "small-default", "small-ax3"],
            knownNonRuns: [
                KnownNonRun(config: "large-light", screen: "gallery-longPlaces-02", measuredInRun: "49211831478",
                            measured: "26 texts; lowest 6.12:1, row meta and review count, #665848 on #F7F1E6; names 15.06:1; numbers 16.53:1"),
                KnownNonRun(config: "large-dark", screen: "gallery-longPlaces-02", measuredInRun: "49211831478",
                            measured: "26 texts; lowest 8.86:1, row meta and review count, #C4B4A0 on #1C1611; names and numbers 15.57:1"),
                KnownNonRun(config: "small-default", screen: "gallery-longPlaces-04", measuredInRun: "49211831478",
                            measured: "24 texts; lowest 6.12:1, row meta and review count, #665848 on #F7F1E6; names 15.06:1; numbers 16.53:1"),
                KnownNonRun(config: "small-default", screen: "gallery-longPlaces-07", measuredInRun: "49211831478",
                            measured: "21 texts; lowest 6.12:1, row meta and review count, #665848 on #F7F1E6; names 15.06:1; numbers 16.53:1"),
                KnownNonRun(config: "small-ax3", screen: "gallery-longPlaces-17", measuredInRun: "49211831478",
                            measured: "6 texts; lowest 6.12:1, row meta and review count, #665848 on #F7F1E6; names 15.06:1; numbers 16.53:1"),
            ],
            reason: """
                The contrast call ends with "Audit failed to complete in time" (Code=-56) on the same \
                screens run after run, whatever the load: on gallery-longPlaces-02 in both large \
                configurations of runs 48856966432, 49000989956, 49080437047 and 49160420573, and, since \
                the page grew from 5 to 7 screens at default sizes, on screens 4 and 7 in small-default \
                and 17 in small-ax3 of runs 49195459523 and 49211831478, at a one-minute load of 26 and \
                23 on screens 4 and 7. Every other contrast call on the page in run 49211831478 ran in \
                1.6 s or less. So the page, not the runner, decides: something on those screens, not \
                yet found, keeps the call past its limit. The page is the tour's longest: as many rows \
                as the service returns, 6 or 7 screens at default sizes and 21 at AX3, each audited by \
                every type. Those screens are the known non-runs; their text, measured by hand from the \
                PNGs of run 49211831478, passes 4.5:1 everywhere: lowest 6.12:1 in light and 8.86:1 in \
                dark, the row meta and review count. The runner image matters too: on xcode-27-arm64 \
                20261123.0387.2 the call ran on gallery-longPlaces-04 in small-ax3 (run 49476728481), as \
                in the 20 earlier small-ax3 runs checked; on 20261216.0451.1 both calls there, retry included, hit \
                the limit in both attempts of run 50986232940.
                """,
            owner: "design module maintainer",
            removeWhen: """
                a probe finds what on those screens keeps the contrast call past its limit and the page \
                or the tour changes so the call runs there, or two full screenshot runs in a row run \
                every contrast call on the page
                """,
            probedOnXcode: "27.2"
        ),
    ]

    /// Findings accepted on every state (`AcceptedComponentFinding`).
    public static let acceptedComponents: [AcceptedComponentFinding] = [primaryOutline, plateTitle]

    /// The identifier WSIEPrimaryButton gives a button its caller names
    /// `id` (`WSIEPrimaryID.identifier`, in WSIEDesign, which the UI tests
    /// cannot import). UI tests build a primary button's id here: the design
    /// lint refuses a "wsie.primary" literal in UITests/ and checks this
    /// prefix against `WSIEPrimaryID.prefix`.
    public static func primaryID(_ id: String) -> String {
        "\(primaryOutline.identifierPrefix).\(id)"
    }

    static let primaryOutline = AcceptedComponentFinding(
        name: "primary button outline",
        type: "contrast",
        element: "button",
        identifierPrefix: "wsie.primary",
        configs: ["large-light", "small-default", "small-ax3"],
        measured: [
            MeasuredPair(foreground: "onAccent", background: "accentFill", bar: .text, light: 9.36),
            MeasuredPair(foreground: "accentEdge", background: "accentFill", bar: .ui, light: 3.82),
        ],
        reason: """
            Light mode draws a 2 pt accentEdge stroke inside the primary button's edge, (122, 82, 10) \
            at 3.82:1 in run 49227346650: a UI pair that meets 3:1 against the page and both fills \
            (contrastEdges in tokens.json). The label, onAccent on accentFill, is 9.36:1 in both modes \
            (design/contrast.md). The audit flagged the button in large-light and small-default on \
            every state that showed a large primary in that run, and in small-ax3 on gallery-questions; \
            dark mode draws no stroke and gave no finding.
            """,
        owner: "design module",
        removeWhen: """
            accentEdge reaches 4.5:1 against the page and both fills, or a probe on a newer Xcode shows \
            the audit no longer flags a UI pair that meets 3:1; then any finding on a primary button is \
            judged by the baseline again
            """
    )

    static let plateTitle = AcceptedComponentFinding(
        name: "plate button title",
        type: "contrast",
        element: "staticText",
        identifierPrefix: "wsie.plate",
        configs: ["large-light", "large-dark", "small-default", "small-ax3"],
        measured: [
            MeasuredPair(foreground: "textPrimary", background: "background", bar: .text, light: 15.06, dark: 15.57),
        ],
        reason: """
            The title is textPrimary on the bare page. In the PNGs of screenshots run 49464321026 \
            (gallery-buttons, all four configurations) it is drawn whole at 15.06:1 in light and 15.57:1 \
            in dark, and the plate art ends 31.7 pt or more above it. The frame the audit gives the title \
            is the whole button's, art included, and the art against the page is 1.12:1 (white plate) and \
            1.27:1 (tan circle) in light and 1.39:1 in dark. The art holds no text, so the \
            low ratio in the frame is not the title's.
            """,
        owner: "design module maintainer",
        removeWhen: """
            the title's element gets a frame of its own, clear of the art, or a probe on a newer Xcode \
            shows no contrast finding on the title; then any finding on it is judged by the baseline again
            """
    )

    /// Every audit type name, in call order.
    public static var typeNames: [String] { types.map(\.name) }

    /// One line per exemption or timeout probed on another Xcode than
    /// `running`, the Xcode the tour runs on (`xcodebuild -version`).
    public static func xcodeProblems(
        running: String,
        types: [AuditTypePolicy] = types,
        timeouts: [AuditTimeout] = timeouts
    ) -> [String] {
        var problems: [String] = []
        for type in types {
            if let exemption = type.rule.exemption, exemption.probedOnXcode != running {
                problems.append("""
                    AuditPolicy: the \(type.name) exemption was probed on Xcode \(exemption.probedOnXcode), \
                    but the tour runs on \(running); rerun its probe there and update reason and probedOnXcode
                    """)
            }
        }
        for timeout in timeouts where timeout.probedOnXcode != running {
            problems.append("""
                AuditPolicy: the \(timeout.type) timeout on \(timeout.state) was probed on Xcode \
                \(timeout.probedOnXcode), but the tour runs on \(running); rerun it there and update it
                """)
        }
        return problems
    }
}
