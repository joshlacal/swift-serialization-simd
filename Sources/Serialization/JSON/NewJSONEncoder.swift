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

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
@frozen
public struct NewJSONEncoder {
    @frozen
    public struct Options {
        /// The strategy to use for non-JSON-conforming floating-point values (IEEE 754 infinity and NaN).
        @frozen
        public enum NonConformingFloatEncodingStrategy : Sendable {
            /// Throw upon encountering non-conforming values. This is the default strategy.
            case `throw`
            
            /// Encode the values using the given representation strings.
            case convertToString(positiveInfinity: String, negativeInfinity: String, nan: String)
            
            private func _positiveInfinityOrThrow() throws(CodingError.Encoding) -> String {
                switch self {
                case .throw: throw CodingError.invalidEncodedValue(valueDescription: "infinity")
                case .convertToString(let positiveInfinity, _, _):
                    return positiveInfinity
                }
            }
            
            private func _negativeInfinityOrThrow() throws(CodingError.Encoding) -> String {
                switch self {
                case .throw: throw CodingError.invalidEncodedValue(valueDescription: "-infinity")
                case .convertToString(_, let negativeInfinity, _):
                    return negativeInfinity
                }
            }
            
            private func _nanOrThrow() throws(CodingError.Encoding) -> String {
                switch self {
                case .throw: throw CodingError.invalidEncodedValue(valueDescription: "NaN")
                case .convertToString(_, _, let nan):
                    return nan
                }
            }
            
            @usableFromInline
            @inline(__always)
            internal func handleNonConformingFloat<T: BinaryFloatingPoint>(_ value: T) throws(CodingError.Encoding) -> String? {
                switch value {
                case T.infinity:
                    return try _positiveInfinityOrThrow()
                case -T.infinity:
                    return try _negativeInfinityOrThrow()
                default:
                    if value.isNaN {
                        return try _nanOrThrow()
                    }
                    return nil
                }
            }
        }
        
        /// The strategy to use when encoding byte buffers via `encodeBytes`.
        @frozen
        public enum BytesEncodingStrategy: Sendable, Hashable {
            /// Encode bytes as a JSON array of unsigned integer values (e.g. `[1,2,3]`). This is the default.
            case array
            /// Encode bytes as a standard RFC 4648 Base64 JSON string (e.g. `"AQID"`).
            case base64
        }

        /// When `true`, omits the outermost `{` and `}` braces when encoding a top-level JSON object.
        public var assumesTopLevelDictionary: Bool
        @usableFromInline
        internal var nonConformingFloatEncodingStrategy: NonConformingFloatEncodingStrategy
        @usableFromInline
        internal var withoutEscapingSlashes: Bool
        @usableFromInline
        internal var pretty: Bool
        @usableFromInline
        internal var initialCapacity: Int
        public var bytesEncodingStrategy: BytesEncodingStrategy
        /// When `true`, deterministically sorts object keys in lexicographical UTF-8 order recursively.
        public var sortedKeys: Bool
        
        public init(assumesTopLevelDictionary: Bool = false,
                    nonConformingFloatEncodingStrategy: NonConformingFloatEncodingStrategy = .throw,
                    withoutEscapingSlashes: Bool = false,
                    pretty: Bool = false,
                    initialCapacity: Int = 0,
                    bytesEncodingStrategy: BytesEncodingStrategy = .array,
                    sortedKeys: Bool = false
        ) {
            self.assumesTopLevelDictionary = assumesTopLevelDictionary
            self.nonConformingFloatEncodingStrategy = nonConformingFloatEncodingStrategy
            self.withoutEscapingSlashes = withoutEscapingSlashes
            self.pretty = pretty
            self.initialCapacity = initialCapacity
            self.bytesEncodingStrategy = bytesEncodingStrategy
            self.sortedKeys = sortedKeys
        }
    }
    
    @usableFromInline
    let options: Options
    
    @inlinable
    public init(options: Options = .init()) {
        self.options = options
    }
    
    // NOTE: These `GrowableEncodingBytes`-returning entry points are public so callers can take ownership of the
    // output buffer without a copy. Open question: keep them public or expose only the span-based form below?
    
    @usableFromInline
    @frozen
    internal struct _Session: ~Copyable {
        @usableFromInline let box: UnsafeMutablePointer<_RawEncoderTLSBox>
        @usableFromInline let statePtr: UnsafeMutablePointer<JSONDirectEncoder.State>
        @usableFromInline let isTemporary: Bool
        @usableFromInline let needsLegacyBracelessPostPass: Bool

        @usableFromInline
        @inline(__always)
        init(
            box: UnsafeMutablePointer<_RawEncoderTLSBox>,
            statePtr: UnsafeMutablePointer<JSONDirectEncoder.State>,
            isTemporary: Bool,
            needsLegacyBracelessPostPass: Bool
        ) {
            self.box = box
            self.statePtr = statePtr
            self.isTemporary = isTemporary
            self.needsLegacyBracelessPostPass = needsLegacyBracelessPostPass
        }

        @usableFromInline
        @inline(never)
        mutating func finish(originalOptions: Options) throws(CodingError.Encoding) -> GrowableEncodingBytes {
            let hasUnsorted = statePtr.pointee.hasPotentiallyUnsortedObject
            var encoded = GrowableEncodingBytes()
            swap(&encoded, &statePtr.pointee.writer.data)
            encoded._releaseIfEmpty()
            if _slowPath(originalOptions.sortedKeys && (hasUnsorted || needsLegacyBracelessPostPass)) {
                return try NewJSONEncoder._sortJSONKeys(
                    encoded,
                    pretty: originalOptions.pretty,
                    assumesTopLevelDictionary: originalOptions.assumesTopLevelDictionary
                )
            }
            return encoded
        }

        @inlinable
        @inline(__always)
        func _endScope() {}

        deinit {
            let newCapBytes = statePtr.pointee.codingPathCapacity &* MemoryLayout<JSONDirectEncoder.CodingPathNode>.stride
            box.pointee.nodesRaw = UnsafeMutableRawPointer(statePtr.pointee.codingPathNodes)
            box.pointee.nodesByteCapacity = newCapBytes
            statePtr.deinitialize(count: 1)
            _EncoderTLSPool.release(box, isTemporary: isTemporary)
        }
    }

    @usableFromInline
    @inline(never)
    internal static func _beginSession(options: Options, useScratch512: Bool) -> _Session {
        var opts = options
        let needsLegacyBracelessPostPass = opts.sortedKeys && opts.assumesTopLevelDictionary
        if _slowPath(needsLegacyBracelessPostPass) {
            opts.pretty = false
            opts.assumesTopLevelDictionary = false
        }
        let (box, isTemp) = _EncoderTLSPool.acquireJSON()
        assert(MemoryLayout<JSONDirectEncoder.State>.size <= _RawEncoderTLSBox.stateSlabBytes)
        let nodeCap = Swift.max(1, box.pointee.nodesByteCapacity / MemoryLayout<JSONDirectEncoder.CodingPathNode>.stride)
        let nodes = box.pointee.nodesRaw.assumingMemoryBound(to: JSONDirectEncoder.CodingPathNode.self)
        nodes[0] = .root
        let statePtr = box.pointee.stateRaw.assumingMemoryBound(to: JSONDirectEncoder.State.self)
        if useScratch512 && opts.initialCapacity <= _RawEncoderTLSBox.scratchBytes && !needsLegacyBracelessPostPass {
            statePtr.initialize(to: JSONDirectEncoder.State(
                options: opts,
                codingPathNodes: nodes,
                codingPathCapacity: nodeCap,
                ownsCodingPathNodes: false,
                stackBuffer: box.pointee.scratch512,
                stackCapacity: _RawEncoderTLSBox.scratchBytes
            ))
        } else {
            statePtr.initialize(to: JSONDirectEncoder.State(
                options: opts,
                codingPathNodes: nodes,
                codingPathCapacity: nodeCap,
                ownsCodingPathNodes: false
            ))
        }
        return _Session(
            box: box,
            statePtr: statePtr,
            isTemporary: isTemp,
            needsLegacyBracelessPostPass: needsLegacyBracelessPostPass
        )
    }

    @_disfavoredOverload
    @inlinable
    public func encode(_ value: borrowing some JSONEncodable & ~Copyable) throws(CodingError.Encoding) -> GrowableEncodingBytes {
        var session = Self._beginSession(options: self.options, useScratch512: false)
        defer { session._endScope() }
        var inner = JSONDirectEncoder(statePtr: session.statePtr)
        try value.encode(to: &inner)
        return try session.finish(originalOptions: self.options)
    }
    
    @_disfavoredOverload
    @inlinable
    public func encode(_ value: borrowing some CommonEncodable & ~Copyable) throws(CodingError.Encoding) -> GrowableEncodingBytes {
        var session = Self._beginSession(options: self.options, useScratch512: false)
        defer { session._endScope() }
        var inner = JSONDirectEncoder(statePtr: session.statePtr)
        try value.encode(to: &inner)
        return try session.finish(originalOptions: self.options)
    }
    
    // NOTE: Open question: replace this closure-based form with a span-returning interface once lifetime
    // dependence on a returned owner is expressible.
    @inlinable
    public func encode<T: ~Copyable>(_ value: borrowing some JSONEncodable & ~Copyable, _ resultSpanClosure: (RawSpan) throws(CodingError.Encoding) -> T) throws(CodingError.Encoding) -> T {
        var session = Self._beginSession(options: self.options, useScratch512: true)
        defer { session._endScope() }
        var inner = JSONDirectEncoder(statePtr: session.statePtr)
        try value.encode(to: &inner)
        let bytes = try session.finish(originalOptions: self.options)
        return try resultSpanClosure(bytes.span.bytes)
    }
    
    @inlinable
    public func encode<T: ~Copyable>(_ value: borrowing some JSONEncodable & CommonEncodable & ~Copyable, _ resultSpanClosure: (RawSpan) throws(CodingError.Encoding) -> T) throws(CodingError.Encoding) -> T {
        @_transparent func asJSON<TAsJSON: JSONEncodable & ~Copyable>(_ value: borrowing TAsJSON) throws(CodingError.Encoding) -> T {
            try self.encode(value, resultSpanClosure)
        }
        return try asJSON(value)
    }
    
    @inlinable
    public func encode<T: ~Copyable>(_ value: borrowing some CommonEncodable & ~Copyable, _ resultSpanClosure: (RawSpan) throws(CodingError.Encoding) -> T) throws(CodingError.Encoding) -> T {
        var session = Self._beginSession(options: self.options, useScratch512: true)
        defer { session._endScope() }
        var inner = JSONDirectEncoder(statePtr: session.statePtr)
        try value.encode(to: &inner)
        let bytes = try session.finish(originalOptions: self.options)
        return try resultSpanClosure(bytes.span.bytes)
    }
}

// MARK: - Cold Sorted-Keys Post-Pass (Zero Overhead When `sortedKeys == false`)

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension NewJSONEncoder {
    private enum _SortNode {
        case raw(start: Int, end: Int)
        case array(startIdx: Int, count: Int)
        case object(startIdx: Int, count: Int)
    }

    private struct _SortEntry {
        let keyStart: Int     // index of opening '"'
        let keyEnd: Int       // index after closing '"'
        let hasEscapes: Bool
        let valueNode: Int
        let order: Int
    }

    private struct _JSONKeySorter {
        let base: UnsafePointer<UInt8>
        let count: Int
        var pos: Int = 0
        var nodes: [_SortNode] = []
        var childPool: [Int] = []
        var entryPool: [_SortEntry] = []
        var failed: Bool = false

        init(base: UnsafePointer<UInt8>, count: Int) {
            self.base = base
            self.count = count
        }

        mutating func skipWS() {
            while pos < count {
                let b = base[pos]
                if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                    pos &+= 1
                } else {
                    break
                }
            }
        }

        mutating func scanString() -> (start: Int, end: Int, hasEscapes: Bool) {
            let start = pos
            guard pos < count && base[pos] == ._quote else {
                failed = true
                return (start, start, false)
            }
            pos &+= 1
            var hasEscapes = false
            while pos < count {
                let b = base[pos]
                if b == ._quote {
                    pos &+= 1
                    return (start, pos, hasEscapes)
                }
                if b == ._backslash {
                    hasEscapes = true
                    if pos &+ 1 >= count {
                        failed = true
                        return (start, count, hasEscapes)
                    }
                    pos &+= 2
                } else {
                    pos &+= 1
                }
            }
            failed = true
            return (start, pos, hasEscapes)
        }

        static func hexNibble(_ b: UInt8) -> UInt32? {
            if b >= 0x30 && b <= 0x39 { return UInt32(b &- 0x30) }
            if b >= 0x41 && b <= 0x46 { return UInt32(b &- 0x37) }
            if b >= 0x61 && b <= 0x66 { return UInt32(b &- 0x57) }
            return nil
        }

        static func parseHex4(_ base: UnsafePointer<UInt8>, at offset: Int, limit: Int) -> UInt32? {
            guard offset &+ 4 <= limit,
                  let d0 = hexNibble(base[offset]),
                  let d1 = hexNibble(base[offset &+ 1]),
                  let d2 = hexNibble(base[offset &+ 2]),
                  let d3 = hexNibble(base[offset &+ 3]) else {
                return nil
            }
            return (d0 &<< 12) | (d1 &<< 8) | (d2 &<< 4) | d3
        }

        static func appendUTF8(_ scalar: UInt32, to out: inout [UInt8]) {
            if scalar < 0x80 {
                out.append(UInt8(truncatingIfNeeded: scalar))
            } else if scalar < 0x800 {
                out.append(UInt8(truncatingIfNeeded: 0xC0 | (scalar &>> 6)))
                out.append(UInt8(truncatingIfNeeded: 0x80 | (scalar & 0x3F)))
            } else if scalar < 0x10000 {
                out.append(UInt8(truncatingIfNeeded: 0xE0 | (scalar &>> 12)))
                out.append(UInt8(truncatingIfNeeded: 0x80 | ((scalar &>> 6) & 0x3F)))
                out.append(UInt8(truncatingIfNeeded: 0x80 | (scalar & 0x3F)))
            } else {
                out.append(UInt8(truncatingIfNeeded: 0xF0 | (scalar &>> 18)))
                out.append(UInt8(truncatingIfNeeded: 0x80 | ((scalar &>> 12) & 0x3F)))
                out.append(UInt8(truncatingIfNeeded: 0x80 | ((scalar &>> 6) & 0x3F)))
                out.append(UInt8(truncatingIfNeeded: 0x80 | (scalar & 0x3F)))
            }
        }

        static func unescapeKeyBytes(_ base: UnsafePointer<UInt8>, start: Int, end: Int) -> [UInt8] {
            var out: [UInt8] = []
            out.reserveCapacity(end &- start)
            var i = start
            while i < end {
                let b = base[i]
                if b != ._backslash {
                    out.append(b)
                    i &+= 1
                    continue
                }
                i &+= 1
                guard i < end else { break }
                let esc = base[i]
                i &+= 1
                switch esc {
                case ._quote, ._backslash, ._slash:
                    out.append(esc)
                case 0x62: out.append(0x08) // b
                case 0x66: out.append(0x0C) // f
                case 0x6E: out.append(0x0A) // n
                case 0x72: out.append(0x0D) // r
                case 0x74: out.append(0x09) // t
                case 0x75: // uXXXX
                    if let u1 = parseHex4(base, at: i, limit: end) {
                        i &+= 4
                        if u1 >= 0xD800 && u1 <= 0xDBFF,
                           i &+ 6 <= end,
                           base[i] == ._backslash,
                           base[i &+ 1] == 0x75,
                           let u2 = parseHex4(base, at: i &+ 2, limit: end),
                           u2 >= 0xDC00 && u2 <= 0xDFFF {
                            i &+= 6
                            let cp = 0x10000 &+ ((u1 &- 0xD800) &<< 10) &+ (u2 &- 0xDC00)
                            appendUTF8(cp, to: &out)
                        } else {
                            appendUTF8(u1, to: &out)
                        }
                    }
                default:
                    out.append(esc)
                }
            }
            return out
        }

        static func compareEntries(_ a: _SortEntry, _ b: _SortEntry, base: UnsafePointer<UInt8>) -> Bool {
            let aStart = a.keyStart &+ 1
            let aEnd = a.keyEnd &- 1
            let bStart = b.keyStart &+ 1
            let bEnd = b.keyEnd &- 1
            if !a.hasEscapes && !b.hasEscapes {
                let aLen = aEnd &- aStart
                let bLen = bEnd &- bStart
                let minLen = aLen < bLen ? aLen : bLen
                var i = 0
                while i < minLen {
                    let ba = base[aStart &+ i]
                    let bb = base[bStart &+ i]
                    if ba != bb { return ba < bb }
                    i &+= 1
                }
                if aLen != bLen { return aLen < bLen }
                return a.order < b.order
            }
            let ua = a.hasEscapes
                ? unescapeKeyBytes(base, start: aStart, end: aEnd)
                : Array(UnsafeBufferPointer(start: base.advanced(by: aStart), count: aEnd &- aStart))
            let ub = b.hasEscapes
                ? unescapeKeyBytes(base, start: bStart, end: bEnd)
                : Array(UnsafeBufferPointer(start: base.advanced(by: bStart), count: bEnd &- bStart))
            let minLen = ua.count < ub.count ? ua.count : ub.count
            var i = 0
            while i < minLen {
                if ua[i] != ub[i] { return ua[i] < ub[i] }
                i &+= 1
            }
            if ua.count != ub.count { return ua.count < ub.count }
            return a.order < b.order
        }

        private struct _SortParseFrame {
            let isObject: Bool
            var entries: [_SortEntry]
            var elems: [Int]
            var pendingKey: (start: Int, end: Int, hasEscapes: Bool)
        }

        private enum _EmitOp {
            case node(Int, isRoot: Bool)
            case arrayElem(Int, first: Bool)
            case arrayEnd
            case objectEntry(Int, first: Bool)
            case objectEnd(omitBraces: Bool)
        }

        mutating func scanKeyAndColon() -> (start: Int, end: Int, hasEscapes: Bool) {
            skipWS()
            let key = scanString()
            if failed { return (0, 0, false) }
            skipWS()
            guard pos < count && base[pos] == ._colon else {
                failed = true
                return (0, 0, false)
            }
            pos &+= 1
            return key
        }

        mutating func parseValue(depth _: Int) -> Int {
            var stack: [_SortParseFrame] = []
            while !failed {
                skipWS()
                guard pos < count && stack.count <= JSONWriter.maximumRecursionDepth &+ 8 else {
                    failed = true
                    return 0
                }
                let b = base[pos]
                var completedNode: Int
                if b == ._openbrace {
                    pos &+= 1
                    skipWS()
                    if pos < count && base[pos] == ._closebrace {
                        pos &+= 1
                        let idx = nodes.count
                        nodes.append(.object(startIdx: 0, count: 0))
                        completedNode = idx
                    } else {
                        let key = scanKeyAndColon()
                        if failed { return 0 }
                        stack.append(_SortParseFrame(isObject: true, entries: [], elems: [], pendingKey: key))
                        continue
                    }
                } else if b == ._openbracket {
                    pos &+= 1
                    skipWS()
                    if pos < count && base[pos] == ._closebracket {
                        pos &+= 1
                        let idx = nodes.count
                        nodes.append(.array(startIdx: 0, count: 0))
                        completedNode = idx
                    } else {
                        stack.append(_SortParseFrame(isObject: false, entries: [], elems: [], pendingKey: (0, 0, false)))
                        continue
                    }
                } else if b == ._quote {
                    let s = scanString()
                    if failed { return 0 }
                    let idx = nodes.count
                    nodes.append(.raw(start: s.start, end: s.end))
                    completedNode = idx
                } else {
                    let start = pos
                    while pos < count {
                        let c = base[pos]
                        if c == ._comma || c == ._closebracket || c == ._closebrace || c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D {
                            break
                        }
                        pos &+= 1
                    }
                    if pos == start {
                        failed = true
                        return 0
                    }
                    let idx = nodes.count
                    nodes.append(.raw(start: start, end: pos))
                    completedNode = idx
                }

                // Deliver completedNode up the stack until we hit a parent expecting another value.
                while true {
                    if stack.isEmpty {
                        return completedNode
                    }
                    let topIdx = stack.count &- 1
                    if stack[topIdx].isObject {
                        let pending = stack[topIdx].pendingKey
                        let order = stack[topIdx].entries.count
                        stack[topIdx].entries.append(_SortEntry(
                            keyStart: pending.start,
                            keyEnd: pending.end,
                            hasEscapes: pending.hasEscapes,
                            valueNode: completedNode,
                            order: order
                        ))
                        skipWS()
                        if pos < count && base[pos] == ._comma {
                            pos &+= 1
                            let nextKey = scanKeyAndColon()
                            if failed { return 0 }
                            stack[topIdx].pendingKey = nextKey
                            break
                        }
                        if pos < count && base[pos] == ._closebrace {
                            pos &+= 1
                            var frame = stack.removeLast()
                            let basePtr = self.base
                            frame.entries.sort { a, b in
                                Self.compareEntries(a, b, base: basePtr)
                            }
                            let startIdx = entryPool.count
                            entryPool.append(contentsOf: frame.entries)
                            let idx = nodes.count
                            nodes.append(.object(startIdx: startIdx, count: frame.entries.count))
                            completedNode = idx
                            continue
                        }
                        failed = true
                        return 0
                    } else {
                        stack[topIdx].elems.append(completedNode)
                        skipWS()
                        if pos < count && base[pos] == ._comma {
                            pos &+= 1
                            break
                        }
                        if pos < count && base[pos] == ._closebracket {
                            pos &+= 1
                            let frame = stack.removeLast()
                            let startIdx = childPool.count
                            childPool.append(contentsOf: frame.elems)
                            let idx = nodes.count
                            nodes.append(.array(startIdx: startIdx, count: frame.elems.count))
                            completedNode = idx
                            continue
                        }
                        failed = true
                        return 0
                    }
                }
            }
            return 0
        }

        func emit(nodeIdx rootIdx: Int, isRoot: Bool, assumesTopLevelDictionary: Bool, into writer: inout JSONWriter) {
            var ops: [_EmitOp] = [.node(rootIdx, isRoot: isRoot)]
            while let op = ops.popLast() {
                switch op {
                case .node(let idx, let nodeIsRoot):
                    switch nodes[idx] {
                    case .raw(let start, let end):
                        writer.write(pointer: base.advanced(by: start), count: end &- start)
                    case .array(let startIdx, let elemCount):
                        if elemCount == 0 {
                            writer.write("[]")
                            continue
                        }
                        writer.write(ascii: ._openbracket)
                        ops.append(.arrayEnd)
                        var j = elemCount &- 1
                        while j >= 0 {
                            ops.append(.arrayElem(childPool[startIdx &+ j], first: j == 0))
                            j &-= 1
                        }
                    case .object(let startIdx, let entryCount):
                        let omitBraces = nodeIsRoot && assumesTopLevelDictionary
                        if entryCount == 0 {
                            if !omitBraces {
                                writer.write("{}")
                            }
                            continue
                        }
                        if !omitBraces {
                            writer.write(ascii: ._openbrace)
                        } else if writer.pretty {
                            writer.omitRootObjectBraces = true
                        }
                        ops.append(.objectEnd(omitBraces: omitBraces))
                        var j = entryCount &- 1
                        while j >= 0 {
                            ops.append(.objectEntry(startIdx &+ j, first: j == 0))
                            j &-= 1
                        }
                    }
                case .arrayElem(let elemNodeIdx, let first):
                    writer.prepareForArrayElement(first: first)
                    ops.append(.node(elemNodeIdx, isRoot: false))
                case .arrayEnd:
                    writer.finishArray(empty: false)
                case .objectEntry(let entryIdx, let first):
                    let entry = entryPool[entryIdx]
                    writer.prepareForObjectKey(first: first)
                    writer.write(pointer: base.advanced(by: entry.keyStart), count: entry.keyEnd &- entry.keyStart)
                    writer.prepareForObjectValue()
                    ops.append(.node(entry.valueNode, isRoot: false))
                case .objectEnd(let omitBraces):
                    if !omitBraces {
                        writer.finishObject(empty: false)
                    } else {
                        writer.omitRootObjectBraces = false
                    }
                }
            }
        }
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    internal static func _sortJSONKeys(
        _ input: borrowing GrowableEncodingBytes,
        pretty: Bool,
        assumesTopLevelDictionary: Bool
    ) throws(CodingError.Encoding) -> GrowableEncodingBytes {
        let count = input._count
        if count == 0 {
            return GrowableEncodingBytes()
        }
        var sortedOut: GrowableEncodingBytes? = nil
        var sortFailed = false
        input.span.bytes.withUnsafeBytes { rawBuf in
            guard let rawBase = rawBuf.baseAddress else {
                sortFailed = true
                return
            }
            let base = rawBase.assumingMemoryBound(to: UInt8.self)
            var sorter = _JSONKeySorter(base: base, count: count)
            let rootIdx = sorter.parseValue(depth: 0)
            if !sorter.failed {
                sorter.skipWS()
                if sorter.pos != sorter.count {
                    sorter.failed = true
                }
            }
            guard !sorter.failed else {
                sortFailed = true
                return
            }
            let initialCap = pretty ? (count &+ (count &>> 1) &+ 16) : count
            var writer = JSONWriter(pretty: pretty, withoutEscapingSlashes: false, initialCapacity: initialCap)
            sorter.emit(nodeIdx: rootIdx, isRoot: true, assumesTopLevelDictionary: assumesTopLevelDictionary, into: &writer)
            var out = writer.data
            out._releaseIfEmpty()
            sortedOut = consume out
        }
        if sortFailed {
            throw CodingError.invalidEncodedValue(valueDescription: "invalid JSON encountered while sorting keys")
        }
        if let sortedOut = consume sortedOut {
            return sortedOut
        }
        throw CodingError.invalidEncodedValue(valueDescription: "invalid JSON encountered while sorting keys")
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension UnsafeMutablePointer<JSONDirectEncoder.CodingPathNode> {
    @inlinable
    @inline(__always)
    mutating func unwindToParent() {
        assert(self.pointee.parent != nil, "Can't unwind coding path past root")
        self = self.pointee.parent.unsafelyUnwrapped
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
@frozen
public struct JSONDirectEncoder: CommonEncoder, ~Copyable, ~Escapable {
    @frozen
    @usableFromInline
    struct CodingPathNode {
        @usableFromInline var parent: UnsafeMutablePointer<CodingPathNode>?
        /// 0 = root, 1 = array, 2 = emptyDictionary, 3 = borrowedDictionary.
        /// Trivially destructible (no stored `String?`) so container exit emits zero ARC releases.
        @usableFromInline var kind: UInt8
        @usableFromInline var arrayIndexOrCount: Int
        @usableFromInline var borrowedKeyBase: UnsafePointer<UInt8>?

        @inlinable
        @inline(__always)
        init(
            parent: UnsafeMutablePointer<CodingPathNode>?,
            kind: UInt8,
            arrayIndexOrCount: Int,
            borrowedKeyBase: UnsafePointer<UInt8>?
        ) {
            self.parent = parent
            self.kind = kind
            self.arrayIndexOrCount = arrayIndexOrCount
            self.borrowedKeyBase = borrowedKeyBase
        }

        @inlinable
        @inline(__always)
        static var root: Self {
            Self(parent: nil, kind: 0, arrayIndexOrCount: 0, borrowedKeyBase: nil)
        }

        @inlinable
        @inline(__always)
        static func array(_ index: Int, parent: UnsafeMutablePointer<CodingPathNode>) -> Self {
            Self(parent: parent, kind: 1, arrayIndexOrCount: index, borrowedKeyBase: nil)
        }

        @inlinable
        @inline(__always)
        static func emptyDictionary(parent: UnsafeMutablePointer<CodingPathNode>) -> Self {
            Self(parent: parent, kind: 2, arrayIndexOrCount: 0, borrowedKeyBase: nil)
        }

        @inlinable
        @inline(__always)
        static func newDictionaryNode(withParent parent: UnsafeMutablePointer<CodingPathNode>) -> Self {
            .emptyDictionary(parent: parent)
        }
        
        @inlinable
        @inline(__always)
        static func newArrayNode(withParent parent: UnsafeMutablePointer<CodingPathNode>) -> Self {
            .array(-1, parent: parent)
        }

        /// Sets a borrowed UTF-8 key buffer on a dictionary node.
        ///
        /// The caller must keep `key`'s backing storage alive for as long as this node holds `key`
        /// and must call `clearBorrowedDictionaryKey()` before `key` becomes invalid.
        @inlinable
        @inline(__always)
        mutating func setBorrowedDictionaryKey(_ key: UnsafeBufferPointer<UInt8>) {
            assert(kind == 2 || kind == 3, "Wrong node type")
            kind = 3
            borrowedKeyBase = key.baseAddress
            arrayIndexOrCount = key.count
        }

        /// Clears a borrowed key without touching ARC state so LLVM can dead-store-eliminate
        /// coding-path tracking around non-throwing fields.
        @inlinable
        @inline(__always)
        mutating func clearBorrowedDictionaryKey() {
            assert(kind == 2 || kind == 3, "Wrong node type")
            kind = 2
            borrowedKeyBase = nil
            arrayIndexOrCount = 0
        }

        /// Drops the current key of a dictionary node.
        @inlinable
        @inline(__always)
        mutating func clearDictionaryKey() {
            if kind >= 2 {
                kind = 2
                borrowedKeyBase = nil
                arrayIndexOrCount = 0
            }
        }

        @inlinable
        @inline(__always)
        mutating func incrementArrayIndex() {
            assert(kind == 1, "Wrong node type")
            arrayIndexOrCount &+= 1
        }

        @inlinable
        @inline(__always)
        mutating func setArrayIndex(_ index: Int) {
            assert(kind == 1, "Wrong node type")
            arrayIndexOrCount = index
        }

        @_optimize(size)
        func printCodingPathAddrs() {
            switch kind {
            case 0:
                print("root")
            case 1:
                if let parent {
                    parent.pointee.printCodingPathAddrs()
                    print("array: \(parent)")
                }
            default:
                if let parent {
                    parent.pointee.printCodingPathAddrs()
                    print("dict: \(parent)")
                }
            }
        }
        
        var pathComponents: [CodingPath.Component] {
            switch kind {
            case 0:
                return []
            case 1:
                var components = parent.unsafelyUnwrapped.pointee.pathComponents
                if arrayIndexOrCount != -1 {
                    components.append(.index(arrayIndexOrCount))
                }
                return components
            case 2:
                return parent.unsafelyUnwrapped.pointee.pathComponents
            default:
                // The buffer holds the key's unescaped UTF-8 (from a validated UTF8Span), not JSON text.
                var components = parent.unsafelyUnwrapped.pointee.pathComponents
                let keyString: String
                if let borrowedKeyBase, arrayIndexOrCount > 0 {
                    let span = Span<UInt8>(_unsafeStart: borrowedKeyBase, count: arrayIndexOrCount)
                    keyString = String(copying: UTF8Span(unchecked: span, isKnownASCII: false))
                } else {
                    keyString = ""
                }
                components.append(.stringKey(keyString))
                return components
            }
        }
        
        @usableFromInline
        var path: CodingPath {
            .init(self.pathComponents)
        }
    }

    @usableFromInline
    typealias Options = NewJSONEncoder.Options

    @usableFromInline
    internal let statePtr: UnsafeMutablePointer<State>

    @inlinable
    internal var state: State {
        @inline(__always) _read { yield statePtr.pointee }
        @inline(__always) _modify { yield &statePtr.pointee }
    }

    @inlinable
    @_lifetime(immortal)
    internal init(statePtr: UnsafeMutablePointer<State>) {
        self.statePtr = statePtr
    }
    
    @inlinable
    @inline(__always)
    public var _sortedKeys: Bool {
        state.options.sortedKeys
    }

    @inlinable
    public var codingPath: CodingPath {
        state.currentTopCodingPathNode.pointee.path
    }

    public func printCodingPathAddrs() {
        self.state.currentTopCodingPathNode.pointee.printCodingPathAddrs()
    }
    
    @inlinable
    public mutating func encodeNil() throws(CodingError.Encoding) {
        state.writer.data.reserveCapacity(state.writer.data._count &+ 4)
        JSONWriter._storeNull(at: state.writer.data._freePointer)
        state.writer.data._count &+= 4
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encode(_ bool: Bool) throws(CodingError.Encoding) {
        state.writer.data.reserveCapacity(state.writer.data._count &+ 5)
        let dst = state.writer.data._freePointer
        if bool {
            JSONWriter._storeTrue(at: dst)
            state.writer.data._count &+= 4
        } else {
            JSONWriter._storeFalse(at: dst)
            state.writer.data._count &+= 5
        }
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encode(_ value: Int) throws(CodingError.Encoding) {
        self.state.writer.writeInteger(value)
    }
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encode(_ value: Int8) throws(CodingError.Encoding) {
        self.state.writer.writeInteger(value)
    }
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encode(_ value: Int16) throws(CodingError.Encoding) {
        self.state.writer.writeInteger(value)
    }
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encode(_ value: Int32) throws(CodingError.Encoding) {
        self.state.writer.writeInteger(value)
    }
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encode(_ value: Int64) throws(CodingError.Encoding) {
        self.state.writer.writeInteger(value)
    }
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encode(_ value: Int128) throws(CodingError.Encoding) {
        self.state.writer.writeInteger(value)
    }
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encode(_ value: UInt) throws(CodingError.Encoding) {
        self.state.writer.writeInteger(value)
    }
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encode(_ value: UInt8) throws(CodingError.Encoding) {
        self.state.writer.writeInteger(value)
    }
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encode(_ value: UInt16) throws(CodingError.Encoding) {
        self.state.writer.writeInteger(value)
    }
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encode(_ value: UInt32) throws(CodingError.Encoding) {
        self.state.writer.writeInteger(value)
    }
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encode(_ value: UInt64) throws(CodingError.Encoding) {
        self.state.writer.writeInteger(value)
    }
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encode(_ value: UInt128) throws(CodingError.Encoding) {
        self.state.writer.writeInteger(value)
    }
    
    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _encodeNonConformingFloat<T: BinaryFloatingPoint>(_ value: T) throws(CodingError.Encoding) {
        let nonConforming: String?
        do {
            nonConforming = try state.options.nonConformingFloatEncodingStrategy.handleNonConformingFloat(value)
        } catch {
            throw Self._nonConformingFloatError(value, at: self.codingPath)
        }
        if let string = nonConforming {
            self.state.writer.serializeString(string, checkForEscapes: true)
        } else {
            throw Self._nonConformingFloatError(value, at: self.codingPath)
        }
    }

    @usableFromInline
    @inline(never)
    internal static func _nonConformingFloatError<T: BinaryFloatingPoint>(_ value: T, at codingPath: CodingPath) -> CodingError.Encoding {
        let description = value.isNaN ? "NaN" : (value < 0 ? "-infinity" : "infinity")
        return CodingError.invalidEncodedValue(valueDescription: description, at: codingPath)
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func encode(_ value: Float) throws(CodingError.Encoding) {
        if _fastPath((value.bitPattern & 0x7F80_0000) != 0x7F80_0000) {
            self.state.writer.writeFiniteFloat(value)
            return
        }
        try _encodeNonConformingFloat(value)
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func encode(_ value: Double) throws(CodingError.Encoding) {
        if _fastPath((value.bitPattern & 0x7FF0_0000_0000_0000) != 0x7FF0_0000_0000_0000) {
            self.state.writer.writeFiniteDouble(value)
            return
        }
        try _encodeNonConformingFloat(value)
    }
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encode(arbitraryPrecisionNumber: UTF8Span) throws(CodingError.Encoding) {
        self.state.writer.serializeSimpleStringContentsSpan(arbitraryPrecisionNumber)
    }

    /// Writes caller-validated raw JSON UTF-8 bytes directly to the output stream without quoting, escaping,
    /// or validation.
    ///
    /// - Important: The caller guarantees that `bytes` is exactly one complete, well-formed JSON value
    ///   (RFC 8259) encoded as valid UTF-8, with no leading or trailing bytes. Only emptiness is checked.
    ///   Passing anything else silently produces malformed output. Use this only for bytes produced by a
    ///   validating parser (for example `JSONDecoderProtocol.withRawJSONBytes(_:)`); otherwise use
    ///   `encodeValidatedRawJSON(_:)`.
    /// - Throws: `CodingError.Encoding` if `bytes` is empty.
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encodeUncheckedRawJSON(_ bytes: RawSpan) throws(CodingError.Encoding) {
        guard !bytes.isEmpty else {
            throw CodingError.invalidEncodedValue(valueDescription: "empty raw JSON", at: self.codingPath)
        }
        self.state.hasPotentiallyUnsortedObject = true
        self.state.writer.write(buffer: bytes)
    }

    /// Writes caller-validated raw JSON UTF-8 bytes without validation; see the `RawSpan` overload for the contract.
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encodeUncheckedRawJSON(_ bytes: Span<UInt8>) throws(CodingError.Encoding) {
        try self.encodeUncheckedRawJSON(bytes.bytes)
    }

    /// Validates `bytes` as exactly one complete JSON value and writes it without re-escaping.
    ///
    /// Validation uses the strict `NewJSONDecoder` grammar: malformed JSON, invalid UTF-8, trailing commas,
    /// and any non-whitespace bytes after the value are rejected. Leading and trailing JSON whitespace is
    /// accepted and trimmed from the output. Validation runs in-place over `bytes` with zero heap allocations.
    /// - Throws: `CodingError.Encoding` (`invalidValue`) if `bytes` is not a single well-formed JSON value.
    @_optimize(size)
    @_lifetime(self: copy self)
    public mutating func encodeValidatedRawJSON(_ bytes: RawSpan) throws(CodingError.Encoding) {
        var reader = JSONParserDecoder.ParserState.DocumentReader(bytes: bytes)
        let start: Int
        let end: Int
        do throws(JSONError) {
            _ = try reader.consumeWhitespaceAndPeek()
            start = reader.readOffset
            let allASCII = try reader.validateAndSkipValue(
                maxDepth: JSONParserDecoder.maximumRecursionDepth,
                allowTrailingCommas: false
            )
            end = reader.readOffset
            if !allASCII {
                let rawSlice = bytes.extracting(unchecked: start..<end)
                let byteSpan = Span<UInt8>(_bytes: rawSlice)
                do {
                    _ = try UTF8Span(validating: byteSpan)
                } catch {
                    throw JSONError.cannotConvertInputStringDataToUTF8(
                        location: .countingLinesAndColumns(upTo: start, in: bytes)
                    )
                }
            }
            if let nonWhitespace = try reader.consumeWhitespaceAndPeek(allowingEOF: true) {
                throw JSONError.unexpectedCharacter(
                    context: "after top-level values",
                    ascii: nonWhitespace,
                    location: reader.sourceLocation
                )
            }
        } catch {
            let decodingError = error.at(.init([]))
#if hasFeature(Embedded)
            throw CodingError.invalidEncodedValue(valueDescription: "invalid raw JSON", at: self.codingPath)
#else
            throw CodingError.invalidEncodedValue(
                valueDescription: "invalid raw JSON",
                at: self.codingPath,
                debugDescription: String(describing: decodingError)
            )
#endif
        }
        self.state.hasPotentiallyUnsortedObject = true
        self.state.writer.write(buffer: bytes.extracting(unchecked: start..<end))
    }

    /// Validates `bytes` as exactly one complete JSON value and writes it; see the `RawSpan` overload.
    @_lifetime(self: copy self)
    public mutating func encodeValidatedRawJSON(_ bytes: Span<UInt8>) throws(CodingError.Encoding) {
        try self.encodeValidatedRawJSON(bytes.bytes)
    }

    /// Deprecated spelling of `encodeUncheckedRawJSON(_:)`; performs no validation.
    @available(*, deprecated, renamed: "encodeUncheckedRawJSON(_:)", message: "Bytes are not validated. Use encodeUncheckedRawJSON(_:) for parser-validated bytes or encodeValidatedRawJSON(_:) otherwise.")
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encodeRawJSON(_ bytes: RawSpan) throws(CodingError.Encoding) {
        try self.encodeUncheckedRawJSON(bytes)
    }

    /// Deprecated spelling of `encodeUncheckedRawJSON(_:)`; performs no validation.
    @available(*, deprecated, renamed: "encodeUncheckedRawJSON(_:)", message: "Bytes are not validated. Use encodeUncheckedRawJSON(_:) for parser-validated bytes or encodeValidatedRawJSON(_:) otherwise.")
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encodeRawJSON(_ bytes: Span<UInt8>) throws(CodingError.Encoding) {
        try self.encodeUncheckedRawJSON(bytes.bytes)
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func encodeString(_ string: String) throws(CodingError.Encoding) {
        state.writer.serializeString(string, checkForEscapes: true)
    }
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encodeString(_ span: UTF8Span) throws(CodingError.Encoding) {
        state.writer.serializeStringSpan(span, checkForEscapes: true)
    }
    
    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _encodeUInt8SpanAsArray(_ span: RawSpan) throws(CodingError.Encoding) {
        let byteCount = span.byteCount
        if _fastPath(!state.writer.pretty) {
            guard state.depth < JSONWriter.maximumRecursionDepth else {
                throw JSONError.tooManyNestedArraysOrDictionaries().at(self.codingPath, encodingValueDescription: "bytes")
            }
            // Worst-case compact size: '[' + up to 4 bytes per UInt8 ("255,") + ']' (for byteCount > 0, max is 4*N + 1).
            let (scaled, mulOverflow) = byteCount.multipliedReportingOverflow(by: 4)
            if !mulOverflow {
                let (withBrackets, brOverflow) = scaled.addingReportingOverflow(2)
                if !brOverflow {
                    let (needed, addOverflow) = state.writer.data._count.addingReportingOverflow(withBrackets)
                    if !addOverflow {
                        if byteCount == 0 {
                            state.writer.data.reserveCapacity(needed)
                            state.writer.data._appendUnchecked(._openbracket)
                            state.writer.data._appendUnchecked(._closebracket)
                            return
                        }
                        span.withUnsafeBytes { rawBuf in
                            let ptr = rawBuf.baseAddress.unsafelyUnwrapped.assumingMemoryBound(to: UInt8.self)
                            Self._writeCompactBytesLoop(writer: &self.statePtr.pointee.writer, ptr: ptr, count: byteCount)
                        }
                        return
                    }
                }
            }
            // Overflow fallback (unrealistic byteCount > ~2^61): fall through to incremental writer.
        } else if byteCount > 0 {
            let (scaled, mulOverflow) = byteCount.multipliedReportingOverflow(by: 4)
            if !mulOverflow {
                let (needed, addOverflow) = state.writer.data._count.addingReportingOverflow(scaled)
                if !addOverflow {
                    state.writer.data.reserveCapacity(needed)
                }
            }
        }
        
        do {
            try state.writer.prepareForArray(depth: state.depth)
        } catch {
            throw error.at(self.codingPath, encodingValueDescription: "bytes")
        }
        
        var isEmpty = true
        state.depth &+= 1
        defer {
            state.depth &-= 1
            state.writer.finishArray(empty: isEmpty)
        }
        
        span.withUnsafeBytes { bytes in
            var byteIter = bytes.makeIterator()
            guard let first = byteIter.next() else {
                return
            }
            
            isEmpty = false
            state.writer.prepareForArrayElement(first: true)
            state.writer.writeInteger(first)
            
            while let byte = byteIter.next() {
                state.writer.prepareForArrayElement(first: false)
                state.writer.writeInteger(byte)
            }
        }
    }

    @_lifetime(self: copy self)
    public mutating func encodeBytes(_ span: RawSpan) throws(CodingError.Encoding) {
        if state.options.bytesEncodingStrategy == .base64 {
            state.writer.writeBase64String(span)
            return
        }
        try _encodeUInt8SpanAsArray(span)
    }
    
    @_lifetime(self: copy self)
    public mutating func encodeBytes(_ bytes: [UInt8]) throws(CodingError.Encoding) {
        try self.encodeBytes(bytes.span.bytes)
    }
    
    @usableFromInline
    @inline(never)
    @_lifetime(self: copy self)
    internal mutating func _beginDictionaryBodyFrame() throws(CodingError.Encoding) -> (omitBraces: Bool, savedPathCount: Int) {
        guard _fastPath(state.depth < JSONWriter.maximumRecursionDepth) else {
            throw _tooManyNestedError("dictionary")
        }
        let omitBraces = state.depth == 0 && state.options.assumesTopLevelDictionary
        if _fastPath(!omitBraces) {
            state.writer.write(ascii: ._openbrace)
        } else if _slowPath(state.writer.pretty) {
            state.writer.omitRootObjectBraces = true
        }
        let savedPathCount = state.codingPathCount
        _ = state._pushDictionaryCodingPathNode()
        state.depth &+= 1
        return (omitBraces, savedPathCount)
    }

    @usableFromInline
    @inline(never)
    @_lifetime(self: copy self)
    internal mutating func _abortDictionaryBodyFrame(omitBraces: Bool, wroteAnyKey: Bool, savedPathCount: Int) {
        state.depth &-= 1
        if wroteAnyKey && state.writer.pretty && !omitBraces {
            state.writer.decIndent()
        }
        if _slowPath(omitBraces) {
            state.writer.omitRootObjectBraces = false
        }
        state._popCodingPathNodes(to: savedPathCount)
    }

    @usableFromInline
    @inline(never)
    @_lifetime(self: copy self)
    internal mutating func _endDictionaryBodyFrame(omitBraces: Bool, isEmpty: Bool, savedPathCount: Int) {
        state.depth &-= 1
        if _fastPath(!omitBraces) {
            if _fastPath(!state.writer.pretty) {
                state.writer.write(ascii: ._closebrace)
            } else {
                state.writer.finishObject(empty: isEmpty)
            }
        } else {
            state.writer.omitRootObjectBraces = false
        }
        state._popCodingPathNodes(to: savedPathCount)
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func encodeDictionary(_ closure: (inout DictionaryEncoder) throws(CodingError.Encoding) -> Void) throws(CodingError.Encoding) {
        state.hasPotentiallyUnsortedObject = true
        try _encodeDictionaryBody(closure)
    }

    @inlinable
    @_lifetime(self: copy self)
    internal mutating func _encodeDictionaryBody(_ closure: (inout DictionaryEncoder) throws(CodingError.Encoding) -> Void) throws(CodingError.Encoding) {
        let (omitBraces, savedPathCount) = try _beginDictionaryBodyFrame()
        var encoder = DictionaryEncoder(statePtr: self.statePtr)
        do throws(CodingError.Encoding) {
            try closure(&encoder)
        } catch {
            _abortDictionaryBodyFrame(omitBraces: omitBraces, wroteAnyKey: encoder.encodedFirstKey, savedPathCount: savedPathCount)
            throw error
        }
        _endDictionaryBodyFrame(omitBraces: omitBraces, isEmpty: !encoder.encodedFirstKey, savedPathCount: savedPathCount)
    }

    @usableFromInline
    @inline(never)
    @_lifetime(self: copy self)
    internal mutating func _beginArrayFrame() throws(CodingError.Encoding) -> (savedPathCount: Int, arrayNodeIndex: Int) {
        guard _fastPath(state.depth < JSONWriter.maximumRecursionDepth) else {
            throw _tooManyNestedError("array")
        }
        state.writer.write(ascii: ._openbracket)
        let savedPathCount = state.codingPathCount
        let arrayNodeIndex = state._pushArrayCodingPathNode()
        state.depth &+= 1
        return (savedPathCount, arrayNodeIndex)
    }

    @usableFromInline
    @inline(never)
    @_lifetime(self: copy self)
    internal mutating func _abortArrayFrame(wroteAnyValue: Bool, savedPathCount: Int) {
        state.depth &-= 1
        if wroteAnyValue && state.writer.pretty {
            state.writer.decIndent()
        }
        state._popCodingPathNodes(to: savedPathCount)
    }

    @usableFromInline
    @inline(never)
    @_lifetime(self: copy self)
    internal mutating func _endArrayFrame(isEmpty: Bool, savedPathCount: Int) {
        state.depth &-= 1
        if _fastPath(!state.writer.pretty) {
            state.writer.write(ascii: ._closebracket)
        } else {
            state.writer.finishArray(empty: isEmpty)
        }
        state._popCodingPathNodes(to: savedPathCount)
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encodeArray(_ closure: (inout ArrayEncoder) throws(CodingError.Encoding) -> Void) throws(CodingError.Encoding) {
        let (savedPathCount, arrayNodeIndex) = try _beginArrayFrame()
        var encoder = ArrayEncoder(statePtr: self.statePtr, codingPathIndex: arrayNodeIndex)
        do throws(CodingError.Encoding) {
            try closure(&encoder)
        } catch {
            _abortArrayFrame(wroteAnyValue: encoder.elementIndex >= 0, savedPathCount: savedPathCount)
            throw error
        }
        _endArrayFrame(isEmpty: encoder.elementIndex < 0, savedPathCount: savedPathCount)
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _encodeArrayOutlined(_ closure: (inout ArrayEncoder) throws(CodingError.Encoding) -> Void) throws(CodingError.Encoding) {
        try encodeArray(closure)
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _encodeDictionaryOutlined(_ closure: (inout DictionaryEncoder) throws(CodingError.Encoding) -> Void) throws(CodingError.Encoding) {
        try encodeDictionary(closure)
    }
    
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _beginEnumCase(_ name: UTF8Span, checkForEscapes: Bool) throws(CodingError.Encoding) -> Bool {
        let omitBraces = state.depth == 0 && state.options.assumesTopLevelDictionary
        if _fastPath(!omitBraces) {
            do {
                try state.writer.prepareForObject(depth: state.depth)
            } catch {
                throw _tooManyNestedError("enum case")
            }
        } else {
            guard state.depth < JSONWriter.maximumRecursionDepth else {
                throw _tooManyNestedError("enum case")
            }
            if state.writer.pretty {
                state.writer.omitRootObjectBraces = true
            }
        }
        state.depth += 1
        state.writer.prepareForObjectKey(first: true)
        state.writer.serializeStringSpan(name, checkForEscapes: checkForEscapes)
        state.writer.prepareForObjectValue()
        return omitBraces
    }

    @inline(never)
    @_lifetime(self: copy self)
    internal mutating func _encodeEnumCase(_ name: UTF8Span, checkForEscapes: Bool) throws(CodingError.Encoding) {
        let omitBraces = state.depth == 0 && state.options.assumesTopLevelDictionary
        if _fastPath(!state.writer.pretty && state.depth &+ 1 < JSONWriter.maximumRecursionDepth) {
            name.span.withUnsafeBufferPointer { buf in
                let len = buf.count
                state.writer.data.reserveCapacity(state.writer.data._count &+ len &+ 7)
                if _fastPath(!omitBraces) {
                    state.writer.data._appendUnchecked(._openbrace)
                }
                if len == 0 || buf.baseAddress == nil {
                    if _fastPath(!omitBraces) {
                        let lit: StaticString = "\"\":{}}"
                        state.writer.data._appendUnchecked(from: UnsafeRawPointer(lit.utf8Start), count: 6)
                    } else {
                        let lit: StaticString = "\"\":{}"
                        state.writer.data._appendUnchecked(from: UnsafeRawPointer(lit.utf8Start), count: 5)
                    }
                } else if !checkForEscapes {
                    state.writer.data._appendUnchecked(._quote)
                    JSONWriter._copySmallBytes(state.writer.data._freePointer, from: UnsafeRawPointer(buf.baseAddress.unsafelyUnwrapped), count: len)
                    state.writer.data._count &+= len
                    let dst = state.writer.data._freePointer
                    dst.storeBytes(of: ._quote, toByteOffset: 0, as: UInt8.self)
                    dst.storeBytes(of: ._colon, toByteOffset: 1, as: UInt8.self)
                    dst.storeBytes(of: ._openbrace, toByteOffset: 2, as: UInt8.self)
                    dst.storeBytes(of: ._closebrace, toByteOffset: 3, as: UInt8.self)
                    if _fastPath(!omitBraces) {
                        dst.storeBytes(of: ._closebrace, toByteOffset: 4, as: UInt8.self)
                        state.writer.data._count &+= 5
                    } else {
                        state.writer.data._count &+= 4
                    }
                } else {
                    state.writer._writeQuotedBytesReserved(
                        buf.baseAddress.unsafelyUnwrapped,
                        count: len,
                        escapeSlash: !state.writer.withoutEscapingSlashes,
                        appendColon: true
                    )
                    state.writer.data.reserveCapacity(state.writer.data._count &+ 3)
                    let dst = state.writer.data._freePointer
                    dst.storeBytes(of: ._openbrace, toByteOffset: 0, as: UInt8.self)
                    dst.storeBytes(of: ._closebrace, toByteOffset: 1, as: UInt8.self)
                    if _fastPath(!omitBraces) {
                        dst.storeBytes(of: ._closebrace, toByteOffset: 2, as: UInt8.self)
                        state.writer.data._count &+= 3
                    } else {
                        state.writer.data._count &+= 2
                    }
                }
            }
            return
        }
        let omitted = try _beginEnumCase(name, checkForEscapes: checkForEscapes)
        do {
            try state.writer.prepareForObject(depth: state.depth)
        } catch {
            state.depth -= 1
            if state.writer.pretty && !omitted {
                state.writer.decIndent()
            }
            if omitted {
                state.writer.omitRootObjectBraces = false
            }
            throw _tooManyNestedError("associated values")
        }
        state.writer.finishObject(empty: true)
        state.depth -= 1
        if _fastPath(!omitted) {
            state.writer.finishObject(empty: false)
        } else {
            state.writer.omitRootObjectBraces = false
        }
    }

    @inline(never)
    @_lifetime(self: copy self)
    internal mutating func _encodeEnumCase(
        _ name: UTF8Span,
        checkForEscapes: Bool,
        associatedValueCount: Int,
        _ associatedValueClosure: (inout StructEncoder) throws(CodingError.Encoding) -> Void
    ) throws(CodingError.Encoding) {
        let omitted = try _beginEnumCase(name, checkForEscapes: checkForEscapes)

        // Note: encodeStructFields will handle its own depth increment/decrement
        do {
            try self.encodeStructFields(count: associatedValueCount, associatedValueClosure)
        } catch {
            state.depth -= 1
            if state.writer.pretty && !omitted {
                state.writer.decIndent()
            }
            if omitted {
                state.writer.omitRootObjectBraces = false
            }
            throw error
        }

        state.depth -= 1
        if _fastPath(!omitted) {
            state.writer.finishObject(empty: false)
        } else {
            state.writer.omitRootObjectBraces = false
        }
    }

    // Overload for enums with no associated values.
    @_optimize(size)
    @_lifetime(self: copy self)
    public mutating func encodeEnumCase(_ name: UTF8Span) throws(CodingError.Encoding) {
        try _encodeEnumCase(name, checkForEscapes: true)
    }

    @_optimize(size)
    @_lifetime(self: copy self)
    public mutating func encodeEnumCase(_ name: UTF8Span, associatedValueCount: Int, _ associatedValueClosure: (inout StructEncoder) throws(CodingError.Encoding) -> Void) throws(CodingError.Encoding) {
        try _encodeEnumCase(name, checkForEscapes: true, associatedValueCount: associatedValueCount, associatedValueClosure)
    }

    /// Compile-time-safe `StaticString` enum case encoder (no runtime escape scan).
    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _encodeEnumCaseSafe(_ key: StaticString) throws(CodingError.Encoding) {
        if _fastPath(key.hasPointerRepresentation) {
            let span = Span<UInt8>(_unsafeStart: key.utf8Start, count: key.utf8CodeUnitCount)
            try _encodeEnumCase(UTF8Span(unchecked: span, isKnownASCII: key.isASCII), checkForEscapes: false)
            return
        }
        try key._withUTF8SpanScalarSlow { span throws(CodingError.Encoding) in
            try self._encodeEnumCase(span, checkForEscapes: false)
        }
    }

    /// Compile-time-safe `StaticString` enum case encoder with associated values (no runtime escape scan).
    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _encodeEnumCaseSafe(
        _ key: StaticString,
        associatedValueCount: Int,
        _ associatedValueClosure: (inout StructEncoder) throws(CodingError.Encoding) -> Void
    ) throws(CodingError.Encoding) {
        if _fastPath(key.hasPointerRepresentation) {
            let span = Span<UInt8>(_unsafeStart: key.utf8Start, count: key.utf8CodeUnitCount)
            try _encodeEnumCase(UTF8Span(unchecked: span, isKnownASCII: key.isASCII), checkForEscapes: false, associatedValueCount: associatedValueCount, associatedValueClosure)
            return
        }
        try key._withUTF8SpanScalarSlow { span throws(CodingError.Encoding) in
            try self._encodeEnumCase(span, checkForEscapes: false, associatedValueCount: associatedValueCount, associatedValueClosure)
        }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encodeEnumCase(_ field: some JSONOptimizedEncodingField) throws(CodingError.Encoding) {
        try _encodeEnumCaseSafe(field.staticString)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encodeEnumCase(
        _ field: some JSONOptimizedEncodingField,
        associatedValueCount: Int,
        _ associatedValueClosure: (inout StructEncoder) throws(CodingError.Encoding) -> Void
    ) throws(CodingError.Encoding) {
        try _encodeEnumCaseSafe(field.staticString, associatedValueCount: associatedValueCount, associatedValueClosure)
    }
    
    @usableFromInline
    @inline(never)
    @_optimize(size)
    internal func _tooManyNestedError(_ description: StaticString) -> CodingError.Encoding {
        JSONError.tooManyNestedArraysOrDictionaries().at(self.codingPath, encodingValueDescription: String(describing: description))
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _encodeNonConformingFloatInArray<T: BinaryFloatingPoint>(
        at index: Int,
        value: T,
        enclosingFieldKey: StaticString? = nil,
        isPreformattedPrefix: Bool = false
    ) throws(CodingError.Encoding) {
        let dictNodeIndex = state.codingPathCount &- 1
        if let enclosingFieldKey, enclosingFieldKey.hasPointerRepresentation {
            let keyBuf: UnsafeBufferPointer<UInt8>
            if isPreformattedPrefix {
                let slice = JSONWriter._rawKeySlice(fromPreformattedPrefix: enclosingFieldKey)
                keyBuf = UnsafeBufferPointer(start: slice.ptr, count: slice.count)
            } else {
                keyBuf = UnsafeBufferPointer(start: enclosingFieldKey.utf8Start, count: enclosingFieldKey.utf8CodeUnitCount)
            }
            state.codingPathNodes[dictNodeIndex].setBorrowedDictionaryKey(keyBuf)
        }
        let savedPathCount = state.codingPathCount
        let arrayNodeIdx = state._pushArrayCodingPathNode()
        state._setCodingPathArrayIndex(at: arrayNodeIdx, index)
        do throws(CodingError.Encoding) {
            try _encodeNonConformingFloat(value)
            state._popCodingPathNodes(to: savedPathCount)
            if enclosingFieldKey != nil {
                state.codingPathNodes[dictNodeIndex].clearBorrowedDictionaryKey()
            }
        } catch {
            state._popCodingPathNodes(to: savedPathCount)
            if enclosingFieldKey != nil {
                state.codingPathNodes[dictNodeIndex].clearBorrowedDictionaryKey()
            }
            throw error
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _encodeCompactDoubleBuffer(
        _ buf: UnsafeBufferPointer<Double>,
        enclosingFieldKey: StaticString? = nil,
        isPreformattedPrefix: Bool = false
    ) throws(CodingError.Encoding) {
        guard state.depth < JSONWriter.maximumRecursionDepth else {
            throw _tooManyNestedError("array")
        }
        let count = buf.count
        if count == 0 {
            state.writer.data.reserveCapacity(state.writer.data._count &+ 2)
            state.writer.data._appendUnchecked(._openbracket)
            state.writer.data._appendUnchecked(._closebracket)
            return
        }
        let base = buf.baseAddress.unsafelyUnwrapped
        if count == 2 {
            let v0 = base[0]
            let v1 = base[1]
            if _fastPath(((v0.bitPattern & 0x7FF0_0000_0000_0000) != 0x7FF0_0000_0000_0000) &&
                         ((v1.bitPattern & 0x7FF0_0000_0000_0000) != 0x7FF0_0000_0000_0000)) {
                state.writer.data.reserveCapacity(state.writer.data._count &+ 76)
                state.writer.data._appendUnchecked(._openbracket)
                state.writer.writeFiniteDoubleReserved(v0)
                state.writer.data._appendUnchecked(._comma)
                state.writer.writeFiniteDoubleReserved(v1)
                state.writer.data._appendUnchecked(._closebracket)
                return
            }
        }
        let est = count <= 1_048_576 ? (count &* 16 &+ 64) : 16_777_216
        state.writer.data.reserveCapacity(state.writer.data._count &+ est)
        state.writer.data._appendUnchecked(._openbracket)
        var i = 0
        while i < count {
            if _slowPath(state.writer.data._capacity &- state.writer.data._count < 40) {
                state.writer.data._grow(ensuringCapacity: state.writer.data._count &+ 40)
            }
            if i > 0 {
                state.writer.data._appendUnchecked(._comma)
            }
            let v = base[i]
            if _fastPath((v.bitPattern & 0x7FF0_0000_0000_0000) != 0x7FF0_0000_0000_0000) {
                state.writer.writeFiniteDoubleReserved(v)
            } else {
                try _encodeNonConformingFloatInArray(at: i, value: v, enclosingFieldKey: enclosingFieldKey, isPreformattedPrefix: isPreformattedPrefix)
            }
            i &+= 1
        }
        state.writer.data.reserveCapacity(state.writer.data._count &+ 1)
        state.writer.data._appendUnchecked(._closebracket)
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _encodeCompactDoubleArray(_ array: [Double], enclosingFieldKey: StaticString? = nil, isPreformattedPrefix: Bool = false) throws(CodingError.Encoding) {
        var caught: CodingError.Encoding?
        array.withUnsafeBufferPointer { buf in
            do throws(CodingError.Encoding) {
                try self._encodeCompactDoubleBuffer(buf, enclosingFieldKey: enclosingFieldKey, isPreformattedPrefix: isPreformattedPrefix)
            } catch { caught = error }
        }
        if let caught { throw caught }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _encodeCompactFloatBuffer(
        _ buf: UnsafeBufferPointer<Float>,
        enclosingFieldKey: StaticString? = nil,
        isPreformattedPrefix: Bool = false
    ) throws(CodingError.Encoding) {
        guard state.depth < JSONWriter.maximumRecursionDepth else {
            throw _tooManyNestedError("array")
        }
        let count = buf.count
        if count == 0 {
            state.writer.data.reserveCapacity(state.writer.data._count &+ 2)
            state.writer.data._appendUnchecked(._openbracket)
            state.writer.data._appendUnchecked(._closebracket)
            return
        }
        let est = count <= 1_048_576 ? (count &* 12 &+ 64) : 12_582_912
        state.writer.data.reserveCapacity(state.writer.data._count &+ est)
        state.writer.data._appendUnchecked(._openbracket)
        let base = buf.baseAddress.unsafelyUnwrapped
        var i = 0
        while i < count {
            if _slowPath(state.writer.data._capacity &- state.writer.data._count < 40) {
                state.writer.data._grow(ensuringCapacity: state.writer.data._count &+ 40)
            }
            if i > 0 {
                state.writer.data._appendUnchecked(._comma)
            }
            let v = base[i]
            if _fastPath((v.bitPattern & 0x7F80_0000) != 0x7F80_0000) {
                state.writer.writeFiniteFloatReserved(v)
            } else {
                try _encodeNonConformingFloatInArray(at: i, value: v, enclosingFieldKey: enclosingFieldKey, isPreformattedPrefix: isPreformattedPrefix)
            }
            i &+= 1
        }
        state.writer.data.reserveCapacity(state.writer.data._count &+ 1)
        state.writer.data._appendUnchecked(._closebracket)
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _encodeCompactFloatArray(_ array: [Float], enclosingFieldKey: StaticString? = nil, isPreformattedPrefix: Bool = false) throws(CodingError.Encoding) {
        var caught: CodingError.Encoding?
        array.withUnsafeBufferPointer { buf in
            do throws(CodingError.Encoding) {
                try self._encodeCompactFloatBuffer(buf, enclosingFieldKey: enclosingFieldKey, isPreformattedPrefix: isPreformattedPrefix)
            } catch { caught = error }
        }
        if let caught { throw caught }
    }

    @inline(__always)
    private static func _writeCompactBytesLoop(writer: inout JSONWriter, ptr: UnsafePointer<UInt8>, count: Int) {
        writer.data.reserveCapacity(writer.data._count &+ count &* 4 &+ 2)
        writer.data._appendUnchecked(._openbracket)
        if count > 0 {
            writer._writeUInt8Reserved(ptr[0])
            var i = 1
            while i < count {
                writer.data._appendUnchecked(._comma)
                writer._writeUInt8Reserved(ptr[i])
                i &+= 1
            }
        }
        writer.data._appendUnchecked(._closebracket)
    }

    @inline(__always)
    private static func _writeCompactUInt64Loop(writer: inout JSONWriter, buf: UnsafeBufferPointer<UInt64>) {
        let count = buf.count
        if count == 0 {
            writer.data.reserveCapacity(writer.data._count &+ 2)
            writer.data._appendUnchecked(._openbracket)
            writer.data._appendUnchecked(._closebracket)
            return
        }
        let est = count <= 1_048_576 ? (count &* 8 &+ 32) : 8_388_608
        writer.data.reserveCapacity(writer.data._count &+ est)
        writer.data._appendUnchecked(._openbracket)
        let base = buf.baseAddress.unsafelyUnwrapped
        var i = 0
        while i < count {
            if _slowPath(writer.data._capacity &- writer.data._count < 24) {
                writer.data._grow(ensuringCapacity: writer.data._count &+ 24)
            }
            if i > 0 {
                writer.data._appendUnchecked(._comma)
            }
            writer._writeUInt64Reserved(base[i])
            i &+= 1
        }
        writer.data.reserveCapacity(writer.data._count &+ 1)
        writer.data._appendUnchecked(._closebracket)
    }

    @inline(__always)
    private static func _writeCompactInt64Loop(writer: inout JSONWriter, buf: UnsafeBufferPointer<Int64>) {
        let count = buf.count
        if count == 0 {
            writer.data.reserveCapacity(writer.data._count &+ 2)
            writer.data._appendUnchecked(._openbracket)
            writer.data._appendUnchecked(._closebracket)
            return
        }
        let est = count <= 1_048_576 ? (count &* 8 &+ 32) : 8_388_608
        writer.data.reserveCapacity(writer.data._count &+ est)
        writer.data._appendUnchecked(._openbracket)
        let base = buf.baseAddress.unsafelyUnwrapped
        var i = 0
        while i < count {
            if _slowPath(writer.data._capacity &- writer.data._count < 24) {
                writer.data._grow(ensuringCapacity: writer.data._count &+ 24)
            }
            if i > 0 {
                writer.data._appendUnchecked(._comma)
            }
            let v = base[i]
            if _fastPath(v >= 0) {
                writer._writeUInt64Reserved(UInt64(bitPattern: v))
            } else {
                writer.data._appendUnchecked(._minus)
                writer._writeUInt64Reserved(0 &- UInt64(bitPattern: v))
            }
            i &+= 1
        }
        writer.data.reserveCapacity(writer.data._count &+ 1)
        writer.data._appendUnchecked(._closebracket)
    }

    @inline(__always)
    private static func _writeCompactUInt32Loop(writer: inout JSONWriter, buf: UnsafeBufferPointer<UInt32>) {
        let count = buf.count
        if count == 0 {
            writer.data.reserveCapacity(writer.data._count &+ 2)
            writer.data._appendUnchecked(._openbracket)
            writer.data._appendUnchecked(._closebracket)
            return
        }
        let est = count <= 1_048_576 ? (count &* 6 &+ 32) : 6_291_456
        writer.data.reserveCapacity(writer.data._count &+ est)
        writer.data._appendUnchecked(._openbracket)
        let base = buf.baseAddress.unsafelyUnwrapped
        var i = 0
        while i < count {
            if _slowPath(writer.data._capacity &- writer.data._count < 24) {
                writer.data._grow(ensuringCapacity: writer.data._count &+ 24)
            }
            if i > 0 {
                writer.data._appendUnchecked(._comma)
            }
            writer._writeUInt64Reserved(UInt64(base[i]))
            i &+= 1
        }
        writer.data.reserveCapacity(writer.data._count &+ 1)
        writer.data._appendUnchecked(._closebracket)
    }

    @inline(__always)
    private static func _writeCompactInt32Loop(writer: inout JSONWriter, buf: UnsafeBufferPointer<Int32>) {
        let count = buf.count
        if count == 0 {
            writer.data.reserveCapacity(writer.data._count &+ 2)
            writer.data._appendUnchecked(._openbracket)
            writer.data._appendUnchecked(._closebracket)
            return
        }
        let est = count <= 1_048_576 ? (count &* 6 &+ 32) : 6_291_456
        writer.data.reserveCapacity(writer.data._count &+ est)
        writer.data._appendUnchecked(._openbracket)
        let base = buf.baseAddress.unsafelyUnwrapped
        var i = 0
        while i < count {
            if _slowPath(writer.data._capacity &- writer.data._count < 24) {
                writer.data._grow(ensuringCapacity: writer.data._count &+ 24)
            }
            if i > 0 {
                writer.data._appendUnchecked(._comma)
            }
            let v = Int64(base[i])
            if _fastPath(v >= 0) {
                writer._writeUInt64Reserved(UInt64(bitPattern: v))
            } else {
                writer.data._appendUnchecked(._minus)
                writer._writeUInt64Reserved(0 &- UInt64(bitPattern: v))
            }
            i &+= 1
        }
        writer.data.reserveCapacity(writer.data._count &+ 1)
        writer.data._appendUnchecked(._closebracket)
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _encodeCompactUInt64Buffer(_ buf: UnsafeBufferPointer<UInt64>) throws(CodingError.Encoding) {
        guard state.depth < JSONWriter.maximumRecursionDepth else {
            throw _tooManyNestedError("array")
        }
        Self._writeCompactUInt64Loop(writer: &statePtr.pointee.writer, buf: buf)
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _encodeCompactUInt64Array(_ array: [UInt64]) throws(CodingError.Encoding) {
        var caught: CodingError.Encoding?
        array.withUnsafeBufferPointer { buf in
            do throws(CodingError.Encoding) {
                try self._encodeCompactUInt64Buffer(buf)
            } catch { caught = error }
        }
        if let caught { throw caught }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _encodeCompactIntBuffer(_ buf: UnsafeBufferPointer<Int>) throws(CodingError.Encoding) {
        #if _pointerBitWidth(_64)
        let rebounded = UnsafeBufferPointer(
            start: buf.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: Int64.self) },
            count: buf.count
        )
        try _encodeCompactInt64Buffer(rebounded)
        #else
        guard state.depth < JSONWriter.maximumRecursionDepth else {
            throw _tooManyNestedError("array")
        }
        let count = buf.count
        if count == 0 {
            state.writer.data.reserveCapacity(state.writer.data._count &+ 2)
            state.writer.data._appendUnchecked(._openbracket)
            state.writer.data._appendUnchecked(._closebracket)
            return
        }
        let est = count <= 1_048_576 ? (count &* 8 &+ 32) : 8_388_608
        state.writer.data.reserveCapacity(state.writer.data._count &+ est)
        state.writer.data._appendUnchecked(._openbracket)
        let base = buf.baseAddress.unsafelyUnwrapped
        var i = 0
        while i < count {
            if _slowPath(state.writer.data._capacity &- state.writer.data._count < 24) {
                state.writer.data._grow(ensuringCapacity: state.writer.data._count &+ 24)
            }
            if i > 0 {
                state.writer.data._appendUnchecked(._comma)
            }
            let v = Int64(base[i])
            if _fastPath(v >= 0) {
                state.writer._writeUInt64Reserved(UInt64(bitPattern: v))
            } else {
                state.writer.data._appendUnchecked(._minus)
                state.writer._writeUInt64Reserved(0 &- UInt64(bitPattern: v))
            }
            i &+= 1
        }
        state.writer.data.reserveCapacity(state.writer.data._count &+ 1)
        state.writer.data._appendUnchecked(._closebracket)
        #endif
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _encodeCompactInt64Array(_ array: [Int64]) throws(CodingError.Encoding) {
        var caught: CodingError.Encoding?
        array.withUnsafeBufferPointer { buf in
            do throws(CodingError.Encoding) {
                try self._encodeCompactInt64Buffer(buf)
            } catch { caught = error }
        }
        if let caught { throw caught }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _encodeCompactIntArray(_ array: [Int]) throws(CodingError.Encoding) {
        var caught: CodingError.Encoding?
        array.withUnsafeBufferPointer { buf in
            do throws(CodingError.Encoding) {
                try self._encodeCompactIntBuffer(buf)
            } catch { caught = error }
        }
        if let caught { throw caught }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _encodeCompactInt64Buffer(_ buf: UnsafeBufferPointer<Int64>) throws(CodingError.Encoding) {
        guard state.depth < JSONWriter.maximumRecursionDepth else {
            throw _tooManyNestedError("array")
        }
        Self._writeCompactInt64Loop(writer: &statePtr.pointee.writer, buf: buf)
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _encodeCompactUInt32Array(_ array: [UInt32]) throws(CodingError.Encoding) {
        guard state.depth < JSONWriter.maximumRecursionDepth else {
            throw _tooManyNestedError("array")
        }
        array.withUnsafeBufferPointer { buf in
            Self._writeCompactUInt32Loop(writer: &self.statePtr.pointee.writer, buf: buf)
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _encodeCompactInt32Array(_ array: [Int32]) throws(CodingError.Encoding) {
        guard state.depth < JSONWriter.maximumRecursionDepth else {
            throw _tooManyNestedError("array")
        }
        array.withUnsafeBufferPointer { buf in
            Self._writeCompactInt32Loop(writer: &self.statePtr.pointee.writer, buf: buf)
        }
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _encodeCompactStringArray(_ array: [String]) throws(CodingError.Encoding) {
        guard state.depth < JSONWriter.maximumRecursionDepth else {
            throw _tooManyNestedError("array")
        }
        let count = array.count
        if count == 0 {
            state.writer.data.reserveCapacity(state.writer.data._count &+ 2)
            state.writer.data._appendUnchecked(._openbracket)
            state.writer.data._appendUnchecked(._closebracket)
            return
        }
        let est = count <= 262_144 ? (count &* 12 &+ 16) : 3_145_728
        state.writer.data.reserveCapacity(state.writer.data._count &+ est)
        state.writer.data._appendUnchecked(._openbracket)
        array.withUnsafeBufferPointer { buf in
            let base = buf.baseAddress.unsafelyUnwrapped
            var i = 0
            while i < count {
                if i > 0 {
                    self.state.writer.write(ascii: ._comma)
                }
                self.state.writer.serializeString(base[i], checkForEscapes: true)
                i &+= 1
            }
        }
        state.writer.write(ascii: ._closebracket)
    }

    @usableFromInline
    @_lifetime(self: copy self)
    internal mutating func _encodeCompactStringStringDictionary(_ dictionary: [String: String]) throws(CodingError.Encoding) {
        guard state.depth < JSONWriter.maximumRecursionDepth else {
            throw _tooManyNestedError("dictionary")
        }
        let omitBraces = state.depth == 0 && state.options.assumesTopLevelDictionary
        let count = dictionary.count
        if count == 0 {
            if _fastPath(!omitBraces) {
                state.writer.data.reserveCapacity(state.writer.data._count &+ 2)
                state.writer.data._appendUnchecked(._openbrace)
                state.writer.data._appendUnchecked(._closebrace)
            }
            return
        }
        if count > 1 {
            state.hasPotentiallyUnsortedObject = true
        }
        let est = count <= 131_072 ? (count &* 24 &+ 16) : 3_145_728
        state.writer.data.reserveCapacity(state.writer.data._count &+ est)
        if _fastPath(!omitBraces) {
            state.writer.data._appendUnchecked(._openbrace)
        }
        var first = true
        for (key, value) in dictionary {
            if !first {
                state.writer.write(ascii: ._comma)
            }
            first = false
            state.writer.serializeString(key, checkForEscapes: true)
            state.writer.write(ascii: ._colon)
            state.writer.serializeString(value, checkForEscapes: true)
        }
        if _fastPath(!omitBraces) {
            state.writer.write(ascii: ._closebrace)
        }
    }

    // Concrete primitive array & [String: String] overloads (zero metatype checks, zero closures).

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(_ array: [Double]) throws(CodingError.Encoding) {
        if _fastPath(!state.writer.pretty) {
            try _encodeCompactDoubleArray(array)
            return
        }
        try _encodeArrayOutlined { arrayEncoder throws(CodingError.Encoding) in
            for v in array { try arrayEncoder.encode(v) }
        }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(_ array: [Float]) throws(CodingError.Encoding) {
        if _fastPath(!state.writer.pretty) {
            try _encodeCompactFloatArray(array)
            return
        }
        try _encodeArrayOutlined { arrayEncoder throws(CodingError.Encoding) in
            for v in array { try arrayEncoder.encode(v) }
        }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(_ array: [UInt64]) throws(CodingError.Encoding) {
        if _fastPath(!state.writer.pretty) {
            try _encodeCompactUInt64Array(array)
            return
        }
        try _encodeArrayOutlined { arrayEncoder throws(CodingError.Encoding) in
            for v in array { try arrayEncoder.encode(v) }
        }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(_ array: [Int64]) throws(CodingError.Encoding) {
        if _fastPath(!state.writer.pretty) {
            try _encodeCompactInt64Array(array)
            return
        }
        try _encodeArrayOutlined { arrayEncoder throws(CodingError.Encoding) in
            for v in array { try arrayEncoder.encode(v) }
        }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(_ array: [Int]) throws(CodingError.Encoding) {
        if _fastPath(!state.writer.pretty) {
            try _encodeCompactIntArray(array)
            return
        }
        try _encodeArrayOutlined { arrayEncoder throws(CodingError.Encoding) in
            for v in array { try arrayEncoder.encode(v) }
        }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(_ array: [UInt32]) throws(CodingError.Encoding) {
        if _fastPath(!state.writer.pretty) {
            try _encodeCompactUInt32Array(array)
            return
        }
        try _encodeArrayOutlined { arrayEncoder throws(CodingError.Encoding) in
            for v in array { try arrayEncoder.encode(v) }
        }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(_ array: [Int32]) throws(CodingError.Encoding) {
        if _fastPath(!state.writer.pretty) {
            try _encodeCompactInt32Array(array)
            return
        }
        try _encodeArrayOutlined { arrayEncoder throws(CodingError.Encoding) in
            for v in array { try arrayEncoder.encode(v) }
        }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(_ array: [UInt8]) throws(CodingError.Encoding) {
        try _encodeUInt8SpanAsArray(array.span.bytes)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(_ array: [String]) throws(CodingError.Encoding) {
        if _fastPath(!state.writer.pretty) {
            try _encodeCompactStringArray(array)
            return
        }
        try _encodeArrayOutlined { arrayEncoder throws(CodingError.Encoding) in
            for v in array { try arrayEncoder.encode(v) }
        }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(_ dictionary: [String: String]) throws(CodingError.Encoding) {
        if _fastPath(!state.writer.pretty) {
            try _encodeCompactStringStringDictionary(dictionary)
            return
        }
        try _encodeDictionaryOutlined { dictEncoder throws(CodingError.Encoding) in
            for (key, value) in dictionary {
                try dictEncoder.encode(key: key, value: value)
            }
        }
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _encodePrettyDoubleBuffer(_ buf: UnsafeBufferPointer<Double>) throws(CodingError.Encoding) {
        try _encodeArrayOutlined { arrayEncoder throws(CodingError.Encoding) in
            for v in buf { try arrayEncoder.encode(v) }
        }
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _encodePrettyFloatBuffer(_ buf: UnsafeBufferPointer<Float>) throws(CodingError.Encoding) {
        try _encodeArrayOutlined { arrayEncoder throws(CodingError.Encoding) in
            for v in buf { try arrayEncoder.encode(v) }
        }
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _encodePrettyInt64Buffer(_ buf: UnsafeBufferPointer<Int64>) throws(CodingError.Encoding) {
        try _encodeArrayOutlined { arrayEncoder throws(CodingError.Encoding) in
            for v in buf { try arrayEncoder.encode(v) }
        }
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _encodePrettyUInt64Buffer(_ buf: UnsafeBufferPointer<UInt64>) throws(CodingError.Encoding) {
        try _encodeArrayOutlined { arrayEncoder throws(CodingError.Encoding) in
            for v in buf { try arrayEncoder.encode(v) }
        }
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _encodePrettyIntBuffer(_ buf: UnsafeBufferPointer<Int>) throws(CodingError.Encoding) {
        try _encodeArrayOutlined { arrayEncoder throws(CodingError.Encoding) in
            for v in buf { try arrayEncoder.encode(v) }
        }
    }

    // Direct compact InlineArray encoders (share underlying buffer kernels with Array).

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<let N: Int>(_ array: borrowing InlineArray<N, Double>) throws(CodingError.Encoding) {
        var caught: CodingError.Encoding?
        array.span.withUnsafeBufferPointer { buf in
            do throws(CodingError.Encoding) {
                if _fastPath(!self.state.writer.pretty) {
                    try self._encodeCompactDoubleBuffer(buf)
                } else {
                    try self._encodePrettyDoubleBuffer(buf)
                }
            } catch { caught = error }
        }
        if let caught { throw caught }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<let N: Int>(_ array: borrowing InlineArray<N, Float>) throws(CodingError.Encoding) {
        var caught: CodingError.Encoding?
        array.span.withUnsafeBufferPointer { buf in
            do throws(CodingError.Encoding) {
                if _fastPath(!self.state.writer.pretty) {
                    try self._encodeCompactFloatBuffer(buf)
                } else {
                    try self._encodePrettyFloatBuffer(buf)
                }
            } catch { caught = error }
        }
        if let caught { throw caught }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<let N: Int>(_ array: borrowing InlineArray<N, UInt8>) throws(CodingError.Encoding) {
        try _encodeUInt8SpanAsArray(array.span.bytes)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<let N: Int>(_ array: borrowing InlineArray<N, Int>) throws(CodingError.Encoding) {
        var caught: CodingError.Encoding?
        array.span.withUnsafeBufferPointer { buf in
            do throws(CodingError.Encoding) {
                if _fastPath(!self.state.writer.pretty) {
                    try self._encodeCompactIntBuffer(buf)
                } else {
                    try self._encodePrettyIntBuffer(buf)
                }
            } catch { caught = error }
        }
        if let caught { throw caught }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<let N: Int>(_ array: borrowing InlineArray<N, UInt64>) throws(CodingError.Encoding) {
        var caught: CodingError.Encoding?
        array.span.withUnsafeBufferPointer { buf in
            do throws(CodingError.Encoding) {
                if _fastPath(!self.state.writer.pretty) {
                    try self._encodeCompactUInt64Buffer(buf)
                } else {
                    try self._encodePrettyUInt64Buffer(buf)
                }
            } catch { caught = error }
        }
        if let caught { throw caught }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<let N: Int>(_ array: borrowing InlineArray<N, Int64>) throws(CodingError.Encoding) {
        var caught: CodingError.Encoding?
        array.span.withUnsafeBufferPointer { buf in
            do throws(CodingError.Encoding) {
                if _fastPath(!self.state.writer.pretty) {
                    try self._encodeCompactInt64Buffer(buf)
                } else {
                    try self._encodePrettyInt64Buffer(buf)
                }
            } catch { caught = error }
        }
        if let caught { throw caught }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<Element: JSONEncodable>(_ array: [Element]) throws(CodingError.Encoding) {
        try encodeArray { arrayEncoder throws(CodingError.Encoding) in
            for element in array {
                try arrayEncoder.encode(element)
            }
        }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<Element: JSONEncodable & CommonEncodable>(_ array: [Element]) throws(CodingError.Encoding) {
        try encodeArray { arrayEncoder throws(CodingError.Encoding) in
            for element in array {
                @_transparent func asJSON<TAsJSON: JSONEncodable & ~Copyable>(_ jsonValue: borrowing TAsJSON) throws(CodingError.Encoding) {
                    try arrayEncoder.encode(jsonValue)
                }
                try asJSON(element)
            }
        }
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func encode<Key: CodingStringKeyRepresentable, Value: JSONEncodable>(_ dictionary: [Key:Value]) throws(CodingError.Encoding) -> Void {
        try encodeDictionary { dictEncoder throws(CodingError.Encoding) in
            for (key, value) in dictionary {
                try key.withCodingStringUTF8Span { utf8Span throws(CodingError.Encoding) in
                    try dictEncoder.encode(key: utf8Span, value: value)
                }
            }
        }
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encode<Key: CodingStringKeyRepresentable, Value: JSONEncodable & CommonEncodable>(_ dictionary: [Key:Value]) throws(CodingError.Encoding) -> Void {
        try encodeDictionary { dictEncoder throws(CodingError.Encoding) in
            for (key, value) in dictionary {
                try key.withCodingStringUTF8Span { utf8Span throws(CodingError.Encoding) in
                    try dictEncoder.encode(key: utf8Span) { valueEncoder throws(CodingError.Encoding) in
                        @_transparent func asJSON<TAsJSON: JSONEncodable & ~Copyable>(_ jsonValue: borrowing TAsJSON) throws(CodingError.Encoding) {
                            try valueEncoder.encode(jsonValue)
                        }
                        try asJSON(value)
                    }
                }
            }
        }
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension JSONDirectEncoder {
    @frozen
    @usableFromInline
    struct State: ~Copyable {
        @usableFromInline
        var options: Options
        @usableFromInline
        var writer: JSONWriter
        @usableFromInline
        var depth: Int
        @usableFromInline
        var codingPathNodes: UnsafeMutablePointer<CodingPathNode>
        @usableFromInline
        var codingPathCount: Int
        @usableFromInline
        var codingPathCapacity: Int
        @usableFromInline
        let ownsCodingPathNodes: Bool
        @usableFromInline
        var currentTopCodingPathNode: UnsafeMutablePointer<CodingPathNode>
        @usableFromInline
        var hasPotentiallyUnsortedObject: Bool

        @usableFromInline
        init(
            options: Options,
            codingPathNodes: UnsafeMutablePointer<CodingPathNode>,
            codingPathCapacity: Int,
            ownsCodingPathNodes: Bool
        ) {
            self.options = options
            self.writer = JSONWriter(
                pretty: options.pretty,
                withoutEscapingSlashes: options.withoutEscapingSlashes,
                initialCapacity: options.initialCapacity
            )
            self.depth = 0
            self.codingPathNodes = codingPathNodes
            self.codingPathCount = 1
            self.codingPathCapacity = codingPathCapacity
            self.ownsCodingPathNodes = ownsCodingPathNodes
            self.currentTopCodingPathNode = codingPathNodes
            self.hasPotentiallyUnsortedObject = false
        }

        @usableFromInline
        init(
            options: Options,
            codingPathNodes: UnsafeMutablePointer<CodingPathNode>,
            codingPathCapacity: Int,
            ownsCodingPathNodes: Bool,
            stackBuffer: UnsafeMutableRawPointer,
            stackCapacity: Int
        ) {
            self.options = options
            self.writer = JSONWriter(
                pretty: options.pretty,
                withoutEscapingSlashes: options.withoutEscapingSlashes,
                stackBuffer: stackBuffer,
                stackCapacity: stackCapacity
            )
            self.depth = 0
            self.codingPathNodes = codingPathNodes
            self.codingPathCount = 1
            self.codingPathCapacity = codingPathCapacity
            self.ownsCodingPathNodes = ownsCodingPathNodes
            self.currentTopCodingPathNode = codingPathNodes
            self.hasPotentiallyUnsortedObject = false
        }

        /// Compatibility initializer for `@testable` white-box tests constructing `State` directly.
        @usableFromInline
        init(optionsPtr: UnsafePointer<Options>, topCodingPathNode: UnsafeMutablePointer<CodingPathNode>) {
            let opts = optionsPtr.pointee
            let raw = UnsafeMutableRawPointer.allocate(
                byteCount: 16 &* MemoryLayout<CodingPathNode>.stride,
                alignment: 16
            )
            let nodes = raw.assumingMemoryBound(to: CodingPathNode.self)
            nodes[0] = topCodingPathNode.pointee
            self.options = opts
            self.writer = JSONWriter(
                pretty: opts.pretty,
                withoutEscapingSlashes: opts.withoutEscapingSlashes,
                initialCapacity: opts.initialCapacity
            )
            self.depth = 0
            self.codingPathNodes = nodes
            self.codingPathCount = 1
            self.codingPathCapacity = 16
            self.ownsCodingPathNodes = true
            self.currentTopCodingPathNode = nodes
            self.hasPotentiallyUnsortedObject = false
        }

        deinit {
            if ownsCodingPathNodes {
                UnsafeMutableRawPointer(codingPathNodes).deallocate()
            }
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        mutating func _growCodingPathNodes() {
            let newCap = Swift.max(codingPathCapacity &* 2, 32)
            let newRaw = UnsafeMutableRawPointer.allocate(
                byteCount: newCap &* MemoryLayout<CodingPathNode>.stride,
                alignment: 16
            )
            let newNodes = newRaw.assumingMemoryBound(to: CodingPathNode.self)
            newNodes.initialize(from: codingPathNodes, count: codingPathCount)
            if codingPathCount > 1 {
                for i in 1..<codingPathCount {
                    newNodes[i].parent = newNodes.advanced(by: i &- 1)
                }
            }
            UnsafeMutableRawPointer(codingPathNodes).deallocate()
            codingPathNodes = newNodes
            codingPathCapacity = newCap
            currentTopCodingPathNode = newNodes.advanced(by: codingPathCount &- 1)
        }

        @inlinable
        @inline(__always)
        mutating func _pushDictionaryCodingPathNode() -> Int {
            let idx = codingPathCount
            if _slowPath(idx >= codingPathCapacity) {
                _growCodingPathNodes()
            }
            let parentPtr = codingPathNodes.advanced(by: idx &- 1)
            let nodePtr = codingPathNodes.advanced(by: idx)
            nodePtr.pointee = .emptyDictionary(parent: parentPtr)
            codingPathCount = idx &+ 1
            currentTopCodingPathNode = nodePtr
            return idx
        }

        @inlinable
        @inline(__always)
        mutating func _pushArrayCodingPathNode() -> Int {
            let idx = codingPathCount
            if _slowPath(idx >= codingPathCapacity) {
                _growCodingPathNodes()
            }
            let parentPtr = codingPathNodes.advanced(by: idx &- 1)
            let nodePtr = codingPathNodes.advanced(by: idx)
            nodePtr.pointee = .array(-1, parent: parentPtr)
            codingPathCount = idx &+ 1
            currentTopCodingPathNode = nodePtr
            return idx
        }

        @inlinable
        @inline(__always)
        mutating func _popCodingPathNodes(to savedCount: Int) {
            codingPathCount = savedCount
            currentTopCodingPathNode = codingPathNodes.advanced(by: savedCount &- 1)
        }

        @inlinable
        @inline(__always)
        mutating func _setCodingPathArrayIndex(at nodeIdx: Int, _ elementIndex: Int) {
            codingPathNodes[nodeIdx].setArrayIndex(elementIndex)
        }

        @inlinable
        consuming func takeBytes() -> GrowableEncodingBytes {
            var data = GrowableEncodingBytes()
            swap(&data, &self.writer.data)
            data._releaseIfEmpty()
            return data
        }
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension JSONDirectEncoder {
    @frozen
    public struct DictionaryEncoder: CommonDictionaryEncoder, CommonStructEncoder, ~Copyable, ~Escapable {
        public typealias KeyEncoder = DictionaryKeyEncoder
        public typealias ValueEncoder = JSONDirectEncoder
        
        @usableFromInline
        var innerEncoder: JSONDirectEncoder
        @usableFromInline
        var encodedFirstKey: Bool = false
        
        @inlinable
        @_lifetime(immortal)
        init(statePtr: UnsafeMutablePointer<State>) {
            self.innerEncoder = JSONDirectEncoder(statePtr: statePtr)
        }
        
        @inlinable
        @_lifetime(self: copy self)
        public mutating func encodeKey(keyEncoder: (inout JSONDirectEncoder.DictionaryKeyEncoder) throws(CodingError.Encoding) -> Void, valueEncoder: (inout JSONDirectEncoder) throws(CodingError.Encoding) -> Void) throws(CodingError.Encoding) {
            innerEncoder.state.writer.prepareForObjectKey(first: !encodedFirstKey)
            encodedFirstKey = true
            innerEncoder.state.currentTopCodingPathNode.pointee.clearBorrowedDictionaryKey()
            defer {
                innerEncoder.state.currentTopCodingPathNode.pointee.clearBorrowedDictionaryKey()
            }
            var capturedKey: String? = nil
            try DictionaryKeyEncoder.withWrapper(&innerEncoder, capturedKey: &capturedKey, closure: keyEncoder)
            
            innerEncoder.state.writer.prepareForObjectValue()
            if var ownedKey = capturedKey {
                try ownedKey.withUTF8 { keyBuf throws(CodingError.Encoding) in
                    innerEncoder.state.currentTopCodingPathNode.pointee.setBorrowedDictionaryKey(keyBuf)
                    defer {
                        innerEncoder.state.currentTopCodingPathNode.pointee.clearBorrowedDictionaryKey()
                    }
                    try valueEncoder(&innerEncoder)
                }
            } else {
                try valueEncoder(&innerEncoder)
            }
        }
        
        @inline(__always)
        @_alwaysEmitIntoClient
        @_lifetime(self: copy self)
        public mutating func encode(key: UTF8Span, valueEncoder: (inout JSONDirectEncoder) throws(CodingError.Encoding) -> Void) throws(CodingError.Encoding) {
            try self.encode(key: key, checkForEscapes: true, valueEncoder: valueEncoder)
        }
        
        @inline(__always)
        @inlinable
        @_lifetime(self: copy self)
        public mutating func encode(key: UTF8Span, checkForEscapes: Bool, valueEncoder: (inout JSONDirectEncoder) throws(CodingError.Encoding) -> Void) throws(CodingError.Encoding) {
            try key.span.withUnsafeBufferPointer { keyBuffer throws(CodingError.Encoding) in
                innerEncoder.state.writer.writeObjectKeyBuffer(
                    keyBuffer.baseAddress,
                    count: keyBuffer.count,
                    first: !encodedFirstKey,
                    checkForEscapes: checkForEscapes
                )
                encodedFirstKey = true
                innerEncoder.state.currentTopCodingPathNode.pointee.setBorrowedDictionaryKey(keyBuffer)
                defer {
                    innerEncoder.state.currentTopCodingPathNode.pointee.clearBorrowedDictionaryKey()
                }
                try valueEncoder(&innerEncoder)
            }
        }
        
        @inlinable
        public var codingPath: CodingPath {
            innerEncoder.codingPath
        }
    }
   
    @frozen
    public struct DictionaryKeyEncoder: CommonEncoder, ~Copyable, ~Escapable {
        @usableFromInline
        var innerEncoder: JSONDirectEncoder
        @usableFromInline
        var capturedKey: String? = nil
        
        @inlinable
        @_lifetime(copy innerEncoder)
        init(innerEncoder: consuming JSONDirectEncoder) {
            self.innerEncoder = innerEncoder
        }
        
        // NOTE: These would ideally be `Never` (keys cannot be containers), but CommonEncoder requires concrete
        // types. Encoding a container as a key is rejected by the default throwing implementations.
        public typealias ArrayEncoder = JSONDirectEncoder.ArrayEncoder
        public typealias DictionaryEncoder = JSONDirectEncoder.DictionaryEncoder
        public typealias StructEncoder = JSONDirectEncoder.StructEncoder

        @inlinable
        @_lifetime(self: copy self)
        public mutating func encodeString(_ string: String) throws(CodingError.Encoding) {
            try innerEncoder.encodeString(string)
            capturedKey = string
        }
        
        @inlinable
        @_lifetime(self: copy self)
        public mutating func encodeString(_ span: UTF8Span) throws(CodingError.Encoding) {
            try innerEncoder.encodeString(span)
            capturedKey = String(copying: span)
        }
        
        // Integer keys are written as quoted decimal strings, matching Foundation's JSONEncoder.
        @usableFromInline
        @_optimize(size)
        @_lifetime(self: copy self)
        internal mutating func _encodeIntegerKey<T: FixedWidthInteger>(_ value: T) {
            innerEncoder.state.writer.write(ascii: 0x22)
            value.withDecimalDescriptionUTF8Span { span in
                self.innerEncoder.state.writer.serializeSimpleStringContentsSpan(span)
                self.capturedKey = String(copying: span)
            }
            innerEncoder.state.writer.write(ascii: 0x22)
        }

        @inlinable
        @_lifetime(self: copy self)
        public mutating func encode(_ value: Int) throws(CodingError.Encoding) { _encodeIntegerKey(value) }
        @inlinable
        @_lifetime(self: copy self)
        public mutating func encode(_ value: Int8) throws(CodingError.Encoding) { _encodeIntegerKey(value) }
        @inlinable
        @_lifetime(self: copy self)
        public mutating func encode(_ value: Int16) throws(CodingError.Encoding) { _encodeIntegerKey(value) }
        @inlinable
        @_lifetime(self: copy self)
        public mutating func encode(_ value: Int32) throws(CodingError.Encoding) { _encodeIntegerKey(value) }
        @inlinable
        @_lifetime(self: copy self)
        public mutating func encode(_ value: Int64) throws(CodingError.Encoding) { _encodeIntegerKey(value) }
        @inlinable
        @_lifetime(self: copy self)
        public mutating func encode(_ value: Int128) throws(CodingError.Encoding) { _encodeIntegerKey(value) }
        @inlinable
        @_lifetime(self: copy self)
        public mutating func encode(_ value: UInt) throws(CodingError.Encoding) { _encodeIntegerKey(value) }
        @inlinable
        @_lifetime(self: copy self)
        public mutating func encode(_ value: UInt8) throws(CodingError.Encoding) { _encodeIntegerKey(value) }
        @inlinable
        @_lifetime(self: copy self)
        public mutating func encode(_ value: UInt16) throws(CodingError.Encoding) { _encodeIntegerKey(value) }
        @inlinable
        @_lifetime(self: copy self)
        public mutating func encode(_ value: UInt32) throws(CodingError.Encoding) { _encodeIntegerKey(value) }
        @inlinable
        @_lifetime(self: copy self)
        public mutating func encode(_ value: UInt64) throws(CodingError.Encoding) { _encodeIntegerKey(value) }
        @inlinable
        @_lifetime(self: copy self)
        public mutating func encode(_ value: UInt128) throws(CodingError.Encoding) { _encodeIntegerKey(value) }
        
        @inlinable
        public var codingPath: CodingPath {
            innerEncoder.codingPath
        }
        
        @inlinable
        @inline(__always)
        @_lifetime(encoder: copy encoder)
        static func withWrapper(
            _ encoder: inout JSONDirectEncoder,
            capturedKey: inout String?,
            closure: (inout DictionaryKeyEncoder) throws(CodingError.Encoding) -> Void
        ) throws(CodingError.Encoding) {
            var wrapper = DictionaryKeyEncoder(innerEncoder: JSONDirectEncoder(statePtr: encoder.statePtr))
            do {
                try closure(&wrapper)
                capturedKey = wrapper.capturedKey
            } catch {
                capturedKey = wrapper.capturedKey
                throw error
            }
        }
    }
   
    public typealias StructEncoder = DictionaryEncoder
}

// MARK: - Convenience Extensions for DictionaryEncoder

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension JSONDirectEncoder.DictionaryEncoder {
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(key: String, valueEncoder: (inout JSONDirectEncoder) throws(CodingError.Encoding) -> Void) throws(CodingError.Encoding) {
        try self.encode(key: key.utf8Span, checkForEscapes: true, valueEncoder: valueEncoder)
    }
    
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some EncodingField, valueEncoder: (inout JSONDirectEncoder) throws(CodingError.Encoding) -> Void) throws(CodingError.Encoding) {
        try field.withUTF8Span { span throws(CodingError.Encoding) in
            try self.encode(key: span, checkForEscapes: true, valueEncoder: valueEncoder)
        }
    }
    
    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _encodeStaticKeyScalarSlow(
        _ staticKey: StaticString,
        checkForEscapes: Bool,
        valueEncoder: (inout JSONDirectEncoder) throws(CodingError.Encoding) -> Void
    ) throws(CodingError.Encoding) {
        var buf: InlineArray<4, UInt8> = [0, 0, 0, 0]
        var len = 0
        for b in staticKey.unicodeScalar.utf8 {
            buf[len] = b
            len &+= 1
        }
        let span = buf.span.extracting(0..<len)
        try self.encode(key: UTF8Span(unchecked: span, isKnownASCII: staticKey.isASCII), checkForEscapes: checkForEscapes, valueEncoder: valueEncoder)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some StaticStringEncodingField, valueEncoder: (inout JSONDirectEncoder) throws(CodingError.Encoding) -> Void) throws(CodingError.Encoding) {
        let staticKey = field.staticString
        if _fastPath(staticKey.hasPointerRepresentation) {
            let keyBuffer = UnsafeBufferPointer(start: staticKey.utf8Start, count: staticKey.utf8CodeUnitCount)
            innerEncoder.state.writer.writeObjectKeyBuffer(
                keyBuffer.baseAddress,
                count: keyBuffer.count,
                first: !encodedFirstKey,
                checkForEscapes: true
            )
            encodedFirstKey = true
            innerEncoder.state.currentTopCodingPathNode.pointee.setBorrowedDictionaryKey(keyBuffer)
            defer {
                innerEncoder.state.currentTopCodingPathNode.pointee.clearBorrowedDictionaryKey()
            }
            try valueEncoder(&innerEncoder)
            return
        }
        try _encodeStaticKeyScalarSlow(staticKey, checkForEscapes: true, valueEncoder: valueEncoder)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, valueEncoder: (inout JSONDirectEncoder) throws(CodingError.Encoding) -> Void) throws(CodingError.Encoding) {
        let staticKey = field.staticString
        if _fastPath(staticKey.hasPointerRepresentation) {
            let keyBuffer = UnsafeBufferPointer(start: staticKey.utf8Start, count: staticKey.utf8CodeUnitCount)
            innerEncoder.state.writer.writeObjectKeyBuffer(
                keyBuffer.baseAddress,
                count: keyBuffer.count,
                first: !encodedFirstKey,
                checkForEscapes: false
            )
            encodedFirstKey = true
            innerEncoder.state.currentTopCodingPathNode.pointee.setBorrowedDictionaryKey(keyBuffer)
            defer {
                innerEncoder.state.currentTopCodingPathNode.pointee.clearBorrowedDictionaryKey()
            }
            try valueEncoder(&innerEncoder)
            return
        }
        try _encodeStaticKeyScalarSlow(staticKey, checkForEscapes: false, valueEncoder: valueEncoder)
    }

    // MARK: - Direct Primitive Field Overloads (Item 13: Zero CodingPathNode Churn & Zero Double UTF8Span Unwrap)

    // --- JSONOptimizedEncodingField (StaticString, checkForEscapes: false) ---

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: borrowing String) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, stringValue: value)
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: Bool) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, boolValue: value)
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: Int) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, int64Value: Int64(value))
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: Int8) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, int64Value: Int64(value))
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: Int16) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, int64Value: Int64(value))
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: Int32) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, int64Value: Int64(value))
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: Int64) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, int64Value: value)
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: Int128) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, int128Value: value)
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: UInt) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, uint64Value: UInt64(value))
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: UInt8) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, uint64Value: UInt64(value))
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: UInt16) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, uint64Value: UInt64(value))
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: UInt32) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, uint64Value: UInt64(value))
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: UInt64) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, uint64Value: value)
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: UInt128) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, uint128Value: value)
        encodedFirstKey = true
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _encodeNonConformingFloatField<T: BinaryFloatingPoint>(
        _ key: StaticString,
        checkForEscapes: Bool,
        value: T
    ) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectKey(key, first: !encodedFirstKey, checkForEscapes: checkForEscapes)
        encodedFirstKey = true
        if key.hasPointerRepresentation {
            let keyBuffer = UnsafeBufferPointer(start: key.utf8Start, count: key.utf8CodeUnitCount)
            innerEncoder.state.currentTopCodingPathNode.pointee.setBorrowedDictionaryKey(keyBuffer)
            defer {
                innerEncoder.state.currentTopCodingPathNode.pointee.clearDictionaryKey()
            }
            try innerEncoder._encodeNonConformingFloat(value)
        } else {
            var caughtError: CodingError.Encoding?
            key.withUTF8Buffer { keyBuffer in
                innerEncoder.state.currentTopCodingPathNode.pointee.setBorrowedDictionaryKey(keyBuffer)
                defer {
                    innerEncoder.state.currentTopCodingPathNode.pointee.clearDictionaryKey()
                }
                do throws(CodingError.Encoding) {
                    try innerEncoder._encodeNonConformingFloat(value)
                } catch {
                    caughtError = error
                }
            }
            if let caughtError {
                throw caughtError
            }
        }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: Double) throws(CodingError.Encoding) {
        if _fastPath((value.bitPattern & 0x7FF0_0000_0000_0000) != 0x7FF0_0000_0000_0000) {
            innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, finiteDoubleValue: value)
            encodedFirstKey = true
            return
        }
        try _encodeNonConformingFloatField(field.staticString, checkForEscapes: false, value: value)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: Float) throws(CodingError.Encoding) {
        if _fastPath((value.bitPattern & 0x7F80_0000) != 0x7F80_0000) {
            innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, finiteFloatValue: value)
            encodedFirstKey = true
            return
        }
        try _encodeNonConformingFloatField(field.staticString, checkForEscapes: false, value: value)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: Double?) throws(CodingError.Encoding) {
        switch value {
        case .none:
            innerEncoder.state.writer.writeObjectFieldNil(field.staticString, first: !encodedFirstKey, checkForEscapes: false)
            encodedFirstKey = true
        case .some(let v):
            try encode(field: field, value: v)
        }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: Float?) throws(CodingError.Encoding) {
        switch value {
        case .none:
            innerEncoder.state.writer.writeObjectFieldNil(field.staticString, first: !encodedFirstKey, checkForEscapes: false)
            encodedFirstKey = true
        case .some(let v):
            try encode(field: field, value: v)
        }
    }

    // Concrete primitive collection fields on JSONOptimizedEncodingField (tiny outlined fast paths).

    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _encodeFieldCollectionKey(_ key: StaticString, isPreformatted: Bool) {
        if isPreformatted {
            innerEncoder.state.writer.writePreformattedKey(key)
        } else {
            innerEncoder.state.writer.writeObjectKeyBuffer(key.utf8Start, count: key.utf8CodeUnitCount, first: !encodedFirstKey, checkForEscapes: false)
        }
        encodedFirstKey = true
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _encodeCollectionFieldFallback(
        _ key: StaticString,
        isPreformatted: Bool,
        _ encodeBody: (inout JSONDirectEncoder) throws(CodingError.Encoding) -> Void
    ) throws(CodingError.Encoding) {
        if isPreformatted {
            innerEncoder.state.writer.writePreformattedKey(key)
            encodedFirstKey = true
            let slice = JSONWriter._rawKeySlice(fromPreformattedPrefix: key)
            let keyBuffer = UnsafeBufferPointer(start: slice.ptr, count: slice.count)
            innerEncoder.state.currentTopCodingPathNode.pointee.setBorrowedDictionaryKey(keyBuffer)
            defer { innerEncoder.state.currentTopCodingPathNode.pointee.clearBorrowedDictionaryKey() }
            try encodeBody(&innerEncoder)
        } else if key.hasPointerRepresentation {
            let keyBuffer = UnsafeBufferPointer(start: key.utf8Start, count: key.utf8CodeUnitCount)
            innerEncoder.state.writer.writeObjectKeyBuffer(keyBuffer.baseAddress, count: keyBuffer.count, first: !encodedFirstKey, checkForEscapes: false)
            encodedFirstKey = true
            innerEncoder.state.currentTopCodingPathNode.pointee.setBorrowedDictionaryKey(keyBuffer)
            defer { innerEncoder.state.currentTopCodingPathNode.pointee.clearBorrowedDictionaryKey() }
            try encodeBody(&innerEncoder)
        } else {
            try key.withUTF8SpanForCodable { span throws(CodingError.Encoding) in
                try self.encode(key: span, checkForEscapes: false, valueEncoder: encodeBody)
            }
        }
    }

    @usableFromInline @_lifetime(self: copy self)
    internal mutating func _encodeFieldDoubleArray(_ key: StaticString, isPreformatted: Bool = false, value: [Double]) throws(CodingError.Encoding) {
        if _fastPath(!innerEncoder.state.writer.pretty && (isPreformatted || key.hasPointerRepresentation) && innerEncoder.state.depth < JSONWriter.maximumRecursionDepth) {
            _encodeFieldCollectionKey(key, isPreformatted: isPreformatted)
            try innerEncoder._encodeCompactDoubleArray(value, enclosingFieldKey: key, isPreformattedPrefix: isPreformatted)
            return
        }
        try _encodeCollectionFieldFallback(key, isPreformatted: isPreformatted) { enc throws(CodingError.Encoding) in
            try enc._encodeArrayOutlined { arr throws(CodingError.Encoding) in for v in value { try arr.encode(v) } }
        }
    }

    @usableFromInline @_lifetime(self: copy self)
    internal mutating func _encodeFieldFloatArray(_ key: StaticString, isPreformatted: Bool = false, value: [Float]) throws(CodingError.Encoding) {
        if _fastPath(!innerEncoder.state.writer.pretty && (isPreformatted || key.hasPointerRepresentation) && innerEncoder.state.depth < JSONWriter.maximumRecursionDepth) {
            _encodeFieldCollectionKey(key, isPreformatted: isPreformatted)
            try innerEncoder._encodeCompactFloatArray(value, enclosingFieldKey: key, isPreformattedPrefix: isPreformatted)
            return
        }
        try _encodeCollectionFieldFallback(key, isPreformatted: isPreformatted) { enc throws(CodingError.Encoding) in
            try enc._encodeArrayOutlined { arr throws(CodingError.Encoding) in for v in value { try arr.encode(v) } }
        }
    }

    @usableFromInline @_lifetime(self: copy self)
    internal mutating func _encodeFieldUInt64Array(_ key: StaticString, isPreformatted: Bool = false, value: [UInt64]) throws(CodingError.Encoding) {
        if _fastPath(!innerEncoder.state.writer.pretty && (isPreformatted || key.hasPointerRepresentation) && innerEncoder.state.depth < JSONWriter.maximumRecursionDepth) {
            _encodeFieldCollectionKey(key, isPreformatted: isPreformatted)
            try innerEncoder._encodeCompactUInt64Array(value)
            return
        }
        try _encodeCollectionFieldFallback(key, isPreformatted: isPreformatted) { enc throws(CodingError.Encoding) in
            try enc._encodeArrayOutlined { arr throws(CodingError.Encoding) in for v in value { try arr.encode(v) } }
        }
    }

    @usableFromInline @_lifetime(self: copy self)
    internal mutating func _encodeFieldInt64Array(_ key: StaticString, isPreformatted: Bool = false, value: [Int64]) throws(CodingError.Encoding) {
        if _fastPath(!innerEncoder.state.writer.pretty && (isPreformatted || key.hasPointerRepresentation) && innerEncoder.state.depth < JSONWriter.maximumRecursionDepth) {
            _encodeFieldCollectionKey(key, isPreformatted: isPreformatted)
            try innerEncoder._encodeCompactInt64Array(value)
            return
        }
        try _encodeCollectionFieldFallback(key, isPreformatted: isPreformatted) { enc throws(CodingError.Encoding) in
            try enc._encodeArrayOutlined { arr throws(CodingError.Encoding) in for v in value { try arr.encode(v) } }
        }
    }

    @usableFromInline @_lifetime(self: copy self)
    internal mutating func _encodeFieldIntArray(_ key: StaticString, isPreformatted: Bool = false, value: [Int]) throws(CodingError.Encoding) {
        if _fastPath(!innerEncoder.state.writer.pretty && (isPreformatted || key.hasPointerRepresentation) && innerEncoder.state.depth < JSONWriter.maximumRecursionDepth) {
            _encodeFieldCollectionKey(key, isPreformatted: isPreformatted)
            try innerEncoder._encodeCompactIntArray(value)
            return
        }
        try _encodeCollectionFieldFallback(key, isPreformatted: isPreformatted) { enc throws(CodingError.Encoding) in
            try enc._encodeArrayOutlined { arr throws(CodingError.Encoding) in for v in value { try arr.encode(v) } }
        }
    }

    @usableFromInline @_lifetime(self: copy self)
    internal mutating func _encodeFieldUInt32Array(_ key: StaticString, isPreformatted: Bool = false, value: [UInt32]) throws(CodingError.Encoding) {
        if _fastPath(!innerEncoder.state.writer.pretty && (isPreformatted || key.hasPointerRepresentation) && innerEncoder.state.depth < JSONWriter.maximumRecursionDepth) {
            _encodeFieldCollectionKey(key, isPreformatted: isPreformatted)
            try innerEncoder._encodeCompactUInt32Array(value)
            return
        }
        try _encodeCollectionFieldFallback(key, isPreformatted: isPreformatted) { enc throws(CodingError.Encoding) in
            try enc._encodeArrayOutlined { arr throws(CodingError.Encoding) in for v in value { try arr.encode(v) } }
        }
    }

    @usableFromInline @_lifetime(self: copy self)
    internal mutating func _encodeFieldInt32Array(_ key: StaticString, isPreformatted: Bool = false, value: [Int32]) throws(CodingError.Encoding) {
        if _fastPath(!innerEncoder.state.writer.pretty && (isPreformatted || key.hasPointerRepresentation) && innerEncoder.state.depth < JSONWriter.maximumRecursionDepth) {
            _encodeFieldCollectionKey(key, isPreformatted: isPreformatted)
            try innerEncoder._encodeCompactInt32Array(value)
            return
        }
        try _encodeCollectionFieldFallback(key, isPreformatted: isPreformatted) { enc throws(CodingError.Encoding) in
            try enc._encodeArrayOutlined { arr throws(CodingError.Encoding) in for v in value { try arr.encode(v) } }
        }
    }

    @usableFromInline @_lifetime(self: copy self)
    internal mutating func _encodeFieldUInt8Array(_ key: StaticString, isPreformatted: Bool = false, value: [UInt8]) throws(CodingError.Encoding) {
        if _fastPath(!innerEncoder.state.writer.pretty && (isPreformatted || key.hasPointerRepresentation) && innerEncoder.state.depth < JSONWriter.maximumRecursionDepth) {
            _encodeFieldCollectionKey(key, isPreformatted: isPreformatted)
            try innerEncoder._encodeUInt8SpanAsArray(value.span.bytes)
            return
        }
        try _encodeCollectionFieldFallback(key, isPreformatted: isPreformatted) { enc throws(CodingError.Encoding) in
            try enc._encodeUInt8SpanAsArray(value.span.bytes)
        }
    }

    @usableFromInline @_lifetime(self: copy self)
    internal mutating func _encodeFieldStringArray(_ key: StaticString, isPreformatted: Bool = false, value: [String]) throws(CodingError.Encoding) {
        if _fastPath(!innerEncoder.state.writer.pretty && (isPreformatted || key.hasPointerRepresentation) && innerEncoder.state.depth < JSONWriter.maximumRecursionDepth) {
            _encodeFieldCollectionKey(key, isPreformatted: isPreformatted)
            try innerEncoder._encodeCompactStringArray(value)
            return
        }
        try _encodeCollectionFieldFallback(key, isPreformatted: isPreformatted) { enc throws(CodingError.Encoding) in
            try enc._encodeArrayOutlined { arr throws(CodingError.Encoding) in for v in value { try arr.encode(v) } }
        }
    }

    @usableFromInline @_lifetime(self: copy self)
    internal mutating func _encodeFieldStringStringDictionary(_ key: StaticString, isPreformatted: Bool = false, value: [String: String]) throws(CodingError.Encoding) {
        if _fastPath(!innerEncoder.state.writer.pretty && (isPreformatted || key.hasPointerRepresentation) && innerEncoder.state.depth < JSONWriter.maximumRecursionDepth) {
            _encodeFieldCollectionKey(key, isPreformatted: isPreformatted)
            try innerEncoder._encodeCompactStringStringDictionary(value)
            return
        }
        try _encodeCollectionFieldFallback(key, isPreformatted: isPreformatted) { enc throws(CodingError.Encoding) in
            try enc._encodeDictionaryOutlined { d throws(CodingError.Encoding) in
                for (k, v) in value { try d.encode(key: k, value: v) }
            }
        }
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: [Double]) throws(CodingError.Encoding) {
        try _encodeFieldDoubleArray(field.staticString, value: value)
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: [Float]) throws(CodingError.Encoding) {
        try _encodeFieldFloatArray(field.staticString, value: value)
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: [UInt64]) throws(CodingError.Encoding) {
        try _encodeFieldUInt64Array(field.staticString, value: value)
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: [UInt64]?) throws(CodingError.Encoding) {
        switch value {
        case .none:
            innerEncoder.state.writer.writeObjectFieldNil(field.staticString, first: !encodedFirstKey, checkForEscapes: false)
            encodedFirstKey = true
        case .some(let v):
            try _encodeFieldUInt64Array(field.staticString, value: v)
        }
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: [Int64]) throws(CodingError.Encoding) {
        try _encodeFieldInt64Array(field.staticString, value: value)
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: [Int]) throws(CodingError.Encoding) {
        try _encodeFieldIntArray(field.staticString, value: value)
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: [UInt32]) throws(CodingError.Encoding) {
        try _encodeFieldUInt32Array(field.staticString, value: value)
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: [Int32]) throws(CodingError.Encoding) {
        try _encodeFieldInt32Array(field.staticString, value: value)
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: [UInt8]) throws(CodingError.Encoding) {
        try _encodeFieldUInt8Array(field.staticString, value: value)
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: [String]) throws(CodingError.Encoding) {
        try _encodeFieldStringArray(field.staticString, value: value)
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: [String: String]) throws(CodingError.Encoding) {
        try _encodeFieldStringStringDictionary(field.staticString, value: value)
    }

    // Optional primitive fields on JSONOptimizedEncodingField (non-throwing, skips CodingPathNode).
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: borrowing String?) throws(CodingError.Encoding) {
        switch value {
        case .none:
            innerEncoder.state.writer.writeObjectFieldNil(field.staticString, first: !encodedFirstKey, checkForEscapes: false)
        case .some(let v):
            innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, stringValue: v)
        }
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: Bool?) throws(CodingError.Encoding) {
        switch value {
        case .none:
            innerEncoder.state.writer.writeObjectFieldNil(field.staticString, first: !encodedFirstKey, checkForEscapes: false)
        case .some(let v):
            innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, boolValue: v)
        }
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: Int?) throws(CodingError.Encoding) {
        switch value {
        case .none:
            innerEncoder.state.writer.writeObjectFieldNil(field.staticString, first: !encodedFirstKey, checkForEscapes: false)
        case .some(let v):
            innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, int64Value: Int64(v))
        }
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: Int32?) throws(CodingError.Encoding) {
        switch value {
        case .none:
            innerEncoder.state.writer.writeObjectFieldNil(field.staticString, first: !encodedFirstKey, checkForEscapes: false)
        case .some(let v):
            innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, int64Value: Int64(v))
        }
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: Int64?) throws(CodingError.Encoding) {
        switch value {
        case .none:
            innerEncoder.state.writer.writeObjectFieldNil(field.staticString, first: !encodedFirstKey, checkForEscapes: false)
        case .some(let v):
            innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, int64Value: v)
        }
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: UInt32?) throws(CodingError.Encoding) {
        switch value {
        case .none:
            innerEncoder.state.writer.writeObjectFieldNil(field.staticString, first: !encodedFirstKey, checkForEscapes: false)
        case .some(let v):
            innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, uint64Value: UInt64(v))
        }
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some JSONOptimizedEncodingField, value: UInt64?) throws(CodingError.Encoding) {
        switch value {
        case .none:
            innerEncoder.state.writer.writeObjectFieldNil(field.staticString, first: !encodedFirstKey, checkForEscapes: false)
        case .some(let v):
            innerEncoder.state.writer.writeObjectField(field.staticString, first: !encodedFirstKey, checkForEscapes: false, uint64Value: v)
        }
        encodedFirstKey = true
    }

    // --- Explicit StaticString keys (no default on checkForEscapes to avoid literal ambiguity with String) ---

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(key: StaticString, checkForEscapes: Bool, value: borrowing String) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectField(key, first: !encodedFirstKey, checkForEscapes: checkForEscapes, stringValue: value)
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(key: StaticString, checkForEscapes: Bool, value: Bool) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectField(key, first: !encodedFirstKey, checkForEscapes: checkForEscapes, boolValue: value)
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(key: StaticString, checkForEscapes: Bool, value: Int) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectField(key, first: !encodedFirstKey, checkForEscapes: checkForEscapes, int64Value: Int64(value))
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(key: StaticString, checkForEscapes: Bool, value: Int64) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectField(key, first: !encodedFirstKey, checkForEscapes: checkForEscapes, int64Value: value)
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(key: StaticString, checkForEscapes: Bool, value: UInt64) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectField(key, first: !encodedFirstKey, checkForEscapes: checkForEscapes, uint64Value: value)
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(key: StaticString, checkForEscapes: Bool, value: Double) throws(CodingError.Encoding) {
        if _fastPath((value.bitPattern & 0x7FF0_0000_0000_0000) != 0x7FF0_0000_0000_0000) {
            innerEncoder.state.writer.writeObjectField(key, first: !encodedFirstKey, checkForEscapes: checkForEscapes, finiteDoubleValue: value)
            encodedFirstKey = true
            return
        }
        try _encodeNonConformingFloatField(key, checkForEscapes: checkForEscapes, value: value)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(key: StaticString, checkForEscapes: Bool, value: Float) throws(CodingError.Encoding) {
        if _fastPath((value.bitPattern & 0x7F80_0000) != 0x7F80_0000) {
            innerEncoder.state.writer.writeObjectField(key, first: !encodedFirstKey, checkForEscapes: checkForEscapes, finiteFloatValue: value)
            encodedFirstKey = true
            return
        }
        try _encodeNonConformingFloatField(key, checkForEscapes: checkForEscapes, value: value)
    }

    // --- General EncodingField / String / UTF8Span keys with non-throwing primitives ---

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(key: UTF8Span, checkForEscapes: Bool = true, value: borrowing String) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectKey(key, first: !encodedFirstKey, checkForEscapes: checkForEscapes)
        encodedFirstKey = true
        innerEncoder.state.writer.serializeString(value, checkForEscapes: true)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(key: UTF8Span, checkForEscapes: Bool = true, value: Bool) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectKey(key, first: !encodedFirstKey, checkForEscapes: checkForEscapes)
        encodedFirstKey = true
        if value { innerEncoder.state.writer.write("true") } else { innerEncoder.state.writer.write("false") }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(key: UTF8Span, checkForEscapes: Bool = true, value: Int) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectKey(key, first: !encodedFirstKey, checkForEscapes: checkForEscapes)
        encodedFirstKey = true
        innerEncoder.state.writer.writeInteger(value)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(key: UTF8Span, checkForEscapes: Bool = true, value: Int64) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectKey(key, first: !encodedFirstKey, checkForEscapes: checkForEscapes)
        encodedFirstKey = true
        innerEncoder.state.writer.writeInteger(value)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(key: UTF8Span, checkForEscapes: Bool = true, value: UInt64) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectKey(key, first: !encodedFirstKey, checkForEscapes: checkForEscapes)
        encodedFirstKey = true
        innerEncoder.state.writer.writeInteger(value)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(key: String, value: borrowing String) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectKey(key, first: !encodedFirstKey, checkForEscapes: true)
        encodedFirstKey = true
        innerEncoder.state.writer.serializeString(value, checkForEscapes: true)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(key: String, value: Bool) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectKey(key, first: !encodedFirstKey, checkForEscapes: true)
        encodedFirstKey = true
        if value { innerEncoder.state.writer.write("true") } else { innerEncoder.state.writer.write("false") }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(key: String, value: Int) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectKey(key, first: !encodedFirstKey, checkForEscapes: true)
        encodedFirstKey = true
        innerEncoder.state.writer.writeInteger(value)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(key: String, value: Int64) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectKey(key, first: !encodedFirstKey, checkForEscapes: true)
        encodedFirstKey = true
        innerEncoder.state.writer.writeInteger(value)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(key: String, value: UInt64) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writeObjectKey(key, first: !encodedFirstKey, checkForEscapes: true)
        encodedFirstKey = true
        innerEncoder.state.writer.writeInteger(value)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some EncodingField, value: borrowing String) throws(CodingError.Encoding) {
        field.withUTF8Span { span in
            self.innerEncoder.state.writer.writeObjectKey(span, first: !self.encodedFirstKey, checkForEscapes: true)
        }
        encodedFirstKey = true
        innerEncoder.state.writer.serializeString(value, checkForEscapes: true)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some EncodingField, value: Bool) throws(CodingError.Encoding) {
        field.withUTF8Span { span in
            self.innerEncoder.state.writer.writeObjectKey(span, first: !self.encodedFirstKey, checkForEscapes: true)
        }
        encodedFirstKey = true
        if value { innerEncoder.state.writer.write("true") } else { innerEncoder.state.writer.write("false") }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(field: some EncodingField, value: Int) throws(CodingError.Encoding) {
        field.withUTF8Span { span in
            self.innerEncoder.state.writer.writeObjectKey(span, first: !self.encodedFirstKey, checkForEscapes: true)
        }
        encodedFirstKey = true
        innerEncoder.state.writer.writeInteger(value)
    }
    
    /// Convenience: encode a JSONEncodable value for a key.
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<T: JSONEncodable & ~Copyable>(key: UTF8Span, checkForEscapes: Bool = true, value: borrowing T) throws(CodingError.Encoding) {
        try self.encode(key: key, checkForEscapes: checkForEscapes) { encoder throws(CodingError.Encoding) in try encoder.encode(value) }
    }
    
    /// Convenience: encode a JSONEncodable value for a key.
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<T: JSONEncodable & ~Copyable>(key: String, value: borrowing T) throws(CodingError.Encoding) {
        try self.encode(key: key.utf8Span, checkForEscapes: true, value: value)
    }
    
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<T: JSONEncodable & ~Copyable>(field: some EncodingField, value: borrowing T) throws(CodingError.Encoding) {
        try self.encode(field: field) { encoder throws(CodingError.Encoding) in try encoder.encode(value) }
    }
    
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<T: JSONEncodable & ~Copyable>(field: some JSONOptimizedEncodingField, value: borrowing T) throws(CodingError.Encoding) {
        try self.encode(field: field) { encoder throws(CodingError.Encoding) in try encoder.encode(value) }
    }

    // MARK: - Preformatted Compact Wire-Key Prefix Field Encoders (Wave 2M)

    @inlinable
    @inline(__always)
    @_lifetime(self: copy self)
    public mutating func _reserveCompactCapacity(_ additionalBytes: Int) {
        if _fastPath(!innerEncoder.state.writer.pretty) {
            innerEncoder.state.writer.data.reserveCapacity(innerEncoder.state.writer.data._count &+ additionalBytes)
        }
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _encodeNonConformingFloatPreformattedField<T: BinaryFloatingPoint>(
        _ prefix: StaticString,
        value: T
    ) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writePreformattedKey(prefix)
        encodedFirstKey = true
        let slice = JSONWriter._rawKeySlice(fromPreformattedPrefix: prefix)
        let keyBuffer = UnsafeBufferPointer(start: slice.ptr, count: slice.count)
        innerEncoder.state.currentTopCodingPathNode.pointee.setBorrowedDictionaryKey(keyBuffer)
        defer {
            innerEncoder.state.currentTopCodingPathNode.pointee.clearBorrowedDictionaryKey()
        }
        try innerEncoder._encodeNonConformingFloat(value)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: borrowing String) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writePreformattedField(prefix, stringValue: value)
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: Bool) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writePreformattedField(prefix, boolValue: value)
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: Int) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writePreformattedField(prefix, int64Value: Int64(value))
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: Int8) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writePreformattedField(prefix, int64Value: Int64(value))
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: Int16) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writePreformattedField(prefix, int64Value: Int64(value))
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: Int32) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writePreformattedField(prefix, int64Value: Int64(value))
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: Int64) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writePreformattedField(prefix, int64Value: value)
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: Int128) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writePreformattedField(prefix, int128Value: value)
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: UInt) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writePreformattedField(prefix, uint64Value: UInt64(value))
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: UInt8) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writePreformattedField(prefix, uint64Value: UInt64(value))
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: UInt16) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writePreformattedField(prefix, uint64Value: UInt64(value))
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: UInt32) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writePreformattedField(prefix, uint64Value: UInt64(value))
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: UInt64) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writePreformattedField(prefix, uint64Value: value)
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: UInt128) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writePreformattedField(prefix, uint128Value: value)
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: Double) throws(CodingError.Encoding) {
        if _fastPath((value.bitPattern & 0x7FF0_0000_0000_0000) != 0x7FF0_0000_0000_0000) {
            innerEncoder.state.writer.writePreformattedField(prefix, finiteDoubleValue: value)
            encodedFirstKey = true
            return
        }
        try _encodeNonConformingFloatPreformattedField(prefix, value: value)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: Float) throws(CodingError.Encoding) {
        if _fastPath((value.bitPattern & 0x7F80_0000) != 0x7F80_0000) {
            innerEncoder.state.writer.writePreformattedField(prefix, finiteFloatValue: value)
            encodedFirstKey = true
            return
        }
        try _encodeNonConformingFloatPreformattedField(prefix, value: value)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: borrowing String?) throws(CodingError.Encoding) {
        switch value {
        case .none: innerEncoder.state.writer.writePreformattedFieldNil(prefix)
        case .some(let v): innerEncoder.state.writer.writePreformattedField(prefix, stringValue: v)
        }
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: Bool?) throws(CodingError.Encoding) {
        switch value {
        case .none: innerEncoder.state.writer.writePreformattedFieldNil(prefix)
        case .some(let v): innerEncoder.state.writer.writePreformattedField(prefix, boolValue: v)
        }
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: Int?) throws(CodingError.Encoding) {
        switch value {
        case .none: innerEncoder.state.writer.writePreformattedFieldNil(prefix)
        case .some(let v): innerEncoder.state.writer.writePreformattedField(prefix, int64Value: Int64(v))
        }
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: Int32?) throws(CodingError.Encoding) {
        switch value {
        case .none: innerEncoder.state.writer.writePreformattedFieldNil(prefix)
        case .some(let v): innerEncoder.state.writer.writePreformattedField(prefix, int64Value: Int64(v))
        }
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: Int64?) throws(CodingError.Encoding) {
        switch value {
        case .none: innerEncoder.state.writer.writePreformattedFieldNil(prefix)
        case .some(let v): innerEncoder.state.writer.writePreformattedField(prefix, int64Value: v)
        }
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: UInt32?) throws(CodingError.Encoding) {
        switch value {
        case .none: innerEncoder.state.writer.writePreformattedFieldNil(prefix)
        case .some(let v): innerEncoder.state.writer.writePreformattedField(prefix, uint64Value: UInt64(v))
        }
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: UInt64?) throws(CodingError.Encoding) {
        switch value {
        case .none: innerEncoder.state.writer.writePreformattedFieldNil(prefix)
        case .some(let v): innerEncoder.state.writer.writePreformattedField(prefix, uint64Value: v)
        }
        encodedFirstKey = true
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: Double?) throws(CodingError.Encoding) {
        switch value {
        case .none:
            innerEncoder.state.writer.writePreformattedFieldNil(prefix)
            encodedFirstKey = true
        case .some(let v):
            try _encodePreformatted(prefix, value: v)
        }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: Float?) throws(CodingError.Encoding) {
        switch value {
        case .none:
            innerEncoder.state.writer.writePreformattedFieldNil(prefix)
            encodedFirstKey = true
        case .some(let v):
            try _encodePreformatted(prefix, value: v)
        }
    }

    // Concrete primitive collections with preformatted prefixes (reuses shared outlined collection helpers).

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: [Double]) throws(CodingError.Encoding) {
        try _encodeFieldDoubleArray(prefix, isPreformatted: true, value: value)
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: [Float]) throws(CodingError.Encoding) {
        try _encodeFieldFloatArray(prefix, isPreformatted: true, value: value)
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: [UInt64]) throws(CodingError.Encoding) {
        try _encodeFieldUInt64Array(prefix, isPreformatted: true, value: value)
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: [UInt64]?) throws(CodingError.Encoding) {
        switch value {
        case .none:
            innerEncoder.state.writer.writePreformattedFieldNil(prefix)
            encodedFirstKey = true
        case .some(let v):
            try _encodeFieldUInt64Array(prefix, isPreformatted: true, value: v)
        }
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: [Int64]) throws(CodingError.Encoding) {
        try _encodeFieldInt64Array(prefix, isPreformatted: true, value: value)
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: [Int]) throws(CodingError.Encoding) {
        try _encodeFieldIntArray(prefix, isPreformatted: true, value: value)
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: [UInt32]) throws(CodingError.Encoding) {
        try _encodeFieldUInt32Array(prefix, isPreformatted: true, value: value)
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: [Int32]) throws(CodingError.Encoding) {
        try _encodeFieldInt32Array(prefix, isPreformatted: true, value: value)
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: [UInt8]) throws(CodingError.Encoding) {
        try _encodeFieldUInt8Array(prefix, isPreformatted: true, value: value)
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: [String]) throws(CodingError.Encoding) {
        try _encodeFieldStringArray(prefix, isPreformatted: true, value: value)
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func _encodePreformatted(_ prefix: StaticString, value: [String: String]) throws(CodingError.Encoding) {
        try _encodeFieldStringStringDictionary(prefix, isPreformatted: true, value: value)
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func _encodePreformatted<let N: Int>(_ prefix: StaticString, value: borrowing InlineArray<N, Double>) throws(CodingError.Encoding) {
        var caught: CodingError.Encoding?
        value.span.withUnsafeBufferPointer { buf in
            do throws(CodingError.Encoding) {
                if _fastPath(!self.innerEncoder.state.writer.pretty && self.innerEncoder.state.depth < JSONWriter.maximumRecursionDepth) {
                    self._encodeFieldCollectionKey(prefix, isPreformatted: true)
                    try self.innerEncoder._encodeCompactDoubleBuffer(buf, enclosingFieldKey: prefix, isPreformattedPrefix: true)
                } else {
                    try self._encodePreformatted(prefix) { encoder throws(CodingError.Encoding) in
                        try encoder._encodePrettyDoubleBuffer(buf)
                    }
                }
            } catch { caught = error }
        }
        if let caught { throw caught }
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func _encodePreformatted<let N: Int>(_ prefix: StaticString, value: borrowing InlineArray<N, Float>) throws(CodingError.Encoding) {
        var caught: CodingError.Encoding?
        value.span.withUnsafeBufferPointer { buf in
            do throws(CodingError.Encoding) {
                if _fastPath(!self.innerEncoder.state.writer.pretty && self.innerEncoder.state.depth < JSONWriter.maximumRecursionDepth) {
                    self._encodeFieldCollectionKey(prefix, isPreformatted: true)
                    try self.innerEncoder._encodeCompactFloatBuffer(buf, enclosingFieldKey: prefix, isPreformattedPrefix: true)
                } else {
                    try self._encodePreformatted(prefix) { encoder throws(CodingError.Encoding) in
                        try encoder._encodePrettyFloatBuffer(buf)
                    }
                }
            } catch { caught = error }
        }
        if let caught { throw caught }
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func _encodePreformatted<let N: Int>(_ prefix: StaticString, value: borrowing InlineArray<N, UInt8>) throws(CodingError.Encoding) {
        if _fastPath(!innerEncoder.state.writer.pretty && innerEncoder.state.depth < JSONWriter.maximumRecursionDepth) {
            _encodeFieldCollectionKey(prefix, isPreformatted: true)
            try innerEncoder._encodeUInt8SpanAsArray(value.span.bytes)
            return
        }
        let raw = value.span.bytes
        try _encodePreformatted(prefix) { encoder throws(CodingError.Encoding) in
            try encoder._encodeUInt8SpanAsArray(raw)
        }
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func _encodePreformatted<let N: Int>(_ prefix: StaticString, value: borrowing InlineArray<N, Int>) throws(CodingError.Encoding) {
        var caught: CodingError.Encoding?
        value.span.withUnsafeBufferPointer { buf in
            do throws(CodingError.Encoding) {
                if _fastPath(!self.innerEncoder.state.writer.pretty && self.innerEncoder.state.depth < JSONWriter.maximumRecursionDepth) {
                    self._encodeFieldCollectionKey(prefix, isPreformatted: true)
                    try self.innerEncoder._encodeCompactIntBuffer(buf)
                } else {
                    try self._encodePreformatted(prefix) { encoder throws(CodingError.Encoding) in
                        try encoder._encodePrettyIntBuffer(buf)
                    }
                }
            } catch { caught = error }
        }
        if let caught { throw caught }
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func _encodePreformatted<let N: Int>(_ prefix: StaticString, value: borrowing InlineArray<N, UInt64>) throws(CodingError.Encoding) {
        var caught: CodingError.Encoding?
        value.span.withUnsafeBufferPointer { buf in
            do throws(CodingError.Encoding) {
                if _fastPath(!self.innerEncoder.state.writer.pretty && self.innerEncoder.state.depth < JSONWriter.maximumRecursionDepth) {
                    self._encodeFieldCollectionKey(prefix, isPreformatted: true)
                    try self.innerEncoder._encodeCompactUInt64Buffer(buf)
                } else {
                    try self._encodePreformatted(prefix) { encoder throws(CodingError.Encoding) in
                        try encoder._encodePrettyUInt64Buffer(buf)
                    }
                }
            } catch { caught = error }
        }
        if let caught { throw caught }
    }

    @inline(__always) @_alwaysEmitIntoClient @_lifetime(self: copy self)
    public mutating func _encodePreformatted<let N: Int>(_ prefix: StaticString, value: borrowing InlineArray<N, Int64>) throws(CodingError.Encoding) {
        var caught: CodingError.Encoding?
        value.span.withUnsafeBufferPointer { buf in
            do throws(CodingError.Encoding) {
                if _fastPath(!self.innerEncoder.state.writer.pretty && self.innerEncoder.state.depth < JSONWriter.maximumRecursionDepth) {
                    self._encodeFieldCollectionKey(prefix, isPreformatted: true)
                    try self.innerEncoder._encodeCompactInt64Buffer(buf)
                } else {
                    try self._encodePreformatted(prefix) { encoder throws(CodingError.Encoding) in
                        try encoder._encodePrettyInt64Buffer(buf)
                    }
                }
            } catch { caught = error }
        }
        if let caught { throw caught }
    }

    /// Outlined prefix-write + coding-path wrapper for nested structs, arrays, and `@CodableBy` strategies.
    @inline(never)
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted(
        _ prefix: StaticString,
        valueEncoder: (inout JSONDirectEncoder) throws(CodingError.Encoding) -> Void
    ) throws(CodingError.Encoding) {
        innerEncoder.state.writer.writePreformattedKey(prefix)
        encodedFirstKey = true
        let slice = JSONWriter._rawKeySlice(fromPreformattedPrefix: prefix)
        let keyBuffer = UnsafeBufferPointer(start: slice.ptr, count: slice.count)
        innerEncoder.state.currentTopCodingPathNode.pointee.setBorrowedDictionaryKey(keyBuffer)
        defer {
            innerEncoder.state.currentTopCodingPathNode.pointee.clearBorrowedDictionaryKey()
        }
        try valueEncoder(&innerEncoder)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted<T: JSONEncodable & ~Copyable>(
        _ prefix: StaticString,
        value: borrowing T
    ) throws(CodingError.Encoding) {
        try self._encodePreformatted(prefix) { encoder throws(CodingError.Encoding) in
            try encoder.encode(value)
        }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted<T: JSONEncodable & CommonEncodable & ~Copyable>(
        _ prefix: StaticString,
        value: borrowing T
    ) throws(CodingError.Encoding) {
        try self._encodePreformatted(prefix) { encoder throws(CodingError.Encoding) in
            @_transparent func asJSON<TAsJSON: JSONEncodable & ~Copyable>(_ v: borrowing TAsJSON) throws(CodingError.Encoding) {
                try encoder.encode(v)
            }
            try asJSON(value)
        }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted<T: CommonEncodable & ~Copyable>(
        _ prefix: StaticString,
        value: borrowing T
    ) throws(CodingError.Encoding) {
        try self._encodePreformatted(prefix) { encoder throws(CodingError.Encoding) in
            try encoder.encode(value)
        }
    }

#if !hasFeature(Embedded)
    @_disfavoredOverload
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func _encodePreformatted<T: Encodable>(
        _ prefix: StaticString,
        value: T
    ) throws(CodingError.Encoding) {
        try self._encodePreformatted(prefix) { encoder throws(CodingError.Encoding) in
            try encoder.encode(value)
        }
    }
#endif
    
#if !hasFeature(Embedded)
    /// Convenience: encode an Encodable value for a key.
    @_disfavoredOverload
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<T: Encodable>(key: UTF8Span, checkForEscapes: Bool = true, value: T) throws(CodingError.Encoding) {
        try self.encode(key: key, checkForEscapes: checkForEscapes) { encoder throws(CodingError.Encoding) in try encoder.encode(value) }
    }
    
    /// Convenience: encode an Encodable value for a key.
    @_disfavoredOverload
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<T: Encodable>(key: String, value: T) throws(CodingError.Encoding) {
        try self.encode(key: key.utf8Span, checkForEscapes: true, value: value)
    }
#endif
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension JSONDirectEncoder {
    @frozen
    public struct ArrayEncoder: CommonArrayEncoder, ~Copyable, ~Escapable {
        @usableFromInline
        var innerEncoder: JSONDirectEncoder
        @usableFromInline
        var elementIndex: Int
        @usableFromInline
        let codingPathIndex: Int
        
        @inlinable
        @_lifetime(immortal)
        init(statePtr: UnsafeMutablePointer<State>, codingPathIndex: Int) {
            self.innerEncoder = JSONDirectEncoder(statePtr: statePtr)
            self.elementIndex = -1
            self.codingPathIndex = codingPathIndex
        }
        
        @inlinable
        @_lifetime(self: copy self)
        public mutating func encodeElement(_ elementEncoder: (inout JSONDirectEncoder) throws(CodingError.Encoding) -> Void) throws(CodingError.Encoding) {
            let idx = elementIndex &+ 1
            elementIndex = idx
            if _fastPath(!innerEncoder.state.writer.pretty) {
                if idx > 0 {
                    innerEncoder.state.writer.write(ascii: ._comma)
                }
            } else {
                innerEncoder.state.writer.prepareForArrayElement(first: idx == 0)
            }
            innerEncoder.state._setCodingPathArrayIndex(at: codingPathIndex, idx)
            try elementEncoder(&innerEncoder)
        }

        @_optimize(size)
        public var codingPath: CodingPath {
            if elementIndex >= 0 {
                innerEncoder.statePtr.pointee._setCodingPathArrayIndex(at: codingPathIndex, elementIndex)
            }
            return innerEncoder.codingPath
        }
    }
}

// MARK: - Convenience Extensions for ArrayEncoder

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension JSONDirectEncoder.ArrayEncoder {
    /// Convenience: encode a JSONEncodable value.
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<T: JSONEncodable & ~Copyable>(_ value: borrowing T) throws(CodingError.Encoding) {
        try self.encodeElement { encoder throws(CodingError.Encoding) in try encoder.encode(value) }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(_ value: UInt64) throws(CodingError.Encoding) {
        let idx = elementIndex &+ 1
        elementIndex = idx
        if _fastPath(!innerEncoder.state.writer.pretty) {
            innerEncoder.state.writer.data.reserveCapacity(innerEncoder.state.writer.data._count &+ 21)
            if idx > 0 { innerEncoder.state.writer.data._appendUnchecked(._comma) }
            innerEncoder.state.writer._writeUInt64Reserved(value)
            return
        }
        innerEncoder.state.writer.prepareForArrayElement(first: idx == 0)
        innerEncoder.state.writer.writeInteger(value)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(_ value: Int64) throws(CodingError.Encoding) {
        let idx = elementIndex &+ 1
        elementIndex = idx
        if _fastPath(!innerEncoder.state.writer.pretty) {
            innerEncoder.state.writer.data.reserveCapacity(innerEncoder.state.writer.data._count &+ 21)
            if idx > 0 { innerEncoder.state.writer.data._appendUnchecked(._comma) }
            if _fastPath(value >= 0) {
                innerEncoder.state.writer._writeUInt64Reserved(UInt64(bitPattern: value))
            } else {
                innerEncoder.state.writer.data._appendUnchecked(._minus)
                innerEncoder.state.writer._writeUInt64Reserved(0 &- UInt64(bitPattern: value))
            }
            return
        }
        innerEncoder.state.writer.prepareForArrayElement(first: idx == 0)
        innerEncoder.state.writer.writeInteger(value)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(_ value: Int) throws(CodingError.Encoding) {
        try encode(Int64(value))
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(_ value: UInt8) throws(CodingError.Encoding) {
        let idx = elementIndex &+ 1
        elementIndex = idx
        if _fastPath(!innerEncoder.state.writer.pretty) {
            innerEncoder.state.writer.data.reserveCapacity(innerEncoder.state.writer.data._count &+ 4)
            if idx > 0 { innerEncoder.state.writer.data._appendUnchecked(._comma) }
            innerEncoder.state.writer._writeUInt8Reserved(value)
            return
        }
        innerEncoder.state.writer.prepareForArrayElement(first: idx == 0)
        innerEncoder.state.writer.writeInteger(value)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(_ value: Bool) throws(CodingError.Encoding) {
        let idx = elementIndex &+ 1
        elementIndex = idx
        if _fastPath(!innerEncoder.state.writer.pretty) {
            innerEncoder.state.writer.data.reserveCapacity(innerEncoder.state.writer.data._count &+ 6)
            if idx > 0 { innerEncoder.state.writer.data._appendUnchecked(._comma) }
            let dst = innerEncoder.state.writer.data._freePointer
            if value {
                JSONWriter._storeTrue(at: dst)
                innerEncoder.state.writer.data._count &+= 4
            } else {
                JSONWriter._storeFalse(at: dst)
                innerEncoder.state.writer.data._count &+= 5
            }
            return
        }
        innerEncoder.state.writer.prepareForArrayElement(first: idx == 0)
        if value { innerEncoder.state.writer.write("true") } else { innerEncoder.state.writer.write("false") }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(_ value: borrowing String) throws(CodingError.Encoding) {
        let idx = elementIndex &+ 1
        elementIndex = idx
        if _fastPath(!innerEncoder.state.writer.pretty) {
            if idx > 0 { innerEncoder.state.writer.write(ascii: ._comma) }
        } else {
            innerEncoder.state.writer.prepareForArrayElement(first: idx == 0)
        }
        innerEncoder.state.writer.serializeString(value, checkForEscapes: true)
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _encodeDoubleSlow(_ value: Double, index: Int) throws(CodingError.Encoding) {
        innerEncoder.state.writer.prepareForArrayElement(first: index == 0)
        if (value.bitPattern & 0x7FF0_0000_0000_0000) != 0x7FF0_0000_0000_0000 {
            innerEncoder.state.writer.writeFiniteDouble(value)
            return
        }
        innerEncoder.state._setCodingPathArrayIndex(at: codingPathIndex, index)
        try innerEncoder._encodeNonConformingFloat(value)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(_ value: Double) throws(CodingError.Encoding) {
        let idx = elementIndex &+ 1
        elementIndex = idx
        if _fastPath(!innerEncoder.state.writer.pretty && (value.bitPattern & 0x7FF0_0000_0000_0000) != 0x7FF0_0000_0000_0000) {
            innerEncoder.state.writer.data.reserveCapacity(innerEncoder.state.writer.data._count &+ 37)
            if idx > 0 { innerEncoder.state.writer.data._appendUnchecked(._comma) }
            innerEncoder.state.writer.writeFiniteDoubleReserved(value)
            return
        }
        try _encodeDoubleSlow(value, index: idx)
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    @_lifetime(self: copy self)
    internal mutating func _encodeFloatSlow(_ value: Float, index: Int) throws(CodingError.Encoding) {
        innerEncoder.state.writer.prepareForArrayElement(first: index == 0)
        if (value.bitPattern & 0x7F80_0000) != 0x7F80_0000 {
            innerEncoder.state.writer.writeFiniteFloat(value)
            return
        }
        innerEncoder.state._setCodingPathArrayIndex(at: codingPathIndex, index)
        try innerEncoder._encodeNonConformingFloat(value)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode(_ value: Float) throws(CodingError.Encoding) {
        let idx = elementIndex &+ 1
        elementIndex = idx
        if _fastPath(!innerEncoder.state.writer.pretty && (value.bitPattern & 0x7F80_0000) != 0x7F80_0000) {
            innerEncoder.state.writer.data.reserveCapacity(innerEncoder.state.writer.data._count &+ 37)
            if idx > 0 { innerEncoder.state.writer.data._appendUnchecked(._comma) }
            innerEncoder.state.writer.writeFiniteFloatReserved(value)
            return
        }
        try _encodeFloatSlow(value, index: idx)
    }
    
#if !hasFeature(Embedded)
    /// Convenience: encode an Encodable value.
        @_disfavoredOverload
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<T: Encodable>(_ value: T) throws(CodingError.Encoding) {
        try self.encodeElement { encoder throws(CodingError.Encoding) in try encoder.encode(value) }
    }
#endif
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension JSONDirectEncoder {
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encodeStructFields(count: Int?, _ closure: (inout StructEncoder) throws(CodingError.Encoding) -> Void) throws(CodingError.Encoding) {
        if count == nil || (count ?? 0) > 1 {
            state.hasPotentiallyUnsortedObject = true
        }
        try self._encodeDictionaryBody(closure)
    }

    @inlinable
    @_lifetime(self: copy self)
    public mutating func _encodeStructFieldsSorted(count: Int?, _ closure: (inout StructEncoder) throws(CodingError.Encoding) -> Void) throws(CodingError.Encoding) {
        try self._encodeDictionaryBody(closure)
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encodeDictionary(elementCount: Int?, _ closure: (inout DictionaryEncoder) throws(CodingError.Encoding) -> Void) throws(CodingError.Encoding) {
        if elementCount == nil || (elementCount ?? 0) > 1 {
            state.hasPotentiallyUnsortedObject = true
        }
        try self._encodeDictionaryBody(closure)
    }
    
    @inlinable
    @_lifetime(self: copy self)
    public mutating func encodeArray(elementCount: Int?, _ closure: (inout ArrayEncoder) throws(CodingError.Encoding) -> Void) throws(CodingError.Encoding) {
        if let count = elementCount, _fastPath(!state.writer.pretty && count > 0 && count <= 8) {
            state.writer.data.reserveCapacity(state.writer.data._count &+ count &* 38 &+ 2)
        }
        try self.encodeArray(closure)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encodeArray<Element: CommonEncodable>(_ array: [Element]) throws(CodingError.Encoding) {
        try encodeArray { arrayEncoder throws(CodingError.Encoding) in
            for element in array {
                try arrayEncoder.encode(element)
            }
        }
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encodeArray(_ array: [Double]) throws(CodingError.Encoding) {
        try self.encode(array)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encodeArray(_ array: [Float]) throws(CodingError.Encoding) {
        try self.encode(array)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encodeArray(_ array: [UInt64]) throws(CodingError.Encoding) {
        try self.encode(array)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encodeArray(_ array: [Int64]) throws(CodingError.Encoding) {
        try self.encode(array)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encodeArray(_ array: [Int]) throws(CodingError.Encoding) {
        try self.encode(array)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encodeArray(_ array: [UInt32]) throws(CodingError.Encoding) {
        try self.encode(array)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encodeArray(_ array: [Int32]) throws(CodingError.Encoding) {
        try self.encode(array)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encodeArray(_ array: [String]) throws(CodingError.Encoding) {
        try self.encode(array)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encodeDictionary(_ dictionary: [String: String]) throws(CodingError.Encoding) {
        try self.encode(dictionary)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encodeDictionary<Key: CodingStringKeyRepresentable, Value: CommonEncodable>(_ dictionary: [Key: Value]) throws(CodingError.Encoding) {
        try encodeDictionary(elementCount: dictionary.count) { dictEncoder throws(CodingError.Encoding) in
            for (key, value) in dictionary {
                try key.withCodingStringUTF8Span { keySpan throws(CodingError.Encoding) in
                    try dictEncoder.encode(key: keySpan, value: value)
                }
            }
        }
    }
    
    @_lifetime(self: copy self)
    public mutating func encodeBytes(_ bytes: some Sequence<UInt8>, count: Int?) throws(CodingError.Encoding) {
        var encodeError: CodingError.Encoding?
        let done: Void? = bytes.withContiguousStorageIfAvailable { buf in
            do throws(CodingError.Encoding) {
                try self.encodeBytes(RawSpan(_unsafeElements: buf))
            } catch {
                encodeError = error
            }
        }
        if let encodeError { throw encodeError }
        if done != nil { return }
        if state.options.bytesEncodingStrategy == .base64 {
            let collected = Array(bytes)
            try self.encodeBytes(collected.span.bytes)
            return
        }
        if let count, count > 0 {
            let (scaled, mulOverflow) = count.multipliedReportingOverflow(by: 4)
            if !mulOverflow {
                let (withBrackets, brOverflow) = scaled.addingReportingOverflow(2)
                if !brOverflow {
                    let (needed, addOverflow) = state.writer.data._count.addingReportingOverflow(withBrackets)
                    if !addOverflow {
                        state.writer.data.reserveCapacity(needed)
                    }
                }
            }
        }
        try self.encodeArray { arrayEncoder throws(CodingError.Encoding) in
            for byte in bytes {
                try arrayEncoder.encode(byte)
            }
        }
    }
}

// MARK: - Convenience Extensions for Context-based Encoding

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension JSONDirectEncoder {
    /// Convenience: encode a JSONEncodable value using its default implementation.
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<T: JSONEncodable & ~Copyable>(_ value: borrowing T) throws(CodingError.Encoding) {
        try value.encode(to: &self)
    }
    
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<T: JSONEncodable & CommonEncodable & ~Copyable>(_ value: borrowing T) throws(CodingError.Encoding) {
        @_transparent func asJSON<TAsJSON: JSONEncodable & ~Copyable>(_ jsonValue: borrowing TAsJSON) throws(CodingError.Encoding) {
            try self.encode(jsonValue)
        }
        return try asJSON(value)
    }
    
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<T: JSONEncodable & CommonEncodable>(_ value: borrowing T) throws(CodingError.Encoding) {
        @_transparent func asJSON<TAsJSON: JSONEncodable>(_ jsonValue: borrowing TAsJSON) throws(CodingError.Encoding) {
            try self.encode(jsonValue)
        }
        return try asJSON(value)
    }
    
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<T: CommonEncodable & ~Copyable>(_ value: borrowing T) throws(CodingError.Encoding) {
        try value.encode(to: &self)
    }

    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<T: CommonEncodable>(_ value: borrowing T) throws(CodingError.Encoding) {
        try value.encode(to: &self)
    }
    
    /// Convenience: encode using an explicit context (inout version for stateful contexts).
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<T: JSONEncodableWithContext & ~Copyable>(_ value: borrowing T, context: inout T.JSONEncodingContext) throws(CodingError.Encoding) {
        try value.encode(to: &self, context: &context)
    }
    
    /// Convenience: encode using an explicit context (copyable version for static member syntax).
    /// This enables clean syntax: `encoder.encode(date, context: .iso8601)`
    @inline(__always)
    @_alwaysEmitIntoClient
    @_lifetime(self: copy self)
    public mutating func encode<T: JSONEncodableWithContext & ~Copyable>(_ value: borrowing T, context: T.JSONEncodingContext) throws(CodingError.Encoding) where T.JSONEncodingContext: Copyable {
        try value.encode(to: &self, context: context)
    }
}

#if !hasFeature(Embedded)
// MARK: - Convenience Extension for Encodable support

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension JSONDirectEncoder {
    @inline(__always)
    @_lifetime(self: copy self)
    private mutating func _encodeExistentialJSONEncodable<T: JSONEncodable>(_ value: T) throws(CodingError.Encoding) {
        try value.encode(to: &self)
    }

    @_disfavoredOverload
    @_optimize(size)
    @_lifetime(self: copy self)
    public mutating func encode<T: Encodable>(_ value: T) throws(CodingError.Encoding) {
        if let jsonEncodable = value as? any JSONEncodable {
            try _encodeExistentialJSONEncodable(jsonEncodable)
            return
        }
        do {
            let encoder = AdaptorEncoder<JSONPrimitive>(
                encoderContext: .init(userInfo: [:], options: state.options),
                lazyRootCodingPathNode: UnsafePointer(state.currentTopCodingPathNode)
            )
            defer { encoder._lazyRootCodingPathNode = nil }
            try encoder.encode(value)
            let encodedValue = encoder.encodedValue
            try encodedValue.encode(to: &self)
        } catch let codingError as CodingError.Encoding {
            throw codingError
        } catch {
            throw CodingError.invalidEncodedValue(valueDescription: String(describing: error), at: self.codingPath)
        }
    }
}
#endif
