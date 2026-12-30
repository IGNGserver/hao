// Native implementations of Swift entry points absent from Intel overlays.
// Loaded only when a guest imports one of those entry points, not by libhao's
// ordinary startup. Swift manages generic buffer callbacks and Array ownership.
import Accelerate

// The original entry point constrains U.Element to Float16. Intel Swift cannot
// name that type, but its guest metadata has the binary16 layout installed by
// swift.c. Keep U generic: callers may supply any AccelerateBuffer conformance.
@_silgen_name("hao_swift_float16_to_float")
public func float16ToFloat<U: AccelerateBuffer>(_ source: U) -> [Float] {
    precondition(MemoryLayout<U.Element>.stride == 2)
    return source.withUnsafeBufferPointer { input in
        if input.isEmpty { return [] }
        return Array<Float>(unsafeUninitializedCapacity: input.count) { output, initialized in
            var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: input.baseAddress!),
                                    height: 1, width: UInt(input.count), rowBytes: input.count * 2)
            var dst = vImage_Buffer(data: output.baseAddress!, height: 1,
                                    width: UInt(input.count), rowBytes: input.count * 4)
            let error = vImageConvert_Planar16FtoPlanarF(&src, &dst, vImage_Flags(kvImageNoFlags))
            precondition(error == kvImageNoError)
            initialized = input.count
        }
    }
}

// IEEE 754 binary16 implementation backing Swift.Float16's FloatingPoint
// protocol hierarchy on x86_64, where libswiftCore omits Float16 conformances.
// Layout is identical to arm64 Swift.Float16 (2-byte POD, no extra inhabitants).
@frozen
public struct HaoFloat16: FloatingPoint, Hashable, Sendable {
    public typealias IntegerLiteralType = Int64
    public typealias Magnitude = HaoFloat16
    public typealias Stride = HaoFloat16
    public typealias Exponent = Int

    public var _bits: UInt16

    @inline(__always)
    public init(_bits: UInt16) {
        self._bits = _bits
    }

    @inline(__always)
    private static func toDouble(_ bits: UInt16) -> Double {
        let sign = UInt64(bits & 0x8000) << 48
        let exp = Int((bits >> 10) & 0x1F)
        let mant = UInt64(bits & 0x03FF)
        if exp == 0 {
            if mant == 0 { return Double(bitPattern: sign) }
            let shift = mant.leadingZeroBitCount - 53
            let normMant = (mant << shift) & 0x03FF
            let dExp = UInt64(1023 - 14 - shift)
            return Double(bitPattern: sign | (dExp << 52) | (normMant << 42))
        }
        if exp == 31 {
            return Double(bitPattern: sign | 0x7FF0_0000_0000_0000 | (mant << 42))
        }
        let dExp = UInt64(exp - 15 + 1023)
        return Double(bitPattern: sign | (dExp << 52) | (mant << 42))
    }

    @inline(__always)
    private static func fromDouble(_ value: Double) -> UInt16 {
        let b = value.bitPattern
        let sign = UInt16((b >> 48) & 0x8000)
        let exp = Int((b >> 52) & 0x7FF) - 1023
        let mant = b & 0x000F_FFFF_FFFF_FFFF
        if exp == 1024 {
            if mant == 0 { return sign | 0x7C00 }
            return sign | 0x7E00 | UInt16(mant >> 42)
        }
        if exp > 15 { return sign | 0x7C00 }
        if exp >= -14 {
            let hExp = UInt16(exp + 15)
            let top = mant >> 42
            let roundBit = (mant >> 41) & 1
            let sticky = (mant & ((UInt64(1) << 41) - 1)) != 0
            let inc: UInt16 = (roundBit == 1 && (sticky || (top & 1) == 1)) ? 1 : 0
            return sign | (((hExp << 10) | UInt16(top)) + inc)
        }
        if exp >= -25 {
            let sig = (UInt64(1) << 52) | mant
            let shift = (-14 - exp) + 42
            let top = sig >> shift
            let roundBit = (sig >> (shift - 1)) & 1
            let sticky = (sig & ((UInt64(1) << (shift - 1)) - 1)) != 0
            let inc: UInt16 = (roundBit == 1 && (sticky || (top & 1) == 1)) ? 1 : 0
            return sign | (UInt16(top) + inc)
        }
        return sign
    }

    // MARK: - Static constants
    public static var radix: Int { 2 }
    public static var zero: HaoFloat16 { HaoFloat16(_bits: 0x0000) }
    public static var nan: HaoFloat16 { HaoFloat16(_bits: 0x7E00) }
    public static var signalingNaN: HaoFloat16 { HaoFloat16(_bits: 0x7D00) }
    public static var infinity: HaoFloat16 { HaoFloat16(_bits: 0x7C00) }
    public static var greatestFiniteMagnitude: HaoFloat16 { HaoFloat16(_bits: 0x7BFF) }
    public static var pi: HaoFloat16 { HaoFloat16(_bits: 0x4248) }
    public static var ulpOfOne: HaoFloat16 { HaoFloat16(_bits: 0x1400) }
    public static var leastNormalMagnitude: HaoFloat16 { HaoFloat16(_bits: 0x0400) }
    public static var leastNonzeroMagnitude: HaoFloat16 { HaoFloat16(_bits: 0x0001) }

    // MARK: - Initializers
    public init(integerLiteral value: Int64) {
        self._bits = HaoFloat16.fromDouble(Double(value))
    }

    public init(_ value: Int) {
        self._bits = HaoFloat16.fromDouble(Double(value))
    }

    public init<Source: BinaryInteger>(_ value: Source) {
        self._bits = HaoFloat16.fromDouble(Double(value))
    }

    public init?<Source: BinaryInteger>(exactly value: Source) {
        guard let d = Double(exactly: value) else { return nil }
        let bits = HaoFloat16.fromDouble(d)
        guard (bits & 0x7C00) != 0x7C00, HaoFloat16.toDouble(bits) == d else { return nil }
        self._bits = bits
    }

    public init(sign: FloatingPointSign, exponent: Int, significand: HaoFloat16) {
        let clampedExp = max(-2000, min(2000, exponent))
        let d = Double(sign: sign, exponent: clampedExp, significand: HaoFloat16.toDouble(significand._bits))
        self._bits = HaoFloat16.fromDouble(d)
    }

    public init(signOf: HaoFloat16, magnitudeOf: HaoFloat16) {
        self._bits = (signOf._bits & 0x8000) | (magnitudeOf._bits & 0x7FFF)
    }

    // MARK: - Properties & Classification
    public var sign: FloatingPointSign {
        (_bits & 0x8000) == 0 ? .plus : .minus
    }

    public var magnitude: HaoFloat16 {
        HaoFloat16(_bits: _bits & 0x7FFF)
    }

    public var exponent: Int {
        let e = Int((_bits >> 10) & 0x1F)
        if e == 31 { return Int.max }
        if e == 0 {
            let m = _bits & 0x03FF
            if m == 0 { return Int.min }
            return -14 - (m.leadingZeroBitCount - 5)
        }
        return e - 15
    }

    public var significand: HaoFloat16 {
        let e = (_bits >> 10) & 0x1F
        let m = _bits & 0x03FF
        if e == 31 {
            return m == 0 ? .infinity : self
        }
        if e == 0 {
            if m == 0 { return .zero }
            let shift = m.leadingZeroBitCount - 5
            let normMant = (m << shift) & 0x03FF
            return HaoFloat16(_bits: 0x3C00 | normMant)
        }
        return HaoFloat16(_bits: 0x3C00 | m)
    }

    public var ulp: HaoFloat16 {
        if !isFinite { return .nan }
        let e = Int((_bits >> 10) & 0x1F)
        if e > 10 { return HaoFloat16(_bits: UInt16((e - 10) << 10)) }
        if e >= 1 { return HaoFloat16(_bits: UInt16(1) << (e - 1)) }
        return .leastNonzeroMagnitude
    }

    public var nextUp: HaoFloat16 {
        if isNaN { return HaoFloat16(_bits: _bits | 0x0200) }
        if _bits == 0x7C00 { return self }
        if isZero { return .leastNonzeroMagnitude }
        if (_bits & 0x8000) == 0 { return HaoFloat16(_bits: _bits + 1) }
        return HaoFloat16(_bits: _bits - 1)
    }

    public var nextDown: HaoFloat16 {
        -((-self).nextUp)
    }

    public var isNormal: Bool {
        let e = (_bits >> 10) & 0x1F
        return e >= 1 && e <= 30
    }

    public var isFinite: Bool {
        (_bits & 0x7C00) != 0x7C00
    }

    public var isZero: Bool {
        (_bits & 0x7FFF) == 0
    }

    public var isSubnormal: Bool {
        (_bits & 0x7C00) == 0 && (_bits & 0x03FF) != 0
    }

    public var isInfinite: Bool {
        (_bits & 0x7FFF) == 0x7C00
    }

    public var isNaN: Bool {
        (_bits & 0x7FFF) > 0x7C00
    }

    public var isSignalingNaN: Bool {
        isNaN && (_bits & 0x0200) == 0
    }

    public var isCanonical: Bool {
        true
    }

    public var floatingPointClass: FloatingPointClassification {
        let mag = _bits & 0x7FFF
        if mag > 0x7C00 {
            return (_bits & 0x0200) == 0 ? .signalingNaN : .quietNaN
        }
        let neg = (_bits & 0x8000) != 0
        if mag == 0x7C00 { return neg ? .negativeInfinity : .positiveInfinity }
        if mag == 0 { return neg ? .negativeZero : .positiveZero }
        if mag < 0x0400 { return neg ? .negativeSubnormal : .positiveSubnormal }
        return neg ? .negativeNormal : .positiveNormal
    }

    // MARK: - Arithmetic
    public static prefix func - (x: HaoFloat16) -> HaoFloat16 {
        HaoFloat16(_bits: x._bits ^ 0x8000)
    }

    public mutating func negate() {
        _bits ^= 0x8000
    }

    public static func + (lhs: HaoFloat16, rhs: HaoFloat16) -> HaoFloat16 {
        HaoFloat16(_bits: fromDouble(toDouble(lhs._bits) + toDouble(rhs._bits)))
    }

    public static func += (lhs: inout HaoFloat16, rhs: HaoFloat16) {
        lhs = lhs + rhs
    }

    public static func - (lhs: HaoFloat16, rhs: HaoFloat16) -> HaoFloat16 {
        HaoFloat16(_bits: fromDouble(toDouble(lhs._bits) - toDouble(rhs._bits)))
    }

    public static func -= (lhs: inout HaoFloat16, rhs: HaoFloat16) {
        lhs = lhs - rhs
    }

    public static func * (lhs: HaoFloat16, rhs: HaoFloat16) -> HaoFloat16 {
        HaoFloat16(_bits: fromDouble(toDouble(lhs._bits) * toDouble(rhs._bits)))
    }

    public static func *= (lhs: inout HaoFloat16, rhs: HaoFloat16) {
        lhs = lhs * rhs
    }

    public static func / (lhs: HaoFloat16, rhs: HaoFloat16) -> HaoFloat16 {
        HaoFloat16(_bits: fromDouble(toDouble(lhs._bits) / toDouble(rhs._bits)))
    }

    public static func /= (lhs: inout HaoFloat16, rhs: HaoFloat16) {
        lhs = lhs / rhs
    }

    public func remainder(dividingBy other: HaoFloat16) -> HaoFloat16 {
        HaoFloat16(_bits: HaoFloat16.fromDouble(HaoFloat16.toDouble(_bits).remainder(dividingBy: HaoFloat16.toDouble(other._bits))))
    }

    public mutating func formRemainder(dividingBy other: HaoFloat16) {
        self = remainder(dividingBy: other)
    }

    public func truncatingRemainder(dividingBy other: HaoFloat16) -> HaoFloat16 {
        HaoFloat16(_bits: HaoFloat16.fromDouble(HaoFloat16.toDouble(_bits).truncatingRemainder(dividingBy: HaoFloat16.toDouble(other._bits))))
    }

    public mutating func formTruncatingRemainder(dividingBy other: HaoFloat16) {
        self = truncatingRemainder(dividingBy: other)
    }

    public func squareRoot() -> HaoFloat16 {
        HaoFloat16(_bits: HaoFloat16.fromDouble(HaoFloat16.toDouble(_bits).squareRoot()))
    }

    public mutating func formSquareRoot() {
        self = squareRoot()
    }

    public func addingProduct(_ lhs: HaoFloat16, _ rhs: HaoFloat16) -> HaoFloat16 {
        HaoFloat16(_bits: HaoFloat16.fromDouble(
            HaoFloat16.toDouble(_bits).addingProduct(HaoFloat16.toDouble(lhs._bits), HaoFloat16.toDouble(rhs._bits))))
    }

    public mutating func addProduct(_ lhs: HaoFloat16, _ rhs: HaoFloat16) {
        self = addingProduct(lhs, rhs)
    }

    public func rounded(_ rule: FloatingPointRoundingRule) -> HaoFloat16 {
        HaoFloat16(_bits: HaoFloat16.fromDouble(HaoFloat16.toDouble(_bits).rounded(rule)))
    }

    public mutating func round(_ rule: FloatingPointRoundingRule) {
        self = rounded(rule)
    }

    public static func minimum(_ x: HaoFloat16, _ y: HaoFloat16) -> HaoFloat16 {
        HaoFloat16(_bits: fromDouble(Double.minimum(toDouble(x._bits), toDouble(y._bits))))
    }

    public static func maximum(_ x: HaoFloat16, _ y: HaoFloat16) -> HaoFloat16 {
        HaoFloat16(_bits: fromDouble(Double.maximum(toDouble(x._bits), toDouble(y._bits))))
    }

    public static func minimumMagnitude(_ x: HaoFloat16, _ y: HaoFloat16) -> HaoFloat16 {
        HaoFloat16(_bits: fromDouble(Double.minimumMagnitude(toDouble(x._bits), toDouble(y._bits))))
    }

    public static func maximumMagnitude(_ x: HaoFloat16, _ y: HaoFloat16) -> HaoFloat16 {
        HaoFloat16(_bits: fromDouble(Double.maximumMagnitude(toDouble(x._bits), toDouble(y._bits))))
    }

    // MARK: - Comparison, Ordering, Hashing & Strideable
    public func isEqual(to other: HaoFloat16) -> Bool {
        HaoFloat16.toDouble(_bits) == HaoFloat16.toDouble(other._bits)
    }

    public static func == (lhs: HaoFloat16, rhs: HaoFloat16) -> Bool {
        lhs.isEqual(to: rhs)
    }

    public func isLess(than other: HaoFloat16) -> Bool {
        HaoFloat16.toDouble(_bits) < HaoFloat16.toDouble(other._bits)
    }

    public func isLessThanOrEqualTo(_ other: HaoFloat16) -> Bool {
        HaoFloat16.toDouble(_bits) <= HaoFloat16.toDouble(other._bits)
    }

    public static func < (lhs: HaoFloat16, rhs: HaoFloat16) -> Bool {
        lhs.isLess(than: rhs)
    }

    public static func <= (lhs: HaoFloat16, rhs: HaoFloat16) -> Bool {
        lhs.isLessThanOrEqualTo(rhs)
    }

    public static func >= (lhs: HaoFloat16, rhs: HaoFloat16) -> Bool {
        rhs.isLessThanOrEqualTo(lhs)
    }

    public static func > (lhs: HaoFloat16, rhs: HaoFloat16) -> Bool {
        rhs.isLess(than: lhs)
    }

    public func isTotallyOrdered(belowOrEqualTo other: HaoFloat16) -> Bool {
        let aMask = Int16(bitPattern: _bits) >> 15
        let bMask = Int16(bitPattern: other._bits) >> 15
        let aKey = Int16(bitPattern: _bits ^ (UInt16(bitPattern: aMask) & 0x7FFF))
        let bKey = Int16(bitPattern: other._bits ^ (UInt16(bitPattern: bMask) & 0x7FFF))
        return aKey <= bKey
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine((_bits & 0x7FFF) == 0 ? UInt16(0) : _bits)
    }

    public func distance(to other: HaoFloat16) -> HaoFloat16 {
        other - self
    }

    public func advanced(by n: HaoFloat16) -> HaoFloat16 {
        self + n
    }
}

@_cdecl("hao_swift_float16_donor_metadata")
public func haoSwiftFloat16DonorMetadata() -> UnsafeRawPointer {
    unsafeBitCast(HaoFloat16.self as Any.Type, to: UnsafeRawPointer.self)
}
