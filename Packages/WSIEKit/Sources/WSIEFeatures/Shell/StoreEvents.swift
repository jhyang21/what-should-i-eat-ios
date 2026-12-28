import Observation

/// How one area learns that another wrote to the store (docs/app-spec.md,
/// 1.4). The writer adds one to a counter; readers watch it. Nothing else
/// carries that news between areas.
@Observable
final class StoreEvents {
    /// Restrictions saved. Decide rebuilds its session (2.5).
    var restrictionsChanged = 0
    /// Reset taste, Forget dish or Delete everything. No area watches it:
    /// the erase clears the stored snapshot itself, and Decide's next
    /// session starts from the new log.
    var tasteErased = 0
    /// A meal saved or removed in any area, or a history entry removed or
    /// answered in Meals. Decide rereads its bookmark and Meals reloads.
    var mealsChanged = 0
}
