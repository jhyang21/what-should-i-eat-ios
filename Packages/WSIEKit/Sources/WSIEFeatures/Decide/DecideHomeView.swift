import SwiftUI
import WSIEDesign

/// Decide home (DesignDoc.md, section 3): "Hungry?", the first-launch card
/// while the intro flag is unset (D11), the plate that is "Just tell me",
/// and "Help me choose".
struct DecideHomeView: View {
    let model: DecideModel
    let firstLaunch: Bool
    @Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?

    var body: some View {
        DecidePage(model: model, readyID: firstLaunch ? DecideID.firstLaunch : DecideID.home, startsOver: false) {
            Text("Hungry?")
                .wsieText(WSIEType.display)
                .accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            if firstLaunch {
                DecideFirstLaunchCard(model: model)
            }
            VStack(spacing: WSIESpace.s4) {
                // Pending: `WSIEPlateButton(title:subtitle:action:)` with a
                // nil subtitle (asked of the design owner); the plate then
                // shows "Just tell me" alone. Swapped at the merge of main
                // that brings it.
                WSIEPlateButton(title: "Just tell me", subtitle: "One tap, one dish") {
                    haptics?.play(DecideRevealCopy.feedback(model.justTellMe(), .justTellMe))
                }
                .accessibilityIdentifier(DecideID.justTellMe)
                WSIESecondaryButton("Help me choose") {
                    if !model.helpMeChoose() { haptics?.play(.errorShown) }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

/// The first-launch card (D11): inline, never a modal, one quiet row. "Set"
/// opens the Restrictions sheet, whose save clears the card; the dismiss
/// control ("Nothing to avoid" to VoiceOver) clears it here.
private struct DecideFirstLaunchCard: View {
    let model: DecideModel
    @Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?

    var body: some View {
        WSIEAdaptiveStack(spacing: WSIESpace.s2) {
            Text("Anything you avoid?")
                .wsieText(WSIEType.callout)
                .accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            WSIETextButton("Set") { model.router.present(.restrictions(.firstLaunch)) }
                .accessibilityLabel("Set restrictions")
            // Pending: `WSIEIcon.dismiss` (asked of the design owner); the
            // control becomes `WSIEIconButton(systemImage: WSIEIcon.dismiss,
            // accessibilityLabel: "Nothing to avoid", isPrimary: false)` at
            // the merge of main that brings it.
            WSIETextButton("Nothing to avoid") {
                if !model.dismissIntro() { haptics?.play(.errorShown) }
            }
        }
        .padding(.horizontal, WSIESpace.s4)
        .padding(.vertical, WSIESpace.s2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WSIEColor.surface, in: RoundedRectangle(cornerRadius: WSIERadius.card, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}
