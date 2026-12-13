/// Platform-independent `exp` and `log`.
///
/// The C library behind Foundation differs on Windows, Linux and macOS, and
/// its `exp` and `log` may differ in the last bit. That is enough to flip a
/// tie or a threshold, which breaks "same seed, same trace". These versions
/// use only `+ - * /` and exact scaling by powers of two, which IEEE 754 makes
/// identical everywhere. Relative error is below 1e-15.
public enum DMath {
    private static let ln2Hi = 6.93147180369123816490e-01
    private static let ln2Lo = 1.90821492927058770002e-10
    private static let ln2 = 0.693147180559945309417232121458
    private static let sqrt2 = 1.41421356237309504880

    /// e^x.
    public static func exp(_ x: Double) -> Double {
        if x.isNaN { return x }
        if x > 709.78 { return .infinity }
        if x < -745.2 { return 0 }
        let k = (x / ln2).rounded()
        let r = (x - k * ln2Hi) - k * ln2Lo
        // Taylor series to r^14 / 14!; |r| <= 0.347 so the tail is below 1e-17.
        var term = 1.0
        var sum = 1.0
        var n = 1.0
        while n <= 14 {
            term = term * r / n
            sum += term
            n += 1
        }
        return scale(sum, by: Int(k))
    }

    /// Natural logarithm. Returns -infinity for 0 and NaN for negatives.
    public static func log(_ x: Double) -> Double {
        if x.isNaN || x < 0 { return .nan }
        if x == 0 { return -.infinity }
        if x == .infinity { return x }
        var m = x.significand // [1, 2)
        var e = Int(x.exponent)
        if m > sqrt2 {
            m /= 2
            e += 1
        }
        // log(m) = 2 * atanh(s), s = (m - 1) / (m + 1), |s| <= 0.1716.
        let s = (m - 1) / (m + 1)
        let s2 = s * s
        var power = s
        var sum = s
        var k = 3.0
        while k <= 23 {
            power *= s2
            sum += power / k
            k += 2
        }
        let fe = Double(e)
        return (fe * ln2Hi + 2 * sum) + fe * ln2Lo
    }

    /// x^y for x > 0, as exp(y * log x).
    public static func pow(_ x: Double, _ y: Double) -> Double {
        if x == 0 { return y > 0 ? 0 : .infinity }
        return exp(y * log(x))
    }

    /// Log base 2.
    public static func log2(_ x: Double) -> Double {
        log(x) / ln2
    }

    /// 1 / (1 + e^-x).
    public static func sigmoid(_ x: Double) -> Double {
        1 / (1 + exp(-x))
    }

    /// x * 2^k, exact while the result stays normal; steps through
    /// subnormals in two multiplies.
    private static func scale(_ x: Double, by k: Int) -> Double {
        if k > 1023 {
            return x * Double(sign: .plus, exponent: 1023, significand: 1)
                * Double(sign: .plus, exponent: k - 1023, significand: 1)
        }
        if k < -1022 {
            return x * Double(sign: .plus, exponent: -1022, significand: 1)
                * Double(sign: .plus, exponent: k + 1022, significand: 1)
        }
        return x * Double(sign: .plus, exponent: k, significand: 1)
    }
}

/// Fixed-point text for traces: the same bytes on every platform.
public enum FixedFormat {
    /// `x` rounded to `places` decimals, e.g. `fixed(0.125, 2) == "0.13"`.
    public static func fixed(_ x: Double, _ places: Int = 6) -> String {
        if x.isNaN { return "nan" }
        if x == .infinity { return "inf" }
        if x == -.infinity { return "-inf" }
        var factor = 1.0
        for _ in 0..<places { factor *= 10 }
        let scaled = (abs(x) * factor).rounded()
        if scaled >= 9.0e18 { return x < 0 ? "-big" : "big" }
        let n = UInt64(scaled)
        let unit = UInt64(factor)
        let whole = n / unit
        let frac = n % unit
        var fracText = String(frac)
        while fracText.count < places { fracText = "0" + fracText }
        let sign = (x < 0 && n != 0) ? "-" : ""
        return places == 0 ? "\(sign)\(whole)" : "\(sign)\(whole).\(fracText)"
    }
}
