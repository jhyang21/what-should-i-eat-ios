#if DEBUG
import SwiftUI

/// Every WSIEDesign component in every state, one page per
/// `WSIEGalleryPage`. Reached in debug builds with the launch argument
/// `-uitest-fixture gallery`; the screenshot tour visits each page.
public struct WSIEComponentGallery: View {
    private let route: WSIEGalleryRoute
    @State private var haptics = WSIEHaptics(isEnabled: false)

    public init(route: WSIEGalleryRoute) {
        self.route = route
    }

    public var body: some View {
        NavigationStack {
            Group {
                if let page = route.page {
                    WSIEGalleryPageView(page: page)
                } else {
                    WSIEGalleryIndex()
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        .wsieHaptics(haptics)
    }
}

struct WSIEGalleryIndex: View {
    var body: some View {
        WSIEGalleryScroll {
            Text("Component gallery")
                .wsieText(WSIEType.title)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(WSIEGalleryID.index)
            ForEach(WSIEGalleryPage.allCases) { page in
                NavigationLink(value: page) {
                    HStack {
                        Text(page.title)
                            .wsieText(WSIEType.headline)
                        Spacer(minLength: 0)
                        WSIESymbol(WSIEIcon.forward, style: WSIEType.callout, color: WSIEColor.textSecondary)
                    }
                    .frame(minHeight: WSIESize.minTapTarget)
                }
                .buttonStyle(WSIEPressStyle(.plain))
            }
        }
        .navigationDestination(for: WSIEGalleryPage.self) { page in
            WSIEGalleryPageView(page: page)
        }
    }
}

struct WSIEGalleryPageView: View {
    let page: WSIEGalleryPage

    var body: some View {
        switch page {
        case .type: WSIEGalleryTypePage()
        case .colors: WSIEGalleryColorsPage()
        case .glyphs: WSIEGalleryGlyphsPage()
        case .buttons: WSIEGalleryButtonsPage()
        case .chips: WSIEGalleryChipsPage()
        case .questions: WSIEGalleryQuestionsPage()
        case .answers: WSIEGalleryAnswersPage()
        case .fields: WSIEGalleryFieldsPage()
        case .dish: WSIEGalleryDishPage()
        case .reveal: WSIEGalleryRevealPage()
        case .diet: WSIEGalleryDietPage()
        case .places: WSIEGalleryPlacesPage()
        case .longPlaces: WSIEGalleryLongPlacesPage()
        case .states: WSIEGalleryStatesPage()
        case .map: WSIEGalleryMapPage()
        case .meals: WSIEGalleryMealsPage()
        case .coveredEnd: WSIEGalleryCoveredEndPage()
        }
    }
}

// MARK: - Page frame

/// A scrolling gallery page (`WSIEScrollPage`) with screen margins. Ends with
/// the `tour.end` line, so every scrolling page (the index too) has one.
struct WSIEGalleryScroll<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        WSIEScrollPage {
            VStack(alignment: .leading, spacing: WSIESpace.s6) {
                content
                WSIEGalleryEnd()
            }
            .padding(.horizontal, WSIESize.screenMargin)
            .padding(.vertical, WSIESpace.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A page's heading. The tour waits for its identifier.
struct WSIEGalleryHeading: View {
    let page: WSIEGalleryPage

    var body: some View {
        Text(page.title)
            .wsieText(WSIEType.title)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(WSIEGalleryID.page(page))
    }
}

/// The last line of every page. The tour scrolls to the bottom and then
/// checks that this line is on screen.
struct WSIEGalleryEnd: View {
    var body: some View {
        Text("End of page")
            .wsieText(WSIEType.footnote, color: WSIEColor.textSecondary)
            .accessibilityIdentifier(WSIEGalleryID.end)
    }
}

/// A titled group of samples. The title is `callout`, not `eyebrow`: the
/// tour's audit flags some tracked capitals as clipped when they are whole
/// (DesignDoc.md, section 9, Clipped text).
struct WSIEGallerySection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: WSIESpace.s3) {
            Text(title)
                .wsieText(WSIEType.callout, color: WSIEColor.textSecondary)
                .accessibilityAddTraits(.isHeader)
            content
        }
    }
}

/// A gallery page: heading, sections, end line.
struct WSIEGalleryPageFrame<Content: View>: View {
    let page: WSIEGalleryPage
    @ViewBuilder let content: Content

    var body: some View {
        WSIEGalleryScroll {
            WSIEGalleryHeading(page: page)
            content
        }
    }
}

#endif
