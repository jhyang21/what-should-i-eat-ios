import SwiftUI
import WSIEDesign

/// Decide home (DesignDoc.md, section 3): the headline, the first-launch
/// card while the intro flag is unset (D11), the plate that is "Just tell
/// me", and "Help me choose".
struct DecideHomeView: View {
    let model: DecideModel
    let firstLaunch: Bool
    @Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?

    var body: some View {
        DecidePage(model: model, readyID: firstLaunch ? DecideID.firstLaunch : DecideID.home, startsOver: false) {
            Text("Hungry? Let's settle it.")
                .wsieText(WSIEType.display)
                .accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            if firstLaunch {
                DecideFirstLaunchCard(model: model)
            }
            VStack(spacing: WSIESpace.s4) {
                WSIEPlateButton(title: "Just tell me", subtitle: "One tap, one dish") {
                    haptics?.play(.justTellMe)
                    model.justTellMe()
                }
                .accessibilityIdentifier(DecideID.justTellMe)
                WSIESecondaryButton("Help me choose") { model.helpMeChoose() }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

/// The first-launch card (D11): inline, never a modal. "Set restrictions"
/// opens the Restrictions sheet, whose save clears the card; "Nothing to
/// avoid" clears it here.
private struct DecideFirstLaunchCard: View {
    let model: DecideModel

    var body: some View {
        VStack(alignment: .leading, spacing: WSIESpace.s3) {
            Text("Anything you don't eat?")
                .wsieText(WSIEType.headline)
                .accessibilityAddTraits(.isHeader)
            Text("Tell me once and I'll skip dishes usually made with it.")
                .wsieText(WSIEType.body, color: WSIEColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            WSIEAdaptiveStack(spacing: WSIESpace.s3) {
                WSIESecondaryButton("Set restrictions") { model.router.present(.restrictions(.firstLaunch)) }
                WSIETextButton("Nothing to avoid") { model.dismissIntro() }
            }
        }
        .padding(WSIESpace.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WSIEColor.surface, in: RoundedRectangle(cornerRadius: WSIERadius.card, style: .continuous))
        .wsieShadow(WSIEShadow.card)
        .accessibilityElement(children: .contain)
    }
}
