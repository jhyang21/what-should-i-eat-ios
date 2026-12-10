// Time one engine step of the embedding prototype in Swift, at the real
// sizes (419 dishes, 6 views, 150 support hypotheses, 24 card candidates).
// The data are synthetic (seeded permutations): only the work is real.
// Build: swiftc -O StepBench.swift -o stepbench ; run: stepbench
import Foundation

let nDish = 419, nView = 6, support = 150, pool = 24, beta = 12.0, eps = 0.12, thetaNone = 0.9

struct LCG { var s: UInt64; mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s >> 33 } }
var rng = LCG(s: 7)

// rank[v][t][d] in [0, 1], stored as Float32 (2 MB a view would be UInt16 on device)
var rank = [[[Float]]](repeating: [], count: nView)
for v in 0..<nView {
    for _ in 0..<nDish {
        var perm = Array(0..<nDish)
        for i in stride(from: nDish - 1, to: 0, by: -1) { perm.swapAt(i, Int(rng.next() % UInt64(i + 1))) }
        rank[v].append(perm.map { Float($0) / Float(nDish - 1) })
    }
}
var logw = (0..<(nDish * nView)).map { _ in Double(rng.next() % 1000) / 300.0 }

var phase = [Double](repeating: 0, count: 5)
var tLap: UInt64 = 0
func lap(_ i: Int) { let t = DispatchTime.now().uptimeNanoseconds; phase[i] = max(phase[i], Double(t - tLap) / 1e6); tLap = t }

func step() -> (Int, Double) {
    tLap = DispatchTime.now().uptimeNanoseconds
    // posterior and support
    let m = logw.max()!
    // Hypotheses more than e^-40 below the best are dropped: this keeps
    // subnormal floats (slow on x86 and ARM) out of every later sum.
    var p = logw.map { $0 - m > -40 ? exp($0 - m) : 0 }
    let z = p.reduce(0, +)
    for i in p.indices { p[i] /= z }
    let order = p.indices.sorted { p[$0] > p[$1] }
    let sup = Array(order.prefix(support))
    let zs = sup.reduce(0.0) { $0 + p[$1] }
    let ps = sup.map { max(p[$0] / zs, 1e-30) }
    let rows = sup.map { rank[$0 % nView][$0 / nView] }
    lap(0)
    // card pool: most likely dishes
    var mass = [Double](repeating: 0, count: nDish)
    for (h, w) in p.enumerated() { mass[h / nView] += w }
    let cand = Array(mass.indices.sorted { mass[$0] > mass[$1] }.prefix(pool))
    // exp(beta (rank - 1)) per (hypothesis, candidate)
    var ex = [[Double]](repeating: [Double](repeating: 0, count: support), count: pool)
    for (j, d) in cand.enumerated() { for i in 0..<support { ex[j][i] = exp(beta * (Double(rows[i][d]) - 1)) } }
    let none = exp(beta * (thetaNone - 1))
    func eig(_ cards: [Int]) -> Double {
        let k = cards.count + 1
        var marg = [Double](repeating: 0, count: k)
        var hc = 0.0
        var vals = [Double](repeating: 0, count: k)
        for i in 0..<support {
            var zz = none
            for (o, j) in cards.enumerated() { vals[o] = ex[j][i]; zz += vals[o] }
            vals[k - 1] = none
            for o in 0..<k {
                let q = eps / Double(k) + (1 - eps) * vals[o] / zz
                marg[o] += ps[i] * q
                hc -= ps[i] * q * log2(q)
            }
        }
        return -marg.reduce(0) { $0 + ($1 > 0 ? $1 * log2($1) : 0) } - hc
    }
    lap(1)
    var best = (0.0, [0, 1])
    for a in 0..<pool { for b in (a + 1)..<pool { let v = eig([a, b]); if v > best.0 { best = (v, [a, b]) } } }
    var cards = best.1
    for _ in 3...4 {
        var nb = (-1.0, -1)
        for d in 0..<pool where !cards.contains(d) { let v = eig(cards + [d]); if v > nb.0 { nb = (v, d) } }
        cards.append(nb.1)
    }
    lap(2)
    // Bayes update on every hypothesis for one answer (card 0)
    for h in 0..<logw.count {
        let r = rank[h % nView][h / nView]
        var u = cards.map { beta * Double(r[cand[$0]]) }
        u.append(beta * thetaNone)
        let mx = u.max()!
        let e = u.map { exp($0 - mx) }
        logw[h] += log(eps / Double(u.count) + (1 - eps) * e[0] / e.reduce(0, +))
    }
    lap(3)
    // slate: expected acceptability over all dishes, then greedy coverage of 4
    func sig(_ x: Double) -> Double { 1 / (1 + exp(-x)) }
    var expAcc = [Double](repeating: 0, count: nDish)
    for d in 0..<nDish { var s = 0.0; for i in 0..<support { s += ps[i] * sig(40 * (Double(rows[i][d]) - 0.95)) }; expAcc[d] = s }
    let top = Array(expAcc.indices.sorted { expAcc[$0] > expAcc[$1] }.prefix(40))
    let acc = top.map { d in (0..<support).map { sig(40 * (Double(rows[$0][d]) - 0.95)) } }
    var miss = [Double](repeating: 1, count: support)
    var slate: [Int] = []
    for _ in 0..<4 {
        var bg = (-1.0, -1)
        for (j, _) in top.enumerated() where !slate.contains(j) {
            var g = 0.0
            for i in 0..<support { g += ps[i] * miss[i] * acc[j][i] }
            if g > bg.0 { bg = (g, j) }
        }
        slate.append(bg.1)
        for i in 0..<support { miss[i] *= 1 - acc[bg.1][i] }
    }
    lap(4)
    return (slate[0], best.0)
}

var times: [Double] = []
var sink = 0.0
for _ in 0..<30 {
    let t0 = DispatchTime.now().uptimeNanoseconds
    let r = step()
    sink += r.1
    times.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
}
print("in order:", times.map { String(format: "%.1f", $0) }.joined(separator: " "))
times.sort()
print("worst ms by phase (posterior, pool, card search, update, slate):", phase.map { String(format: "%.1f", $0) }.joined(separator: " "))
print(String(format: "step ms: median %.2f, p90 %.2f, max %.2f (sink %.3f)", times[15], times[27], times[29], sink))
