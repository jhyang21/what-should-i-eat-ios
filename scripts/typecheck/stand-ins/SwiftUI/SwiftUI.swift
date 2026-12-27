// STAND-IN for SwiftUI, written from memory. It lets scripts/typecheck_features.py compile
// the feature code where Apple's SDK is missing. It proves nothing about SwiftUI: a name or
// a signature here may be wrong. Never cite it, and never retire a docs/compile-risk.md
// entry because code compiles against it. Add only what the code calls, no wider.

@_exported import Foundation
@_exported import Observation
import UIKit
public typealias CGFloat = Foundation.CGFloat

@MainActor @preconcurrency public protocol View {
    associatedtype Body: View
    @ViewBuilder @MainActor @preconcurrency var body: Body { get }
}
extension Never: View { public var body: Never { fatalError() } }
public protocol _Leaf: View where Body == Never {}
extension _Leaf { public var body: Never { fatalError() } }
public struct EmptyView: _Leaf { nonisolated public init() {} }
public struct AnyView: _Leaf { nonisolated public init<V: View>(_ v: V) {} }
public struct TupleView<T>: _Leaf { nonisolated init(_ v: T) {} }
public struct _ConditionalContent<A, B> { enum S { case a(A), b(B) }; let s: S }
extension _ConditionalContent: View, _Leaf where A: View, B: View {}
extension Optional: View, _Leaf where Wrapped: View {}
@resultBuilder public struct ViewBuilder {
    public static func buildExpression<C: View>(_ c: C) -> C { c }
    public static func buildBlock() -> EmptyView { EmptyView() }
    public static func buildBlock<C: View>(_ c: C) -> C { c }
    public static func buildBlock<each C: View>(_ c: repeat each C) -> TupleView<(repeat each C)> { TupleView((repeat each c)) }
    public static func buildIf<C: View>(_ c: C?) -> C? { c }
    public static func buildEither<A: View, B: View>(first: A) -> _ConditionalContent<A, B> { .init(s: .a(first)) }
    public static func buildEither<A: View, B: View>(second: B) -> _ConditionalContent<A, B> { .init(s: .b(second)) }
    public static func buildLimitedAvailability<C: View>(_ c: C) -> AnyView { AnyView(c) }
}
public struct ModifiedContent<C, M>: _Leaf { let c: C; let m: M }
public struct _ViewModifier_Content<M>: _Leaf {}
@MainActor @preconcurrency public protocol ViewModifier {
    associatedtype Body: View
    typealias Content = _ViewModifier_Content<Self>
    @ViewBuilder @MainActor @preconcurrency func body(content: Content) -> Body
}

public enum HorizontalAlignment: Sendable { case leading, center, trailing }
public enum VerticalAlignment: Sendable { case top, center, bottom, firstTextBaseline, lastTextBaseline }
public enum TextAlignment: Sendable { case leading, center, trailing }
public struct Alignment: Sendable { public static let leading = Alignment(), center = Alignment(), trailing = Alignment(), top = Alignment(), bottom = Alignment(), topLeading = Alignment() }
public struct Edge: Sendable { public struct Set: OptionSet, Sendable { public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }
    public static let horizontal = Set(rawValue: 1), vertical = Set(rawValue: 2), top = Set(rawValue: 4), bottom = Set(rawValue: 8), leading = Set(rawValue: 16), trailing = Set(rawValue: 32), all = Set(rawValue: 63) } }
public protocol ShapeStyle: Sendable {}
public struct Color: ShapeStyle, _Leaf, Hashable, Sendable { nonisolated public init() {}; public static let clear = Color(), white = Color(); nonisolated public func opacity(_ o: Double) -> Color { self } }
public struct Font: Hashable, Sendable { public enum TextStyle: Sendable, CaseIterable { case largeTitle, title, title2, title3, headline, subheadline, body, callout, footnote, caption, caption2 }
    public static func custom(_ n: String, size: CGFloat, relativeTo: TextStyle) -> Font { Font() }
    public static func custom(_ n: String, size: CGFloat) -> Font { Font() } }
public struct LocalizedStringKey: ExpressibleByStringInterpolation, Equatable { public init(stringLiteral v: String) {} }
public struct Text: _Leaf, Equatable {
    public init(_ k: LocalizedStringKey) {}
    @_disfavoredOverload public init<S: StringProtocol>(_ s: S) {}
    public init(verbatim: String) {}
    public init<F: FormatStyle>(_ v: F.FormatInput, format: F) where F.FormatInput: Equatable, F.FormatOutput == String {}
    public func font(_ f: Font?) -> Text { self }
}
public struct Image: _Leaf, Sendable { nonisolated public init(systemName: String) {}; public init(_ n: String, bundle: Bundle? = nil) {} }
public struct Spacer: _Leaf { public init(minLength: CGFloat? = nil) {} }
public struct VStack<C: View>: _Leaf { public init(alignment: HorizontalAlignment = .center, spacing: CGFloat? = nil, @ViewBuilder content: () -> C) {} }
public struct LazyVStack<C: View>: _Leaf { public init(alignment: HorizontalAlignment = .center, spacing: CGFloat? = nil, @ViewBuilder content: () -> C) {} }
public struct ZStack<C: View>: _Leaf { public init(alignment: Alignment = .center, @ViewBuilder content: () -> C) {} }
public struct HStack<C: View>: _Leaf { public init(alignment: VerticalAlignment = .center, spacing: CGFloat? = nil, @ViewBuilder content: () -> C) {} }
public struct Group<C: View>: _Leaf { public init(@ViewBuilder content: () -> C) {} }
public struct ScrollView<C: View>: _Leaf { public init(@ViewBuilder content: () -> C) {} }
public struct ScrollViewProxy { public func scrollTo<ID: Hashable>(_ id: ID, anchor: UnitPoint? = nil) {} }
public struct ScrollViewReader<C: View>: _Leaf { public init(@ViewBuilder content: @escaping (ScrollViewProxy) -> C) {} }
public struct ForEach<D: RandomAccessCollection, ID: Hashable, C> { public init(stand: Void) {} }
extension ForEach: View, _Leaf where C: View {
    public init(_ d: D, id: KeyPath<D.Element, ID>, @ViewBuilder content: @escaping (D.Element) -> C) {}
    public init(_ d: D, @ViewBuilder content: @escaping (D.Element) -> C) where ID == D.Element.ID, D.Element: Identifiable {}
}
public struct ButtonRole: Equatable, Sendable { public static let destructive = ButtonRole(), cancel = ButtonRole(), close = ButtonRole() }
public struct Button<L: View>: _Leaf {
    public init(action: @escaping @MainActor () -> Void, @ViewBuilder label: () -> L) {}
    public init(role: ButtonRole?, action: @escaping @MainActor () -> Void, @ViewBuilder label: () -> L) {}
}
extension Button where L == Text {
    public init(_ k: LocalizedStringKey, action: @escaping @MainActor () -> Void) {}
    @_disfavoredOverload public init<S: StringProtocol>(_ s: S, action: @escaping @MainActor () -> Void) {}
    public init(_ k: LocalizedStringKey, role: ButtonRole?, action: @escaping @MainActor () -> Void) {}
    @_disfavoredOverload public init<S: StringProtocol>(_ s: S, role: ButtonRole?, action: @escaping @MainActor () -> Void) {}
}
public enum Visibility: Hashable, Sendable { case automatic, visible, hidden }
public struct AccessibilityTraits: SetAlgebra, Sendable {
    public typealias Element = AccessibilityTraits
    var raw = 0; public init() {}; init(_ r: Int) { raw = r }
    public static let isHeader = AccessibilityTraits(1), isSelected = AccessibilityTraits(2), isToggle = AccessibilityTraits(4), isButton = AccessibilityTraits(8), isImage = AccessibilityTraits(16)
    public func contains(_ m: Self) -> Bool { raw & m.raw == m.raw }
    public func union(_ o: Self) -> Self { Self(raw | o.raw) }
    public func intersection(_ o: Self) -> Self { Self(raw & o.raw) }
    public func symmetricDifference(_ o: Self) -> Self { Self(raw ^ o.raw) }
    public mutating func insert(_ n: Self) -> (inserted: Bool, memberAfterInsert: Self) { raw |= n.raw; return (true, n) }
    public mutating func remove(_ m: Self) -> Self? { raw &= ~m.raw; return m }
    public mutating func update(with n: Self) -> Self? { raw |= n.raw; return n }
    public mutating func formUnion(_ o: Self) { raw |= o.raw }
    public mutating func formIntersection(_ o: Self) { raw &= o.raw }
    public mutating func formSymmetricDifference(_ o: Self) { raw ^= o.raw }
}
public struct AccessibilityChildBehavior: Hashable, Sendable { public static let ignore = Self(), contain = Self(), combine = Self() }
public struct SensoryFeedback: Equatable, Sendable {
    public enum Weight: Sendable { case light, medium, heavy }; public enum Flexibility: Sendable { case rigid, solid, soft }
    public static let selection = Self(), success = Self(), warning = Self(), error = Self()
    public static func impact(weight: Weight = .medium, intensity: Double = 1) -> Self { Self() }
    public static func impact(flexibility: Flexibility, intensity: Double = 1) -> Self { Self() }
}
public enum ScenePhase: Hashable, Sendable { case background, inactive, active }
public enum DynamicTypeSize: Hashable, Comparable, CaseIterable, Sendable { case xSmall, small, medium, large, xLarge, xxLarge, xxxLarge, accessibility1, accessibility2, accessibility3, accessibility4, accessibility5
    public var isAccessibilitySize: Bool { self >= .accessibility1 } }
public enum LegibilityWeight: Hashable, Sendable { case regular, bold }
public enum ColorScheme: Hashable, Sendable { case light, dark }
@MainActor @preconcurrency public struct OpenURLAction: Sendable {
    public struct Result: Sendable { public static let handled = Result(), discarded = Result(), systemAction = Result(); public static func systemAction(_ u: URL) -> Result { Result() } }
    nonisolated public init(handler: @escaping @MainActor @Sendable (URL) -> Result) {}
    public func callAsFunction(_ u: URL) {}
}
public struct EnvironmentValues: Sendable {
    public init() {}
    public subscript<K: EnvironmentKey>(k: K.Type) -> K.Value { get { K.defaultValue } set {} }
    public var scenePhase: ScenePhase = .active
    public var dynamicTypeSize: DynamicTypeSize = .large
    public var legibilityWeight: LegibilityWeight?
    public var accessibilityReduceMotion: Bool { false }
    public var colorScheme: ColorScheme = .light
    public var displayScale: CGFloat = 3
    public var isEnabled: Bool = true
    public var openURL: OpenURLAction { get { OpenURLAction { _ in .handled } } set {} }
}
@propertyWrapper public struct Environment<V> {
    let read: () -> V
    public init(_ k: KeyPath<EnvironmentValues, V>) { nonisolated(unsafe) let k = k; read = { EnvironmentValues()[keyPath: k] } }
    public init(_ t: V.Type) where V: AnyObject, V: Observable { read = { fatalError() } }
    public init<T: AnyObject & Observable>(_ t: T.Type) where V == T? { read = { nil } }
    public var wrappedValue: V { return read() }
}
@propertyWrapper @dynamicMemberLookup public struct Binding<V> {
    let g: () -> V, s: (V) -> Void
    public init(get: @escaping () -> V, set: @escaping (V) -> Void) { g = get; s = set }
    public var wrappedValue: V { get { g() } nonmutating set { s(newValue) } }
    public var projectedValue: Binding<V> { self }
    public subscript<S>(dynamicMember k: WritableKeyPath<V, S>) -> Binding<S> { Binding<S>(get: { g()[keyPath: k] }, set: { var v = g(); v[keyPath: k] = $0; s(v) }) }
}
@propertyWrapper public struct State<V> {
    final class Box { var v: V; init(_ v: V) { self.v = v } }
    let b: Box
    public init(wrappedValue: V) { b = Box(wrappedValue) }
    public init(initialValue: V) { b = Box(initialValue) }
    public var wrappedValue: V { get { b.v } nonmutating set { b.v = newValue } }
    public var projectedValue: Binding<V> { let b = b; return Binding(get: { b.v }, set: { b.v = $0 }) }
}
@propertyWrapper @dynamicMemberLookup public struct Bindable<V> {
    public var wrappedValue: V
    public init(wrappedValue: V) { self.wrappedValue = wrappedValue }
    public init(_ v: V) { wrappedValue = v }
    public var projectedValue: Bindable<V> { self }
    public subscript<S>(dynamicMember k: ReferenceWritableKeyPath<V, S>) -> Binding<S> where V: AnyObject { let o = wrappedValue; return Binding(get: { o[keyPath: k] }, set: { o[keyPath: k] = $0 }) }
}
extension View {
    public func modifier<M: ViewModifier>(_ m: M) -> ModifiedContent<Self, M> { ModifiedContent(c: self, m: m) }
    public func padding(_ e: Edge.Set = .all, _ l: CGFloat? = nil) -> some View { self }
    public func padding(_ l: CGFloat) -> some View { self }
    public func frame(width: CGFloat? = nil, height: CGFloat? = nil, alignment: Alignment = .center) -> some View { self }
    public func frame(minWidth: CGFloat? = nil, idealWidth: CGFloat? = nil, maxWidth: CGFloat? = nil, minHeight: CGFloat? = nil, idealHeight: CGFloat? = nil, maxHeight: CGFloat? = nil, alignment: Alignment = .center) -> some View { self }
    public func fixedSize(horizontal: Bool, vertical: Bool) -> some View { self }
    public func accessibilityIdentifier(_ s: String) -> some View { self }
    public func accessibilityLabel(_ s: Text) -> some View { self }
    public func accessibilityLabel(_ s: LocalizedStringKey) -> some View { self }
    @_disfavoredOverload public func accessibilityLabel<S: StringProtocol>(_ s: S) -> some View { self }
    public func accessibilityAddTraits(_ t: AccessibilityTraits) -> some View { self }
    public func accessibilityElement(children: AccessibilityChildBehavior = .ignore) -> some View { self }
    public func accessibilityHidden(_ h: Bool) -> some View { self }
    public func environment<V>(_ k: WritableKeyPath<EnvironmentValues, V>, _ v: V) -> some View { self }
    public func environment<T: AnyObject & Observable>(_ o: T?) -> some View { self }
    public func sensoryFeedback<T: Equatable>(_ f: SensoryFeedback, trigger: T) -> some View { self }
    public func onChange<V: Equatable>(of v: V, initial: Bool = false, _ a: @escaping () -> Void) -> some View { self }
    public func onChange<V: Equatable>(of v: V, initial: Bool = false, _ a: @escaping (V, V) -> Void) -> some View { self }
    public func task(priority: TaskPriority = .userInitiated, @_inheritActorContext _ a: sending @escaping @isolated(any) () async -> Void) -> some View { self }
    public func task<T: Equatable>(id: T, priority: TaskPriority = .userInitiated, @_inheritActorContext _ a: sending @escaping @isolated(any) () async -> Void) -> some View { self }
    public func confirmationDialog<S: StringProtocol, A: View, M: View, T>(_ title: S, isPresented: Binding<Bool>, titleVisibility: Visibility = .automatic, presenting: T?, @ViewBuilder actions: (T) -> A, @ViewBuilder message: (T) -> M) -> some View { self }
    public func sheet<I: Identifiable, C: View>(item: Binding<I?>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping (I) -> C) -> some View { self }
    public func fullScreenCover<I: Identifiable, C: View>(item: Binding<I?>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping (I) -> C) -> some View { self }
    public func opacity(_ o: Double) -> some View { self }
    public func multilineTextAlignment(_ a: TextAlignment) -> some View { self }
    public func accessibilityValue(_ s: Text) -> some View { self }
    public func accessibilityValue(_ s: LocalizedStringKey) -> some View { self }
    @_disfavoredOverload public func accessibilityValue<S: StringProtocol>(_ s: S) -> some View { self }
}
public protocol DynamicProperty {}
public struct Animation: Hashable, Sendable {
    public static func easeOut(duration: TimeInterval) -> Animation { Animation() }
    public static func easeInOut(duration: TimeInterval) -> Animation { Animation() }
    public static func spring(response: Double = 0.5, dampingFraction: Double = 0.8, blendDuration: TimeInterval = 0) -> Animation { Animation() }
    public static func spring(duration: TimeInterval = 0.5, bounce: Double = 0, blendDuration: Double = 0) -> Animation { Animation() }
    public func delay(_ d: TimeInterval) -> Animation { self }
}
public func withAnimation<R>(_ a: Animation? = nil, _ b: () throws -> R) rethrows -> R { try b() }
public struct Transaction { public init() {}; public var disablesAnimations = false }
public func withTransaction<R>(_ t: Transaction, _ b: () throws -> R) rethrows -> R { try b() }
public struct ContentTransition: Sendable { public static let interpolate = Self(), opacity = Self(), identity = Self(); public static func numericText(countsDown: Bool = false) -> Self { Self() } }
public enum TransitionPhase: Sendable { case willAppear, identity, didDisappear; public var isIdentity: Bool { self == .identity } }
@MainActor @preconcurrency public protocol Transition { associatedtype Body: View; typealias Content = _TransitionContent<Self>; @ViewBuilder @MainActor @preconcurrency func body(content: Content, phase: TransitionPhase) -> Body }
public struct _TransitionContent<T>: _Leaf {}
public struct AnyTransition: Sendable { public init<T: Transition>(_ t: T) {} }
public protocol EnvironmentKey { associatedtype Value; static var defaultValue: Value { get } }
public struct ProposedViewSize: Equatable, Sendable { public var width: CGFloat?, height: CGFloat?; public init(width: CGFloat?, height: CGFloat?) { self.width = width; self.height = height }
    public init(_ s: CGSize) { width = s.width; height = s.height }
    public static let unspecified = Self(width: nil, height: nil), zero = Self(width: 0, height: 0), infinity = Self(width: .infinity, height: .infinity)
    public func replacingUnspecifiedDimensions(by s: CGSize = CGSize(width: 10, height: 10)) -> CGSize { CGSize(width: width ?? s.width, height: height ?? s.height) } }
public struct UnitPoint: Hashable, Sendable { public static let topLeading = Self(), center = Self(), top = Self(), bottom = Self(), leading = Self(), trailing = Self(), topTrailing = Self() }
public struct ViewDimensions { public var width: CGFloat { 0 }; public var height: CGFloat { 0 }; public subscript(g: VerticalAlignment) -> CGFloat { 0 }; public subscript(g: HorizontalAlignment) -> CGFloat { 0 } }
public struct ViewSpacing: Sendable {}
public struct LayoutSubview: Equatable { public func sizeThatFits(_ p: ProposedViewSize) -> CGSize { .zero }; public func dimensions(in p: ProposedViewSize) -> ViewDimensions { ViewDimensions() }; public func place(at p: CGPoint, anchor: UnitPoint = .topLeading, proposal: ProposedViewSize) {} }
public struct LayoutSubviews: RandomAccessCollection { public var startIndex: Int { 0 }; public var endIndex: Int { 0 }; public subscript(i: Int) -> LayoutSubview { LayoutSubview() } }
public protocol Layout { associatedtype Cache = Void; typealias Subviews = LayoutSubviews
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) }
extension Layout { @MainActor public func callAsFunction<V: View>(@ViewBuilder _ c: () -> V) -> some View { c() } }
public struct ButtonStyleConfiguration { public struct Label: _Leaf {}; public let role: ButtonRole?; public let label: Label; public let isPressed: Bool }
@MainActor @preconcurrency public protocol ButtonStyle { associatedtype Body: View; typealias Configuration = ButtonStyleConfiguration; @ViewBuilder @MainActor @preconcurrency func makeBody(configuration: Configuration) -> Body }
extension View { public func buttonStyle<S: ButtonStyle>(_ s: S) -> some View { self } }
public protocol Shape: View, Sendable {}
extension Shape { public func fill<S: ShapeStyle>(_ s: S) -> some View { self } }
public enum RoundedCornerStyle: Sendable { case circular, continuous }
public struct RoundedRectangle: Shape, _Leaf { nonisolated public init(cornerRadius: CGFloat, style: RoundedCornerStyle = .continuous) {} }
public struct SubmitLabel: Sendable { public static let done = Self(), search = Self(), next = Self(), `return` = Self(), `continue` = Self(), send = Self(), join = Self(), route = Self() }
@propertyWrapper public struct FocusState<V: Hashable> { let b: State<V>; public init() where V == Bool { b = State(wrappedValue: false) }; public var wrappedValue: V { get { b.wrappedValue } nonmutating set { b.wrappedValue = newValue } }; public var projectedValue: Binding<V> { b.projectedValue } }
public struct GlobalCoordinateSpace: CoordinateSpaceProtocol { public init() {} }
public struct LocalCoordinateSpace: CoordinateSpaceProtocol { public init() {} }
public protocol CoordinateSpaceProtocol {}
extension CoordinateSpaceProtocol where Self == GlobalCoordinateSpace { public static var global: Self { Self() } }
extension CoordinateSpaceProtocol where Self == LocalCoordinateSpace { public static var local: Self { Self() } }
public struct GeometryProxy { public var size: CGSize { .zero }; public func frame(in s: some CoordinateSpaceProtocol) -> CGRect { .zero } }
extension View {
    public func id<ID: Hashable>(_ idKeptInType: ID) -> some View { ModifiedContent(c: self, m: idKeptInType) }
    public func background<V: View>(alignment: Alignment = .center, @ViewBuilder content: () -> V) -> some View { self }
    public func background<S: ShapeStyle>(_ s: S) -> some View { self }
    public func allowsHitTesting(_ e: Bool) -> some View { self }
    public func onScrollVisibilityChange(threshold: Double = 0.5, _ a: @escaping (Bool) -> Void) -> some View { self }
    public func onGeometryChange<T: Equatable & Sendable>(for t: T.Type, of f: @escaping @Sendable (GeometryProxy) -> T, action: @escaping (T) -> Void) -> some View { self }
    public func accessibilityHint(_ s: Text) -> some View { self }
    public func accessibilityHint(_ s: LocalizedStringKey) -> some View { self }
    @_disfavoredOverload public func accessibilityHint<S: StringProtocol>(_ s: S) -> some View { self }
}
extension View { public func background<S: ShapeStyle, T: Shape>(_ s: S, in t: T) -> some View { self } }
public struct PresentationDetent: Hashable, Sendable { public static let medium = Self(), large = Self() }
extension View {
    public func presentationDetents(_ d: Set<PresentationDetent>) -> some View { self }
    public func onDisappear(perform a: (() -> Void)? = nil) -> some View { self }
    public func disabled(_ d: Bool) -> some View { self }
}
// Darwin Foundation has these; the Windows one does not.
extension Measurement where UnitType == UnitLength {
    public struct StandInStyle { public enum Width { case wide, abbreviated, narrow }; public enum Usage { case road, asProvided, general }
        public static func measurement(width: Width, usage: Usage = .general) -> Self { Self() }; public func locale(_ l: Locale) -> Self { self } }
    public func formatted(_ s: StandInStyle) -> String { "\(value) \(unit.symbol)" }
}
extension Color { nonisolated public init(uiColor: UIColor) {} }
