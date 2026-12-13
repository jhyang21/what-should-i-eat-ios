import DishCatalogue
import Foundation

/// Instant mode (spec section 4): one seeded draw from the tempered prior.
enum Instant {
    /// p^(1/T), renormalized.
    static func tempered(_ post: Posterior, _ c: EngineConfig) -> Posterior {
        let t = c.instantTemperature
        var logw = Array(repeating: -Double.infinity, count: (post.indices.max() ?? -1) + 1)
        for (k, i) in post.indices.enumerated() where post.p[k] > 0 {
            logw[i] = DMath.log(post.p[k]) / t
        }
        return Posterior(logw: logw, candidates: post.indices.filter { logw[$0].isFinite })
    }

    /// Draws the primary from the top `instantTop` dishes of the tempered
    /// prior that are not held back (spec section 3).
    /// Repeat rules: none of the last `instantRecentDishes` dishes shown, no
    /// family shown within `instantFamilyHours`. When they leave nothing,
    /// the family rule goes first, then the recent-dish rule. Diet
    /// restrictions are not among them: `post` holds only filtered dishes.
    static func pick(_ post: Posterior, _ base: SessionBase) -> InstantPick? {
        let core = base.core
        let c = core.config
        let tp = tempered(post, c)
        let top = tp.ranked().map { tp.indices[$0] }.filter { !core.isHeld[$0] }.prefix(c.instantTop)
        guard !top.isEmpty else { return nil }
        let h = base.prior.history
        var recent: [Int] = []
        for s in h.shown where !recent.contains(s.dish) {
            if recent.count == c.instantRecentDishes { break }
            recent.append(s.dish)
        }
        var families: Set<String> = []
        for s in h.shown where s.hours < c.instantFamilyHours { families.insert(core.dishes[s.dish].family) }
        let recentSet = Set(recent)
        let ruleSets: [(Int) -> Bool] = [
            { !recentSet.contains($0) && !families.contains(core.dishes[$0].family) },
            { !recentSet.contains($0) },
            { _ in true },
        ]
        for rule in ruleSets {
            let pool = top.filter(rule)
            guard !pool.isEmpty else { continue }
            var total = 0.0
            for i in pool { total += tp.p[tp.indices.firstIndex(of: i)!] }
            var rng = SplitMix64(seed: SplitMix64.derive(base.context.seed, 2))
            let r = rng.nextDouble() * total
            var acc = 0.0
            var chosen = pool[pool.count - 1]
            for i in pool {
                acc += tp.p[tp.indices.firstIndex(of: i)!]
                if r < acc {
                    chosen = i
                    break
                }
            }
            let blocked = Set(tp.indices.filter { !rule($0) })
            return InstantPick(dish: chosen, blocked: blocked)
        }
        return nil
    }
}
