import DishCatalogue
import Foundation
import StrictJSON

/// Placeholder until Phase 3 adds the engine described in `docs/engine-spec.md`.
public enum DishEngineModule {
    public static let name = "DishEngine"
    public static let dependsOn = [StrictJSONModule.name, DishCatalogueModule.name]
}
