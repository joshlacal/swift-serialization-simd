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

/// The most elements the decoder reserves storage for before it has decoded any of them.
///
/// A container header's count is checked only against the bytes left in the input, and every
/// nested level is checked against the same tail. Reserving the declared count at each level
/// lets a small input reserve gigabytes (for example 64 nested headers of one million elements
/// each, followed by one megabyte of padding). Collections still grow normally past this.
@inlinable
@inline(__always)
internal func _cborCappedReservation(_ count: Int) -> Int {
    count < 4096 ? count : 4096
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
@frozen
public struct CBORParserDecoder: CBORDecoderProtocol, ~Escapable {
    @usableFromInline
    internal typealias Options = NewCBORDecoder.Options

    @usableFromInline
    internal var state: ParserState

    @usableFromInline
    internal var midContainer: Bool

    /// Offset of the map's opening header byte when `midContainer` was entered at field 0, or `-1`.
    @usableFromInline
    internal var containerStartOffset: Int

    /// Number of remaining pairs in the current map when `midContainer == true` (`-1` for indefinite).
    @usableFromInline
    internal var midRemainingPairs: Int

    /// Byte offset of a peeked field's key to skip in `withWrappingDecoderSkippingPeekedField`, or `-1`.
    @usableFromInline
    internal var peekedMatchOffset: Int

    /// Target byte offset immediately after the peeked field's value.
    @usableFromInline
    internal var peekedJumpOffset: Int

    /// Previous key payload span in the enclosing mid-container map (for canonical order enforcement).
    @usableFromInline
    internal var midPrevKeyStart: Int

    @usableFromInline
    internal var midPrevKeyLen: Int

    @usableFromInline
    internal var midSawNonASCIIKey: Bool

    @usableFromInline
    internal var midMapBodyStart: Int

    @usableFromInline
    internal var midEntryCount: Int

    @inlinable
    @inline(__always)
    @_lifetime(copy state)
    init(
        state: ParserState,
        midContainer: Bool = false,
        containerStartOffset: Int = -1,
        midRemainingPairs: Int = 0,
        peekedMatchOffset: Int = -1,
        peekedJumpOffset: Int = -1,
        midPrevKeyStart: Int = -1,
        midPrevKeyLen: Int = 0,
        midSawNonASCIIKey: Bool = false,
        midMapBodyStart: Int = 0,
        midEntryCount: Int = 0
    ) {
        self.state = state
        self.midContainer = midContainer
        self.containerStartOffset = containerStartOffset
        self.midRemainingPairs = midRemainingPairs
        self.peekedMatchOffset = peekedMatchOffset
        self.peekedJumpOffset = peekedJumpOffset
        self.midPrevKeyStart = midPrevKeyStart
        self.midPrevKeyLen = midPrevKeyLen
        self.midSawNonASCIIKey = midSawNonASCIIKey
        self.midMapBodyStart = midMapBodyStart
        self.midEntryCount = midEntryCount
    }

    /// Total number of bytes consumed from the start of the input `RawSpan`.
    @inlinable
    public var bytesConsumed: Int {
        state.reader.readOffset
    }

    @inlinable
    public var rawCBORBytesAreCanonicalDAGCBOR: Bool {
        let options = state.options.pointer.pointee
        return options.profile == .dagCBOR && options.tagPolicy == .dagCBORLinkOnly
            && options.disallowFloats && !options.allowFiniteFloat64InSkippedFields
    }

    @inlinable
    public var codingPath: CodingPath {
        state.codingPath
    }

    @usableFromInline
    @inline(never)
    @_lifetime(self: copy self)
    internal mutating func _finishDecode() throws(CodingError.Decoding) {
        if !state.options.pointer.pointee.allowTrailingBytes && state.reader.readOffset != state.reader.endOffset {
            throw CBORError.trailingBytes(offset: state.reader.readOffset).at(.init([]))
        }
    }

    // MARK: - ParserState & DocumentReader

    @usableFromInline
    @frozen
    internal struct ParserState: ~Escapable {
        @usableFromInline var reader: DocumentReader
        @usableFromInline var depth: Int
        @usableFromInline var nodesRemaining: Int
        @usableFromInline let options: _Borrow<NewCBORDecoder.Options>
        @usableFromInline let pathStorage: UnsafeMutablePointer<_DecoderCodingPathStorage>

        @inlinable
        @_lifetime(copy bytes, copy options)
        init(
            bytes: RawSpan,
            options: _Borrow<NewCBORDecoder.Options>,
            pathStorage: UnsafeMutablePointer<_DecoderCodingPathStorage>
        ) {
            self.reader = DocumentReader(bytes: bytes)
            self.depth = 0
            self.nodesRemaining = options.pointer.pointee.maximumNodeCount
            self.options = options
            self.pathStorage = pathStorage
        }

        @usableFromInline
        var codingPath: CodingPath {
            _DecoderCodingPathStorage.buildCBORCodingPath(self.pathStorage, in: self.reader.bytes)
        }

        @inlinable
        @inline(__always)
        var _codingPathCount: Int {
            pathStorage.pointee.count
        }

        @inlinable
        @inline(__always)
        var _topCodingPathEntry: _DecoderCodingPathEntry {
            get { pathStorage.pointee.entries[pathStorage.pointee.count &- 1] }
            nonmutating set { pathStorage.pointee.entries[pathStorage.pointee.count &- 1] = newValue }
        }

        @inlinable
        @inline(__always)
        func _pushDictionaryCodingPath() -> Int {
            _DecoderCodingPathStorage.pushDictionary(pathStorage)
        }

        @inlinable
        @inline(__always)
        func _pushArrayCodingPath() -> Int {
            _DecoderCodingPathStorage.pushArray(pathStorage)
        }

        @inlinable
        @inline(__always)
        func _popCodingPath(to savedCount: Int) {
            pathStorage.pointee.count = savedCount
        }

        @inlinable
        @inline(__always)
        func _restoreCodingPath(count savedCount: Int, topEntry: _DecoderCodingPathEntry) {
            pathStorage.pointee.count = savedCount
            pathStorage.pointee.entries[savedCount &- 1] = topEntry
        }

        @inlinable
        @inline(__always)
        func _setTopDictionaryKey(start: Int, end: Int) {
            pathStorage.pointee.entries[pathStorage.pointee.count &- 1] = _DecoderCodingPathEntry(
                keyStart: start,
                keyEndOrIndex: end
            )
        }

        @inlinable
        @inline(__always)
        func _incrementTopArrayIndex() {
            pathStorage.pointee.entries[pathStorage.pointee.count &- 1].keyEndOrIndex &+= 1
        }

        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        mutating func copyRelevantState(from other: ParserState) {
            self.reader.readOffset = other.reader.readOffset
            self.depth = other.depth
            self.nodesRemaining = other.nodesRemaining
        }

        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        mutating func consumeNodeBudget() throws(CodingError.Decoding) {
            guard _fastPath(nodesRemaining > 0) else {
                throw CBORError.nodeLimitExceeded(offset: reader.readOffset).at(self.codingPath)
            }
            nodesRemaining &-= 1
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _rethrowWithCodingPath(_ error: CodingError.Decoding) throws(CodingError.Decoding) -> Never {
            if error.codingPath != nil {
                throw error
            }
            throw error.addingIfNecessary(codingPath: self.codingPath)
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _throwCBOR(_ error: CBORError) throws(CodingError.Decoding) -> Never {
            throw error.at(self.codingPath)
        }

        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        mutating func readInitialByte() throws(CodingError.Decoding) -> UInt8 {
            let off = reader.readOffset
            guard _fastPath(off < reader.endOffset) else {
                try _throwCBOR(.unexpectedEndOfInput(offset: off))
            }
            reader.readOffset = off &+ 1
            return reader.bytes._loadByteUnchecked(off)
        }

        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        mutating func readArgument(info: UInt8) throws(CodingError.Decoding) -> UInt64 {
            let isDAG = (options.pointer.pointee.profile == .dagCBOR)
            let off = reader.readOffset
            let end = reader.endOffset
            if _fastPath(info < 24) {
                return UInt64(info)
            }
            var nextOff = off
            let val: UInt64
            do throws(CBORError) {
                val = try reader.bytes.withUnsafeBytes { raw throws(CBORError) in
                    let base = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    return try _CBORWireValidator.readArgument(
                        info: info,
                        base: base,
                        offset: &nextOff,
                        end: end,
                        requireCanonical: isDAG
                    )
                }
            } catch {
                try _throwCBOR(error)
            }
            reader.readOffset = nextOff
            return val
        }

        @usableFromInline
        @inline(never)
        @_lifetime(self: copy self)
        mutating func skipValue() throws(CodingError.Decoding) {
            let opts = options.pointer.pointee
            let start = reader.readOffset
            let end = reader.endOffset
            guard start < end else {
                try _throwCBOR(.unexpectedEndOfInput(offset: start))
            }
            var nodes = self.nodesRemaining
            let newOffset: Int
            do throws(CBORError) {
                newOffset = try reader.bytes.withUnsafeBytes { raw throws(CBORError) in
                    let base = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    return try _CBORWireValidator.validateAndSkipItem(
                        base: base,
                        start: start,
                        end: end,
                        initialDepth: self.depth,
                        nodesRemaining: &nodes,
                        options: opts,
                        allowSkippedFiniteFloat64: opts.allowFiniteFloat64InSkippedFields
                    )
                }
            } catch {
                try _throwCBOR(error)
            }
            self.nodesRemaining = nodes
            self.reader.readOffset = newOffset
        }

        @usableFromInline
        @inline(never)
        @_lifetime(self: copy self)
        mutating func validateAndSkipValue() throws(CodingError.Decoding) {
            let opts = options.pointer.pointee
            let start = reader.readOffset
            let end = reader.endOffset
            guard start < end else {
                try _throwCBOR(.unexpectedEndOfInput(offset: start))
            }
            var nodes = self.nodesRemaining
            let newOffset: Int
            do throws(CBORError) {
                newOffset = try reader.bytes.withUnsafeBytes { raw throws(CBORError) in
                    let base = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    return try _CBORWireValidator.validateAndSkipItem(
                        base: base,
                        start: start,
                        end: end,
                        initialDepth: self.depth,
                        nodesRemaining: &nodes,
                        options: opts,
                        allowSkippedFiniteFloat64: opts.allowFiniteFloat64InSkippedFields
                    )
                }
            } catch {
                try _throwCBOR(error)
            }
            self.nodesRemaining = nodes
            self.reader.readOffset = newOffset
        }

        /// Reads and validates a CBOR major-3 text string. Returns `(payloadStart, payloadLen, isASCII)`
        /// for definite strings, or `payloadStart == -1` with `materializedString` for `.rfc8949` indefinite strings.
        @usableFromInline
        @inline(never)
        @_lifetime(self: copy self)
        mutating func readTextStringBounds(
            indefiniteOut: inout String?
        ) throws(CodingError.Decoding) -> (start: Int, count: Int, isASCII: Bool) {
            let itemOff = reader.readOffset
            try consumeNodeBudget()
            let initial = try readInitialByte()
            let major = initial &>> 5
            guard _fastPath(major == 3) else {
                try _throwCBOR(.typeMismatch(expected: "String (major 3)", actual: "major \(major)", offset: itemOff))
            }
            let info = initial & 0x1F
            if _slowPath(info == 31) {
                if options.pointer.pointee.profile == .dagCBOR {
                    try _throwCBOR(.indefiniteLengthNotAllowed(offset: itemOff))
                }
                indefiniteOut = try _readIndefiniteTextStringSlow()
                return (-1, 0, false)
            }
            let len64 = try readArgument(info: info)
            let start = reader.readOffset
            let end = reader.endOffset
            guard _fastPath(len64 <= UInt64(end &- start)) else {
                try _throwCBOR(.invalidLength(offset: itemOff))
            }
            let len = Int(len64)
            let strEnd = start &+ len
            let isASCII: Bool = try reader.bytes.withUnsafeBytes { raw throws(CodingError.Decoding) in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return true
                }
                let (valid, ascii) = _CBORWireValidator.validateUTF8(base: base, start: start, end: strEnd)
                guard _fastPath(valid) else {
                    throw CBORError.invalidUTF8String(offset: start).at(self.codingPath)
                }
                return ascii
            }
            reader.readOffset = strEnd
            return (start, len, isASCII)
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _readIndefiniteTextStringSlow() throws(CodingError.Decoding) -> String {
            var bytes = [UInt8]()
            while true {
                let off = reader.readOffset
                guard off < reader.endOffset else {
                    try _throwCBOR(.unexpectedEndOfInput(offset: off))
                }
                let b = reader.bytes._loadByteUnchecked(off)
                if b == 0xFF {
                    reader.readOffset = off &+ 1
                    guard let valid = String._tryFromUTF8(bytes.span.bytes) else {
                        try _throwCBOR(.invalidUTF8String(offset: off))
                    }
                    return valid
                }
                guard (b &>> 5) == 3 else {
                    try _throwCBOR(.typeMismatch(expected: "text string chunk", actual: "major \(b &>> 5)", offset: off))
                }
                let info = b & 0x1F
                guard info != 31 else {
                    try _throwCBOR(.indefiniteLengthNotAllowed(offset: off))
                }
                try consumeNodeBudget()
                reader.readOffset = off &+ 1
                let len64 = try readArgument(info: info)
                let start = reader.readOffset
                guard len64 <= UInt64(reader.endOffset &- start) else {
                    try _throwCBOR(.invalidLength(offset: off))
                }
                let len = Int(len64)
                if len > 0 {
                    reader.bytes.extracting(unchecked: start..<(start &+ len)).withUnsafeBytes { raw in
                        bytes.append(contentsOf: raw.bindMemory(to: UInt8.self))
                    }
                }
                reader.readOffset = start &+ len
            }
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _readIndefiniteByteStringSlow() throws(CodingError.Decoding) -> [UInt8] {
            var bytes = [UInt8]()
            while true {
                let off = reader.readOffset
                guard off < reader.endOffset else {
                    try _throwCBOR(.unexpectedEndOfInput(offset: off))
                }
                let b = reader.bytes._loadByteUnchecked(off)
                if b == 0xFF {
                    reader.readOffset = off &+ 1
                    return bytes
                }
                guard (b &>> 5) == 2 else {
                    try _throwCBOR(.typeMismatch(expected: "byte string chunk", actual: "major \(b &>> 5)", offset: off))
                }
                let info = b & 0x1F
                guard info != 31 else {
                    try _throwCBOR(.indefiniteLengthNotAllowed(offset: off))
                }
                try consumeNodeBudget()
                reader.readOffset = off &+ 1
                let len64 = try readArgument(info: info)
                let start = reader.readOffset
                guard len64 <= UInt64(reader.endOffset &- start) else {
                    try _throwCBOR(.invalidLength(offset: off))
                }
                let len = Int(len64)
                if len > 0 {
                    reader.bytes.extracting(unchecked: start..<(start &+ len)).withUnsafeBytes { raw in
                        bytes.append(contentsOf: raw.bindMemory(to: UInt8.self))
                    }
                }
                reader.readOffset = start &+ len
            }
        }

        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        mutating func decodeStringValue() throws(CodingError.Decoding) -> String {
            var indef: String? = nil
            let (start, count, isASCII) = try readTextStringBounds(indefiniteOut: &indef)
            if _slowPath(start < 0) {
                return indef.unsafelyUnwrapped
            }
            if count == 0 { return "" }
            let subspan = reader.bytes.extracting(unchecked: start..<(start &+ count))
            return String(copying: UTF8Span(unchecked: Span<UInt8>(_bytes: subspan), isKnownASCII: isASCII))
        }

        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        mutating func decodeSigned64(min: Int64, max: Int64) throws(CodingError.Decoding) -> Int64 {
            let itemOff = reader.readOffset
            try consumeNodeBudget()
            let initial = try readInitialByte()
            let major = initial &>> 5
            let info = initial & 0x1F
            if _slowPath(info == 31) {
                try _throwCBOR(options.pointer.pointee.profile == .dagCBOR ? .indefiniteLengthNotAllowed(offset: itemOff) : .invalidAdditionalInfo(info: info, offset: itemOff))
            }
            let opts = options.pointer.pointee
            if major == 0 {
                let val = try readArgument(info: info)
                if _slowPath(opts.safe53BitIntegersOnly && val > 9_007_199_254_740_991) {
                    try _throwCBOR(.integerOutOfRange(offset: itemOff))
                }
                guard _fastPath(max >= 0 && val <= UInt64(bitPattern: max)) else {
                    try _throwCBOR(.integerOutOfRange(offset: itemOff))
                }
                return Int64(bitPattern: val)
            } else if major == 1 {
                let mag = try readArgument(info: info)
                if _slowPath(opts.safe53BitIntegersOnly && mag > 9_007_199_254_740_990) {
                    try _throwCBOR(.integerOutOfRange(offset: itemOff))
                }
                guard _fastPath(mag <= UInt64(Int64.max)) else {
                    try _throwCBOR(.integerOutOfRange(offset: itemOff))
                }
                let signed = Int64(bitPattern: ~mag)
                guard _fastPath(signed >= min && signed <= max) else {
                    try _throwCBOR(.integerOutOfRange(offset: itemOff))
                }
                return signed
            } else {
                try _throwCBOR(.typeMismatch(expected: "integer", actual: "major \(major)", offset: itemOff))
            }
        }

        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        mutating func decodeUnsigned64(max: UInt64) throws(CodingError.Decoding) -> UInt64 {
            let itemOff = reader.readOffset
            try consumeNodeBudget()
            let initial = try readInitialByte()
            let major = initial &>> 5
            let info = initial & 0x1F
            if _slowPath(info == 31) {
                try _throwCBOR(options.pointer.pointee.profile == .dagCBOR ? .indefiniteLengthNotAllowed(offset: itemOff) : .invalidAdditionalInfo(info: info, offset: itemOff))
            }
            guard _fastPath(major == 0) else {
                if major == 1 {
                    _ = try readArgument(info: info)
                    try _throwCBOR(.integerOutOfRange(offset: itemOff))
                }
                try _throwCBOR(.typeMismatch(expected: "unsigned integer", actual: "major \(major)", offset: itemOff))
            }
            let val = try readArgument(info: info)
            let opts = options.pointer.pointee
            if _slowPath(opts.requireSigned64BitIntegers && val > UInt64(Int64.max)) {
                try _throwCBOR(.integerOutOfRange(offset: itemOff))
            }
            if _slowPath(opts.safe53BitIntegersOnly && val > 9_007_199_254_740_991) {
                try _throwCBOR(.integerOutOfRange(offset: itemOff))
            }
            guard _fastPath(val <= max) else {
                try _throwCBOR(.integerOutOfRange(offset: itemOff))
            }
            return val
        }

        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        mutating func decodeDoubleValue() throws(CodingError.Decoding) -> Double {
            let itemOff = reader.readOffset
            guard _fastPath(!options.pointer.pointee.disallowFloats) else {
                try _throwCBOR(.floatNotAllowed(offset: itemOff))
            }
            try consumeNodeBudget()
            let initial = try readInitialByte()
            guard (initial &>> 5) == 7 else {
                try _throwCBOR(.typeMismatch(expected: "floating-point number", actual: "major \(initial &>> 5)", offset: itemOff))
            }
            let info = initial & 0x1F
            let off = reader.readOffset
            let end = reader.endOffset
            // DAG-CBOR floats are always 64-bit and finite.
            let isDAG = options.pointer.pointee.profile == .dagCBOR
            switch info {
            case 25:
                guard !isDAG else { try _throwCBOR(.floatNotAllowed(offset: itemOff)) }
                guard end &- off >= 2 else { try _throwCBOR(.unexpectedEndOfInput(offset: off)) }
                let bits = reader.bytes.withUnsafeBytes { raw in
                    _CBORWireValidator.loadBE16(raw.baseAddress!.assumingMemoryBound(to: UInt8.self), at: off)
                }
                reader.readOffset = off &+ 2
                return _CBORWireValidator.decodeFloat16(bits)
            case 26:
                guard !isDAG else { try _throwCBOR(.floatNotAllowed(offset: itemOff)) }
                guard end &- off >= 4 else { try _throwCBOR(.unexpectedEndOfInput(offset: off)) }
                let bits = reader.bytes.withUnsafeBytes { raw in
                    _CBORWireValidator.loadBE32(raw.baseAddress!.assumingMemoryBound(to: UInt8.self), at: off)
                }
                reader.readOffset = off &+ 4
                return Double(Float(bitPattern: bits))
            case 27:
                guard end &- off >= 8 else { try _throwCBOR(.unexpectedEndOfInput(offset: off)) }
                let bits = reader.bytes.withUnsafeBytes { raw in
                    _CBORWireValidator.loadBE64(raw.baseAddress!.assumingMemoryBound(to: UInt8.self), at: off)
                }
                let value = Double(bitPattern: bits)
                guard !isDAG || value.isFinite else {
                    try _throwCBOR(.nonFiniteFloatNotAllowed(offset: itemOff))
                }
                reader.readOffset = off &+ 8
                return value
            default:
                try _throwCBOR(.typeMismatch(expected: "floating-point number", actual: "simple(\(info))", offset: itemOff))
            }
        }
    }

    @frozen
    public struct DocumentReader: ~Escapable {
        @usableFromInline let bytes: RawSpan
        @usableFromInline var readOffset: Int

        @inlinable
        var endOffset: Int { bytes.byteCount }

        @inlinable
        @_lifetime(copy bytes)
        init(bytes: RawSpan) {
            self.bytes = bytes
            self.readOffset = 0
        }

        @inlinable @inline(__always)
        func peek() -> UInt8? {
            guard readOffset < endOffset else { return nil }
            return bytes._loadByteUnchecked(readOffset)
        }
    }
}

// MARK: - CodingPathNode

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension CBORParserDecoder {
    @usableFromInline
    @frozen
    struct CodingPathNode {
        @usableFromInline var parent: UnsafeMutablePointer<CodingPathNode>?
        @usableFromInline var keyStart: Int
        @usableFromInline var keyEndOrIndex: Int

        @inlinable @inline(__always)
        init(parent: UnsafeMutablePointer<CodingPathNode>?, keyStart: Int, keyEndOrIndex: Int) {
            self.parent = parent
            self.keyStart = keyStart
            self.keyEndOrIndex = keyEndOrIndex
        }

        @inlinable @inline(__always)
        static var root: Self { Self(parent: nil, keyStart: -2, keyEndOrIndex: -1) }

        @inlinable @inline(__always)
        static func newDictionaryNode(withParent parent: UnsafeMutablePointer<CodingPathNode>) -> Self {
            Self(parent: parent, keyStart: -3, keyEndOrIndex: 0)
        }

        @inlinable @inline(__always)
        static func newArrayNode(withParent parent: UnsafeMutablePointer<CodingPathNode>) -> Self {
            Self(parent: parent, keyStart: -1, keyEndOrIndex: -1)
        }

        @inlinable @inline(__always)
        mutating func setDictionaryKey(start: Int, end: Int) {
            self.keyStart = start
            self.keyEndOrIndex = end
        }

        @inlinable @inline(__always)
        mutating func incrementArrayIndex() {
            self.keyEndOrIndex &+= 1
        }

        @inlinable @inline(__always)
        mutating func setArrayIndex(_ index: Int) {
            self.keyEndOrIndex = index
        }

        @_optimize(size)
        func pathComponents(in bytes: RawSpan) -> [CodingPath.Component] {
            guard let parentPtr = parent else { return [] }
            var components = parentPtr.pointee.pathComponents(in: bytes)
            if keyStart == -1 {
                if keyEndOrIndex != -1 {
                    components.append(.index(keyEndOrIndex))
                }
            } else if keyStart >= 0 {
                let rawKey = bytes.extracting(unchecked: keyStart..<keyEndOrIndex)
                let str = String._tryFromUTF8(rawKey) ?? ""
                components.append(.stringKey(str))
            }
            return components
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        func path(in bytes: RawSpan) -> CodingPath {
            .init(self.pathComponents(in: bytes))
        }
    }
}

// MARK: - FieldDecoder, DictionaryDecoder, ArrayDecoder

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension CBORParserDecoder {
    @frozen
    public struct FieldDecoder: CBORFieldDecoder, ~Escapable {
        @usableFromInline
        internal let rawSpan: RawSpan
        @usableFromInline
        internal let isASCII: Bool
        @usableFromInline
        internal let indefiniteString: String?

        @inlinable
        @_lifetime(copy rawSpan)
        init(rawSpan: RawSpan, isASCII: Bool, indefiniteString: String? = nil) {
            self.rawSpan = rawSpan
            self.isASCII = isASCII
            self.indefiniteString = indefiniteString
        }

        @_alwaysEmitIntoClient
        @inlinable
        public func decode<T: DecodingField>(_: T.Type) throws(CodingError.Decoding) -> T {
            if _slowPath(indefiniteString != nil) {
                return try T.field(for: indefiniteString.unsafelyUnwrapped)
            }
            let span = Span<UInt8>(_bytes: rawSpan)
            return try T.field(for: UTF8Span(unchecked: span, isKnownASCII: isASCII))
        }

        @_alwaysEmitIntoClient
        @inlinable
        public func decode<T: _CBORRawKeyDecodingField>(_: T.Type) throws(CodingError.Decoding) -> T {
            if _slowPath(indefiniteString != nil) {
                return try T.field(for: indefiniteString.unsafelyUnwrapped)
            }
            return try rawSpan.withUnsafeBytes { raw throws(CodingError.Decoding) in
                let empty: StaticString = ""
                let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) ?? empty.utf8Start
                return try T._fieldRawBytes(ptr, count: raw.count)
            }
        }

        @_alwaysEmitIntoClient
        public func matches(_ field: some DecodingField) -> Bool {
            if _slowPath(indefiniteString != nil) {
                return field.matches(indefiniteString.unsafelyUnwrapped)
            }
            let span = Span<UInt8>(_bytes: rawSpan)
            return field.matches(UTF8Span(unchecked: span, isKnownASCII: isASCII))
        }

        @_alwaysEmitIntoClient
        public func matches(_ key: StaticString) -> Bool {
            if _slowPath(indefiniteString != nil) {
                return key ~= DecodingFieldUTF8SpanRawByteEquivalanceComparator(indefiniteString.unsafelyUnwrapped.utf8Span)
            }
            let span = Span<UInt8>(_bytes: rawSpan)
            return key ~= DecodingFieldUTF8SpanRawByteEquivalanceComparator(UTF8Span(unchecked: span, isKnownASCII: isASCII))
        }
    }

    public typealias StructDecoder = DictionaryDecoder

    @frozen
    public struct DictionaryDecoder: CBORDictionaryDecoder, ~Escapable {
        public typealias FieldDecoder = CBORParserDecoder.FieldDecoder
        public typealias KeyDecoder = CBORParserDecoder
        public typealias ValueDecoder = CBORParserDecoder

        @usableFromInline var innerParser: CBORParserDecoder
        @usableFromInline var remainingPairs: Int // -1 for indefinite map
        @usableFromInline var containerStartOffset: Int
        @usableFromInline var mapBodyStart: Int
        @usableFromInline var fieldsConsumed: Int
        @usableFromInline var prevKeyStart: Int
        @usableFromInline var prevKeyLen: Int
        @usableFromInline var sawNonASCIIKey: Bool
        @usableFromInline var entryCount: Int

        /// Offset of the peeked field's key start (for Mode 2 skipping) or `-1`.
        @usableFromInline var peekedMatchOffset: Int
        @usableFromInline var peekedJumpOffset: Int
        /// Cached peek info from `peekField(key:decodeValue:)` on THIS decoder:
        @usableFromInline var lastPeekedKeyStart: Int
        @usableFromInline var lastPeekedAfterValue: Int
        @usableFromInline var lastPeekedIsLeading: Bool
        @usableFromInline var lastPeekedKeyPayloadStart: Int
        @usableFromInline var lastPeekedKeyPayloadLen: Int
        @usableFromInline var lastPeekedKeyIsASCII: Bool

        @usableFromInline
        @inline(never)
        @_lifetime(copy parserState)
        init(
            parserState: ParserState,
            midContainer: Bool,
            containerStartOffset: Int = -1,
            midRemainingPairs: Int = 0,
            peekedMatchOffset: Int = -1,
            peekedJumpOffset: Int = -1,
            midPrevKeyStart: Int = -1,
            midPrevKeyLen: Int = 0,
            midSawNonASCIIKey: Bool = false,
            midMapBodyStart: Int = 0,
            midEntryCount: Int = 0
        ) throws(CodingError.Decoding) {
            self.innerParser = CBORParserDecoder(state: parserState)
            self.peekedMatchOffset = peekedMatchOffset
            self.peekedJumpOffset = peekedJumpOffset
            self.lastPeekedKeyStart = -1
            self.lastPeekedAfterValue = -1
            self.lastPeekedIsLeading = false
            self.lastPeekedKeyPayloadStart = -1
            self.lastPeekedKeyPayloadLen = 0
            self.lastPeekedKeyIsASCII = true

            if !midContainer {
                let startOff = self.innerParser.state.reader.readOffset
                let opts = self.innerParser.state.options.pointer.pointee
                guard _fastPath(self.innerParser.state.depth < opts.maximumRecursionDepth) else {
                    throw CBORError.depthLimitExceeded(offset: startOff).at(self.innerParser.codingPath)
                }
                try self.innerParser.state.consumeNodeBudget()
                let initial = try self.innerParser.state.readInitialByte()
                let major = initial &>> 5
                guard _fastPath(major == 5) else {
                    throw CBORError.typeMismatch(expected: "map (major 5)", actual: "major \(major)", offset: startOff).at(self.innerParser.codingPath)
                }
                let info = initial & 0x1F
                let isDAG = (opts.profile == .dagCBOR)
                if _slowPath(info == 31) {
                    guard !isDAG else {
                        throw CBORError.indefiniteLengthNotAllowed(offset: startOff).at(self.innerParser.codingPath)
                    }
                    self.remainingPairs = -1
                } else {
                    let count64 = try self.innerParser.state.readArgument(info: info)
                    guard _fastPath(count64 <= UInt64(opts.maximumContainerElements)) else {
                        throw CBORError.containerElementLimitExceeded(offset: startOff).at(self.innerParser.codingPath)
                    }
                    let remBytes = self.innerParser.state.reader.endOffset &- self.innerParser.state.reader.readOffset
                    guard _fastPath(count64 <= UInt64(remBytes / 2)) else {
                        throw CBORError.invalidLength(offset: startOff).at(self.innerParser.codingPath)
                    }
                    self.remainingPairs = Int(count64)
                }
                self.innerParser.state.depth &+= 1
                self.containerStartOffset = startOff
                self.mapBodyStart = self.innerParser.state.reader.readOffset
                self.fieldsConsumed = 0
                self.prevKeyStart = -1
                self.prevKeyLen = 0
                self.sawNonASCIIKey = false
                self.entryCount = 0
            } else {
                self.remainingPairs = midRemainingPairs
                self.containerStartOffset = containerStartOffset
                self.mapBodyStart = midMapBodyStart
                self.fieldsConsumed = midEntryCount
                self.prevKeyStart = midPrevKeyStart
                self.prevKeyLen = midPrevKeyLen
                self.sawNonASCIIKey = midSawNonASCIIKey
                self.entryCount = midEntryCount
            }
        }

        @inlinable
        public var sizeHint: Int? {
            remainingPairs >= 0 ? remainingPairs : nil
        }

        @inlinable
        public var codingPath: CodingPath {
            innerParser.codingPath
        }

        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        internal mutating func _hasNextPair() throws(CodingError.Decoding) -> Bool {
            while true {
                if remainingPairs >= 0 {
                    if remainingPairs == 0 { return false }
                } else {
                    let off = innerParser.state.reader.readOffset
                    guard off < innerParser.state.reader.endOffset else {
                        try innerParser.state._throwCBOR(.unexpectedEndOfInput(offset: off))
                    }
                    if innerParser.state.reader.bytes._loadByteUnchecked(off) == 0xFF {
                        return false
                    }
                }
                if _slowPath(innerParser.state.reader.readOffset == peekedMatchOffset) {
                    if innerParser.state.options.pointer.pointee.profile == .dagCBOR {
                        let initial = innerParser.state.reader.bytes._loadByteUnchecked(peekedMatchOffset)
                        let info = initial & 0x1F
                        let headerLen: Int
                        let payloadLen: Int
                        if info < 24 {
                            headerLen = 1
                            payloadLen = Int(info)
                        } else if info == 24 {
                            headerLen = 2
                            payloadLen = Int(innerParser.state.reader.bytes._loadByteUnchecked(peekedMatchOffset &+ 1))
                        } else if info == 25 {
                            headerLen = 3
                            payloadLen = Int(innerParser.state.reader.bytes.withUnsafeBytes {
                                _CBORWireValidator.loadBE16($0.baseAddress!.assumingMemoryBound(to: UInt8.self), at: peekedMatchOffset &+ 1)
                            })
                        } else if info == 26 {
                            headerLen = 5
                            payloadLen = Int(innerParser.state.reader.bytes.withUnsafeBytes {
                                _CBORWireValidator.loadBE32($0.baseAddress!.assumingMemoryBound(to: UInt8.self), at: peekedMatchOffset &+ 1)
                            })
                        } else {
                            headerLen = 9
                            payloadLen = Int(innerParser.state.reader.bytes.withUnsafeBytes {
                                _CBORWireValidator.loadBE64($0.baseAddress!.assumingMemoryBound(to: UInt8.self), at: peekedMatchOffset &+ 1)
                            })
                        }
                        let payloadStart = peekedMatchOffset &+ headerLen
                        // Note: prevKey < peekedKey was already verified by peekField; update prevKey to peekedKey
                        // so the key AFTER peekedJumpOffset is compared against peekedKey.
                        prevKeyStart = payloadStart
                        prevKeyLen = payloadLen
                        entryCount &+= 1
                    }
                    innerParser.state.reader.readOffset = peekedJumpOffset
                    peekedMatchOffset = -1
                    if remainingPairs > 0 { remainingPairs &-= 1 }
                    continue
                }
                return true
            }
        }

        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        internal mutating func _readAndValidateDAGKey(
            indefiniteOut: inout String?
        ) throws(CodingError.Decoding) -> (start: Int, count: Int, isASCII: Bool) {
            let keyOff = innerParser.state.reader.readOffset
            let (kStart, kCount, isASCII) = try innerParser.state.readTextStringBounds(indefiniteOut: &indefiniteOut)
            if innerParser.state.options.pointer.pointee.profile == .dagCBOR {
                if !isASCII { sawNonASCIIKey = true }
                if prevKeyStart >= 0 {
                    let ok = try innerParser.state.reader.bytes.withUnsafeBytes { raw throws(CodingError.Decoding) -> Bool in
                        let base = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
                        if kCount < prevKeyLen {
                            throw CBORError.nonCanonicalMapKeyOrder(offset: keyOff).at(innerParser.codingPath)
                        } else if kCount == prevKeyLen {
                            if kCount == 0 {
                                throw CBORError.duplicateOrCollidingMapKey(offset: keyOff).at(innerParser.codingPath)
                            }
                            let cmp = CBORParserDecoder._compareRawBytes(base.advanced(by: prevKeyStart), base.advanced(by: kStart), count: kCount)
                            if cmp > 0 {
                                throw CBORError.nonCanonicalMapKeyOrder(offset: keyOff).at(innerParser.codingPath)
                            } else if cmp == 0 {
                                throw CBORError.duplicateOrCollidingMapKey(offset: keyOff).at(innerParser.codingPath)
                            }
                        }
                        return true
                    }
                    _ = ok
                }
                prevKeyStart = kStart
                prevKeyLen = kCount
            }
            if kStart >= 0 {
                innerParser.state._setTopDictionaryKey(start: kStart, end: kStart &+ kCount)
            }
            return (kStart, kCount, isASCII)
        }

        @inlinable
        @_lifetime(self: copy self)
        public mutating func decodeEachField(
            _ fieldDecoderClosure: (inout FieldDecoder) throws(CodingError.Decoding) -> Void,
            andValue valueDecoderClosure: (inout CBORParserDecoder) throws(CodingError.Decoding) -> Void
        ) throws(CodingError.Decoding) {
            while try _hasNextPair() {
                var indef: String? = nil
                let (kStart, kCount, isASCII) = try _readAndValidateDAGKey(indefiniteOut: &indef)
                let slice = kStart >= 0
                    ? innerParser.state.reader.bytes.extracting(unchecked: kStart..<(kStart &+ kCount))
                    : RawSpan()
                var fieldDecoder = FieldDecoder(rawSpan: slice, isASCII: isASCII, indefiniteString: indef)
                try fieldDecoderClosure(&fieldDecoder)

                let preVal = innerParser.state.reader.readOffset
                try valueDecoderClosure(&innerParser)
                if _slowPath(innerParser.state.reader.readOffset == preVal) {
                    try innerParser.state.skipValue()
                }
                if remainingPairs > 0 { remainingPairs &-= 1 }
                entryCount &+= 1
                fieldsConsumed &+= 1
            }
        }

        @inlinable
        @_lifetime(self: copy self)
        public mutating func decodeEachKeyAndValue(
            _ closure: (String, inout ValueDecoder) throws(CodingError.Decoding) -> Bool
        ) throws(CodingError.Decoding) {
            while try _hasNextPair() {
                var indef: String? = nil
                let (kStart, kCount, isASCII) = try _readAndValidateDAGKey(indefiniteOut: &indef)
                let key: String
                if _slowPath(kStart < 0) {
                    key = indef.unsafelyUnwrapped
                } else if kCount == 0 {
                    key = ""
                } else {
                    let slice = innerParser.state.reader.bytes.extracting(unchecked: kStart..<(kStart &+ kCount))
                    key = String(copying: UTF8Span(unchecked: Span<UInt8>(_bytes: slice), isKnownASCII: isASCII))
                }
                let preVal = innerParser.state.reader.readOffset
                let stop = try closure(key, &innerParser)
                if _slowPath(innerParser.state.reader.readOffset == preVal) {
                    try innerParser.state.skipValue()
                }
                if remainingPairs > 0 { remainingPairs &-= 1 }
                entryCount &+= 1
                fieldsConsumed &+= 1
                if stop { return }
            }
        }

        @_lifetime(self: copy self)
        public mutating func decodeKeyAndValue(
            _ closure: (String, inout CBORParserDecoder) throws(CodingError.Decoding) -> Void
        ) throws(CodingError.Decoding) -> Bool {
            guard try _hasNextPair() else { return false }
            var indef: String? = nil
            let (kStart, kCount, isASCII) = try _readAndValidateDAGKey(indefiniteOut: &indef)
            let key: String
            if _slowPath(kStart < 0) {
                key = indef.unsafelyUnwrapped
            } else if kCount == 0 {
                key = ""
            } else {
                let slice = innerParser.state.reader.bytes.extracting(unchecked: kStart..<(kStart &+ kCount))
                key = String(copying: UTF8Span(unchecked: Span<UInt8>(_bytes: slice), isKnownASCII: isASCII))
            }
            let preVal = innerParser.state.reader.readOffset
            try closure(key, &innerParser)
            if _slowPath(innerParser.state.reader.readOffset == preVal) {
                try innerParser.state.skipValue()
            }
            if remainingPairs > 0 { remainingPairs &-= 1 }
            entryCount &+= 1
            fieldsConsumed &+= 1
            return true
        }

        @inlinable
        @_lifetime(self: copy self)
        public mutating func withWrappingDecoder<T>(
            _ closure: (inout ValueDecoder) throws(CodingError.Decoding) -> T
        ) throws(CodingError.Decoding) -> T {
            var decoder = CBORParserDecoder(
                state: self.innerParser.state,
                midContainer: true,
                containerStartOffset: self.fieldsConsumed == 0 ? self.containerStartOffset : -1,
                midRemainingPairs: self.remainingPairs,
                peekedMatchOffset: self.peekedMatchOffset,
                peekedJumpOffset: self.peekedJumpOffset,
                midPrevKeyStart: self.prevKeyStart,
                midPrevKeyLen: self.prevKeyLen,
                midSawNonASCIIKey: self.sawNonASCIIKey,
                midMapBodyStart: self.mapBodyStart,
                midEntryCount: self.entryCount
            )
            let result = try closure(&decoder)
            self.innerParser.state.copyRelevantState(from: decoder.state)
            if self.remainingPairs > 0 { self.remainingPairs = 0 }
            self.fieldsConsumed &+= 1
            return result
        }

        @inlinable
        @_lifetime(self: copy self)
        public mutating func withWrappingDecoderSkippingPeekedField<T>(
            _ closure: (inout ValueDecoder) throws(CodingError.Decoding) -> T
        ) throws(CodingError.Decoding) -> T {
            if _fastPath(lastPeekedKeyStart >= 0 && lastPeekedAfterValue > lastPeekedKeyStart) {
                if _fastPath(lastPeekedIsLeading && remainingPairs > 0) {
                    var decoder = CBORParserDecoder(
                        state: self.innerParser.state,
                        midContainer: true,
                        containerStartOffset: -1,
                        midRemainingPairs: self.remainingPairs &- 1,
                        peekedMatchOffset: -1,
                        peekedJumpOffset: -1,
                        midPrevKeyStart: self.lastPeekedKeyPayloadStart,
                        midPrevKeyLen: self.lastPeekedKeyPayloadLen,
                        midSawNonASCIIKey: !self.lastPeekedKeyIsASCII,
                        midMapBodyStart: self.mapBodyStart,
                        midEntryCount: self.entryCount &+ 1
                    )
                    decoder.state.reader.readOffset = lastPeekedAfterValue
                    let result = try closure(&decoder)
                    self.innerParser.state.copyRelevantState(from: decoder.state)
                    self.remainingPairs = 0
                    self.lastPeekedKeyStart = -1
                    self.fieldsConsumed &+= 1
                    return result
                }
                var decoder = CBORParserDecoder(
                    state: self.innerParser.state,
                    midContainer: true,
                    containerStartOffset: -1,
                    midRemainingPairs: self.remainingPairs,
                    peekedMatchOffset: self.lastPeekedKeyStart,
                    peekedJumpOffset: self.lastPeekedAfterValue,
                    midPrevKeyStart: self.prevKeyStart,
                    midPrevKeyLen: self.prevKeyLen,
                    midSawNonASCIIKey: self.sawNonASCIIKey,
                    midMapBodyStart: self.mapBodyStart,
                    midEntryCount: self.entryCount
                )
                let result = try closure(&decoder)
                self.innerParser.state.copyRelevantState(from: decoder.state)
                if self.remainingPairs > 0 { self.remainingPairs = 0 }
                self.lastPeekedKeyStart = -1
                self.fieldsConsumed &+= 1
                return result
            }
            return try withWrappingDecoder(closure)
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        internal mutating func _findPeekedStaticKey(
            _ key: StaticString
        ) throws(CodingError.Decoding) -> (rawKeyStart: Int, kStart: Int, kCount: Int, isASCII: Bool, pairIdx: Int)? {
            let isDAG = (innerParser.state.options.pointer.pointee.profile == .dagCBOR)
            let targetLen: Int
            let targetPtr: UnsafePointer<UInt8>?
            var scalarBuf = InlineArray<4, UInt8>(repeating: 0)
            var scalarLen = 0
            if key.hasPointerRepresentation {
                targetLen = key.utf8CodeUnitCount
                targetPtr = key.utf8Start
            } else {
                for b in key.unicodeScalar.utf8 {
                    scalarBuf[scalarLen] = b
                    scalarLen &+= 1
                }
                targetLen = scalarLen
                targetPtr = nil
            }

            var pairIdx = 0
            while try _hasNextPair() {
                let rawKeyStart = innerParser.state.reader.readOffset
                var indef: String? = nil
                let kStart: Int
                let kCount: Int
                let isASCII: Bool
                if isDAG {
                    (kStart, kCount, isASCII) = try _readAndValidateDAGKey(indefiniteOut: &indef)
                } else {
                    let initial = innerParser.state.reader.peek() ?? 0
                    if (initial &>> 5) == 3 {
                        (kStart, kCount, isASCII) = try innerParser.state.readTextStringBounds(indefiniteOut: &indef)
                    } else {
                        try innerParser.state.skipValue() // key
                        try innerParser.state.skipValue() // value
                        if remainingPairs > 0 { remainingPairs &-= 1 }
                        pairIdx &+= 1
                        continue
                    }
                }

                if isDAG && kCount > targetLen {
                    return nil
                }

                var matched = false
                if kCount == targetLen {
                    if _slowPath(kStart < 0) {
                        matched = (indef == key.description)
                    } else if kCount == 0 {
                        matched = true
                    } else if let tPtr = targetPtr {
                        let cmp = innerParser.state.reader.bytes.withUnsafeBytes { raw -> Int in
                            let base = raw.baseAddress!.assumingMemoryBound(to: UInt8.self).advanced(by: kStart)
                            return CBORParserDecoder._compareRawBytes(base, tPtr, count: kCount)
                        }
                        if cmp == 0 {
                            matched = true
                        } else if isDAG && cmp > 0 {
                            return nil
                        }
                    } else {
                        let cmp = innerParser.state.reader.bytes.withUnsafeBytes { raw -> Int in
                            let base = raw.baseAddress!.assumingMemoryBound(to: UInt8.self).advanced(by: kStart)
                            return scalarBuf.span.withUnsafeBufferPointer { sBuf in
                                CBORParserDecoder._compareRawBytes(base, sBuf.baseAddress!, count: kCount)
                            }
                        }
                        if cmp == 0 {
                            matched = true
                        } else if isDAG && cmp > 0 {
                            return nil
                        }
                    }
                }

                if matched {
                    return (rawKeyStart, kStart, kCount, isASCII, pairIdx)
                }

                try innerParser.state.skipValue()
                if remainingPairs > 0 { remainingPairs &-= 1 }
                pairIdx &+= 1
            }

            return nil
        }

        @inlinable
        @_lifetime(self: copy self)
        public mutating func peekField<T: ~Copyable>(
            key: StaticString,
            decodeValue valueDecoderClosure: (inout ValueDecoder) throws(CodingError.Decoding) -> T
        ) throws(CodingError.Decoding) -> T? {
            let savedOffset = innerParser.state.reader.readOffset
            let savedRemaining = remainingPairs
            let savedNodes = innerParser.state.nodesRemaining
            let savedPrevStart = prevKeyStart
            let savedPrevLen = prevKeyLen
            let savedSawNonASCII = sawNonASCIIKey
            let savedEntryCount = entryCount

            self.lastPeekedKeyStart = -1
            self.lastPeekedAfterValue = -1
            self.lastPeekedIsLeading = false

            defer {
                self.innerParser.state.reader.readOffset = savedOffset
                self.remainingPairs = savedRemaining
                self.innerParser.state.nodesRemaining = savedNodes
                self.prevKeyStart = savedPrevStart
                self.prevKeyLen = savedPrevLen
                self.sawNonASCIIKey = savedSawNonASCII
                self.entryCount = savedEntryCount
            }

            guard let found = try _findPeekedStaticKey(key) else {
                return nil
            }
            let savedEntry = innerParser.state._topCodingPathEntry
            if found.kStart >= 0 {
                innerParser.state._setTopDictionaryKey(start: found.kStart, end: found.kStart &+ found.kCount)
            }
            defer { self.innerParser.state._topCodingPathEntry = savedEntry }
            let result: T
            do throws(CodingError.Decoding) {
                result = try valueDecoderClosure(&innerParser)
            } catch {
                try self.innerParser.state._rethrowWithCodingPath(error)
            }
            self.lastPeekedKeyStart = found.rawKeyStart
            self.lastPeekedAfterValue = innerParser.state.reader.readOffset
            self.lastPeekedIsLeading = (found.pairIdx == 0)
            self.lastPeekedKeyPayloadStart = found.kStart
            self.lastPeekedKeyPayloadLen = found.kCount
            self.lastPeekedKeyIsASCII = found.isASCII
            return result
        }

        @inlinable
        @_lifetime(self: copy self)
        public mutating func decodeExpectedOrderField(
            required: Bool,
            matchingClosure: (UTF8Span) -> Bool,
            andValue valueDecoderClosure: (inout ValueDecoder) throws(CodingError.Decoding) -> Void
        ) throws(CodingError.Decoding) -> Bool {
            guard try _hasNextPair() else {
                return !required
            }
            let savedOff = innerParser.state.reader.readOffset
            let savedPrevStart = prevKeyStart
            let savedPrevLen = prevKeyLen
            let savedSawNonASCII = sawNonASCIIKey
            var indef: String? = nil
            let (kStart, kCount, isASCII) = try _readAndValidateDAGKey(indefiniteOut: &indef)
            let matches: Bool
            if _slowPath(kStart < 0) {
                matches = matchingClosure(indef.unsafelyUnwrapped.utf8Span)
            } else {
                let slice = innerParser.state.reader.bytes.extracting(unchecked: kStart..<(kStart &+ kCount))
                matches = matchingClosure(UTF8Span(unchecked: Span<UInt8>(_bytes: slice), isKnownASCII: isASCII))
            }
            guard matches else {
                innerParser.state.reader.readOffset = savedOff
                prevKeyStart = savedPrevStart
                prevKeyLen = savedPrevLen
                sawNonASCIIKey = savedSawNonASCII
                return !required
            }
            let preVal = innerParser.state.reader.readOffset
            try valueDecoderClosure(&innerParser)
            if _slowPath(innerParser.state.reader.readOffset == preVal) {
                try innerParser.state.skipValue()
            }
            if remainingPairs > 0 { remainingPairs &-= 1 }
            entryCount &+= 1
            fieldsConsumed &+= 1
            return true
        }

        @usableFromInline
        @inline(never)
        @_lifetime(self: copy self)
        internal mutating func _finish(
            consumeIndefiniteBreak: Bool = true,
            decrementDepth: Bool = true
        ) throws(CodingError.Decoding) {
            if try _hasNextPair() {
                try decodeEachField { _ in } andValue: { _ in }
            }
            if remainingPairs < 0 && consumeIndefiniteBreak {
                let off = innerParser.state.reader.readOffset
                guard off < innerParser.state.reader.endOffset,
                      innerParser.state.reader.bytes._loadByteUnchecked(off) == 0xFF else {
                    try innerParser.state._throwCBOR(.unexpectedEndOfInput(offset: off))
                }
                innerParser.state.reader.readOffset = off &+ 1
            }
            if _slowPath(innerParser.state.options.pointer.pointee.profile == .dagCBOR && sawNonASCIIKey) {
                let end = innerParser.state.reader.endOffset
                let opts = innerParser.state.options.pointer.pointee
                let bodyStart = mapBodyStart
                let count = entryCount
                do throws(CBORError) {
                    try innerParser.state.reader.bytes.withUnsafeBytes { raw throws(CBORError) in
                        let base = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
                        try _CBORWireValidator.checkMapNonASCIICollisions(
                            base: base,
                            mapBodyStart: bodyStart,
                            end: end,
                            pairCount: count,
                            options: opts
                        )
                    }
                } catch {
                    try innerParser.state._throwCBOR(error)
                }
            }
            if decrementDepth {
                innerParser.state.depth &-= 1
            }
        }
    }

    @frozen
    public struct ArrayDecoder: CBORArrayDecoder, ~Escapable {
        public typealias ElementDecoder = CBORParserDecoder

        @usableFromInline var innerParser: CBORParserDecoder
        @usableFromInline var remainingElements: Int // -1 for indefinite

        @usableFromInline
        @inline(never)
        @_lifetime(copy parserState)
        init(parserState: ParserState, midContainer: Bool) throws(CodingError.Decoding) {
            self.innerParser = CBORParserDecoder(state: parserState)
            if !midContainer {
                let startOff = self.innerParser.state.reader.readOffset
                let opts = self.innerParser.state.options.pointer.pointee
                guard _fastPath(self.innerParser.state.depth < opts.maximumRecursionDepth) else {
                    throw CBORError.depthLimitExceeded(offset: startOff).at(self.innerParser.codingPath)
                }
                try self.innerParser.state.consumeNodeBudget()
                let initial = try self.innerParser.state.readInitialByte()
                let major = initial &>> 5
                guard _fastPath(major == 4) else {
                    throw CBORError.typeMismatch(expected: "array (major 4)", actual: "major \(major)", offset: startOff).at(self.innerParser.codingPath)
                }
                let info = initial & 0x1F
                let isDAG = (opts.profile == .dagCBOR)
                if _slowPath(info == 31) {
                    guard !isDAG else {
                        throw CBORError.indefiniteLengthNotAllowed(offset: startOff).at(self.innerParser.codingPath)
                    }
                    self.remainingElements = -1
                } else {
                    let count64 = try self.innerParser.state.readArgument(info: info)
                    guard _fastPath(count64 <= UInt64(opts.maximumContainerElements)) else {
                        throw CBORError.containerElementLimitExceeded(offset: startOff).at(self.innerParser.codingPath)
                    }
                    let remBytes = self.innerParser.state.reader.endOffset &- self.innerParser.state.reader.readOffset
                    guard _fastPath(count64 <= UInt64(remBytes)) else {
                        throw CBORError.invalidLength(offset: startOff).at(self.innerParser.codingPath)
                    }
                    self.remainingElements = Int(count64)
                }
                self.innerParser.state.depth &+= 1
            } else {
                self.remainingElements = 0
            }
        }

        @inlinable
        public var sizeHint: Int? {
            remainingElements >= 0 ? remainingElements : nil
        }

        @inlinable
        public var codingPath: CodingPath { innerParser.codingPath }

        @inlinable
        @inline(__always)
        internal func _hasNext() throws(CodingError.Decoding) -> Bool {
            if remainingElements >= 0 {
                return remainingElements > 0
            }
            let off = innerParser.state.reader.readOffset
            guard off < innerParser.state.reader.endOffset else {
                throw CBORError.unexpectedEndOfInput(offset: off).at(innerParser.codingPath)
            }
            return innerParser.state.reader.bytes._loadByteUnchecked(off) != 0xFF
        }

        @inlinable
        @_lifetime(self: copy self)
        public mutating func decodeNext<T: ~Copyable>(
            _ closure: (inout CBORParserDecoder) throws(CodingError.Decoding) -> T
        ) throws(CodingError.Decoding) -> T? {
            guard try _hasNext() else { return nil }
            innerParser.state._incrementTopArrayIndex()
            let pre = innerParser.state.reader.readOffset
            let result = try closure(&innerParser)
            if _slowPath(innerParser.state.reader.readOffset == pre) {
                try innerParser.state.skipValue()
            }
            if remainingElements > 0 { remainingElements &-= 1 }
            return result
        }

        @inlinable
        @_lifetime(self: copy self)
        public mutating func decodeEachElement(
            _ closure: (inout ElementDecoder) throws(CodingError.Decoding) -> Void
        ) throws(CodingError.Decoding) {
            while try _hasNext() {
                innerParser.state._incrementTopArrayIndex()
                let pre = innerParser.state.reader.readOffset
                try closure(&innerParser)
                if _slowPath(innerParser.state.reader.readOffset == pre) {
                    try innerParser.state.skipValue()
                }
                if remainingElements > 0 { remainingElements &-= 1 }
            }
        }

        @usableFromInline
        @inline(never)
        @_lifetime(self: copy self)
        internal mutating func _finish() throws(CodingError.Decoding) {
            while try _hasNext() {
                innerParser.state._incrementTopArrayIndex()
                try innerParser.state.skipValue()
                if remainingElements > 0 { remainingElements &-= 1 }
            }
            if remainingElements < 0 {
                let off = innerParser.state.reader.readOffset
                guard off < innerParser.state.reader.endOffset,
                      innerParser.state.reader.bytes._loadByteUnchecked(off) == 0xFF else {
                    try innerParser.state._throwCBOR(.unexpectedEndOfInput(offset: off))
                }
                innerParser.state.reader.readOffset = off &+ 1
            }
            innerParser.state.depth &-= 1
        }
    }
}

// MARK: - Structural & Primitive Decoding

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension CBORParserDecoder {
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeStruct<T: ~Copyable>(
        _ closure: (inout StructDecoder) throws(CodingError.Decoding) -> T
    ) throws(CodingError.Decoding) -> T {
        let savedPathCount = state._pushDictionaryCodingPath()
        defer { state._popCodingPath(to: savedPathCount) }

        var decoder = try StructDecoder(
            parserState: self.state,
            midContainer: self.midContainer,
            containerStartOffset: self.containerStartOffset,
            midRemainingPairs: self.midRemainingPairs,
            peekedMatchOffset: self.peekedMatchOffset,
            peekedJumpOffset: self.peekedJumpOffset,
            midPrevKeyStart: self.midPrevKeyStart,
            midPrevKeyLen: self.midPrevKeyLen,
            midSawNonASCIIKey: self.midSawNonASCIIKey,
            midMapBodyStart: self.midMapBodyStart,
            midEntryCount: self.midEntryCount
        )
        let result = try closure(&decoder)
        try decoder._finish(consumeIndefiniteBreak: !self.midContainer, decrementDepth: !self.midContainer)
        self.state.copyRelevantState(from: decoder.innerParser.state)
        return result
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeDictionary<T: ~Copyable>(
        _ closure: (inout DictionaryDecoder) throws(CodingError.Decoding) -> T
    ) throws(CodingError.Decoding) -> T {
        try decodeStruct(closure)
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeArray<T: ~Copyable>(
        _ closure: (inout ArrayDecoder) throws(CodingError.Decoding) -> T
    ) throws(CodingError.Decoding) -> T {
        let savedPathCount = state._pushArrayCodingPath()
        defer { state._popCodingPath(to: savedPathCount) }

        var decoder = try ArrayDecoder(parserState: self.state, midContainer: self.midContainer)
        let result = try closure(&decoder)
        try decoder._finish()
        self.state.copyRelevantState(from: decoder.innerParser.state)
        return result
    }

    @_optimize(size)
    @_lifetime(self: copy self)
    public mutating func decodeEnumCase<T: ~Copyable>(
        _ caseDecoder: (inout FieldDecoder) throws(CodingError.Decoding) -> Void,
        associatedValues valueDecoder: (inout StructDecoder) throws(CodingError.Decoding) -> T
    ) throws(CodingError.Decoding) -> T {
        let savedPathCount = state._pushDictionaryCodingPath()
        defer { state._popCodingPath(to: savedPathCount) }

        var outer = try StructDecoder(parserState: self.state, midContainer: false)
        guard try outer._hasNextPair() else {
            throw CodingError.dataCorrupted(at: self.codingPath, debugDescription: "Expected 1-key map for enum case")
        }
        var indef: String? = nil
        let (kStart, kCount, isASCII) = try outer._readAndValidateDAGKey(indefiniteOut: &indef)
        let slice = kStart >= 0
            ? outer.innerParser.state.reader.bytes.extracting(unchecked: kStart..<(kStart &+ kCount))
            : RawSpan()
        var fDec = FieldDecoder(rawSpan: slice, isASCII: isASCII, indefiniteString: indef)
        try caseDecoder(&fDec)

        var innerStruct = try StructDecoder(parserState: outer.innerParser.state, midContainer: false)
        let result = try valueDecoder(&innerStruct)
        try innerStruct._finish()
        outer.innerParser.state.copyRelevantState(from: innerStruct.innerParser.state)
        if outer.remainingPairs > 0 { outer.remainingPairs &-= 1 }
        guard !(try outer._hasNextPair()) else {
            throw CodingError.dataCorrupted(at: self.codingPath, debugDescription: "Expected exactly 1 key-value pair for enum case")
        }
        try outer._finish()
        self.state.copyRelevantState(from: outer.innerParser.state)
        return result
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode<Key: CodingStringKeyRepresentable, Value: CBORDecodable>(
        _: [Key: Value].Type,
        sizeHint: Int = 0
    ) throws(CodingError.Decoding) -> [Key: Value] {
        try decodeDictionary { dictDecoder throws(CodingError.Decoding) in
            var result = [Key: Value]()
            if let hint = dictDecoder.sizeHint, hint > 0 {
                result.reserveCapacity(_cborCappedReservation(hint))
            } else if sizeHint > 0 {
                result.reserveCapacity(sizeHint)
            }
            while try dictDecoder._hasNextPair() {
                var indef: String? = nil
                let (kStart, kCount, isASCII) = try dictDecoder._readAndValidateDAGKey(indefiniteOut: &indef)
                let key: Key
                if _slowPath(kStart < 0) {
                    key = try Key.codingStringKeyVisitor.visitString(indef.unsafelyUnwrapped)
                } else {
                    let slice = dictDecoder.innerParser.state.reader.bytes.extracting(unchecked: kStart..<(kStart &+ kCount))
                    key = try Key.codingStringKeyVisitor.visitUTF8Bytes(UTF8Span(unchecked: Span<UInt8>(_bytes: slice), isKnownASCII: isASCII))
                }
                let value = try Value.decode(from: &dictDecoder.innerParser)
                _noopTouch(&result[key, default: value])
                if dictDecoder.remainingPairs > 0 { dictDecoder.remainingPairs &-= 1 }
                dictDecoder.entryCount &+= 1
                dictDecoder.fieldsConsumed &+= 1
            }
            return result
        }
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode<Key: CodingStringKeyRepresentable, Value: CommonDecodable>(
        _: [Key: Value].Type,
        sizeHint: Int
    ) throws(CodingError.Decoding) -> [Key: Value] {
        try decodeDictionary { dictDecoder throws(CodingError.Decoding) in
            var result = [Key: Value]()
            if let hint = dictDecoder.sizeHint, hint > 0 {
                result.reserveCapacity(_cborCappedReservation(hint))
            } else if sizeHint > 0 {
                result.reserveCapacity(sizeHint)
            }
            while try dictDecoder._hasNextPair() {
                var indef: String? = nil
                let (kStart, kCount, isASCII) = try dictDecoder._readAndValidateDAGKey(indefiniteOut: &indef)
                let key: Key
                if _slowPath(kStart < 0) {
                    key = try Key.codingStringKeyVisitor.visitString(indef.unsafelyUnwrapped)
                } else {
                    let slice = dictDecoder.innerParser.state.reader.bytes.extracting(unchecked: kStart..<(kStart &+ kCount))
                    key = try Key.codingStringKeyVisitor.visitUTF8Bytes(UTF8Span(unchecked: Span<UInt8>(_bytes: slice), isKnownASCII: isASCII))
                }
                let value = try Value.decode(from: &dictDecoder.innerParser)
                _noopTouch(&result[key, default: value])
                if dictDecoder.remainingPairs > 0 { dictDecoder.remainingPairs &-= 1 }
                dictDecoder.entryCount &+= 1
                dictDecoder.fieldsConsumed &+= 1
            }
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
    internal static func _copyByteArray<Element>(_ bytes: [UInt8]) -> [Element] {
        [Element](unsafeUninitializedCapacity: bytes.count) { buf, initializedCount in
            if !bytes.isEmpty {
                bytes.withUnsafeBytes { src in
                    UnsafeMutableRawBufferPointer(buf).copyMemory(from: src)
                }
            }
            initializedCount = bytes.count
        }
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode<Element: CBORDecodable>(
        _: [Element].Type,
        sizeHint: Int = 0
    ) throws(CodingError.Decoding) -> [Element] {
        if let bytes = try Element._decodeCBORByteArray(from: &self) {
            return Self._copyByteArray(bytes)
        }
        let savedPathCount = state._pushArrayCodingPath()
        defer { state._popCodingPath(to: savedPathCount) }

        var arrayDecoder = try ArrayDecoder(parserState: self.state, midContainer: self.midContainer)
        var result = [Element]()
        let reserve = max(sizeHint, _cborCappedReservation(arrayDecoder.sizeHint ?? 0))
        if reserve > 0 { result.reserveCapacity(reserve) }
        while try arrayDecoder._hasNext() {
            arrayDecoder.innerParser.state._incrementTopArrayIndex()
            let pre = arrayDecoder.innerParser.state.reader.readOffset
            result.append(try Element.decode(from: &arrayDecoder.innerParser))
            if _slowPath(arrayDecoder.innerParser.state.reader.readOffset == pre) {
                try arrayDecoder.innerParser.state.skipValue()
            }
            if arrayDecoder.remainingElements > 0 { arrayDecoder.remainingElements &-= 1 }
        }
        try arrayDecoder._finish()
        self.state.copyRelevantState(from: arrayDecoder.innerParser.state)
        return result
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode<Element: CBORDecodableWithContext>(
        _: [Element].Type,
        context: inout Element.CBORDecodingContext,
        sizeHint: Int = 0
    ) throws(CodingError.Decoding) -> [Element] {
        let savedPathCount = state._pushArrayCodingPath()
        defer { state._popCodingPath(to: savedPathCount) }
        var arrayDecoder = try ArrayDecoder(parserState: self.state, midContainer: false)
        var result = [Element]()
        let reserve = max(sizeHint, _cborCappedReservation(arrayDecoder.sizeHint ?? 0))
        if reserve > 0 { result.reserveCapacity(reserve) }
        while try arrayDecoder._hasNext() {
            arrayDecoder.innerParser.state._incrementTopArrayIndex()
            let pre = arrayDecoder.innerParser.state.reader.readOffset
            result.append(try Element.decode(from: &arrayDecoder.innerParser, context: &context))
            if _slowPath(arrayDecoder.innerParser.state.reader.readOffset == pre) {
                try arrayDecoder.innerParser.state.skipValue()
            }
            if arrayDecoder.remainingElements > 0 { arrayDecoder.remainingElements &-= 1 }
        }
        try arrayDecoder._finish()
        self.state.copyRelevantState(from: arrayDecoder.innerParser.state)
        return result
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode<Element: CommonDecodable>(
        _: [Element].Type,
        sizeHint: Int
    ) throws(CodingError.Decoding) -> [Element] {
        #if !hasFeature(Embedded)
        if Element.self == UInt8.self && state.options.pointer.pointee.bytesCodingStrategy == .byteString {
            if let bytes = try UInt8._decodeCBORByteArray(from: &self) {
                return unsafeBitCast(bytes, to: [Element].self)
            }
        }
        #endif
        return try decodeArray { arrayDecoder throws(CodingError.Decoding) in
            var result = [Element]()
            let reserve = max(sizeHint, _cborCappedReservation(arrayDecoder.sizeHint ?? 0))
            if reserve > 0 { result.reserveCapacity(reserve) }
            try arrayDecoder.decodeEachElement { elementDecoder throws(CodingError.Decoding) in
                result.append(try Element.decode(from: &elementDecoder))
            }
            return result
        }
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeInlineArray<let count: Int, Element: CommonDecodable & ~Copyable>(
        _: InlineArray<count, Element>.Type
    ) throws(CodingError.Decoding) -> InlineArray<count, Element> {
        if count == 0 {
            try self.decodeArray { arrayDecoder throws(CodingError.Decoding) in
                try arrayDecoder.decodeEachElement { _ throws(CodingError.Decoding) in
                    try _throwInlineArrayTooManyElements(expected: 0)
                }
            }
            return InlineArray<count, Element>({ _ in preconditionFailure() })
        }
        return try InlineArray<count, Element>(initializingWith: { outputSpan throws(CodingError.Decoding) in
            try self.decodeArray { arrayDecoder throws(CodingError.Decoding) in
                try arrayDecoder.decodeEachElement { elementDecoder throws(CodingError.Decoding) in
                    if _slowPath(outputSpan.freeCapacity == 0) {
                        try _throwInlineArrayTooManyElements(expected: count)
                    }
                    let element = try Element.decode(from: &elementDecoder)
                    outputSpan.append(element)
                }
                if _slowPath(outputSpan.count != count) {
                    try _throwInlineArrayTooFewElements(expected: count, actual: outputSpan.count)
                }
            }
        })
    }

    // MARK: - Primitive Values

    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode(_: Bool.Type) throws(CodingError.Decoding) -> Bool {
        let off = state.reader.readOffset
        try state.consumeNodeBudget()
        let initial = try state.readInitialByte()
        switch initial {
        case 0xF4: return false
        case 0xF5: return true
        default:
            try state._throwCBOR(.typeMismatch(expected: "Bool", actual: "byte 0x\(String(initial, radix: 16))", offset: off))
        }
    }

    @inlinable @_lifetime(self: copy self) public mutating func decode(_ hint: Int.Type) throws(CodingError.Decoding) -> Int {
        Int(truncatingIfNeeded: try state.decodeSigned64(min: Int64(Int.min), max: Int64(Int.max)))
    }
    @inlinable @_lifetime(self: copy self) public mutating func decode(_ hint: Int8.Type) throws(CodingError.Decoding) -> Int8 {
        Int8(truncatingIfNeeded: try state.decodeSigned64(min: Int64(Int8.min), max: Int64(Int8.max)))
    }
    @inlinable @_lifetime(self: copy self) public mutating func decode(_ hint: Int16.Type) throws(CodingError.Decoding) -> Int16 {
        Int16(truncatingIfNeeded: try state.decodeSigned64(min: Int64(Int16.min), max: Int64(Int16.max)))
    }
    @inlinable @_lifetime(self: copy self) public mutating func decode(_ hint: Int32.Type) throws(CodingError.Decoding) -> Int32 {
        Int32(truncatingIfNeeded: try state.decodeSigned64(min: Int64(Int32.min), max: Int64(Int32.max)))
    }
    @inlinable @_lifetime(self: copy self) public mutating func decode(_ hint: Int64.Type) throws(CodingError.Decoding) -> Int64 {
        try state.decodeSigned64(min: Int64.min, max: Int64.max)
    }

    @_lifetime(self: copy self)
    public mutating func decode(_ hint: Int128.Type) throws(CodingError.Decoding) -> Int128 {
        let off = state.reader.readOffset
        try state.consumeNodeBudget()
        let initial = try state.readInitialByte()
        let major = initial &>> 5
        let info = initial & 0x1F
        let opts = state.options.pointer.pointee
        if _slowPath(info == 31) {
            try state._throwCBOR(opts.profile == .dagCBOR ? .indefiniteLengthNotAllowed(offset: off) : .invalidAdditionalInfo(info: info, offset: off))
        }
        if major == 0 {
            let val = try state.readArgument(info: info)
            if opts.requireSigned64BitIntegers && val > UInt64(Int64.max) {
                try state._throwCBOR(.integerOutOfRange(offset: off))
            }
            if opts.safe53BitIntegersOnly && val > 9_007_199_254_740_991 {
                try state._throwCBOR(.integerOutOfRange(offset: off))
            }
            return Int128(val)
        } else if major == 1 {
            let mag = try state.readArgument(info: info)
            if opts.requireSigned64BitIntegers && mag > UInt64(Int64.max) {
                try state._throwCBOR(.integerOutOfRange(offset: off))
            }
            if opts.safe53BitIntegersOnly && mag > 9_007_199_254_740_990 {
                try state._throwCBOR(.integerOutOfRange(offset: off))
            }
            return -1 - Int128(mag)
        }
        try state._throwCBOR(.typeMismatch(expected: "Int128", actual: "major \(major)", offset: off))
    }

    @inlinable @_lifetime(self: copy self) public mutating func decode(_ hint: UInt.Type) throws(CodingError.Decoding) -> UInt {
        UInt(truncatingIfNeeded: try state.decodeUnsigned64(max: UInt64(UInt.max)))
    }
    @inlinable @_lifetime(self: copy self) public mutating func decode(_ hint: UInt8.Type) throws(CodingError.Decoding) -> UInt8 {
        UInt8(truncatingIfNeeded: try state.decodeUnsigned64(max: UInt64(UInt8.max)))
    }
    @inlinable @_lifetime(self: copy self) public mutating func decode(_ hint: UInt16.Type) throws(CodingError.Decoding) -> UInt16 {
        UInt16(truncatingIfNeeded: try state.decodeUnsigned64(max: UInt64(UInt16.max)))
    }
    @inlinable @_lifetime(self: copy self) public mutating func decode(_ hint: UInt32.Type) throws(CodingError.Decoding) -> UInt32 {
        UInt32(truncatingIfNeeded: try state.decodeUnsigned64(max: UInt64(UInt32.max)))
    }
    @inlinable @_lifetime(self: copy self) public mutating func decode(_ hint: UInt64.Type) throws(CodingError.Decoding) -> UInt64 {
        try state.decodeUnsigned64(max: UInt64.max)
    }
    @inlinable @_lifetime(self: copy self) public mutating func decode(_ hint: UInt128.Type) throws(CodingError.Decoding) -> UInt128 {
        UInt128(try state.decodeUnsigned64(max: UInt64.max))
    }

    @inlinable @_lifetime(self: copy self) public mutating func decode(_ hint: Float.Type) throws(CodingError.Decoding) -> Float {
        Float(try state.decodeDoubleValue())
    }
    @inlinable @_lifetime(self: copy self) public mutating func decode(_ hint: Double.Type) throws(CodingError.Decoding) -> Double {
        try state.decodeDoubleValue()
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func decode(_: String.Type) throws(CodingError.Decoding) -> String {
        try state.decodeStringValue()
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeString<V: DecodingStringVisitor & ~Copyable & ~Escapable>(_ visitor: borrowing V) throws(CodingError.Decoding) -> V.DecodedValue {
        var indef: String? = nil
        let (start, count, isASCII) = try state.readTextStringBounds(indefiniteOut: &indef)
        if _slowPath(start < 0) {
            return try visitor.visitString(indef.unsafelyUnwrapped)
        }
        let slice = state.reader.bytes.extracting(unchecked: start..<(start &+ count))
        return try visitor.visitUTF8Bytes(UTF8Span(unchecked: Span<UInt8>(_bytes: slice), isKnownASCII: isASCII))
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeString<V: DecodingStringVisitor & ~Copyable>(_ visitor: borrowing V) throws(CodingError.Decoding) -> V.DecodedValue {
        var indef: String? = nil
        let (start, count, isASCII) = try state.readTextStringBounds(indefiniteOut: &indef)
        if _slowPath(start < 0) {
            return try visitor.visitString(indef.unsafelyUnwrapped)
        }
        let slice = state.reader.bytes.extracting(unchecked: start..<(start &+ count))
        return try visitor.visitUTF8Bytes(UTF8Span(unchecked: Span<UInt8>(_bytes: slice), isKnownASCII: isASCII))
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeNil() throws(CodingError.Decoding) -> Bool {
        let off = state.reader.readOffset
        guard _fastPath(off < state.reader.endOffset) else {
            try state._throwCBOR(.unexpectedEndOfInput(offset: off))
        }
        if state.reader.bytes._loadByteUnchecked(off) == 0xF6 {
            try state.consumeNodeBudget()
            state.reader.readOffset = off &+ 1
            return true
        }
        return false
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeOptional(_ closure: (inout Self) throws(CodingError.Decoding) -> Void) throws(CodingError.Decoding) {
        if try decodeNil() {
            return
        }
        try closure(&self)
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeBytes<V: DecodingBytesVisitor>(visitor: V) throws(CodingError.Decoding) -> V.DecodedValue {
        try _decodeBytesEscapable(visitor: visitor)
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _decodeBytesEscapable<V: DecodingBytesVisitor & ~Copyable & ~Escapable>(
        visitor: borrowing V
    ) throws(CodingError.Decoding) -> V.DecodedValue {
        let itemOff = state.reader.readOffset
        guard _fastPath(itemOff < state.reader.endOffset) else {
            try state._throwCBOR(.unexpectedEndOfInput(offset: itemOff))
        }
        let initial = state.reader.bytes._loadByteUnchecked(itemOff)
        let major = initial &>> 5
        if _fastPath(major == 2) {
            try state.consumeNodeBudget()
            state.reader.readOffset = itemOff &+ 1
            let info = initial & 0x1F
            if _slowPath(info == 31) {
                guard state.options.pointer.pointee.profile != .dagCBOR else {
                    try state._throwCBOR(.indefiniteLengthNotAllowed(offset: itemOff))
                }
                let assembled = try state._readIndefiniteByteStringSlow()
                return try visitor.visitBytes(assembled.span.bytes)
            }
            let len64 = try state.readArgument(info: info)
            let start = state.reader.readOffset
            guard _fastPath(len64 <= UInt64(state.reader.endOffset &- start)) else {
                try state._throwCBOR(.invalidLength(offset: itemOff))
            }
            let len = Int(len64)
            state.reader.readOffset = start &+ len
            let slice = state.reader.bytes.extracting(unchecked: start..<(start &+ len))
            return try visitor.visitBytes(slice)
        }
        if major == 4 && state.options.pointer.pointee.bytesCodingStrategy == .array {
            var bytes = [UInt8]()
            try decodeArray { arrayDecoder throws(CodingError.Decoding) in
                if let hint = arrayDecoder.sizeHint, hint > 0 { bytes.reserveCapacity(_cborCappedReservation(hint)) }
                try arrayDecoder.decodeEachElement { elementDecoder throws(CodingError.Decoding) in
                    bytes.append(try elementDecoder.decode(UInt8.self))
                }
            }
            return try visitor.visitBytes(bytes.span.bytes)
        }
        try state._throwCBOR(.typeMismatch(expected: "byte string (major 2)", actual: "major \(major)", offset: itemOff))
    }

    // MARK: - Tags

    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeTag<T: ~Copyable>(
        _ closure: (UInt64, inout Self) throws(CodingError.Decoding) -> T
    ) throws(CodingError.Decoding) -> T {
        let itemOff = state.reader.readOffset
        let opts = state.options.pointer.pointee
        guard _fastPath(state.depth < opts.maximumRecursionDepth) else {
            try state._throwCBOR(.depthLimitExceeded(offset: itemOff))
        }
        try state.consumeNodeBudget()
        let initial = try state.readInitialByte()
        let major = initial &>> 5
        guard _fastPath(major == 6) else {
            try state._throwCBOR(.typeMismatch(expected: "tag (major 6)", actual: "major \(major)", offset: itemOff))
        }
        let info = initial & 0x1F
        if _slowPath(info == 31) {
            try state._throwCBOR(opts.profile == .dagCBOR ? .indefiniteLengthNotAllowed(offset: itemOff) : .invalidAdditionalInfo(info: info, offset: itemOff))
        }
        let tag = try state.readArgument(info: info)
        switch opts.tagPolicy {
        case .any:
            break
        case .none:
            try state._throwCBOR(.disallowedTag(tag: tag, offset: itemOff))
        case .only(let allowed):
            guard tag == allowed else {
                try state._throwCBOR(.disallowedTag(tag: tag, offset: itemOff))
            }
        case .dagCBORLinkOnly:
            guard tag == 42 else {
                try state._throwCBOR(.disallowedTag(tag: tag, offset: itemOff))
            }
            // Enforce Tag 42 body is a definite major-2 byte string starting with 0x00 and len > 1.
            let bodyOff = state.reader.readOffset
            guard bodyOff < state.reader.endOffset else {
                try state._throwCBOR(.unexpectedEndOfInput(offset: bodyOff))
            }
            let b0 = state.reader.bytes._loadByteUnchecked(bodyOff)
            let bInfo = b0 & 0x1F
            guard (b0 &>> 5) == 2, bInfo != 31 else {
                try state._throwCBOR(.invalidTag42CID(offset: bodyOff))
            }
            var probeOff = bodyOff &+ 1
            let bLen64 = try state.reader.bytes.withUnsafeBytes { raw throws(CodingError.Decoding) -> UInt64 in
                let base = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
                do throws(CBORError) {
                    return try _CBORWireValidator.readArgument(
                        info: bInfo,
                        base: base,
                        offset: &probeOff,
                        end: state.reader.endOffset,
                        requireCanonical: true
                    )
                } catch {
                    try state._throwCBOR(error)
                }
            }
            guard bLen64 <= UInt64(state.reader.endOffset &- probeOff),
                  bLen64 > 1,
                  state.reader.bytes._loadByteUnchecked(probeOff) == 0x00 else {
                try state._throwCBOR(.invalidTag42CID(offset: bodyOff))
            }
        }
        state.depth &+= 1
        defer { state.depth &-= 1 }
        return try closure(tag, &self)
    }

    /// Zero-copy fast path for tagged byte strings (e.g. Tag 42 CID with `prefixByte: 0x00`).
    /// Passes the payload `RawSpan` (excluding `prefixByte`) directly to `body`.
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeTaggedBytes<T: ~Copyable>(
        expectedTag: UInt64,
        prefixByte: UInt8? = nil,
        _ body: (RawSpan) throws(CodingError.Decoding) -> T
    ) throws(CodingError.Decoding) -> T {
        let itemOff = state.reader.readOffset
        let opts = state.options.pointer.pointee
        guard _fastPath(state.depth < opts.maximumRecursionDepth) else {
            try state._throwCBOR(.depthLimitExceeded(offset: itemOff))
        }
        try state.consumeNodeBudget()
        let initial = try state.readInitialByte()
        let major = initial &>> 5
        guard _fastPath(major == 6) else {
            try state._throwCBOR(.typeMismatch(expected: "tag \(expectedTag)", actual: "major \(major)", offset: itemOff))
        }
        let info = initial & 0x1F
        if _slowPath(info == 31) {
            try state._throwCBOR(opts.profile == .dagCBOR ? .indefiniteLengthNotAllowed(offset: itemOff) : .invalidAdditionalInfo(info: info, offset: itemOff))
        }
        let tag = try state.readArgument(info: info)
        guard _fastPath(tag == expectedTag) else {
            try state._throwCBOR(.disallowedTag(tag: tag, offset: itemOff))
        }
        switch opts.tagPolicy {
        case .any: break
        case .none: try state._throwCBOR(.disallowedTag(tag: tag, offset: itemOff))
        case .only(let allowed):
            guard tag == allowed else { try state._throwCBOR(.disallowedTag(tag: tag, offset: itemOff)) }
        case .dagCBORLinkOnly:
            guard tag == 42 else { try state._throwCBOR(.disallowedTag(tag: tag, offset: itemOff)) }
        }

        let bodyOff = state.reader.readOffset
        try state.consumeNodeBudget()
        let bInitial = try state.readInitialByte()
        let bMajor = bInitial &>> 5
        guard _fastPath(bMajor == 2) else {
            if opts.tagPolicy == .dagCBORLinkOnly {
                try state._throwCBOR(.invalidTag42CID(offset: bodyOff))
            }
            try state._throwCBOR(.typeMismatch(expected: "byte string (major 2)", actual: "major \(bMajor)", offset: bodyOff))
        }
        let bInfo = bInitial & 0x1F
        if _slowPath(bInfo == 31) {
            try state._throwCBOR(opts.profile == .dagCBOR ? .indefiniteLengthNotAllowed(offset: bodyOff) : .invalidTag42CID(offset: bodyOff))
        }
        let len64 = try state.readArgument(info: bInfo)
        let payloadStart = state.reader.readOffset
        guard _fastPath(len64 <= UInt64(state.reader.endOffset &- payloadStart)) else {
            try state._throwCBOR(.invalidLength(offset: bodyOff))
        }
        let len = Int(len64)
        var sliceStart = payloadStart
        if let expectedPrefix = prefixByte {
            guard _fastPath(len > 1 && state.reader.bytes._loadByteUnchecked(payloadStart) == expectedPrefix) else {
                try state._throwCBOR(tag == 42 ? .invalidTag42CID(offset: bodyOff) : .typeMismatch(expected: "tagged bytes with prefix 0x\(String(expectedPrefix, radix: 16))", actual: "invalid prefix", offset: bodyOff))
            }
            sliceStart &+= 1
        } else if opts.tagPolicy == .dagCBORLinkOnly {
            guard _fastPath(len > 1 && state.reader.bytes._loadByteUnchecked(payloadStart) == 0x00) else {
                try state._throwCBOR(.invalidTag42CID(offset: bodyOff))
            }
        }
        let payloadEnd = payloadStart &+ len
        state.reader.readOffset = payloadEnd
        let slice = state.reader.bytes.extracting(unchecked: sliceStart..<payloadEnd)
        return try body(slice)
    }

    // MARK: - Raw CBOR Bytes, tryDecode, decodeAny, CBORPrimitive

    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _assembleMidContainerRawBytes(
        from bodyStart: Int,
        to bodyEnd: Int,
        actualCount: Int,
        omitStart: Int,
        omitEnd: Int
    ) -> [UInt8] {
        let omittedLen = (omitStart >= bodyStart && omitEnd > omitStart && omitEnd <= bodyEnd)
            ? (omitEnd &- omitStart)
            : 0
        let bodyLen = max(0, (bodyEnd &- bodyStart) &- omittedLen)
        let count = max(0, actualCount)
        let hdrLen = CBORDirectEncoder._headerByteLength(for: UInt64(bitPattern: Int64(count)))
        let out = [UInt8](unsafeUninitializedCapacity: hdrLen &+ bodyLen) { dst, initialized in
            let rawPtr = UnsafeMutableRawPointer(dst.baseAddress!)
            CBORDirectEncoder._writeHeaderAt(rawPtr, major: 5, argument: UInt64(bitPattern: Int64(count)))
            if bodyLen > 0 {
                if omittedLen > 0 {
                    let prefixLen = omitStart &- bodyStart
                    let suffixLen = bodyEnd &- omitEnd
                    if prefixLen > 0 {
                        self.state.reader.bytes.extracting(unchecked: bodyStart..<omitStart).withUnsafeBytes { src in
                            if let s = src.baseAddress {
                                rawPtr.advanced(by: hdrLen).copyMemory(from: s, byteCount: prefixLen)
                            }
                        }
                    }
                    if suffixLen > 0 {
                        self.state.reader.bytes.extracting(unchecked: omitEnd..<bodyEnd).withUnsafeBytes { src in
                            if let s = src.baseAddress {
                                rawPtr.advanced(by: hdrLen &+ prefixLen).copyMemory(from: s, byteCount: suffixLen)
                            }
                        }
                    }
                } else {
                    self.state.reader.bytes.extracting(unchecked: bodyStart..<bodyEnd).withUnsafeBytes { src in
                        if let s = src.baseAddress {
                            rawPtr.advanced(by: hdrLen).copyMemory(from: s, byteCount: bodyLen)
                        }
                    }
                }
            }
            initialized = hdrLen &+ bodyLen
        }
        _ = out.count
        return out
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func withRawCBORBytes<T: ~Copyable>(
        _ body: (Span<UInt8>) throws(CodingError.Decoding) -> T
    ) throws(CodingError.Decoding) -> T {
        if midContainer {
            if containerStartOffset >= 0 && midRemainingPairs >= 0 && state.reader.readOffset == midMapBodyStart && peekedMatchOffset < 0 {
                let start = containerStartOffset
                state.reader.readOffset = start
                state.depth &-= 1
                try state.validateAndSkipValue()
                state.depth &+= 1
                let end = state.reader.readOffset
                let rawSpan = state.reader.bytes.extracting(unchecked: start..<end)
                return try body(Span<UInt8>(_bytes: rawSpan))
            }
            // Partially consumed, indefinite, or peeked-field-skipped midContainer:
            // validate remaining pairs without consuming outer 0xFF or altering outer depth,
            // and assemble a definite canonical map excluding any skipped peeked field.
            let bodyStart = state.reader.readOffset
            let savedOmitStart = self.peekedMatchOffset
            let savedOmitEnd = self.peekedJumpOffset
            var dummyStruct = try StructDecoder(
                parserState: self.state,
                midContainer: true,
                containerStartOffset: -1,
                midRemainingPairs: self.midRemainingPairs,
                peekedMatchOffset: self.peekedMatchOffset,
                peekedJumpOffset: self.peekedJumpOffset,
                midPrevKeyStart: self.midPrevKeyStart,
                midPrevKeyLen: self.midPrevKeyLen,
                midSawNonASCIIKey: self.midSawNonASCIIKey,
                midMapBodyStart: self.midMapBodyStart,
                midEntryCount: self.midEntryCount
            )
            try dummyStruct._finish(consumeIndefiniteBreak: false, decrementDepth: false)
            self.state.copyRelevantState(from: dummyStruct.innerParser.state)
            let bodyEnd = self.state.reader.readOffset
            let actualCount = dummyStruct.fieldsConsumed &- self.midEntryCount
            let assembled = _assembleMidContainerRawBytes(
                from: bodyStart,
                to: bodyEnd,
                actualCount: actualCount,
                omitStart: savedOmitStart,
                omitEnd: savedOmitEnd
            )
            return try body(assembled.span)
        }
        let start = state.reader.readOffset
        try state.validateAndSkipValue()
        let end = state.reader.readOffset
        let rawSpan = state.reader.bytes.extracting(unchecked: start..<end)
        return try body(Span<UInt8>(_bytes: rawSpan))
    }

    @inlinable
    @_optimize(size)
    @_lifetime(self: copy self)
    public mutating func tryDecode<T: ~Copyable>(
        _ closure: (inout Self) throws(CodingError.Decoding) -> T
    ) -> Result<T, CodingError.Decoding> {
        let savedOffset = state.reader.readOffset
        let savedDepth = state.depth
        let savedNodes = state.nodesRemaining
        let savedMid = midContainer
        let savedContainerStart = containerStartOffset
        let savedMidRemaining = midRemainingPairs
        let savedPeekMatch = peekedMatchOffset
        let savedPeekJump = peekedJumpOffset
        let savedPathCount = state._codingPathCount
        let savedTopEntry = state._topCodingPathEntry
        do {
            return .success(try closure(&self))
        } catch {
            state.reader.readOffset = savedOffset
            state.depth = savedDepth
            state.nodesRemaining = savedNodes
            midContainer = savedMid
            containerStartOffset = savedContainerStart
            midRemainingPairs = savedMidRemaining
            peekedMatchOffset = savedPeekMatch
            peekedJumpOffset = savedPeekJump
            state._restoreCodingPath(count: savedPathCount, topEntry: savedTopEntry)
            return .failure(error)
        }
    }

    public var supportsDecodeAny: Bool { true }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeAny<V: CBORDecodingVisitor & ~Copyable & ~Escapable>(
        _ visitor: borrowing V
    ) throws(CodingError.Decoding) -> V.DecodedValue {
        if midContainer {
            return try decodeStruct { dictDecoder throws(CodingError.Decoding) in
                try visitor.visit(decoder: &dictDecoder)
            }
        }
        let off = state.reader.readOffset
        guard _fastPath(off < state.reader.endOffset) else {
            try state._throwCBOR(.unexpectedEndOfInput(offset: off))
        }
        let initial = state.reader.bytes._loadByteUnchecked(off)
        let major = initial &>> 5
        let info = initial & 0x1F
        let opts = state.options.pointer.pointee

        switch major {
        case 0:
            let val = try decode(UInt64.self)
            return try visitor.visit(val)
        case 1:
            try state.consumeNodeBudget()
            state.reader.readOffset = off &+ 1
            if _slowPath(info == 31) {
                try state._throwCBOR(opts.profile == .dagCBOR ? .indefiniteLengthNotAllowed(offset: off) : .invalidAdditionalInfo(info: info, offset: off))
            }
            let mag = try state.readArgument(info: info)
            if opts.requireSigned64BitIntegers && mag > UInt64(Int64.max) {
                try state._throwCBOR(.integerOutOfRange(offset: off))
            }
            if opts.safe53BitIntegersOnly && mag > 9_007_199_254_740_990 {
                try state._throwCBOR(.integerOutOfRange(offset: off))
            }
            if mag <= UInt64(Int64.max) {
                return try visitor.visit(Int64(bitPattern: ~mag))
            }
            return try visitor.visit(-1 - Int128(mag))
        case 2:
            return try _decodeBytesEscapable(visitor: visitor)
        case 3:
            return try decodeString(visitor)
        case 4:
            return try decodeArray { arrDecoder throws(CodingError.Decoding) in
                try visitor.visit(decoder: &arrDecoder)
            }
        case 5:
            return try decodeStruct { dictDecoder throws(CodingError.Decoding) in
                try visitor.visit(decoder: &dictDecoder)
            }
        case 6:
            return try decodeTag { tag, inner throws(CodingError.Decoding) in
                try visitor.visitTag(tag, decoder: &inner)
            }
        case 7:
            switch info {
            case 20:
                try state.consumeNodeBudget()
                state.reader.readOffset = off &+ 1
                return try visitor.visit(false)
            case 21:
                try state.consumeNodeBudget()
                state.reader.readOffset = off &+ 1
                return try visitor.visit(true)
            case 22:
                try state.consumeNodeBudget()
                state.reader.readOffset = off &+ 1
                return try visitor.visitNone()
            case 23:
                guard opts.profile != .dagCBOR else {
                    try state._throwCBOR(.invalidSimpleValue(value: 23, offset: off))
                }
                try state.consumeNodeBudget()
                state.reader.readOffset = off &+ 1
                return try visitor.visitUndefined()
            case 24:
                guard opts.profile != .dagCBOR else {
                    try state._throwCBOR(.floatNotAllowed(offset: off))
                }
                try state.consumeNodeBudget()
                state.reader.readOffset = off &+ 1
                guard state.reader.readOffset < state.reader.endOffset else {
                    try state._throwCBOR(.unexpectedEndOfInput(offset: state.reader.readOffset))
                }
                let s = state.reader.bytes._loadByteUnchecked(state.reader.readOffset)
                guard s >= 32 else { try state._throwCBOR(.invalidSimpleValue(value: s, offset: off)) }
                state.reader.readOffset &+= 1
                return try visitor.visitSimple(s)
            case 25, 26, 27:
                let d = try decode(Double.self)
                return try visitor.visit(d)
            case 31:
                try state._throwCBOR(.unexpectedBreak(offset: off))
            default:
                guard opts.profile != .dagCBOR else {
                    try state._throwCBOR(.floatNotAllowed(offset: off))
                }
                guard info < 20 else {
                    try state._throwCBOR(.invalidAdditionalInfo(info: info, offset: off))
                }
                try state.consumeNodeBudget()
                state.reader.readOffset = off &+ 1
                return try visitor.visitSimple(info)
            }
        default:
            try state._throwCBOR(.invalidAdditionalInfo(info: info, offset: off))
        }
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeAny<V: CommonDecodingVisitor>(_ visitor: V) throws(CodingError.Decoding) -> V.DecodedValue {
        return try decodeAny(_CBORCommonDecodingBridgeVisitor(inner: visitor))
    }

    @_optimize(size)
    @_lifetime(self: copy self)
    public mutating func decodeCBORPrimitive() throws(CodingError.Decoding) -> CBORPrimitive {
        let off = state.reader.readOffset
        guard _fastPath(off < state.reader.endOffset) else {
            try state._throwCBOR(.unexpectedEndOfInput(offset: off))
        }
        let initial = state.reader.bytes._loadByteUnchecked(off)
        let major = initial &>> 5
        let info = initial & 0x1F
        let opts = state.options.pointer.pointee

        switch major {
        case 0:
            return .unsigned(try decode(UInt64.self))
        case 1:
            try state.consumeNodeBudget()
            state.reader.readOffset = off &+ 1
            if _slowPath(info == 31) {
                try state._throwCBOR(opts.profile == .dagCBOR ? .indefiniteLengthNotAllowed(offset: off) : .invalidAdditionalInfo(info: info, offset: off))
            }
            let mag = try state.readArgument(info: info)
            if opts.requireSigned64BitIntegers && mag > UInt64(Int64.max) {
                try state._throwCBOR(.integerOutOfRange(offset: off))
            }
            if opts.safe53BitIntegersOnly && mag > 9_007_199_254_740_990 {
                try state._throwCBOR(.integerOutOfRange(offset: off))
            }
            return .negative(mag)
        case 2:
            struct BytesCollect: DecodingBytesVisitor {
                typealias DecodedValue = [UInt8]
                func visitBytes(_ span: RawSpan) throws(CodingError.Decoding) -> [UInt8] {
                    span.withUnsafeBytes { Array($0) }
                }
                func visitBytes(_ array: [UInt8]) throws(CodingError.Decoding) -> [UInt8] { array }
            }
            return .byteString(try decodeBytes(visitor: BytesCollect()))
        case 3:
            return .textString(try decode(String.self))
        case 4:
            var elements = [CBORPrimitive]()
            try decodeArray { arr throws(CodingError.Decoding) in
                if let hint = arr.sizeHint, hint > 0 { elements.reserveCapacity(_cborCappedReservation(hint)) }
                try arr.decodeEachElement { el throws(CodingError.Decoding) in
                    elements.append(try el.decodeCBORPrimitive())
                }
            }
            return .array(elements)
        case 5:
            var pairs = [(key: CBORPrimitive, value: CBORPrimitive)]()
            try decodeStruct { mapDec throws(CodingError.Decoding) in
                if let hint = mapDec.sizeHint, hint > 0 { pairs.reserveCapacity(_cborCappedReservation(hint)) }
                try mapDec.decodeEachKey { keyDec throws(CodingError.Decoding) in
                    let k = try keyDec.decodeCBORPrimitive()
                    pairs.append((key: k, value: .null))
                } andValue: { valDec throws(CodingError.Decoding) in
                    let v = try valDec.decodeCBORPrimitive()
                    pairs[pairs.count &- 1].value = v
                }
            }
            return .map(pairs)
        case 6:
            return try decodeTag { tag, inner throws(CodingError.Decoding) in
                .tagged(tag: tag, value: try inner.decodeCBORPrimitive())
            }
        case 7:
            switch info {
            case 20:
                try state.consumeNodeBudget(); state.reader.readOffset = off &+ 1; return .bool(false)
            case 21:
                try state.consumeNodeBudget(); state.reader.readOffset = off &+ 1; return .bool(true)
            case 22:
                try state.consumeNodeBudget(); state.reader.readOffset = off &+ 1; return .null
            case 23:
                guard opts.profile != .dagCBOR else { try state._throwCBOR(.invalidSimpleValue(value: 23, offset: off)) }
                try state.consumeNodeBudget(); state.reader.readOffset = off &+ 1; return .undefined
            case 24:
                guard opts.profile != .dagCBOR else { try state._throwCBOR(.floatNotAllowed(offset: off)) }
                try state.consumeNodeBudget(); state.reader.readOffset = off &+ 1
                guard state.reader.readOffset < state.reader.endOffset else { try state._throwCBOR(.unexpectedEndOfInput(offset: state.reader.readOffset)) }
                let s = state.reader.bytes._loadByteUnchecked(state.reader.readOffset)
                guard s >= 32 else { try state._throwCBOR(.invalidSimpleValue(value: s, offset: off)) }
                state.reader.readOffset &+= 1
                return .simple(s)
            case 25, 26, 27:
                return .float(try decode(Double.self))
            case 31:
                try state._throwCBOR(.unexpectedBreak(offset: off))
            default:
                guard opts.profile != .dagCBOR else { try state._throwCBOR(.floatNotAllowed(offset: off)) }
                guard info < 20 else { try state._throwCBOR(.invalidAdditionalInfo(info: info, offset: off)) }
                try state.consumeNodeBudget(); state.reader.readOffset = off &+ 1
                return .simple(info)
            }
        default:
            try state._throwCBOR(.invalidAdditionalInfo(info: info, offset: off))
        }
    }

    // MARK: - Protocol Disambiguation Overloads

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func decode<T: CBORDecodable & ~Copyable>(_ type: T.Type) throws(CodingError.Decoding) -> T {
        try T.decode(from: &self)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func decode<T: CBORDecodable & CommonDecodable & ~Copyable>(_ type: T.Type) throws(CodingError.Decoding) -> T {
        @_transparent func asCBOR<TAsCBOR: CBORDecodable & ~Copyable>(_ t: TAsCBOR.Type) throws(CodingError.Decoding) -> TAsCBOR {
            try TAsCBOR.decode(from: &self)
        }
        return try asCBOR(type)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func decode<T: CommonDecodable & ~Copyable>(_ t: T.Type) throws(CodingError.Decoding) -> T {
        try T.decode(from: &self)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func decode<T: CommonDecodable>(_ t: T.Type) throws(CodingError.Decoding) -> T where T: Copyable {
        try T.decode(from: &self)
    }

#if !hasFeature(Embedded)
    @_disfavoredOverload
    @_optimize(size)
    @_lifetime(self: copy self)
    public mutating func decode<T: Decodable>(_ t: T.Type) throws(CodingError.Decoding) -> T {
        let primitive = try self.decodeCBORPrimitive()
        let adaptor = AdaptorDecoder(
            value: primitive,
            decoderContext: CBORPrimitive.DecoderContext(userInfo: [:], options: state.options.pointer.pointee),
            codingPath: self.codingPath.toCodingKeys()
        )
        do {
            return try T(from: adaptor)
        } catch {
            throw CodingError.Decoding.wrapping(error, at: self.codingPath)
        }
    }
#endif
}

// MARK: - Protocol Extensions on Nested Decoders

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
@usableFromInline
internal struct _CBORCommonDecodingBridgeVisitor<Inner: CommonDecodingVisitor>: CBORDecodingVisitor {
    @usableFromInline var inner: Inner
    @usableFromInline typealias DecodedValue = Inner.DecodedValue
    @inlinable internal init(inner: Inner) { self.inner = inner }
    @inlinable internal func visit(_ bool: Bool) throws(CodingError.Decoding) -> DecodedValue { try inner.visit(bool) }
    @inlinable internal func visit(_ integer: Int) throws(CodingError.Decoding) -> DecodedValue { try inner.visit(integer) }
    @inlinable internal func visit(_ integer: Int8) throws(CodingError.Decoding) -> DecodedValue { try inner.visit(integer) }
    @inlinable internal func visit(_ integer: Int16) throws(CodingError.Decoding) -> DecodedValue { try inner.visit(integer) }
    @inlinable internal func visit(_ integer: Int32) throws(CodingError.Decoding) -> DecodedValue { try inner.visit(integer) }
    @inlinable internal func visit(_ integer: Int64) throws(CodingError.Decoding) -> DecodedValue { try inner.visit(integer) }
    @inlinable internal func visit(_ integer: Int128) throws(CodingError.Decoding) -> DecodedValue { try inner.visit(integer) }
    @inlinable internal func visit(_ integer: UInt) throws(CodingError.Decoding) -> DecodedValue { try inner.visit(integer) }
    @inlinable internal func visit(_ integer: UInt8) throws(CodingError.Decoding) -> DecodedValue { try inner.visit(integer) }
    @inlinable internal func visit(_ integer: UInt16) throws(CodingError.Decoding) -> DecodedValue { try inner.visit(integer) }
    @inlinable internal func visit(_ integer: UInt32) throws(CodingError.Decoding) -> DecodedValue { try inner.visit(integer) }
    @inlinable internal func visit(_ integer: UInt64) throws(CodingError.Decoding) -> DecodedValue { try inner.visit(integer) }
    @inlinable internal func visit(_ integer: UInt128) throws(CodingError.Decoding) -> DecodedValue { try inner.visit(integer) }
    @inlinable internal func visit(_ double: Double) throws(CodingError.Decoding) -> DecodedValue { try inner.visit(double) }
    @inlinable internal func visit(_ float: Float) throws(CodingError.Decoding) -> DecodedValue { try inner.visit(float) }
    @inlinable internal func visitUTF8Bytes(_ buffer: UTF8Span) throws(CodingError.Decoding) -> DecodedValue { try inner.visitUTF8Bytes(buffer) }
    @inlinable internal func visitString(_ string: String) throws(CodingError.Decoding) -> DecodedValue { try inner.visitString(string) }
    @inlinable internal func visitBytes(_ span: RawSpan) throws(CodingError.Decoding) -> DecodedValue { try inner.visitBytes(span) }
    @inlinable internal func visitBytes(_ array: [UInt8]) throws(CodingError.Decoding) -> DecodedValue { try inner.visitBytes(array) }
    @inlinable internal func visitNone() throws(CodingError.Decoding) -> DecodedValue { try inner.visitNone() }
    @inlinable internal func visit(decoder: inout some CBORDictionaryDecoder & ~Escapable) throws(CodingError.Decoding) -> DecodedValue {
        try inner.visit(decoder: &decoder)
    }
    @inlinable internal func visit(decoder: inout some CBORArrayDecoder & ~Escapable) throws(CodingError.Decoding) -> DecodedValue {
        try inner.visit(decoder: &decoder)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension CBORParserDecoder.FieldDecoder: CommonFieldDecoder {}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension CBORParserDecoder.ArrayDecoder: CommonArrayDecoder {}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension CBORParserDecoder.DictionaryDecoder: CommonStructDecoder, CommonDictionaryDecoder {
    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeEachKey(
        _ keyDecodingClosure: (inout KeyDecoder) throws(CodingError.Decoding) -> Void,
        andValue valueDecoderClosure: (inout ValueDecoder) throws(CodingError.Decoding) -> Void
    ) throws(CodingError.Decoding) {
        while try _hasNextPair() {
            if innerParser.state.options.pointer.pointee.profile == .dagCBOR {
                // In DAG-CBOR, keys must be text strings in strictly canonical order.
                let savedOff = innerParser.state.reader.readOffset
                var indef: String? = nil
                let (kStart, kCount, _) = try _readAndValidateDAGKey(indefiniteOut: &indef)
                innerParser.state.reader.readOffset = savedOff
                // Restore node budget since keyDecodingClosure will re-read the key.
                innerParser.state.nodesRemaining &+= 1
                let preKey = savedOff
                try keyDecodingClosure(&innerParser)
                if _slowPath(innerParser.state.reader.readOffset == preKey) {
                    try innerParser.state.skipValue()
                }
                if kStart >= 0 {
                    innerParser.state._setTopDictionaryKey(start: kStart, end: kStart &+ kCount)
                }
            } else {
                let preKey = innerParser.state.reader.readOffset
                try keyDecodingClosure(&innerParser)
                if _slowPath(innerParser.state.reader.readOffset == preKey) {
                    try innerParser.state.skipValue()
                }
            }
            let preVal = innerParser.state.reader.readOffset
            try valueDecoderClosure(&innerParser)
            if _slowPath(innerParser.state.reader.readOffset == preVal) {
                try innerParser.state.skipValue()
            }
            if remainingPairs > 0 { remainingPairs &-= 1 }
            entryCount &+= 1
            fieldsConsumed &+= 1
        }
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func decodeKey(
        _ keyDecodingClosure: (inout KeyDecoder) throws(CodingError.Decoding) -> Void,
        andValue valueDecoderClosure: (inout ValueDecoder) throws(CodingError.Decoding) -> Void
    ) throws(CodingError.Decoding) -> Bool {
        guard try _hasNextPair() else { return false }
        if innerParser.state.options.pointer.pointee.profile == .dagCBOR {
            let savedOff = innerParser.state.reader.readOffset
            var indef: String? = nil
            let (kStart, kCount, _) = try _readAndValidateDAGKey(indefiniteOut: &indef)
            innerParser.state.reader.readOffset = savedOff
            innerParser.state.nodesRemaining &+= 1
            let preKey = savedOff
            try keyDecodingClosure(&innerParser)
            if _slowPath(innerParser.state.reader.readOffset == preKey) {
                try innerParser.state.skipValue()
            }
            if kStart >= 0 {
                innerParser.state._setTopDictionaryKey(start: kStart, end: kStart &+ kCount)
            }
        } else {
            let preKey = innerParser.state.reader.readOffset
            try keyDecodingClosure(&innerParser)
            if _slowPath(innerParser.state.reader.readOffset == preKey) {
                try innerParser.state.skipValue()
            }
        }
        let preVal = innerParser.state.reader.readOffset
        try valueDecoderClosure(&innerParser)
        if _slowPath(innerParser.state.reader.readOffset == preVal) {
            try innerParser.state.skipValue()
        }
        if remainingPairs > 0 { remainingPairs &-= 1 }
        entryCount &+= 1
        fieldsConsumed &+= 1
        return true
    }
}
