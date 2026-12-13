import DishCatalogue
import Foundation

/// Placeholder until Phase 3 adds the engine described in `docs/engine-spec.md`.
public enum DishEngineModule {
    public static let name = "DishEngine"
    public static let dependsOn = [DishCatalogueModule.name]
}
// probe: non-draft engine-only
