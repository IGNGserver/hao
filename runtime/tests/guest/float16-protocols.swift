// Exercise Swift.Float16 protocol conformances (FloatingPoint and its ancestor
// protocols: SignedNumeric, AdditiveArithmetic, Numeric, Strideable,
// Comparable, Hashable, Equatable, ExpressibleByIntegerLiteral) through
// unspecialized generics, existentials, dynamic conformance casts, and
// associated types/conformances.
import Foundation

var failures = 0
func check(_ cond: Bool, _ msg: String, line: Int = #line) {
    if !cond {
        fputs("FAIL line \(line): \(msg)\n", stderr)
        failures += 1
    }
}

// Force dynamic witness table dispatch (prevent specialization).
@_semantics("optimize.sil.specialize.generic.never") @inline(never)
func genAdd<T: AdditiveArithmetic>(_ a: T, _ b: T) -> (T, T, T) {
    var x = a
    x += b
    var y = a
    y -= b
    return (a + b, x, y)
}

@_semantics("optimize.sil.specialize.generic.never") @inline(never)
func genZero<T: AdditiveArithmetic>(_: T.Type) -> T { T.zero }

@_semantics("optimize.sil.specialize.generic.never") @inline(never)
func genSigned<T: SignedNumeric>(_ a: T) -> (T, T) {
    var b = a
    b.negate()
    return (-a, b)
}

@_semantics("optimize.sil.specialize.generic.never") @inline(never)
func genNumeric<T: Numeric>(_ a: T, _ b: T) -> (T, T, T.Magnitude, T) {
    var p = a
    p *= b
    let lit: T = 42
    return (a * b, p, a.magnitude, lit)
}

@_semantics("optimize.sil.specialize.generic.never") @inline(never)
func genExact<T: Numeric, S: BinaryInteger>(_: T.Type, _ v: S) -> T? {
    T(exactly: v)
}

@_semantics("optimize.sil.specialize.generic.never") @inline(never)
func genCompare<T: Comparable>(_ a: T, _ b: T) -> [Bool] {
    [a == b, a < b, a <= b, a >= b, a > b]
}

@_semantics("optimize.sil.specialize.generic.never") @inline(never)
func genSort<T: Comparable>(_ xs: [T]) -> [T] {
    xs.sorted()
}

@_semantics("optimize.sil.specialize.generic.never") @inline(never)
func genHashSet<T: Hashable>(_ xs: [T]) -> Int {
    Set(xs).count
}

@_semantics("optimize.sil.specialize.generic.never") @inline(never)
func genStride<T: Strideable>(_ start: T, _ end: T, _ step: T.Stride) -> (T.Stride, T, [T]) {
    let dist = start.distance(to: end)
    let adv = start.advanced(by: step)
    let seq = Array(stride(from: start, through: end, by: step))
    return (dist, adv, seq)
}

@_semantics("optimize.sil.specialize.generic.never") @inline(never)
func genFPConstants<T: FloatingPoint>(_: T.Type) -> (Int, T, T, T, T, T, T, T, T) {
    (T.radix, T.nan, T.signalingNaN, T.infinity, T.greatestFiniteMagnitude,
     T.pi, T.ulpOfOne, T.leastNormalMagnitude, T.leastNonzeroMagnitude)
}

@_semantics("optimize.sil.specialize.generic.never") @inline(never)
func genFPOps<T: FloatingPoint>(_ a: T, _ b: T, _ c: T) -> (T, T, T, T, T, T) {
    var q = a
    q /= b
    var rem = a
    rem.formRemainder(dividingBy: b)
    var trem = a
    trem.formTruncatingRemainder(dividingBy: b)
    var sq = c
    sq.formSquareRoot()
    var fma = c
    fma.addProduct(a, b)
    return (a / b, q, rem, trem, sq, fma)
}

@_semantics("optimize.sil.specialize.generic.never") @inline(never)
func genFPRound<T: FloatingPoint>(_ x: T) -> [T] {
    let rules: [FloatingPointRoundingRule] = [
        .toNearestOrEven, .toNearestOrAwayFromZero, .up, .down, .towardZero, .awayFromZero
    ]
    return rules.map { r in
        var y = x
        y.round(r)
        check(y.isEqual(to: x.rounded(r)) || (y.isNaN && x.rounded(r).isNaN), "round vs rounded")
        return y
    }
}

@_semantics("optimize.sil.specialize.generic.never") @inline(never)
func genFPProps<T: FloatingPoint>(_ x: T) -> (FloatingPointSign, T.Exponent, T, T, T, T, [Bool], FloatingPointClassification) {
    (x.sign, x.exponent, x.significand, x.ulp, x.nextUp, x.nextDown,
     [x.isNormal, x.isFinite, x.isZero, x.isSubnormal, x.isInfinite, x.isNaN, x.isSignalingNaN, x.isCanonical],
     x.floatingPointClass)
}

@_semantics("optimize.sil.specialize.generic.never") @inline(never)
func genFPMinMax<T: FloatingPoint>(_ a: T, _ b: T) -> (T, T, T, T) {
    (T.minimum(a, b), T.maximum(a, b), T.minimumMagnitude(a, b), T.maximumMagnitude(a, b))
}

@_semantics("optimize.sil.specialize.generic.never") @inline(never)
func genFPOrder<T: FloatingPoint>(_ a: T, _ b: T) -> [Bool] {
    [a.isEqual(to: b), a.isLess(than: b), a.isLessThanOrEqualTo(b), a.isTotallyOrdered(belowOrEqualTo: b)]
}

@_semantics("optimize.sil.specialize.generic.never") @inline(never)
func genFPInit<T: FloatingPoint, S: BinaryInteger>(_: T.Type, sign: FloatingPointSign, exp: T.Exponent, sig: T,
                                                   signOf: T, magOf: T, intVal: Int, binVal: S) -> (T, T, T, T, T?) {
    (T(sign: sign, exponent: exp, significand: sig),
     T(signOf: signOf, magnitudeOf: magOf),
     T(intVal),
     T(binVal),
     T(exactly: binVal))
}

@_semantics("optimize.sil.specialize.generic.never") @inline(never)
func genAssocTypes<T: FloatingPoint>(_: T.Type) -> (Any.Type, Any.Type, Any.Type, Any.Type) {
    (T.IntegerLiteralType.self, T.Magnitude.self, T.Stride.self, T.Exponent.self)
}

// 1. Associated types
let (litT, magT, strT, expT) = genAssocTypes(Float16.self)
check(litT == Int64.self, "IntegerLiteralType should be Int64, got \(litT)")
check(magT == Float16.self, "Magnitude should be Float16, got \(magT)")
check(strT == Float16.self, "Stride should be Float16, got \(strT)")
check(expT == Int.self, "Exponent should be Int, got \(expT)")

// 2. AdditiveArithmetic & SignedNumeric & Numeric
let z = genZero(Float16.self)
check(z.bitPattern == 0x0000, "zero")
let (sum, addEq, subEq) = genAdd(Float16(1.5), Float16(2.25))
check(sum.bitPattern == Float16(3.75).bitPattern, "1.5 + 2.25")
check(addEq.bitPattern == Float16(3.75).bitPattern, "1.5 += 2.25")
check(subEq.bitPattern == Float16(-0.75).bitPattern, "1.5 -= 2.25")

let (neg1, neg2) = genSigned(Float16(0.0))
check(neg1.bitPattern == 0x8000 && neg2.bitPattern == 0x8000, "negate +0.0 -> -0.0")
let (neg3, neg4) = genSigned(Float16(-3.5))
check(neg3.bitPattern == Float16(3.5).bitPattern && neg4.bitPattern == Float16(3.5).bitPattern, "negate -3.5")

let (prod, mulEq, mag, lit) = genNumeric(Float16(-6.5), Float16(4.0))
check(prod.bitPattern == Float16(-26.0).bitPattern, "mul")
check(mulEq.bitPattern == Float16(-26.0).bitPattern, "mulEq")
check(mag.bitPattern == Float16(6.5).bitPattern, "magnitude")
check(lit.bitPattern == Float16(42.0).bitPattern, "integerLiteral")

check(genExact(Float16.self, 2048)?.bitPattern == Float16(2048).bitPattern, "exact 2048")
check(genExact(Float16.self, 2049) == nil, "inexact 2049")
check(genExact(Float16.self, 65504)?.bitPattern == 0x7BFF, "exact 65504")
check(genExact(Float16.self, 65505) == nil, "inexact 65505")
check(genExact(Float16.self, Int.max) == nil, "inexact Int.max")
check(genExact(Float16.self, Int.min) == nil, "inexact Int.min")
check(genExact(Float16.self, UInt8(255))?.bitPattern == Float16(255).bitPattern, "exact UInt8(255)")

// 3. Comparable, Equatable, Hashable, Strideable
check(genCompare(Float16(-0.0), Float16(0.0)) == [true, false, true, true, false], "-0 vs +0")
check(genCompare(Float16.nan, Float16.nan) == [false, false, false, false, false], "nan vs nan")
check(genCompare(Float16(1.5), Float16(2.5)) == [false, true, true, false, false], "1.5 vs 2.5")

let sorted = genSort([Float16(3.0), Float16(-1.5), Float16(0.0), Float16(0.5), Float16(-10.0)])
check(sorted.map { $0.bitPattern } == [Float16(-10.0), Float16(-1.5), Float16(0.0), Float16(0.5), Float16(3.0)].map { $0.bitPattern }, "sort")

check(genHashSet([Float16(0.0), Float16(-0.0), Float16(1.5), Float16(1.5), Float16(-2.0)]) == 3, "Hashable Set dedup (-0 == +0)")
let ah1 = AnyHashable(Float16(0.0)), ah2 = AnyHashable(Float16(-0.0))
check(ah1 == ah2 && ah1.hashValue == ah2.hashValue, "AnyHashable -0 == +0")
check((ah1.base as? Float16)?.bitPattern == 0x0000, "AnyHashable base cast")

let (dist, adv, seq) = genStride(Float16(1.0), Float16(3.0), Float16(0.5))
check(dist.bitPattern == Float16(2.0).bitPattern, "stride distance")
check(adv.bitPattern == Float16(1.5).bitPattern, "stride advanced")
check(seq.map { $0.bitPattern } == [Float16(1.0), Float16(1.5), Float16(2.0), Float16(2.5), Float16(3.0)].map { $0.bitPattern }, "stride sequence")

// 4. FloatingPoint constants
let (radix, nanV, snanV, infV, maxV, piV, ulp1V, leastNormV, leastNzV) = genFPConstants(Float16.self)
check(radix == 2, "radix")
check(nanV.isNaN && !nanV.isSignalingNaN, "nan")
check(snanV.isNaN && snanV.isSignalingNaN && snanV.bitPattern == 0x7D00, "signalingNaN")
check(infV.bitPattern == 0x7C00, "infinity")
check(maxV.bitPattern == 0x7BFF, "greatestFiniteMagnitude")
check(piV.bitPattern == 0x4248, "pi")
check(ulp1V.bitPattern == 0x1400, "ulpOfOne")
check(leastNormV.bitPattern == 0x0400, "leastNormalMagnitude")
check(leastNzV.bitPattern == 0x0001, "leastNonzeroMagnitude")

// 5. FloatingPoint arithmetic, sqrt, remainder, FMA
let (div1, div2, rem, trem, sq, fma) = genFPOps(Float16(7.0), Float16(2.5), Float16(9.0))
check(div1.bitPattern == Float16(2.8).bitPattern && div2.bitPattern == div1.bitPattern, "div")
check(rem.bitPattern == Float16(-0.5).bitPattern, "remainder(7, 2.5) = -0.5")
check(trem.bitPattern == Float16(2.0).bitPattern, "truncatingRemainder(7, 2.5) = 2.0")
check(sq.bitPattern == Float16(3.0).bitPattern, "sqrt(9) = 3")
check(fma.bitPattern == Float16(26.5).bitPattern, "9 + 7*2.5 = 26.5")

// FMA precision test: (1 + 2^-10) * (1 - 2^-10) + (-1) = -2^-20 (exact in FMA, 0 if rounded early)
let aFma = Float16(bitPattern: 0x3C01) // 1 + 2^-10
let bFma = Float16(bitPattern: 0x3BFF) // 1 - 2^-11
let cFma = Float16(-1.0)
let (_, _, _, _, _, fmaPrec) = genFPOps(aFma, bFma, cFma)
// (1 + 2^-10)*(1 - 2^-11) - 1 = 2^-11 - 2^-21 -> nearest binary16 is 2^-11 - 2^-21 = (1024 - 1)*2^-21 = 0x13FF (2^-11 - 2^-21)
let expectedFma = Float16(Double(-1.0).addingProduct(Double(aFma), Double(bFma)))
check(fmaPrec.bitPattern == expectedFma.bitPattern, "FMA precision: got \(String(fmaPrec.bitPattern, radix: 16)) exp \(String(expectedFma.bitPattern, radix: 16))")

// 6. Rounding rules on 2.5, -2.5, 3.5, -0.25
let r25 = genFPRound(Float16(2.5)).map { $0.bitPattern }
check(r25 == [Float16(2), Float16(3), Float16(3), Float16(2), Float16(2), Float16(3)].map { $0.bitPattern }, "round 2.5")
let rm25 = genFPRound(Float16(-2.5)).map { $0.bitPattern }
check(rm25 == [Float16(-2), Float16(-3), Float16(-2), Float16(-3), Float16(-2), Float16(-3)].map { $0.bitPattern }, "round -2.5")
let r35 = genFPRound(Float16(3.5)).map { $0.bitPattern }
check(r35 == [Float16(4), Float16(4), Float16(4), Float16(3), Float16(3), Float16(4)].map { $0.bitPattern }, "round 3.5")
let rm025 = genFPRound(Float16(-0.25)).map { $0.bitPattern }
check(rm025 == [Float16(-0.0), Float16(-0.0), Float16(-0.0), Float16(-1.0), Float16(-0.0), Float16(-1.0)].map { $0.bitPattern }, "round -0.25")

// 7. Properties, subnormals, inf, nan, nextUp/nextDown, ulp
let p1 = genFPProps(Float16(1.5))
check(p1.0 == .plus && p1.1 == 0 && p1.2.bitPattern == Float16(1.5).bitPattern && p1.3.bitPattern == 0x1400 &&
      p1.4.bitPattern == 0x3E01 && p1.5.bitPattern == 0x3DFF &&
      p1.6 == [true, true, false, false, false, false, false, true] && p1.7 == .positiveNormal, "props 1.5")

let pSub = genFPProps(Float16(bitPattern: 0x8001)) // -leastNonzeroMagnitude (-2^-24)
check(pSub.0 == .minus && pSub.1 == -24 && pSub.2.bitPattern == Float16(1.0).bitPattern &&
      pSub.3.bitPattern == 0x0001 && pSub.4.bitPattern == 0x8000 && pSub.5.bitPattern == 0x8002 &&
      pSub.6 == [false, true, false, true, false, false, false, true] && pSub.7 == .negativeSubnormal, "props -subnormal")

let pNeg0 = genFPProps(Float16(bitPattern: 0x8000))
check(pNeg0.0 == .minus && pNeg0.1 == Int.min && pNeg0.2.bitPattern == 0x0000 &&
      pNeg0.3.bitPattern == 0x0001 && pNeg0.4.bitPattern == 0x0001 && pNeg0.5.bitPattern == 0x8001 &&
      pNeg0.6 == [false, true, true, false, false, false, false, true] && pNeg0.7 == .negativeZero, "props -0.0")

let pInf = genFPProps(Float16.infinity)
check(pInf.0 == .plus && pInf.1 == Int.max && pInf.2.bitPattern == 0x7C00 &&
      pInf.3.isNaN && pInf.4.bitPattern == 0x7C00 && pInf.5.bitPattern == 0x7BFF &&
      pInf.6 == [false, false, false, false, true, false, false, true] && pInf.7 == .positiveInfinity, "props +inf")

let pSNaN = genFPProps(Float16(bitPattern: 0x7D00))
check(pSNaN.1 == Int.max && pSNaN.2.bitPattern == 0x7D00 && pSNaN.3.isNaN &&
      pSNaN.4.isNaN && !pSNaN.4.isSignalingNaN &&
      pSNaN.6 == [false, false, false, false, false, true, true, true] && pSNaN.7 == .signalingNaN, "props sNaN")

// 8. minimum / maximum / minimumMagnitude / maximumMagnitude / totalOrder
let (mn, mx, mnM, mxM) = genFPMinMax(Float16(-3.0), Float16(2.0))
check(mn.bitPattern == Float16(-3.0).bitPattern && mx.bitPattern == Float16(2.0).bitPattern &&
      mnM.bitPattern == Float16(2.0).bitPattern && mxM.bitPattern == Float16(-3.0).bitPattern, "min/max")
let (mnNan, mxNan, _, _) = genFPMinMax(Float16.nan, Float16(5.0))
check(mnNan.bitPattern == Float16(5.0).bitPattern && mxNan.bitPattern == Float16(5.0).bitPattern, "min/max with NaN")

check(genFPOrder(Float16(-0.0), Float16(0.0)) == [true, false, true, true], "order -0 vs +0")
check(genFPOrder(Float16(0.0), Float16(-0.0)) == [true, false, true, false], "totalOrder +0 below -0 is false")
check(genFPOrder(Float16.infinity, Float16.nan) == [false, false, false, true], "totalOrder +inf below +nan")
check(genFPOrder(Float16(bitPattern: 0xFE00), -Float16.infinity) == [false, false, false, true], "totalOrder -nan below -inf")

// 9. Initializers (sign/exponent/significand, signOf/magnitudeOf, BinaryInteger)
let (i1, i2, i3, i4, i5) = genFPInit(Float16.self, sign: .minus, exp: 3, sig: Float16(1.25),
                                     signOf: Float16(-1.0), magOf: Float16(4.5), intVal: -100, binVal: Int16(512))
check(i1.bitPattern == Float16(-10.0).bitPattern, "init(sign:exp:sig)")
check(i2.bitPattern == Float16(-4.5).bitPattern, "init(signOf:magOf)")
check(i3.bitPattern == Float16(-100.0).bitPattern, "init(Int)")
check(i4.bitPattern == Float16(512.0).bitPattern, "init(BinaryInteger)")
check(i5?.bitPattern == Float16(512.0).bitPattern, "init?(exactly: BinaryInteger)")

let (iSub, _, _, _, _) = genFPInit(Float16.self, sign: .plus, exp: -24, sig: Float16(1.0),
                                   signOf: Float16(0), magOf: Float16(0), intVal: 0, binVal: Int(0))
check(iSub.bitPattern == 0x0001, "init(sign: .plus, exp: -24, sig: 1.0) -> subnormal")

// 10. Existentials & dynamic conformance lookup (swift_conformsToProtocol)
let anyVal: Any = Float16(6.25)
check(anyVal is any FloatingPoint, "dynamic conformance Any -> any FloatingPoint")
check(anyVal is any SignedNumeric, "dynamic conformance Any -> any SignedNumeric")
check(anyVal is any AdditiveArithmetic, "dynamic conformance Any -> any AdditiveArithmetic")
check(anyVal is any Hashable, "dynamic conformance Any -> any Hashable")
if let fp = anyVal as? any FloatingPoint {
    check(!fp.isNaN && fp.isFinite && fp.sign == .plus, "existential FloatingPoint dispatch")
} else {
    check(false, "cast to any FloatingPoint failed")
}
func openNegate<T: SignedNumeric>(_ x: T) -> Any { -x }
if let sn = anyVal as? any SignedNumeric {
    let negAny: Any = openNegate(sn)
    check((negAny as? Float16)?.bitPattern == Float16(-6.25).bitPattern, "existential SignedNumeric prefix -")
} else {
    check(false, "cast to any SignedNumeric failed")
}

if failures > 0 {
    fputs("FAILED: \(failures) checks\n", stderr)
    exit(1)
}
print("OK: float16-protocols passed")
