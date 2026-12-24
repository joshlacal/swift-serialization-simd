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

#if canImport(CollectionsInternal)
internal import CollectionsInternal
#elseif canImport(BasicContainers)
internal import BasicContainers
#endif

// NOTE: Embedded Swift: open question whether to avoid any `final class` internals there, since Embedded does not pay the same typed-throws overhead. No class-based internals exist in this file today.

/// Streaming UTF-8 JSON decoder backing ``NewJSONDecoder``.
///
/// - Note: **Duplicate-key policy (fork deviation from upstream `d8815e97`):**
///   When ``NewJSONDecoder/Options/rejectsDuplicateKeys`` is `true` (the default),
///   ``NewJSONDecoder`` checks the whole document for repeated object keys before this parser
///   runs and refuses it with `dataCorrupted`, so none of the paths below sees a repeated key.
///   When it is `false`, the `[Key: Value]` fast paths (`decode([Key: Value].self, sizeHint:)` for both
///   `JSONDecodable` and `CommonDecodable`) keep the **first occurrence** of duplicate keys while
///   still decoding and validating subsequent duplicate values, matching ``JSONPrimitiveDecoder``,
///   Swift Foundation's `JSONDecoder`, and Petrel's iOS 18↔26 backend parity contract. Pristine
///   upstream `swiftlang/swift-serialization` (`d8815e97`) overwrote with `result[key] = value`
///   (last-occurrence-wins).
///   Field-iteration loops on ``DictionaryDecoder`` (`decodeEachField`, `decodeEachKeyAndValue`,
///   `decodeEachKey`) yield every key-value pair in wire order without deduplicating so struct and
///   custom decoders choose their own duplicate policy (first-wins, last-wins, or rejection).
@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
@frozen
public struct JSONParserDecoder: JSONDecoderProtocol, ~Escapable {
    @usableFromInline
    internal typealias Options = NewJSONDecoder.Options
    
    // Structures with container nesting deeper than this limit are not valid.
    @usableFromInline
    internal static var maximumRecursionDepth: Int { 512 }
    
    /// Bit 62 marks Mode 1 (`withWrappingDecoder` value-skip at `preValueOffset`);
    /// bit 62 clear with `>= 0` marks Mode 2 (`withWrappingDecoderSkippingPeekedField` field-skip
    /// at `keyOpenQuoteOffset`). Because `readOffset < 2^60`, the hot loop's single
    /// `readOffset == peekedMatchOffset` compare is false for both `-1` and Mode 1 hints.
    @usableFromInline internal static var _peekFlagMode1ValueSkip: Int { 1 &<< 62 }
    @usableFromInline internal static var _peekFlagIsLeading: Int { 1 &<< 61 }
    @usableFromInline internal static var _peekOffsetMask: Int { (1 &<< 60) &- 1 }

    @usableFromInline
    internal var state: ParserState
    
    @usableFromInline
    internal var midContainer: Bool

    /// Encoded match offset for the single field cached by `DictionaryDecoder.peekField`,
    /// or `-1` when no hint is active. Stored by value (no stack pointers) so LLVM keeps
    /// everything in registers with zero stack-canary overhead.
    @usableFromInline
    internal var peekedMatchOffset: Int

    @usableFromInline
    internal var peekedJumpOffset: Int
        
    @inlinable
    @inline(__always)
    @_lifetime(copy state)
    init(
        state: ParserState,
        midContainer: Bool = false,
        peekedMatchOffset: Int = -1,
        peekedJumpOffset: Int = -1
    ) {
        self.state = state
        self.midContainer = midContainer
        self.peekedMatchOffset = peekedMatchOffset
        self.peekedJumpOffset = peekedJumpOffset
    }
    
    @inlinable
    public var codingPath: CodingPath {
        state.codingPath
    }
    
    public typealias StructDecoder = DictionaryDecoder
    @frozen
    public struct DictionaryDecoder: JSONDictionaryDecoder, ~Escapable {
        public typealias FieldDecoder = JSONParserDecoder.FieldDecoder
        public typealias ValueDecoder = JSONParserDecoder
        
        @usableFromInline
        var innerParser: JSONParserDecoder

        /// In an inner `midContainer` decoder: encoded Mode 1 (`postColon | bit62`) or Mode 2
        /// (`keyOpenQuoteOffset`) match target, or `-1`.
        /// In an outer decoder after `peekField`: `postColonOffset | bit62`.
        @usableFromInline
        var peekedMatchOffset: Int

        /// Target offset to jump to (`valueEnd` in Mode 1, or `skipAfterOffset` in Mode 2).
        @usableFromInline
        var peekedJumpOffset: Int

        /// Set only by `peekField` on an outer decoder: `keyOpenQuoteOffset | (isLeading ? bit61 : 0)`, or `-1`.
        @usableFromInline
        var peekedKeyAndLeading: Int

        @usableFromInline
        @inline(never)
        @_lifetime(copy parserState)
        init(
            parserState: ParserState,
            midContainer: Bool,
            peekedMatchOffset: Int = -1,
            peekedJumpOffset: Int = -1
        ) throws(CodingError.Decoding) {
            self.innerParser = JSONParserDecoder(state: parserState)
            if !midContainer {
                self.peekedMatchOffset = -1
                self.peekedJumpOffset = -1
                self.peekedKeyAndLeading = -1
                if _slowPath(self.innerParser.state.depth >= self.innerParser.state.maximumDepth) {
                    try self.innerParser.state._throwTooManyNestedContainers()
                }
                self.innerParser.state.depth += 1

                let brace = try self.innerParser.state.consumeWhitespaceAndPeekDecoding()
                if _slowPath(brace != ._openbrace) {
                    try self.innerParser.state._throwUnexpectedCharacter(context: "at beginning of object", ascii: brace)
                }
                self.innerParser.state.reader.moveReaderIndex(forwardBy: 1) // consume open brace
            } else {
                self.peekedMatchOffset = peekedMatchOffset
                self.peekedJumpOffset = peekedJumpOffset
                self.peekedKeyAndLeading = -1
            }
        }
        
        @inlinable
        public var codingPath: CodingPath {
            innerParser.codingPath
        }
        
        @usableFromInline
        @inline(never)
        @_optimize(size)
        internal static func _rawSpanMatchesKeyLong(
            _ bytes: RawSpan,
            at offset: Int,
            keyStart ptr: UnsafePointer<UInt8>,
            count len: Int
        ) -> Bool {
            var i = 0
            while i &+ 8 <= len {
                if bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset &+ i, as: UInt64.self)
                    != UnsafeRawPointer(ptr).loadUnaligned(fromByteOffset: i, as: UInt64.self) {
                    return false
                }
                i &+= 8
            }
            return bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset &+ len &- 8, as: UInt64.self)
                == UnsafeRawPointer(ptr).loadUnaligned(fromByteOffset: len &- 8, as: UInt64.self)
        }

        /// Closure-free unaligned raw-byte comparison between `bytes[offset..<(offset+len)]`
        /// and a `StaticString` pointer (`ptr`), avoiding `RawSpan.withUnsafeBytes` closure overhead.
        @inlinable
        @inline(__always)
        internal static func _rawSpanMatchesKey(
            _ bytes: RawSpan,
            at offset: Int,
            keyStart ptr: UnsafePointer<UInt8>,
            count len: Int
        ) -> Bool {
            if _fastPath(bytes._loadByteUnchecked(offset &+ len) == ._quote) {
                if len == 0 { return true }
                if len >= 16 {
                    #if !SERIALIZATION_SCALAR_EMBEDDED && !(hasFeature(Embedded) && !(arch(arm64) || arch(x86_64)))
                    if _fastPath(len <= 32) {
                        let l0 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: SIMD16<UInt8>.self)
                        let r0 = UnsafeRawPointer(ptr).loadUnaligned(as: SIMD16<UInt8>.self)
                        let l1 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset &+ len &- 16, as: SIMD16<UInt8>.self)
                        let r1 = UnsafeRawPointer(ptr).loadUnaligned(fromByteOffset: len &- 16, as: SIMD16<UInt8>.self)
                        let diff = unsafeBitCast((l0 ^ r0) | (l1 ^ r1), to: SIMD2<UInt64>.self)
                        return (diff[0] | diff[1]) == 0
                    }
                    #endif
                    return _rawSpanMatchesKeyLong(bytes, at: offset, keyStart: ptr, count: len)
                }
                if len >= 8 {
                    let l0 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: UInt64.self)
                    let r0 = UnsafeRawPointer(ptr).loadUnaligned(as: UInt64.self)
                    let l1 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset &+ len &- 8, as: UInt64.self)
                    let r1 = UnsafeRawPointer(ptr).loadUnaligned(fromByteOffset: len &- 8, as: UInt64.self)
                    return ((l0 ^ r0) | (l1 ^ r1)) == 0
                }
                if len >= 4 {
                    let l0 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: UInt32.self)
                    let r0 = UnsafeRawPointer(ptr).loadUnaligned(as: UInt32.self)
                    let l1 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset &+ len &- 4, as: UInt32.self)
                    let r1 = UnsafeRawPointer(ptr).loadUnaligned(fromByteOffset: len &- 4, as: UInt32.self)
                    return ((l0 ^ r0) | (l1 ^ r1)) == 0
                }
                if len >= 2 {
                    let l0 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: UInt16.self)
                    let r0 = UnsafeRawPointer(ptr).loadUnaligned(as: UInt16.self)
                    let l1 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset &+ len &- 2, as: UInt16.self)
                    let r1 = UnsafeRawPointer(ptr).loadUnaligned(fromByteOffset: len &- 2, as: UInt16.self)
                    return ((l0 ^ r0) | (l1 ^ r1)) == 0
                }
                return bytes._loadByteUnchecked(offset) == ptr[0]
            }
            return false
        }

        @inlinable
        @_lifetime(self: copy self)
        public mutating func decodeExpectedOrderField(required: Bool, matchingClosure: (UTF8Span) -> Bool, optimizedSafeStringKey: JSONSafeStringKey?, andValue valueDecoderClosure: (inout ValueDecoder) throws(CodingError.Decoding) -> Void) throws(CodingError.Decoding) -> Bool {
            // The dictionary could be empty.
            var nextChar = try innerParser.state.consumeWhitespaceAndPeekDecoding()
            if _slowPath(innerParser.state.reader.readOffset == peekedMatchOffset) {
                let skipTo = peekedJumpOffset
                peekedMatchOffset = -1
                innerParser.state.reader.readOffset = skipTo
                nextChar = try innerParser.state.consumeWhitespaceAndPeekDecoding()
            }
            if nextChar == ._closebrace {
                return !required
            }
            
            if _slowPath(nextChar != ._quote) {
                try innerParser.state._throwUnexpectedCharacter(context: "at beginning of object key", ascii: nextChar)
            }
            
            let savedPosition = innerParser.state.reader.readOffset
            let keyStart = savedPosition &+ 1
            let matches: Bool
            if let key = optimizedSafeStringKey {
                if _fastPath(key.string.hasPointerRepresentation) {
                    let keyLen = key.string.utf8CodeUnitCount
                    let end = innerParser.state.reader.endOffset
                    if _fastPath((end &- keyStart) >= keyLen &+ 1 && Self._rawSpanMatchesKey(innerParser.state.reader.bytes, at: keyStart, keyStart: key.string.utf8Start, count: keyLen)) {
                        innerParser.state.reader.readOffset = keyStart &+ keyLen &+ 1
                        matches = true
                    } else {
                        matches = false
                    }
                } else {
                    innerParser.state.reader.readOffset = keyStart
                    let parsed = try innerParser.state.parsedStringContentAndTrailingQuoteDecoding()
                    switch parsed {
                    case .span(let span):
                        matches = key.string.withUTF8SpanForCodable { keySpan in
                            DecodingFieldUTF8SpanRawByteEquivalanceComparator(span).matchesSpan(keySpan)
                        }
                    case .string(let str, _):
                        matches = key.string.withUTF8SpanForCodable { keySpan in
                            DecodingFieldUTF8SpanRawByteEquivalanceComparator(str.utf8Span).matchesSpan(keySpan)
                        }
                    }
                }
            } else {
                innerParser.state.reader.readOffset = keyStart
                let parsed = try innerParser.state.parsedStringContentAndTrailingQuoteDecoding()
                switch parsed {
                case .span(let span):
                    matches = matchingClosure(span)
                case .string(let str, _):
                    matches = matchingClosure(str.utf8Span)
                }
            }
            
            guard matches else {
                innerParser.state.reader.readOffset = savedPosition
                return !required
            }
            
            let rawKeyEnd = innerParser.state.reader.readOffset &- 1
            
            // Fast path for immediate `:` (and optional single `' '` in pretty JSON).
            let colonPos = innerParser.state.reader.readOffset
            let end = innerParser.state.reader.endOffset
            if _fastPath(colonPos < end && innerParser.state.reader.bytes._loadByteUnchecked(colonPos) == ._colon) {
                let afterColon = colonPos &+ 1
                if _fastPath(afterColon < end && innerParser.state.reader.bytes._loadByteUnchecked(afterColon) == ._space) {
                    innerParser.state.reader.readOffset = colonPos &+ 2
                } else {
                    innerParser.state.reader.readOffset = afterColon
                }
            } else {
                try innerParser.state._consumeColonSlowDecoding()
            }
            
            innerParser.state._setTopDictionaryKey(start: keyStart, end: rawKeyEnd)
            
            let preValueOffset = self.innerParser.state.reader.readOffset
            try valueDecoderClosure(&innerParser)
            if _slowPath(innerParser.state.reader.readOffset == preValueOffset) {
                try innerParser.state.skipValue()
            }
            
            // Fast path for compact `,"` or `}` separator between consecutive object fields.
            let sepPos = innerParser.state.reader.readOffset
            if _fastPath(sepPos < end) {
                let sep = innerParser.state.reader.bytes._loadByteUnchecked(sepPos)
                if _fastPath(sep == ._comma && sepPos &+ 1 < end) {
                    let afterComma = innerParser.state.reader.bytes._loadByteUnchecked(sepPos &+ 1)
                    if _fastPath(afterComma == ._quote) {
                        innerParser.state.reader.readOffset = sepPos &+ 1
                        return true
                    }
                } else if sep == ._closebrace {
                    return true
                }
            }

            try innerParser.state._consumeObjectSeparatorAfterExpectedFieldDecoding()
            
            return true
        }
        
        /// Iterates every key-value pair in wire order, including duplicate keys, so struct and
        /// custom decoders decide their own duplicate-field policy (first-wins, last-wins, or
        /// rejection).
        @inlinable
        @_lifetime(self: copy self)
        public mutating func decodeEachField(_ fieldDecoderClosure: (inout FieldDecoder) throws(CodingError.Decoding) -> Void, andValue valueDecoderClosure: (inout JSONParserDecoder) throws(CodingError.Decoding) -> Void) throws(CodingError.Decoding) {
            // The dictionary could be empty.
            let nextChar = try innerParser.state.consumeWhitespaceAndPeekDecoding()
            if nextChar == ._closebrace {
                return
            }
            
            var foundQuote = nextChar == ._quote
            var foundCloseBrace = false
            while !foundCloseBrace {
                if _slowPath(!foundQuote) {
                    try innerParser.state._throwUnexpectedObjectKeyAtCurrent()
                }
                if _slowPath(innerParser.state.reader.readOffset == peekedMatchOffset) {
                    let skipTo = peekedJumpOffset
                    peekedMatchOffset = -1
                    innerParser.state.reader.readOffset = skipTo
                    switch innerParser.state.reader.bytes._loadByteUnchecked(skipTo) {
                    case ._quote: foundQuote = true
                    case ._closebrace: foundCloseBrace = true
                    default: foundQuote = false
                    }
                    continue
                }
                innerParser.state.reader.moveReaderIndex(forwardBy: 1) // consume open quote
                
                let keyStart = innerParser.state.reader.readOffset
                do {
                    let key = try innerParser.state.parsedStringContentAndTrailingQuoteDecoding()
                    var fieldDecoder = FieldDecoder(string: key)
                    try fieldDecoderClosure(&fieldDecoder)
                }
                let rawKeyEnd = innerParser.state.reader.readOffset &- 1
                
                let colonPos = innerParser.state.reader.readOffset
                let end = innerParser.state.reader.endOffset
                if _fastPath(colonPos < end && innerParser.state.reader.bytes._loadByteUnchecked(colonPos) == ._colon) {
                    let afterColon = colonPos &+ 1
                    if _fastPath(afterColon < end && innerParser.state.reader.bytes._loadByteUnchecked(afterColon) == ._space) {
                        innerParser.state.reader.readOffset = colonPos &+ 2
                    } else {
                        innerParser.state.reader.readOffset = afterColon
                    }
                } else {
                    try innerParser.state._consumeColonSlowDecoding()
                }
                
                innerParser.state._setTopDictionaryKey(start: keyStart, end: rawKeyEnd)
                
                let preValueOffset = self.innerParser.state.reader.readOffset
                try valueDecoderClosure(&innerParser)
                if _slowPath(innerParser.state.reader.readOffset == preValueOffset) {
                    if (preValueOffset | JSONParserDecoder._peekFlagMode1ValueSkip) == peekedMatchOffset {
                        innerParser.state.reader.readOffset = peekedJumpOffset
                        peekedMatchOffset = -1
                    } else {
                        try innerParser.state.skipValue()
                    }
                }
                
                // Fast path for compact `,"` or `}` separator; pretty/whitespace/error outlined.
                let sepPos = innerParser.state.reader.readOffset
                if _fastPath(sepPos < end) {
                    let sep = innerParser.state.reader.bytes._loadByteUnchecked(sepPos)
                    if _fastPath(sep == ._comma && sepPos &+ 1 < end) {
                        let afterComma = innerParser.state.reader.bytes._loadByteUnchecked(sepPos &+ 1)
                        if _fastPath(afterComma == ._quote) {
                            innerParser.state.reader.readOffset = sepPos &+ 1
                            foundQuote = true
                            continue
                        }
                    } else if sep == ._closebrace {
                        foundCloseBrace = true
                        continue
                    }
                }

                switch try innerParser.state._advanceObjectAfterValueDecoding() {
                case ._quote: foundQuote = true
                case ._closebrace: foundCloseBrace = true
                default: foundQuote = false
                }
            }
        }
        
        // NOTE: decodeKey/decodeEachField/decodeEachKeyAndValue intentionally duplicate the member loop so each stays a
        // single specialised loop; open question: can a shared @inline(__always) helper match their performance?
        @inlinable
        @_lifetime(self: copy self)
        public mutating func decodeEachKeyAndValue(_ closure: (String, inout ValueDecoder) throws(CodingError.Decoding) -> Bool) throws(CodingError.Decoding) {
            // The dictionary could be empty.
            let nextChar = try innerParser.state.consumeWhitespaceAndPeekDecoding()
            if nextChar == ._closebrace {
                // NOTE: Repeated "flatten" passes over one object are unsupported: a second pass that sees `}` returns here
                // without consuming it. Open question: should a third pass be detected and rejected explicitly?
                return
            }
            
            var foundQuote = nextChar == ._quote
            var foundCloseBrace = false
            while !foundCloseBrace {
                if _slowPath(!foundQuote) {
                    try innerParser.state._throwUnexpectedObjectKeyAtCurrent()
                }
                if _slowPath(innerParser.state.reader.readOffset == peekedMatchOffset) {
                    let skipTo = peekedJumpOffset
                    peekedMatchOffset = -1
                    innerParser.state.reader.readOffset = skipTo
                    switch innerParser.state.reader.bytes._loadByteUnchecked(skipTo) {
                    case ._quote: foundQuote = true
                    case ._closebrace: foundCloseBrace = true
                    default: foundQuote = false
                    }
                    continue
                }
                innerParser.state.reader.moveReaderIndex(forwardBy: 1) // consume open quote
                
                let keyStart = innerParser.state.reader.readOffset
                let key = try innerParser.state.decodeStringValueDecoding()
                let rawKeyEnd = innerParser.state.reader.readOffset &- 1
                
                let colonPos = innerParser.state.reader.readOffset
                if _fastPath(colonPos < innerParser.state.reader.endOffset && innerParser.state.reader.bytes._loadByteUnchecked(colonPos) == ._colon) {
                    innerParser.state.reader.readOffset = colonPos &+ 1
                } else {
                    try innerParser.state._consumeColonSlowDecoding()
                }
                
                // Update coding path with the key
                innerParser.state._setTopDictionaryKey(start: keyStart, end: rawKeyEnd)
                
                let preValueOffset = self.innerParser.state.reader.readOffset
                let stopped = try closure(key, &innerParser)
                if _slowPath(innerParser.state.reader.readOffset == preValueOffset) {
                    try innerParser.state.skipValue()
                }
                
                // `assumesTopLevelDictionary` wraps brace-less top-level inputs at `NewJSONDecoder` entry, so EOF here is always an error.
                let next = try innerParser.state.consumeWhitespaceAndPeekDecoding()
                switch next {
                case ._comma:
                    innerParser.state.reader.moveReaderIndex(forwardBy: 1) // consume comma (which *could* be a trailing comma)
                    
                    switch try innerParser.state.consumeWhitespaceAndPeekDecoding() {
                    case ._quote: foundQuote = true
                    case ._closebrace: foundCloseBrace = true
                    // Anything else after a comma is not a key; previously `foundQuote`
                    // stayed true from the prior key and the stray byte was consumed as
                    // an open quote (e.g. `{"a":1,x":2}` was accepted).
                    default: foundQuote = false
                    }
                case ._closebrace:
                    foundCloseBrace = true
                default:
                    try innerParser.state._throwUnexpectedCharacter(context: "in object", ascii: next)
                }
                
                // If stopped, exit loop by returning early, before potentially consuming a close brace. Parser should be queued up to the next quote or the close brace.
                if stopped { return }
            }
        }
        
        @_lifetime(self: copy self)
        public mutating func decodeKeyAndValue(_ closure: (String, inout JSONParserDecoder) throws(CodingError.Decoding) -> Void) throws(CodingError.Decoding) -> Bool {
            var key: String = ""
            return try self.decodeKey { keyDecoder throws(CodingError.Decoding) in
                key = try keyDecoder.decode(String.self)
            } andValue: { valueDecoder throws(CodingError.Decoding) in
                try closure(key, &valueDecoder)
            }
        }
        
        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        public mutating func withWrappingDecoder<T>(_ closure: (inout ValueDecoder) throws(CodingError.Decoding) -> T) throws(CodingError.Decoding) -> T {
            var decoder = JSONParserDecoder(
                state: self.innerParser.state,
                midContainer: true,
                peekedMatchOffset: self.peekedMatchOffset,
                peekedJumpOffset: self.peekedJumpOffset
            )
            let result = try closure(&decoder)
            self.innerParser.state.copyRelevantState(from: decoder.state)
            return result
        }

        /// Inline minified fast path resolving the byte offset immediately following the peeked
        /// field's separator (`,` or `}`), outlining pretty-printed whitespace to a cold helper.
        @inlinable
        @inline(__always)
        internal func _resolveAfterPeekedValue(from valueEnd: Int) -> Int {
            let end = self.innerParser.state.reader.endOffset
            if _fastPath(valueEnd < end) {
                let b = self.innerParser.state.reader.bytes._loadByteUnchecked(valueEnd)
                if _fastPath(b == ._comma) {
                    let next = valueEnd &+ 1
                    if _fastPath(next < end) {
                        let b2 = self.innerParser.state.reader.bytes._loadByteUnchecked(next)
                        if _fastPath(b2 > ._space) {
                            return next
                        }
                    }
                } else if b == ._closebrace {
                    return valueEnd
                }
            }
            return _resolveAfterPeekedValueSlow(from: valueEnd)
        }

        @usableFromInline
        @inline(never)
        internal func _resolveAfterPeekedValueSlow(from valueEnd: Int) -> Int {
            var sepReader = self.innerParser.state.reader
            sepReader.readOffset = valueEnd
            guard let sep = try? sepReader.consumeWhitespaceAndPeek() else {
                return -1
            }
            if sep == ._comma {
                sepReader.moveReaderIndex(forwardBy: 1)
                guard (try? sepReader.consumeWhitespaceAndPeek()) != nil else {
                    return -1
                }
                return sepReader.readOffset
            } else if sep == ._closebrace {
                return sepReader.readOffset
            }
            return -1
        }

        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        public mutating func withWrappingDecoderSkippingPeekedField<T>(_ closure: (inout ValueDecoder) throws(CodingError.Decoding) -> T) throws(CodingError.Decoding) -> T {
            if _fastPath(self.peekedKeyAndLeading >= 0) {
                let afterOffset = self._resolveAfterPeekedValue(from: self.peekedJumpOffset)
                if _fastPath(afterOffset >= 0) {
                    if _fastPath((self.peekedKeyAndLeading & JSONParserDecoder._peekFlagIsLeading) != 0) {
                        // Fast path ($type-first, including $type-only and trailing comma):
                        // advance directly past the validated leading field and its comma (or to `}`).
                        var decoder = JSONParserDecoder(state: self.innerParser.state, midContainer: true)
                        decoder.state.reader.readOffset = afterOffset
                        let result = try closure(&decoder)
                        self.innerParser.state.copyRelevantState(from: decoder.state)
                        self.peekedKeyAndLeading = -1
                        self.peekedMatchOffset = -1
                        return result
                    }
                    let keyOffset = self.peekedKeyAndLeading & JSONParserDecoder._peekOffsetMask
                    var decoder = JSONParserDecoder(
                        state: self.innerParser.state,
                        midContainer: true,
                        peekedMatchOffset: keyOffset,
                        peekedJumpOffset: afterOffset
                    )
                    let result = try closure(&decoder)
                    self.innerParser.state.copyRelevantState(from: decoder.state)
                    self.peekedKeyAndLeading = -1
                    self.peekedMatchOffset = -1
                    return result
                }
            }
            var decoder = JSONParserDecoder(state: self.innerParser.state, midContainer: true)
            let result = try closure(&decoder)
            self.innerParser.state.copyRelevantState(from: decoder.state)
            return result
        }

        /// Looks ahead in the remaining fields of the current object for `key` and, if
        /// found, decodes its value with `valueDecoderClosure`. The read cursor is always
        /// restored to where it was on entry, whether the key is found, missing, or an
        /// error is thrown, so the caller decodes the whole object afterwards as usual.
        ///
        /// - Duplicate keys: the FIRST occurrence of `key` wins. This matches the
        ///   first-match-wins behaviour of the other keyed decoding paths.
        /// - Validation contract: values of fields *before* the match are skipped with
        ///   the non-validating `fastSkipValue` (structure and string boundaries only; no
        ///   number grammar, escape, control-character or UTF-8 checks). That is only
        ///   sound because the cursor is reset and the caller MUST then re-decode the
        ///   object through a validating path, which rejects any malformed bytes that
        ///   were skipped here. Callers must not treat a successful `peekField` as proof
        ///   that the object is well-formed.
        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        internal mutating func _findPeekedStaticKey(
            _ key: StaticString
        ) throws(CodingError.Decoding) -> (keyOpenQuoteOffset: Int, keyStart: Int, rawKeyEnd: Int, postColonOffset: Int, isFirstField: Bool)? {
            var nextChar = try innerParser.state.consumeWhitespaceAndPeekDecoding()
            if nextChar == ._closebrace {
                return nil
            }

            var isFirstField = true
            while true {
                if _slowPath(nextChar != ._quote) {
                    try innerParser.state._throwUnexpectedCharacter(context: "at beginning of object key", ascii: nextChar)
                }
                let keyOpenQuoteOffset = innerParser.state.reader.readOffset
                innerParser.state.reader.moveReaderIndex(forwardBy: 1) // consume open quote

                let keyStart = innerParser.state.reader.readOffset
                var matched = false
                if _fastPath(key.hasPointerRepresentation) {
                    let keyLen = key.utf8CodeUnitCount
                    if keyLen == 0 {
                        if innerParser.state.reader.peek() == ._quote {
                            innerParser.state.reader.moveReaderIndex(forwardBy: 1)
                            matched = true
                        }
                    } else if innerParser.state.reader.peek() == key.utf8Start[0],
                              try innerParser.state.matchExpectedStringDecoding(key),
                              innerParser.state.reader.peek() == ._quote
                    {
                        innerParser.state.reader.moveReaderIndex(forwardBy: 1) // consume close quote
                        matched = true
                    }
                    if !matched {
                        innerParser.state.reader.readOffset = keyStart
                        let stopByte = try innerParser.state._skipUTF8StringTillQuoteOrBackslashDecoding()
                        if _fastPath(stopByte == ._quote) {
                            innerParser.state.reader.moveReaderIndex(forwardBy: 1) // consume close quote
                        } else {
                            innerParser.state.reader.readOffset = keyStart
                            let parsed = try innerParser.state.parsedStringContentAndTrailingQuoteDecoding()
                            switch parsed {
                            case .span(let span):
                                matched = span.span.withUnsafeBufferPointer { buff in
                                    guard buff.count == keyLen else { return false }
                                    guard let base = buff.baseAddress else { return keyLen == 0 }
                                    return DecodingFieldUTF8SpanRawByteEquivalanceComparator._rawBytesEqual(key.utf8Start, base, count: keyLen)
                                }
                            case .string(let s, _):
                                matched = key.withUTF8SpanForCodable { keySpan in
                                    DecodingFieldUTF8SpanRawByteEquivalanceComparator(s.utf8Span).matchesSpan(keySpan)
                                }
                            }
                        }
                    }
                } else {
                    let parsed = try innerParser.state.parsedStringContentAndTrailingQuoteDecoding()
                    switch parsed {
                    case .span(let span):
                        matched = key.withUTF8SpanForCodable { keySpan in
                            DecodingFieldUTF8SpanRawByteEquivalanceComparator(span).matchesSpan(keySpan)
                        }
                    case .string(let s, _):
                        matched = key.withUTF8SpanForCodable { keySpan in
                            DecodingFieldUTF8SpanRawByteEquivalanceComparator(s.utf8Span).matchesSpan(keySpan)
                        }
                    }
                }
                let rawKeyEnd = innerParser.state.reader.readOffset &- 1

                let colon = try innerParser.state.consumeWhitespaceAndPeekDecoding()
                if _slowPath(colon != ._colon) {
                    try innerParser.state._throwUnexpectedCharacter(context: "in between object key and value", ascii: colon)
                }
                let afterColon = innerParser.state.reader.readOffset &+ 1
                let postColonOffset: Int
                if afterColon < innerParser.state.reader.endOffset &&
                   innerParser.state.reader.bytes._loadByteUnchecked(afterColon) == ._space {
                    postColonOffset = afterColon &+ 1
                } else {
                    postColonOffset = afterColon
                }
                innerParser.state.reader.readOffset = postColonOffset

                if matched {
                    return (keyOpenQuoteOffset, keyStart, rawKeyEnd, postColonOffset, isFirstField)
                }

                isFirstField = false
                let remainingDepth = max(0, self.innerParser.state.maximumDepth - self.innerParser.state.depth)
                try innerParser.state._fastSkipValueDecoding(maxDepth: remainingDepth)

                let sep = try innerParser.state.consumeWhitespaceAndPeekDecoding()
                switch sep {
                case ._comma:
                    innerParser.state.reader.moveReaderIndex(forwardBy: 1)
                    nextChar = try innerParser.state.consumeWhitespaceAndPeekDecoding()
                    if nextChar == ._closebrace {
                        return nil
                    }
                case ._closebrace:
                    return nil
                default:
                    try innerParser.state._throwUnexpectedCharacter(context: "in object during peekField", ascii: sep)
                }
            }
        }

        @_lifetime(self: copy self)
        public mutating func peekField<T: ~Copyable>(
            key: StaticString,
            decodeValue valueDecoderClosure: (inout ValueDecoder) throws(CodingError.Decoding) -> T
        ) throws(CodingError.Decoding) -> T? {
            let savedOffset = innerParser.state.reader.readOffset
            self.peekedKeyAndLeading = -1
            self.peekedMatchOffset = -1
            defer { self.innerParser.state.reader.readOffset = savedOffset }

            guard let found = try _findPeekedStaticKey(key) else {
                return nil
            }
            let savedEntry = innerParser.state._topCodingPathEntry
            innerParser.state._setTopDictionaryKey(start: found.keyStart, end: found.rawKeyEnd)
            defer { self.innerParser.state._topCodingPathEntry = savedEntry }
            _ = try? innerParser.state.reader.consumeWhitespaceAndPeek()
            let firstValueByteOffset = innerParser.state.reader.readOffset
            let result: T
            do throws(CodingError.Decoding) {
                result = try valueDecoderClosure(&innerParser)
            } catch {
                try self.innerParser.state._rethrowWithCodingPath(error)
            }

            let valueEnd = innerParser.state.reader.readOffset
            if _fastPath(valueEnd > firstValueByteOffset && found.postColonOffset <= JSONParserDecoder._peekOffsetMask) {
                self.peekedKeyAndLeading = found.keyOpenQuoteOffset | (found.isFirstField ? JSONParserDecoder._peekFlagIsLeading : 0)
                self.peekedMatchOffset = found.postColonOffset | JSONParserDecoder._peekFlagMode1ValueSkip
                self.peekedJumpOffset = valueEnd
            }

            return result
        }
        
        public func prepareIntermediateValueStorage() -> JSONIntermediateKeyValueStorage {
            .init(options: self.innerParser.state.options.pointer.pointee)
        }
        
        @usableFromInline
        @inline(never)
        @_lifetime(self: copy self)
        internal mutating func _finish() throws(CodingError.Decoding) {
            // In many cases we may have already fouund the close brace. If we haven't, then we have to decode and skip value any remaining values.
            if innerParser.state.reader.peek() != ._closebrace {
                try self.decodeEachField { _ in /* do nothing */ } andValue: { _ in /* do nothing */ }
                assert(innerParser.state.reader.peek() == ._closebrace)
            }
            innerParser.state.reader.moveReaderIndex(forwardBy: 1) // consume close brace
            innerParser.state.depth -= 1
        }
    }
    
    @frozen
    public struct FieldDecoder: JSONFieldDecoder, ~Escapable {
        @usableFromInline
        let string: ParserState.DocumentReader.ParsedString
        
        @inlinable
        @_lifetime(copy string)
        init(string: ParserState.DocumentReader.ParsedString) {
            self.string = string
        }
        
        @usableFromInline
        @inline(never)
        @_optimize(size)
        internal static func _decodeEscaped<T: DecodingField>(_: T.Type, string: String) throws(CodingError.Decoding) -> T {
            return try T.field(for: string)
        }

        @_alwaysEmitIntoClient
        @inlinable
        public func decode<T: DecodingField>(_: T.Type) throws(CodingError.Decoding) -> T {
            switch string {
            case .span(let span):
                return try T.field(for: span)
            case .string(let string, _):
                return try Self._decodeEscaped(T.self, string: string)
            }
        }
        
        @_alwaysEmitIntoClient
        public func matches(_ field: some DecodingField) -> Bool {
            switch string {
            case .span(let span):
                field.matches(span)
            case .string(let string, _):
                field.matches(string)
            }
        }
        
        // NOTE: StaticString overload exists because the generic `matches(_: some DecodingField)` did not reliably inline.
        @_alwaysEmitIntoClient
        public func matches(_ key: StaticString) -> Bool {
            switch string {
            case .span(let span):
                return key ~= DecodingFieldUTF8SpanRawByteEquivalanceComparator(span)
            case .string(let string, _):
                return key ~= DecodingFieldUTF8SpanRawByteEquivalanceComparator(string.utf8Span)
            }
        }
    }
    
    @frozen
    public struct ArrayDecoder: JSONArrayDecoder, ~Escapable {
        public typealias ElementDecoder = JSONParserDecoder
        
        @usableFromInline
        var innerParser: JSONParserDecoder
        @usableFromInline
        var hasNext: Bool
        
        @usableFromInline
        @inline(never)
        @_lifetime(copy parserState)
        init(parserState: ParserState, midContainer: Bool) throws(CodingError.Decoding) {
            self.innerParser = .init(state: parserState)
            
            if !midContainer {
                // Check depth limit before creating container
                if _slowPath(self.innerParser.state.depth >= self.innerParser.state.maximumDepth) {
                    try self.innerParser.state._throwTooManyNestedContainers()
                }
                
                self.innerParser.state.depth += 1
                let pos = self.innerParser.state.reader.readOffset
                let end = self.innerParser.state.reader.endOffset
                if _fastPath(pos &+ 1 < end && self.innerParser.state.reader.bytes._loadByteUnchecked(pos) == ._openbracket) {
                    let next = self.innerParser.state.reader.bytes._loadByteUnchecked(pos &+ 1)
                    if _fastPath(next > ._space && next != ._closebracket) {
                        self.innerParser.state.reader.readOffset = pos &+ 1
                        self.hasNext = true
                    } else {
                        self.innerParser.state.reader.readOffset = pos &+ 1
                        self.hasNext = try innerParser._prepareForArrayFirstElementSlowDecoding()
                    }
                } else {
                    try innerParser.parseArrayBeginningDecoding()
                    self.hasNext = try innerParser._prepareForArrayFirstElementSlowDecoding()
                }
            } else {
                self.hasNext = try innerParser._prepareForArrayFirstElementSlowDecoding()
            }
        }
        
        @inlinable
        public var codingPath: CodingPath {
            innerParser.codingPath
        }
        
        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        public mutating func decodeNext<T: ~Copyable>(_ closure: (inout JSONParserDecoder) throws(CodingError.Decoding) -> T) throws(CodingError.Decoding) -> T? {
            guard hasNext else {
                return nil
            }
            self.innerParser.state._incrementTopArrayIndex()
            let result = try closure(&innerParser)
            let cur = self.innerParser.state.reader.readOffset
            let end = self.innerParser.state.reader.endOffset
            if _fastPath(cur < end) {
                let sep = self.innerParser.state.reader.bytes._loadByteUnchecked(cur)
                if _fastPath(sep == ._comma) {
                    let nextPos = cur &+ 1
                    if _fastPath(nextPos < end) {
                        let next = self.innerParser.state.reader.bytes._loadByteUnchecked(nextPos)
                        if _fastPath(next > ._space && next != ._closebracket) {
                            self.innerParser.state.reader.readOffset = nextPos
                            hasNext = true
                            return result
                        }
                    }
                } else if sep == ._closebracket {
                    hasNext = false
                    return result
                }
            }
            hasNext = try innerParser._prepareForArrayNextElementSlowDecoding()
            return result
        }
        
        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        public mutating func decodeEachElement(_ closure: (inout ElementDecoder) throws(CodingError.Decoding) -> Void) throws(CodingError.Decoding) {
            // noop for empty array
            guard hasNext else { return }
            while true {
                self.innerParser.state._incrementTopArrayIndex()
                try closure(&innerParser)
                let cur = self.innerParser.state.reader.readOffset
                let end = self.innerParser.state.reader.endOffset
                if _fastPath(cur < end) {
                    let sep = self.innerParser.state.reader.bytes._loadByteUnchecked(cur)
                    if _fastPath(sep == ._comma) {
                        let nextPos = cur &+ 1
                        if _fastPath(nextPos < end) {
                            let next = self.innerParser.state.reader.bytes._loadByteUnchecked(nextPos)
                            if _fastPath(next > ._space && next != ._closebracket) {
                                self.innerParser.state.reader.readOffset = nextPos
                                continue
                            }
                        }
                    } else if sep == ._closebracket {
                        break
                    }
                }
                if !(try self.innerParser._prepareForArrayNextElementSlowDecoding()) {
                    break
                }
            }
            hasNext = false
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        internal mutating func _drainRemaining() throws(CodingError.Decoding) {
            while hasNext {
                self.innerParser.state._incrementTopArrayIndex()
                try self.innerParser.state.skipValue()
                hasNext = try self.innerParser.prepareForArrayElementDecoding(first: false, consumingCloseBracket: false)
            }
        }
        
        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        internal mutating func _finish() throws(CodingError.Decoding) {
            if _slowPath(hasNext) {
                try _drainRemaining()
            }
            self.innerParser.finishArray()
        }
    }
    


    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeStruct<T: ~Copyable>(_ closure: (inout StructDecoder) throws(CodingError.Decoding) -> T) throws(CodingError.Decoding) -> T {
        let savedPathCount = state._pushDictionaryCodingPath()
        defer { state._popCodingPath(to: savedPathCount) }
        
        var decoder = try StructDecoder(
            parserState: self.state,
            midContainer: self.midContainer,
            peekedMatchOffset: self.peekedMatchOffset,
            peekedJumpOffset: self.peekedJumpOffset
        )
        let result = try closure(&decoder)
        if !midContainer {
            try decoder._finish()
        }
        self.state.copyRelevantState(from: decoder.innerParser.state)
        return result
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeDictionary<T: ~Copyable>(_ closure: (inout DictionaryDecoder) throws(CodingError.Decoding) -> T) throws(CodingError.Decoding) -> T {
        try self.decodeStruct(closure)
    }
    
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeArray<T: ~Copyable>(_ closure: (inout ArrayDecoder) throws(CodingError.Decoding) -> T) throws(CodingError.Decoding) -> T {
        let savedPathCount = state._pushArrayCodingPath()
        defer { state._popCodingPath(to: savedPathCount) }
        
        var decoder = try ArrayDecoder(parserState: self.state, midContainer: self.midContainer)
        let result = try closure(&decoder)
        // Elements the closure did not consume are drained and validated by `_finish()`
        // (covered by DecoderHardeningTests.unconsumedArrayElements).
        try decoder._finish()
        self.state.copyRelevantState(from: decoder.innerParser.state)
        return result
    }
    
    // MARK: - Enum Decoding

    /// Decodes an enum case from `{"caseName":{...}}` format using a two-phase callback pattern.
    ///
    /// Phase 1: Parses the outer `{`, reads the case name key, and calls `caseDecoder`.
    /// Phase 2: Parses the `:`, then calls `valueDecoder` with a struct decoder for the
    /// associated values (which may be empty `{}`).
    @_optimize(size)
    @_lifetime(self: copy self)
    public mutating func decodeEnumCase<T: ~Copyable>(
        _ caseDecoder: (inout FieldDecoder) throws(CodingError.Decoding) -> Void,
        associatedValues valueDecoder: (inout StructDecoder) throws(CodingError.Decoding) -> T
    ) throws(CodingError.Decoding) -> T {
        // Check depth limit before creating container
        guard state.depth < state.maximumDepth else {
            throw JSONError.tooManyNestedArraysOrDictionaries(location: state.reader.sourceLocation).at(self.codingPath)
        }

        let savedPathCount = state._pushDictionaryCodingPath()
        defer { state._popCodingPath(to: savedPathCount) }

        state.depth += 1
        defer { state.depth -= 1 }

        // Parse opening brace
        let openBrace = try state.consumeWhitespaceAndPeekDecoding()
        guard openBrace == ._openbrace else {
            try state._throwUnexpectedCharacter(context: "expecting enum object", ascii: openBrace)
        }
        state.reader.moveReaderIndex(forwardBy: 1)

        // Parse the case name (key)
        let openQuote = try state.consumeWhitespaceAndPeekDecoding()
        guard openQuote == ._quote else {
            try state._throwUnexpectedCharacter(context: "expecting enum case name", ascii: openQuote)
        }
        state.reader.moveReaderIndex(forwardBy: 1)

        let keyStart = state.reader.readOffset
        let caseName = try state.parsedStringContentAndTrailingQuoteDecoding()
        let rawKeyEnd = state.reader.readOffset &- 1

        // Update coding path with case name
        state._setTopDictionaryKey(start: keyStart, end: rawKeyEnd)

        // Phase 1: decode the case field
        var fieldDecoder = FieldDecoder(string: caseName)
        try caseDecoder(&fieldDecoder)

        // Parse colon
        let colon = try state.consumeWhitespaceAndPeekDecoding()
        guard colon == ._colon else {
            try state._throwUnexpectedCharacter(context: "after enum case name", ascii: colon)
        }
        state.reader.moveReaderIndex(forwardBy: 1)

        // Phase 2: decode associated values via struct decoder
        var innerDecoder = try StructDecoder(parserState: state, midContainer: false)
        let result = try valueDecoder(&innerDecoder)
        try innerDecoder._finish()

        state.copyRelevantState(from: innerDecoder.innerParser.state)

        // Parse closing brace of outer object
        let next = try state.consumeWhitespaceAndPeekDecoding()
        let foundCloseBrace: Bool
        switch next {
        case ._comma:
            state.reader.moveReaderIndex(forwardBy: 1)
            foundCloseBrace = try state.consumeWhitespaceAndPeekDecoding() == ._closebrace
        case ._closebrace:
            foundCloseBrace = true
        default:
            foundCloseBrace = false
        }

        guard foundCloseBrace else {
            try state._throwUnexpectedCharacter(context: "after enum object", ascii: next)
        }
        state.reader.moveReaderIndex(forwardBy: 1)

        return result
    }
    
    @inlinable
    @_lifetime(self: copy self)
    internal mutating func parseDictionaryBeginningDecoding() throws(CodingError.Decoding) {
        let byte = try state.consumeWhitespaceAndPeekDecoding()
        if _slowPath(byte != ._openbrace) {
            try state._throwUnexpectedCharacter(context: "at beginning of object", ascii: byte)
        }
        state.reader.moveReaderIndex(forwardBy: 1) // Consume open brace.
    }
    
    @inlinable
    @_lifetime(self: copy self)
    internal mutating func prepareForDictKeyDecoding(first: Bool) throws(CodingError.Decoding) -> Bool {
        let byte = try state.consumeWhitespaceAndPeekDecoding()
        switch (first, byte) {
        case (_, ._closebrace):
            state.reader.moveReaderIndex(forwardBy: 1) // Consume close brace.
            return false
        case (false, ._comma):
            state.reader.moveReaderIndex(forwardBy: 1) // Consume comma.
            let nextChar = try state.consumeWhitespaceAndPeekDecoding()
            if nextChar == ._closebrace {
                state.reader.moveReaderIndex(forwardBy: 1) // Consume close brace.
                return false
            }
            if _slowPath(nextChar != ._quote) {
                try state._throwUnexpectedCharacter(context: "at beginning of object key", ascii: nextChar)
            }
            fallthrough // to quote
        case (true, ._quote):
            state.reader.moveReaderIndex(forwardBy: 1) // Consume quote.
            return true
        default:
            try state._throwUnexpectedCharacter(context: "in object", ascii: byte)
        }
    }
    
    @inlinable
    @_lifetime(self: copy self)
    internal mutating func prepareForDictValueDecoding() throws(CodingError.Decoding) {
        let colonPos = state.reader.readOffset
        let end = state.reader.endOffset
        if _fastPath(colonPos < end && state.reader.bytes._loadByteUnchecked(colonPos) == ._colon) {
            let afterColon = colonPos &+ 1
            if _fastPath(afterColon < end && state.reader.bytes._loadByteUnchecked(afterColon) == ._space) {
                state.reader.readOffset = colonPos &+ 2
            } else {
                state.reader.readOffset = afterColon
            }
        } else {
            try state._consumeColonSlowDecoding()
        }
    }

    @inlinable
    @_lifetime(self: copy self)
    internal mutating func _decodeDictionary<Key: CodingStringKeyRepresentable, Value>(
        sizeHint: Int,
        decodeValue: (inout JSONParserDecoder) throws(CodingError.Decoding) -> Value
    ) throws(CodingError.Decoding) -> [Key: Value] {
        if _slowPath(state.depth >= state.maximumDepth) {
            try state._throwTooManyNestedContainersAtLocation()
        }
        state.depth += 1
        defer { state.depth -= 1 }

        let savedPathCount = state._pushDictionaryCodingPath()
        defer { state._popCodingPath(to: savedPathCount) }

        try parseDictionaryBeginningDecoding()
        
        guard try prepareForDictKeyDecoding(first: true) else {
            return [:]
        }
        
        var result = [Key: Value]()
        if sizeHint > 0 {
            result.reserveCapacity(sizeHint)
        } else {
            let remaining = state.reader.endOffset &- state.reader.readOffset
            result.reserveCapacity(remaining > 512 ? 16 : 4)
        }
        
        do throws(CodingError.Decoding) {
            while true {
                let keyStart = state.reader.readOffset
                let parsed = try state.parsedStringContentAndTrailingQuoteDecoding()
                let rawKeyEnd = state.reader.readOffset &- 1
                state._setTopDictionaryKey(start: keyStart, end: rawKeyEnd)
                let key: Key = switch parsed {
                case .span(let span):
                    try Key.codingStringKeyVisitor.visitUTF8Bytes(span)
                case .string(let string, _):
                    try Key.codingStringKeyVisitor.visitString(string)
                }
                try prepareForDictValueDecoding()
                let value = try decodeValue(&self)
                // Fork policy (vs. upstream d8815e97 last-wins `result[key] = value`):
                // keep the first occurrence after decoding/validating duplicate values, via single-probe `_modify`.
                _noopTouch(&result[key, default: value])

                // Fast path for compact `,"`, pretty `,\n  "`, or `}` between dictionary entries; fallback outlined.
                let sepPos = state.reader.readOffset
                let end = state.reader.endOffset
                if _fastPath(sepPos < end) {
                    let sep = state.reader.bytes._loadByteUnchecked(sepPos)
                    if _fastPath(sep == ._comma && sepPos &+ 1 < end) {
                        let b1 = state.reader.bytes._loadByteUnchecked(sepPos &+ 1)
                        if _fastPath(b1 == ._quote) {
                            state.reader.readOffset = sepPos &+ 2
                            continue
                        }
                        if b1 == ._newline {
                            var p = sepPos &+ 2
                            #if _endian(little)
                            let eightSpaces: UInt64 = 0x2020_2020_2020_2020
                            while (end &- p) >= 8 {
                                let w = state.reader.bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: p, as: UInt64.self) ^ eightSpaces
                                if w != 0 {
                                    p &+= w.trailingZeroBitCount &>> 3
                                    break
                                }
                                p &+= 8
                            }
                            #endif
                            while p < end && state.reader.bytes._loadByteUnchecked(p) == ._space {
                                p &+= 1
                            }
                            if _fastPath(p < end && state.reader.bytes._loadByteUnchecked(p) == ._quote) {
                                state.reader.readOffset = p &+ 1
                                continue
                            }
                        }
                    } else if sep == ._closebrace {
                        state.reader.readOffset = sepPos &+ 1
                        break
                    }
                }
                if !(try state._advanceDictKeyAfterValueDecoding()) {
                    break
                }
            }
        } catch {
            try state._rethrowWithCodingPath(error)
        }
        
        return result
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode<Key: CodingStringKeyRepresentable, Value: JSONDecodable>(_: [Key:Value].Type, sizeHint: Int = 0) throws(CodingError.Decoding) -> [Key:Value] {
        try _decodeDictionary(sizeHint: sizeHint) { decoder throws(CodingError.Decoding) in
            try decoder.decode(Value.self)
        }
    }
    
    @inlinable
    @inline(__always)
    @_lifetime(self: copy self)
    internal mutating func parseArrayBeginningDecoding() throws(CodingError.Decoding) {
        let byte = try state.consumeWhitespaceAndPeekDecoding()
        if _slowPath(byte != ._openbracket) {
            try state._throwUnexpectedCharacter(context: "at beginning of array", ascii: byte)
        }
        state.reader.moveReaderIndex(forwardBy: 1) // Consume open bracket.
    }
    
    @inlinable
    @inline(__always)
    @_lifetime(self: copy self)
    internal mutating func prepareForArrayElementDecoding(first: Bool, consumingCloseBracket: Bool = true) throws(CodingError.Decoding) -> Bool {
        let byte = try state.consumeWhitespaceAndPeekDecoding()
        switch (first, byte) {
        case (_, ._closebracket):
            if consumingCloseBracket {
                state.reader.moveReaderIndex(forwardBy: 1) // Consume close bracket
            }
            return false
        case (false, ._comma):
            state.reader.moveReaderIndex(forwardBy: 1) // Consume comma
            if try state.consumeWhitespaceAndPeekDecoding() == ._closebracket {
                if consumingCloseBracket {
                    state.reader.moveReaderIndex(forwardBy: 1) // Consume close bracket
                }
                return false
            }
            return true
        case (true, _):
            return true
        default:
            try state._throwUnexpectedCharacter(context: "in array", ascii: byte)
        }
    }
    
    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _prepareForArrayFirstElementSlowDecoding() throws(CodingError.Decoding) -> Bool {
        try prepareForArrayElementDecoding(first: true, consumingCloseBracket: false)
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _prepareForArrayNextElementSlowDecoding() throws(CodingError.Decoding) -> Bool {
        try prepareForArrayElementDecoding(first: false, consumingCloseBracket: false)
    }

    @inlinable
    @inline(__always)
    @_lifetime(self: copy self)
    internal mutating func finishArray() {
        assert(state.reader.peek() == ._closebracket)
        state.reader.moveReaderIndex(forwardBy: 1) // Consume close bracket
        state.depth -= 1
    }

    @usableFromInline
    @inline(never)
    @_lifetime(self: copy self)
    internal mutating func _enterNonPrimitiveArrayFast() throws(CodingError.Decoding) -> Bool {
        #if _endian(little)
        let fastStart = state.reader.readOffset
        if _fastPath((state.reader.endOffset &- fastStart) >= 2 && state.reader.bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: fastStart, as: UInt16.self) == 0x5D5B) {
            if _slowPath(state.depth >= state.maximumDepth) {
                try state._throwTooManyNestedContainersAtLocation()
            }
            state.reader.readOffset = fastStart &+ 2
            return false
        }
        #endif
        if _slowPath(state.depth >= state.maximumDepth) {
            try state._throwTooManyNestedContainersAtLocation()
        }
        let end = state.reader.endOffset
        let openPos = state.reader.readOffset
        state.depth &+= 1
        do throws(CodingError.Decoding) {
            if _fastPath(openPos &+ 1 < end && state.reader.bytes._loadByteUnchecked(openPos) == ._openbracket) {
                let next = state.reader.bytes._loadByteUnchecked(openPos &+ 1)
                if _fastPath(next > ._space && next != ._closebracket) {
                    state.reader.readOffset = openPos &+ 1
                } else {
                    state.reader.readOffset = openPos &+ 1
                    guard try prepareForArrayElementDecoding(first: true) else {
                        state.depth &-= 1
                        return false
                    }
                }
            } else {
                try parseArrayBeginningDecoding()
                guard try prepareForArrayElementDecoding(first: true) else {
                    state.depth &-= 1
                    return false
                }
            }
        } catch {
            state.depth &-= 1
            throw error
        }
        _ = state._pushArrayCodingPath()
        return true
    }

    @usableFromInline
    @inline(never)
    @_lifetime(self: copy self)
    internal mutating func _advanceNonPrimitiveArrayFast() throws(CodingError.Decoding) -> Bool {
        let cur = state.reader.readOffset
        let end = state.reader.endOffset
        if _fastPath(cur < end) {
            let sep = state.reader.bytes._loadByteUnchecked(cur)
            if _fastPath(sep == ._comma) {
                let nextPos = cur &+ 1
                if _fastPath(nextPos < end) {
                    let next = state.reader.bytes._loadByteUnchecked(nextPos)
                    if _fastPath(next > ._space && next != ._closebracket) {
                        state.reader.readOffset = nextPos
                        return true
                    }
                }
            } else if sep == ._closebracket {
                state.reader.readOffset = cur &+ 1
                return false
            }
        }
        return try state._advanceArrayAfterElementDecoding() != nil
    }

    @inlinable
    @_lifetime(self: copy self)
    internal mutating func _decodeArray<Element>(
        sizeHint: Int,
        decodeElement: (inout JSONParserDecoder) throws(CodingError.Decoding) -> Element
    ) throws(CodingError.Decoding) -> [Element] {
        let savedPathCount = state._codingPathCount
        guard try _enterNonPrimitiveArrayFast() else {
            return []
        }
        defer {
            state.depth &-= 1
            state._popCodingPath(to: savedPathCount)
        }
        var result = [Element]()
        result.reserveCapacity(sizeHint > 0 ? sizeHint : (MemoryLayout<Element>.stride <= 32 ? 8 : 4))
        do throws(CodingError.Decoding) {
            while true {
                state._incrementTopArrayIndex()
                result.append(try decodeElement(&self))
                if !(try _advanceNonPrimitiveArrayFast()) {
                    break
                }
            }
        } catch {
            try state._rethrowWithCodingPath(error)
        }
        return result
    }

    #if !hasFeature(Embedded)
    @inline(never)
    @_optimize(size)
    private static func _appendTrivialStaging<T>(
        _ src: UnsafePointer<T>,
        count: Int,
        into result: inout [T],
        sizeHint: Int
    ) {
        if result.isEmpty {
            result.reserveCapacity(max(sizeHint, 64))
        }
        result.append(contentsOf: UnsafeBufferPointer(start: src, count: count))
    }

    /// Tight stack-staged homogeneous numeric array decoder.
    /// Empty arrays return `[]` with 0 mallocs; `<= 31`-element arrays stage in an uninitialized
    /// stack buffer (zero memset overhead on 2-element coordinates) and allocate once at exact
    /// final length; larger arrays flush 32 elements per call (32x fewer uniqueness checks), keep
    /// `elemIdx` in a register, and forward the peeked `firstByte`.
    @inline(__always)
    @_lifetime(self: copy self)
    internal mutating func _decodeTrivialArray<T>(
        _ type: T.Type,
        sizeHint: Int,
        decodeOne: (inout ParserState, UInt8) throws(CodingError.Decoding) -> T
    ) throws(CodingError.Decoding) -> [T] {
        #if _endian(little)
        let fastStart = state.reader.readOffset
        if _fastPath((state.reader.endOffset &- fastStart) >= 2 && state.reader.bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: fastStart, as: UInt16.self) == 0x5D5B) {
            if _slowPath(state.depth >= state.maximumDepth) {
                try state._throwTooManyNestedContainersAtLocation()
            }
            state.reader.readOffset = fastStart &+ 2
            return []
        }
        #endif
        if _slowPath(state.depth >= state.maximumDepth) {
            try state._throwTooManyNestedContainersAtLocation()
        }
        state.depth += 1
        defer { state.depth -= 1 }

        let savedPathCount = state._pushArrayCodingPath()
        defer { state._popCodingPath(to: savedPathCount) }

        try parseArrayBeginningDecoding()
        var firstByte = try state.consumeWhitespaceAndPeekDecoding()
        if firstByte == ._closebracket {
            state.reader.moveReaderIndex(forwardBy: 1)
            return []
        }

        return try withUnsafeTemporaryAllocation(of: T.self, capacity: 32) { staging throws(CodingError.Decoding) -> [T] in
            let base = staging.baseAddress!
            var staged = 0
            var elemIdx = 0
            var result = [T]()

            do throws(CodingError.Decoding) {
                while true {
                    state._setTopArrayIndex(elemIdx)
                    let value = try decodeOne(&state, firstByte)
                    staging.initializeElement(at: staged, to: value)
                    staged &+= 1

                    if _slowPath(staged == 32) {
                        Self._appendTrivialStaging(base, count: 32, into: &result, sizeHint: sizeHint)
                        staged = 0
                    }

                    let cur = state.reader.readOffset
                    let end = state.reader.endOffset
                    if _fastPath(cur < end) {
                        let sep = state.reader.bytes._loadByteUnchecked(cur)
                        if _fastPath(sep == ._comma) {
                            let nextPos = cur &+ 1
                            if _fastPath(nextPos < end) {
                                let next = state.reader.bytes._loadByteUnchecked(nextPos)
                                if _fastPath(next > ._space && next != ._closebracket) {
                                    state.reader.readOffset = nextPos
                                    firstByte = next
                                    elemIdx &+= 1
                                    continue
                                }
                            }
                        } else if sep == ._closebracket {
                            state.reader.readOffset = cur &+ 1
                            break
                        }
                    }

                    guard let nextByte = try state._advanceArrayAfterElementDecoding() else {
                        break
                    }
                    firstByte = nextByte
                    elemIdx &+= 1
                }
            } catch {
                try state._rethrowWithCodingPath(error)
            }

            if !result.isEmpty {
                if staged > 0 {
                    Self._appendTrivialStaging(base, count: staged, into: &result, sizeHint: sizeHint)
                }
                return result
            }

            return Array<T>(unsafeUninitializedCapacity: staged) { dst, initializedCount in
                if let d = dst.baseAddress {
                    d.initialize(from: base, count: staged)
                }
                initializedCount = staged
            }
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _decodeDoubleArray(sizeHint: Int) throws(CodingError.Decoding) -> [Double] {
        try _decodeTrivialArray(Double.self, sizeHint: sizeHint) { state, firstByte throws(CodingError.Decoding) in
            try state._decodeDouble(firstByte: firstByte)
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _decodeFloatArray(sizeHint: Int) throws(CodingError.Decoding) -> [Float] {
        try _decodeTrivialArray(Float.self, sizeHint: sizeHint) { state, firstByte throws(CodingError.Decoding) in
            try state._decodeFloat(firstByte: firstByte)
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _decodeUInt8Array(sizeHint: Int) throws(CodingError.Decoding) -> [UInt8] {
        #if _endian(little)
        let fastStart = state.reader.readOffset
        if _fastPath((state.reader.endOffset &- fastStart) >= 2 && state.reader.bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: fastStart, as: UInt16.self) == 0x5D5B) {
            if _slowPath(state.depth >= state.maximumDepth) {
                try state._throwTooManyNestedContainersAtLocation()
            }
            state.reader.readOffset = fastStart &+ 2
            return []
        }
        #endif
        if _slowPath(state.depth >= state.maximumDepth) {
            try state._throwTooManyNestedContainersAtLocation()
        }
        state.depth += 1
        defer { state.depth -= 1 }

        let savedPathCount = state._pushArrayCodingPath()
        defer { state._popCodingPath(to: savedPathCount) }

        try parseArrayBeginningDecoding()
        var firstByte = try state.consumeWhitespaceAndPeekDecoding()
        if firstByte == ._closebracket {
            state.reader.moveReaderIndex(forwardBy: 1)
            return []
        }

        let end = state.reader.endOffset
        return try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 64) { staging throws(CodingError.Decoding) -> [UInt8] in
            let base = staging.baseAddress!
            var staged = 0
            var elemIdx = 0
            var result = [UInt8]()
            var pos = state.reader.readOffset

            do throws(CodingError.Decoding) {
                while true {
                    // Register-resident 1–3 digit compact `,`-separated UInt8 fast path:
                    // zero memory traffic to `state.reader.readOffset` or `nodePtr` per byte.
                    let d0 = firstByte &- 48
                    if _fastPath(d0 < 10 && pos &+ 2 < end) {
                        let b1 = state.reader.bytes._loadByteUnchecked(pos &+ 1)
                        if _fastPath(b1 == ._comma) {
                            let next = state.reader.bytes._loadByteUnchecked(pos &+ 2)
                            if _fastPath(next > ._space && next != ._closebracket) {
                                staging.initializeElement(at: staged, to: d0)
                                staged &+= 1
                                if _slowPath(staged == 64) {
                                    Self._appendTrivialStaging(base, count: 64, into: &result, sizeHint: sizeHint)
                                    staged = 0
                                }
                                pos &+= 2
                                firstByte = next
                                elemIdx &+= 1
                                continue
                            }
                        } else if d0 > 0 {
                            let d1 = b1 &- 48
                            if d1 < 10 && pos &+ 3 < end {
                                let b2 = state.reader.bytes._loadByteUnchecked(pos &+ 2)
                                if b2 == ._comma {
                                    let next = state.reader.bytes._loadByteUnchecked(pos &+ 3)
                                    if _fastPath(next > ._space && next != ._closebracket) {
                                        staging.initializeElement(at: staged, to: UInt8(truncatingIfNeeded: Int(d0) &* 10 &+ Int(d1)))
                                        staged &+= 1
                                        if _slowPath(staged == 64) {
                                            Self._appendTrivialStaging(base, count: 64, into: &result, sizeHint: sizeHint)
                                            staged = 0
                                        }
                                        pos &+= 3
                                        firstByte = next
                                        elemIdx &+= 1
                                        continue
                                    }
                                } else {
                                    let d2 = b2 &- 48
                                    if d2 < 10 && pos &+ 4 < end && state.reader.bytes._loadByteUnchecked(pos &+ 3) == ._comma {
                                        let acc = (Int(d0) &* 10 &+ Int(d1)) &* 10 &+ Int(d2)
                                        if acc <= 255 {
                                            let next = state.reader.bytes._loadByteUnchecked(pos &+ 4)
                                            if _fastPath(next > ._space && next != ._closebracket) {
                                                staging.initializeElement(at: staged, to: UInt8(truncatingIfNeeded: acc))
                                                staged &+= 1
                                                if _slowPath(staged == 64) {
                                                    Self._appendTrivialStaging(base, count: 64, into: &result, sizeHint: sizeHint)
                                                    staged = 0
                                                }
                                                pos &+= 4
                                                firstByte = next
                                                elemIdx &+= 1
                                                continue
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    state.reader.readOffset = pos
                    state._setTopArrayIndex(elemIdx)
                    let value = try state.decodeUInt8(firstByte: firstByte)
                    staging.initializeElement(at: staged, to: value)
                    staged &+= 1

                    if _slowPath(staged == 64) {
                        Self._appendTrivialStaging(base, count: 64, into: &result, sizeHint: sizeHint)
                        staged = 0
                    }

                    let cur = state.reader.readOffset
                    if _fastPath(cur < end) {
                        let sep = state.reader.bytes._loadByteUnchecked(cur)
                        if _fastPath(sep == ._comma) {
                            let nextPos = cur &+ 1
                            if _fastPath(nextPos < end) {
                                let next = state.reader.bytes._loadByteUnchecked(nextPos)
                                if _fastPath(next > ._space && next != ._closebracket) {
                                    pos = nextPos
                                    firstByte = next
                                    elemIdx &+= 1
                                    continue
                                }
                            }
                        } else if sep == ._closebracket {
                            state.reader.readOffset = cur &+ 1
                            break
                        }
                    }

                    guard let nextByte = try state._advanceArrayAfterElementDecoding() else {
                        break
                    }
                    pos = state.reader.readOffset
                    firstByte = nextByte
                    elemIdx &+= 1
                }
            } catch {
                try state._rethrowWithCodingPath(error)
            }

            if !result.isEmpty {
                if staged > 0 {
                    Self._appendTrivialStaging(base, count: staged, into: &result, sizeHint: sizeHint)
                }
                return result
            }

            return Array<UInt8>(unsafeUninitializedCapacity: staged) { dst, initializedCount in
                if let d = dst.baseAddress {
                    d.initialize(from: base, count: staged)
                }
                initializedCount = staged
            }
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _decodeInt64Array(sizeHint: Int) throws(CodingError.Decoding) -> [Int64] {
        try _decodeTrivialArray(Int64.self, sizeHint: sizeHint) { state, firstByte throws(CodingError.Decoding) in
            try state._decodeInt64(firstByte: firstByte)
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _decodeUInt64Array(sizeHint: Int) throws(CodingError.Decoding) -> [UInt64] {
        try _decodeTrivialArray(UInt64.self, sizeHint: sizeHint) { state, firstByte throws(CodingError.Decoding) in
            try state._decodeUInt64(firstByte: firstByte)
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _decodeIntArray(sizeHint: Int) throws(CodingError.Decoding) -> [Int] {
        try _decodeTrivialArray(Int.self, sizeHint: sizeHint) { state, firstByte throws(CodingError.Decoding) in
            #if _pointerBitWidth(_64)
            return Int(truncatingIfNeeded: try state._decodeInt64(firstByte: firstByte))
            #else
            return try state._decodeSignedNarrow(Int.self, firstByte: firstByte)
            #endif
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _decodeInt32Array(sizeHint: Int) throws(CodingError.Decoding) -> [Int32] {
        try _decodeTrivialArray(Int32.self, sizeHint: sizeHint) { state, firstByte throws(CodingError.Decoding) in
            let start = state.reader.readOffset
            let v = try state._decodeInt64(firstByte: firstByte)
            if _fastPath(v >= Int64(Int32.min) && v <= Int64(Int32.max)) {
                return Int32(truncatingIfNeeded: v)
            }
            try state._throwNumberNotRepresentable(from: start, to: state.reader.readOffset)
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _decodeUInt32Array(sizeHint: Int) throws(CodingError.Decoding) -> [UInt32] {
        try _decodeTrivialArray(UInt32.self, sizeHint: sizeHint) { state, firstByte throws(CodingError.Decoding) in
            let start = state.reader.readOffset
            let v = try state._decodeUInt64(firstByte: firstByte)
            if _fastPath(v <= UInt64(UInt32.max)) {
                return UInt32(truncatingIfNeeded: v)
            }
            try state._throwNumberNotRepresentable(from: start, to: state.reader.readOffset)
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _decodeUIntArray(sizeHint: Int) throws(CodingError.Decoding) -> [UInt] {
        try _decodeTrivialArray(UInt.self, sizeHint: sizeHint) { state, firstByte throws(CodingError.Decoding) in
            #if _pointerBitWidth(_64)
            return UInt(truncatingIfNeeded: try state._decodeUInt64(firstByte: firstByte))
            #else
            return try state._decodeUnsignedNarrow(UInt.self, firstByte: firstByte)
            #endif
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _decodeInt16Array(sizeHint: Int) throws(CodingError.Decoding) -> [Int16] {
        try _decodeTrivialArray(Int16.self, sizeHint: sizeHint) { state, firstByte throws(CodingError.Decoding) in
            let start = state.reader.readOffset
            let v = try state._decodeInt64(firstByte: firstByte)
            if _fastPath(v >= Int64(Int16.min) && v <= Int64(Int16.max)) {
                return Int16(truncatingIfNeeded: v)
            }
            try state._throwNumberNotRepresentable(from: start, to: state.reader.readOffset)
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _decodeUInt16Array(sizeHint: Int) throws(CodingError.Decoding) -> [UInt16] {
        try _decodeTrivialArray(UInt16.self, sizeHint: sizeHint) { state, firstByte throws(CodingError.Decoding) in
            let start = state.reader.readOffset
            let v = try state._decodeUInt64(firstByte: firstByte)
            if _fastPath(v <= UInt64(UInt16.max)) {
                return UInt16(truncatingIfNeeded: v)
            }
            try state._throwNumberNotRepresentable(from: start, to: state.reader.readOffset)
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _decodeInt8Array(sizeHint: Int) throws(CodingError.Decoding) -> [Int8] {
        try _decodeTrivialArray(Int8.self, sizeHint: sizeHint) { state, firstByte throws(CodingError.Decoding) in
            let start = state.reader.readOffset
            let v = try state._decodeInt64(firstByte: firstByte)
            if _fastPath(v >= Int64(Int8.min) && v <= Int64(Int8.max)) {
                return Int8(truncatingIfNeeded: v)
            }
            try state._throwNumberNotRepresentable(from: start, to: state.reader.readOffset)
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _decodeBoolArray(sizeHint: Int) throws(CodingError.Decoding) -> [Bool] {
        try _decodeTrivialArray(Bool.self, sizeHint: sizeHint) { state, firstByte throws(CodingError.Decoding) in
            if _fastPath(firstByte == UInt8(ascii: "t") || firstByte == UInt8(ascii: "f")) {
                return try state.readBoolDecoding(firstByte: firstByte)
            }
            try state._throwDecodingError(expectedTypeDescription: "boolean")
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _decodeStringArray(sizeHint: Int) throws(CodingError.Decoding) -> [String] {
        #if _endian(little)
        let fastStart = state.reader.readOffset
        if _fastPath((state.reader.endOffset &- fastStart) >= 2 && state.reader.bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: fastStart, as: UInt16.self) == 0x5D5B) {
            if _slowPath(state.depth >= state.maximumDepth) {
                try state._throwTooManyNestedContainersAtLocation()
            }
            state.reader.readOffset = fastStart &+ 2
            return []
        }
        #endif
        if _slowPath(state.depth >= state.maximumDepth) {
            try state._throwTooManyNestedContainersAtLocation()
        }
        state.depth += 1
        defer { state.depth -= 1 }

        let savedPathCount = state._pushArrayCodingPath()
        defer { state._popCodingPath(to: savedPathCount) }

        try parseArrayBeginningDecoding()
        var firstByte = try state.consumeWhitespaceAndPeekDecoding()
        if firstByte == ._closebracket {
            state.reader.moveReaderIndex(forwardBy: 1)
            return []
        }

        var result = [String]()
        result.reserveCapacity(sizeHint > 0 ? sizeHint : 8)
        var elemIdx = 0

        do throws(CodingError.Decoding) {
            while true {
                state._setTopArrayIndex(elemIdx)
                if _fastPath(firstByte == ._quote) {
                    state.reader.moveReaderIndex(forwardBy: 1)
                    result.append(try state.decodeStringValueDecoding())
                } else {
                    try state._throwDecodingError(expectedTypeDescription: "string")
                }

                let cur = state.reader.readOffset
                let end = state.reader.endOffset
                if _fastPath(cur < end) {
                    let sep = state.reader.bytes._loadByteUnchecked(cur)
                    if _fastPath(sep == ._comma) {
                        let nextPos = cur &+ 1
                        if _fastPath(nextPos < end) {
                            let next = state.reader.bytes._loadByteUnchecked(nextPos)
                            if _fastPath(next == ._quote) {
                                state.reader.readOffset = nextPos
                                firstByte = ._quote
                                elemIdx &+= 1
                                continue
                            }
                        }
                    } else if sep == ._closebracket {
                        state.reader.readOffset = cur &+ 1
                        break
                    }
                }

                guard let nextByte = try state._advanceArrayAfterElementDecoding() else {
                    break
                }
                firstByte = nextByte
                elemIdx &+= 1
            }
        } catch {
            try state._rethrowWithCodingPath(error)
        }

        return result
    }
    #endif

    // MARK: - Direct InlineArray Decoders (zero ArrayDecoder / closure overhead)

    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _decodeEmptyInlineArray() throws(CodingError.Decoding) {
        if _slowPath(state.depth >= state.maximumDepth) {
            try state._throwTooManyNestedContainersAtLocation()
        }
        state.depth += 1
        defer { state.depth -= 1 }

        let savedPathCount = state._pushArrayCodingPath()
        defer { state._popCodingPath(to: savedPathCount) }

        try parseArrayBeginningDecoding()
        let firstByte = try state.consumeWhitespaceAndPeekDecoding()
        if _fastPath(firstByte == ._closebracket) {
            state.reader.moveReaderIndex(forwardBy: 1)
            return
        }
        state._setTopArrayIndex(0)
        do throws(CodingError.Decoding) {
            try _throwInlineArrayTooManyElements(expected: 0)
        } catch {
            try state._rethrowWithCodingPath(error)
        }
    }

    #if !hasFeature(Embedded)
    /// Straight-line register-returning decoder for 2-element `[Double, Double]` InlineArrays
    /// (e.g. GeoJSON coordinates) — zero ArrayDecoder, zero OutputSpan loop, zero closures.
    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _decodeDoublePair() throws(CodingError.Decoding) -> (Double, Double) {
        if _slowPath(state.depth >= state.maximumDepth) {
            try state._throwTooManyNestedContainersAtLocation()
        }
        state.depth += 1
        defer { state.depth -= 1 }

        let savedPathCount = state._pushArrayCodingPath()
        defer { state._popCodingPath(to: savedPathCount) }

        let end = state.reader.endOffset
        let openPos = state.reader.readOffset
        if _fastPath(openPos < end && state.reader.bytes._loadByteUnchecked(openPos) == ._openbracket) {
            state.reader.readOffset = openPos &+ 1
        } else {
            try parseArrayBeginningDecoding()
        }

        let p0 = state.reader.readOffset
        let firstByte: UInt8
        if _fastPath(p0 < end) {
            let b0 = state.reader.bytes._loadByteUnchecked(p0)
            if _fastPath(b0 > ._space) {
                firstByte = b0
            } else {
                firstByte = try state.consumeWhitespaceAndPeekDecoding()
            }
        } else {
            try state._throwEOF()
        }
        if _slowPath(firstByte == ._closebracket) {
            state.reader.moveReaderIndex(forwardBy: 1)
            do throws(CodingError.Decoding) {
                try _throwInlineArrayTooFewElements(expected: 2, actual: 0)
            } catch {
                try state._rethrowWithCodingPath(error)
            }
        }

        do throws(CodingError.Decoding) {
            state._setTopArrayIndex(0)
            let d0 = try state._decodeDouble(firstByte: firstByte)

            let c1 = state.reader.readOffset
            let secondByte: UInt8
            if _fastPath(c1 &+ 1 < end && state.reader.bytes._loadByteUnchecked(c1) == ._comma) {
                let b1 = state.reader.bytes._loadByteUnchecked(c1 &+ 1)
                if _fastPath(b1 > ._space && b1 != ._closebracket) {
                    state.reader.readOffset = c1 &+ 1
                    secondByte = b1
                } else {
                    guard let next = try state._advanceArrayAfterElementDecoding() else {
                        state._setTopArrayIndex(-1)
                        try _throwInlineArrayTooFewElements(expected: 2, actual: 1)
                    }
                    secondByte = next
                }
            } else {
                guard let next = try state._advanceArrayAfterElementDecoding() else {
                    state._setTopArrayIndex(-1)
                    try _throwInlineArrayTooFewElements(expected: 2, actual: 1)
                }
                secondByte = next
            }

            state._setTopArrayIndex(1)
            let d1 = try state._decodeDouble(firstByte: secondByte)

            let c2 = state.reader.readOffset
            if _fastPath(c2 < end && state.reader.bytes._loadByteUnchecked(c2) == ._closebracket) {
                state.reader.readOffset = c2 &+ 1
                return (d0, d1)
            }
            if try state._advanceArrayAfterElementDecoding() != nil {
                state._setTopArrayIndex(2)
                try _throwInlineArrayTooManyElements(expected: 2)
            }
            return (d0, d1)
        } catch {
            try state._rethrowWithCodingPath(error)
        }
    }

    @inline(__always)
    @_lifetime(self: copy self)
    private mutating func _decodeFixedTrivialElements<T>(
        into dst: UnsafeMutablePointer<T>,
        count: Int,
        decodeOne: (inout ParserState, UInt8) throws(CodingError.Decoding) -> T
    ) throws(CodingError.Decoding) {
        if _slowPath(state.depth >= state.maximumDepth) {
            try state._throwTooManyNestedContainersAtLocation()
        }
        state.depth += 1
        defer { state.depth -= 1 }

        let savedPathCount = state._pushArrayCodingPath()
        defer { state._popCodingPath(to: savedPathCount) }

        try parseArrayBeginningDecoding()
        var firstByte = try state.consumeWhitespaceAndPeekDecoding()
        if _slowPath(firstByte == ._closebracket) {
            state.reader.moveReaderIndex(forwardBy: 1)
            do throws(CodingError.Decoding) {
                try _throwInlineArrayTooFewElements(expected: count, actual: 0)
            } catch {
                try state._rethrowWithCodingPath(error)
            }
        }

        let end = state.reader.endOffset
        let lastIdx = count &- 1
        do throws(CodingError.Decoding) {
            var idx = 0
            while true {
                state._setTopArrayIndex(idx)
                let val = try decodeOne(&state, firstByte)
                dst.advanced(by: idx).initialize(to: val)

                let cur = state.reader.readOffset
                if _fastPath(idx < lastIdx) {
                    if _fastPath(cur &+ 1 < end && state.reader.bytes._loadByteUnchecked(cur) == ._comma) {
                        let next = state.reader.bytes._loadByteUnchecked(cur &+ 1)
                        if _fastPath(next > ._space && next != ._closebracket) {
                            state.reader.readOffset = cur &+ 1
                            firstByte = next
                            idx &+= 1
                            continue
                        }
                    }
                    guard let nextByte = try state._advanceArrayAfterElementDecoding() else {
                        state._setTopArrayIndex(-1)
                        try _throwInlineArrayTooFewElements(expected: count, actual: idx &+ 1)
                    }
                    firstByte = nextByte
                    idx &+= 1
                } else {
                    if _fastPath(cur < end && state.reader.bytes._loadByteUnchecked(cur) == ._closebracket) {
                        state.reader.readOffset = cur &+ 1
                        return
                    }
                    if try state._advanceArrayAfterElementDecoding() != nil {
                        state._setTopArrayIndex(count)
                        try _throwInlineArrayTooManyElements(expected: count)
                    }
                    return
                }
            }
        } catch {
            try state._rethrowWithCodingPath(error)
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _decodeFixedDoubleElements(into dst: UnsafeMutablePointer<Double>, count: Int) throws(CodingError.Decoding) {
        try _decodeFixedTrivialElements(into: dst, count: count) { state, firstByte throws(CodingError.Decoding) in
            try state._decodeDouble(firstByte: firstByte)
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _decodeFixedFloatElements(into dst: UnsafeMutablePointer<Float>, count: Int) throws(CodingError.Decoding) {
        try _decodeFixedTrivialElements(into: dst, count: count) { state, firstByte throws(CodingError.Decoding) in
            try state._decodeFloat(firstByte: firstByte)
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _decodeFixedUInt8Elements(into dst: UnsafeMutablePointer<UInt8>, count: Int) throws(CodingError.Decoding) {
        if _slowPath(state.depth >= state.maximumDepth) {
            try state._throwTooManyNestedContainersAtLocation()
        }
        state.depth += 1
        defer { state.depth -= 1 }

        let savedPathCount = state._pushArrayCodingPath()
        defer { state._popCodingPath(to: savedPathCount) }

        try parseArrayBeginningDecoding()
        var firstByte = try state.consumeWhitespaceAndPeekDecoding()
        if _slowPath(firstByte == ._closebracket) {
            state.reader.moveReaderIndex(forwardBy: 1)
            do throws(CodingError.Decoding) {
                try _throwInlineArrayTooFewElements(expected: count, actual: 0)
            } catch {
                try state._rethrowWithCodingPath(error)
            }
        }

        let end = state.reader.endOffset
        let lastIdx = count &- 1
        do throws(CodingError.Decoding) {
            var idx = 0
            var pos = state.reader.readOffset
            while true {
                // Register-resident 1–3 digit compact `,`-separated UInt8 fast loop:
                // eliminates store-to-load stalls on `state.reader.readOffset` and `nodePtr`.
                if _fastPath(idx < lastIdx) {
                    let d0 = firstByte &- 48
                    if _fastPath(d0 < 10 && pos &+ 2 < end) {
                        let b1 = state.reader.bytes._loadByteUnchecked(pos &+ 1)
                        if _fastPath(b1 == ._comma) {
                            let next = state.reader.bytes._loadByteUnchecked(pos &+ 2)
                            if _fastPath(next > ._space && next != ._closebracket) {
                                dst.advanced(by: idx).initialize(to: d0)
                                pos &+= 2
                                firstByte = next
                                idx &+= 1
                                continue
                            }
                        } else if d0 > 0 {
                            let d1 = b1 &- 48
                            if d1 < 10 && pos &+ 3 < end {
                                let b2 = state.reader.bytes._loadByteUnchecked(pos &+ 2)
                                if b2 == ._comma {
                                    let next = state.reader.bytes._loadByteUnchecked(pos &+ 3)
                                    if _fastPath(next > ._space && next != ._closebracket) {
                                        dst.advanced(by: idx).initialize(to: UInt8(truncatingIfNeeded: Int(d0) &* 10 &+ Int(d1)))
                                        pos &+= 3
                                        firstByte = next
                                        idx &+= 1
                                        continue
                                    }
                                } else {
                                    let d2 = b2 &- 48
                                    if d2 < 10 && pos &+ 4 < end && state.reader.bytes._loadByteUnchecked(pos &+ 3) == ._comma {
                                        let acc = (Int(d0) &* 10 &+ Int(d1)) &* 10 &+ Int(d2)
                                        if acc <= 255 {
                                            let next = state.reader.bytes._loadByteUnchecked(pos &+ 4)
                                            if _fastPath(next > ._space && next != ._closebracket) {
                                                dst.advanced(by: idx).initialize(to: UInt8(truncatingIfNeeded: acc))
                                                pos &+= 4
                                                firstByte = next
                                                idx &+= 1
                                                continue
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                state.reader.readOffset = pos
                state._setTopArrayIndex(idx)
                let val = try state.decodeUInt8(firstByte: firstByte)
                dst.advanced(by: idx).initialize(to: val)

                let cur = state.reader.readOffset
                if _fastPath(idx < lastIdx) {
                    if _fastPath(cur &+ 1 < end && state.reader.bytes._loadByteUnchecked(cur) == ._comma) {
                        let next = state.reader.bytes._loadByteUnchecked(cur &+ 1)
                        if _fastPath(next > ._space && next != ._closebracket) {
                            pos = cur &+ 1
                            firstByte = next
                            idx &+= 1
                            continue
                        }
                    }
                    guard let nextByte = try state._advanceArrayAfterElementDecoding() else {
                        state._setTopArrayIndex(-1)
                        try _throwInlineArrayTooFewElements(expected: count, actual: idx &+ 1)
                    }
                    pos = state.reader.readOffset
                    firstByte = nextByte
                    idx &+= 1
                } else {
                    if _fastPath(cur < end && state.reader.bytes._loadByteUnchecked(cur) == ._closebracket) {
                        state.reader.readOffset = cur &+ 1
                        return
                    }
                    if try state._advanceArrayAfterElementDecoding() != nil {
                        state._setTopArrayIndex(count)
                        try _throwInlineArrayTooManyElements(expected: count)
                    }
                    return
                }
            }
        } catch {
            try state._rethrowWithCodingPath(error)
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _decodeFixedInt64Elements(into dst: UnsafeMutablePointer<Int64>, count: Int) throws(CodingError.Decoding) {
        try _decodeFixedTrivialElements(into: dst, count: count) { state, firstByte throws(CodingError.Decoding) in
            try state._decodeInt64(firstByte: firstByte)
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _decodeFixedIntElements(into dst: UnsafeMutablePointer<Int>, count: Int) throws(CodingError.Decoding) {
        try _decodeFixedTrivialElements(into: dst, count: count) { state, firstByte throws(CodingError.Decoding) in
            #if _pointerBitWidth(_64)
            return Int(truncatingIfNeeded: try state._decodeInt64(firstByte: firstByte))
            #else
            return try state._decodeSignedNarrow(Int.self, firstByte: firstByte)
            #endif
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _decodeFixedInt32Elements(into dst: UnsafeMutablePointer<Int32>, count: Int) throws(CodingError.Decoding) {
        try _decodeFixedTrivialElements(into: dst, count: count) { state, firstByte throws(CodingError.Decoding) in
            let start = state.reader.readOffset
            let v = try state._decodeInt64(firstByte: firstByte)
            if _fastPath(v >= Int64(Int32.min) && v <= Int64(Int32.max)) {
                return Int32(truncatingIfNeeded: v)
            }
            try state._throwNumberNotRepresentable(from: start, to: state.reader.readOffset)
        }
    }
    #endif

    @inlinable
    @_lifetime(self: copy self)
    internal mutating func _decodeInlineArrayDirect<let count: Int, Element: ~Copyable>(
        _: InlineArray<count, Element>.Type,
        decodeElement: (inout JSONParserDecoder) throws(CodingError.Decoding) -> Element
    ) throws(CodingError.Decoding) -> InlineArray<count, Element> {
        if count == 0 {
            try _decodeEmptyInlineArray()
            return InlineArray<count, Element>({ _ in preconditionFailure() })
        }

        #if !hasFeature(Embedded)
        if Element.self == Double.self {
            if count == 2 {
                let (d0, d1) = try _decodeDoublePair()
                return InlineArray<count, Element>(initializingWith: { outSpan in
                    outSpan.withUnsafeMutableBufferPointer { buf, initializedCount in
                        let dst = UnsafeMutableRawPointer(buf.baseAddress!).assumingMemoryBound(to: Double.self)
                        dst.initialize(to: d0)
                        dst.advanced(by: 1).initialize(to: d1)
                        initializedCount = 2
                    }
                })
            }
            return try InlineArray<count, Element>(initializingWith: { outSpan throws(CodingError.Decoding) in
                try outSpan.withUnsafeMutableBufferPointer { buf, initializedCount throws(CodingError.Decoding) in
                    let dst = UnsafeMutableRawPointer(buf.baseAddress!).assumingMemoryBound(to: Double.self)
                    try self._decodeFixedDoubleElements(into: dst, count: count)
                    initializedCount = count
                }
            })
        }
        if Element.self == Float.self {
            return try InlineArray<count, Element>(initializingWith: { outSpan throws(CodingError.Decoding) in
                try outSpan.withUnsafeMutableBufferPointer { buf, initializedCount throws(CodingError.Decoding) in
                    let dst = UnsafeMutableRawPointer(buf.baseAddress!).assumingMemoryBound(to: Float.self)
                    try self._decodeFixedFloatElements(into: dst, count: count)
                    initializedCount = count
                }
            })
        }
        if Element.self == UInt8.self {
            return try InlineArray<count, Element>(initializingWith: { outSpan throws(CodingError.Decoding) in
                try outSpan.withUnsafeMutableBufferPointer { buf, initializedCount throws(CodingError.Decoding) in
                    let dst = UnsafeMutableRawPointer(buf.baseAddress!).assumingMemoryBound(to: UInt8.self)
                    try self._decodeFixedUInt8Elements(into: dst, count: count)
                    initializedCount = count
                }
            })
        }
        if Element.self == Int64.self {
            return try InlineArray<count, Element>(initializingWith: { outSpan throws(CodingError.Decoding) in
                try outSpan.withUnsafeMutableBufferPointer { buf, initializedCount throws(CodingError.Decoding) in
                    let dst = UnsafeMutableRawPointer(buf.baseAddress!).assumingMemoryBound(to: Int64.self)
                    try self._decodeFixedInt64Elements(into: dst, count: count)
                    initializedCount = count
                }
            })
        }
        if Element.self == Int.self {
            return try InlineArray<count, Element>(initializingWith: { outSpan throws(CodingError.Decoding) in
                try outSpan.withUnsafeMutableBufferPointer { buf, initializedCount throws(CodingError.Decoding) in
                    let dst = UnsafeMutableRawPointer(buf.baseAddress!).assumingMemoryBound(to: Int.self)
                    try self._decodeFixedIntElements(into: dst, count: count)
                    initializedCount = count
                }
            })
        }
        if Element.self == Int32.self {
            return try InlineArray<count, Element>(initializingWith: { outSpan throws(CodingError.Decoding) in
                try outSpan.withUnsafeMutableBufferPointer { buf, initializedCount throws(CodingError.Decoding) in
                    let dst = UnsafeMutableRawPointer(buf.baseAddress!).assumingMemoryBound(to: Int32.self)
                    try self._decodeFixedInt32Elements(into: dst, count: count)
                    initializedCount = count
                }
            })
        }
        #endif

        if _slowPath(state.depth >= state.maximumDepth) {
            try state._throwTooManyNestedContainersAtLocation()
        }
        state.depth += 1
        defer { state.depth -= 1 }

        let savedPathCount = state._pushArrayCodingPath()
        defer { state._popCodingPath(to: savedPathCount) }

        try parseArrayBeginningDecoding()
        let firstByte = try state.consumeWhitespaceAndPeekDecoding()
        if _slowPath(firstByte == ._closebracket) {
            state.reader.moveReaderIndex(forwardBy: 1)
            do throws(CodingError.Decoding) {
                try _throwInlineArrayTooFewElements(expected: count, actual: 0)
            } catch {
                try state._rethrowWithCodingPath(error)
            }
        }

        let end = state.reader.endOffset
        let lastIdx = count &- 1
        return try InlineArray<count, Element>(initializingWith: { outSpan throws(CodingError.Decoding) in
            do throws(CodingError.Decoding) {
                var idx = 0
                while true {
                    state._setTopArrayIndex(idx)
                    outSpan.append(try decodeElement(&self))

                    let cur = state.reader.readOffset
                    if _fastPath(idx < lastIdx) {
                        if _fastPath(cur &+ 1 < end && state.reader.bytes._loadByteUnchecked(cur) == ._comma) {
                            let next = state.reader.bytes._loadByteUnchecked(cur &+ 1)
                            if _fastPath(next > ._space && next != ._closebracket) {
                                state.reader.readOffset = cur &+ 1
                                idx &+= 1
                                continue
                            }
                        }
                        guard try state._advanceArrayAfterElementDecoding() != nil else {
                            state._setTopArrayIndex(-1)
                            try _throwInlineArrayTooFewElements(expected: count, actual: idx &+ 1)
                        }
                        idx &+= 1
                    } else {
                        if _fastPath(cur < end && state.reader.bytes._loadByteUnchecked(cur) == ._closebracket) {
                            state.reader.readOffset = cur &+ 1
                            return
                        }
                        if try state._advanceArrayAfterElementDecoding() != nil {
                            state._setTopArrayIndex(count)
                            try _throwInlineArrayTooManyElements(expected: count)
                        }
                        return
                    }
                }
            } catch {
                try state._rethrowWithCodingPath(error)
            }
        })
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeJSONInlineArray<let count: Int, Element: JSONDecodable & ~Copyable>(_: InlineArray<count, Element>.Type) throws(CodingError.Decoding) -> InlineArray<count, Element> {
        try _decodeInlineArrayDirect(InlineArray<count, Element>.self) { decoder throws(CodingError.Decoding) in
            try decoder.decode(Element.self)
        }
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode<Element: JSONDecodable>(_: [Element].Type, sizeHint: Int = 0) throws(CodingError.Decoding) -> [Element] {
        #if !hasFeature(Embedded)
        if Element.self == Double.self {
            return unsafeBitCast(try _decodeDoubleArray(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == Float.self {
            return unsafeBitCast(try _decodeFloatArray(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == UInt8.self {
            return unsafeBitCast(try _decodeUInt8Array(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == Int64.self {
            return unsafeBitCast(try _decodeInt64Array(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == UInt64.self {
            return unsafeBitCast(try _decodeUInt64Array(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == Int.self {
            return unsafeBitCast(try _decodeIntArray(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == Int32.self {
            return unsafeBitCast(try _decodeInt32Array(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == UInt32.self {
            return unsafeBitCast(try _decodeUInt32Array(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == UInt.self {
            return unsafeBitCast(try _decodeUIntArray(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == Int16.self {
            return unsafeBitCast(try _decodeInt16Array(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == UInt16.self {
            return unsafeBitCast(try _decodeUInt16Array(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == Int8.self {
            return unsafeBitCast(try _decodeInt8Array(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == Bool.self {
            return unsafeBitCast(try _decodeBoolArray(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == String.self {
            return unsafeBitCast(try _decodeStringArray(sizeHint: sizeHint), to: [Element].self)
        }
        #endif
        return try _decodeArray(sizeHint: sizeHint) { decoder throws(CodingError.Decoding) in
            try decoder.decode(Element.self)
        }
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode<Element: JSONDecodableWithContext>(_: [Element].Type, context: inout Element.JSONDecodingContext, sizeHint: Int = 0) throws(CodingError.Decoding) -> [Element] {
        try _decodeArray(sizeHint: sizeHint) { decoder throws(CodingError.Decoding) in
            try Element.decode(from: &decoder, context: &context)
        }
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func _finishDecode() throws(CodingError.Decoding) {
        if let nonWhitespace = try state.consumeWhitespaceAndPeekAllowingEOFDecoding() {
            try state._throwUnexpectedAfterTopLevel(ascii: nonWhitespace)
        }
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension JSONParserDecoder {
    /// Decodes a `JSONDecodable` value via its concrete `JSONParserDecoder` entry point,
    /// allowing models defined in other modules to specialize once in their defining module
    /// without `@inlinable`.
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func decode<T: JSONDecodable & ~Copyable>(_ type: T.Type) throws(CodingError.Decoding) -> T {
        try T.decode(from: &self)
    }

    /// Decodes a `JSONDecodable` value using return-type inference via its concrete
    /// `JSONParserDecoder` entry point.
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func decode<T: JSONDecodable & ~Copyable>() throws(CodingError.Decoding) -> T {
        try T.decode(from: &self)
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode(_: Bool.Type) throws(CodingError.Decoding) -> Bool {
        let byte = try state.consumeWhitespaceAndPeekDecoding()
        if _fastPath(byte == UInt8(ascii: "t") || byte == UInt8(ascii: "f")) {
            return try state.readBoolDecoding(firstByte: byte)
        }
        try state._throwDecodingError(expectedTypeDescription: "boolean")
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode(_ hint: Int.Type) throws(CodingError.Decoding) -> Int {
        let byte = try state.consumeWhitespaceAndPeekDecoding()
        #if _pointerBitWidth(_64)
        return Int(truncatingIfNeeded: try state._decodeInt64(firstByte: byte))
        #else
        return try state._decodeSignedNarrow(Int.self, firstByte: byte)
        #endif
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode(_ hint: Int8.Type) throws(CodingError.Decoding) -> Int8 {
        let byte = try state.consumeWhitespaceAndPeekDecoding()
        let start = state.reader.readOffset
        let v = try state._decodeInt64(firstByte: byte)
        if _fastPath(v >= Int64(Int8.min) && v <= Int64(Int8.max)) {
            return Int8(truncatingIfNeeded: v)
        }
        try state._throwNumberNotRepresentable(from: start, to: state.reader.readOffset)
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode(_ hint: Int16.Type) throws(CodingError.Decoding) -> Int16 {
        let byte = try state.consumeWhitespaceAndPeekDecoding()
        let start = state.reader.readOffset
        let v = try state._decodeInt64(firstByte: byte)
        if _fastPath(v >= Int64(Int16.min) && v <= Int64(Int16.max)) {
            return Int16(truncatingIfNeeded: v)
        }
        try state._throwNumberNotRepresentable(from: start, to: state.reader.readOffset)
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode(_ hint: Int32.Type) throws(CodingError.Decoding) -> Int32 {
        let byte = try state.consumeWhitespaceAndPeekDecoding()
        let start = state.reader.readOffset
        let v = try state._decodeInt64(firstByte: byte)
        if _fastPath(v >= Int64(Int32.min) && v <= Int64(Int32.max)) {
            return Int32(truncatingIfNeeded: v)
        }
        try state._throwNumberNotRepresentable(from: start, to: state.reader.readOffset)
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode(_ hint: Int64.Type) throws(CodingError.Decoding) -> Int64 {
        let byte = try state.consumeWhitespaceAndPeekDecoding()
        return try state._decodeInt64(firstByte: byte)
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode(_ hint: Int128.Type) throws(CodingError.Decoding) -> Int128 {
        _ = try state.consumeWhitespaceAndPeekDecoding()
        return try state._decode128(Int128.self)
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode(_ hint: UInt.Type) throws(CodingError.Decoding) -> UInt {
        let byte = try state.consumeWhitespaceAndPeekDecoding()
        #if _pointerBitWidth(_64)
        return UInt(truncatingIfNeeded: try state._decodeUInt64(firstByte: byte))
        #else
        return try state._decodeUnsignedNarrow(UInt.self, firstByte: byte)
        #endif
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode(_ hint: UInt8.Type) throws(CodingError.Decoding) -> UInt8 {
        let byte = try state.consumeWhitespaceAndPeekDecoding()
        return try state.decodeUInt8(firstByte: byte)
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode(_ hint: UInt16.Type) throws(CodingError.Decoding) -> UInt16 {
        let byte = try state.consumeWhitespaceAndPeekDecoding()
        let start = state.reader.readOffset
        let v = try state._decodeUInt64(firstByte: byte)
        if _fastPath(v <= UInt64(UInt16.max)) {
            return UInt16(truncatingIfNeeded: v)
        }
        try state._throwNumberNotRepresentable(from: start, to: state.reader.readOffset)
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode(_ hint: UInt32.Type) throws(CodingError.Decoding) -> UInt32 {
        let byte = try state.consumeWhitespaceAndPeekDecoding()
        let start = state.reader.readOffset
        let v = try state._decodeUInt64(firstByte: byte)
        if _fastPath(v <= UInt64(UInt32.max)) {
            return UInt32(truncatingIfNeeded: v)
        }
        try state._throwNumberNotRepresentable(from: start, to: state.reader.readOffset)
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode(_ hint: UInt64.Type) throws(CodingError.Decoding) -> UInt64 {
        let byte = try state.consumeWhitespaceAndPeekDecoding()
        return try state._decodeUInt64(firstByte: byte)
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode(_ hint: UInt128.Type) throws(CodingError.Decoding) -> UInt128 {
        _ = try state.consumeWhitespaceAndPeekDecoding()
        return try state._decode128(UInt128.self)
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode(_ hint: Float.Type) throws(CodingError.Decoding) -> Float {
        let byte = try state.consumeWhitespaceAndPeekDecoding()
        return try state._decodeFloat(firstByte: byte)
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode(_ hint: Double.Type) throws(CodingError.Decoding) -> Double {
        let byte = try state.consumeWhitespaceAndPeekDecoding()
        return try state._decodeDouble(firstByte: byte)
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode(_: String.Type) throws(CodingError.Decoding) -> String {
        let byte = try state.consumeWhitespaceAndPeekDecoding()
        if _fastPath(byte == ._quote) {
            state.reader.moveReaderIndex(forwardBy: 1) // consume start quote.
            return try state.decodeStringValueDecoding()
        }
        try state._throwDecodingError(expectedTypeDescription: "string")
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeString<V: DecodingStringVisitor & ~Copyable & ~Escapable>(_ visitor: borrowing V) throws(CodingError.Decoding) -> V.DecodedValue {
        let byte = try state.consumeWhitespaceAndPeekDecoding()
        guard _fastPath(byte == ._quote) else {
            try state._throwDecodingError(expectedTypeDescription: "string")
        }
        state.reader.moveReaderIndex(forwardBy: 1) // consume start quote.
        let parsed = try state.parsedStringContentAndTrailingQuoteDecoding()
        do throws(CodingError.Decoding) {
            switch parsed {
            case .span(let span):
                return try visitor.visitUTF8Bytes(span)
            case .string(let string, _):
                return try visitor.visitString(string)
            }
        } catch {
            try state._rethrowWithCodingPath(error)
        }
    }
    
    @_optimize(size)
    @_lifetime(self: copy self)
    public mutating func decodeNumber() throws(CodingError.Decoding) -> JSONPrimitive.Number {
        do throws(_JSONDecodingError) {
            _ = try state.reader.consumeWhitespaceAndPeek() ^^ .jsonError
            let start = state.reader.readOffset
            let (_, containsExponent) = state.reader.skipNumber()
            let end = state.reader.readOffset
            guard end > start else {
                throw .decoding(state.decodingError(expectedTypeDescription: "number"))
            }
            try state.reader.validateSkippedNumber(from: start, to: end, containsExponent: containsExponent) ^^ .jsonError
            let span = state.reader.bytes.extracting(unchecked: start..<end)
            let utf8Span = UTF8Span(unchecked: .init(_bytes: span), isKnownASCII: true)
            return .init(extendedPrecisionRepresentation: String(copying: utf8Span))
        } catch {
            switch error {
            case .json(let error):
                throw error.at(self.codingPath)
            case .decoding(let error):
                throw error.addingIfNecessary(codingPath: self.codingPath)
            }
        }
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeNil() throws(CodingError.Decoding) -> Bool {
        let byte = try state.consumeWhitespaceAndPeekDecoding()
        if byte == UInt8(ascii: "n") {
            return try state.matchNullDecoding()
        }
        return false
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeOptional(_ closure: (inout Self) throws(CodingError.Decoding) -> Void) throws(CodingError.Decoding) {
        if try self.decodeNil() {
            return
        }
        try closure(&self)
    }

    @inlinable
    #if hasFeature(Embedded)
    @_optimize(size)
    #endif
    @_lifetime(self: copy self)
    public mutating func decodeAny<V: JSONDecodingVisitor & ~Copyable & ~Escapable>(_ visitor: borrowing V) throws(CodingError.Decoding) -> V.DecodedValue {
        if midContainer {
            return try self.decodeStruct { dictDecoder throws(CodingError.Decoding) in
                try visitor.visit(decoder: &dictDecoder)
            }
        }
        let byte = try state.consumeWhitespaceAndPeekDecoding()
        switch byte {
        case ._quote:
            return try self.decodeString(visitor)
        case ._openbrace:
            return try self.decodeDictionary { dictDecoder throws(CodingError.Decoding) in
                try visitor.visit(decoder: &dictDecoder)
            }
        case ._openbracket:
            return try self.decodeArray { seqDecoder throws(CodingError.Decoding) in
                try visitor.visit(decoder: &seqDecoder)
            }
        case UInt8(ascii: "f"), UInt8(ascii: "t"):
            let bool = try state.readBoolDecoding(firstByte: byte)
            return try visitor.visit(bool)
        case UInt8(ascii: "n"):
            try state.readNullDecoding()
            return try visitor.visitNone()
        case UInt8(ascii: "-"):
            return try state.decodeUnhintedNumber(visitor, isNegative: true)
        case _asciiNumbers:
            return try state.decodeUnhintedNumber(visitor, isNegative: false)
        default:
            // Whitespace cannot reach here (consumeWhitespaceAndPeek skips it); any other
            // byte is not a valid start of a JSON value.
            try state._throwUnexpectedCharacterNoContext(ascii: byte)
        }
    }
    
    #if hasFeature(Embedded)
    @_optimize(size)
    #endif
    @_lifetime(self: copy self)
    public mutating func decodeJSONPrimitive() throws(CodingError.Decoding) -> JSONPrimitive {
        if midContainer {
            return try self.decodeStruct { structDecoder throws(CodingError.Decoding) in
                try JSONElementVisitor().visit(decoder: &structDecoder)
            }
        }
        return try decodeAny(JSONElementVisitor())
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    internal func _assembleMidContainerRawBytes(from beforeStart: Int, to closeBraceOffset: Int) -> [UInt8] {
        let innerSpan = self.state.reader.bytes.extracting(unchecked: beforeStart..<(closeBraceOffset &+ 1))
        var assembled = [UInt8]()
        assembled.reserveCapacity(innerSpan.byteCount &+ 1)
        assembled.append(._openbrace)
        innerSpan.withUnsafeBytes { buf in
            assembled.append(contentsOf: buf)
        }
        return assembled
    }
    
    @inlinable
    @_optimize(size)
    @_lifetime(self: copy self)
    public mutating func withRawJSONBytes<T: ~Copyable>(
        _ body: (Span<UInt8>) throws(CodingError.Decoding) -> T
    ) throws(CodingError.Decoding) -> T {
        if midContainer {
            let remainingDepth = max(1, state.maximumDepth - self.state.depth + 1)
            let beforeStart = self.state.reader.readOffset
            try self.state._validateAndSkipRestOfObjectLeavingCloseBraceDecoding(
                maxDepth: remainingDepth,
                allowTrailingCommas: false
            )
            let closeBraceOffset = self.state.reader.readOffset
            if beforeStart > 0 && self.state.reader.bytes._loadByteUnchecked(beforeStart &- 1) == ._openbrace {
                let start = beforeStart &- 1
                let rawSpan = self.state.reader.bytes.extracting(unchecked: start..<(closeBraceOffset &+ 1))
                let byteSpan = Span<UInt8>(_bytes: rawSpan)
                return try body(byteSpan)
            } else {
                // Fallback if fields were already partially consumed before `withWrappingDecoder`:
                // synthesize `{` + remaining object bytes + `}` while leaving readOffset AT `}`.
                let assembled = _assembleMidContainerRawBytes(from: beforeStart, to: closeBraceOffset)
                return try body(assembled.span)
            }
        } else {
            let remainingDepth = max(0, state.maximumDepth - self.state.depth)
            _ = try self.state.consumeWhitespaceAndPeekDecoding()
            let start = self.state.reader.readOffset
            try self.state._validateAndSkipValueDecoding(
                maxDepth: remainingDepth,
                allowTrailingCommas: false
            )
            let end = self.state.reader.readOffset
            let rawSpan = self.state.reader.bytes.extracting(unchecked: start..<end)
            let byteSpan = Span<UInt8>(_bytes: rawSpan)
            return try body(byteSpan)
        }
    }

    @inlinable
    @_optimize(size)
    @_lifetime(self: copy self)
    public mutating func tryDecode<T: ~Copyable>(
        _ closure: (inout Self) throws(CodingError.Decoding) -> T
    ) -> Result<T, CodingError.Decoding> {
        let savedOffset = self.state.reader.readOffset
        let savedDepth = self.state.depth
        let savedMidContainer = self.midContainer
        let savedPeekedMatchOffset = self.peekedMatchOffset
        let savedPeekedJumpOffset = self.peekedJumpOffset
        let savedPathCount = self.state._codingPathCount
        let savedTopEntry = self.state._topCodingPathEntry
        do {
            return .success(try closure(&self))
        } catch {
            self.state.reader.readOffset = savedOffset
            self.state.depth = savedDepth
            self.midContainer = savedMidContainer
            self.peekedMatchOffset = savedPeekedMatchOffset
            self.peekedJumpOffset = savedPeekedJumpOffset
            self.state._restoreCodingPath(count: savedPathCount, topEntry: savedTopEntry)
            return .failure(error)
        }
    }

#if !hasFeature(Embedded)
    @_disfavoredOverload
    @_optimize(size)
    @_lifetime(self: copy self)
    public mutating func decode<T: Decodable>(_ t: T.Type) throws(CodingError.Decoding) -> T {
        // First decode into a JSONPrimitive
        let jsonValue = try self.decodeJSONPrimitive()
        
        // Create an AdaptorDecoder with the JSONPrimitive
        let decoder = AdaptorDecoder(
            value: jsonValue,
            decoderContext: JSONPrimitive.DecoderContext(
                userInfo: [:], // JSONParserDecoder doesn't currently track userInfo
                options: self.state.options.pointer.pointee
            ),
            codingPath: self.codingPath.toCodingKeys()
        )
        
        do {
            return try T(from: decoder)
        } catch let codingError as CodingError.Decoding {
            throw codingError
        } catch {
            throw CodingError.dataCorrupted(at: self.codingPath, debugDescription: String(describing: error))
        }
    }
#endif
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension JSONParserDecoder {
    private struct JSONElementVisitor: JSONDecodingVisitor {
        typealias DecodedValue = JSONPrimitive

        #if hasFeature(Embedded)
        @_optimize(size)
        #endif
        func visit(decoder: inout some JSONArrayDecoder & ~Escapable) throws(CodingError.Decoding) -> JSONPrimitive {
            var array = [JSONPrimitive]()
            try decoder.decodeEachElement { elementDecoder throws(CodingError.Decoding) in
                let element = try elementDecoder.decodeJSONPrimitive()
                array.append(element)
            }
            return .array(array)
        }
        
        #if hasFeature(Embedded)
        @_optimize(size)
        #endif
        func visit(decoder: inout some JSONDictionaryDecoder & ~Escapable) throws(CodingError.Decoding) -> JSONPrimitive {
            var elements = [(key: String, value: JSONPrimitive)]()
            try decoder.decodeEachKeyAndValue { key, valueDecoder throws(CodingError.Decoding) in
                elements.append((key: key, value: try valueDecoder.decodeJSONPrimitive()))
            }
            return .dictionary(elements)
        }
        
        var prefersArbitraryPrecisionNumbers: Bool { true }
        
        #if hasFeature(Embedded)
        @_optimize(size)
        #endif
        func visitArbitraryPrecisionNumber(_ span: UTF8Span) throws(CodingError.Decoding) -> JSONPrimitive {
            .number(.init(extendedPrecisionRepresentation: String(copying: span)))
        }
        
        #if hasFeature(Embedded)
        @_optimize(size)
        #endif
        func visitArbitraryPrecisionNumber(_ string: String) throws(CodingError.Decoding) -> JSONPrimitive {
            .number(.init(extendedPrecisionRepresentation: string))
        }
        
        #if hasFeature(Embedded)
        @_optimize(size)
        #endif
        func visitNone() throws(CodingError.Decoding) -> JSONPrimitive {
            .null
        }
        
        #if hasFeature(Embedded)
        @_optimize(size)
        #endif
        func visit(_ bool: Bool) throws(CodingError.Decoding) -> JSONPrimitive {
            .bool(bool)
        }
        
        #if hasFeature(Embedded)
        @_optimize(size)
        #endif
        func visitUTF8Bytes(_ buffer: UTF8Span) throws(CodingError.Decoding) -> DecodedValue {
            return .string(String(copying: buffer))
        }
        
        #if hasFeature(Embedded)
        @_optimize(size)
        #endif
        func visitString(_ string: String) throws(CodingError.Decoding) -> DecodedValue {
            .string(string)
        }
    }
}

// CodingPathNode

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension JSONParserDecoder {
    /// Flat 24-byte coding-path stack node (no enum discriminator, no buffer slice pointer on hot path).
    /// - Root: `parent == nil`, `keyStart == -2`
    /// - Array: `parent != nil`, `keyStart == -1`, `keyEndOrIndex == currentIndex` (`-1` before first element)
    /// - Dictionary: `parent != nil`, `keyStart >= 0` (byte offset into `reader.bytes`) and `keyEndOrIndex == keyEnd`,
    ///   or `keyStart == -3` before the first key is decoded.
    @usableFromInline
    @frozen
    struct CodingPathNode {
        @usableFromInline var parent: UnsafeMutablePointer<CodingPathNode>?
        @usableFromInline var keyStart: Int
        @usableFromInline var keyEndOrIndex: Int

        @inlinable
        @inline(__always)
        init(parent: UnsafeMutablePointer<CodingPathNode>?, keyStart: Int, keyEndOrIndex: Int) {
            self.parent = parent
            self.keyStart = keyStart
            self.keyEndOrIndex = keyEndOrIndex
        }

        @inlinable
        @inline(__always)
        static var root: Self {
            Self(parent: nil, keyStart: -2, keyEndOrIndex: -1)
        }
        
        @inlinable
        @inline(__always)
        static func newDictionaryNode(withParent parent: UnsafeMutablePointer<CodingPathNode>) -> Self {
            Self(parent: parent, keyStart: -3, keyEndOrIndex: 0)
        }
        
        @inlinable
        @inline(__always)
        static func newArrayNode(withParent parent: UnsafeMutablePointer<CodingPathNode>) -> Self {
            Self(parent: parent, keyStart: -1, keyEndOrIndex: -1)
        }
        
        @inlinable
        @inline(__always)
        mutating func setDictionaryKey(start: Int, end: Int) {
            self.keyStart = start
            self.keyEndOrIndex = end
        }
        
        @inlinable
        @inline(__always)
        mutating func incrementArrayIndex() {
            self.keyEndOrIndex &+= 1
        }

        @inlinable
        @inline(__always)
        mutating func setArrayIndex(_ index: Int) {
            self.keyEndOrIndex = index
        }
        
        @_optimize(size)
        func pathComponents(in bytes: RawSpan) -> [CodingPath.Component] {
            guard let parentPtr = parent else {
                return []
            }
            var components = parentPtr.pointee.pathComponents(in: bytes)
            if keyStart == -1 {
                if keyEndOrIndex != -1 {
                    components.append(.index(keyEndOrIndex))
                }
            } else if keyStart >= 0 {
                let rawKey = bytes.extracting(unchecked: keyStart..<keyEndOrIndex)
                let decoded = rawKey.withUnsafeBytes { Self.decodedDictionaryKey($0) }
                components.append(.stringKey(decoded))
            }
            return components
        }

        @inline(never)
        @_optimize(size)
        private static func _stringFromRawKeyBuffer(_ buffer: UnsafeRawBufferPointer) -> String {
            guard let base = buffer.baseAddress, !buffer.isEmpty else {
                return ""
            }
            let span = Span<UInt8>(_unsafeStart: base.assumingMemoryBound(to: UInt8.self), count: buffer.count)
            if let valid = try? UTF8Span(validating: span) {
                return String(copying: valid)
            }
            var ascii = [UInt8]()
            ascii.reserveCapacity(buffer.count)
            for b in buffer {
                ascii.append(b < 0x80 ? b : UInt8(ascii: "?"))
            }
            return String(copying: UTF8Span(unchecked: ascii.span, isKnownASCII: true))
        }

        @_optimize(size)
        static func decodedDictionaryKey(_ buffer: UnsafeRawBufferPointer) -> String {
            guard buffer.contains(._backslash) else {
                return _stringFromRawKeyBuffer(buffer)
            }

            // The stored contents exclude the closing quote required by the string parser.
            var source = UniqueArray<UInt8>()
            source.append(copying: buffer)
            source.append(._quote)
            var reader = ParserState.DocumentReader(bytes: source.span.bytes)
            do {
                let parsed = try reader.parsedStringContentAndTrailingQuote()
                if reader.isEOF, case .string(let key, _) = parsed {
                    return key
                }
            } catch {
                // Optimized field matching can bypass validation. Preserve its raw diagnostic key on failure.
            }
            return _stringFromRawKeyBuffer(buffer)
        }
        
        @usableFromInline
        @inline(never)
        @_optimize(size)
        func path(in bytes: RawSpan) -> CodingPath {
            .init(self.pathComponents(in: bytes))
        }
    }
}

// CommonCodable

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension JSONParserDecoder: CommonDecoder {
    /// Convenience: decode a JSONDecodable & CommonDecodable type using the JSONDecodable implementation.
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func decode<T: JSONDecodable & CommonDecodable & ~Copyable>(_ type: T.Type) throws(CodingError.Decoding) -> T {
        @_transparent func asJSON<TAsJSON: JSONDecodable & ~Copyable>(_ type: TAsJSON.Type) throws(CodingError.Decoding) -> TAsJSON {
            try decode(TAsJSON.self)
        }
        return try asJSON(type)
    }
    
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func decode<T: CommonDecodable>(_ t: T.Type) throws(CodingError.Decoding) -> T where T: Copyable {
        try T._decodeCommon(from: &self)
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode<Key: CodingStringKeyRepresentable, Value: CommonDecodable>(_: [Key:Value].Type, sizeHint: Int) throws(CodingError.Decoding) -> [Key:Value] {
        try _decodeDictionary(sizeHint: sizeHint) { decoder throws(CodingError.Decoding) in
            try Value._decodeCommon(from: &decoder)
        }
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode<Element: CommonDecodable>(_: [Element].Type, sizeHint: Int) throws(CodingError.Decoding) -> [Element] {
        #if !hasFeature(Embedded)
        if Element.self == Double.self {
            return unsafeBitCast(try _decodeDoubleArray(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == Float.self {
            return unsafeBitCast(try _decodeFloatArray(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == UInt8.self {
            return unsafeBitCast(try _decodeUInt8Array(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == Int64.self {
            return unsafeBitCast(try _decodeInt64Array(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == UInt64.self {
            return unsafeBitCast(try _decodeUInt64Array(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == Int.self {
            return unsafeBitCast(try _decodeIntArray(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == Int32.self {
            return unsafeBitCast(try _decodeInt32Array(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == UInt32.self {
            return unsafeBitCast(try _decodeUInt32Array(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == UInt.self {
            return unsafeBitCast(try _decodeUIntArray(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == Int16.self {
            return unsafeBitCast(try _decodeInt16Array(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == UInt16.self {
            return unsafeBitCast(try _decodeUInt16Array(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == Int8.self {
            return unsafeBitCast(try _decodeInt8Array(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == Bool.self {
            return unsafeBitCast(try _decodeBoolArray(sizeHint: sizeHint), to: [Element].self)
        }
        if Element.self == String.self {
            return unsafeBitCast(try _decodeStringArray(sizeHint: sizeHint), to: [Element].self)
        }
        #endif
        return try _decodeArray(sizeHint: sizeHint) { decoder throws(CodingError.Decoding) in
            try Element._decodeCommon(from: &decoder)
        }
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeInlineArray<let count: Int, Element: CommonDecodable & ~Copyable>(_: InlineArray<count, Element>.Type) throws(CodingError.Decoding) -> InlineArray<count, Element> {
        try _decodeInlineArrayDirect(InlineArray<count, Element>.self) { decoder throws(CodingError.Decoding) in
            try Element._decodeCommon(from: &decoder)
        }
    }

    internal
    struct JSONBytesArrayIterator: DecodingBytesIterator, ~Copyable, ~Escapable {
        var state: ParserState
        var first = true
        var foundCloseBracket = false

        @_optimize(size)
        @_lifetime(copy incomingState)
        init(state incomingState: ParserState) {
            state = incomingState
        }
        
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func finish() throws(CodingError.Decoding) {
            // If the visitor stopped early, drain (and validate) the remaining elements so
            // the reader ends up just past the close bracket. Malformed or non-byte
            // elements surface as thrown decoding errors.
            while !foundCloseBracket {
                _ = try self.next()
            }
            state.reader.moveReaderIndex(forwardBy: 1) // Consume close bracket.
        }
        
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func next() throws(CodingError.Decoding) -> UInt8? {
            do throws(JSONError) {
                guard !foundCloseBracket else { return nil }
                
                switch try state.reader.consumeWhitespaceAndPeek() {
                case ._closebracket:
                    foundCloseBracket = true
                    return nil
                case ._comma where first == false:
                    state.reader.moveReaderIndex(forwardBy: 1) // Consume comma.
                    if try state.reader.consumeWhitespaceAndPeek() == ._closebracket {
                        foundCloseBracket = true
                        return nil
                    }
                case let byte where first == false:
                    // Elements after the first must be preceded by a comma (`[7 8]` is invalid).
                    throw JSONError.unexpectedCharacter(context: "in array", ascii: byte, location: state.reader.sourceLocation)
                default:
                    break
                }
            } catch {
                throw error.at(state.codingPath)
            }
            defer {
                first = false
            }
            let byte = try state.consumeWhitespaceAndPeekDecoding()
            return try state.decodeUInt8(firstByte: byte)
        }
    }
    
    struct JSONSpanByteIterator: JSONByteIterator, ~Copyable, ~Escapable {
        var bytes: RawSpan
        var offset: Int = 0

        @_optimize(size)
        @_lifetime(copy bytes)
        init(bytes: RawSpan) {
            self.bytes = bytes
        }

        @_optimize(size)
        mutating func nextByte() throws(JSONError) -> UInt8? {
            guard offset < bytes.byteCount else { return nil }
            let byte = bytes._loadByteUnchecked(offset)
            offset &+= 1
            return byte
        }

        @_optimize(size)
        mutating func finish() throws(JSONError) {}
    }

    struct JSONStringByteIterator: JSONByteIterator {
        var string: String
        var offset: Int = 0

        @_optimize(size)
        init(string: String) {
            self.string = string
        }

        @_optimize(size)
        mutating func nextByte() throws(JSONError) -> UInt8? {
            let span = string.utf8Span.span
            guard offset < span.count else { return nil }
            let byte = span[unchecked: offset]
            offset &+= 1
            return byte
        }

        @_optimize(size)
        mutating func finish() throws(JSONError) {}
    }

    @inline(never)
    @_optimize(size)
    private mutating func _decodeBase64SpanFallback<V: DecodingBytesVisitor>(_ span: RawSpan, visitor: V) throws(CodingError.Decoding) -> V.DecodedValue {
        do throws(_JSONDecodingError) {
            var b64Iterator = JSONBase64ByteIterator(iterator: JSONSpanByteIterator(bytes: span))
            let result = try visitor.visitBytes(&b64Iterator) ^^ .decodingError
            try b64Iterator.finish()
            return result
        } catch {
            switch error {
            case .json(let err): throw err.at(self.codingPath)
            case .decoding(let err): throw err.addingIfNecessary(codingPath: self.codingPath)
            }
        }
    }

    @inline(__always)
    private mutating func _decodeBase64Fast<V: DecodingBytesVisitor>(_ rawSpan: RawSpan, visitor: V) throws(CodingError.Decoding) -> V.DecodedValue {
        let srcCount = rawSpan.byteCount
        let maxDecoded = (srcCount &>> 2) &* 3
        if maxDecoded <= 256 {
            let maybeValue: V.DecodedValue? = try rawSpan.withUnsafeBytes { srcBuf throws(CodingError.Decoding) in
                try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 256) { dstBuf throws(CodingError.Decoding) in
                    let decodedLen: Int
                    if srcCount == 0 {
                        decodedLen = 0
                    } else if let srcBase = srcBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                              let dstBase = dstBuf.baseAddress {
                        decodedLen = ParserState.DocumentReader._decodeBase64SIMD16(src: srcBase, count: srcCount, dst: dstBase)
                    } else {
                        decodedLen = -1
                    }
                    guard _fastPath(decodedLen >= 0) else {
                        return nil
                    }
                    let outSpan = RawSpan(_unsafeBytes: UnsafeRawBufferPointer(start: dstBuf.baseAddress, count: decodedLen))
                    return try visitor.visitBytes(outSpan)
                }
            }
            if let value = maybeValue {
                return value
            }
        } else {
            let dstBuf = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: maxDecoded)
            defer { dstBuf.deallocate() }
            let decodedLen: Int = rawSpan.withUnsafeBytes { srcBuf in
                guard let srcBase = srcBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let dstBase = dstBuf.baseAddress else { return -1 }
                return ParserState.DocumentReader._decodeBase64SIMD16(src: srcBase, count: srcCount, dst: dstBase)
            }
            if _fastPath(decodedLen >= 0) {
                let outSpan = RawSpan(_unsafeBytes: UnsafeRawBufferPointer(start: dstBuf.baseAddress, count: decodedLen))
                do throws(CodingError.Decoding) {
                    return try visitor.visitBytes(outSpan)
                } catch {
                    try state._rethrowWithCodingPath(error)
                }
            }
        }
        return try _decodeBase64SpanFallback(rawSpan, visitor: visitor)
    }

    @_lifetime(self: copy self)
    public mutating func decodeBytes<V: DecodingBytesVisitor>(visitor: V) throws(CodingError.Decoding) -> V.DecodedValue {
        // NOTE: NewJSONDecoder.Options has no data-decoding strategy; strings are always base64 and arrays are byte
        // lists. Open question: add a configurable strategy?
        let byte = try state.consumeWhitespaceAndPeekDecoding()
        switch byte {
        case ._quote:
            state.reader.moveReaderIndex(forwardBy: 1) // consume quote
            let parsed = try state.parsedStringContentAndTrailingQuoteDecoding()
            do throws(CodingError.Decoding) {
                switch parsed {
                case .span(let span):
                    return try _decodeBase64Fast(span.span.bytes, visitor: visitor)
                case .string(let string, _):
                    return try _decodeBase64Fast(string.utf8Span.span.bytes, visitor: visitor)
                }
            } catch {
                try state._rethrowWithCodingPath(error)
            }
        case ._openbracket:
            if _slowPath(state.depth >= state.maximumDepth) {
                try state._throwTooManyNestedContainersAtLocation()
            }
            state.depth += 1
            defer { state.depth -= 1 }
            state.reader.moveReaderIndex(forwardBy: 1) // consume open bracket
            var iterator = JSONBytesArrayIterator(state: state)
            do throws(CodingError.Decoding) {
                let result = try visitor.visitBytes(&iterator)
                try iterator.finish()
                self.state.copyRelevantState(from: iterator.state)
                return result
            } catch {
                try state._rethrowWithCodingPath(error)
            }
        default:
            try state._throwDecodingError(expectedTypeDescription: "base64 string or integer array")
        }
    }
    
    public var supportsDecodeAny: Bool {
        true
    }
    
    #if hasFeature(Embedded)
    @_optimize(size)
    #endif
    @_lifetime(self: copy self)
    public mutating func decodeAny<V: CommonDecodingVisitor>(_ visitor: V) throws(CodingError.Decoding) -> V.DecodedValue {
        if midContainer {
            return try self.decodeStruct { dictDecoder throws(CodingError.Decoding) in
                try visitor.visit(decoder: &dictDecoder)
            }
        }
        do throws(_JSONDecodingError) {
            let byte = try state.reader.consumeWhitespaceAndPeek() ^^ .jsonError
            let result: V.DecodedValue
            switch byte {
            case ._quote:
                result = try self.decodeString(visitor) ^^ .decodingError
            case ._openbrace:
                result = try self.decodeDictionary { dictDecoder throws(CodingError.Decoding) in
                    try visitor.visit(decoder: &dictDecoder)
                } ^^ .decodingError
            case ._openbracket:
                result = try self.decodeArray { seqDecoder throws(CodingError.Decoding) in
                    try visitor.visit(decoder: &seqDecoder)
                } ^^ .decodingError
            case UInt8(ascii: "f"), UInt8(ascii: "t"):
                let bool = try state.reader.readBool() ^^ .jsonError
                result = try visitor.visit(bool) ^^ .decodingError
            case UInt8(ascii: "n"):
                try state.reader.readNull() ^^ .jsonError
                result = try visitor.visitNone() ^^ .decodingError
            case UInt8(ascii: "-"):
                result = try state.decodeUnhintedNumberCommon(visitor, isNegative: true) ^^ .decodingError
            case _asciiNumbers:
                result = try state.decodeUnhintedNumberCommon(visitor, isNegative: false) ^^ .decodingError
            default:
                // Whitespace cannot reach here (consumeWhitespaceAndPeek skips it); any other
                // byte is not a valid start of a JSON value.
                throw .json(JSONError.unexpectedCharacter(ascii: byte, location: state.reader.sourceLocation))
            }
            return result
        } catch {
            switch error {
            case .json(let error):
                throw error.at(self.codingPath)
            case .decoding(let error):
                throw error
            }
        }
    }
    
    public mutating func decodePrimitive() throws(CodingError.Decoding) -> JSONPrimitive {
        try self.decodeJSONPrimitive()
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension JSONParserDecoder.FieldDecoder: CommonFieldDecoder {
    
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension JSONParserDecoder.ArrayDecoder: CommonArrayDecoder {
    @inline(__always)
    @_alwaysEmitIntoClient
    public var sizeHint: Int? { nil }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension JSONParserDecoder.StructDecoder: CommonStructDecoder {
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func decodeExpectedOrderField(required: Bool, matchingClosure: (UTF8Span) -> Bool, andValue valueDecoderClosure: (inout JSONParserDecoder) throws(CodingError.Decoding) -> Void) throws(CodingError.Decoding) -> Bool {
        try self.decodeExpectedOrderField(required: required, matchingClosure: matchingClosure, optimizedSafeStringKey: nil, andValue: valueDecoderClosure)
    }
    
    @inline(__always)
    @_alwaysEmitIntoClient
    public var sizeHint: Int? { nil }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension JSONParserDecoder.DictionaryDecoder: CommonDictionaryDecoder {
    // NOTE: KeyDecoder is the full JSONParserDecoder; the parser requires an opening `"` before invoking the key
    // closure so non-string JSON keys are rejected. Open question: a dedicated string-only key decoder type.
    public typealias KeyDecoder = JSONParserDecoder
    
    @_optimize(size)
    @_lifetime(self: copy self)
    public mutating func decodeEachKey(_ keyDecodingClosure: (inout KeyDecoder) throws(CodingError.Decoding) -> Void, andValue valueDecodingClosure: (inout ValueDecoder) throws(CodingError.Decoding) -> Void) throws(CodingError.Decoding) {
        // The dictionary could be empty.
        let nextChar = try innerParser.state.consumeWhitespaceAndPeekDecoding()
        if nextChar == ._closebrace {
            return
        }
        if _slowPath(nextChar != ._quote) {
            try innerParser.state._throwUnexpectedCharacter(context: "at beginning of object key", ascii: nextChar)
        }

        do throws(CodingError.Decoding) {
            var foundCloseBrace = false
            while !foundCloseBrace {
                let preKeyOffset = self.innerParser.state.reader.readOffset
                try keyDecodingClosure(&innerParser)
                if innerParser.state.reader.readOffset == preKeyOffset {
                    try innerParser.state.skipValue()
                }
                let postKeyOffset = innerParser.state.reader.readOffset
                
                let colon = try innerParser.state.consumeWhitespaceAndPeekDecoding()
                if _slowPath(colon != ._colon) {
                    try innerParser.state._throwUnexpectedCharacter(context: "in object", ascii: colon)
                }
                innerParser.state.reader.moveReaderIndex(forwardBy: 1) // consume colon

                let keyStart = preKeyOffset &+ 1
                let rawKeyEnd = postKeyOffset &- 1
                if rawKeyEnd >= keyStart {
                    innerParser.state._setTopDictionaryKey(start: keyStart, end: rawKeyEnd)
                }
                
                let preValueOffset = self.innerParser.state.reader.readOffset
                try valueDecodingClosure(&innerParser)
                if innerParser.state.reader.readOffset == preValueOffset {
                    try innerParser.state.skipValue()
                }
                
                // `assumesTopLevelDictionary` wraps brace-less top-level inputs at `NewJSONDecoder` entry, so EOF here is always an error.
                let next = try innerParser.state.consumeWhitespaceAndPeekDecoding()
                switch next {
                case ._comma:
                    innerParser.state.reader.moveReaderIndex(forwardBy: 1) // consume comma (which *could* be a trailing comma)
                    let nextChar = try innerParser.state.consumeWhitespaceAndPeekDecoding()
                    if nextChar == ._closebrace {
                        foundCloseBrace = true
                    } else if _slowPath(nextChar != ._quote) {
                        try innerParser.state._throwUnexpectedCharacter(context: "at beginning of object key", ascii: nextChar)
                    }
                case ._closebrace:
                    foundCloseBrace = true
                default:
                    try innerParser.state._throwUnexpectedCharacter(context: "in object", ascii: next)
                }
            }
        } catch {
            try innerParser.state._rethrowWithCodingPath(error)
        }
    }
    
    @_optimize(size)
    @_lifetime(self: copy self)
    public mutating func decodeKey(_ keyDecodingClosure: (inout KeyDecoder) throws(CodingError.Decoding) -> Void, andValue valueDecodingClosure: (inout ValueDecoder) throws(CodingError.Decoding) -> Void) throws(CodingError.Decoding) -> Bool {
        // The dictionary could be empty.
        let nextChar = try innerParser.state.consumeWhitespaceAndPeekDecoding()
        if nextChar == ._closebrace {
            return false
        }
        if _slowPath(nextChar != ._quote) {
            try innerParser.state._throwUnexpectedCharacter(context: "at beginning of object key", ascii: nextChar)
        }

        do throws(CodingError.Decoding) {
            let preKeyOffset = self.innerParser.state.reader.readOffset
            try keyDecodingClosure(&innerParser)
            if innerParser.state.reader.readOffset == preKeyOffset {
                try innerParser.state.skipValue()
            }
            let postKeyOffset = innerParser.state.reader.readOffset
            
            let colon = try innerParser.state.consumeWhitespaceAndPeekDecoding()
            if _slowPath(colon != ._colon) {
                try innerParser.state._throwUnexpectedCharacter(context: "in object", ascii: colon)
            }
            innerParser.state.reader.moveReaderIndex(forwardBy: 1) // consume colon

            let keyStart = preKeyOffset &+ 1
            let rawKeyEnd = postKeyOffset &- 1
            if rawKeyEnd >= keyStart {
                innerParser.state._setTopDictionaryKey(start: keyStart, end: rawKeyEnd)
            }
            
            let preValueOffset = self.innerParser.state.reader.readOffset
            try valueDecodingClosure(&innerParser)
            if innerParser.state.reader.readOffset == preValueOffset {
                try innerParser.state.skipValue()
            }
            
            // `assumesTopLevelDictionary` wraps brace-less top-level inputs at `NewJSONDecoder` entry, so EOF here is always an error.
            let next = try innerParser.state.consumeWhitespaceAndPeekDecoding()
            switch next {
            case ._comma:
                innerParser.state.reader.moveReaderIndex(forwardBy: 1) // consume comma (which *could* be a trailing comma)
            case ._closebrace:
                break
            default:
                try innerParser.state._throwUnexpectedCharacter(context: "in object", ascii: next)
            }
            
            return true
        } catch {
            try innerParser.state._rethrowWithCodingPath(error)
        }
    }

}


