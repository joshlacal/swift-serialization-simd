//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

/// Types that can be encoded to CBOR via `CBORDirectEncoder`.
@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
public protocol CBOREncodable: ~Copyable {
    func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding)

    /// Internal hook allowing `[UInt8]` and `InlineArray<N, UInt8>` to encode as a major-2 byte string (`bstr`)
    /// even in generic `[Element]` contexts and Embedded Swift without metatype equality.
    static func _encodeCBORArraySpan(_ span: Span<Self>, to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding)
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension CBOREncodable where Self: ~Copyable {
#if hasFeature(Embedded)
    @inlinable
    @inline(never)
    @_optimize(size)
    public static func _encodeCBORArraySpan(_ span: Span<Self>, to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder.encodeArray(elementCount: span.count) { arrayEncoder throws(CodingError.Encoding) in
            for i in span.indices {
                try arrayEncoder.encode(span[i])
            }
        }
    }
#else
    @inline(never)
    @_optimize(size)
    public static func _encodeCBORArraySpan(_ span: Span<Self>, to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder.encodeArray(elementCount: span.count) { arrayEncoder throws(CodingError.Encoding) in
            for i in span.indices {
                try arrayEncoder.encode(span[i])
            }
        }
    }
#endif
}

/// Types that can be encoded to CBOR with an explicit encoding context.
@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
public protocol CBOREncodableWithContext: ~Copyable {
    associatedtype CBOREncodingContext: ~Copyable & ~Escapable
    @_lifetime(encoder: copy encoder)
    func encode(to encoder: inout CBORDirectEncoder, context: inout CBOREncodingContext) throws(CodingError.Encoding)
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension CBOREncodableWithContext where Self: ~Copyable, CBOREncodingContext: Copyable {
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(encoder: copy encoder)
    public func encode(to encoder: inout CBORDirectEncoder, context: CBOREncodingContext) throws(CodingError.Encoding) {
        var mutableContext = context
        try self.encode(to: &encoder, context: &mutableContext)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
public protocol CBOREncodingStrategy {
    associatedtype Value: ~Copyable
    func encode(_ value: borrowing Value, to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding)
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
public protocol CBOROptimizedEncodingField: StaticStringEncodingField, ~Escapable {}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension CBORDirectEncoder {
    @_alwaysEmitIntoClient
    @inline(__always)
    public mutating func encode<S: CBOREncodingStrategy>(_ value: borrowing S.Value, using strategy: S) throws(CodingError.Encoding) {
        try strategy.encode(value, to: &self)
    }

    @_alwaysEmitIntoClient
    @inline(__always)
    public mutating func encode<S: CBOREncodingStrategy>(_ value: borrowing S.Value, as: S.Value.Type, using strategy: S) throws(CodingError.Encoding) {
        try strategy.encode(value, to: &self)
    }
}

// MARK: - Stdlib Conformances

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension String: CBOREncodable {
    @inlinable
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder.encodeString(self)
    }

    @inlinable
    public static func _encodeCBORArraySpan(_ span: Span<String>, to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder._encodeStringSpan(span)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension Int: CBOREncodable {
    @inlinable
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder.encode(self)
    }

    @inlinable
    public static func _encodeCBORArraySpan(_ span: Span<Int>, to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder._encodeIntSpan(span)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension Int8: CBOREncodable {
    @inlinable
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder.encode(self)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension Int16: CBOREncodable {
    @inlinable
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder.encode(self)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension Int32: CBOREncodable {
    @inlinable
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder.encode(self)
    }

    @inlinable
    public static func _encodeCBORArraySpan(_ span: Span<Int32>, to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder._encodeInt32Span(span)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension Int64: CBOREncodable {
    @inlinable
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder.encode(self)
    }

    @inlinable
    public static func _encodeCBORArraySpan(_ span: Span<Int64>, to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder._encodeInt64Span(span)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension Int128: CBOREncodable {
    @inlinable
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder.encode(self)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension UInt: CBOREncodable {
    @inlinable
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder.encode(self)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension UInt8: CBOREncodable {
    @inlinable
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder.encode(self)
    }

    @inlinable
    public static func _encodeCBORArraySpan(_ span: Span<UInt8>, to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder._encodeByteSpanAsStrategy(span.bytes)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension UInt16: CBOREncodable {
    @inlinable
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder.encode(self)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension UInt32: CBOREncodable {
    @inlinable
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder.encode(self)
    }

    @inlinable
    public static func _encodeCBORArraySpan(_ span: Span<UInt32>, to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder._encodeUInt32Span(span)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension UInt64: CBOREncodable {
    @inlinable
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder.encode(self)
    }

    @inlinable
    public static func _encodeCBORArraySpan(_ span: Span<UInt64>, to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder._encodeUInt64Span(span)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension UInt128: CBOREncodable {
    @inlinable
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder.encode(self)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension Float: CBOREncodable {
    @inlinable
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder.encode(self)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension Double: CBOREncodable {
    @inlinable
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder.encode(self)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension Bool: CBOREncodable {
    @inlinable
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder.encode(self)
    }

    @inlinable
    public static func _encodeCBORArraySpan(_ span: Span<Bool>, to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder._encodeBoolSpan(span)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension Optional: CBOREncodable where Wrapped: CBOREncodable {
    @inlinable
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        switch self {
        case .none: try encoder.encodeNil()
        case .some(let wrapped): try wrapped.encode(to: &encoder)
        }
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension Array: CBOREncodable where Element: CBOREncodable {
    @inline(__always)
    @_alwaysEmitIntoClient
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try Element._encodeCBORArraySpan(self.span, to: &encoder)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension Dictionary: CBOREncodable where Key: CodingStringKeyRepresentable, Value: CBOREncodable {
    @inline(__always)
    @_alwaysEmitIntoClient
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder.encode(self)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension RawRepresentable where Self: CBOREncodable, RawValue: CBOREncodable {
    @inline(__always)
    @_alwaysEmitIntoClient
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder.encode(rawValue)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension InlineArray: CBOREncodable where Element: CBOREncodable & ~Copyable {
    @inline(__always)
    @_alwaysEmitIntoClient
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try Element._encodeCBORArraySpan(self.span, to: &encoder)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension Range: CBOREncodable where Bound: CBOREncodable {
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder.encodeArray(elementCount: 2) { arrayEncoder throws(CodingError.Encoding) in
            try arrayEncoder.encode(lowerBound)
            try arrayEncoder.encode(upperBound)
        }
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension PartialRangeUpTo: CBOREncodable where Bound: CBOREncodable {
    public func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
        try encoder.encodeArray(elementCount: 1) { arrayEncoder throws(CodingError.Encoding) in
            try arrayEncoder.encode(upperBound)
        }
    }
}
