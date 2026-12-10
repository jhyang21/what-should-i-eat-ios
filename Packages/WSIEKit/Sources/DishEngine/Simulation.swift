import DishCatalogue
import Foundation

/// What `wsie-sim` needs to see that the app does not: the context prior.
@_spi(Simulation)
public struct PriorView: Sendable {
    /// π(d) over the dishes that pass the restrictions, summing to 1.
    public let probability: [String: Double]
    /// Σ slot weight × the dish's slot value, before the floor.
    public let slotFit: [String: Double]
}

extension Engine {
    @_spi(Simulation)
    public func priorView(context: SessionContext) -> PriorView {
        let base = SessionBase(context, core: core)
        let allowed = core.dishes.indices.filter { base.allowed[$0] }
        let post = Posterior(logw: base.prior.logPrior, candidates: allowed)
        var p: [String: Double] = [:]
        for (k, i) in post.indices.enumerated() { p[core.dishes[i].id] = post.p[k] }
        var fit: [String: Double] = [:]
        for (i, d) in core.dishes.enumerated() { fit[d.id] = base.prior.slotFit[i] }
        return PriorView(probability: p, slotFit: fit)
    }
}
