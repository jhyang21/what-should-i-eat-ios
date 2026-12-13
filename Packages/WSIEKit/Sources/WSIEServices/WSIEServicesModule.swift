import DishEngine
import WSIEData

/// Restaurant search, location, telemetry and App Attest for the app.
///
/// It imports `WSIEData` for one thing: `PlaceRef` and `PlaceSource`, which
/// are defined there once for every layer. Nothing here opens the database.
public enum WSIEServicesModule {
    public static let name = "WSIEServices"
    public static let dependsOn = [DishEngineModule.name, WSIEDataModule.name]
}
