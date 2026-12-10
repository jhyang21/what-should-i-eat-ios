import Foundation

/// The composition root. It will build the database, the dish engine and the
/// services, then hand them to `WSIEFeatures`. Empty until those layers exist.
@MainActor
final class AppEnvironment {
    init() {}
}
