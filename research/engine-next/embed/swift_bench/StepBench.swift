// Time one engine step of the embedding prototype in Swift.
//
// It does the same work as elicit.py at the same sizes: a posterior over
// (dish, view) hypotheses, the 150-hypothesis support, a pool of 24 card
// candidates, exhaustive pairs then greedy growth to four cards by expected
// information gain, a Bayes update of every hypothesis, and the greedy
// coverage slate. The rank data are synthetic (seeded permutations): only
// the amount of work is real, not the answers.
//
// Ranks are stored as UInt16 "half ranks" (ties share a mean rank, so a
// rank is k/2 over n-1). Every exp() of a rank is a table lookup, and log2
// is a short polynomial on the float's bits: both use only + and *, so the
// same seed gives the same trace on every platform (libm exp/log may differ
// in the last bit between Apple and Linux).
//
// Build: swiftc -O StepBench.swift -o stepbench
// Run:   stepbench [dishes=419] [views=6] [steps=40] [libm]
import Foundation

let args = CommandLine.arguments
let nDish = args.count > 1 ? Int(args[1])! : 419
let nView = args.count > 2 ? Int(args[2])! : 6
let nSteps = args.count > 3 ? Int(args[3])! : 40
let useLibm = args.contains("libm")
let support = 150, pool = 24, beta = 12.0, eps = 0.12, thetaNone = 0.9, accBeta = 40.0, accTheta = 0.95
let slateCandidates = 40
let nHyp = nDish * nView            // h = view * nDish + dish; its rank row starts at h * nDish
let halfMax = 2 * (nDish - 1)

struct LCG { var s: UInt64; mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s >> 33 } }
var rng = LCG(s: 7)

var rank = [UInt16](repeating: 0, count: nHyp * nDish)
var perm = Array(0..<nDish)
for row in 0..<nHyp {
    for i in stride(from: nDish - 1, to: 0, by: -1) { perm.swapAt(i, Int(rng.next() % UInt64(i + 1))) }
    for d in 0..<nDish { rank[row * nDish + d] = UInt16(2 * perm[d]) }
}
// Tables over every half rank.
let expTab = (0...halfMax).map { exp(beta * (Double($0) / Double(halfMax) - 1)) }
let accTab = (0...halfMax).map { 1 / (1 + exp(-accBeta * (Double($0) / Double(halfMax) - accTheta))) }
let noneW = exp(beta * (thetaNone - 1))

@inline(__always) func expRank(_ r: Int) -> Double {
    useLibm ? exp(beta * (Double(r) / Double(halfMax) - 1)) : expTab[r]
}

@inline(__always) func fastLog2(_ x: Double) -> Double {
    // x > 0. Exponent from the bits; log2 of the mantissa m in [1, 2) by a
    // degree-6 fit of log2(1 + f), max error 2.3e-6: enough to rank
    // card sets, and ties are broken by index anyway.
    if useLibm { return log2(x) }
    let b = x.bitPattern
    let e = Double(Int((b >> 52) & 0x7FF) - 1023)
    let f = Double(bitPattern: (b & 0x000F_FFFF_FFFF_FFFF) | 0x3FF0_0000_0000_0000) - 1
    let p = f * (1.4425449 + f * (-0.7181452 + f * (0.4575485 + f * (-0.2779042 + f * (0.1217970 - f * 0.0258411)))))
    return e + p
}

var logw = (0..<nHyp).map { _ in Double(rng.next() % 1000) / 300.0 }

func step(_ answer: Int) -> (Int, Double) {
    // posterior over all hypotheses
    var m = -Double.infinity
    for x in logw where x > m { m = x }
    var p = [Double](repeating: 0, count: nHyp)
    var z = 0.0
    for h in 0..<nHyp { let d = logw[h] - m; if d > -40 { p[h] = exp(d); z += p[h] } }
    var order = Array(0..<nHyp)
    order.sort { p[$0] != p[$1] ? p[$0] > p[$1] : $0 < $1 }
    let sup = Array(order.prefix(support))
    var zs = 0.0
    for h in sup { zs += p[h] }
    let ps = sup.map { p[$0] / zs }
    let rowBase = sup.map { $0 * nDish }
    // card pool: the most likely dishes
    var mass = [Double](repeating: 0, count: nDish)
    for h in 0..<nHyp where p[h] > 0 { mass[h % nDish] += p[h] / z }
    var dishes = Array(0..<nDish)
    dishes.sort { mass[$0] != mass[$1] ? mass[$0] > mass[$1] : $0 < $1 }
    let cand = Array(dishes.prefix(pool))
    var ex = [Double](repeating: 0, count: pool * support)   // [card j][support i]
    for (j, d) in cand.enumerated() {
        for i in 0..<support { ex[j * support + i] = expRank(Int(rank[rowBase[i] + d])) }
    }
    // EIG of up to four cards (slots past `count` are ignored), with no
    // allocation inside the loop: this is the hot path (276 pairs plus
    // 43 growth sets, each over 150 hypotheses).
    func eig(_ c0: Int, _ c1: Int, _ c2: Int, _ c3: Int, count: Int) -> Double {
        let k = count + 1
        let base = eps / Double(k), keep = 1 - eps
        var m0 = 0.0, m1 = 0.0, m2 = 0.0, m3 = 0.0, mn = 0.0, hc = 0.0
        ex.withUnsafeBufferPointer { e in
            ps.withUnsafeBufferPointer { pp in
                let o0 = c0 * support, o1 = c1 * support, o2 = c2 * support, o3 = c3 * support
                for i in 0..<support {
                    let a = e[o0 + i], b = e[o1 + i]
                    let c = count > 2 ? e[o2 + i] : 0, d = count > 3 ? e[o3 + i] : 0
                    let zz = noneW + a + b + c + d
                    let pi = pp[i], s = keep / zz
                    var q = base + s * a; m0 += pi * q; hc -= pi * q * fastLog2(q)
                    q = base + s * b; m1 += pi * q; hc -= pi * q * fastLog2(q)
                    if count > 2 { q = base + s * c; m2 += pi * q; hc -= pi * q * fastLog2(q) }
                    if count > 3 { q = base + s * d; m3 += pi * q; hc -= pi * q * fastLog2(q) }
                    q = base + s * noneW; mn += pi * q; hc -= pi * q * fastLog2(q)
                }
            }
        }
        var hm = -m0 * fastLog2(m0) - m1 * fastLog2(m1) - mn * fastLog2(mn)
        if count > 2 { hm -= m2 * fastLog2(m2) }
        if count > 3 { hm -= m3 * fastLog2(m3) }
        return hm - hc
    }
    var best = (-1.0, [0, 1])
    for a in 0..<pool { for b in (a + 1)..<pool { let v = eig(a, b, 0, 0, count: 2); if v > best.0 { best = (v, [a, b]) } } }
    var cards = best.1
    for n in 3...4 {
        var nb = (-1.0, -1)
        for d in 0..<pool where !cards.contains(d) {
            let v = n == 3 ? eig(cards[0], cards[1], d, 0, count: 3) : eig(cards[0], cards[1], cards[2], d, count: 4)
            if v > nb.0 { nb = (v, d) }
        }
        cards.append(nb.1)
    }
    // Bayes update of every hypothesis for the user's answer
    let shown = cards.map { cand[$0] }
    let n1 = shown.count + 1
    let picked = answer % n1
    for h in 0..<nHyp {
        let base = h * nDish
        var s = noneW, mine = noneW
        for (o, d) in shown.enumerated() {
            let e = expRank(Int(rank[base + d]))
            s += e
            if o == picked { mine = e }
        }
        let q = eps / Double(n1) + (1 - eps) * mine / s
        logw[h] += useLibm ? log(q) : fastLog2(q) * 0.6931471805599453
    }
    // slate: expected acceptability over every dish, then greedy coverage
    var expAcc = [Double](repeating: 0, count: nDish)
    for i in 0..<support {
        let rb = rowBase[i], pi = ps[i]
        for d in 0..<nDish { expAcc[d] += pi * accTab[Int(rank[rb + d])] }
    }
    dishes.sort { expAcc[$0] != expAcc[$1] ? expAcc[$0] > expAcc[$1] : $0 < $1 }
    let top = Array(dishes.prefix(slateCandidates))
    var miss = [Double](repeating: 1, count: support)
    var slate: [Int] = []
    for _ in 0..<4 {
        var bg = (-1.0, -1)
        for d in top where !slate.contains(d) {
            var g = 0.0
            for i in 0..<support { g += ps[i] * miss[i] * accTab[Int(rank[rowBase[i] + d])] }
            if g > bg.0 { bg = (g, d) }
        }
        slate.append(bg.1)
        for i in 0..<support { miss[i] *= 1 - accTab[Int(rank[rowBase[i] + bg.1])] }
    }
    return (slate[0], best.0)
}

// A session is at most five steps; reset the posterior every five steps so
// the timing matches real sessions rather than one ever-sharper posterior.
let start = logw
var times: [Double] = []
var sink = 0.0
for s in 0..<nSteps {
    if s % 5 == 0 { logw = start }
    let t0 = DispatchTime.now().uptimeNanoseconds
    let r = step(s * 7)
    sink += r.1 + Double(r.0)
    times.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
}
let sorted = times.sorted()
func pct(_ q: Double) -> Double { sorted[min(sorted.count - 1, Int(q * Double(sorted.count)))] }
let mb = Double(rank.count * 2) / 1_048_576
print(String(format: "dishes %d, views %d, %@: step ms median %.2f, p95 %.2f, max %.2f; rank tables %.1f MB (sink %.3f)",
             nDish, nView, useLibm ? "libm" : "tables", pct(0.5), pct(0.95), sorted.last!, mb, sink))
