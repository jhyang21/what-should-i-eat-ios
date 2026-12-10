import Foundation
import Testing
@testable import DishCatalogue
@testable import DishEngine

@Suite struct RandomTests {
    @Test func sameSeedSameStream() {
        var a = SplitMix64(seed: 42)
        var b = SplitMix64(seed: 42)
        let first = (0..<1000).map { _ in a.next() }
        let second = (0..<1000).map { _ in b.next() }
        #expect(first == second)
    }

    @Test func differentSeedsDiffer() {
        var a = SplitMix64(seed: 1)
        var b = SplitMix64(seed: 2)
        #expect(a.next() != b.next())
    }

    @Test func knownFirstOutput() {
        // Reference value of SplitMix64 from seed 0.
        var r = SplitMix64(seed: 0)
        #expect(r.next() == 0xE220_A839_7B1D_CDAF)
    }

    @Test func resumesFromSavedState() throws {
        var r = SplitMix64(seed: 7)
        _ = r.next()
        let saved = try JSONEncoder().encode(r)
        var resumed = try JSONDecoder().decode(SplitMix64.self, from: saved)
        #expect(resumed.next() == r.next())
    }

    @Test func boundedValuesStayInRange() {
        var r = SplitMix64(seed: 9)
        for bound in [1, 2, 3, 7, 30, 1000] {
            for _ in 0..<200 {
                let x = r.nextInt(below: bound)
                #expect(x >= 0 && x < bound)
            }
        }
        for _ in 0..<1000 {
            let d = r.nextDouble()
            #expect(d >= 0 && d < 1)
        }
    }

    @Test func productionSeedDependsOnDayAndCounter() {
        #expect(SplitMix64.seed(day: 20_000, counter: 0) == SplitMix64.seed(day: 20_000, counter: 0))
        #expect(SplitMix64.seed(day: 20_000, counter: 0) != SplitMix64.seed(day: 20_000, counter: 1))
        #expect(SplitMix64.seed(day: 20_000, counter: 0) != SplitMix64.seed(day: 20_001, counter: 0))
    }
}

@Suite struct MathTests {
    @Test func expMatchesLibmClosely() {
        var x = -40.0
        while x <= 40 {
            let want = Foundation.exp(x)
            let got = DMath.exp(x)
            #expect(abs(got - want) <= 4e-15 * want, "exp(\(x))")
            x += 0.137
        }
        #expect(DMath.exp(0) == 1)
        #expect(DMath.exp(-800) == 0)
        #expect(DMath.exp(800) == .infinity)
    }

    @Test func logMatchesLibmClosely() {
        var x = 1e-300
        while x < 1e300 {
            let want = Foundation.log(x)
            let got = DMath.log(x)
            #expect(abs(got - want) <= 4e-15 * max(1, abs(want)), "log(\(x))")
            x *= 3.7
        }
        for v in [0.5, 0.999, 1.0, 1.001, 2.0, 0.15, 0.05] {
            #expect(abs(DMath.log(v) - Foundation.log(v)) < 1e-15)
        }
        #expect(DMath.log(1) == 0)
        #expect(DMath.log(0) == -.infinity)
        #expect(DMath.log(-1).isNaN)
    }

    @Test func fixedFormatIsStable() {
        #expect(FixedFormat.fixed(0.125, 2) == "0.13")
        #expect(FixedFormat.fixed(-0.5, 3) == "-0.500")
        #expect(FixedFormat.fixed(-0.0000001, 3) == "0.000")
        #expect(FixedFormat.fixed(12.0, 0) == "12")
        #expect(FixedFormat.fixed(1.0 / 3.0) == "0.333333")
    }
}

@Suite struct LocalTimeTests {
    // 2026-12-08 12:30:00 UTC, a Tuesday.
    let instant = Date(timeIntervalSince1970: 1_796_733_000)

    @Test func utcFacts() throws {
        let t = LocalTime(instant, try #require(TimeZone(identifier: "UTC")))
        #expect(t.year == 2026 && t.month == 12 && t.day == 8)
        #expect(t.minuteOfDay == 12 * 60 + 30)
        #expect(t.weekday == 3)
        #expect(!t.isWeekend)
    }

    @Test func sameInstantDiffersByZone() throws {
        let tokyo = LocalTime(instant, try #require(TimeZone(identifier: "Asia/Tokyo")))
        let newYork = LocalTime(instant, try #require(TimeZone(identifier: "America/New_York")))
        #expect(tokyo.minuteOfDay == 21 * 60 + 30)
        #expect(newYork.minuteOfDay == 7 * 60 + 30)
        #expect(tokyo.weekday == 3 && newYork.weekday == 3)
    }

    @Test func daylightSavingApplies() throws {
        // 2026-07-01 12:00 UTC: New York is on EDT (UTC-4).
        let summer = Date(timeIntervalSince1970: 1_782_907_200)
        let t = LocalTime(summer, try #require(TimeZone(identifier: "America/New_York")))
        #expect(t.minuteOfDay == 8 * 60)
        #expect(t.month == 7)
    }

    @Test func civilDatesAroundEpoch() {
        #expect(LocalTime.civil(fromDays: 0) == (1970, 1, 1))
        #expect(LocalTime.civil(fromDays: -1) == (1969, 12, 31))
        #expect(LocalTime.civil(fromDays: 19_782) == (2024, 2, 29))
    }

    @Test func fixedOffsetZoneBeforeEpoch() throws {
        let t = LocalTime(Date(timeIntervalSince1970: -1), try #require(TimeZone(secondsFromGMT: 0)))
        #expect(t.dayNumber == -1)
        #expect(t.minuteOfDay == 1439)
        #expect(t.weekday == 4)
    }
}
