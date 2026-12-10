import DishCatalogue
import DishEngine
import SwiftUI
import WSIEData
import WSIEDesign
import WSIEServices

/// Placeholder screen until Phase 8 adds the navigation shell.
/// This target runs on the main actor by default (see Package.swift).
public struct FeaturesRootView: View {
    public init() {}

    public var body: some View {
        Text("What Should I Eat?")
    }
}

public enum WSIEFeaturesModule {
    public static let name = "WSIEFeatures"
    public static let dependsOn = [
        DishCatalogueModule.name,
        DishEngineModule.name,
        WSIEDataModule.name,
        WSIEServicesModule.name,
        WSIEDesignModule.name,
    ]
}
