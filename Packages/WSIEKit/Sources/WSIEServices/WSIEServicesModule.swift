import DishEngine
import Foundation
import WSIEData

/// Placeholder until Phase 7 adds restaurant search, location and telemetry.
public enum WSIEServicesModule {
    public static let name = "WSIEServices"
    public static let dependsOn = [DishEngineModule.name, WSIEDataModule.name]
}
