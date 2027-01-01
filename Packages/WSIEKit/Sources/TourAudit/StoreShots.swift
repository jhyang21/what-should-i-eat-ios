import Foundation
import StrictJSON

/// One row of `UITests/StoreShots.json`: an App Store screenshot, in store
/// order. `scripts/screenshots/store_shots.py` and the design lint check the
/// file; docs/store/screenshot-plan.md gives the reasons.
public struct StoreShot: Decodable, Sendable, Equatable {
    /// The `TourState` whose ready id and check the shot waits for.
    public let state: String
    /// The fixture to launch: the state's own, or its `store-` twin.
    public let fixture: String

    /// The PNG's name for the shot at `index`, from 0. `store_shots.py`
    /// (`file_names`) looks for the same names.
    public func fileName(at index: Int) -> String {
        "\(index < 9 ? "0" : "")\(index + 1)-\(state).png"
    }
}

public struct StoreShots: Decodable, Sendable {
    public let shots: [StoreShot]

    public static func decode(_ data: Data) throws -> StoreShots {
        try JSONValue.decode(StoreShots.self, from: data)
    }
}
