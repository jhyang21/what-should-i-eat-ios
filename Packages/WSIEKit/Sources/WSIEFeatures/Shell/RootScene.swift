import SwiftUI
import WSIEDesign

/// The one root screen: Decide, with the router's sheet or the Nearby
/// cover over it (docs/app-spec.md, 1.1, D1). No tab bar, no pushes. The
/// shell calls each area only through its seam (3.2).
public struct RootScene: View {
    private let shell: AppShell

    public init(shell: AppShell) {
        self.shell = shell
    }

    public var body: some View {
        Group {
            if shell.restartNeeded {
                // The data is gone, so nothing built on the old models shows
                // (docs/app-spec.md, 3.2).
                LaunchFailureView(.restartAfterWipe) { shell.retryRebuild() }
            } else {
                areas
            }
        }
        // The one haptics host, over every area and the sheets and cover
        // they present (docs/app-spec.md, 3.2; `check_haptics_host`).
        .wsieHaptics(shell.haptics)
    }

    private var areas: some View {
        @Bindable var router = shell.router
        return DecideArea.root(model: shell.decide)
            .behindPresentation(router.sheet != nil || router.nearby != nil)
            .sheet(item: $router.sheet) { sheet in
                sheetContent(sheet)
                    .wsieSheetChrome()
            }
            .fullScreenCover(item: $router.nearby) { route in
                coverContent(route)
            }
    }

    @ViewBuilder
    private func sheetContent(_ sheet: AppSheet) -> some View {
        #if DEBUG
        if let fixture = shell.fixtureSheet, fixture.route == sheet {
            fixture.view
        } else {
            areaSheet(sheet)
        }
        #else
        areaSheet(sheet)
        #endif
    }

    @ViewBuilder
    private func coverContent(_ route: NearbyRoute) -> some View {
        #if DEBUG
        if let fixture = shell.fixtureCover, fixture.route == route.id {
            fixture.view
        } else {
            areaCover(route)
        }
        #else
        areaCover(route)
        #endif
    }

    private func areaCover(_ route: NearbyRoute) -> some View {
        NearbyArea.cover(
            route: route, deps: shell.deps, router: shell.router, events: shell.events,
            restored: shell.nearbySaved(for: route), save: { shell.saveNearby($0, for: route) })
    }

    @ViewBuilder
    private func areaSheet(_ sheet: AppSheet) -> some View {
        switch sheet {
        case .meals:
            MealsArea.sheet(deps: shell.deps, router: shell.router, events: shell.events)
        case .settings:
            SettingsArea.sheet(deps: shell.deps, router: shell.router, events: shell.events, env: shell.hooks)
        case let .restrictions(entry):
            SettingsArea.restrictions(entry: entry, deps: shell.deps, router: shell.router, events: shell.events)
        }
    }
}
