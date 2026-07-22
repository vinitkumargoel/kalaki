import Foundation
import MongoKitten

/// A 128-bit unsigned integer built from two 64-bit halves — just enough arithmetic to convert
/// a decimal128 coefficient to and from its decimal digits.
public struct UInt128Bits: Equatable, Sendable {
    public var high: UInt64
    public var low: UInt64

    public static let zero = UInt128Bits(high: 0, low: 0)

    public var isZero: Bool { high == 0 && low == 0 }

    /// `self = self * 10 + digit`. Returns `false` on overflow.
    @discardableResult
    public mutating func multiplyBy10Adding(_ digit: UInt8) -> Bool {
        var limbs = self.limbs
        var carry = UInt64(digit)
        for index in (0 ..< 4).reversed() {
            let product = UInt64(limbs[index]) * 10 + carry
            limbs[index] = UInt32(truncatingIfNeeded: product)
            carry = product >> 32
        }
        self = UInt128Bits(limbs: limbs)
        return carry == 0
    }

    /// Divides by ten, returning the quotient and the remainder digit.
    public func dividedBy10() -> (quotient: UInt128Bits, remainder: UInt8) {
        var limbs = self.limbs
        var remainder: UInt64 = 0
        for index in 0 ..< 4 {
            let current = (remainder << 32) | UInt64(limbs[index])
            limbs[index] = UInt32(current / 10)
            remainder = current % 10
        }
        return (UInt128Bits(limbs: limbs), UInt8(remainder))
    }

    private var limbs: [UInt32] {
        [
            UInt32(truncatingIfNeeded: high >> 32),
            UInt32(truncatingIfNeeded: high),
            UInt32(truncatingIfNeeded: low >> 32),
            UInt32(truncatingIfNeeded: low),
        ]
    }

    private init(limbs: [UInt32]) {
        high = UInt64(limbs[0]) << 32 | UInt64(limbs[1])
        low = UInt64(limbs[2]) << 32 | UInt64(limbs[3])
    }

    public init(high: UInt64, low: UInt64) {
        self.high = high
        self.low = low
    }

    /// Builds the value from a run of ASCII decimal digits. Returns `nil` on overflow.
    public init?(decimalDigits digits: some Sequence<UInt8>) {
        var value = UInt128Bits.zero
        for digit in digits {
            guard value.multiplyBy10Adding(digit) else { return nil }
        }
        self = value
    }

    /// Decimal digits, most significant first. Zero renders as `"0"`.
    public var decimalDigits: [UInt8] {
        if isZero { return [0] }
        var digits: [UInt8] = []
        digits.reserveCapacity(39)
        var value = self
        while !value.isZero {
            let (quotient, remainder) = value.dividedBy10()
            digits.append(remainder)
            value = quotient
        }
        return digits.reversed()
    }

    public static func < (lhs: UInt128Bits, rhs: UInt128Bits) -> Bool {
        lhs.high == rhs.high ? lhs.low < rhs.low : lhs.high < rhs.high
    }
}

/// A BSON `Decimal128`, decoded from its IEEE 754-2008 BID wire form.
///
/// See ``RawBSON`` for why Kalaki carries decimal128 values itself instead of using the driver's
/// `Decimal128` stub. Every value the app renders flows through here, so `description` is the
/// single definition of how a decimal128 looks in Kalaki.
public struct KalakiDecimal128: Hashable, Sendable, CustomStringConvertible {

    /// Upper 64 wire bits: sign, combination field, exponent and the top significand bits.
    public let high: UInt64

    /// Lower 64 wire bits of the significand.
    public let low: UInt64

    /// Exponent bias for decimal128 (IEEE 754-2008 §3.5).
    static let exponentBias = 6176

    /// Largest exponent a canonical decimal128 can carry.
    static let maximumExponent = 6111

    /// Smallest exponent a canonical decimal128 can carry.
    static let minimumExponent = -6176

    /// Maximum number of significant decimal digits.
    static let maximumDigits = 34

    /// 10^34 − 1: the largest canonical coefficient. Anything above is non-canonical and,
    /// per the BSON spec, reads back as zero.
    static let maximumCoefficient = UInt128Bits(
        decimalDigits: Array(repeating: UInt8(9), count: maximumDigits)
    ) ?? .zero

    public init(high: UInt64, low: UInt64) {
        self.high = high
        self.low = low
    }

    /// Decodes the 16-byte little-endian wire representation.
    public init?(rawLittleEndian bytes: [UInt8]) {
        guard bytes.count == 16 else { return nil }
        var low: UInt64 = 0
        var high: UInt64 = 0
        for index in 0 ..< 8 {
            low |= UInt64(bytes[index]) << (8 * UInt64(index))
            high |= UInt64(bytes[index + 8]) << (8 * UInt64(index))
        }
        self.init(high: high, low: low)
    }

    /// The 16-byte little-endian wire representation.
    public var rawLittleEndianBytes: [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(16)
        for index in 0 ..< 8 { bytes.append(UInt8(truncatingIfNeeded: low >> (8 * UInt64(index)))) }
        for index in 0 ..< 8 { bytes.append(UInt8(truncatingIfNeeded: high >> (8 * UInt64(index)))) }
        return bytes
    }

    // MARK: - Classification

    public var isNegative: Bool { high >> 63 == 1 }

    private var combinationField: UInt64 { (high >> 58) & 0b11111 }

    public var isNaN: Bool { combinationField == 0b11111 }

    public var isInfinite: Bool { combinationField == 0b11110 }

    /// Unbiased decimal exponent. Meaningless for NaN/infinity.
    public var exponent: Int {
        if combinationField >> 3 == 0b11 {
            return Int((high >> 47) & 0x3FFF) - Self.exponentBias
        }
        return Int((high >> 49) & 0x3FFF) - Self.exponentBias
    }

    /// The unsigned 128-bit coefficient. Non-canonical coefficients decode as zero.
    public var coefficient: UInt128Bits {
        let significandMSB: UInt64
        if combinationField >> 3 == 0b11 {
            significandMSB = 0b1000 | ((high >> 46) & 1)
        } else {
            significandMSB = (high >> 46) & 0b111
        }
        let value = UInt128Bits(
            high: (high & 0x3FFF_FFFF_FFFF) | ((significandMSB & 0xF) << 46),
            low: low
        )
        // A coefficient above 10^34 − 1 is not representable and the spec says to read it as 0.
        if UInt128Bits.max34Exceeded(value) { return .zero }
        return value
    }

    // MARK: - Rendering

    /// The exact decimal string, following the BSON Decimal128 "to string" rules (which are
    /// IEEE 754-2008 `convertToDecimalCharacter`): plain notation when the exponent is ≤ 0 and
    /// the adjusted exponent is ≥ −6, scientific notation otherwise. Never lossy, never a
    /// `Double` round-trip.
    public var description: String {
        if isNaN { return "NaN" }
        if isInfinite { return isNegative ? "-Infinity" : "Infinity" }

        let digits = coefficient.decimalDigits
        let digitCount = digits.count
        let exponent = self.exponent
        let adjustedExponent = exponent + digitCount - 1

        var text: String
        if exponent > 0 || adjustedExponent < -6 {
            // Scientific notation: d[.ddd]E±xx
            text = String(UnicodeScalar(UInt8(48 + digits[0])))
            if digitCount > 1 {
                text += "." + String(digits.dropFirst().map { Character(UnicodeScalar(UInt8(48 + $0))) })
            }
            text += "E" + (adjustedExponent < 0 ? "-" : "+") + String(abs(adjustedExponent))
        } else if exponent == 0 {
            text = String(digits.map { Character(UnicodeScalar(UInt8(48 + $0))) })
        } else {
            let radixPosition = digitCount + exponent
            let characters = digits.map { Character(UnicodeScalar(UInt8(48 + $0))) }
            if radixPosition > 0 {
                text = String(characters[0 ..< radixPosition]) + "." + String(characters[radixPosition...])
            } else {
                text = "0." + String(repeating: "0", count: -radixPosition) + String(characters)
            }
        }

        return isNegative ? "-" + text : text
    }

    // MARK: - Parsing

    /// Parses a decimal literal into a canonical decimal128.
    ///
    /// Accepts `NaN`, `Infinity`/`Inf` (optionally signed), and any finite decimal with an
    /// optional fraction and an optional `E±n` exponent. Coefficients longer than 34 significant
    /// digits are rounded half-even, exactly as the server does.
    public static func parse(_ text: String) throws -> KalakiDecimal128 {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            throw KalakiError.parse("Empty decimal literal", position: nil)
        }

        var characters = Array(trimmed)
        var negative = false
        if characters.first == "-" { negative = true; characters.removeFirst() }
        else if characters.first == "+" { characters.removeFirst() }

        switch String(characters).lowercased() {
        case "nan":
            return KalakiDecimal128(high: negative ? 0xFC00_0000_0000_0000 : 0x7C00_0000_0000_0000, low: 0)
        case "inf", "infinity":
            return KalakiDecimal128(high: negative ? 0xF800_0000_0000_0000 : 0x7800_0000_0000_0000, low: 0)
        default:
            break
        }

        var digits: [UInt8] = []
        var sawDigit = false
        var sawDot = false
        var fractionDigits = 0
        var index = 0

        while index < characters.count {
            let character = characters[index]
            if character.isNumber, let value = character.wholeNumberValue {
                digits.append(UInt8(value))
                sawDigit = true
                if sawDot { fractionDigits += 1 }
                index += 1
            } else if character == "." && !sawDot {
                sawDot = true
                index += 1
            } else if character == "e" || character == "E" {
                break
            } else {
                throw KalakiError.parse("Invalid character '\(character)' in decimal literal", position: nil)
            }
        }

        guard sawDigit else {
            throw KalakiError.parse("Decimal literal '\(text)' has no digits", position: nil)
        }

        var exponent = -fractionDigits
        if index < characters.count {
            index += 1  // consume e/E
            let exponentText = String(characters[index...])
            guard let exponentValue = Int(exponentText) else {
                throw KalakiError.parse("Invalid exponent '\(exponentText)' in decimal literal", position: nil)
            }
            exponent += exponentValue
        }

        // Drop leading zeros; keep one digit if the value is zero.
        while digits.count > 1 && digits.first == 0 { digits.removeFirst() }

        // Round half-even down to 34 significant digits.
        if digits.count > maximumDigits {
            let dropped = Array(digits[maximumDigits...])
            var kept = Array(digits[0 ..< maximumDigits])
            exponent += dropped.count

            let roundUp: Bool
            if dropped[0] > 5 {
                roundUp = true
            } else if dropped[0] < 5 {
                roundUp = false
            } else if dropped.dropFirst().contains(where: { $0 != 0 }) {
                roundUp = true
            } else {
                roundUp = kept[kept.count - 1] % 2 == 1
            }

            if roundUp {
                var carryIndex = kept.count - 1
                var carry = true
                while carry && carryIndex >= 0 {
                    if kept[carryIndex] == 9 {
                        kept[carryIndex] = 0
                        carryIndex -= 1
                    } else {
                        kept[carryIndex] += 1
                        carry = false
                    }
                }
                if carry {
                    kept.insert(1, at: 0)
                    kept.removeLast()
                    exponent += 1
                }
            }
            digits = kept
        }

        // Clamp the exponent into range by shifting zeros between coefficient and exponent.
        let isZero = digits.allSatisfy { $0 == 0 }
        while exponent > maximumExponent && digits.count < maximumDigits {
            digits.append(0)
            exponent -= 1
        }
        while exponent > maximumExponent && isZero {
            exponent -= 1  // zero coefficient: exponent is free to move down
        }
        while exponent < minimumExponent && digits.count > 1 && digits.last == 0 {
            digits.removeLast()
            exponent += 1
        }
        while exponent < minimumExponent && isZero {
            exponent += 1
        }
        guard exponent >= minimumExponent, exponent <= maximumExponent else {
            throw KalakiError.parse(
                "Decimal literal '\(text)' is outside the decimal128 exponent range",
                position: nil
            )
        }

        guard let coefficient = UInt128Bits(decimalDigits: digits),
              !UInt128Bits.max34Exceeded(coefficient) else {
            throw KalakiError.parse("Decimal literal '\(text)' has too many significant digits", position: nil)
        }

        return KalakiDecimal128(coefficient: coefficient, exponent: exponent, negative: negative)
    }

    /// Encodes a canonical (never non-canonical, never large-form) decimal128.
    ///
    /// The large "11" combination form is unreachable for real values: the biggest legal
    /// coefficient, 10^34 − 1 ≈ 9.99e33, is below 2^113 ≈ 1.04e34, so the compact form always
    /// fits.
    public init(coefficient: UInt128Bits, exponent: Int, negative: Bool) {
        let biased = UInt64(exponent + Self.exponentBias)
        var high = (coefficient.high & 0x1_FFFF_FFFF_FFFF) | (biased << 49)
        if negative { high |= 0x8000_0000_0000_0000 }
        self.high = high
        self.low = coefficient.low
    }

    // MARK: - Bridging to the driver's stub type

    /// The raw `low`/`high` stored inside the driver's `Decimal128` stub, read through `Mirror`.
    ///
    /// The stub keeps both fields `internal` and exposes no accessor, so reflection is the only
    /// way in. The values are **not** the IEEE halves: the decoder reads them with NIO's default
    /// big-endian order out of little-endian wire bytes (see ``RawBSON``), so each half comes back
    /// byte-reversed. ``fromLibraryValue(_:)`` undoes that.
    public static func libraryBits(_ value: Decimal128) -> (high: UInt64, low: UInt64)? {
        var low: UInt64?
        var high: UInt64?
        for child in Mirror(reflecting: value).children {
            switch child.label {
            case "low": low = child.value as? UInt64
            case "high": high = child.value as? UInt64
            default: break
            }
        }
        guard let low, let high else { return nil }
        return (high, low)
    }

    /// Recovers a usable decimal128 from the driver's stub, or `nil` when the bits are gone.
    ///
    /// Two decode paths exist inside the BSON package and only one of them is usable:
    /// * `Document+Mutations` (what subscripting uses) reads `low` at `offset` and `high` at
    ///   `offset + 8` — correct offsets, wrong endianness. Byte-swapping both halves restores the
    ///   exact IEEE value, which is what this returns.
    /// * `Document+Cache` reads **both** halves at `offset`, so `high == low` and the sign and
    ///   exponent are irretrievably lost. That case is detected and reported as `nil` rather than
    ///   rendered as a plausible-looking wrong number.
    ///
    /// Server documents never take either path — ``RawBSON`` rewrites decimal128 elements into
    /// sentinel binaries before the driver decodes them — so this is the safety net for values
    /// that reach Kalaki some other way.
    public static func fromLibraryValue(_ value: Decimal128) -> KalakiDecimal128? {
        guard let bits = libraryBits(value) else { return nil }
        // Both halves decoded from the same offset: unrecoverable.
        guard bits.high != bits.low else { return nil }
        return KalakiDecimal128(high: bits.high.byteSwapped, low: bits.low.byteSwapped)
    }
}

extension UInt128Bits {
    /// True when `value` exceeds 10^34 − 1.
    static func max34Exceeded(_ value: UInt128Bits) -> Bool {
        KalakiDecimal128.maximumCoefficient < value
    }
}
