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

#if !hasFeature(Embedded)
#if canImport(Darwin)
import Darwin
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
#endif

// MARK: - Outlined Field Protocol Helpers

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
public extension CBOROptimizedDecodingField where Self: ~Escapable {
    @_optimize(size)
    func matches(_ key: UTF8Span) -> Bool {
        self.staticString._matchesRawBytesOutlined(key)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    func withUTF8Span<T: ~Copyable, E>(_ closure: (UTF8Span) throws(E) -> T) throws(E) -> T {
        try self.staticString._withUTF8SpanFast(closure)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
public extension CBOROptimizedEncodingField where Self: ~Escapable {
    @inline(__always)
    @_alwaysEmitIntoClient
    func withUTF8Span<T: ~Copyable, E>(_ closure: (UTF8Span) throws(E) -> T) throws(E) -> T {
        try self.staticString._withUTF8SpanFast(closure)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
public extension CBOROptimizedCodingField where Self: ~Escapable {
    @inline(__always)
    @_alwaysEmitIntoClient
    func withUTF8Span<T: ~Copyable, E>(_ closure: (UTF8Span) throws(E) -> T) throws(E) -> T {
        try self.staticString._withUTF8SpanFast(closure)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
public extension CBORDictionaryDecoder where Self: ~Escapable {
    /// Non-inlined `decodeEachField` entry point for enum associated-value decoders.
    @inlinable
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    mutating func _decodeEachFieldCompact(
        _ field: (inout FieldDecoder) throws(CodingError.Decoding) -> Void,
        andValue value: (inout ValueDecoder) throws(CodingError.Decoding) -> Void
    ) throws(CodingError.Decoding) {
        try self.decodeEachField(field, andValue: value)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
public extension CBORDecoderProtocol where Self: ~Escapable {
    /// Shared cold generic struct decode driver used by macro-generated
    /// `CBORDecodable.decode(from: inout some CBORDecoderProtocol & ~Escapable)`.
#if hasFeature(Embedded)
    @inlinable
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    mutating func _decodeStructCold<S: ~Copyable, F: DecodingField>(
        into state: inout S,
        fieldType: F.Type,
        decodeValue: (inout S, F, inout StructDecoder.ValueDecoder) throws(CodingError.Decoding) -> Void
    ) throws(CodingError.Decoding) {
        try self.decodeStruct { structDecoder throws(CodingError.Decoding) in
            var field: F?
            try structDecoder._decodeEachFieldCompact { fieldDecoder throws(CodingError.Decoding) in
                field = try fieldDecoder.decode(F.self)
            } andValue: { valueDecoder throws(CodingError.Decoding) in
                try decodeValue(&state, field!, &valueDecoder)
            }
        }
    }
#else
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    mutating func _decodeStructCold<S: ~Copyable, F: DecodingField>(
        into state: inout S,
        fieldType: F.Type,
        decodeValue: (inout S, F, inout StructDecoder.ValueDecoder) throws(CodingError.Decoding) -> Void
    ) throws(CodingError.Decoding) {
        try self.decodeStruct { structDecoder throws(CodingError.Decoding) in
            var field: F?
            try structDecoder._decodeEachFieldCompact { fieldDecoder throws(CodingError.Decoding) in
                field = try fieldDecoder.decode(F.self)
            } andValue: { valueDecoder throws(CodingError.Decoding) in
                try decodeValue(&state, field!, &valueDecoder)
            }
        }
    }
#endif
}

// MARK: - Zero-Closure Struct Decoding & Canonical Wire-Order Speculation

/// Cursor tracking CBOR map pair iteration, DAG-CBOR canonical key ordering, and `peekField`
/// skip hints for macro-generated concrete `CBORParserDecoder` struct decoders.
@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
@frozen
public struct _CBORStructCursor {
    @usableFromInline var remainingPairs: Int // -1 for indefinite (.rfc8949)
    @usableFromInline var peekedMatchOffset: Int
    @usableFromInline var peekedJumpOffset: Int
    @usableFromInline var prevKeyStart: Int
    @usableFromInline var prevKeyLen: Int
    @usableFromInline var mapBodyStart: Int
    @usableFromInline var entryCount: Int
    @usableFromInline var sawNonASCIIKey: Bool
    public var hasMore: Bool

    @inlinable
    @inline(__always)
    public init(
        remainingPairs: Int,
        peekedMatchOffset: Int,
        peekedJumpOffset: Int,
        prevKeyStart: Int,
        prevKeyLen: Int,
        mapBodyStart: Int,
        entryCount: Int,
        sawNonASCIIKey: Bool,
        hasMore: Bool
    ) {
        self.remainingPairs = remainingPairs
        self.peekedMatchOffset = peekedMatchOffset
        self.peekedJumpOffset = peekedJumpOffset
        self.prevKeyStart = prevKeyStart
        self.prevKeyLen = prevKeyLen
        self.mapBodyStart = mapBodyStart
        self.entryCount = entryCount
        self.sawNonASCIIKey = sawNonASCIIKey
        self.hasMore = hasMore
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension CBORParserDecoder {
    @inlinable
    @inline(__always)
    internal static func _compareRawBytes(
        _ lhs: UnsafePointer<UInt8>,
        _ rhs: UnsafePointer<UInt8>,
        count: Int
    ) -> Int {
        #if !hasFeature(Embedded)
        return Int(memcmp(lhs, rhs, count))
        #else
        var i = 0
        while i < count {
            let a = lhs[i]
            let b = rhs[i]
            if a != b { return a < b ? -1 : 1 }
            i &+= 1
        }
        return 0
        #endif
    }

    @usableFromInline
    @inline(__always)
    internal mutating func _consumePeekedSkipIfAtOffset(_ cursor: inout _CBORStructCursor) {
        let peekOff = cursor.peekedMatchOffset
        if state.options.pointer.pointee.profile == .dagCBOR {
            let initial = state.reader.bytes._loadByteUnchecked(peekOff)
            let info = initial & 0x1F
            let headerLen: Int
            let payloadLen: Int
            if info < 24 {
                headerLen = 1
                payloadLen = Int(info)
            } else if info == 24 {
                headerLen = 2
                payloadLen = Int(state.reader.bytes._loadByteUnchecked(peekOff &+ 1))
            } else if info == 25 {
                headerLen = 3
                payloadLen = Int(state.reader.bytes.withUnsafeBytes {
                    _CBORWireValidator.loadBE16($0.baseAddress!.assumingMemoryBound(to: UInt8.self), at: peekOff &+ 1)
                })
            } else if info == 26 {
                headerLen = 5
                payloadLen = Int(state.reader.bytes.withUnsafeBytes {
                    _CBORWireValidator.loadBE32($0.baseAddress!.assumingMemoryBound(to: UInt8.self), at: peekOff &+ 1)
                })
            } else {
                headerLen = 9
                payloadLen = Int(state.reader.bytes.withUnsafeBytes {
                    _CBORWireValidator.loadBE64($0.baseAddress!.assumingMemoryBound(to: UInt8.self), at: peekOff &+ 1)
                })
            }
            cursor.prevKeyStart = peekOff &+ headerLen
            cursor.prevKeyLen = payloadLen
            cursor.entryCount &+= 1
        }
        state.reader.readOffset = cursor.peekedJumpOffset
        cursor.peekedMatchOffset = -1
        if cursor.remainingPairs > 0 {
            cursor.remainingPairs &-= 1
        }
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _enterStructAndStartFieldsSlow(
        midContainer: Bool,
        midRemainingPairs: Int,
        peekedMatchOffset: Int,
        peekedJumpOffset: Int,
        midPrevKeyStart: Int,
        midPrevKeyLen: Int,
        midSawNonASCIIKey: Bool,
        midMapBodyStart: Int,
        midEntryCount: Int
    ) throws(CodingError.Decoding) -> _CBORStructCursor {
        var cursor: _CBORStructCursor
        let opts = state.options.pointer.pointee
        if !midContainer {
            let startOff = state.reader.readOffset
            guard _fastPath(state.depth < opts.maximumRecursionDepth) else {
                try state._throwCBOR(.depthLimitExceeded(offset: startOff))
            }
            try state.consumeNodeBudget()
            let initial = try state.readInitialByte()
            let major = initial &>> 5
            guard _fastPath(major == 5) else {
                try state._throwCBOR(.typeMismatch(expected: "map (major 5)", actual: "major \(major)", offset: startOff))
            }
            let info = initial & 0x1F
            let remaining: Int
            if _slowPath(info == 31) {
                guard opts.profile != .dagCBOR else {
                    try state._throwCBOR(.indefiniteLengthNotAllowed(offset: startOff))
                }
                remaining = -1
            } else {
                let count64 = try state.readArgument(info: info)
                guard _fastPath(count64 <= UInt64(opts.maximumContainerElements)) else {
                    try state._throwCBOR(.containerElementLimitExceeded(offset: startOff))
                }
                let remBytes = state.reader.endOffset &- state.reader.readOffset
                guard _fastPath(count64 <= UInt64(remBytes / 2)) else {
                    try state._throwCBOR(.invalidLength(offset: startOff))
                }
                remaining = Int(count64)
            }
            state.depth &+= 1
            cursor = _CBORStructCursor(
                remainingPairs: remaining,
                peekedMatchOffset: -1,
                peekedJumpOffset: -1,
                prevKeyStart: -1,
                prevKeyLen: 0,
                mapBodyStart: state.reader.readOffset,
                entryCount: 0,
                sawNonASCIIKey: false,
                hasMore: false
            )
        } else {
            cursor = _CBORStructCursor(
                remainingPairs: midRemainingPairs,
                peekedMatchOffset: peekedMatchOffset,
                peekedJumpOffset: peekedJumpOffset,
                prevKeyStart: midPrevKeyStart,
                prevKeyLen: midPrevKeyLen,
                mapBodyStart: midMapBodyStart,
                entryCount: midEntryCount,
                sawNonASCIIKey: midSawNonASCIIKey,
                hasMore: false
            )
        }

        while true {
            if cursor.remainingPairs >= 0 {
                if cursor.remainingPairs == 0 {
                    cursor.hasMore = false
                    return cursor
                }
            } else {
                let off = state.reader.readOffset
                guard off < state.reader.endOffset else {
                    try state._throwCBOR(.unexpectedEndOfInput(offset: off))
                }
                if state.reader.bytes._loadByteUnchecked(off) == 0xFF {
                    cursor.hasMore = false
                    return cursor
                }
            }
            if _slowPath(state.reader.readOffset == cursor.peekedMatchOffset) {
                _consumePeekedSkipIfAtOffset(&cursor)
                continue
            }
            cursor.hasMore = true
            return cursor
        }
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _finishStructSlow(
        midContainer: Bool,
        cursor: inout _CBORStructCursor
    ) throws(CodingError.Decoding) {
        var dict = try DictionaryDecoder(
            parserState: self.state,
            midContainer: true,
            containerStartOffset: -1,
            midRemainingPairs: cursor.remainingPairs,
            peekedMatchOffset: cursor.peekedMatchOffset,
            peekedJumpOffset: cursor.peekedJumpOffset,
            midPrevKeyStart: cursor.prevKeyStart,
            midPrevKeyLen: cursor.prevKeyLen,
            midSawNonASCIIKey: cursor.sawNonASCIIKey,
            midMapBodyStart: cursor.mapBodyStart,
            midEntryCount: cursor.entryCount
        )
        try dict._finish(consumeIndefiniteBreak: !midContainer, decrementDepth: !midContainer)
        self.state.copyRelevantState(from: dict.innerParser.state)
    }

    @usableFromInline
    @inline(never)
    @_lifetime(self: copy self)
    internal mutating func _enterStructFast(
        midContainer: Bool,
        midRemainingPairs: Int,
        peekedMatchOffset: Int,
        peekedJumpOffset: Int,
        midPrevKeyStart: Int,
        midPrevKeyLen: Int,
        midSawNonASCIIKey: Bool,
        midMapBodyStart: Int,
        midEntryCount: Int
    ) throws(CodingError.Decoding) -> _CBORStructCursor {
        _ = state._pushDictionaryCodingPath()
        let startPos = state.reader.readOffset
        let endPos = state.reader.endOffset
        let opts = state.options.pointer.pointee
        if _fastPath(!midContainer && state.depth < opts.maximumRecursionDepth && state.nodesRemaining > 0 && startPos < endPos) {
            let initial = state.reader.bytes._loadByteUnchecked(startPos)
            let major = initial &>> 5
            let info = initial & 0x1F
            if _fastPath(major == 5 && info < 24) {
                let count = Int(info)
                let remBytes = endPos &- (startPos &+ 1)
                if _fastPath(count <= opts.maximumContainerElements && count <= (remBytes &>> 1)) {
                    state.nodesRemaining &-= 1
                    state.depth &+= 1
                    let bodyStart = startPos &+ 1
                    state.reader.readOffset = bodyStart
                    return _CBORStructCursor(
                        remainingPairs: count,
                        peekedMatchOffset: -1,
                        peekedJumpOffset: -1,
                        prevKeyStart: -1,
                        prevKeyLen: 0,
                        mapBodyStart: bodyStart,
                        entryCount: 0,
                        sawNonASCIIKey: false,
                        hasMore: count > 0
                    )
                }
            }
        }
        return try _enterStructAndStartFieldsSlow(
            midContainer: midContainer,
            midRemainingPairs: midRemainingPairs,
            peekedMatchOffset: peekedMatchOffset,
            peekedJumpOffset: peekedJumpOffset,
            midPrevKeyStart: midPrevKeyStart,
            midPrevKeyLen: midPrevKeyLen,
            midSawNonASCIIKey: midSawNonASCIIKey,
            midMapBodyStart: midMapBodyStart,
            midEntryCount: midEntryCount
        )
    }

    @usableFromInline
    @inline(never)
    @_lifetime(self: copy self)
    internal mutating func _exitStructFast(
        midContainer: Bool,
        cursor: inout _CBORStructCursor
    ) throws(CodingError.Decoding) {
        let needsNonASCIICheck = cursor.sawNonASCIIKey && state.options.pointer.pointee.profile == .dagCBOR
        if !midContainer {
            if _fastPath(!cursor.hasMore && cursor.remainingPairs == 0 && !needsNonASCIICheck) {
                state.depth &-= 1
            } else {
                try _finishStructSlow(midContainer: false, cursor: &cursor)
            }
        } else {
            if _slowPath(cursor.hasMore || needsNonASCIICheck) {
                try _finishStructSlow(midContainer: true, cursor: &cursor)
            }
        }
    }

    /// Zero-closure struct frame entry/exit used by `@CBORDecodable` concrete `CBORParserDecoder` methods.
    @inlinable
    @inline(__always)
    @_lifetime(self: copy self)
    public mutating func _decodeStructFast<T: ~Copyable>(
        _ body: (inout CBORParserDecoder, inout _CBORStructCursor) throws(CodingError.Decoding) -> T
    ) throws(CodingError.Decoding) -> T {
        let savedPathCount = state._codingPathCount
        defer { state._popCodingPath(to: savedPathCount) }

        var inner = CBORParserDecoder(state: self.state)
        var cursor = try inner._enterStructFast(
            midContainer: midContainer,
            midRemainingPairs: midRemainingPairs,
            peekedMatchOffset: peekedMatchOffset,
            peekedJumpOffset: peekedJumpOffset,
            midPrevKeyStart: midPrevKeyStart,
            midPrevKeyLen: midPrevKeyLen,
            midSawNonASCIIKey: midSawNonASCIIKey,
            midMapBodyStart: midMapBodyStart,
            midEntryCount: midEntryCount
        )
        let result = try body(&inner, &cursor)
        try inner._exitStructFast(midContainer: midContainer, cursor: &cursor)
        self.state.copyRelevantState(from: inner.state)
        return result
    }

    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _advanceObjectFieldSlow(_ cursor: inout _CBORStructCursor) throws(CodingError.Decoding) -> Bool {
        if cursor.remainingPairs > 0 {
            cursor.remainingPairs &-= 1
        }
        while true {
            if cursor.remainingPairs >= 0 {
                if cursor.remainingPairs == 0 {
                    return false
                }
            } else {
                let off = state.reader.readOffset
                guard off < state.reader.endOffset else {
                    try state._throwCBOR(.unexpectedEndOfInput(offset: off))
                }
                if state.reader.bytes._loadByteUnchecked(off) == 0xFF {
                    return false
                }
            }
            if _slowPath(state.reader.readOffset == cursor.peekedMatchOffset) {
                _consumePeekedSkipIfAtOffset(&cursor)
                continue
            }
            return true
        }
    }

    @inline(__always)
    @_lifetime(self: copy self)
    internal mutating func _advanceObjectFieldInternal(_ cursor: inout _CBORStructCursor) throws(CodingError.Decoding) -> Bool {
        if _fastPath(cursor.remainingPairs > 0) {
            cursor.remainingPairs &-= 1
            if cursor.remainingPairs == 0 {
                return false
            }
            if _fastPath(state.reader.readOffset != cursor.peekedMatchOffset) {
                return true
            }
            // Undo decrement before delegating to slow path which expects pre-decrement count.
            cursor.remainingPairs &+= 1
        }
        return try _advanceObjectFieldSlow(&cursor)
    }

    /// Advances map pair accounting after decoding or skipping the current value.
    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _advanceObjectField(_ cursor: inout _CBORStructCursor) throws(CodingError.Decoding) -> Bool {
        try _advanceObjectFieldInternal(&cursor)
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _readFieldKeySlow<F: DecodingField>(
        _ fieldType: F.Type,
        cursor: inout _CBORStructCursor
    ) throws(CodingError.Decoding) -> F {
        let keyOff = state.reader.readOffset
        var indef: String? = nil
        let (kStart, kCount, isASCII) = try state.readTextStringBounds(indefiniteOut: &indef)
        if state.options.pointer.pointee.profile == .dagCBOR {
            if !isASCII { cursor.sawNonASCIIKey = true }
            if cursor.prevKeyStart >= 0 {
                try state.reader.bytes.withUnsafeBytes { raw throws(CodingError.Decoding) in
                    let base = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    if kCount < cursor.prevKeyLen {
                        throw CBORError.nonCanonicalMapKeyOrder(offset: keyOff).at(state.codingPath)
                    } else if kCount == cursor.prevKeyLen {
                        if kCount == 0 {
                            throw CBORError.duplicateOrCollidingMapKey(offset: keyOff).at(state.codingPath)
                        }
                        let cmp = Self._compareRawBytes(base.advanced(by: cursor.prevKeyStart), base.advanced(by: kStart), count: kCount)
                        if cmp > 0 {
                            throw CBORError.nonCanonicalMapKeyOrder(offset: keyOff).at(state.codingPath)
                        } else if cmp == 0 {
                            throw CBORError.duplicateOrCollidingMapKey(offset: keyOff).at(state.codingPath)
                        }
                    }
                }
            }
            cursor.prevKeyStart = kStart
            cursor.prevKeyLen = kCount
        }
        cursor.entryCount &+= 1
        if kStart >= 0 {
            state._setTopDictionaryKey(start: kStart, end: kStart &+ kCount)
            let slice = state.reader.bytes.extracting(unchecked: kStart..<(kStart &+ kCount))
            let fd = FieldDecoder(rawSpan: slice, isASCII: isASCII, indefiniteString: nil)
            return try fd.decode(F.self)
        } else {
            let indefStr = indef.unsafelyUnwrapped
            return try F.field(for: indefStr.utf8Span)
        }
    }

    /// Outlined non-generic definite major-3 key scanner + DAG-CBOR canonical key validator.
    /// Returns `(kStart, len)` (`len >= 0`) on the definite-string fast path, or `(0, -1)` when
    /// `_readFieldKeySlow` is needed.
    @usableFromInline
    @inline(never)
    @_lifetime(self: copy self)
    internal mutating func _scanCBORFieldKey(
        cursor: inout _CBORStructCursor
    ) throws(CodingError.Decoding) -> (start: Int, count: Int) {
        let keyOff = state.reader.readOffset
        let end = state.reader.endOffset
        let isDAG = (state.options.pointer.pointee.profile == .dagCBOR)
        if _fastPath(state.nodesRemaining > 0 && keyOff < end) {
            let initial = state.reader.bytes._loadByteUnchecked(keyOff)
            let major = initial &>> 5
            let info = initial & 0x1F
            if _fastPath(major == 3 && info < 24) {
                let len = Int(info)
                let kStart = keyOff &+ 1
                let strEnd = kStart &+ len
                if _fastPath(strEnd <= end) {
                    let (validUTF8, isASCII): (Bool, Bool)
                    if len == 0 {
                        (validUTF8, isASCII) = (true, true)
                    } else {
                        (validUTF8, isASCII) = state.reader.bytes.withUnsafeBytes { raw in
                            let base = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
                            return _CBORWireValidator.validateUTF8(base: base, start: kStart, end: strEnd)
                        }
                    }
                    if _fastPath(validUTF8) {
                        if isDAG {
                            if !isASCII { cursor.sawNonASCIIKey = true }
                            if cursor.prevKeyStart >= 0 {
                                try state.reader.bytes.withUnsafeBytes { raw throws(CodingError.Decoding) in
                                    let base = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
                                    if len < cursor.prevKeyLen {
                                        throw CBORError.nonCanonicalMapKeyOrder(offset: keyOff).at(state.codingPath)
                                    } else if len == cursor.prevKeyLen {
                                        if len == 0 {
                                            throw CBORError.duplicateOrCollidingMapKey(offset: keyOff).at(state.codingPath)
                                        }
                                        let cmp = Self._compareRawBytes(base.advanced(by: cursor.prevKeyStart), base.advanced(by: kStart), count: len)
                                        if cmp > 0 {
                                            throw CBORError.nonCanonicalMapKeyOrder(offset: keyOff).at(state.codingPath)
                                        } else if cmp == 0 {
                                            throw CBORError.duplicateOrCollidingMapKey(offset: keyOff).at(state.codingPath)
                                        }
                                    }
                                }
                            }
                            cursor.prevKeyStart = kStart
                            cursor.prevKeyLen = len
                        }
                        state.nodesRemaining &-= 1
                        state.reader.readOffset = strEnd
                        cursor.entryCount &+= 1
                        state._setTopDictionaryKey(start: kStart, end: strEnd)
                        return (kStart, len)
                    }
                }
            }
        }
        return (0, -1)
    }

    /// Reads the next map key, enforces DAG-CBOR key type/UTF-8/canonical ordering on `cursor`,
    /// updates the coding-path stack, and returns the matched `DecodingField` without
    /// constructing `UTF8Span` or `String` on the definite-string fast path.
    @inlinable
    @_lifetime(self: copy self)
    public mutating func _readFieldKey<F: _RawKeyDecodingField>(
        _ fieldType: F.Type,
        cursor: inout _CBORStructCursor
    ) throws(CodingError.Decoding) -> F {
        let (kStart, len) = try _scanCBORFieldKey(cursor: &cursor)
        if _fastPath(len >= 0) {
            return try state.reader.bytes.withUnsafeBytes { rawBuf throws(CodingError.Decoding) in
                let ptr = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self).advanced(by: kStart)
                    ?? _NewCodableMacroSupport._emptyPtr
                return try F._fieldRawBytes(ptr, count: len)
            }
        }
        return try _readFieldKeySlow(F.self, cursor: &cursor)
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func _readFieldKey<F: DecodingField>(
        _ fieldType: F.Type,
        cursor: inout _CBORStructCursor
    ) throws(CodingError.Decoding) -> F {
        try _readFieldKeySlow(F.self, cursor: &cursor)
    }

    /// Skips the current unknown field's value while enforcing profile rules and limits.
    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _skipUnknownValue(_ cursor: inout _CBORStructCursor) throws(CodingError.Decoding) {
        _ = cursor.hasMore
        try state.skipValue()
    }

    @inline(never)
    @_optimize(size)
    internal func _rawSpanEqualsOtherCBOR(at pos: Int, _ ptr: UnsafePointer<UInt8>, count len: Int) -> Bool {
        let bytes = state.reader.bytes
        if len >= 16 {
            #if !SERIALIZATION_SCALAR_EMBEDDED && !(hasFeature(Embedded) && !(arch(arm64) || arch(x86_64)))
            if len <= 32 {
                let l0 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: pos, as: SIMD16<UInt8>.self)
                let r0 = UnsafeRawPointer(ptr).loadUnaligned(as: SIMD16<UInt8>.self)
                let l1 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: pos &+ len &- 16, as: SIMD16<UInt8>.self)
                let r1 = UnsafeRawPointer(ptr).loadUnaligned(fromByteOffset: len &- 16, as: SIMD16<UInt8>.self)
                let diff = unsafeBitCast((l0 ^ r0) | (l1 ^ r1), to: SIMD2<UInt64>.self)
                return (diff[0] | diff[1]) == 0
            }
            var i = 0
            while i &+ 16 <= len {
                let l = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: pos &+ i, as: SIMD16<UInt8>.self)
                let r = UnsafeRawPointer(ptr).loadUnaligned(fromByteOffset: i, as: SIMD16<UInt8>.self)
                if l != r { return false }
                i &+= 16
            }
            let tail = len &- 16
            let lt = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: pos &+ tail, as: SIMD16<UInt8>.self)
            let rt = UnsafeRawPointer(ptr).loadUnaligned(fromByteOffset: tail, as: SIMD16<UInt8>.self)
            return lt == rt
            #else
            var i = 0
            while i &+ 8 <= len {
                let l = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: pos &+ i, as: UInt64.self)
                let r = UnsafeRawPointer(ptr).loadUnaligned(fromByteOffset: i, as: UInt64.self)
                if l != r { return false }
                i &+= 8
            }
            let tail = len &- 8
            let lt = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: pos &+ tail, as: UInt64.self)
            let rt = UnsafeRawPointer(ptr).loadUnaligned(fromByteOffset: tail, as: UInt64.self)
            return lt == rt
            #endif
        }
        // len in 1...3
        var i = 0
        while i < len {
            if bytes._loadByteUnchecked(pos &+ i) != ptr[i] { return false }
            i &+= 1
        }
        return true
    }

    @inline(__always)
    @_lifetime(self: copy self)
    internal mutating func _tryMatchCanonicalCBORKeyInternal(
        _ preframedKey: StaticString,
        cursor: inout _CBORStructCursor
    ) -> Bool {
        guard _fastPath(cursor.hasMore && state.nodesRemaining > 0) else { return false }
        let pos = state.reader.readOffset
        guard _fastPath(pos != cursor.peekedMatchOffset) else { return false }
        let bytes = state.reader.bytes
        let end = state.reader.endOffset
        guard _fastPath(preframedKey.hasPointerRepresentation) else {
            // Single-scalar StaticString literals (for example empty key `"\u{60}"`) have no pointer representation.
            let scalar = preframedKey.unicodeScalar
            guard scalar.value < 0x80, pos < end else { return false }
            let headerByte = UInt8(truncatingIfNeeded: scalar.value)
            guard headerByte == 0x60, bytes._loadByteUnchecked(pos) == 0x60 else { return false }
            if cursor.prevKeyStart >= 0 && state.options.pointer.pointee.profile == .dagCBOR {
                return false
            }
            state.nodesRemaining &-= 1
            let keyStart = pos &+ 1
            cursor.prevKeyStart = keyStart
            cursor.prevKeyLen = 0
            cursor.entryCount &+= 1
            state.reader.readOffset = keyStart
            state._setTopDictionaryKey(start: keyStart, end: keyStart)
            return true
        }
        let totalLen = preframedKey.utf8CodeUnitCount
        guard _fastPath(totalLen >= 1 && (end &- pos) >= totalLen) else { return false }
        let ptr = preframedKey.utf8Start
        let matched: Bool
        if _fastPath(totalLen >= 8 && totalLen <= 16) {
            let l0 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: pos, as: UInt64.self)
            let r0 = UnsafeRawPointer(ptr).loadUnaligned(as: UInt64.self)
            let l1 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: pos &+ totalLen &- 8, as: UInt64.self)
            let r1 = UnsafeRawPointer(ptr).loadUnaligned(fromByteOffset: totalLen &- 8, as: UInt64.self)
            matched = ((l0 ^ r0) | (l1 ^ r1)) == 0
        } else if _fastPath(totalLen >= 4 && totalLen < 8) {
            let l0 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: pos, as: UInt32.self)
            let r0 = UnsafeRawPointer(ptr).loadUnaligned(as: UInt32.self)
            let l1 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: pos &+ totalLen &- 4, as: UInt32.self)
            let r1 = UnsafeRawPointer(ptr).loadUnaligned(fromByteOffset: totalLen &- 4, as: UInt32.self)
            matched = ((l0 ^ r0) | (l1 ^ r1)) == 0
        } else {
            matched = _rawSpanEqualsOtherCBOR(at: pos, ptr, count: totalLen)
        }
        guard _fastPath(matched) else { return false }

        let info = ptr[0] & 0x1F
        let headerLen: Int
        if _fastPath(info < 24) {
            headerLen = 1
        } else if info == 24 {
            headerLen = 2
        } else if info == 25 {
            headerLen = 3
        } else if info == 26 {
            headerLen = 5
        } else {
            headerLen = 9
        }
        let payloadStart = pos &+ headerLen
        let payloadLen = totalLen &- headerLen

        if _slowPath(cursor.prevKeyStart >= 0 && state.options.pointer.pointee.profile == .dagCBOR) {
            if payloadLen < cursor.prevKeyLen {
                return false
            }
            if payloadLen == cursor.prevKeyLen {
                if payloadLen == 0 { return false }
                let cmp = bytes.withUnsafeBytes { raw -> Int in
                    let base = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    return Self._compareRawBytes(base.advanced(by: cursor.prevKeyStart), ptr.advanced(by: headerLen), count: payloadLen)
                }
                if cmp >= 0 { return false }
            }
        }

        state.nodesRemaining &-= 1
        cursor.prevKeyStart = payloadStart
        cursor.prevKeyLen = payloadLen
        cursor.entryCount &+= 1
        if !preframedKey.isASCII {
            cursor.sawNonASCIIKey = true
        }
        state.reader.readOffset = pos &+ totalLen
        state._setTopDictionaryKey(
            start: payloadStart,
            end: pos &+ totalLen
        )
        return true
    }

    /// Speculatively matches a pre-framed CBOR major-3 key (`[header || utf8Bytes]`) at the
    /// current read cursor. On match, updates canonical-order tracking, coding path, and advances
    /// past the key; on mismatch (or canonical-order mismatch after a prior key), leaves the
    /// cursor untouched and returns `false`.
    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _tryMatchCanonicalCBORKey(
        _ preframedKey: StaticString,
        cursor: inout _CBORStructCursor
    ) -> Bool {
        _tryMatchCanonicalCBORKeyInternal(preframedKey, cursor: &cursor)
    }

    // Outlined single-call primitive decoders for macro-generated pull-loop switch arms.

    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _decodeField(into out: inout String?) throws(CodingError.Decoding) {
        out = try self.decode(String.self)
    }

    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _decodeOptionalField(into out: inout String?) throws(CodingError.Decoding) {
        out = try self.decode(String?.self)
    }

    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _decodeField(into out: inout Int?) throws(CodingError.Decoding) {
        out = try self.decode(Int.self)
    }

    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _decodeField(into out: inout Int64?) throws(CodingError.Decoding) {
        out = try self.decode(Int64.self)
    }

    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _decodeField(into out: inout Int32?) throws(CodingError.Decoding) {
        out = try self.decode(Int32.self)
    }

    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _decodeField(into out: inout UInt64?) throws(CodingError.Decoding) {
        out = try self.decode(UInt64.self)
    }

    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _decodeField(into out: inout UInt32?) throws(CodingError.Decoding) {
        out = try self.decode(UInt32.self)
    }

    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _decodeField(into out: inout Bool?) throws(CodingError.Decoding) {
        out = try self.decode(Bool.self)
    }

    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _decodeField(into out: inout Double?) throws(CodingError.Decoding) {
        out = try self.decode(Double.self)
    }

    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _decodeField(into out: inout [UInt8]?) throws(CodingError.Decoding) {
        out = try self.decode([UInt8].self)
    }

    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _trySpecField(
        _ preframedKey: StaticString,
        into out: inout String?,
        cursor: inout _CBORStructCursor
    ) throws(CodingError.Decoding) -> Bool {
        guard _tryMatchCanonicalCBORKeyInternal(preframedKey, cursor: &cursor) else { return false }
        out = try self.decode(String.self)
        cursor.hasMore = try _advanceObjectFieldInternal(&cursor)
        return true
    }

    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _trySpecOptionalField(
        _ preframedKey: StaticString,
        into out: inout String?,
        cursor: inout _CBORStructCursor
    ) throws(CodingError.Decoding) -> Bool {
        guard _tryMatchCanonicalCBORKeyInternal(preframedKey, cursor: &cursor) else { return false }
        out = try self.decode(String?.self)
        cursor.hasMore = try _advanceObjectFieldInternal(&cursor)
        return true
    }

    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _trySpecField(
        _ preframedKey: StaticString,
        into out: inout Int?,
        cursor: inout _CBORStructCursor
    ) throws(CodingError.Decoding) -> Bool {
        guard _tryMatchCanonicalCBORKeyInternal(preframedKey, cursor: &cursor) else { return false }
        out = try self.decode(Int.self)
        cursor.hasMore = try _advanceObjectFieldInternal(&cursor)
        return true
    }

    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _trySpecField(
        _ preframedKey: StaticString,
        into out: inout Int64?,
        cursor: inout _CBORStructCursor
    ) throws(CodingError.Decoding) -> Bool {
        guard _tryMatchCanonicalCBORKeyInternal(preframedKey, cursor: &cursor) else { return false }
        out = try self.decode(Int64.self)
        cursor.hasMore = try _advanceObjectFieldInternal(&cursor)
        return true
    }

    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _trySpecField(
        _ preframedKey: StaticString,
        into out: inout Int32?,
        cursor: inout _CBORStructCursor
    ) throws(CodingError.Decoding) -> Bool {
        guard _tryMatchCanonicalCBORKeyInternal(preframedKey, cursor: &cursor) else { return false }
        out = try self.decode(Int32.self)
        cursor.hasMore = try _advanceObjectFieldInternal(&cursor)
        return true
    }

    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _trySpecField(
        _ preframedKey: StaticString,
        into out: inout UInt64?,
        cursor: inout _CBORStructCursor
    ) throws(CodingError.Decoding) -> Bool {
        guard _tryMatchCanonicalCBORKeyInternal(preframedKey, cursor: &cursor) else { return false }
        out = try self.decode(UInt64.self)
        cursor.hasMore = try _advanceObjectFieldInternal(&cursor)
        return true
    }

    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _trySpecField(
        _ preframedKey: StaticString,
        into out: inout UInt32?,
        cursor: inout _CBORStructCursor
    ) throws(CodingError.Decoding) -> Bool {
        guard _tryMatchCanonicalCBORKeyInternal(preframedKey, cursor: &cursor) else { return false }
        out = try self.decode(UInt32.self)
        cursor.hasMore = try _advanceObjectFieldInternal(&cursor)
        return true
    }

    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _trySpecField(
        _ preframedKey: StaticString,
        into out: inout Bool?,
        cursor: inout _CBORStructCursor
    ) throws(CodingError.Decoding) -> Bool {
        guard _tryMatchCanonicalCBORKeyInternal(preframedKey, cursor: &cursor) else { return false }
        out = try self.decode(Bool.self)
        cursor.hasMore = try _advanceObjectFieldInternal(&cursor)
        return true
    }

    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _trySpecField(
        _ preframedKey: StaticString,
        into out: inout Double?,
        cursor: inout _CBORStructCursor
    ) throws(CodingError.Decoding) -> Bool {
        guard _tryMatchCanonicalCBORKeyInternal(preframedKey, cursor: &cursor) else { return false }
        out = try self.decode(Double.self)
        cursor.hasMore = try _advanceObjectFieldInternal(&cursor)
        return true
    }

    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _trySpecField(
        _ preframedKey: StaticString,
        into out: inout [UInt8]?,
        cursor: inout _CBORStructCursor
    ) throws(CodingError.Decoding) -> Bool {
        guard _tryMatchCanonicalCBORKeyInternal(preframedKey, cursor: &cursor) else { return false }
        out = try self.decode([UInt8].self)
        cursor.hasMore = try _advanceObjectFieldInternal(&cursor)
        return true
    }
}
