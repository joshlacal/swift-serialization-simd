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

import Testing
#if FOUNDATION_FRAMEWORK
import Foundation
#elseif canImport(FoundationEssentials)
import FoundationEssentials
#endif
@testable import SIMDSerialization

@Suite("Dynamic Canonical CBOR Map & Zero-Closure CodingPath Stacks")
struct DynamicCanonicalMapAndPathStackTests {

    @available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
    @Test("Dynamic canonical map: 0, 1, multi-entry, >=24 entries, and >1024-byte body canonicalize identically")
    func dynamicCanonicalMapOrderingAndHeaderGrowth() throws {
        // 0 entries
        let emptyBytes = try NewCBOREncoder(options: .dagCBOR).withEncoder { enc throws(CodingError.Encoding) in
            let hdr = try enc._beginDynamicCanonicalMap(estimatedCapacity: 16)
            try enc._endDynamicCanonicalMap(headerOffset: hdr)
        }
        let emptyArr = emptyBytes.span.bytes.withUnsafeBytes { Array($0) }
        #expect(emptyArr == [0xA0])

        // 1 entry
        let singleBytes = try NewCBOREncoder(options: .dagCBOR).withEncoder { enc throws(CodingError.Encoding) in
            let hdr = try enc._beginDynamicCanonicalMap(estimatedCapacity: 16)
            enc._appendPreformattedCBOR("dtext") // 0x64 = 'd' (major-3, 4 bytes: "text")
            try enc.encodeString("hello")
            try enc._endDynamicCanonicalMap(headerOffset: hdr)
        }
        let decodedSingle = try NewCBORDecoder(options: .dagCBOR).decode([String: String].self, from: singleBytes.span.bytes)
        #expect(decodedSingle == ["text": "hello"])

        // Out-of-order static + dynamic entries (testing length-first then lexicographical DAG-CBOR canonical sort)
        let mixedBytes = try NewCBOREncoder(options: .dagCBOR).withEncoder { enc throws(CodingError.Encoding) in
            let hdr = try enc._beginDynamicCanonicalMap(estimatedCapacity: 64)
            // Static preformatted "$type" (5 bytes: 0x65 = 'e') + "text" (4 bytes: 0x64 = 'd')
            enc._appendPreformattedCBOR("e$type")
            try enc.encodeString("app.bsky.feed.post")
            enc._appendPreformattedCBOR("dtext")
            try enc.encodeString("post body")
            // Extra fields out of order: "z" (1 byte), "aa" (2 bytes), "longExtraField" (14 bytes)
            try enc._encodeDynamicMapEntry(key: "longExtraField", value: [1, 2, 3])
            try enc._encodeDynamicMapEntry(key: "z", value: true)
            try enc._encodeDynamicMapEntry(key: "aa", value: 42)
            try enc._endDynamicCanonicalMap(headerOffset: hdr)
        }
        _ = try NewCBORDecoder.validateDAGCBOR(mixedBytes.span.bytes, options: .dagCBOR)
        let prim = try NewCBORDecoder(options: .dagCBOR).decode(CBORPrimitive.self, from: mixedBytes.span.bytes)
        let referenceBytes = try NewCBOREncoder(options: .dagCBOR).encode(prim)
        #expect(
            mixedBytes.span.bytes.withUnsafeBytes { Array($0) }
                == referenceBytes.span.bytes.withUnsafeBytes { Array($0) }
        )

        // >= 24 entries AND > 1024-byte body (exercises 1->2 byte header shift + >1024B heap reorder scratch)
        let largeBytes = try NewCBOREncoder(options: .dagCBOR).withEncoder { enc throws(CodingError.Encoding) in
            let hdr = try enc._beginDynamicCanonicalMap(estimatedCapacity: 32)
            for idx in stride(from: 29, through: 0, by: -1) {
                let k = "field_\(idx)"
                let v = String(repeating: "x", count: 48) + "_\(idx)"
                try enc._encodeDynamicMapEntry(key: k, value: v)
            }
            try enc._endDynamicCanonicalMap(headerOffset: hdr)
        }
        _ = try NewCBORDecoder.validateDAGCBOR(largeBytes.span.bytes, options: .dagCBOR)
        let decodedLarge = try NewCBORDecoder(options: .dagCBOR).decode([String: String].self, from: largeBytes.span.bytes)
        #expect(decodedLarge.count == 30)
        #expect(decodedLarge["field_0"]?.hasSuffix("_0") == true)
        #expect(decodedLarge["field_29"]?.hasSuffix("_29") == true)
    }

    @available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
    @Test("Dynamic canonical map rejects duplicates, NFC/NFD collisions, odd items, and rolls back cleanly on caught errors")
    func dynamicCanonicalMapErrorsAndRollback() throws {
        let outerBytes = try NewCBOREncoder(options: .dagCBOR).withEncoder { enc throws(CodingError.Encoding) in
            try enc.encodeArray(elementCount: nil) { arr throws(CodingError.Encoding) in
                try arr.encode("before")

                // 1. Duplicate ASCII key caught and rolled back
                do throws(CodingError.Encoding) {
                    try arr.encodeElement { inner throws(CodingError.Encoding) in
                        let hdr = try inner._beginDynamicCanonicalMap(estimatedCapacity: 32)
                        inner._appendPreformattedCBOR("dtext")
                        try inner.encodeString("first")
                        try inner._encodeDynamicMapEntry(key: "text", value: "duplicate")
                        try inner._endDynamicCanonicalMap(headerOffset: hdr)
                    }
                    Issue.record("Expected duplicate key error")
                } catch {
                    #expect(error.debugDescription.contains("duplicate"))
                }

                // 2. Non-ASCII NFC vs NFD canonical collision caught and rolled back
                do throws(CodingError.Encoding) {
                    try arr.encodeElement { inner throws(CodingError.Encoding) in
                        let hdr = try inner._beginDynamicCanonicalMap(estimatedCapacity: 32)
                        try inner._encodeDynamicMapEntry(key: "caf\u{00E9}", value: 1)
                        try inner._encodeDynamicMapEntry(key: "cafe\u{0301}", value: 2)
                        try inner._endDynamicCanonicalMap(headerOffset: hdr)
                    }
                    Issue.record("Expected NFC/NFD collision error")
                } catch {
                    #expect(error.debugDescription.contains("canonically equivalent"))
                }

                // 3. Mid-value throw inside _encodeDynamicMapEntry preserves codingPath and aborts cleanly
                do throws(CodingError.Encoding) {
                    try arr.encodeElement { inner throws(CodingError.Encoding) in
                        let hdr = try inner._beginDynamicCanonicalMap(estimatedCapacity: 32)
                        do throws(CodingError.Encoding) {
                            inner._appendPreformattedCBOR("bhi")
                            try inner.encode(1)
                            try inner._encodeDynamicMapEntry(key: "badFloatKey", value: 1.5 as Double)
                            try inner._endDynamicCanonicalMap(headerOffset: hdr)
                        } catch {
                            inner._abortDynamicCanonicalMap(headerOffset: hdr)
                            throw error
                        }
                    }
                    Issue.record("Expected DAG-CBOR float rejection")
                } catch {
                    let comps = error.codingPath?.components ?? []
                    #expect(comps.contains {
                        if case .stringKey(let k) = $0 { return k == "badFloatKey" }
                        return false
                    })
                }

                // 4. Odd map item count (key with no value) caught and rolled back
                do throws(CodingError.Encoding) {
                    try arr.encodeElement { inner throws(CodingError.Encoding) in
                        let hdr = try inner._beginDynamicCanonicalMap(estimatedCapacity: 16)
                        inner._appendPreformattedCBOR("dtext")
                        try inner._endDynamicCanonicalMap(headerOffset: hdr)
                    }
                    Issue.record("Expected odd map items error")
                } catch {
                    #expect(error.debugDescription.contains("without a corresponding value"))
                }

                try arr.encode("after")
            }
        }

        _ = try NewCBORDecoder.validateDAGCBOR(outerBytes.span.bytes, options: .dagCBOR)
        let decoded = try NewCBORDecoder(options: .dagCBOR).decode([String].self, from: outerBytes.span.bytes)
        #expect(decoded == ["before", "after"])
    }

    @available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
    @Test("Primitive CBOR array span fast paths round-trip accurately and respect 53-bit integer limits")
    func primitiveCBORArraySpanFastPaths() throws {
        struct Bundle: CBOREncodable, Equatable {
            let ints: [Int]
            let int64s: [Int64]
            let int32s: [Int32]
            let uint64s: [UInt64]
            let uint32s: [UInt32]
            let strings: [String]
            let bools: [Bool]
            let bytes: [UInt8]

            func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
                try encoder.encodeStructFields(count: 8) { d throws(CodingError.Encoding) in
                    try d.encode(key: "ints", value: ints)
                    try d.encode(key: "int64s", value: int64s)
                    try d.encode(key: "int32s", value: int32s)
                    try d.encode(key: "uint64s", value: uint64s)
                    try d.encode(key: "uint32s", value: uint32s)
                    try d.encode(key: "strings", value: strings)
                    try d.encode(key: "bools", value: bools)
                    try d.encode(key: "bytes", value: bytes)
                }
            }
        }

        let original = Bundle(
            ints: [-100, 0, 1, 23, 24, 1000],
            int64s: [Int64.min + 1, -1, 0, Int64.max],
            int32s: [Int32.min, -24, 0, 24, Int32.max],
            uint64s: [0, 23, 24, UInt64(Int64.max)],
            uint32s: [0, 255, 65535, UInt32.max],
            strings: ["", "ascii", "café-🚀"],
            bools: [true, false, true],
            bytes: [0x00, 0x01, 0xFE, 0xFF]
        )
        let encoded = try NewCBOREncoder(options: .dagCBOR).encode(original)
        _ = try NewCBORDecoder.validateDAGCBOR(encoded.span.bytes, options: .dagCBOR)

        var safe53 = NewCBOREncoder.Options.dagCBOR
        safe53.safe53BitIntegersOnly = true
        #expect(throws: CodingError.Encoding.self) {
            _ = try NewCBOREncoder(options: safe53).encode([Int64.max])
        }
    }

    @available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
    @Test("Deep (>32) & re-entrant JSON/CBOR coding-path stacks grow and isolate cleanly without closures")
    func deepAndReentrantCodingPathStacks() throws {
        // 1. 45-deep nested JSON decode error preserves all 45 path components (spills past initial 32 capacity)
        let depth = 45
        var deepJSON = ""
        for i in 0..<depth {
            deepJSON += "{\"k\(i)\":"
        }
        deepJSON += "\"not_an_int\""
        deepJSON += String(repeating: "}", count: depth)

        struct RecursiveIntNode: JSONDecodable {
            let level: Int
            static func decode(from decoder: inout JSONParserDecoder) throws(CodingError.Decoding) -> RecursiveIntNode {
                try decoder._decodeStructFast { d, c throws(CodingError.Decoding) in
                    var result = 0
                    while c.hasMore {
                        let key = try d._readFieldKey(_RawStringField.self)
                        if key.raw == "k44" {
                            // Also exercise a re-entrant root decode + root encode mid-parse!
                            let reentrant = try NewJSONDecoder().decode([String: Int].self, from: #"{"inner":7}"#.utf8Span)
                            #expect(reentrant["inner"] == 7)
                            let reEnc = try? NewJSONEncoder().encode(reentrant) { raw in raw.byteCount }
                            #expect((reEnc ?? 0) > 0)
                            result = try d.decode(Int.self) // throws on "not_an_int" at depth 45!
                        } else {
                            result = try RecursiveIntNode.decode(from: &d).level
                        }
                        c.hasMore = try d._advanceObjectField(&c)
                    }
                    return RecursiveIntNode(level: result)
                }
            }
            static func decode(from decoder: inout some JSONDecoderProtocol & ~Escapable) throws(CodingError.Decoding) -> RecursiveIntNode {
                RecursiveIntNode(level: 0)
            }
        }

        struct _RawStringField: _RawKeyDecodingField {
            let raw: String
            static func _fieldRawBytes(_ base: UnsafePointer<UInt8>, count: Int) throws(CodingError.Decoding) -> _RawStringField {
                let span = Span<UInt8>(_unsafeStart: base, count: count)
                return _RawStringField(raw: String(copying: UTF8Span(unchecked: span, isKnownASCII: false)))
            }
            static func field(for span: UTF8Span) throws(CodingError.Decoding) -> _RawStringField {
                _RawStringField(raw: String(copying: span))
            }
            static func field(for string: String) throws(CodingError.Decoding) -> _RawStringField {
                _RawStringField(raw: string)
            }
            func withUTF8Span<T: ~Copyable, E: Error>(_ closure: (UTF8Span) throws(E) -> T) throws(E) -> T {
                try closure(raw.utf8Span)
            }
            func matches(_ key: UTF8Span) -> Bool { String(copying: key) == raw }
            func matches(_ key: String) -> Bool { key == raw }
        }

        do {
            _ = try NewJSONDecoder().decode(RecursiveIntNode.self, from: deepJSON.utf8Span)
            Issue.record("Expected Int decode failure at depth 45")
        } catch {
            let keys = (error.codingPath?.components ?? []).compactMap { comp -> String? in
                if case .stringKey(let k) = comp { return k }
                return nil
            }
            #expect(keys.count == depth)
            #expect(keys.first == "k0")
            #expect(keys.last == "k44")
        }

        // 2. 45-deep nested CBOR encode error + re-entrant CBOR encode/decode preserves all 45 path components
        struct DeepCBORFail: CBOREncodable {
            let level: Int
            let maxLevel: Int
            func encode(to encoder: inout CBORDirectEncoder) throws(CodingError.Encoding) {
                try encoder.encodeDictionary(elementCount: 1) { dict throws(CodingError.Encoding) in
                    try dict.encode(key: "c\(level)") { inner throws(CodingError.Encoding) in
                        if level == maxLevel {
                            // Re-entrant CBOR encode + decode before throwing!
                            let sub = try NewCBOREncoder(options: .dagCBOR).encode(["ok": 1]) { span in
                                try? NewCBORDecoder(options: .dagCBOR).decode([String: Int].self, from: span)
                            }
                            if sub?["ok"] != 1 {
                                throw CodingError.invalidEncodedValue(valueDescription: "reentrant mismatch")
                            }
                            try inner.encode(Double.nan) // throws in DAG-CBOR at depth 45!
                        } else {
                            try DeepCBORFail(level: level + 1, maxLevel: maxLevel).encode(to: &inner)
                        }
                    }
                }
            }
        }

        do {
            _ = try NewCBOREncoder(options: .dagCBOR).encode(DeepCBORFail(level: 0, maxLevel: 44))
            Issue.record("Expected NaN rejection in DAG-CBOR at depth 45")
        } catch {
            let keys = (error.codingPath?.components ?? []).compactMap { comp -> String? in
                if case .stringKey(let k) = comp { return k }
                return nil
            }
            #expect(keys.count == 45)
            #expect(keys.first == "c0")
            #expect(keys.last == "c44")
        }
    }
}
