import DishEngine
import WSIEData

/// Restaurant search, location, telemetry and App Attest for the app.
///
/// It uses `WSIEData` for three types defined there once for every layer:
/// `PlaceRef`, `PlaceSource` and `TextShape` (the blank rule `PlaceRef`
/// holds ids to). Nothing here opens the database or imports GRDB;
/// `check-hygiene.py` fails on any other WSIEData type here.
public enum WSIEServicesModule {
    public static let name = "WSIEServices"
    public static let dependsOn = [DishEngineModule.name, WSIEDataModule.name]
}
