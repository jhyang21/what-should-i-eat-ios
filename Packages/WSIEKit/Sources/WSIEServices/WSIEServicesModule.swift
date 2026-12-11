import DishEngine

/// Restaurant search, location, telemetry and App Attest for the app.
///
/// Nothing here imports `WSIEData`: no type in this module needs the
/// database. Saved meals keep only `PlaceRef`, which is `Codable`, so the data
/// layer can store it without this module knowing how.
public enum WSIEServicesModule {
    public static let name = "WSIEServices"
    public static let dependsOn = [DishEngineModule.name]
}
