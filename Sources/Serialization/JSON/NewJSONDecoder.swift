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

#if canImport(Darwin)
import Darwin
#if canImport(stdlib_h)
import stdlib_h
#endif
#if canImport(xlocale)
import xlocale
#endif
#if canImport(_xlocale_stdlib_h)
import _xlocale_stdlib_h
#endif
#elseif canImport(Bionic)
import Bionic
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(ucrt)
import ucrt
#elseif canImport(WASILibc)
import WASILibc
#endif

/// Decodes JSON values from UTF-8 byte spans into ``JSONDecodable``, ``CommonDecodable``, or
/// `Decodable` types.
///
/// ### Duplicate Object Keys (Fork Policy vs. Upstream)
///
/// When decoding `[Key: Value]` dictionaries, duplicate JSON object keys keep the **first
/// occurrence** (including a leading `null` for optional values) while still validating subsequent
/// duplicate entries: ``JSONParserDecoder``, ``JSONPrimitiveDecoder``, ``CommonDecoder``'s default
/// dictionary decode, and ``DictionaryCodingStrategy`` decode and validate every duplicate value
/// before discarding it, and `AdaptorDecoder` bridging syntactically validates every entry before
/// keeping the first occurrence. This matches Swift Foundation's `JSONDecoder` and preserves
/// Petrel's iOS 18↔26 backend parity contract.
///
/// This intentionally differs from pristine upstream `swiftlang/swift-serialization`
/// (`d8815e97`), where `JSONParserDecoder` fast paths, `CommonDecoder`'s default dictionary
/// decode, `DictionaryCodingStrategy`, and `CommonCodablePrimitive.makeDictionary` used
/// last-occurrence-wins (`result[key] = value`) while `JSONPrimitiveDecoder` and
/// `JSONPrimitive.makeDictionary` kept the first occurrence.
///
/// For struct and object field-iteration loops (`decodeEachField`, `decodeEachKeyAndValue`,
/// `decodeEachKey`), `NewJSONDecoder` (``JSONParserDecoder``) yields every key-value pair in wire
/// order without deduplicating, so struct and custom decoders decide their own duplicate policy
/// (first-wins, last-wins, or rejection). (`peekField` matches the first occurrence;
/// ``JSONPrimitiveDecoder`` collapses duplicates to the first occurrence when building its
/// `StructDecoder`.)
@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
@frozen
public struct NewJSONDecoder {
    @usableFromInline
    internal var options: Options
    
    @frozen
    public struct Options {
        /// The strategy to use for non-JSON-conforming floating-point values (IEEE 754 infinity and NaN).
        @frozen
        public enum NonConformingFloatDecodingStrategy : Sendable {
            /// Throw upon encountering non-conforming values. This is the default strategy.
            case `throw`
            
            /// Decode the values using the given representation strings.
            case convertFromString(positiveInfinity: String, negativeInfinity: String, nan: String)
        }
        
        /// When `true`, top-level JSON inputs whose first non-whitespace byte is not `{`
        /// (including empty or whitespace-only inputs) are decoded as the interior of a top-level
        /// JSON object (for example, `"x" : 42` decodes as `{"x" : 42}` and `""` as `{}`).
        /// Inputs that begin with `{` still require a matching closing `}`, and nested objects
        /// always require explicit braces.
        @usableFromInline
        var assumesTopLevelDictionary = false
        @usableFromInline
        internal var nonConformingFloatDecodingStrategy: NonConformingFloatDecodingStrategy

        /// The deepest nesting of arrays and objects the decoder accepts. A document nested
        /// deeper is refused with a "too many nested arrays or dictionaries" error before the
        /// decoder recurses any further. The default is 512.
        ///
        /// The parser recurses once per level, so this limit also bounds how much stack a
        /// hostile document can use. Callers that decode untrusted input on threads with small
        /// stacks, or whose own schemas never nest deeply, should set a lower limit.
        /// A value below 1 refuses every array and object.
        public var maximumRecursionDepth: Int

        /// When `true` (the default), a JSON object that repeats a key is refused with a
        /// `dataCorrupted` error instead of being decoded.
        ///
        /// Two keys count as the same when they are equal after JSON escapes are decoded, using
        /// Swift's `String` comparison (Unicode canonical equivalence), so `"a"` and `"\u0061"`
        /// are the same key, and so are two spellings of an accented letter that a
        /// `[String: Value]` would store under one entry. Every object in the document is
        /// checked, including objects the decoded type never reads.
        ///
        /// Different JSON parsers resolve a repeated key differently (first wins, last wins, or
        /// refuse), so a document with repeated keys can mean different things to two programs
        /// that read it. Refusing it removes that ambiguity. Set this to `false` to accept such
        /// documents and keep the first occurrence of each key.
        public var rejectsDuplicateKeys: Bool

        public init(assumesTopLevelDictionary: Bool = false,
                    nonConformingFloatDecodingStrategy: NonConformingFloatDecodingStrategy = .throw,
                    maximumRecursionDepth: Int = 512,
                    rejectsDuplicateKeys: Bool = true) {
            self.assumesTopLevelDictionary = assumesTopLevelDictionary
            self.nonConformingFloatDecodingStrategy = nonConformingFloatDecodingStrategy
            self.maximumRecursionDepth = maximumRecursionDepth
            self.rejectsDuplicateKeys = rejectsDuplicateKeys
        }
    }
    
    public init(options: Options = .init()) {
        self.options = options
    }
    
    /// Returns `true` when `bytes` is empty/whitespace-only or its first non-whitespace byte is
    /// not `{`, indicating `assumesTopLevelDictionary` should synthesize enclosing `{ ... }`.
    @usableFromInline
    @inline(never)
    @_optimize(size)
    internal static func _needsTopLevelDictionaryWrap(_ bytes: RawSpan) -> Bool {
        let count = bytes.byteCount
        var i = 0
        while i < count {
            let b = bytes._loadByteUnchecked(i)
            if b == ._space || b == ._newline || b == ._return || b == ._tab {
                i &+= 1
                continue
            }
            return b != ._openbrace
        }
        return true
    }

    /// Invokes `body` on a temporary buffer containing `{` + `bytes` + `}` (stack-allocated for
    /// inputs <= 510 bytes, single contiguous heap buffer otherwise).
    @usableFromInline
    @inline(never)
    @_optimize(size)
    internal static func _withWrappedTopLevelDictionaryBytes<R: ~Copyable>(
        from bytes: RawSpan,
        _ body: (RawSpan) throws(CodingError.Decoding) -> R
    ) throws(CodingError.Decoding) -> R {
        let count = bytes.byteCount
        let total = count &+ 2
        if count <= 510 {
            return try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: total) { buf throws(CodingError.Decoding) -> R in
                let dst = buf.baseAddress!
                dst[0] = ._openbrace
                if count > 0 {
                    bytes.withUnsafeBytes { raw in
                        if let src = raw.baseAddress {
                            UnsafeMutableRawPointer(dst + 1).copyMemory(from: src, byteCount: count)
                        }
                    }
                }
                dst[count &+ 1] = ._closebrace
                let wrapped = Span<UInt8>(_unsafeStart: dst, count: total).bytes
                return try body(wrapped)
            }
        }
        let storage = [UInt8](unsafeUninitializedCapacity: total) { buf, initializedCount in
            let dst = buf.baseAddress!
            dst[0] = ._openbrace
            bytes.withUnsafeBytes { raw in
                if let src = raw.baseAddress {
                    UnsafeMutableRawPointer(dst + 1).copyMemory(from: src, byteCount: count)
                }
            }
            dst[count &+ 1] = ._closebrace
            initializedCount = total
        }
        return try body(storage.span.bytes)
    }

    #if hasFeature(Embedded)
    @inlinable
    #else
    @usableFromInline
    #endif
    @inline(never)
    @_optimize(size)
    internal static func _decodeWrappedJSONBytes<T: JSONDecodable & ~Copyable>(
        _ type: T.Type,
        from bytes: RawSpan,
        options: borrowing Options
    ) throws(CodingError.Decoding) -> T {
        return try _withWrappedTopLevelDictionaryBytes(from: bytes) { wrapped throws(CodingError.Decoding) -> T in
            if options.rejectsDuplicateKeys {
                try Self._checkNoDuplicateKeys(wrapped, maximumDepth: options.maximumRecursionDepth, byteOffsetBias: -1)
            }
            let pathOwner = _DecoderCodingPathOwner.acquire()
            defer { pathOwner._endScope() }
            let parserState = JSONParserDecoder.ParserState(unvalidatedUTF8Span: wrapped, options: options&, pathStorage: pathOwner.ptr)
            var inner = JSONParserDecoder(state: parserState)
            let result = try inner.decode(type)
            try inner._finishDecode()
            return result
        }
    }

    #if hasFeature(Embedded)
    @inlinable
    #else
    @usableFromInline
    #endif
    @inline(never)
    @_optimize(size)
    internal static func _decodeWrappedCommonBytes<T: CommonDecodable>(
        _ type: T.Type,
        from bytes: RawSpan,
        options: borrowing Options
    ) throws(CodingError.Decoding) -> T {
        return try _withWrappedTopLevelDictionaryBytes(from: bytes) { wrapped throws(CodingError.Decoding) -> T in
            if options.rejectsDuplicateKeys {
                try Self._checkNoDuplicateKeys(wrapped, maximumDepth: options.maximumRecursionDepth, byteOffsetBias: -1)
            }
            let pathOwner = _DecoderCodingPathOwner.acquire()
            defer { pathOwner._endScope() }
            let parserState = JSONParserDecoder.ParserState(unvalidatedUTF8Span: wrapped, options: options&, pathStorage: pathOwner.ptr)
            var inner = JSONParserDecoder(state: parserState)
            let result = try T._decodeCommon(from: &inner)
            try inner._finishDecode()
            return result
        }
    }

    #if hasFeature(Embedded)
    @inlinable
    #else
    @usableFromInline
    #endif
    @inline(never)
    @_optimize(size)
    internal static func _decodeWrappedJSONUTF8<T: JSONDecodable & ~Copyable>(
        _ type: T.Type,
        from utf8: UTF8Span,
        options: borrowing Options
    ) throws(CodingError.Decoding) -> T {
        let isKnownASCII = utf8.isKnownASCII
        return try _withWrappedTopLevelDictionaryBytes(from: utf8.span.bytes) { wrapped throws(CodingError.Decoding) -> T in
            if options.rejectsDuplicateKeys {
                try Self._checkNoDuplicateKeys(wrapped, maximumDepth: options.maximumRecursionDepth, byteOffsetBias: -1)
            }
            let wrappedUTF8 = UTF8Span(unchecked: Span<UInt8>(_bytes: wrapped), isKnownASCII: isKnownASCII)
            let pathOwner = _DecoderCodingPathOwner.acquire()
            defer { pathOwner._endScope() }
            let parserState = JSONParserDecoder.ParserState(utf8: wrappedUTF8, options: options&, pathStorage: pathOwner.ptr)
            var inner = JSONParserDecoder(state: parserState)
            let result = try inner.decode(type)
            try inner._finishDecode()
            return result
        }
    }

    #if hasFeature(Embedded)
    @inlinable
    #else
    @usableFromInline
    #endif
    @inline(never)
    @_optimize(size)
    internal static func _decodeWrappedCommonUTF8<T: CommonDecodable>(
        _ type: T.Type,
        from utf8: UTF8Span,
        options: borrowing Options
    ) throws(CodingError.Decoding) -> T {
        let isKnownASCII = utf8.isKnownASCII
        return try _withWrappedTopLevelDictionaryBytes(from: utf8.span.bytes) { wrapped throws(CodingError.Decoding) -> T in
            if options.rejectsDuplicateKeys {
                try Self._checkNoDuplicateKeys(wrapped, maximumDepth: options.maximumRecursionDepth, byteOffsetBias: -1)
            }
            let wrappedUTF8 = UTF8Span(unchecked: Span<UInt8>(_bytes: wrapped), isKnownASCII: isKnownASCII)
            let pathOwner = _DecoderCodingPathOwner.acquire()
            defer { pathOwner._endScope() }
            let parserState = JSONParserDecoder.ParserState(utf8: wrappedUTF8, options: options&, pathStorage: pathOwner.ptr)
            var inner = JSONParserDecoder(state: parserState)
            let result = try T._decodeCommon(from: &inner)
            try inner._finishDecode()
            return result
        }
    }

    @usableFromInline
    @inline(never)
    @_lifetime(copy bytes, copy options)
    internal static func _beginRootDecode(
        bytes: RawSpan,
        options: _Borrow<Options>,
        pathStorage: UnsafeMutablePointer<_DecoderCodingPathStorage>
    ) throws(CodingError.Decoding) -> JSONParserDecoder {
        if options.pointer.pointee.rejectsDuplicateKeys {
            try Self._checkNoDuplicateKeys(bytes, maximumDepth: options.pointer.pointee.maximumRecursionDepth)
        }
        let parserState = JSONParserDecoder.ParserState(
            unvalidatedUTF8Span: bytes,
            options: options,
            pathStorage: pathStorage
        )
        return JSONParserDecoder(state: parserState)
    }

    @usableFromInline
    @inline(never)
    @_lifetime(copy utf8, copy options)
    internal static func _beginRootDecode(
        utf8: UTF8Span,
        options: _Borrow<Options>,
        pathStorage: UnsafeMutablePointer<_DecoderCodingPathStorage>
    ) throws(CodingError.Decoding) -> JSONParserDecoder {
        if options.pointer.pointee.rejectsDuplicateKeys {
            try Self._checkNoDuplicateKeys(utf8.span.bytes, maximumDepth: options.pointer.pointee.maximumRecursionDepth)
        }
        let parserState = JSONParserDecoder.ParserState(
            utf8: utf8,
            options: options,
            pathStorage: pathStorage
        )
        return JSONParserDecoder(state: parserState)
    }

    // NOTE: RawSpan input is assumed to be UTF-8 (invalid UTF-8 is rejected). UTF-16/32 and BOM detection are not
    // implemented. Open question: transcode non-UTF-8 input or keep rejecting it?
    @inlinable
    public func decode<T: JSONDecodable & ~Copyable>(_ type: T.Type, from bytes: RawSpan) throws(CodingError.Decoding) -> T {
        if _slowPath(self.options.assumesTopLevelDictionary && Self._needsTopLevelDictionaryWrap(bytes)) {
            return try Self._decodeWrappedJSONBytes(type, from: bytes, options: self.options)
        }
        let pathOwner = _DecoderCodingPathOwner.acquire()
        defer { pathOwner._endScope() }
        var inner = try Self._beginRootDecode(bytes: bytes, options: self.options&, pathStorage: pathOwner.ptr)
        let result = try inner.decode(type)
        try inner._finishDecode()
        return result
    }

    @_disfavoredOverload
    @inlinable
    public func decode<T: CommonDecodable>(_ type: T.Type, from bytes: RawSpan) throws(CodingError.Decoding) -> T {
        if _slowPath(self.options.assumesTopLevelDictionary && Self._needsTopLevelDictionaryWrap(bytes)) {
            return try Self._decodeWrappedCommonBytes(type, from: bytes, options: self.options)
        }
        let pathOwner = _DecoderCodingPathOwner.acquire()
        defer { pathOwner._endScope() }
        var inner = try Self._beginRootDecode(bytes: bytes, options: self.options&, pathStorage: pathOwner.ptr)
        let result = try T._decodeCommon(from: &inner)
        try inner._finishDecode()
        return result
    }
    
    @inlinable
    public func decode<T: JSONDecodable & ~Copyable>(_ type: T.Type, from utf8: UTF8Span) throws(CodingError.Decoding) -> T {
        if _slowPath(self.options.assumesTopLevelDictionary && Self._needsTopLevelDictionaryWrap(utf8.span.bytes)) {
            return try Self._decodeWrappedJSONUTF8(type, from: utf8, options: self.options)
        }
        let pathOwner = _DecoderCodingPathOwner.acquire()
        defer { pathOwner._endScope() }
        var inner = try Self._beginRootDecode(utf8: utf8, options: self.options&, pathStorage: pathOwner.ptr)
        let result = try inner.decode(type)
        try inner._finishDecode()
        return result
    }

    @_disfavoredOverload
    @inlinable
    public func decode<T: CommonDecodable>(_ type: T.Type, from utf8: UTF8Span) throws(CodingError.Decoding) -> T {
        if _slowPath(self.options.assumesTopLevelDictionary && Self._needsTopLevelDictionaryWrap(utf8.span.bytes)) {
            return try Self._decodeWrappedCommonUTF8(type, from: utf8, options: self.options)
        }
        let pathOwner = _DecoderCodingPathOwner.acquire()
        defer { pathOwner._endScope() }
        var inner = try Self._beginRootDecode(utf8: utf8, options: self.options&, pathStorage: pathOwner.ptr)
        let result = try T._decodeCommon(from: &inner)
        try inner._finishDecode()
        return result
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
@usableFromInline
protocol PrevalidatedJSONNumberBufferConvertible {
    init?(prevalidatedBuffer buffer: borrowing RawSpan)
    static var _fastFloatMaxDecimalExponent: Int { get }
    static var _fastFloatMinDecimalExponent: Int { get }
    static func _fastFloatCompute(mantissa: UInt64, exponent: Int, isNegative: Bool, isTruncated: Bool) -> Self?
}

#if !canImport(Darwin) && (canImport(Glibc) || canImport(Bionic) || canImport(Musl))
nonisolated(unsafe) private let _cNumericLocale: locale_t? = newlocale(Int32(LC_NUMERIC_MASK), "C", nil)
#elseif canImport(ucrt)
nonisolated(unsafe) private let _cNumericLocale: _locale_t? = _create_locale(LC_NUMERIC, "C")
#endif

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension Double : PrevalidatedJSONNumberBufferConvertible {
    @inlinable
    static var _fastFloatMaxDecimalExponent: Int { 309 }
    @inlinable
    static var _fastFloatMinDecimalExponent: Int { -343 }

    @inlinable
    static func _fastFloatCompute(mantissa: UInt64, exponent: Int, isNegative: Bool, isTruncated: Bool) -> Double? {
        _FastFloatParser.computeDouble(mantissa: mantissa, exponent: exponent, isNegative: isNegative, isTruncated: isTruncated)
    }

    /// Parses a prevalidated, NUL-terminated JSON number slice using the C locale.
    @usableFromInline
    @_optimize(size)
    init?(prevalidatedBuffer buffer: borrowing RawSpan) {
        let decodedValue = buffer.withUnsafeBytes { buff -> Double? in
            guard let base = buff.baseAddress else { return nil }
            var endPtr: UnsafeMutablePointer<CChar>? = nil
            #if canImport(Darwin) && canImport(xlocale)
            // On Darwin, passing nil as locale_t to xlocale convenience functions selects the C locale.
            let decodedValue = strtod_l(base, &endPtr, nil)
            #elseif canImport(Glibc) || canImport(Bionic) || canImport(Musl)
            // The `_l` variants are GNU extensions that the Glibc module does not expose, so
            // switch this thread to the C numeric locale around the call. `uselocale` is
            // POSIX.1-2008 and only affects the calling thread.
            let decodedValue: Double
            if let cLocale = _cNumericLocale {
                let previousLocale = uselocale(cLocale)
                decodedValue = strtod(base, &endPtr)
                _ = uselocale(previousLocale)
            } else {
                decodedValue = strtod(base, &endPtr)
            }
            #elseif canImport(ucrt)
            let decodedValue: Double
            if let cLocale = _cNumericLocale {
                decodedValue = _strtod_l(base, &endPtr, cLocale)
            } else {
                decodedValue = strtod(base, &endPtr)
            }
            #else
            let decodedValue = strtod(base, &endPtr)
            #endif
            if let endPtr, base.advanced(by: buff.count) == endPtr {
                return decodedValue
            }
            return nil
        }
        guard let decodedValue else { return nil }
        self = decodedValue
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension Float : PrevalidatedJSONNumberBufferConvertible {
    @inlinable
    static var _fastFloatMaxDecimalExponent: Int { 39 }
    @inlinable
    static var _fastFloatMinDecimalExponent: Int { -64 }

    @inlinable
    static func _fastFloatCompute(mantissa: UInt64, exponent: Int, isNegative: Bool, isTruncated: Bool) -> Float? {
        _FastFloatParser.computeFloat(mantissa: mantissa, exponent: exponent, isNegative: isNegative, isTruncated: isTruncated)
    }

    /// Parses a prevalidated, NUL-terminated JSON number slice using the C locale.
    @usableFromInline
    @_optimize(size)
    init?(prevalidatedBuffer buffer: borrowing RawSpan) {
        let decodedValue = buffer.withUnsafeBytes { buff -> Float? in
            guard let base = buff.baseAddress else { return nil }
            var endPtr: UnsafeMutablePointer<CChar>? = nil
            #if canImport(Darwin) && canImport(xlocale)
            // On Darwin, passing nil as locale_t to xlocale convenience functions selects the C locale.
            let decodedValue = strtof_l(base, &endPtr, nil)
            #elseif canImport(Glibc) || canImport(Bionic) || canImport(Musl)
            // The `_l` variants are GNU extensions that the Glibc module does not expose, so
            // switch this thread to the C numeric locale around the call. `uselocale` is
            // POSIX.1-2008 and only affects the calling thread.
            let decodedValue: Float
            if let cLocale = _cNumericLocale {
                let previousLocale = uselocale(cLocale)
                decodedValue = strtof(base, &endPtr)
                _ = uselocale(previousLocale)
            } else {
                decodedValue = strtof(base, &endPtr)
            }
            #elseif canImport(ucrt)
            let decodedValue: Float
            if let cLocale = _cNumericLocale {
                decodedValue = _strtof_l(base, &endPtr, cLocale)
            } else {
                decodedValue = strtof(base, &endPtr)
            }
            #else
            let decodedValue = strtof(base, &endPtr)
            #endif
            if let endPtr, base.advanced(by: buff.count) == endPtr {
                return decodedValue
            } else {
                return nil
            }
        }
        guard let decodedValue else { return nil }
        self = decodedValue
    }
}
