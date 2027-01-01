#if DEBUG
import SwiftUI
import WSIEDesign

/// One named screen state (docs/app-spec.md, 4.2): it builds its models
/// from `FeatureDependencies.fixture(_:)` and brings them to the state its
/// row names, or throws `FixtureMissedState`. Its name is its tour state's
/// name in `UITests/TourRegistry.swift`.
struct FeatureFixture {
    let name: String
    /// On the main actor, like the shell and models it builds, wherever the
    /// closure is written.
    let make: @MainActor () async throws -> AnyView
    /// The shell alone, for a fixture that shows the root scene over one.
    /// `StoreShotTests` reads which dishes and places it holds.
    let shell: (@MainActor () async throws -> AppShell)?

    init(_ name: String, make: @escaping @MainActor () async throws -> AnyView) {
        self.name = name
        self.make = make
        shell = nil
    }

    private init(_ name: String, shell: @escaping @MainActor () async throws -> AppShell) {
        self.name = name
        self.shell = shell
        make = { AnyView(RootScene(shell: try await shell())) }
    }

    /// The root scene over the shell that `shell` brings to its state.
    static func overRoot(_ name: String, shell: @escaping @MainActor () async throws -> AppShell) -> FeatureFixture {
        FeatureFixture(name, shell: shell)
    }
}

/// A fixture's models did not reach the state its row of 4.2 names:
/// catalogue or engine drift. `FixtureTests` and the tour both fail on it.
struct FixtureMissedState: Error, CustomStringConvertible {
    let wanted: String
    let got: String

    var description: String { "wanted \(wanted), got \(got)" }
}

/// Every fixture, by area. Each area owns its list; adding a fixture edits
/// only that area's file (3.3).
enum FeatureFixtures {
    static let all: [FeatureFixture] =
        ShellFixtures.all + DecideFixtures.all + NearbyFixtures.all + MealsFixtures.all + SettingsFixtures.all

    /// The App Store shots' own fixtures (`UITests/StoreShots.json`): a tour
    /// state with names fit for the store page. Each is named `store-` and
    /// its state's name. The tour does not visit them, so they have no
    /// baseline and no weight.
    static let store: [FeatureFixture] = NearbyFixtures.store + MealsFixtures.store

    static func named(_ name: String) -> FeatureFixture? {
        (all + store).first { $0.name == name }
    }
}

/// The root for `-uitest-fixture <name>` (4.1). The gallery's name never
/// reaches here: `Launch.atStart()` sends it to `WSIEComponentGallery`
/// first.
public struct FixtureRoot: View {
    /// The launch argument that names the fixture: the gallery's.
    private static let argument = WSIEGalleryRoute.fixtureArgument

    private let name: String
    @State private var screen: Result<AnyView, any Error>?

    /// nil unless the arguments name a fixture.
    public init?(arguments: [String]) {
        guard let index = arguments.firstIndex(of: Self.argument), arguments.indices.contains(index + 1) else {
            return nil
        }
        name = arguments[index + 1]
    }

    public var body: some View {
        Group {
            switch screen {
            case nil:
                Color.clear
            case let .success(view):
                view
            case .failure(is UnknownFixture):
                FixtureProblem(text: "No fixture named \(name).")
            case let .failure(error):
                FixtureProblem(text: "Fixture \(name) failed: \(error)")
            }
        }
        .task {
            guard case .none = screen else { return }
            guard let fixture = FeatureFixtures.named(name) else {
                screen = .failure(UnknownFixture())
                return
            }
            do {
                screen = .success(try await fixture.make())
            } catch {
                screen = .failure(error)
            }
        }
    }
}

private struct UnknownFixture: Error {}

/// Shown instead of a fixture's screen. It carries no fixture's ready id,
/// so the tour fails on the state and saves this screen's tree.
private struct FixtureProblem: View {
    let text: String

    var body: some View {
        WSIEScrollPage {
            Text(text)
                .wsieText(WSIEType.body)
                .accessibilityIdentifier(ShellID.unknownFixture)
                .padding(.horizontal, WSIESize.screenMargin)
                .padding(.vertical, WSIESpace.s4)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
#endif
