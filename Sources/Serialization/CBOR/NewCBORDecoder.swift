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

// MARK: - NewCBORDecoder Top-Level Entry Points

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension NewCBORDecoder {
    @usableFromInline
    @inline(never)
    @_lifetime(copy bytes, copy options)
    internal static func _makeRootDecoder(
        bytes: RawSpan,
        options: _Borrow<Options>,
        pathStorage: UnsafeMutablePointer<_DecoderCodingPathStorage>
    ) -> CBORParserDecoder {
        let state = CBORParserDecoder.ParserState(
            bytes: bytes,
            options: options,
            pathStorage: pathStorage
        )
        return CBORParserDecoder(state: state)
    }

    @inlinable
    public func decode<T: CBORDecodable & ~Copyable>(
        _ type: T.Type,
        from bytes: RawSpan
    ) throws(CodingError.Decoding) -> T {
        let pathOwner = _DecoderCodingPathOwner.acquire()
        defer { pathOwner._endScope() }
        var inner = Self._makeRootDecoder(bytes: bytes, options: self.options&, pathStorage: pathOwner.ptr)
        let result = try inner.decode(type)
        try inner._finishDecode()
        return result
    }

    @inlinable
    public func decode<T: CBORDecodable & CommonDecodable & ~Copyable>(
        _ type: T.Type,
        from bytes: RawSpan
    ) throws(CodingError.Decoding) -> T {
        @_transparent func asCBOR<TAsCBOR: CBORDecodable & ~Copyable>(_ t: TAsCBOR.Type) throws(CodingError.Decoding) -> TAsCBOR {
            try self.decode(t, from: bytes)
        }
        return try asCBOR(type)
    }

    @_disfavoredOverload
    @inlinable
    public func decode<T: CommonDecodable>(
        _ type: T.Type,
        from bytes: RawSpan
    ) throws(CodingError.Decoding) -> T {
        let pathOwner = _DecoderCodingPathOwner.acquire()
        defer { pathOwner._endScope() }
        var inner = Self._makeRootDecoder(bytes: bytes, options: self.options&, pathStorage: pathOwner.ptr)
        let result = try T.decode(from: &inner)
        try inner._finishDecode()
        return result
    }

#if !hasFeature(Embedded)
    @_disfavoredOverload
    @inlinable
    public func decode<T: Decodable>(
        _ type: T.Type,
        from bytes: RawSpan
    ) throws(CodingError.Decoding) -> T {
        let pathOwner = _DecoderCodingPathOwner.acquire()
        defer { pathOwner._endScope() }
        var inner = Self._makeRootDecoder(bytes: bytes, options: self.options&, pathStorage: pathOwner.ptr)
        let result = try inner.decode(type)
        try inner._finishDecode()
        return result
    }
#endif

    /// Decodes a prefix CBOR item from `bytes` (even if `options.allowTrailingBytes == false`)
    /// and returns `(value, bytesConsumed)`. Useful for concatenated CBOR frames.
    @inlinable
    public func decodePrefix<T: CBORDecodable>(
        _ type: T.Type,
        from bytes: RawSpan
    ) throws(CodingError.Decoding) -> (value: T, bytesConsumed: Int) {
        var localOptions = self.options
        localOptions.allowTrailingBytes = true
        let pathOwner = _DecoderCodingPathOwner.acquire()
        defer { pathOwner._endScope() }
        var inner = Self._makeRootDecoder(bytes: bytes, options: localOptions&, pathStorage: pathOwner.ptr)
        let result = try inner.decode(type)
        return (result, inner.bytesConsumed)
    }

    /// Opens a `CBORParserDecoder` directly over `bytes` for multi-object stream frames
    /// (such as 2-object ATProto WebSocket relay frames).
    @inlinable
    public func withDecoder<T: ~Copyable>(
        from bytes: RawSpan,
        _ body: (inout CBORParserDecoder) throws(CodingError.Decoding) -> T
    ) throws(CodingError.Decoding) -> T {
        let pathOwner = _DecoderCodingPathOwner.acquire()
        defer { pathOwner._endScope() }
        var inner = Self._makeRootDecoder(bytes: bytes, options: self.options&, pathStorage: pathOwner.ptr)
        let result = try body(&inner)
        try inner._finishDecode()
        return result
    }

    /// Validates a complete CBOR / DAG-CBOR item in `bytes` and returns the number of bytes consumed.
    /// No heap allocation happens when every map key is ASCII and nesting stays within 30 levels;
    /// a DAG-CBOR map with a non-ASCII key adds one allocating pass that compares keys for
    /// Unicode canonical equivalence.
    @inline(never)
    public static func validateDAGCBOR(
        _ bytes: RawSpan,
        options: Options = .dagCBOR
    ) throws(CodingError.Decoding) -> Int {
        guard !bytes.isEmpty else {
            throw CBORError.unexpectedEndOfInput(offset: 0).at(.init([]))
        }
        return try bytes.withUnsafeBytes { rawBuf throws(CodingError.Decoding) in
            guard let basePtr = rawBuf.baseAddress else {
                throw CBORError.unexpectedEndOfInput(offset: 0).at(.init([]))
            }
            let base = basePtr.assumingMemoryBound(to: UInt8.self)
            var nodesRemaining = options.maximumNodeCount
            let endOffset: Int
            do throws(CBORError) {
                endOffset = try _CBORWireValidator.validateAndSkipItem(
                    base: base,
                    start: 0,
                    end: rawBuf.count,
                    initialDepth: 0,
                    nodesRemaining: &nodesRemaining,
                    options: options,
                    allowSkippedFiniteFloat64: options.allowFiniteFloat64InSkippedFields
                )
                if !options.allowTrailingBytes && endOffset != rawBuf.count {
                    throw CBORError.trailingBytes(offset: endOffset)
                }
            } catch {
                throw error.at(.init([]))
            }
            return endOffset
        }
    }
}

// MARK: - Register-Resident Wire Primitives & Iterative Validator

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
@usableFromInline
internal enum _CBORWireValidator {
    @usableFromInline
    @inline(__always)
    internal static func loadBE16(_ base: UnsafePointer<UInt8>, at offset: Int) -> UInt16 {
        #if _endian(little)
        return UnsafeRawPointer(base.advanced(by: offset)).loadUnaligned(as: UInt16.self).byteSwapped
        #else
        return UnsafeRawPointer(base.advanced(by: offset)).loadUnaligned(as: UInt16.self)
        #endif
    }

    @usableFromInline
    @inline(__always)
    internal static func loadBE32(_ base: UnsafePointer<UInt8>, at offset: Int) -> UInt32 {
        #if _endian(little)
        return UnsafeRawPointer(base.advanced(by: offset)).loadUnaligned(as: UInt32.self).byteSwapped
        #else
        return UnsafeRawPointer(base.advanced(by: offset)).loadUnaligned(as: UInt32.self)
        #endif
    }

    @usableFromInline
    @inline(__always)
    internal static func loadBE64(_ base: UnsafePointer<UInt8>, at offset: Int) -> UInt64 {
        #if _endian(little)
        return UnsafeRawPointer(base.advanced(by: offset)).loadUnaligned(as: UInt64.self).byteSwapped
        #else
        return UnsafeRawPointer(base.advanced(by: offset)).loadUnaligned(as: UInt64.self)
        #endif
    }

    @usableFromInline
    @inline(__always)
    internal static func decodeFloat16(_ bits: UInt16) -> Double {
        let sign = UInt32(bits & 0x8000) &<< 16
        let exp = UInt32((bits &>> 10) & 0x1F)
        let mant = UInt32(bits & 0x03FF)
        if exp == 0 {
            if mant == 0 {
                return Double(Float(bitPattern: sign))
            }
            var m = mant
            var e: UInt32 = 113 // 127 - 14
            while (m & 0x0400) == 0 {
                m &<<= 1
                e &-= 1
            }
            return Double(Float(bitPattern: sign | (e &<< 23) | ((m & 0x03FF) &<< 13)))
        }
        if exp == 31 {
            return Double(Float(bitPattern: sign | 0x7F80_0000 | (mant &<< 13)))
        }
        return Double(Float(bitPattern: sign | ((exp &+ 112) &<< 23) | (mant &<< 13)))
    }

    /// Reads an unsigned CBOR argument for `info` (already extracted as `initialByte & 0x1F`,
    /// where `offset` points to the byte immediately following `initialByte`).
    @usableFromInline
    @inline(__always)
    internal static func readArgument(
        info: UInt8,
        base: UnsafePointer<UInt8>,
        offset: inout Int,
        end: Int,
        requireCanonical: Bool
    ) throws(CBORError) -> UInt64 {
        if _fastPath(info < 24) {
            return UInt64(info)
        }
        let itemOffset = offset &- 1
        switch info {
        case 24:
            guard _fastPath(offset < end) else {
                throw .unexpectedEndOfInput(offset: offset)
            }
            let val = base[offset]
            if requireCanonical && val < 24 {
                throw .nonCanonicalInteger(offset: itemOffset)
            }
            offset &+= 1
            return UInt64(val)
        case 25:
            guard _fastPath(end &- offset >= 2) else {
                throw .unexpectedEndOfInput(offset: offset)
            }
            let val = loadBE16(base, at: offset)
            if requireCanonical && val <= UInt16(UInt8.max) {
                throw .nonCanonicalInteger(offset: itemOffset)
            }
            offset &+= 2
            return UInt64(val)
        case 26:
            guard _fastPath(end &- offset >= 4) else {
                throw .unexpectedEndOfInput(offset: offset)
            }
            let val = loadBE32(base, at: offset)
            if requireCanonical && val <= UInt32(UInt16.max) {
                throw .nonCanonicalInteger(offset: itemOffset)
            }
            offset &+= 4
            return UInt64(val)
        case 27:
            guard _fastPath(end &- offset >= 8) else {
                throw .unexpectedEndOfInput(offset: offset)
            }
            let val = loadBE64(base, at: offset)
            if requireCanonical && val <= UInt64(UInt32.max) {
                throw .nonCanonicalInteger(offset: itemOffset)
            }
            offset &+= 8
            return val
        default:
            throw .invalidAdditionalInfo(info: info, offset: itemOffset)
        }
    }

    /// Validates UTF-8 over `base[start..<end]` using SIMD16 ASCII fast-skip and cold scalar RFC 3629
    /// verification when non-ASCII bytes appear. Returns `(valid: Bool, isASCII: Bool)`.
    @inlinable
    @inline(__always)
    internal static func validateUTF8(
        base: UnsafePointer<UInt8>,
        start: Int,
        end: Int
    ) -> (valid: Bool, isASCII: Bool) {
        var i = start
        #if !SERIALIZATION_SCALAR_EMBEDDED && !(hasFeature(Embedded) && !(arch(arm64) || arch(x86_64)))
        while i &+ 16 <= end {
            let v = UnsafeRawPointer(base.advanced(by: i)).loadUnaligned(as: SIMD16<UInt8>.self)
            let m = unsafeBitCast(v, to: SIMD2<UInt64>.self)
            if _fastPath(((m[0] | m[1]) & 0x8080_8080_8080_8080) == 0) {
                i &+= 16
                continue
            }
            break
        }
        #endif
        #if _endian(little)
        if i &+ 8 <= end {
            let w = UnsafeRawPointer(base.advanced(by: i)).loadUnaligned(as: UInt64.self)
            if _fastPath((w & 0x8080_8080_8080_8080) == 0) {
                i &+= 8
            }
        }
        #endif
        while i < end {
            let b0 = base[i]
            if _fastPath(b0 < 0x80) {
                i &+= 1
                #if !SERIALIZATION_SCALAR_EMBEDDED && !(hasFeature(Embedded) && !(arch(arm64) || arch(x86_64)))
                while i &+ 16 <= end {
                    let v = UnsafeRawPointer(base.advanced(by: i)).loadUnaligned(as: SIMD16<UInt8>.self)
                    let m = unsafeBitCast(v, to: SIMD2<UInt64>.self)
                    if _fastPath(((m[0] | m[1]) & 0x8080_8080_8080_8080) == 0) {
                        i &+= 16
                        continue
                    }
                    break
                }
                #endif
                continue
            }
            return (_validateUTF8NonASCIISlow(base: base, start: i, end: end), false)
        }
        return (true, true)
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    internal static func _validateUTF8NonASCIISlow(
        base: UnsafePointer<UInt8>,
        start: Int,
        end: Int
    ) -> Bool {
        var i = start
        while i < end {
            let b0 = base[i]
            if b0 < 0x80 {
                i &+= 1
                #if !SERIALIZATION_SCALAR_EMBEDDED && !(hasFeature(Embedded) && !(arch(arm64) || arch(x86_64)))
                while i &+ 16 <= end {
                    let v = UnsafeRawPointer(base.advanced(by: i)).loadUnaligned(as: SIMD16<UInt8>.self)
                    let m = unsafeBitCast(v, to: SIMD2<UInt64>.self)
                    if ((m[0] | m[1]) & 0x8080_8080_8080_8080) == 0 {
                        i &+= 16
                        continue
                    }
                    break
                }
                #endif
            } else if b0 >= 0xC2 && b0 <= 0xDF {
                guard i &+ 1 < end, (base[i &+ 1] & 0xC0) == 0x80 else { return false }
                i &+= 2
            } else if b0 >= 0xE0 && b0 <= 0xEF {
                guard i &+ 2 < end else { return false }
                let b1 = base[i &+ 1]
                let b2 = base[i &+ 2]
                guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80 else { return false }
                if b0 == 0xE0 && b1 < 0xA0 { return false }
                if b0 == 0xED && b1 >= 0xA0 { return false }
                i &+= 3
            } else if b0 >= 0xF0 && b0 <= 0xF4 {
                guard i &+ 3 < end else { return false }
                let b1 = base[i &+ 1]
                let b2 = base[i &+ 2]
                let b3 = base[i &+ 3]
                guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80, (b3 & 0xC0) == 0x80 else { return false }
                if b0 == 0xF0 && b1 < 0x90 { return false }
                if b0 == 0xF4 && b1 >= 0x90 { return false }
                i &+= 4
            } else {
                return false
            }
        }
        return true
    }

    @usableFromInline
    internal struct _SkipFrame {
        // kind: 0 = array, 1 = mapKey, 2 = mapValue, 3 = indefArray, 4 = indefMapKey, 5 = indefMapValue,
        //       6 = tag (wrapped item not read yet), 7 = tag (wrapped item read),
        //       8 = general-profile map whose key was read and whose value comes next
        var kind: UInt8
        var sawNonASCII: Bool
        var remaining: Int
        var prevKeyStart: Int
        var prevKeyLen: Int

        @inline(__always)
        init(
            kind: UInt8,
            remaining: Int = 0
        ) {
            self.kind = kind
            self.sawNonASCII = false
            self.remaining = remaining
            self.prevKeyStart = -1
            self.prevKeyLen = 0
        }
    }

    /// Cold NFC/NFD collision check over the direct keys of one already-validated DAG-CBOR map whose
    /// first key starts at `mapBodyStart`. Uses an inline stack buffer for maps with up to 16 keys.
    ///
    /// Values are stepped over structurally. They were validated, and their own maps checked, when
    /// they were decoded or skipped; validating them again here would repeat that work once for
    /// every enclosing map, which doubles the cost of each extra nesting level.
    @usableFromInline
    @inline(never)
    @_optimize(size)
    internal static func checkMapNonASCIICollisions(
        base: UnsafePointer<UInt8>,
        mapBodyStart: Int,
        end: Int,
        pairCount: Int,
        options: NewCBORDecoder.Options
    ) throws(CBORError) {
        guard pairCount >= 2 else { return }
        var offset = mapBodyStart
        var stackSlices = InlineArray<16, (start: Int, len: Int)>(repeating: (0, 0))
        var stackCount = 0
        var overflowSlices: [(start: Int, len: Int)] = []

        for _ in 0..<pairCount {
            guard offset < end else { throw .unexpectedEndOfInput(offset: offset) }
            let keyOffset = offset
            let initial = base[offset]
            offset &+= 1
            let keyLen64 = try readArgument(
                info: initial & 0x1F,
                base: base,
                offset: &offset,
                end: end,
                requireCanonical: true
            )
            guard keyLen64 <= UInt64(end &- offset) else { throw .invalidLength(offset: keyOffset) }
            let keyLen = Int(keyLen64)
            let keyStart = offset
            offset = keyStart &+ keyLen

            // Unicode canonical equivalence can cross the ASCII boundary (K and K).
            // The caller already established that this map has a non-ASCII key.
            if stackCount < 16 {
                stackSlices[stackCount] = (keyStart, keyLen)
                stackCount &+= 1
            } else {
                if overflowSlices.isEmpty {
                    overflowSlices.reserveCapacity(pairCount)
                    for j in 0..<16 {
                        overflowSlices.append(stackSlices[j])
                    }
                }
                overflowSlices.append((keyStart, keyLen))
            }

            offset = try skipValidatedItem(base: base, start: offset, end: end)
        }

        if overflowSlices.isEmpty {
            for i in 0..<stackCount {
                let si = UTF8Span(unchecked: Span<UInt8>(_unsafeStart: base.advanced(by: stackSlices[i].start), count: stackSlices[i].len), isKnownASCII: false)
                for j in (i &+ 1)..<stackCount {
                    let sj = UTF8Span(unchecked: Span<UInt8>(_unsafeStart: base.advanced(by: stackSlices[j].start), count: stackSlices[j].len), isKnownASCII: false)
                    if si.isCanonicallyEquivalent(to: sj) {
                        throw .duplicateOrCollidingMapKey(offset: stackSlices[j].start)
                    }
                }
            }
        } else {
            try checkKeysForCollisions(base: base, keys: overflowSlices[...])
        }
    }

    /// Throws if two of `keys` (byte ranges of valid UTF-8 in `base`) are canonically equivalent.
    @inline(never)
    @_optimize(size)
    private static func checkKeysForCollisions(
        base: UnsafePointer<UInt8>,
        keys: ArraySlice<(start: Int, len: Int)>
    ) throws(CBORError) {
        guard keys.count >= 2 else { return }
        #if !hasFeature(Embedded)
        if keys.count > 16 {
            var seen = Set<String>(minimumCapacity: keys.count)
            for item in keys {
                let s = String(copying: UTF8Span(unchecked: Span<UInt8>(_unsafeStart: base.advanced(by: item.start), count: item.len), isKnownASCII: false))
                if !seen.insert(s).inserted {
                    throw .duplicateOrCollidingMapKey(offset: item.start)
                }
            }
            return
        }
        #endif
        for i in keys.indices {
            let si = UTF8Span(unchecked: Span<UInt8>(_unsafeStart: base.advanced(by: keys[i].start), count: keys[i].len), isKnownASCII: false)
            for j in (i &+ 1)..<keys.endIndex {
                let sj = UTF8Span(unchecked: Span<UInt8>(_unsafeStart: base.advanced(by: keys[j].start), count: keys[j].len), isKnownASCII: false)
                if si.isCanonicallyEquivalent(to: sj) {
                    throw .duplicateOrCollidingMapKey(offset: keys[j].start)
                }
            }
        }
    }

    /// Steps over one well-formed, definite-length CBOR item without validating it and without a
    /// stack: each container header adds the number of items it holds to a pending count.
    /// Bounds are still checked, so unexpected input throws instead of reading out of range.
    @usableFromInline
    @inline(never)
    internal static func skipValidatedItem(
        base: UnsafePointer<UInt8>,
        start: Int,
        end: Int
    ) throws(CBORError) -> Int {
        var offset = start
        var pending: UInt64 = 1
        while pending > 0 {
            pending &-= 1
            guard offset < end else { throw .unexpectedEndOfInput(offset: offset) }
            let itemOff = offset
            let initial = base[offset]
            offset &+= 1
            let major = initial &>> 5
            let info = initial & 0x1F
            if major == 7 {
                let width: Int
                switch info {
                case 24: width = 1
                case 25: width = 2
                case 26: width = 4
                case 27: width = 8
                case 31: throw .unexpectedBreak(offset: itemOff)
                default: width = 0
                }
                guard end &- offset >= width else { throw .unexpectedEndOfInput(offset: offset) }
                offset &+= width
                continue
            }
            guard info != 31 else { throw .indefiniteLengthNotAllowed(offset: itemOff) }
            let argument = try readArgument(info: info, base: base, offset: &offset, end: end, requireCanonical: false)
            switch major {
            case 2, 3:
                guard argument <= UInt64(end &- offset) else { throw .invalidLength(offset: itemOff) }
                offset &+= Int(argument)
            case 4:
                guard argument <= UInt64(end &- offset) else { throw .invalidLength(offset: itemOff) }
                let (nextPending4, ov4) = pending.addingReportingOverflow(argument)
                guard !ov4 else { throw .invalidLength(offset: itemOff) }
                pending = nextPending4
            case 5:
                guard argument <= UInt64((end &- offset) / 2) else { throw .invalidLength(offset: itemOff) }
                let (pairs, mulOv) = argument.multipliedReportingOverflow(by: 2)
                guard !mulOv else { throw .invalidLength(offset: itemOff) }
                let (nextPending5, ov5) = pending.addingReportingOverflow(pairs)
                guard !ov5 else { throw .invalidLength(offset: itemOff) }
                pending = nextPending5
            case 6:
                let (nextPending6, ov6) = pending.addingReportingOverflow(1)
                guard !ov6 else { throw .invalidLength(offset: itemOff) }
                pending = nextPending6
            default:
                break
            }
        }
        return offset
    }

    private struct _CollisionFrame {
        /// Array elements or map pairs that have not been started yet.
        var remaining: Int
        var isMap: Bool
        var sawNonASCII: Bool
        /// Index in the key log where this map's keys begin.
        var keyBase: Int
    }

    /// Checks every map inside one already-validated DAG-CBOR item for canonically equivalent keys.
    ///
    /// This is a single pass. Keys go onto a log that is cut back when their map closes, so a map's
    /// keys are compared without walking its values again and each byte is visited once however
    /// deeply maps nest.
    @inline(never)
    @_optimize(size)
    private static func checkNestedMapKeyCollisions(
        base: UnsafePointer<UInt8>,
        start: Int,
        end: Int
    ) throws(CBORError) {
        var frames: [_CollisionFrame] = []
        var keys: [(start: Int, len: Int)] = []
        var offset = start
        var atRoot = true
        while true {
            if atRoot {
                atRoot = false
            } else {
                // Close finished containers, then start the next element or pair of the innermost open one.
                var startedNext = false
                while let top = frames.last {
                    let topIdx = frames.count &- 1
                    if top.remaining == 0 {
                        if top.isMap {
                            if top.sawNonASCII {
                                try checkKeysForCollisions(base: base, keys: keys[top.keyBase...])
                            }
                            keys.removeSubrange(top.keyBase...)
                        }
                        frames.removeLast()
                        continue
                    }
                    frames[topIdx].remaining &-= 1
                    if top.isMap {
                        guard offset < end else { throw .unexpectedEndOfInput(offset: offset) }
                        let keyOffset = offset
                        let initial = base[offset]
                        offset &+= 1
                        let keyLen64 = try readArgument(info: initial & 0x1F, base: base, offset: &offset, end: end, requireCanonical: true)
                        guard keyLen64 <= UInt64(end &- offset) else { throw .invalidLength(offset: keyOffset) }
                        let keyStart = offset
                        let keyLen = Int(keyLen64)
                        offset = keyStart &+ keyLen
                        keys.append((keyStart, keyLen))
                        if !top.sawNonASCII {
                            let (_, isASCII) = validateUTF8(base: base, start: keyStart, end: offset)
                            if !isASCII { frames[topIdx].sawNonASCII = true }
                        }
                    }
                    startedNext = true
                    break
                }
                if !startedNext { return }
            }

            // Read one item. A tag is followed directly by the item it wraps.
            var readWrappedItem: Bool
            repeat {
                readWrappedItem = false
                guard offset < end else { throw .unexpectedEndOfInput(offset: offset) }
                let itemOff = offset
                let initial = base[offset]
                offset &+= 1
                let major = initial &>> 5
                let info = initial & 0x1F
                if major == 7 {
                    let width: Int
                    switch info {
                    case 24: width = 1
                    case 25: width = 2
                    case 26: width = 4
                    case 27: width = 8
                    case 31: throw .unexpectedBreak(offset: itemOff)
                    default: width = 0
                    }
                    guard end &- offset >= width else { throw .unexpectedEndOfInput(offset: offset) }
                    offset &+= width
                    continue
                }
                guard info != 31 else { throw .indefiniteLengthNotAllowed(offset: itemOff) }
                let argument = try readArgument(info: info, base: base, offset: &offset, end: end, requireCanonical: false)
                switch major {
                case 2, 3:
                    guard argument <= UInt64(end &- offset) else { throw .invalidLength(offset: itemOff) }
                    offset &+= Int(argument)
                case 4:
                    guard argument <= UInt64(end &- offset) else { throw .invalidLength(offset: itemOff) }
                    if argument > 0 {
                        frames.append(_CollisionFrame(remaining: Int(argument), isMap: false, sawNonASCII: false, keyBase: 0))
                    }
                case 5:
                    guard argument <= UInt64((end &- offset) / 2) else { throw .invalidLength(offset: itemOff) }
                    if argument > 0 {
                        frames.append(_CollisionFrame(remaining: Int(argument), isMap: true, sawNonASCII: false, keyBase: keys.count))
                    }
                case 6:
                    readWrappedItem = true
                default:
                    break
                }
            } while readWrappedItem
        }
    }

    /// Keep the active traversal frames in one stack value so pushing does not box captured locals.
    private struct _SkipStack: ~Copyable {
        let frames: UnsafeMutableBufferPointer<_SkipFrame>

        init(frames: UnsafeMutableBufferPointer<_SkipFrame>) { self.frames = frames }
        private var overflow: [_SkipFrame] = []
        private(set) var count = 0

        @inline(__always)
        subscript(index: Int) -> _SkipFrame {
            get { overflow.isEmpty ? frames[index] : overflow[index] }
            set {
                if overflow.isEmpty { frames[index] = newValue } else { overflow[index] = newValue }
            }
        }

        @inline(__always)
        mutating func push(_ frame: _SkipFrame, initialDepth: Int, limit: Int, at offset: Int) throws(CBORError) {
            guard _fastPath(initialDepth &+ count < limit) else {
                throw .depthLimitExceeded(offset: offset)
            }
            if _fastPath(count < frames.count && overflow.isEmpty) {
                frames[count] = frame
            } else {
                if overflow.isEmpty {
                    overflow.reserveCapacity(frames.count &* 2)
                    for index in 0..<frames.count {
                        overflow.append(frames[index])
                    }
                }
                overflow.append(frame)
            }
            count &+= 1
        }

        @inline(__always)
        mutating func pop() {
            count &-= 1
            if !overflow.isEmpty { overflow.removeLast() }
        }
    }

    /// Non-recursive iterative CBOR validator and skipper.
    /// Keeps the first 30 traversal frames in temporary stack storage.
    @usableFromInline
    @inline(never)
    internal static func validateAndSkipItem(
        base: UnsafePointer<UInt8>,
        start: Int,
        end: Int,
        initialDepth: Int,
        nodesRemaining: inout Int,
        options: NewCBORDecoder.Options,
        allowSkippedFiniteFloat64: Bool
    ) throws(CBORError) -> Int {
        // 30 frames of 32 bytes is 960 bytes, inside the 1,024 bytes `withUnsafeTemporaryAllocation`
        // keeps on the stack. The buffer is left uninitialised, so skipping a scalar costs nothing
        // here; deeper nesting spills to the heap inside `_SkipStack`.
        return try withUnsafeTemporaryAllocation(of: _SkipFrame.self, capacity: 30) { frames throws(CBORError) in
            var stack = _SkipStack(frames: frames)
            return try scanItem(
                base: base,
                start: start,
                end: end,
                initialDepth: initialDepth,
                nodesRemaining: &nodesRemaining,
                options: options,
                allowSkippedFiniteFloat64: allowSkippedFiniteFloat64,
                stack: &stack
            )
        }
    }

    @inline(never)
    private static func scanItem(
        base: UnsafePointer<UInt8>,
        start: Int,
        end: Int,
        initialDepth: Int,
        nodesRemaining: inout Int,
        options: NewCBORDecoder.Options,
        allowSkippedFiniteFloat64: Bool,
        stack: inout _SkipStack
    ) throws(CBORError) -> Int {
        let isDAG = (options.profile == .dagCBOR)
        let maxDepth = options.maximumRecursionDepth
        let maxElems = options.maximumContainerElements

        var offset = start
        // Set when a DAG-CBOR map with a non-ASCII key closes; the keys are compared once at the end.
        var needsKeyCollisionPass = false

        // Loop until the stack is empty and we have consumed the top-level item.
        var readingTop = true
        while true {
            if !readingTop {
                guard stack.count > 0 else { break }
                let topIdx = stack.count &- 1
                var top = stack[topIdx]
                var needNextItem = false

                switch top.kind {
                case 0: // definite array
                    if top.remaining > 0 {
                        top.remaining &-= 1
                        stack[topIdx] = top
                        needNextItem = true
                    } else {
                        stack.pop()
                    }
                case 1: // definite map expecting key
                    if top.remaining > 0 {
                        guard _fastPath(offset < end) else { throw .unexpectedEndOfInput(offset: offset) }
                        if isDAG {
                            let kOff = offset
                            let initial = base[offset]
                            guard _fastPath((initial &>> 5) == 3) else { throw .nonStringMapKey(offset: kOff) }
                            let kInfo = initial & 0x1F
                            guard _fastPath(kInfo != 31) else { throw .indefiniteLengthNotAllowed(offset: kOff) }
                            offset &+= 1
                            guard _fastPath(nodesRemaining > 0) else { throw .nodeLimitExceeded(offset: kOff) }
                            nodesRemaining &-= 1
                            let kLen64 = try readArgument(info: kInfo, base: base, offset: &offset, end: end, requireCanonical: true)
                            guard _fastPath(kLen64 <= UInt64(end &- offset)) else { throw .invalidLength(offset: kOff) }
                            let kLen = Int(kLen64)
                            let kStart = offset
                            let kEnd = kStart &+ kLen
                            offset = kEnd

                            let (validUTF8, isASCII) = validateUTF8(base: base, start: kStart, end: kEnd)
                            guard _fastPath(validUTF8) else { throw .invalidUTF8String(offset: kStart) }
                            if !isASCII { top.sawNonASCII = true }

                            if top.prevKeyStart >= 0 {
                                if kLen < top.prevKeyLen {
                                    throw .nonCanonicalMapKeyOrder(offset: kOff)
                                } else if kLen == top.prevKeyLen {
                                    if kLen == 0 {
                                        throw .duplicateOrCollidingMapKey(offset: kOff)
                                    }
                                    let cmp = CBORParserDecoder._compareRawBytes(base.advanced(by: top.prevKeyStart), base.advanced(by: kStart), count: kLen)
                                    if cmp > 0 {
                                        throw .nonCanonicalMapKeyOrder(offset: kOff)
                                    } else if cmp == 0 {
                                        throw .duplicateOrCollidingMapKey(offset: kOff)
                                    }
                                }
                            }
                            top.prevKeyStart = kStart
                            top.prevKeyLen = kLen
                            top.kind = 2 // mapValue next
                            stack[topIdx] = top
                            needNextItem = true
                        } else {
                            // .rfc8949: the key can be any CBOR item. Read it, then the value.
                            top.kind = 8
                            stack[topIdx] = top
                            needNextItem = true
                        }
                    } else {
                        if _slowPath(isDAG && top.sawNonASCII) {
                            needsKeyCollisionPass = true
                        }
                        stack.pop()
                    }
                case 2: // definite map after value -> back to mapKey
                    top.kind = 1
                    top.remaining &-= 1
                    stack[topIdx] = top
                case 3: // indefinite array (.rfc8949)
                    guard offset < end else { throw .unexpectedEndOfInput(offset: offset) }
                    if base[offset] == 0xFF {
                        offset &+= 1
                        stack.pop()
                    } else {
                        needNextItem = true
                    }
                case 4: // indefinite map expecting key (.rfc8949)
                    guard offset < end else { throw .unexpectedEndOfInput(offset: offset) }
                    if base[offset] == 0xFF {
                        offset &+= 1
                        stack.pop()
                    } else {
                        top.kind = 5
                        stack[topIdx] = top
                        needNextItem = true
                    }
                case 5: // indefinite map expecting value (.rfc8949)
                    guard offset < end else { throw .unexpectedEndOfInput(offset: offset) }
                    if base[offset] == 0xFF {
                        throw .oddMapPairs(offset: offset)
                    }
                    top.kind = 4
                    stack[topIdx] = top
                    needNextItem = true
                case 6: // tag: read the item it wraps
                    top.kind = 7
                    stack[topIdx] = top
                    needNextItem = true
                case 7: // tag: wrapped item finished
                    stack.pop()
                case 8: // general-profile map: key finished, read the value
                    top.kind = 2
                    stack[topIdx] = top
                    needNextItem = true
                default:
                    break
                }

                if !needNextItem {
                    continue
                }
            } else {
                readingTop = false
            }

            // Read one CBOR item at `offset`.
            guard _fastPath(offset < end) else {
                throw .unexpectedEndOfInput(offset: offset)
            }
            let itemOff = offset
            let initial = base[offset]
            offset &+= 1

            guard _fastPath(nodesRemaining > 0) else {
                throw .nodeLimitExceeded(offset: itemOff)
            }
            nodesRemaining &-= 1

            let major = initial &>> 5
            let info = initial & 0x1F

            switch major {
            case 0: // unsigned int
                guard _fastPath(info != 31) else {
                    throw isDAG ? .indefiniteLengthNotAllowed(offset: itemOff) : .invalidAdditionalInfo(info: info, offset: itemOff)
                }
                let val = try readArgument(info: info, base: base, offset: &offset, end: end, requireCanonical: isDAG)
                if _slowPath(options.requireSigned64BitIntegers && val > UInt64(Int64.max)) {
                    throw .integerOutOfRange(offset: itemOff)
                }
                if _slowPath(options.safe53BitIntegersOnly && val > 9_007_199_254_740_991) {
                    throw .integerOutOfRange(offset: itemOff)
                }
            case 1: // negative int
                guard _fastPath(info != 31) else {
                    throw isDAG ? .indefiniteLengthNotAllowed(offset: itemOff) : .invalidAdditionalInfo(info: info, offset: itemOff)
                }
                let val = try readArgument(info: info, base: base, offset: &offset, end: end, requireCanonical: isDAG)
                if _slowPath(options.requireSigned64BitIntegers && val > UInt64(Int64.max)) {
                    throw .integerOutOfRange(offset: itemOff)
                }
                if _slowPath(options.safe53BitIntegersOnly && val > 9_007_199_254_740_990) {
                    throw .integerOutOfRange(offset: itemOff)
                }
            case 2: // byte string
                if _slowPath(info == 31) {
                    guard !isDAG else { throw .indefiniteLengthNotAllowed(offset: itemOff) }
                    offset = try _skipIndefiniteChunks(expectedMajor: 2, base: base, offset: offset, end: end, nodesRemaining: &nodesRemaining)
                } else {
                    let len64 = try readArgument(info: info, base: base, offset: &offset, end: end, requireCanonical: isDAG)
                    guard _fastPath(len64 <= UInt64(end &- offset)) else {
                        throw .invalidLength(offset: itemOff)
                    }
                    offset &+= Int(len64)
                }
            case 3: // text string
                if _slowPath(info == 31) {
                    guard !isDAG else { throw .indefiniteLengthNotAllowed(offset: itemOff) }
                    offset = try _skipIndefiniteChunks(expectedMajor: 3, base: base, offset: offset, end: end, nodesRemaining: &nodesRemaining)
                } else {
                    let len64 = try readArgument(info: info, base: base, offset: &offset, end: end, requireCanonical: isDAG)
                    guard _fastPath(len64 <= UInt64(end &- offset)) else {
                        throw .invalidLength(offset: itemOff)
                    }
                    let len = Int(len64)
                    let (valid, _) = validateUTF8(base: base, start: offset, end: offset &+ len)
                    guard _fastPath(valid) else {
                        throw .invalidUTF8String(offset: offset)
                    }
                    offset &+= len
                }
            case 4: // array
                if _slowPath(info == 31) {
                    guard !isDAG else { throw .indefiniteLengthNotAllowed(offset: itemOff) }
                    try stack.push(_SkipFrame(kind: 3), initialDepth: initialDepth, limit: maxDepth, at: offset)
                } else {
                    let count64 = try readArgument(info: info, base: base, offset: &offset, end: end, requireCanonical: isDAG)
                    guard _fastPath(count64 <= UInt64(maxElems)) else {
                        throw .containerElementLimitExceeded(offset: itemOff)
                    }
                    guard _fastPath(count64 <= UInt64(end &- offset)) else {
                        throw .invalidLength(offset: itemOff)
                    }
                    let count = Int(count64)
                    if count > 0 {
                        try stack.push(_SkipFrame(kind: 0, remaining: count), initialDepth: initialDepth, limit: maxDepth, at: offset)
                    } else {
                        guard _fastPath(initialDepth &+ stack.count < maxDepth) else {
                            throw .depthLimitExceeded(offset: itemOff)
                        }
                    }
                }
            case 5: // map
                if _slowPath(info == 31) {
                    guard !isDAG else { throw .indefiniteLengthNotAllowed(offset: itemOff) }
                    try stack.push(_SkipFrame(kind: 4), initialDepth: initialDepth, limit: maxDepth, at: offset)
                } else {
                    let count64 = try readArgument(info: info, base: base, offset: &offset, end: end, requireCanonical: isDAG)
                    guard _fastPath(count64 <= UInt64(maxElems)) else {
                        throw .containerElementLimitExceeded(offset: itemOff)
                    }
                    guard _fastPath(count64 <= UInt64((end &- offset) / 2)) else {
                        throw .invalidLength(offset: itemOff)
                    }
                    let count = Int(count64)
                    if count > 0 {
                        try stack.push(_SkipFrame(kind: 1, remaining: count), initialDepth: initialDepth, limit: maxDepth, at: offset)
                    } else {
                        guard _fastPath(initialDepth &+ stack.count < maxDepth) else {
                            throw .depthLimitExceeded(offset: itemOff)
                        }
                    }
                }
            case 6: // tag
                guard _fastPath(info != 31) else {
                    throw isDAG ? .indefiniteLengthNotAllowed(offset: itemOff) : .invalidAdditionalInfo(info: info, offset: itemOff)
                }
                let tag = try readArgument(info: info, base: base, offset: &offset, end: end, requireCanonical: isDAG)
                switch options.tagPolicy {
                case .any:
                    try stack.push(_SkipFrame(kind: 6), initialDepth: initialDepth, limit: maxDepth, at: offset)
                case .none:
                    throw .disallowedTag(tag: tag, offset: itemOff)
                case .only(let allowed):
                    guard tag == allowed else { throw .disallowedTag(tag: tag, offset: itemOff) }
                    try stack.push(_SkipFrame(kind: 6), initialDepth: initialDepth, limit: maxDepth, at: offset)
                case .dagCBORLinkOnly:
                    guard tag == 42 else { throw .disallowedTag(tag: tag, offset: itemOff) }
                    guard initialDepth &+ stack.count < maxDepth else { throw .depthLimitExceeded(offset: itemOff) }
                    guard offset < end else { throw .unexpectedEndOfInput(offset: offset) }
                    let bodyOff = offset
                    let bodyInitial = base[offset]
                    guard (bodyInitial &>> 5) == 2 else { throw .invalidTag42CID(offset: bodyOff) }
                    let bInfo = bodyInitial & 0x1F
                    guard bInfo != 31 else { throw .indefiniteLengthNotAllowed(offset: bodyOff) }
                    offset &+= 1
                    guard nodesRemaining > 0 else { throw .nodeLimitExceeded(offset: bodyOff) }
                    nodesRemaining &-= 1
                    let bLen64 = try readArgument(info: bInfo, base: base, offset: &offset, end: end, requireCanonical: true)
                    guard bLen64 <= UInt64(end &- offset) else { throw .invalidLength(offset: bodyOff) }
                    let bLen = Int(bLen64)
                    guard bLen > 1 && base[offset] == 0x00 else {
                        throw .invalidTag42CID(offset: bodyOff)
                    }
                    offset &+= bLen
                }
            case 7: // simple / float / null / bool
                switch info {
                case 20, 21, 22: // false, true, null
                    break
                case 23: // undefined
                    if isDAG {
                        throw .invalidSimpleValue(value: 23, offset: itemOff)
                    }
                case 24:
                    guard !isDAG else {
                        throw .floatNotAllowed(offset: itemOff)
                    }
                    guard offset < end else { throw .unexpectedEndOfInput(offset: offset) }
                    let s = base[offset]
                    guard s >= 32 else { throw .invalidSimpleValue(value: s, offset: itemOff) }
                    offset &+= 1
                case 25: // float16 (DAG-CBOR floats are always 64-bit)
                    guard !options.disallowFloats && !isDAG else {
                        throw .floatNotAllowed(offset: itemOff)
                    }
                    guard end &- offset >= 2 else { throw .unexpectedEndOfInput(offset: offset) }
                    offset &+= 2
                case 26: // float32 (DAG-CBOR floats are always 64-bit)
                    guard !options.disallowFloats && !isDAG else {
                        throw .floatNotAllowed(offset: itemOff)
                    }
                    guard end &- offset >= 4 else { throw .unexpectedEndOfInput(offset: offset) }
                    offset &+= 4
                case 27: // float64
                    guard end &- offset >= 8 else { throw .unexpectedEndOfInput(offset: offset) }
                    if _slowPath(options.disallowFloats) {
                        guard allowSkippedFiniteFloat64 else {
                            throw .floatNotAllowed(offset: itemOff)
                        }
                        let bits = loadBE64(base, at: offset)
                        let d = Double(bitPattern: bits)
                        guard d.isFinite else {
                            throw .nonFiniteFloatNotAllowed(offset: itemOff)
                        }
                    } else if isDAG {
                        // DAG-CBOR has no NaN or infinity.
                        guard Double(bitPattern: loadBE64(base, at: offset)).isFinite else {
                            throw .nonFiniteFloatNotAllowed(offset: itemOff)
                        }
                    }
                    offset &+= 8
                case 31:
                    throw .unexpectedBreak(offset: itemOff)
                default:
                    if isDAG {
                        throw .floatNotAllowed(offset: itemOff)
                    }
                    if info >= 28 {
                        throw .invalidAdditionalInfo(info: info, offset: itemOff)
                    }
                }
            default:
                break
            }
        }

        if _slowPath(needsKeyCollisionPass) {
            try checkNestedMapKeyCollisions(base: base, start: start, end: offset)
        }
        return offset
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    internal static func _skipIndefiniteChunks(
        expectedMajor: UInt8,
        base: UnsafePointer<UInt8>,
        offset start: Int,
        end: Int,
        nodesRemaining: inout Int
    ) throws(CBORError) -> Int {
        var offset = start
        while true {
            guard offset < end else { throw .unexpectedEndOfInput(offset: offset) }
            let b = base[offset]
            if b == 0xFF {
                return offset &+ 1
            }
            guard (b &>> 5) == expectedMajor else {
                throw .typeMismatch(
                    expected: expectedMajor == 2 ? "byte string chunk" : "text string chunk",
                    actual: "major \(b &>> 5)",
                    offset: offset
                )
            }
            let info = b & 0x1F
            guard info != 31 else {
                throw .indefiniteLengthNotAllowed(offset: offset)
            }
            guard nodesRemaining > 0 else { throw .nodeLimitExceeded(offset: offset) }
            nodesRemaining &-= 1
            offset &+= 1
            let len64 = try readArgument(info: info, base: base, offset: &offset, end: end, requireCanonical: false)
            guard len64 <= UInt64(end &- offset) else {
                throw .invalidLength(offset: offset)
            }
            let len = Int(len64)
            if expectedMajor == 3 {
                let (valid, _) = validateUTF8(base: base, start: offset, end: offset &+ len)
                guard valid else { throw .invalidUTF8String(offset: offset) }
            }
            offset &+= len
        }
    }
}
