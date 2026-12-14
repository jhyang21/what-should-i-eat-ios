import DishCatalogue
import DishEngine
import WSIEData
import WSIEDesign
import WSIEServices

/// The feature layer: the shell (`Shell/`) and the four areas. This target
/// runs on the main actor by default (see Package.swift).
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
