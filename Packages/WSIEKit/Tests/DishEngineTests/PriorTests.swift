import Foundation
import Testing
@testable import DishCatalogue
@testable import DishEngine

/// 2026-12-08 is a Tuesday; times are built in UTC unless a zone is given.
func instant(day: Int = 8, month: Int = 12, hour: Int, minute: Int = 0) -> Date {
    // Days from 1970-01-01 to 2026-01-01 = 20454.
    let monthStart = [0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334]
    let days = 20_454 + monthStart[month - 1] + day - 1
    return Date(timeIntervalSince1970: Double(days * 86_400 + hour * 3600 + minute * 60))
}

func prior(_ now: Date, zone: TimeZone = Fixture.utc, history: [HistoryEvent] = [],
           region: Region = .init(), index: CatalogueIndex = Fixture.index) -> PriorModel {
    PriorModel(context: SessionContext(now: now, timeZone: zone, region: region, history: history, seed: 1), core: index)
}

extension PriorModel {
    func top(_ n: Int, _ idx: CatalogueIndex = Fixture.index) -> [Dish] {
        let order = logPrior.indices.sorted { logPrior[$0] != logPrior[$1] ? logPrior[$0] > logPrior[$1] : $0 < $1 }
        return order.prefix(n).map { idx.dishes[$0] }
    }

    func lp(_ id: String) -> Double { logPrior[Fixture.index.indexById[id]!] }
}

@Suite struct PriorTests {
    /// New York, 2026: clocks jump 02:00 → 03:00 on 8 March (07:00 UTC)
    /// and fall back 02:00 → 01:00 on 1 November (06:00 UTC). Slots and
    /// weekdays read the local clock; ages read elapsed seconds.
    @Test func daylightSavingChangesReadTheLocalClock() throws {
        let ny = try #require(TimeZone(identifier: "America/New_York"))
        let beforeJump = LocalTime(instant(day: 8, month: 3, hour: 6, minute: 59), ny)
        let afterJump = LocalTime(instant(day: 8, month: 3, hour: 7), ny)
        #expect(beforeJump.minuteOfDay == 1 * 60 + 59)
        #expect(afterJump.minuteOfDay == 3 * 60)
        #expect(beforeJump.dayNumber == afterJump.dayNumber && afterJump.day == 8 && afterJump.weekday == 1)

        let firstOneThirty = instant(day: 1, month: 11, hour: 5, minute: 30)
        let secondOneThirty = instant(day: 1, month: 11, hour: 6, minute: 30)
        let a = LocalTime(firstOneThirty, ny)
        let b = LocalTime(secondOneThirty, ny)
        #expect(a == b && a.minuteOfDay == 90 && a.isWeekend)
        // The same local time gives the same prior, though an hour passed.
        #expect(prior(firstOneThirty, zone: ny).logPrior == prior(secondOneThirty, zone: ny).logPrior)
        // A dish passed over at the first 01:30 is one hour old at the second.
        let shown = HistoryEvent(dishId: "pad-thai", type: .impression, timestamp: firstOneThirty)
        let h = HistorySummary([shown], now: secondOneThirty, core: Fixture.index)
        #expect(h.unactedShownHours[Fixture.index.indexById["pad-thai"]!] == 1)
    }

    @Test func tuesdayBreakfastTopTen() {
        let now = instant(hour: 7, minute: 30)
        #expect(LocalTime(now, Fixture.utc).weekday == 3)
        let top = prior(now).top(10)
        let breakfast = top.filter { ($0.slots["breakfast"] ?? 0) >= 0.5 }
        #expect(breakfast.count >= 7, "\(top.map(\.id))")
    }

    @Test func sameInstantDifferentZonesDifferentSlots() {
        let now = instant(hour: 12, minute: 30)
        let tokyo = prior(now, zone: TimeZone(identifier: "Asia/Tokyo")!)
        let newYork = prior(now, zone: TimeZone(identifier: "America/New_York")!)
        #expect(newYork.dominantSlot == "breakfast")
        #expect(tokyo.dominantSlot == "dinner" || tokyo.dominantSlot == "late")
        #expect(tokyo.top(5).map(\.id) != newYork.top(5).map(\.id))
    }

    @Test func slotWeightsBlendAtBoundaries() {
        func weights(_ d: Date) -> [String: Double] {
            Dictionary(uniqueKeysWithValues: prior(d).slotWeights.map { ($0.id, $0.weight) })
        }
        for h in [0, 3, 7, 11, 13, 17, 20, 23] {
            let w = weights(instant(hour: h))
            #expect(abs(w.values.reduce(0, +) - 1) < 1e-12)
        }
        let atFive = weights(instant(hour: 17))
        #expect(abs(atFive["afternoon"]! - 0.5) < 1e-12 && abs(atFive["dinner"]! - 0.5) < 1e-12)
        let wellInside = weights(instant(hour: 19))
        #expect(wellInside["dinner"] == 1)
        // Late night wraps past midnight.
        #expect(weights(instant(hour: 2))["late"] == 1)
        // Brunch only at weekends: Tuesday 10:30 has none, Saturday 10:30 does.
        #expect(weights(instant(day: 8, hour: 10, minute: 30))["brunch"] == 0)
        #expect(weights(instant(day: 12, hour: 10, minute: 30))["brunch"]! > 0.3)
    }

    @Test func weekendBrunchBoost() {
        let weekday = prior(instant(day: 9, hour: 10, minute: 30))
        let saturday = prior(instant(day: 12, hour: 10, minute: 30))
        #expect(LocalTime(instant(day: 12, hour: 10), Fixture.utc).isWeekend)
        let gapWeekday = weekday.lp("eggs-benedict") - weekday.lp("oatmeal")
        let gapSaturday = saturday.lp("eggs-benedict") - saturday.lp("oatmeal")
        #expect(gapSaturday > gapWeekday + 0.3)
        let eb = Fixture.dish("eggs-benedict")
        #expect(PriorModel.dow(eb, LocalTime(instant(day: 12, hour: 10), Fixture.utc), .default) == 1)
        #expect(PriorModel.dow(eb, LocalTime(instant(day: 9, hour: 10), Fixture.utc), .default) == 0)
    }

    @Test func recentMealPenaltyAndFamily() {
        let now = instant(hour: 12)
        let idx = Fixture.index
        let ate = [HistoryEvent(dishId: "pad-thai", type: .confirmedEaten, timestamp: now.addingTimeInterval(-86_400))]
        let h = HistorySummary(ate, now: now, core: idx)
        let pad = idx.indexById["pad-thai"]!
        let rep = PriorModel.repetition(pad, h, idx)
        #expect(abs(rep - EngineConfig.default.lambdaRep * DMath.exp(-0.1)) < 1e-12)
        // A week later the penalty has decayed.
        let later = HistorySummary(ate, now: now.addingTimeInterval(7 * 86_400), core: idx)
        #expect(PriorModel.repetition(pad, later, idx) < rep / 1.8)
        // Same family (another Thai noodle dish) gets half.
        let other = Fixture.dish("pad-thai").with(id: "pad-see-ew")
        let idx2 = CatalogueIndex(Fixture.catalogue(Fixture.catalogue.dishes + [other]), config: .default)
        let h2 = HistorySummary(ate, now: now, core: idx2)
        let rOther = PriorModel.repetition(idx2.indexById["pad-see-ew"]!, h2, idx2)
        #expect(abs(rOther - rep / 2) < 1e-12)
        #expect(PriorModel.repetition(idx2.indexById["thai-green-curry"]!, h2, idx2) == 0)
    }

    @Test func favouritesGetASmallerPenalty() {
        let now = instant(hour: 12)
        let idx = Fixture.index
        let once = [HistoryEvent(dishId: "pho-bo-house", type: .confirmedEaten, timestamp: now.addingTimeInterval(-86_400))]
        let twice = once + [HistoryEvent(dishId: "pho-bo-house", type: .confirmedEaten, timestamp: now.addingTimeInterval(-20 * 86_400))]
        let i = idx.indexById["pho-bo-house"]!
        let h1 = HistorySummary(once, now: now, core: idx)
        let h2 = HistorySummary(twice, now: now, core: idx)
        #expect(!h1.isFavourite(i, .default) && h2.isFavourite(i, .default))
        let r1 = PriorModel.repetition(i, h1, idx)
        let r2 = PriorModel.repetition(i, h2, idx)
        #expect(r2 < r1 && abs(r2 - 0.4 * r1) < 1e-12)
        // A rejection removes favourite status.
        let rejected = twice + [HistoryEvent(dishId: "pho-bo-house", type: .rejected, timestamp: now.addingTimeInterval(-3600))]
        #expect(!HistorySummary(rejected, now: now, core: idx).isFavourite(i, .default))
    }

    @Test func shownAndPassedOverDecaysInHours() {
        let now = instant(hour: 12)
        let idx = Fixture.index
        let i = idx.indexById["banh-mi"]!
        let shown = [HistoryEvent(dishId: "banh-mi", type: .impression, timestamp: now.addingTimeInterval(-3600))]
        let r = PriorModel.repetition(i, HistorySummary(shown, now: now, core: idx), idx)
        #expect(abs(r - EngineConfig.default.lambdaShown * DMath.exp(-1.0 / 12)) < 1e-12)
        // Acted on afterwards: no penalty.
        let acted = shown + [HistoryEvent(dishId: "banh-mi", type: .saved, timestamp: now.addingTimeInterval(-1800))]
        #expect(PriorModel.repetition(i, HistorySummary(acted, now: now, core: idx), idx) == 0)
    }

    @Test func historyOutsideTheWindowIsIgnored() {
        let now = instant(hour: 12)
        let idx = Fixture.index
        let events = [
            HistoryEvent(dishId: "pad-thai", type: .confirmedEaten, timestamp: now.addingTimeInterval(-400 * 86_400)),
            HistoryEvent(dishId: "pad-thai", type: .confirmedEaten, timestamp: now.addingTimeInterval(3600)),
            HistoryEvent(dishId: "no-such-dish", type: .confirmedEaten, timestamp: now.addingTimeInterval(-3600)),
        ]
        let h = HistorySummary(events, now: now, core: idx)
        #expect(h.events.isEmpty)
        #expect(prior(now, history: events).logPrior == prior(now).logPrior)
    }

    @Test func seasonFollowsHemisphere() {
        let december = instant(hour: 8)
        let north = prior(december)
        let south = prior(december, region: Region(latitude: -33.9))
        #expect(north.season == "winter" && south.season == "summer")
        let gapNorth = north.lp("oatmeal") - north.lp("hot-fudge-sundae")
        let gapSouth = south.lp("oatmeal") - south.lp("hot-fudge-sundae")
        #expect(gapNorth > gapSouth)
        #expect(Region(latitude: nil).hemisphere == .north)
    }

    @Test func weatherIsZeroWithoutTemperature() {
        let d = Fixture.dish("pho-bo-house")
        #expect(PriorModel.weather(d, nil, .default) == 0)
        #expect(PriorModel.weather(d, 0, .default) > 0)
        #expect(PriorModel.weather(d, 30, .default) < 0)
    }
}
