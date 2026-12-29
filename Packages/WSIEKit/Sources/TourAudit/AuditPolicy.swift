import Foundation

/// What the screenshot tour does with the findings of one accessibility
/// audit type. The policy is data in `AuditPolicy.types`, keyed by the
/// type's name; `UITests/ScreenshotTour.swift` maps each name to its
/// `XCUIAccessibilityAuditType` (DesignDoc.md, section 9).
public enum AuditRule: Sendable, Equatable {
    /// Every finding fails the tour, except the ones
    /// `AuditPolicy.mapLegalLink` and `AuditPolicy.liveMap` accept.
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
    /// Thai' at y 2.7, under the clock). The tour tags each finding of the
    /// type `measured=whole` or `measured=outside`. The place does not decide
    /// whether the ledger judges a finding: one on an element its screen
    /// shows whole is judged, any other is owed unless two elements share its
    /// key, and a baseline or component verdict on one measured outside says
    /// so. Owner: design module. Removal rule: DesignDoc.md, section 9.
    public let judgedWhereMeasured: Bool

    init(name: String, rule: AuditRule, judgedWhereMeasured: Bool = false) {
        self.name = name
        self.rule = rule
        self.judgedWhereMeasured = judgedWhereMeasured
    }
}

/// A link of Apple's own that the tour accepts one type of finding on, on
/// every state: the finding must be on a link with this label, and the
/// audit's text must name this class. Any other finding of the type fails,
/// a link of ours with the same label included (DesignDoc.md, section 9).
struct AcceptedSystemLink: Sendable {
    /// An `AuditPolicy.types` name.
    let type: String
    /// `AuditElementKey.label`, so in lower case.
    let label: String
    let className: String
    let exemption: AuditExemption

    func accepts(_ finding: AuditFinding) -> Bool {
        guard finding.type == type, let element = finding.element else { return false }
        return element.element == "link" && element.label == label
            && finding.auditText.split { !$0.isLetter && !$0.isNumber && $0 != "_" }.contains { $0 == className }
    }
}

/// The one state that shows Apple's own map, where the audit may read a
/// street name off the tiles and report it with no element. A finding of
/// `type` that names no element is reported there; one that names an element
/// fails, and so does every finding with no element on any other state
/// (DesignDoc.md, section 9). The design lint checks the names and that no
/// other fixture shows Apple's map.
public struct AcceptedMapText: Sendable {
    /// A `TourState` name.
    let state: String
    /// The state with the same card and pins on a flat colour, where every
    /// finding fails.
    let twin: String
    /// An `AuditPolicy.types` name.
    let type: String
    let exemption: AuditExemption

    public func accepts(_ finding: AuditFinding, state: String) -> Bool {
        state == self.state && finding.type == type && finding.element == nil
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
    /// Screens where the call kept running out of time when they were
    /// listed, at any load; the floor lets one off only as `KnownNonRun`
    /// says.
    public let knownNonRuns: [KnownNonRun]
    public let reason: String
    public let owner: String
    public let removeWhen: String
    public let probedOnXcode: String
}

/// A screen of an `AuditTimeout`'s state, in one configuration, whose call
/// kept running out of time when it was listed, at any load. The floor in
/// `contact_sheet.py` lets the screen off only when its call ran out of time
/// in every configuration that has it, each listed here; the run summary
/// lists it every run as not judged by the audit, with the text contrast
/// measured by hand from its PNG, and reports a run where its first call
/// runs, so the list can shrink. A non-run on any other screen of the state
/// still falls under the floor. Owner: design module maintainer. Removal: a
/// probe finds the cause and the page or the tour changes so the first call
/// runs, or two full screenshot runs in a row either run the first call on
/// the screen or no longer have the screen. A call that ran only as a second
/// one (`AuditLedger.retry`) keeps the entry, and with it the timeout. In a
/// row means consecutive full runs of the page as it now stands, on any
/// branch; a run with a job whose simulator booted a second time does not
/// count as full; a later run of that same page, full or not, where the first
/// call times out on the screen breaks the row. Each entry goes by this rule
/// on its own, whatever its timeout's `removeWhen` says (DesignDoc.md,
/// section 9).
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

    /// The "Legal" link MapKit draws on every map.
    static let mapLegalLink = AcceptedSystemLink(
        type: "hitRegion",
        label: "legal",
        className: "MKAttributionLabel",
        exemption: AuditExemption(
            reason: """
                Apple requires this link on a map and draws it, 28.6 x 10.7 pt; it is not ours to resize \
                (screenshots run 52202490380, six findings on four Nearby states).
                """,
            gate: "every other hit region finding fails",
            owner: "design module",
            removeWhen: "a tour on a newer Xcode shows a map and no finding on the link",
            probedOnXcode: "27.2"
        )
    )

    /// Street names on Apple's map tiles.
    public static let liveMap = AcceptedMapText(
        state: "nearby-apple-map",
        twin: "nearby-apple",
        type: "elementDetection",
        exemption: AuditExemption(
            reason: """
                The audit reads text in the pixels and reports "SUTTER ST", a label Apple's tiles draw, as \
                inaccessible text with no element (probe, run 52255801288, large-light: 25 of 63 passes over \
                the card on Apple's map, 0 of 42 over the same card on a flat colour). It reads the label in \
                some passes and not in others with the label in the same place; the cause is not known. The \
                tiles are Apple's, so the label is not ours to describe.
                """,
            gate: """
                nearby-apple, the same card and pins on a flat colour, fails on every finding; so does a \
                finding here that names an element or is of another type
                """,
            owner: "tour maintainer",
            removeWhen: """
                Apple's audit stops reporting map labels, shown by three full tours in a row with none in \
                any configuration (KnownNonRun says what in a row means): both walks down the shipped \
                card in the probe reported one, so three tours with none are not chance
                """,
            probedOnXcode: "27.2"
        )
    )

    /// Identifiers of the elements `.wsieLineLimit` caps at default text
    /// sizes: a copy of `WSIELineLimitID` in WSIEDesign, which this target
    /// does not import. The design lint checks that the two match.
    public static let lineLimited: Set<String> = ["place.row.meta", "place.row.name"]

    /// Calls the tour reports, rather than fails, when they do not run.
    /// An entry covers every screen of its state; its reason gives the
    /// cause as far as it is known.
    public static let timeouts: [AuditTimeout] = [
        AuditTimeout(
            state: "gallery-places",
            type: "contrast",
            configs: ["large-light", "large-dark", "small-default", "small-ax3"],
            knownNonRuns: [],
            reason: """
                The contrast call ends with "Audit failed to complete in time" (Code=-56) on screens that \
                change as the page's layout changes. The counts are of the last contrast call on each \
                screen whose job's tour was at hand, in every state, of runs 49464321026, 51828957869, \
                51837877094 and 51852284315. A text is wholly under the status bar when its whole frame \
                lies between the top of the screen and the bar's lower edge, and partly under it when its \
                frame overlaps that strip without lying inside it. With a text wholly under the bar, 10 of \
                128 calls ran out of time; with one only partly under it, 3 of 423, all on one screen of \
                gallery-questions, a page since split; with none under it, 0 of 798. Two of the 10 are \
                gallery-places-06 in small-ax3, after a header, since deleted, moved from partly to wholly \
                under the bar; before the move the call took 0.6 s. The other 118 calls ran, so it takes \
                something more, not yet known. A later layout change can put a text there again, in any \
                configuration.
                """,
            owner: "design module maintainer",
            removeWhen: """
                the tour or the page keeps every text from resting wholly under the status bar, or two \
                full screenshot runs in a row (KnownNonRun says what that means) run every contrast call \
                on the page
                """,
            probedOnXcode: "27.2"
        ),
        AuditTimeout(
            state: "gallery-longPlaces",
            type: "contrast",
            configs: ["large-light", "large-dark", "small-default", "small-ax3"],
            knownNonRuns: [
                KnownNonRun(config: "small-default", screen: "gallery-longPlaces-04", measuredInRun: "49211831478",
                            measured: "24 texts; lowest 6.12:1, row meta and review count, #665848 on #F7F1E6; names 15.06:1; numbers 16.53:1"),
                KnownNonRun(config: "small-default", screen: "gallery-longPlaces-07", measuredInRun: "49211831478",
                            measured: "21 texts; lowest 6.12:1, row meta and review count, #665848 on #F7F1E6; names 15.06:1; numbers 16.53:1"),
                KnownNonRun(config: "small-ax3", screen: "gallery-longPlaces-17", measuredInRun: "49211831478",
                            measured: "6 texts; lowest 6.12:1, row meta and review count, #665848 on #F7F1E6; names 15.06:1; numbers 16.53:1"),
            ],
            reason: """
                The contrast call ends with "Audit failed to complete in time" (Code=-56) on a few screens. \
                On screens 4 and 7 in small-default and 17 in small-ax3 it did so in runs 49195459523, \
                49211831478, 49464321026, 51009945232, 51275627677, 51717431563, 51790453496 and \
                51828957869, at a recorded one-minute load from 14 to 486. It then ran on screen 4 in run \
                51837877094, where screen 7 still ran out of time, and on screen 17 in run 51852284315; \
                neither run was full, so neither counts toward removing those entries. In runs 49464321026 \
                and 51828957869 each of the three screens had a text wholly under the status bar, as on \
                gallery-places. Screen 17 still had one when it ran, so that alone is not enough; what else \
                it takes is not yet known. In runs 48856966432, 49080437047 and 49160420573, when the page \
                had 5 screens at default sizes, the call ran out of time on gallery-longPlaces-02 in both \
                large configurations. From run 49211831478 on, once the page had 6 screens there, it ran in \
                every large job seen, five full runs included (49464321026, 51009945232, 51275627677, \
                51717431563 and 51790453496), so 02 is not a known non-run. The page is the tour's longest: \
                as many rows as the service returns, 6 or 7 screens at default sizes and 21 at AX3, each \
                audited by every type. The three screens are the known non-runs; their text, measured by \
                hand from the PNGs of run 49211831478, passes 4.5:1 everywhere: lowest 6.12:1, the row meta \
                and review count. The call also ran out of time on gallery-longPlaces-04 in small-ax3 in \
                run 50986232940, on runner image 20261216.0451.1; it ran there on the same image in run \
                51009945232, so the image alone is not the cause.
                """,
            owner: "design module maintainer",
            removeWhen: """
                a probe finds what on those screens keeps the contrast call past its limit and the page \
                or the tour changes so the first call runs there, or two full screenshot runs in a row run \
                every contrast call on the page, and on the known non-runs at the first call; a single \
                known non-run goes by its own rule (KnownNonRun)
                """,
            probedOnXcode: "27.2"
        ),
    ]

    /// The identifier WSIEPrimaryButton gives a button its caller names
    /// `id` (`WSIEPrimaryID.identifier`, in WSIEDesign, which the UI tests
    /// cannot import). UI tests build a primary button's id here: the design
    /// lint refuses the literal anywhere but in `WSIEPrimaryID` and
    /// `primaryPrefix`.
    public static func primaryID(_ id: String) -> String {
        "\(primaryPrefix).\(id)"
    }

    /// A copy of the primary button's identifier in
    /// `UITests/AuditComponents.json`; TourAuditTests checks the two match.
    static let primaryPrefix = "wsie.primary"

    /// Every audit type name, in call order.
    public static var typeNames: [String] { types.map(\.name) }

    /// One line per exemption, accepted system link or map text, or timeout,
    /// probed on another Xcode than `running`, the Xcode the tour runs on
    /// (`xcodebuild -version`).
    public static func xcodeProblems(
        running: String,
        types: [AuditTypePolicy] = types,
        timeouts: [AuditTimeout] = timeouts
    ) -> [String] {
        var problems: [String] = []
        let exemptions = types.compactMap { type in type.rule.exemption.map { (type.name, $0) } }
            + [("\(mapLegalLink.className) link", mapLegalLink.exemption), ("\(liveMap.state) map text", liveMap.exemption)]
        for (name, exemption) in exemptions where exemption.probedOnXcode != running {
            problems.append("""
                AuditPolicy: the \(name) exemption was probed on Xcode \(exemption.probedOnXcode), \
                but the tour runs on \(running); rerun its probe there and update reason and probedOnXcode
                """)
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
