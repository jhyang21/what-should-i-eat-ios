// STAND-IN for MapKit, written from memory. It lets scripts/typecheck_features.py compile
// the feature code where Apple's SDK is missing. It proves nothing about MapKit: a name or
// a signature here may be wrong. Never cite it, and never retire a docs/compile-risk.md
// entry because code compiles against it. Add only what the code calls, no wider.

@_exported import SwiftUI
public struct CLLocationCoordinate2D: Sendable { public var latitude: Double, longitude: Double; public init(latitude: Double, longitude: Double) { self.latitude = latitude; self.longitude = longitude } }
@MainActor @preconcurrency public protocol MapContent {}
@resultBuilder public struct MapContentBuilder {
    public static func buildExpression<C: MapContent>(_ c: C) -> C { c }
    public static func buildBlock<C: MapContent>(_ c: C) -> C { c }
}
extension ForEach: MapContent where C: MapContent {
    public init(_ d: D, @MapContentBuilder content: @escaping (D.Element) -> C) where D.Element: Identifiable, ID == D.Element.ID { self.init(stand: ()) }
}
public struct Annotation<L: View, C: View>: MapContent {
    public init<S: StringProtocol>(_ t: S, coordinate: CLLocationCoordinate2D, anchor: UnitPoint = .center, @ViewBuilder content: () -> C) where L == Text {} }
extension MapContent { public func annotationTitles(_ v: Visibility) -> some MapContent { self } }
public struct MapCameraPosition: Equatable, Sendable { public static let automatic = Self() }
public struct PointOfInterestCategories: Sendable { public static let all = Self(), excludingAll = Self() }
public struct MapStyle: Sendable { public static func standard(pointsOfInterest: PointOfInterestCategories = .all) -> Self { Self() } }
public struct MapInteractionModes: OptionSet, Sendable { public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }; public static let all = Self(rawValue: 15) }
public struct Map<C: MapContent>: _Leaf { public init(position: Binding<MapCameraPosition>, interactionModes: MapInteractionModes = .all, @MapContentBuilder content: () -> C) {} }
extension View { public func mapStyle(_ s: MapStyle) -> some View { self } }
