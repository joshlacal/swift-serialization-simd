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

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension JSONParserDecoder {
    
    @usableFromInline
    @frozen
    internal struct ParserState: ~Escapable {
        @usableFromInline
        var reader: DocumentReader

        @usableFromInline
        var depth: Int = 0
        
        @usableFromInline
        let options: _Borrow<NewJSONDecoder.Options>
        
        @usableFromInline
        let pathStorage: UnsafeMutablePointer<_DecoderCodingPathStorage>
        
        @inlinable
        @_lifetime(copy span, copy options)
        init(unvalidatedUTF8Span span: RawSpan, options: _Borrow<NewJSONDecoder.Options>, pathStorage: UnsafeMutablePointer<_DecoderCodingPathStorage>) {
            self.reader = .init(bytes: span)
            self.options = options
            self.pathStorage = pathStorage
        }
        
        @inlinable
        @_lifetime(copy utf8, copy options)
        init(utf8: UTF8Span, options: _Borrow<NewJSONDecoder.Options>, pathStorage: UnsafeMutablePointer<_DecoderCodingPathStorage>) {
            self.reader = .init(utf8: utf8)
            self.options = options
            self.pathStorage = pathStorage
        }
        
        @usableFromInline
        var codingPath: CodingPath {
            _DecoderCodingPathStorage.buildJSONCodingPath(self.pathStorage, in: self.reader.bytes)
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
        func _setTopArrayIndex(_ index: Int) {
            pathStorage.pointee.entries[pathStorage.pointee.count &- 1].keyEndOrIndex = index
        }

        /// The deepest array and object nesting this parse accepts
        /// (``NewJSONDecoder/Options/maximumRecursionDepth``).
        @inlinable
        @inline(__always)
        var maximumDepth: Int {
            self.options.pointer.pointee.maximumRecursionDepth
        }

        /// Whether a repeated key in one JSON object is refused
        /// (``NewJSONDecoder/Options/rejectsDuplicateKeys``).
        @inlinable
        @inline(__always)
        var rejectsDuplicateKeys: Bool {
            self.options.pointer.pointee.rejectsDuplicateKeys
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _throwEOF() throws(CodingError.Decoding) -> Never {
            throw JSONError.unexpectedEndOfFile.at(self.codingPath)
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _throwTooManyNestedContainers() throws(CodingError.Decoding) -> Never {
            throw JSONError.tooManyNestedArraysOrDictionaries().at(self.codingPath)
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _throwTooManyNestedContainersAtLocation() throws(CodingError.Decoding) -> Never {
            throw JSONError.tooManyNestedArraysOrDictionaries(location: reader.sourceLocation).at(self.codingPath)
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _throwUnexpectedCharacter(context: StaticString, ascii: UInt8) throws(CodingError.Decoding) -> Never {
            throw JSONError.unexpectedCharacter(context: context.description, ascii: ascii, location: reader.sourceLocation).at(self.codingPath)
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _throwUnexpectedCharacterNoContext(ascii: UInt8) throws(CodingError.Decoding) -> Never {
            throw JSONError.unexpectedCharacter(ascii: ascii, location: reader.sourceLocation).at(self.codingPath)
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _throwUnexpectedObjectKeyAtCurrent() throws(CodingError.Decoding) -> Never {
            guard let byte = reader.peek() else {
                throw JSONError.unexpectedEndOfFile.at(self.codingPath)
            }
            throw JSONError.unexpectedCharacter(context: "at beginning of object key", ascii: byte, location: reader.sourceLocation).at(self.codingPath)
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _throwUnexpectedAfterTopLevel(ascii: UInt8) throws(CodingError.Decoding) -> Never {
            throw JSONError.unexpectedCharacter(context: "after top-level values", ascii: ascii, location: reader.sourceLocation).at(.init([]))
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _throwDecodingError(expectedTypeDescription: StaticString) throws(CodingError.Decoding) -> Never {
            throw decodingError(expectedTypeDescription: expectedTypeDescription.description)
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
        mutating func _throwLeadingZero(at offset: Int) throws(CodingError.Decoding) -> Never {
            throw JSONError.numberWithLeadingZero(location: .countingLinesAndColumns(upTo: offset, in: reader.bytes)).at(self.codingPath)
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _throwNumberNotRepresentable(from start: Int, to end: Int) throws(CodingError.Decoding) -> Never {
            throw reader._errorNumberNotRepresentable(from: start, to: end).at(self.codingPath)
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _throwJSONError(_ error: JSONError) throws(CodingError.Decoding) -> Never {
            throw error.at(self.codingPath)
        }

        /// Inline 16B (`ldp` 2×`UInt64`) + 8B SWAR space-run skipper starting at `startOffset`
        /// (the byte immediately after `\n` or `' '`). Stops at the first non-space byte and returns it
        /// directly if `> ._space`, or delegates to `_consumeWhitespaceGeneralDecoding` for `\t`/`\r`/`\n`/control.
        @inline(__always)
        @_lifetime(self: copy self)
        private mutating func _skipSpacesAfterByteDecoding(from startOffset: Int) throws(CodingError.Decoding) -> UInt8 {
            let end = reader.endOffset
            var offset = startOffset
            #if _endian(little)
            let eightSpaces: UInt64 = 0x2020_2020_2020_2020
            while (end &- offset) >= 16 {
                let w0 = reader.bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: UInt64.self) ^ eightSpaces
                let w1 = reader.bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset &+ 8, as: UInt64.self) ^ eightSpaces
                if (w0 | w1) == 0 {
                    offset &+= 16
                    continue
                }
                let idx = w0 != 0
                    ? (offset &+ (w0.trailingZeroBitCount &>> 3))
                    : (offset &+ 8 &+ (w1.trailingZeroBitCount &>> 3))
                let b = reader.bytes._loadByteUnchecked(idx)
                reader.readOffset = idx
                if _fastPath(b > ._space) {
                    return b
                }
                return try _consumeWhitespaceGeneralDecoding(first: b)
            }
            if (end &- offset) >= 8 {
                let w = reader.bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: UInt64.self) ^ eightSpaces
                if w != 0 {
                    let idx = offset &+ (w.trailingZeroBitCount &>> 3)
                    let b = reader.bytes._loadByteUnchecked(idx)
                    reader.readOffset = idx
                    if _fastPath(b > ._space) {
                        return b
                    }
                    return try _consumeWhitespaceGeneralDecoding(first: b)
                }
                offset &+= 8
            }
            #endif
            while offset < end {
                let b = reader.bytes._loadByteUnchecked(offset)
                if b == ._space {
                    offset &+= 1
                    continue
                }
                reader.readOffset = offset
                if _fastPath(b > ._space) {
                    return b
                }
                return try _consumeWhitespaceGeneralDecoding(first: b)
            }
            reader.readOffset = offset
            try _throwEOF()
        }

        /// Cold path after decoding an array element when the immediately following bytes are not a
        /// compact `,` + value-start or `]`. Consumes whitespace, handles `,`, trailing `, ]`, `]`,
        /// and throws on syntax errors or EOF. Returns `nil` when `]` was consumed, or the peeked
        /// first byte of the next element.
        @usableFromInline
        @inline(never)
        @_lifetime(self: copy self)
        mutating func _advanceArrayAfterElementDecoding() throws(CodingError.Decoding) -> UInt8? {
            let cur = reader.readOffset
            let end = reader.endOffset
            if _fastPath(cur < end) {
                let b0 = reader.bytes._loadByteUnchecked(cur)
                if _fastPath(b0 == ._comma) {
                    let nextPos = cur &+ 1
                    guard _fastPath(nextPos < end) else {
                        reader.readOffset = nextPos
                        try _throwEOF()
                    }
                    let afterComma = reader.bytes._loadByteUnchecked(nextPos)
                    let nextByte: UInt8
                    if _fastPath(afterComma == ._newline || afterComma == ._space) {
                        nextByte = try _skipSpacesAfterByteDecoding(from: nextPos &+ 1)
                    } else if _fastPath(afterComma > ._space) {
                        reader.readOffset = nextPos
                        nextByte = afterComma
                    } else {
                        reader.readOffset = nextPos
                        nextByte = try _consumeWhitespaceGeneralDecoding(first: afterComma)
                    }
                    if nextByte == ._closebracket {
                        reader.moveReaderIndex(forwardBy: 1)
                        return nil
                    }
                    return nextByte
                }
                if _fastPath(b0 == ._newline || b0 == ._space) {
                    let sep = try _skipSpacesAfterByteDecoding(from: cur &+ 1)
                    if _fastPath(sep == ._closebracket) {
                        reader.moveReaderIndex(forwardBy: 1)
                        return nil
                    }
                    if sep == ._comma {
                        reader.moveReaderIndex(forwardBy: 1)
                        let nextByte = try consumeWhitespaceAndPeekDecoding()
                        if nextByte == ._closebracket {
                            reader.moveReaderIndex(forwardBy: 1)
                            return nil
                        }
                        return nextByte
                    }
                    try _throwUnexpectedCharacter(context: "in array", ascii: sep)
                }
            }
            let sep = try consumeWhitespaceAndPeekDecoding()
            if sep == ._comma {
                reader.moveReaderIndex(forwardBy: 1)
                let nextByte = try consumeWhitespaceAndPeekDecoding()
                if nextByte == ._closebracket {
                    reader.moveReaderIndex(forwardBy: 1)
                    return nil
                }
                return nextByte
            } else if sep == ._closebracket {
                reader.moveReaderIndex(forwardBy: 1)
                return nil
            } else {
                try _throwUnexpectedCharacter(context: "in array", ascii: sep)
            }
        }

        /// Cold path for consuming `:` after an object key when whitespace precedes `:` or `:` is missing.
        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _consumeColonSlowDecoding() throws(CodingError.Decoding) {
            let colon = try consumeWhitespaceAndPeekDecoding()
            if _slowPath(colon != ._colon) {
                try _throwUnexpectedCharacter(context: "in between object key and value", ascii: colon)
            }
            let next = reader.readOffset &+ 1
            if next < reader.endOffset && reader.bytes._loadByteUnchecked(next) == ._space {
                reader.readOffset = next &+ 1
            } else {
                reader.readOffset = next
            }
        }

        /// Cold path after decoding an expected-order object field when the following bytes are not compact `,"` or `}`.
        @usableFromInline
        @inline(never)
        @_lifetime(self: copy self)
        mutating func _consumeObjectSeparatorAfterExpectedFieldDecoding() throws(CodingError.Decoding) {
            // `assumesTopLevelDictionary` wraps brace-less top-level inputs at `NewJSONDecoder` entry, so EOF here is always an error.
            let cur = reader.readOffset
            let end = reader.endOffset
            if _fastPath(cur < end) {
                let b0 = reader.bytes._loadByteUnchecked(cur)
                if _fastPath(b0 == ._comma) {
                    let nextPos = cur &+ 1
                    guard _fastPath(nextPos < end) else {
                        reader.readOffset = nextPos
                        try _throwEOF()
                    }
                    let afterComma = reader.bytes._loadByteUnchecked(nextPos)
                    if _fastPath(afterComma == ._newline || afterComma == ._space) {
                        _ = try _skipSpacesAfterByteDecoding(from: nextPos &+ 1)
                        return
                    }
                    reader.readOffset = nextPos
                    if _fastPath(afterComma > ._space) {
                        return
                    }
                    _ = try _consumeWhitespaceGeneralDecoding(first: afterComma)
                    return
                }
                if _fastPath(b0 == ._newline || b0 == ._space) {
                    let next = try _skipSpacesAfterByteDecoding(from: cur &+ 1)
                    if _fastPath(next == ._closebrace) {
                        return
                    }
                    if next == ._comma {
                        reader.moveReaderIndex(forwardBy: 1)
                        _ = try consumeWhitespaceAndPeekDecoding()
                        return
                    }
                    try _throwUnexpectedCharacter(context: "in object", ascii: next)
                }
            }
            let next = try consumeWhitespaceAndPeekDecoding()
            switch next {
            case ._comma:
                reader.moveReaderIndex(forwardBy: 1) // consume comma (which *could* be a trailing comma)
                _ = try consumeWhitespaceAndPeekDecoding()
            case ._closebrace:
                break // Wait for something else to consume brace
            default:
                try _throwUnexpectedCharacter(context: "in object", ascii: next)
            }
        }

        /// Cold path after decoding an object value in `DictionaryDecoder.decodeEachField` when
        /// the next bytes are not compact `,"` or `}`. Directly handles `,\n   "` and `\n   }` via
        /// the inline SWAR space-run skipper without a nested call to `_consumeWhitespaceSlowDecoding`.
        @usableFromInline
        @inline(never)
        @_lifetime(self: copy self)
        mutating func _advanceObjectAfterValueDecoding() throws(CodingError.Decoding) -> UInt8 {
            let cur = reader.readOffset
            let end = reader.endOffset
            if _fastPath(cur < end) {
                let b0 = reader.bytes._loadByteUnchecked(cur)
                if _fastPath(b0 == ._comma) {
                    let nextPos = cur &+ 1
                    if _fastPath(nextPos < end) {
                        let afterComma = reader.bytes._loadByteUnchecked(nextPos)
                        if _fastPath(afterComma == ._newline || afterComma == ._space) {
                            return try _skipSpacesAfterByteDecoding(from: nextPos &+ 1)
                        }
                        reader.readOffset = nextPos
                        if _fastPath(afterComma > ._space) {
                            return afterComma
                        }
                        return try _consumeWhitespaceGeneralDecoding(first: afterComma)
                    }
                    reader.readOffset = nextPos
                    try _throwEOF()
                }
                if _fastPath(b0 == ._newline || b0 == ._space) {
                    let next = try _skipSpacesAfterByteDecoding(from: cur &+ 1)
                    if _fastPath(next == ._closebrace) {
                        return ._closebrace
                    }
                    if next == ._comma {
                        reader.moveReaderIndex(forwardBy: 1)
                        return try consumeWhitespaceAndPeekDecoding()
                    }
                    try _throwUnexpectedCharacter(context: "in object", ascii: next)
                }
            }
            let next = try consumeWhitespaceAndPeekDecoding()
            switch next {
            case ._comma:
                reader.moveReaderIndex(forwardBy: 1)
                return try consumeWhitespaceAndPeekDecoding()
            case ._closebrace:
                return ._closebrace
            default:
                try _throwUnexpectedCharacter(context: "in object", ascii: next)
            }
        }

        /// Cold path after decoding a value in `_decodeDictionary` when the next bytes are not
        /// compact `,"` or `}`. Consumes `,` + whitespace + opening `"` (returning `true`), or
        /// consumes `}` (returning `false`), or throws.
        @usableFromInline
        @inline(never)
        @_lifetime(self: copy self)
        mutating func _advanceDictKeyAfterValueDecoding() throws(CodingError.Decoding) -> Bool {
            let next = try _advanceObjectAfterValueDecoding()
            if _fastPath(next == ._quote) {
                reader.moveReaderIndex(forwardBy: 1)
                return true
            }
            if next == ._closebrace {
                reader.moveReaderIndex(forwardBy: 1)
                return false
            }
            try _throwUnexpectedCharacter(context: "at beginning of object key", ascii: next)
        }

        @inlinable
        @inline(__always)
        @discardableResult
        @_lifetime(self: copy self)
        mutating func consumeWhitespaceAndPeekDecoding() throws(CodingError.Decoding) -> UInt8 {
            let end = reader.endOffset
            let cur = reader.readOffset
            if _fastPath(cur < end) {
                let first = reader.bytes._loadByteUnchecked(cur)
                if _fastPath(first > ._space) {
                    return first
                }
                if first == ._space {
                    let nextIdx = cur &+ 1
                    if _fastPath(nextIdx < end) {
                        let second = reader.bytes._loadByteUnchecked(nextIdx)
                        if _fastPath(second > ._space) {
                            reader.readOffset = nextIdx
                            return second
                        }
                    }
                }
                return try _consumeWhitespaceSlowDecoding(first: first)
            }
            try _throwEOF()
        }

        @usableFromInline
        @inline(never)
        @_lifetime(self: copy self)
        mutating func _consumeWhitespaceSlowDecoding(first: UInt8) throws(CodingError.Decoding) -> UInt8 {
            if _fastPath(first == ._newline || first == ._space) {
                return try _skipSpacesAfterByteDecoding(from: reader.readOffset &+ 1)
            }
            return try _consumeWhitespaceGeneralDecoding(first: first)
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _consumeWhitespaceGeneralDecoding(first: UInt8) throws(CodingError.Decoding) -> UInt8 {
            do throws(JSONError) {
                return try reader._consumeWhitespaceSlow(first: first, allowingEOF: false)!
            } catch {
                throw error.at(self.codingPath)
            }
        }

        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        mutating func consumeWhitespaceAndPeekAllowingEOFDecoding() throws(CodingError.Decoding) -> UInt8? {
            let end = reader.endOffset
            let cur = reader.readOffset
            if _fastPath(cur < end) {
                let first = reader.bytes._loadByteUnchecked(cur)
                if _fastPath(first > ._space) {
                    return first
                }
                return try _consumeWhitespaceSlowAllowingEOFDecoding(first: first)
            }
            return nil
        }

        @usableFromInline
        @inline(never)
        @_lifetime(self: copy self)
        mutating func _consumeWhitespaceSlowAllowingEOFDecoding(first: UInt8) throws(CodingError.Decoding) -> UInt8? {
            do throws(JSONError) {
                return try reader._consumeWhitespaceSlow(first: first, allowingEOF: true)
            } catch {
                throw error.at(.init([]))
            }
        }

        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        mutating func readBoolDecoding(firstByte: UInt8) throws(CodingError.Decoding) -> Bool {
            #if _endian(little)
            let cur = reader.readOffset
            let end = reader.endOffset
            if firstByte == UInt8(ascii: "t") {
                if _fastPath((end &- cur) >= 4),
                   reader.bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: cur, as: UInt32.self) == 0x6575_7274 {
                    reader.readOffset = cur &+ 4
                    return true
                }
            } else {
                if _fastPath((end &- cur) >= 5),
                   reader.bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: cur &+ 1, as: UInt32.self) == 0x6573_6C61 {
                    reader.readOffset = cur &+ 5
                    return false
                }
            }
            #endif
            return try _readBoolDecodingSlow()
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _readBoolDecodingSlow() throws(CodingError.Decoding) -> Bool {
            do throws(JSONError) {
                return try reader.readBool()
            } catch {
                throw error.at(self.codingPath)
            }
        }

        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        mutating func readNullDecoding() throws(CodingError.Decoding) {
            #if _endian(little)
            let cur = reader.readOffset
            if _fastPath((reader.endOffset &- cur) >= 4),
               reader.bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: cur, as: UInt32.self) == 0x6C6C_756E {
                reader.readOffset = cur &+ 4
                return
            }
            #endif
            try _readNullDecodingSlow()
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _readNullDecodingSlow() throws(CodingError.Decoding) {
            do throws(JSONError) {
                try reader.readNull()
            } catch {
                throw error.at(self.codingPath)
            }
        }

        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        mutating func matchNullDecoding() throws(CodingError.Decoding) -> Bool {
            #if _endian(little)
            let cur = reader.readOffset
            guard _fastPath((reader.endOffset &- cur) >= 4) else {
                try _throwEOF()
            }
            if _fastPath(reader.bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: cur, as: UInt32.self) == 0x6C6C_756E) {
                reader.readOffset = cur &+ 4
                return true
            }
            return false
            #else
            return try matchExpectedStringDecoding("null")
            #endif
        }

        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        mutating func matchExpectedStringDecoding(_ str: StaticString) throws(CodingError.Decoding) -> Bool {
            let len = str.utf8CodeUnitCount
            guard _fastPath(reader.checkRemainingBytes(len)) else {
                try _throwEOF()
            }
            guard len > 0 else {
                return true
            }
            let matched = reader.bytes.extracting(unchecked: reader.readOffset..<(reader.readOffset &+ len)).withUnsafeBytes { buff in
                guard let base = buff.baseAddress else { return false }
                return DecodingFieldUTF8SpanRawByteEquivalanceComparator._rawBytesEqual(
                    str.utf8Start,
                    base.assumingMemoryBound(to: UInt8.self),
                    count: len
                )
            }
            guard matched else {
                return false
            }
            reader.moveReaderIndex(forwardBy: len)
            return true
        }

        @usableFromInline
        @inline(never)
        @_lifetime(self: copy self)
        mutating func _fastSkipValueDecoding(maxDepth: Int) throws(CodingError.Decoding) {
            do throws(JSONError) {
                try reader.fastSkipValue(maxDepth: maxDepth)
            } catch {
                throw error.at(self.codingPath)
            }
        }

        @usableFromInline
        @inline(never)
        @_lifetime(self: copy self)
        mutating func _skipUTF8StringTillQuoteOrBackslashDecoding() throws(CodingError.Decoding) -> UInt8 {
            do throws(JSONError) {
                return try reader.skipUTF8StringTillQuoteOrBackslash()
            } catch {
                throw error.at(self.codingPath)
            }
        }

        @usableFromInline
        @inline(never)
        @_lifetime(self: copy self)
        mutating func _validateAndSkipValueDecoding(maxDepth: Int, allowTrailingCommas: Bool) throws(CodingError.Decoding) {
            do throws(JSONError) {
                _ = try reader._validateAndSkip(midObject: false, maxDepth: maxDepth, allowTrailingCommas: allowTrailingCommas)
            } catch {
                throw error.at(self.codingPath)
            }
        }

        @usableFromInline
        @inline(never)
        @_lifetime(self: copy self)
        mutating func _validateAndSkipRestOfObjectLeavingCloseBraceDecoding(maxDepth: Int, allowTrailingCommas: Bool) throws(CodingError.Decoding) {
            do throws(JSONError) {
                _ = try reader._validateAndSkip(midObject: true, maxDepth: maxDepth, allowTrailingCommas: allowTrailingCommas)
            } catch {
                throw error.at(self.codingPath)
            }
        }

        @inlinable
        @inline(__always)
        @_lifetime(copy self)
        mutating func parsedStringContentAndTrailingQuoteDecoding() throws(CodingError.Decoding) -> DocumentReader.ParsedString {
            let startIndex = reader.readOffset
            #if !SERIALIZATION_SCALAR_EMBEDDED && !(hasFeature(Embedded) && !(arch(arm64) || arch(x86_64)))
            let end = reader.endOffset
            if _fastPath((end &- startIndex) >= 16) {
                let vFirst = reader.bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: startIndex, as: SIMD16<Int8>.self)
                // Signed Int8 < 0x20 catches BOTH control chars (0x00...0x1F) AND non-ASCII bytes (0x80...0xFF -> -128...-1).
                let mFirst = (vFirst .< SIMD16<Int8>(repeating: 0x20))
                    .| (vFirst .== SIMD16<Int8>(repeating: 0x22))
                    .| (vFirst .== SIMD16<Int8>(repeating: 0x5C))
                let maskFirst = DocumentReader.simd16MaskToNibbleBitmask(mFirst)
                if _fastPath(maskFirst != 0) {
                    let lane = maskFirst.trailingZeroBitCount &>> 2
                    let stopOffset = startIndex &+ lane
                    let stopByte = reader.bytes._loadByteUnchecked(stopOffset)
                    if _fastPath(stopByte == ._quote) {
                        reader.readOffset = stopOffset &+ 1
                        let subspan = reader.bytes.extracting(unchecked: startIndex..<stopOffset)
                        return .span(UTF8Span(unchecked: .init(_bytes: subspan), isKnownASCII: true))
                    }
                    return try _parsedStringContentAfterFirst16StopDecoding(startIndex: startIndex, stopOffset: stopOffset, stopByte: stopByte)
                }
                return try _parsedStringContentContinueDecoding(startIndex: startIndex)
            }
            #endif
            return try _parsedStringContentTailDecoding(startIndex: startIndex)
        }

        @usableFromInline
        @inline(never)
        @_lifetime(copy self)
        mutating func _parsedStringContentContinueDecoding(startIndex: Int) throws(CodingError.Decoding) -> DocumentReader.ParsedString {
            do throws(_JSONDecodingError) {
                let (byte, isASCII) = try reader._skipUTF8StringTrackingASCIIContinue(startAfterFirst16: startIndex &+ 16) ^^ .jsonError
                if _fastPath(byte == ._quote) {
                    let contentEnd = reader.readOffset
                    reader.moveReaderIndex(forwardBy: 1)
                    let subspan = reader.bytes.extracting(unchecked: startIndex..<contentEnd)
                    return .span(UTF8Span(unchecked: .init(_bytes: subspan), isKnownASCII: isASCII))
                }
                return try reader._slowpath_parsedStringAfterFirstStop(startIndex: startIndex, stopByte: byte, firstChunkIsASCII: isASCII)
            } catch {
                switch error {
                case .json(let err): throw err.at(self.codingPath)
                case .decoding(let err): throw err
                }
            }
        }

        @usableFromInline
        @inline(never)
        #if hasFeature(Embedded)
        @_optimize(size)
        #endif
        @_lifetime(copy self)
        mutating func _parsedStringContentAfterFirst16StopDecoding(startIndex: Int, stopOffset: Int, stopByte: UInt8) throws(CodingError.Decoding) -> DocumentReader.ParsedString {
            do throws(_JSONDecodingError) {
                if stopByte >= 0x80 {
                    let (finalStop, _) = try reader._skipAndValidateNonASCIIString(from: stopOffset) ^^ .jsonError
                    if _fastPath(finalStop == ._quote) {
                        let contentEnd = reader.readOffset
                        reader.moveReaderIndex(forwardBy: 1)
                        let subspan = reader.bytes.extracting(unchecked: startIndex..<contentEnd)
                        return .span(UTF8Span(unchecked: .init(_bytes: subspan), isKnownASCII: false))
                    }
                    return try reader._slowpath_parsedStringAfterFirstStop(startIndex: startIndex, stopByte: finalStop, firstChunkIsASCII: false)
                }
                reader.readOffset = stopOffset
                return try reader._slowpath_parsedStringAfterFirstStop(startIndex: startIndex, stopByte: stopByte, firstChunkIsASCII: true)
            } catch {
                switch error {
                case .json(let err): throw err.at(self.codingPath)
                case .decoding(let err): throw err
                }
            }
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(copy self)
        mutating func _parsedStringContentTailDecoding(startIndex: Int) throws(CodingError.Decoding) -> DocumentReader.ParsedString {
            do throws(_JSONDecodingError) {
                return try reader.parsedStringContentAndTrailingQuote()
            } catch {
                switch error {
                case .json(let err): throw err.at(self.codingPath)
                case .decoding(let err): throw err
                }
            }
        }

        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        mutating func decodeStringValueDecoding() throws(CodingError.Decoding) -> String {
            let startIndex = reader.readOffset
            #if !SERIALIZATION_SCALAR_EMBEDDED && !(hasFeature(Embedded) && !(arch(arm64) || arch(x86_64)))
            let end = reader.endOffset
            if _fastPath((end &- startIndex) >= 16) {
                let vFirst = reader.bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: startIndex, as: SIMD16<Int8>.self)
                // Signed Int8 < 0x20 catches BOTH control chars (0x00...0x1F) AND non-ASCII bytes (0x80...0xFF -> -128...-1).
                let mFirst = (vFirst .< SIMD16<Int8>(repeating: 0x20))
                    .| (vFirst .== SIMD16<Int8>(repeating: 0x22))
                    .| (vFirst .== SIMD16<Int8>(repeating: 0x5C))
                let maskFirst = DocumentReader.simd16MaskToNibbleBitmask(mFirst)
                if _fastPath(maskFirst != 0) {
                    let lane = maskFirst.trailingZeroBitCount &>> 2
                    let stopOffset = startIndex &+ lane
                    let stopByte = reader.bytes._loadByteUnchecked(stopOffset)
                    if _fastPath(stopByte == ._quote) {
                        reader.readOffset = stopOffset &+ 1
                        let subspan = reader.bytes.extracting(unchecked: startIndex..<stopOffset)
                        return String(copying: UTF8Span(unchecked: .init(_bytes: subspan), isKnownASCII: true))
                    }
                    return try _decodeStringValueAfterFirst16StopDecoding(startIndex: startIndex, stopOffset: stopOffset, stopByte: stopByte)
                }
                return try _decodeStringValueContinueDecoding(startIndex: startIndex)
            }
            #endif
            return try _decodeStringValueTailDecoding(startIndex: startIndex)
        }

        @usableFromInline
        @inline(never)
        @_lifetime(self: copy self)
        mutating func _decodeStringValueContinueDecoding(startIndex: Int) throws(CodingError.Decoding) -> String {
            do throws(JSONError) {
                let (stopByte, isASCII) = try reader._skipUTF8StringTrackingASCIIContinue(startAfterFirst16: startIndex &+ 16)
                if _fastPath(stopByte == ._quote) {
                    let contentEnd = reader.readOffset
                    reader.moveReaderIndex(forwardBy: 1)
                    let subspan = reader.bytes.extracting(unchecked: startIndex..<contentEnd)
                    return String(copying: UTF8Span(unchecked: .init(_bytes: subspan), isKnownASCII: isASCII))
                }
                return try reader._decodeEscapedString(
                    startIndex: startIndex,
                    stopByte: stopByte,
                    firstChunkIsASCII: isASCII
                )
            } catch {
                throw error.at(self.codingPath)
            }
        }

        @usableFromInline
        @inline(never)
        #if hasFeature(Embedded)
        @_optimize(size)
        #endif
        @_lifetime(self: copy self)
        mutating func _decodeStringValueAfterFirst16StopDecoding(startIndex: Int, stopOffset: Int, stopByte: UInt8) throws(CodingError.Decoding) -> String {
            do throws(JSONError) {
                if stopByte >= 0x80 {
                    let (finalStop, _) = try reader._skipAndValidateNonASCIIString(from: stopOffset)
                    if _fastPath(finalStop == ._quote) {
                        let contentEnd = reader.readOffset
                        reader.moveReaderIndex(forwardBy: 1)
                        let subspan = reader.bytes.extracting(unchecked: startIndex..<contentEnd)
                        return String(copying: UTF8Span(unchecked: .init(_bytes: subspan), isKnownASCII: false))
                    }
                    return try reader._decodeEscapedString(
                        startIndex: startIndex,
                        stopByte: finalStop,
                        firstChunkIsASCII: false
                    )
                }
                reader.readOffset = stopOffset
                return try reader._decodeEscapedString(
                    startIndex: startIndex,
                    stopByte: stopByte,
                    firstChunkIsASCII: true
                )
            } catch {
                throw error.at(self.codingPath)
            }
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _decodeStringValueTailDecoding(startIndex: Int) throws(CodingError.Decoding) -> String {
            do throws(JSONError) {
                let (stopByte, isASCII) = try reader._skipUTF8StringTrackingASCIITail(from: startIndex)
                if _fastPath(stopByte == ._quote) {
                    let contentEnd = reader.readOffset
                    reader.moveReaderIndex(forwardBy: 1)
                    let subspan = reader.bytes.extracting(unchecked: startIndex..<contentEnd)
                    return String(copying: UTF8Span(unchecked: .init(_bytes: subspan), isKnownASCII: isASCII))
                }
                return try reader._decodeEscapedString(
                    startIndex: startIndex,
                    stopByte: stopByte,
                    firstChunkIsASCII: isASCII
                )
            } catch {
                throw error.at(self.codingPath)
            }
        }

        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        mutating func copyRelevantState(from state: ParserState) {
            self.reader.readOffset = state.reader.readOffset
            self.depth = state.depth
        }
        
        /// Core concrete scanner for 1..18 positive ASCII digits starting at `digitStart`
        /// (precondition: `firstDigit = bytes[digitStart] &- 48` is in `1...9`).
        /// Returns `(acc, endOffset)` on clean termination, `(0, -1)` on `.`/`e`/`E` (float retry),
        /// or `(acc18, -2)` when a 19th digit follows.
        @inline(__always)
        internal func _scanPositiveMagnitude18(digitStart: Int, firstDigit: UInt8) -> (acc: UInt64, endOffset: Int) {
            let bytes = reader.bytes
            let end = reader.endOffset
            var offset = digitStart &+ 1

            if _slowPath(offset >= end) {
                return (UInt64(firstDigit), offset)
            }
            let b1 = bytes._loadByteUnchecked(offset)
            let d1 = b1 &- 48
            if d1 >= 10 {
                if _fastPath(b1 != ._dot && b1 != ._e && b1 != ._E) {
                    return (UInt64(firstDigit), offset)
                }
                return (0, -1)
            }

            var acc: UInt64
            #if _endian(little)
            let avail = end &- digitStart
            if avail >= 8 {
                let chunk1 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: digitStart, as: UInt64.self)
                if DocumentReader.isEightDigits(chunk1) {
                    acc = DocumentReader.parseEightDigits(chunk1)
                    offset = digitStart &+ 8
                    let rem = end &- offset
                    if rem >= 8 {
                        let chunk2 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: UInt64.self)
                        if DocumentReader.isEightDigits(chunk2) {
                            acc = acc &* 100_000_000 &+ DocumentReader.parseEightDigits(chunk2)
                            offset &+= 8
                        } else if DocumentReader.isFourDigits(UInt32(truncatingIfNeeded: chunk2)) {
                            acc = acc &* 10_000 &+ DocumentReader.parseFourDigits(UInt32(truncatingIfNeeded: chunk2))
                            offset &+= 4
                        }
                    } else if rem >= 4 {
                        let chunk4 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: UInt32.self)
                        if DocumentReader.isFourDigits(chunk4) {
                            acc = acc &* 10_000 &+ DocumentReader.parseFourDigits(chunk4)
                            offset &+= 4
                        }
                    }
                } else if DocumentReader.isFourDigits(UInt32(truncatingIfNeeded: chunk1)) {
                    acc = DocumentReader.parseFourDigits(UInt32(truncatingIfNeeded: chunk1))
                    offset = digitStart &+ 4
                } else {
                    acc = UInt64(firstDigit &* 10 &+ d1)
                    offset = digitStart &+ 2
                }
            } else if avail >= 4 {
                let chunk4 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: digitStart, as: UInt32.self)
                if DocumentReader.isFourDigits(chunk4) {
                    acc = DocumentReader.parseFourDigits(chunk4)
                    offset = digitStart &+ 4
                } else {
                    acc = UInt64(firstDigit &* 10 &+ d1)
                    offset = digitStart &+ 2
                }
            } else {
                acc = UInt64(firstDigit &* 10 &+ d1)
                offset = digitStart &+ 2
            }
            #else
            acc = UInt64(firstDigit &* 10 &+ d1)
            offset = digitStart &+ 2
            #endif

            let limit = min(end, digitStart &+ 18)
            while offset < limit {
                let byte = bytes._loadByteUnchecked(offset)
                let d = byte &- 48
                if d < 10 {
                    acc = acc &* 10 &+ UInt64(d)
                    offset &+= 1
                } else {
                    if _slowPath(byte == ._dot || byte == ._e || byte == ._E) {
                        return (0, -1)
                    }
                    return (acc, offset)
                }
            }

            if _slowPath(offset < end) {
                let next = bytes._loadByteUnchecked(offset)
                if (next &- 48) < 10 {
                    return (acc, -2)
                }
                if next == ._dot || next == ._e || next == ._E {
                    return (0, -1)
                }
            }
            return (acc, offset)
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _decodeIntegerFromFloat<T: FixedWidthInteger>(_ t: T.Type) throws(CodingError.Decoding) -> T {
            do throws(JSONError) {
                let numStart = reader.readOffset
                let double = try reader.parseDouble()
                let numEnd = reader.readOffset
                guard let integer = T(exactly: double) else {
                    throw reader._errorNumberNotRepresentable(from: numStart, to: numEnd)
                }
                // Double only has 53 bits of significand, so values with magnitude >= 2^53
                // may have been rounded. Reject them to avoid silently returning wrong integers.
                if double.magnitude >= Double(sign: .plus, exponent: Double.significandBitCount + 1, significand: 1) {
                    throw reader._errorNumberNotRepresentable(from: numStart, to: numEnd)
                }
                return integer
            } catch {
                throw error.at(self.codingPath)
            }
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _decodeInt64Tail19Plus(numStart: Int, digitStart: Int, acc18: UInt64, isNegative: Bool) throws(CodingError.Decoding) -> Int64 {
            let bytes = reader.bytes
            let end = reader.endOffset
            var offset = digitStart &+ 18
            var acc = acc18
            var overflowed = false

            while offset < end {
                let byte = bytes._loadByteUnchecked(offset)
                let d = byte &- 48
                if d < 10 {
                    let (mul, ov1) = acc.multipliedReportingOverflow(by: 10)
                    let (sum, ov2) = mul.addingReportingOverflow(UInt64(d))
                    if ov1 || ov2 {
                        overflowed = true
                        break
                    }
                    acc = sum
                    offset &+= 1
                } else {
                    if byte == ._dot || byte == ._e || byte == ._E {
                        reader.readOffset = numStart
                        return try _decodeIntegerFromFloat(Int64.self)
                    }
                    break
                }
            }

            if !overflowed {
                if !isNegative {
                    if acc <= UInt64(Int64.max) {
                        reader.readOffset = offset
                        return Int64(bitPattern: acc)
                    }
                } else if acc <= (UInt64(Int64.max) &+ 1) {
                    reader.readOffset = offset
                    return Int64(bitPattern: 0 &- acc)
                }
            }

            reader.readOffset = offset
            if reader._scanRestOfNumberFindingExponent() {
                reader.readOffset = numStart
                return try _decodeIntegerFromFloat(Int64.self)
            }
            try _throwNumberNotRepresentable(from: digitStart, to: reader.readOffset)
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _decodeUInt64Tail19Plus(numStart: Int, acc18: UInt64) throws(CodingError.Decoding) -> UInt64 {
            let bytes = reader.bytes
            let end = reader.endOffset
            var offset = numStart &+ 18
            var acc = acc18
            var overflowed = false

            while offset < end {
                let byte = bytes._loadByteUnchecked(offset)
                let d = byte &- 48
                if d < 10 {
                    let (mul, ov1) = acc.multipliedReportingOverflow(by: 10)
                    let (sum, ov2) = mul.addingReportingOverflow(UInt64(d))
                    if ov1 || ov2 {
                        overflowed = true
                        break
                    }
                    acc = sum
                    offset &+= 1
                } else {
                    if byte == ._dot || byte == ._e || byte == ._E {
                        reader.readOffset = numStart
                        return try _decodeIntegerFromFloat(UInt64.self)
                    }
                    break
                }
            }

            if !overflowed {
                reader.readOffset = offset
                return acc
            }

            reader.readOffset = offset
            if reader._scanRestOfNumberFindingExponent() {
                reader.readOffset = numStart
                return try _decodeIntegerFromFloat(UInt64.self)
            }
            try _throwNumberNotRepresentable(from: numStart, to: reader.readOffset)
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _decodeInt64AfterZero(digitStart: Int, nextByte: UInt8) throws(CodingError.Decoding) -> Int64 {
            if (nextByte &- 48) < 10 {
                try _throwLeadingZero(at: digitStart)
            }
            return try _decodeIntegerFromFloat(Int64.self)
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _decodeInt64NonDigit(numStart: Int, digitStart: Int, byte: UInt8) throws(CodingError.Decoding) -> Int64 {
            if byte == ._dot || byte == ._e || byte == ._E {
                reader.readOffset = numStart
                return try _decodeIntegerFromFloat(Int64.self)
            }
            reader.readOffset = digitStart
            try _throwDecodingError(expectedTypeDescription: "integer number")
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _decodeUInt64AfterZero(digitStart: Int, nextByte: UInt8) throws(CodingError.Decoding) -> UInt64 {
            if (nextByte &- 48) < 10 {
                try _throwLeadingZero(at: digitStart)
            }
            return try _decodeIntegerFromFloat(UInt64.self)
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _decodeUInt64NonDigit(numStart: Int, firstByte: UInt8) throws(CodingError.Decoding) -> UInt64 {
            if firstByte == ._minus {
                let digitStart = numStart &+ 1
                guard digitStart < reader.endOffset else {
                    try _throwEOF()
                }
                let b = reader.bytes._loadByteUnchecked(digitStart)
                if b == 48 {
                    let next = digitStart &+ 1
                    if next < reader.endOffset {
                        let b1 = reader.bytes._loadByteUnchecked(next)
                        if (b1 &- 48) < 10 {
                            try _throwLeadingZero(at: digitStart)
                        }
                        if b1 == ._dot || b1 == ._e || b1 == ._E {
                            reader.readOffset = numStart
                            return try _decodeIntegerFromFloat(UInt64.self)
                        }
                    }
                    reader.readOffset = next
                    return 0
                }
                if b > 48 && b < 58 {
                    var offset = digitStart &+ 1
                    let end = reader.endOffset
                    while offset < end {
                        let c = reader.bytes._loadByteUnchecked(offset)
                        if (c &- 48) < 10 {
                            offset &+= 1
                        } else if c == ._dot || c == ._e || c == ._E {
                            reader.readOffset = numStart
                            return try _decodeIntegerFromFloat(UInt64.self)
                        } else {
                            break
                        }
                    }
                    reader.readOffset = offset
                    try _throwNumberNotRepresentable(from: digitStart, to: offset)
                }
                if b == ._dot || b == ._e || b == ._E {
                    reader.readOffset = numStart
                    return try _decodeIntegerFromFloat(UInt64.self)
                }
                reader.readOffset = digitStart
                try _throwDecodingError(expectedTypeDescription: "integer number")
            }
            if firstByte == ._dot || firstByte == ._e || firstByte == ._E {
                reader.readOffset = numStart
                return try _decodeIntegerFromFloat(UInt64.self)
            }
            try _throwDecodingError(expectedTypeDescription: "integer number")
        }

        /// Concrete unified parser for all signed `<=64`-bit integer types (`Int`, `Int64`, `Int32`, `Int16`, `Int8`).
        @usableFromInline
        @_lifetime(self: copy self)
        mutating func _decodeInt64(firstByte: UInt8) throws(CodingError.Decoding) -> Int64 {
            let numStart = reader.readOffset
            var digitStart = numStart
            var b = firstByte
            let isNegative = (b == ._minus)
            if isNegative {
                digitStart = numStart &+ 1
                guard _fastPath(digitStart < reader.endOffset) else {
                    try _throwEOF()
                }
                b = reader.bytes._loadByteUnchecked(digitStart)
            }
            let d0 = b &- 48
            if _fastPath(d0 > 0 && d0 < 10) {
                let (acc, endOff) = _scanPositiveMagnitude18(digitStart: digitStart, firstDigit: d0)
                if _fastPath(endOff >= 0) {
                    reader.readOffset = endOff
                    return isNegative ? Int64(bitPattern: 0 &- acc) : Int64(bitPattern: acc)
                }
                if endOff == -2 {
                    return try _decodeInt64Tail19Plus(numStart: numStart, digitStart: digitStart, acc18: acc, isNegative: isNegative)
                }
                return try _decodeIntegerFromFloat(Int64.self)
            }
            if d0 == 0 {
                let next = digitStart &+ 1
                if _fastPath(next < reader.endOffset) {
                    let b1 = reader.bytes._loadByteUnchecked(next)
                    if _fastPath((b1 &- 48) >= 10 && b1 != ._dot && b1 != ._e && b1 != ._E) {
                        reader.readOffset = next
                        return 0
                    }
                    return try _decodeInt64AfterZero(digitStart: digitStart, nextByte: b1)
                }
                reader.readOffset = next
                return 0
            }
            return try _decodeInt64NonDigit(numStart: numStart, digitStart: digitStart, byte: b)
        }

        /// Concrete unified parser for all unsigned `<=64`-bit integer types (`UInt`, `UInt64`, `UInt32`, `UInt16`, and `UInt8` slow path).
        @usableFromInline
        @_lifetime(self: copy self)
        mutating func _decodeUInt64(firstByte: UInt8) throws(CodingError.Decoding) -> UInt64 {
            let numStart = reader.readOffset
            let d0 = firstByte &- 48
            if _fastPath(d0 > 0 && d0 < 10) {
                let (acc, endOff) = _scanPositiveMagnitude18(digitStart: numStart, firstDigit: d0)
                if _fastPath(endOff >= 0) {
                    reader.readOffset = endOff
                    return acc
                }
                if endOff == -2 {
                    return try _decodeUInt64Tail19Plus(numStart: numStart, acc18: acc)
                }
                return try _decodeIntegerFromFloat(UInt64.self)
            }
            if d0 == 0 {
                let next = numStart &+ 1
                if _fastPath(next < reader.endOffset) {
                    let b1 = reader.bytes._loadByteUnchecked(next)
                    if _fastPath((b1 &- 48) >= 10 && b1 != ._dot && b1 != ._e && b1 != ._E) {
                        reader.readOffset = next
                        return 0
                    }
                    return try _decodeUInt64AfterZero(digitStart: numStart, nextByte: b1)
                }
                reader.readOffset = next
                return 0
            }
            return try _decodeUInt64NonDigit(numStart: numStart, firstByte: firstByte)
        }

        /// Branch-unrolled 1–3 digit `UInt8` fast path (avoids SWAR and 64-bit checks on byte arrays/matrices).
        @inlinable
        @inline(__always)
        @_lifetime(self: copy self)
        mutating func decodeUInt8(firstByte: UInt8) throws(CodingError.Decoding) -> UInt8 {
            let d0 = firstByte &- 48
            if _fastPath(d0 < 10) {
                let start = reader.readOffset
                let end = reader.endOffset
                var offset = start &+ 1
                if _fastPath(offset < end) {
                    let b1 = reader.bytes._loadByteUnchecked(offset)
                    let d1 = b1 &- 48
                    if _fastPath(d1 >= 10) {
                        // Single-digit fast path handles 0...9 identically (including "0").
                        if _fastPath(b1 != ._dot && (b1 | 0x20) != ._e) {
                            reader.readOffset = offset
                            return d0
                        }
                        return try _decodeUInt8Slow(firstByte: firstByte)
                    }
                    if _slowPath(d0 == 0) {
                        return try _decodeUInt8Slow(firstByte: firstByte)
                    }
                    var acc = Int(d0) &* 10 &+ Int(d1)
                    offset &+= 1
                    if _fastPath(offset < end) {
                        let b2 = reader.bytes._loadByteUnchecked(offset)
                        let d2 = b2 &- 48
                        if d2 < 10 {
                            acc = acc &* 10 &+ Int(d2)
                            offset &+= 1
                            if _fastPath(offset < end) {
                                let b3 = reader.bytes._loadByteUnchecked(offset)
                                if _slowPath((b3 &- 48) < 10 || b3 == ._dot || (b3 | 0x20) == ._e) {
                                    return try _decodeUInt8Slow(firstByte: firstByte)
                                }
                            }
                            if _fastPath(acc <= 255) {
                                reader.readOffset = offset
                                return UInt8(truncatingIfNeeded: acc)
                            }
                            return try _decodeUInt8Slow(firstByte: firstByte)
                        } else if _slowPath(b2 == ._dot || (b2 | 0x20) == ._e) {
                            return try _decodeUInt8Slow(firstByte: firstByte)
                        }
                    }
                    reader.readOffset = offset
                    return UInt8(truncatingIfNeeded: acc)
                }
                reader.readOffset = offset
                return d0
            }
            return try _decodeUInt8Slow(firstByte: firstByte)
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _decodeUInt8Slow(firstByte: UInt8) throws(CodingError.Decoding) -> UInt8 {
            let start = reader.readOffset
            let v = try _decodeUInt64(firstByte: firstByte)
            if _fastPath(v <= 255) {
                return UInt8(truncatingIfNeeded: v)
            }
            try _throwNumberNotRepresentable(from: start, to: reader.readOffset)
        }

        #if !_pointerBitWidth(_64)
        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _decodeSignedNarrow<T: FixedWidthInteger & SignedInteger>(_ t: T.Type, firstByte: UInt8) throws(CodingError.Decoding) -> T {
            let start = reader.readOffset
            let v = try _decodeInt64(firstByte: firstByte)
            if _fastPath(v >= Int64(T.min) && v <= Int64(T.max)) {
                return T(truncatingIfNeeded: v)
            }
            try _throwNumberNotRepresentable(from: start, to: reader.readOffset)
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _decodeUnsignedNarrow<T: FixedWidthInteger & UnsignedInteger>(_ t: T.Type, firstByte: UInt8) throws(CodingError.Decoding) -> T {
            let start = reader.readOffset
            let v = try _decodeUInt64(firstByte: firstByte)
            if _fastPath(v <= UInt64(T.max)) {
                return T(truncatingIfNeeded: v)
            }
            try _throwNumberNotRepresentable(from: start, to: reader.readOffset)
        }
        #endif

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _decode128<T: FixedWidthInteger>(_ t: T.Type) throws(CodingError.Decoding) -> T {
            do throws(_JSONDecodingError) {
                switch try reader.parseInteger(as: T.self) ^^ .jsonError {
                case .pureInteger(let integer):
                    return integer
                case .retryAsFloatingPoint:
                    return try _slowpath_decodeIntegerFromFloat()
                case .notANumber:
                    throw .decoding(decodingError(expectedTypeDescription: "integer number"))
                }
            } catch {
                switch error {
                case .json(let error):
                    throw error.at(self.codingPath)
                case .decoding(let error):
                    throw error
                }
            }
        }
        
        /// Matches a non-conforming floating-point string token (caller verified opening `"`).
        /// Uses Swift `String` canonical equivalence (matching `JSONPrimitive.swift`).
        /// Non-generic `@usableFromInline @inline(never)` so Embedded client `.o` files call
        /// once into `NewCodable` instead of duplicating Unicode normalizers per client.
        /// Returns `0` for `+inf`, `1` for `-inf`, `2` for `nan`, or throws `typeMismatch`.
        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        internal mutating func _decodeNonConformingFloatKind(expectedTypeDescription: StaticString) throws(CodingError.Decoding) -> UInt8 {
            reader.moveReaderIndex(forwardBy: 1) // consume opening '"'
            let str = try decodeStringValueDecoding()
            if case .convertFromString(let positiveInfinity, let negativeInfinity, let nan) = self.options.pointer.pointee.nonConformingFloatDecodingStrategy {
                switch str {
                case positiveInfinity: return 0
                case negativeInfinity: return 1
                case nan: return 2
                default: break
                }
            }
            throw CodingError.typeMismatch(expectedTypeDescription: expectedTypeDescription.description, actualValueDescription: str, at: self.codingPath)
        }

        @usableFromInline
        @_lifetime(self: copy self)
        mutating func _decodeDouble(firstByte: UInt8) throws(CodingError.Decoding) -> Double {
            if _fastPath(firstByte == ._minus || (firstByte &- 48) < 10) {
                do throws(JSONError) {
                    return try reader.parseDouble(firstByte: firstByte)
                } catch {
                    try _throwJSONError(error)
                }
            }
            if firstByte == ._quote {
                switch try _decodeNonConformingFloatKind(expectedTypeDescription: "Double") {
                case 0: return .infinity
                case 1: return -.infinity
                default: return .nan
                }
            }
            try _throwDecodingError(expectedTypeDescription: "floating point number")
        }

        @usableFromInline
        @_lifetime(self: copy self)
        mutating func _decodeFloat(firstByte: UInt8) throws(CodingError.Decoding) -> Float {
            if _fastPath(firstByte == ._minus || (firstByte &- 48) < 10) {
                do throws(JSONError) {
                    return try reader.parseFloat(firstByte: firstByte)
                } catch {
                    try _throwJSONError(error)
                }
            }
            if firstByte == ._quote {
                switch try _decodeNonConformingFloatKind(expectedTypeDescription: "Float") {
                case 0: return .infinity
                case 1: return -.infinity
                default: return .nan
                }
            }
            try _throwDecodingError(expectedTypeDescription: "floating point number")
        }

        @usableFromInline
        @inline(never)
        @_optimize(size)
        @_lifetime(self: copy self)
        mutating func _slowpath_decodeIntegerFromFloat<T: FixedWidthInteger>() throws(_JSONDecodingError) -> T {
            let numStart = reader.readOffset
            let double = try reader.parseDouble() ^^ .jsonError
            let numEnd = reader.readOffset
            guard let integer = T(exactly: double) else {
                throw .json(reader._errorNumberNotRepresentable(from: numStart, to: numEnd))
            }
            // Double only has 53 bits of significand, so values with magnitude >= 2^53
            // may have been rounded. Reject them to avoid silently returning wrong integers.
            if double.magnitude >= Double(sign: .plus, exponent: Double.significandBitCount + 1, significand: 1) {
                throw .json(reader._errorNumberNotRepresentable(from: numStart, to: numEnd))
            }
            return integer
        }
        
        @inlinable
        #if hasFeature(Embedded)
        @_optimize(size)
        #endif
        @_lifetime(self: copy self)
        mutating func decodeUnhintedNumber<V: JSONDecodingVisitor & ~Copyable & ~Escapable>(_ visitor: borrowing V, isNegative: Bool) throws(CodingError.Decoding) -> V.DecodedValue {
            // Check if the visitor wants arbitrary precision numbers
            if visitor.prefersArbitraryPrecisionNumbers {
                let start = reader.readOffset
                let (_, containsExponent) = reader.skipNumber()
                let end = reader.readOffset
                do throws(JSONError) {
                    try reader.validateSkippedNumber(from: start, to: end, containsExponent: containsExponent)
                } catch {
                    throw error.at(self.codingPath)
                }
                
                let numberSpan = reader.bytes.extracting(unchecked: start..<end)
                let utf8Span = UTF8Span(unchecked: .init(_bytes: numberSpan), isKnownASCII: true)
                return try visitor.visitArbitraryPrecisionNumber(utf8Span)
            }
            
            return try decodeUnhintedNumberCommon(visitor, isNegative: isNegative)
        }
        
        @inlinable
        #if hasFeature(Embedded)
        @_optimize(size)
        #endif
        @_lifetime(self: copy self)
        mutating func decodeUnhintedNumberCommon<V: DecodingNumberVisitor & ~Copyable & ~Escapable>(_ visitor: borrowing V, isNegative: Bool) throws(CodingError.Decoding) -> V.DecodedValue {
            do throws(_JSONDecodingError) {
                if isNegative {
                    reader.moveReaderIndex(forwardBy: 1) // consume '-'
                    if case let .pureInteger(integer) = try reader._parseIntegerDigits(isNegative: true) as DocumentReader.IntegerParseResult<Int64> ^^ .jsonError {
                        return try visitor.visit(integer) ^^ .decodingError
                    }
                    // retry as floating point, push back `-`
                    reader.moveReaderIndex(forwardBy: -1)
                } else {
                    if case let .pureInteger(integer) = try reader._parseIntegerDigits(isNegative: false) as DocumentReader.IntegerParseResult<UInt64> ^^ .jsonError {
                        return try visitor.visit(integer) ^^ .decodingError
                    }
                }
                let double = try reader.parseDouble() ^^ .jsonError
                return try visitor.visit(double) ^^ .decodingError
            } catch {
                switch error {
                case .json(let error):
                    throw error.at(self.codingPath)
                case .decoding(let error):
                    throw error
                }
            }
        }
        
        @usableFromInline
        @_lifetime(self: copy self)
        mutating func skipValue() throws(CodingError.Decoding) {
            do throws(JSONError) {
                let remainingDepth = max(0, self.maximumDepth - self.depth)
                // NewJSONDecoder has no trailing-comma option: every decoding path
                // (prepareForArrayElement, prepareForDictKey, decodeEachField, ...) accepts a
                // single trailing comma, as upstream swift-foundation does. Skipped values use
                // the identical grammar so that ignoring a field never changes whether a
                // document is accepted. Everything else (leading/double commas, numbers,
                // escapes, control characters, UTF-8) is validated strictly.
                _ = try reader.consumeWhitespaceAndPeek()
                try reader.validateAndSkipValue(maxDepth: remainingDepth, allowTrailingCommas: true)
            } catch {
                throw error.at(self.codingPath)
            }
        }

        @frozen
        public struct DocumentReader: ~Escapable {

            @usableFromInline
            let bytes: RawSpan
            
            @usableFromInline
            let utf8Validated: Bool

            @usableFromInline
            internal var readOffset: Int

            @inlinable
            var endOffset: Int {
                bytes.byteCount
            }

            @inlinable
            @inline(__always)
            func checkRemainingBytes(_ count: Int) -> Bool {
                (endOffset &- readOffset) >= count
            }

            @usableFromInline
            @inline(never)
            @_optimize(size)
            internal static func _throwEOF() throws(JSONError) -> Never {
                throw JSONError.unexpectedEndOfFile
            }

            @usableFromInline
            @inline(never)
            @_optimize(size)
            internal func _throwUnexpectedCharacter(context: StaticString, ascii: UInt8) throws(JSONError) -> Never {
                throw JSONError.unexpectedCharacter(context: context.description, ascii: ascii, location: self.sourceLocation)
            }

            @inlinable
            @inline(__always)
            func requireRemainingBytes(_ count: Int) throws(JSONError) {
                guard _fastPath(checkRemainingBytes(count)) else {
                    try Self._throwEOF()
                }
            }

            @usableFromInline
            @_optimize(size)
            var sourceLocation: JSONError.SourceLocation {
                self.sourceLocation(atOffset: 0)
            }

            @usableFromInline
            @_optimize(size)
            func sourceLocation(atOffset offset: Int) -> JSONError.SourceLocation {
                .countingLinesAndColumns(upTo: readOffset + offset, in: bytes)
            }

            @inlinable
            @inline(__always)
            var isEOF: Bool {
                readOffset == endOffset
            }

            @inlinable
            @_lifetime(copy bytes)
            init(bytes: RawSpan) {
                self.bytes = bytes
                self.readOffset = 0
                self.utf8Validated = false
            }
            
            @inlinable
            @_lifetime(copy utf8)
            init(utf8: UTF8Span) {
                self.bytes = utf8.span.bytes
                self.readOffset = 0
                self.utf8Validated = true
            }

            @inlinable
            @inline(__always)
            mutating func read() -> UInt8? {
                guard !isEOF else {
                    return nil
                }

                defer { readOffset &+= 1 }

                return bytes._loadByteUnchecked(readOffset)
            }

            @inlinable
            @inline(__always)
            func peek(offset: Int = 0) -> UInt8? {
                assert(offset >= 0)
                assert(0 <= readOffset)
                let peekIndex = readOffset &+ offset
                guard peekIndex < endOffset else {
                    return nil
                }

                return bytes._loadByteUnchecked(peekIndex)
            }

            @inlinable
            @inline(__always)
            func peek<T: BitwiseCopyable>(as type: T.Type) -> T? {
                assert(0 <= readOffset)
                guard checkRemainingBytes(MemoryLayout<T>.size) else {
                    return nil
                }
                return bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: readOffset, as: type)
            }

            @inlinable
            @inline(__always)
            @_lifetime(self: copy self)
            mutating func moveReaderIndex(forwardBy offset: Int) {
                readOffset &+= offset
            }

            @inlinable
            @inline(__always)
            func index(offsetBy offset: Int) -> Int {
                readOffset &+ offset
            }

            @inlinable
            @inline(__always)
            func distance(from start: Int, to end: Int) -> Int {
                end &- start
            }

            @inlinable
            @inline(__always)
            @_lifetime(copy self)
            func remainingBytes() -> RawSpan {
                bytes.extracting(readOffset...)
            }

            // MARK: - SIMD16 Bitmask Helper

            /// Packs a 16-lane byte mask (each lane `0x00` or `0xFF`) into a 64-bit value
            /// with 4 bits per lane (`0x0` or `0xF`). On ARM64 NEON this lowers to a single
            /// `shrn` + `fmov`; the first matching lane is `mask.trailingZeroBitCount >> 2`.
            @inlinable
            @_transparent
            internal static func simd16MaskToNibbleBitmask(_ mask: SIMDMask<SIMD16<Int8>>) -> UInt64 {
                #if _endian(little)
                let s = unsafeBitCast(mask, to: SIMD8<UInt16>.self) &>> 4
                // Explicit 8-lane narrowing constructor lowers reliably to a single ARM64 `shrn.8b`
                // with zero `bl` calls and zero NEON stack spills (unlike `SIMD8(truncatingIfNeeded:)`).
                let nibbles = SIMD8<UInt8>(
                    UInt8(truncatingIfNeeded: s[0]),
                    UInt8(truncatingIfNeeded: s[1]),
                    UInt8(truncatingIfNeeded: s[2]),
                    UInt8(truncatingIfNeeded: s[3]),
                    UInt8(truncatingIfNeeded: s[4]),
                    UInt8(truncatingIfNeeded: s[5]),
                    UInt8(truncatingIfNeeded: s[6]),
                    UInt8(truncatingIfNeeded: s[7])
                )
                return unsafeBitCast(nibbles, to: UInt64.self)
                #else
                var result: UInt64 = 0
                for i in 0..<16 {
                    if mask[i] {
                        result |= UInt64(0xF) &<< (i &<< 2)
                    }
                }
                return result
                #endif
            }

            // MARK: - Whitespace Skipping

            @inlinable
            static var whitespaceBitmap: UInt64 {
                (1 &<< UInt64(UInt8._space)) |
                (1 &<< UInt64(UInt8._return)) |
                (1 &<< UInt64(UInt8._newline)) |
                (1 &<< UInt64(UInt8._tab))
            }

            @inlinable
            @inline(__always)
            internal static func isWhitespace(_ byte: UInt8) -> Bool {
                byte <= ._space && ((whitespaceBitmap & (1 &<< UInt64(byte))) != 0)
            }

            @inlinable
            @inline(__always)
            @discardableResult
            @_lifetime(self: copy self)
            mutating func consumeWhitespaceAndPeek() throws(JSONError) -> UInt8 {
                let end = endOffset
                let cur = readOffset
                guard _fastPath(cur < end) else {
                    try Self._throwEOF()
                }
                // Fast path 1 (minified JSON): all RFC 8259 whitespace bytes are <= 0x20.
                let first = bytes._loadByteUnchecked(cur)
                if _fastPath(first > ._space) {
                    return first
                }
                // Fast path 2 (pretty JSON single space, e.g. `": "` or `" :"`): avoid slow call.
                if first == ._space {
                    let nextIdx = cur &+ 1
                    if _fastPath(nextIdx < end) {
                        let second = bytes._loadByteUnchecked(nextIdx)
                        if _fastPath(second > ._space) {
                            readOffset = nextIdx
                            return second
                        }
                    }
                }
                return try _consumeWhitespaceSlow(first: first, allowingEOF: false)!
            }

            @inlinable
            @inline(__always)
            @discardableResult
            @_lifetime(self: copy self)
            mutating func consumeWhitespaceAndPeek(allowingEOF: Bool) throws(JSONError) -> UInt8? {
                let end = endOffset
                let cur = readOffset
                guard _fastPath(cur < end) else {
                    guard allowingEOF else {
                        try Self._throwEOF()
                    }
                    return nil
                }
                let first = bytes._loadByteUnchecked(cur)
                if _fastPath(first > ._space) {
                    return first
                }
                return try _consumeWhitespaceSlow(first: first, allowingEOF: allowingEOF)
            }

            @usableFromInline
            @inline(never)
            @_lifetime(self: copy self)
            mutating func _consumeWhitespaceSlow(first: UInt8, allowingEOF: Bool) throws(JSONError) -> UInt8? {
                guard (Self.whitespaceBitmap & (1 &<< UInt64(first))) != 0 else {
                    return first
                }
                let end = endOffset
                var offset = readOffset &+ 1

                // Fast second-byte check handles single-space patterns like `": "` or `", "`
                // in pretty-printed JSON without SIMD setup overhead.
                if offset < end {
                    let second = bytes._loadByteUnchecked(offset)
                    if second > ._space {
                        readOffset = offset
                        return second
                    }
                }

                #if _endian(little)
                // Fast 16-byte SWAR space-run skipper for pretty-printed indentation (`\n    ...`).
                let eightSpaces: UInt64 = 0x2020_2020_2020_2020
                while (end &- offset) >= 16 {
                    let w0 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: UInt64.self) ^ eightSpaces
                    let w1 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset &+ 8, as: UInt64.self) ^ eightSpaces
                    if (w0 | w1) == 0 {
                        offset &+= 16
                        continue
                    }
                    let idx = w0 != 0
                        ? (offset &+ (w0.trailingZeroBitCount &>> 3))
                        : (offset &+ 8 &+ (w1.trailingZeroBitCount &>> 3))
                    let b = bytes._loadByteUnchecked(idx)
                    if _fastPath(b > ._space) {
                        readOffset = idx
                        return b
                    }
                    offset = idx
                    break
                }
                #endif

                #if !SERIALIZATION_SCALAR_EMBEDDED && !(hasFeature(Embedded) && !(arch(arm64) || arch(x86_64)))
                // SIMD16 bulk skip for mixed whitespace runs (`\t`, `\r`, `\n`).
                let vSpace = SIMD16<UInt8>(repeating: ._space)
                let vNewline = SIMD16<UInt8>(repeating: ._newline)
                let vReturn = SIMD16<UInt8>(repeating: ._return)
                let vTab = SIMD16<UInt8>(repeating: ._tab)
                while (end &- offset) >= 16 {
                    let v = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: SIMD16<UInt8>.self)
                    if v == vSpace {
                        offset &+= 16
                        continue
                    }
                    let isWS = (v .== vSpace) .| (v .== vNewline) .| (v .== vReturn) .| (v .== vTab)
                    #if arch(x86_64)
                    let notWS = .!isWS
                    let p = unsafeBitCast(notWS, to: SIMD2<UInt64>.self)
                    if _fastPath((p[0] | p[1]) == 0) {
                        offset &+= 16
                        continue
                    }
                    let nonWSMask = Self.simd16MaskToNibbleBitmask(notWS)
                    #else
                    let nonWSMask = Self.simd16MaskToNibbleBitmask(.!isWS)
                    if nonWSMask == 0 {
                        offset &+= 16
                        continue
                    }
                    #endif
                    offset &+= nonWSMask.trailingZeroBitCount &>> 2
                    readOffset = offset
                    return bytes._loadByteUnchecked(offset)
                }
                #endif

                // Scalar tail (< 16 bytes remaining).
                while offset < end {
                    let b = bytes._loadByteUnchecked(offset)
                    if !Self.isWhitespace(b) {
                        readOffset = offset
                        return b
                    }
                    offset &+= 1
                }

                readOffset = offset
                guard allowingEOF else {
                    throw JSONError.unexpectedEndOfFile
                }
                return nil
            }

            @usableFromInline
            @inline(never)
            @_optimize(size)
            @_lifetime(self: copy self)
            mutating func errorForUnmatchedCharacter(in str: StaticString, typeDescriptor: String) -> JSONError {
                let badOffset = str.withUTF8Buffer { strBuffer in
                    let remainingBytes = bytes.extracting(readOffset..<endOffset)
                    for i in 0..<min(strBuffer.count, remainingBytes.byteCount) {
                        let strByte = strBuffer[i]
                        let spanByte = remainingBytes._loadByteUnchecked(i)
                        if strByte != spanByte {
                            return i
                        }
                    }
                    return 0
                }
                self.moveReaderIndex(forwardBy: badOffset)
                guard let badByte = self.peek() else {
                    return JSONError.unexpectedEndOfFile
                }
                return JSONError.unexpectedCharacter(context: "in expected \(typeDescriptor) value", ascii: badByte, location: sourceLocation)
            }
            
            @inlinable
            @inline(__always)
            @_lifetime(self: copy self)
            mutating func matchExpectedString(_ str: StaticString) throws(JSONError) -> Bool {
                let len = str.utf8CodeUnitCount
                guard _fastPath(checkRemainingBytes(len)) else {
                    try Self._throwEOF()
                }
                guard len > 0 else {
                    return true
                }
                let matched = bytes.extracting(unchecked: readOffset..<(readOffset &+ len)).withUnsafeBytes { buff in
                    guard let base = buff.baseAddress else { return false }
                    return DecodingFieldUTF8SpanRawByteEquivalanceComparator._rawBytesEqual(
                        str.utf8Start,
                        base.assumingMemoryBound(to: UInt8.self),
                        count: len
                    )
                }
                guard matched else {
                    return false
                }
                self.moveReaderIndex(forwardBy: len)
                return true
            }

            @usableFromInline
            @inline(never)
            @_optimize(size)
            @_lifetime(self: copy self)
            mutating func _throwUnmatchedString(_ str: StaticString, typeDescriptor: String) throws(JSONError) -> Never {
                throw errorForUnmatchedCharacter(in: str, typeDescriptor: typeDescriptor)
            }

            @inlinable
            @inline(__always)
            @_lifetime(self: copy self)
            mutating func readExpectedString(_ str: StaticString, typeDescriptor: String) throws(JSONError) {
                let len = str.utf8CodeUnitCount
                guard _fastPath(checkRemainingBytes(len)) else {
                    try Self._throwEOF()
                }
                let cmp = bytes.extracting(unchecked: readOffset..<(readOffset &+ len)).withUnsafeBytes { buff in
                    memcmp(buff.baseAddress!, str.utf8Start, len)
                }
                guard _fastPath(cmp == 0) else {
                    try _throwUnmatchedString(str, typeDescriptor: typeDescriptor)
                }
                self.moveReaderIndex(forwardBy: len)
            }

            @inlinable
            @inline(__always)
            @_lifetime(self: copy self)
            mutating func readBool() throws(JSONError) -> Bool {
                switch self.read() {
                case UInt8(ascii: "t"):
                    try readExpectedString("rue", typeDescriptor: "boolean")
                    return true
                case UInt8(ascii: "f"):
                    try readExpectedString("alse", typeDescriptor: "boolean")
                    return false
                case nil:
                    throw JSONError.unexpectedEndOfFile
                case let byte?:
                    // Callers dispatch on `t`/`f` first; throw rather than trap if one does not.
                    throw JSONError.unexpectedCharacter(context: "in expected boolean value", ascii: byte, location: sourceLocation(atOffset: -1))
                }
            }

            @inlinable
            @inline(__always)
            @_lifetime(self: copy self)
            mutating func readNull() throws(JSONError) {
                try readExpectedString("null", typeDescriptor: "null")
            }

            // MARK: - String Parsing

            /// 256-entry branchless single-byte JSON escape LUT in read-only __TEXT,__const
            /// (non-zero = unescaped ASCII byte for `\"`, `\\`, `\/`, `\b`, `\f`, `\n`, `\r`, `\t`; `0` = `\u` or invalid).
            @usableFromInline
            internal static let _escapeSingleByteLUT: InlineArray<256, UInt8> = [
                // 0x00..0x1F (32)
                0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                // 0x20..0x2F: '"' (0x22), '/' (0x2F)
                0, 0, 0x22, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x2F,
                // 0x30..0x4F (32)
                0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                // 0x50..0x5F: '\\' (0x5C)
                0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x5C, 0, 0, 0,
                // 0x60..0x6F: 'b'(0x62)->0x08, 'f'(0x66)->0x0C, 'n'(0x6E)->0x0A
                0, 0, 0x08, 0, 0, 0, 0x0C, 0, 0, 0, 0, 0, 0, 0, 0x0A, 0,
                // 0x70..0x7F: 'r'(0x72)->0x0D, 't'(0x74)->0x09
                0, 0, 0x0D, 0, 0x09, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                // 0x80..0xFF (128)
                0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
            ]

            /// 256-entry branchless hex decode LUT in read-only __TEXT,__const (`0...15` valid, `0xFF` invalid).
            @usableFromInline
            internal static let _hexDecodeLUT: InlineArray<256, UInt8> = [
                // 0x00..0x2F (48)
                0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                // '0'..'9' (0x30..0x39), 0x3A..0x3F
                0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                // 0x40, 'A'..'F' (0x41..0x46), 0x47..0x4F
                0xFF, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                // 0x50..0x5F
                0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                // 0x60, 'a'..'f' (0x61..0x66), 0x67..0x6F
                0xFF, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                // 0x70..0xFF (144)
                0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            ]

            @usableFromInline
            @inline(never)
            @_optimize(size)
            @_lifetime(self: copy self)
            internal mutating func _throwInvalidOrShortHexSequence(from startOffset: Int) throws(JSONError) -> Never {
                let end = endOffset
                var i = startOffset
                let limit = min(end, startOffset &+ 4)
                while i < limit {
                    let b = bytes._loadByteUnchecked(i)
                    i &+= 1
                    if Self._hexDecodeLUT[Int(b)] == 0xFF {
                        self.readOffset = i
                        let hexString = String._tryFromUTF8(self.bytes.extracting(unchecked: startOffset ..< i)) ?? ""
                        throw .invalidHexDigitSequence(hexString, location: .countingLinesAndColumns(upTo: startOffset, in: self.bytes))
                    }
                }
                self.readOffset = i
                throw .unexpectedEndOfFile
            }

            @usableFromInline
            @_lifetime(self: copy self)
            internal mutating func _parseUnicodeHexSequence(allowNulls: Bool = true) throws(JSONError) -> UInt16 {
                let startIndex = self.readOffset
                guard _fastPath((endOffset &- startIndex) >= 4) else {
                    try _throwInvalidOrShortHexSequence(from: startIndex)
                }
                let h0 = Self._hexDecodeLUT[Int(bytes._loadByteUnchecked(startIndex))]
                let h1 = Self._hexDecodeLUT[Int(bytes._loadByteUnchecked(startIndex &+ 1))]
                let h2 = Self._hexDecodeLUT[Int(bytes._loadByteUnchecked(startIndex &+ 2))]
                let h3 = Self._hexDecodeLUT[Int(bytes._loadByteUnchecked(startIndex &+ 3))]
                if _slowPath(((h0 | h1 | h2 | h3) & 0xF0) != 0) {
                    try _throwInvalidOrShortHexSequence(from: startIndex)
                }
                self.readOffset = startIndex &+ 4
                let result = (UInt16(h0) &<< 12) | (UInt16(h1) &<< 8) | (UInt16(h2) &<< 4) | UInt16(h3)
                if _slowPath(!allowNulls && result == 0) {
                    throw .invalidEscapedNullValue(location: .countingLinesAndColumns(upTo: startIndex, in: bytes))
                }
                return result
            }

            @usableFromInline
            internal struct _EscapedStringBuffer: ~Copyable {
                var stackBase: UnsafeMutablePointer<UInt8>
                var stackCapacity: Int
                var stackCount: Int
                var heap: UniqueArray<UInt8>
                var usingHeap: Bool

                @inline(__always)
                init(stackBase: UnsafeMutablePointer<UInt8>, stackCapacity: Int) {
                    self.stackBase = stackBase
                    self.stackCapacity = stackCapacity
                    self.stackCount = 0
                    self.heap = UniqueArray<UInt8>()
                    self.usingHeap = false
                }

                @inline(never)
                @_optimize(size)
                mutating func _spillToHeap(additionalBytes: Int) {
                    let needed = stackCount &+ additionalBytes
                    let cap = max((needed &* 2) &+ 128, 1024)
                    heap.reserveCapacity(cap)
                    if stackCount > 0 {
                        heap.append(copying: UnsafeRawBufferPointer(start: stackBase, count: stackCount))
                    }
                    usingHeap = true
                }

                @inline(__always)
                mutating func append(_ byte: UInt8) {
                    if _fastPath(!usingHeap) {
                        if _fastPath(stackCount < stackCapacity) {
                            stackBase[stackCount] = byte
                            stackCount &+= 1
                            return
                        }
                        _spillToHeap(additionalBytes: 1)
                    }
                    heap.append(byte)
                }

                @inline(__always)
                mutating func appendUnicodeScalarValue(_ v: UInt32) {
                    if _fastPath(!usingHeap && stackCount &+ 4 <= stackCapacity) {
                        let dst = stackBase + stackCount
                        if v < 0x80 {
                            dst[0] = UInt8(truncatingIfNeeded: v)
                            stackCount &+= 1
                        } else if v < 0x800 {
                            dst[0] = UInt8(truncatingIfNeeded: 0xC0 | (v &>> 6))
                            dst[1] = UInt8(truncatingIfNeeded: 0x80 | (v & 0x3F))
                            stackCount &+= 2
                        } else if v < 0x10000 {
                            dst[0] = UInt8(truncatingIfNeeded: 0xE0 | (v &>> 12))
                            dst[1] = UInt8(truncatingIfNeeded: 0x80 | ((v &>> 6) & 0x3F))
                            dst[2] = UInt8(truncatingIfNeeded: 0x80 | (v & 0x3F))
                            stackCount &+= 3
                        } else {
                            dst[0] = UInt8(truncatingIfNeeded: 0xF0 | (v &>> 18))
                            dst[1] = UInt8(truncatingIfNeeded: 0x80 | ((v &>> 12) & 0x3F))
                            dst[2] = UInt8(truncatingIfNeeded: 0x80 | ((v &>> 6) & 0x3F))
                            dst[3] = UInt8(truncatingIfNeeded: 0x80 | (v & 0x3F))
                            stackCount &+= 4
                        }
                        return
                    }
                    _appendUnicodeScalarSlow(v)
                }

                @inline(never)
                @_optimize(size)
                mutating func _appendUnicodeScalarSlow(_ v: UInt32) {
                    if v < 0x80 {
                        append(UInt8(truncatingIfNeeded: v))
                    } else if v < 0x800 {
                        append(UInt8(truncatingIfNeeded: 0xC0 | (v &>> 6)))
                        append(UInt8(truncatingIfNeeded: 0x80 | (v & 0x3F)))
                    } else if v < 0x10000 {
                        append(UInt8(truncatingIfNeeded: 0xE0 | (v &>> 12)))
                        append(UInt8(truncatingIfNeeded: 0x80 | ((v &>> 6) & 0x3F)))
                        append(UInt8(truncatingIfNeeded: 0x80 | (v & 0x3F)))
                    } else {
                        append(UInt8(truncatingIfNeeded: 0xF0 | (v &>> 18)))
                        append(UInt8(truncatingIfNeeded: 0x80 | ((v &>> 12) & 0x3F)))
                        append(UInt8(truncatingIfNeeded: 0x80 | ((v &>> 6) & 0x3F)))
                        append(UInt8(truncatingIfNeeded: 0x80 | (v & 0x3F)))
                    }
                }

                @inline(__always)
                mutating func append(copying src: UnsafePointer<UInt8>, count n: Int) {
                    guard n > 0 else { return }
                    if _fastPath(!usingHeap) {
                        if _fastPath(stackCount &+ n <= stackCapacity) {
                            memcpy(stackBase + stackCount, src, n)
                            stackCount &+= n
                            return
                        }
                        _spillToHeap(additionalBytes: n)
                    }
                    heap.append(copying: UnsafeRawBufferPointer(start: src, count: n))
                }

                @inline(__always)
                func makeString(isKnownASCII: Bool) -> String {
                    if _fastPath(!usingHeap) {
                        let span = Span<UInt8>(_unsafeStart: stackBase, count: stackCount)
                        return String(copying: UTF8Span(unchecked: span, isKnownASCII: isKnownASCII))
                    } else {
                        return String(copying: UTF8Span(unchecked: heap.span, isKnownASCII: isKnownASCII))
                    }
                }
            }

            /// Validates an escape sequence without allocating output bytes (used by strict raw-slice validation).
            @usableFromInline
            #if hasFeature(Embedded)
            @_optimize(size)
            #endif
            @_lifetime(self: copy self)
            internal mutating func _validateEscapeSequence() throws(JSONError) {
                guard let next = read() else {
                    throw .unexpectedEndOfFile
                }
                switch next {
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"),
                     UInt8(ascii: "b"), UInt8(ascii: "f"), UInt8(ascii: "n"),
                     UInt8(ascii: "r"), UInt8(ascii: "t"):
                    return
                case UInt8(ascii: "u"):
                    let startIndex = readOffset
                    let bitPattern = try _parseUnicodeHexSequence(allowNulls: true)
                    if UTF16.isLeadSurrogate(bitPattern) {
                        let trailingStart = readOffset
                        guard read() == ._backslash, read() == UInt8(ascii: "u") else {
                            throw .expectedLowSurrogateUTF8SequenceAfterHighSurrogate(location: .countingLinesAndColumns(upTo: trailingStart, in: bytes))
                        }
                        let trailing = try _parseUnicodeHexSequence(allowNulls: true)
                        guard UTF16.isTrailSurrogate(trailing) else {
                            throw .expectedLowSurrogateUTF8SequenceAfterHighSurrogate(location: .countingLinesAndColumns(upTo: trailingStart, in: bytes))
                        }
                    } else if Unicode.Scalar(bitPattern) == nil {
                        throw .couldNotCreateUnicodeScalarFromUInt32(location: .countingLinesAndColumns(upTo: startIndex, in: bytes), unicodeScalarValue: UInt32(bitPattern))
                    }
                default:
                    throw .unexpectedEscapedCharacter(ascii: next, location: .countingLinesAndColumns(upTo: readOffset, in: bytes))
                }
            }

            @inline(never)
            #if hasFeature(Embedded)
            @_optimize(size)
            #endif
            @_lifetime(self: copy self)
            private mutating func _consumeNonASCIIInEscapedString(
                from startPos: Int,
                srcBase: UnsafePointer<UInt8>,
                into output: inout _EscapedStringBuffer
            ) throws(JSONError) -> UInt8 {
                self.readOffset = startPos
                let (afterByte, _) = try _skipAndValidateNonASCIIString(from: startPos)
                let nonAsciiEnd = self.readOffset
                if nonAsciiEnd > startPos {
                    output.append(copying: srcBase + startPos, count: nonAsciiEnd &- startPos)
                }
                if afterByte != ._backslash && afterByte != ._quote {
                    throw JSONError.unescapedControlCharacterInString(ascii: afterByte, location: .countingLinesAndColumns(upTo: nonAsciiEnd, in: bytes))
                }
                return afterByte
            }

            /// Decodes an escaped JSON string into a single `String` using a 512-byte stack fast-path
            /// buffer (0 intermediate heap allocations for <= 512 B strings) that spills once to a
            /// pre-sized `UniqueArray<UInt8>` for longer strings. Uses direct-pointer speculative
            /// SIMD16 copy-while-scanning and a branchless 256-byte escape LUT; non-ASCII chunks are
            /// validated in-pass by `_skipAndValidateNonASCIIString`.
            @usableFromInline
            @inline(never)
            @_lifetime(self: copy self)
            internal mutating func _decodeEscapedString(
                startIndex: Int,
                stopByte: UInt8,
                firstChunkIsASCII: Bool
            ) throws(JSONError) -> String {
                guard stopByte == ._backslash else {
                    throw .unescapedControlCharacterInString(ascii: stopByte, location: .countingLinesAndColumns(upTo: readOffset, in: bytes))
                }

                let firstEnd = readOffset
                let end = endOffset
                let localBytes = bytes

                return try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 512) { tempBuf throws(JSONError) -> String in
                    try localBytes.withUnsafeBytes { rawBuf throws(JSONError) -> String in
                    var output = _EscapedStringBuffer(stackBase: tempBuf.baseAddress!, stackCapacity: 512)
                    var allASCII = firstChunkIsASCII

                    let srcBase = rawBuf.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    let firstLen = firstEnd &- startIndex
                    if firstLen > 0 {
                        output.append(copying: srcBase + startIndex, count: firstLen)
                    }

                    #if !SERIALIZATION_SCALAR_EMBEDDED && !(hasFeature(Embedded) && !(arch(arm64) || arch(x86_64)))
                    let vSpaces = SIMD16<Int8>(repeating: 0x20)
                    let vQuotes = SIMD16<Int8>(repeating: 0x22)
                    let vBackslashes = SIMD16<Int8>(repeating: 0x5C)
                    #endif

                    var pos = firstEnd
                    while true {
                        // Consume backslash at `pos` and decode escape sequence directly from `srcBase`.
                        pos &+= 1
                        guard _fastPath(pos < end) else {
                            self.readOffset = pos
                            throw .unexpectedEndOfFile
                        }
                        let esc = srcBase[pos]
                        pos &+= 1
                        let mapped = Self._escapeSingleByteLUT[Int(esc)]
                        if _fastPath(mapped != 0) {
                            output.append(mapped)
                        } else if esc == UInt8(ascii: "u") {
                            let hexStart = pos
                            guard _fastPath(hexStart &+ 4 <= end) else {
                                self.readOffset = hexStart
                                try _throwInvalidOrShortHexSequence(from: hexStart)
                            }
                            let h0 = Self._hexDecodeLUT[Int(srcBase[hexStart])]
                            let h1 = Self._hexDecodeLUT[Int(srcBase[hexStart &+ 1])]
                            let h2 = Self._hexDecodeLUT[Int(srcBase[hexStart &+ 2])]
                            let h3 = Self._hexDecodeLUT[Int(srcBase[hexStart &+ 3])]
                            if _slowPath(((h0 | h1 | h2 | h3) & 0xF0) != 0) {
                                self.readOffset = hexStart
                                try _throwInvalidOrShortHexSequence(from: hexStart)
                            }
                            let u16 = (UInt16(h0) &<< 12) | (UInt16(h1) &<< 8) | (UInt16(h2) &<< 4) | UInt16(h3)
                            pos = hexStart &+ 4
                            if _fastPath(u16 < 0xD800 || u16 > 0xDFFF) {
                                if u16 >= 0x80 { allASCII = false }
                                output.appendUnicodeScalarValue(UInt32(u16))
                            } else if _fastPath(u16 <= 0xDBFF) {
                                let trailStart = pos
                                guard _fastPath(trailStart &+ 2 <= end && srcBase[trailStart] == ._backslash && srcBase[trailStart &+ 1] == UInt8(ascii: "u")) else {
                                    self.readOffset = trailStart
                                    throw .expectedLowSurrogateUTF8SequenceAfterHighSurrogate(location: .countingLinesAndColumns(upTo: trailStart, in: localBytes))
                                }
                                let tHexStart = trailStart &+ 2
                                guard _fastPath(tHexStart &+ 4 <= end) else {
                                    self.readOffset = tHexStart
                                    try _throwInvalidOrShortHexSequence(from: tHexStart)
                                }
                                let t0 = Self._hexDecodeLUT[Int(srcBase[tHexStart])]
                                let t1 = Self._hexDecodeLUT[Int(srcBase[tHexStart &+ 1])]
                                let t2 = Self._hexDecodeLUT[Int(srcBase[tHexStart &+ 2])]
                                let t3 = Self._hexDecodeLUT[Int(srcBase[tHexStart &+ 3])]
                                if _slowPath(((t0 | t1 | t2 | t3) & 0xF0) != 0) {
                                    self.readOffset = tHexStart
                                    try _throwInvalidOrShortHexSequence(from: tHexStart)
                                }
                                let low = (UInt16(t0) &<< 12) | (UInt16(t1) &<< 8) | (UInt16(t2) &<< 4) | UInt16(t3)
                                guard _fastPath(low >= 0xDC00 && low <= 0xDFFF) else {
                                    self.readOffset = trailStart
                                    throw .expectedLowSurrogateUTF8SequenceAfterHighSurrogate(location: .countingLinesAndColumns(upTo: trailStart, in: localBytes))
                                }
                                pos = tHexStart &+ 4
                                let scalarVal: UInt32 = 0x10000 &+ ((UInt32(u16) &- 0xD800) &<< 10) &+ (UInt32(low) &- 0xDC00)
                                allASCII = false
                                output.appendUnicodeScalarValue(scalarVal)
                            } else {
                                self.readOffset = hexStart
                                throw .couldNotCreateUnicodeScalarFromUInt32(location: .countingLinesAndColumns(upTo: hexStart, in: localBytes), unicodeScalarValue: UInt32(u16))
                            }
                        } else {
                            self.readOffset = pos
                            throw .unexpectedEscapedCharacter(ascii: esc, location: .countingLinesAndColumns(upTo: pos, in: localBytes))
                        }

                        // Scan literal run until next `"`, `\`, control `< 0x20`, or non-ASCII `>= 0x80`.
                        scanLoop: while true {
                            let stop: UInt8
                            #if !SERIALIZATION_SCALAR_EMBEDDED && !(hasFeature(Embedded) && !(arch(arm64) || arch(x86_64)))
                            // Fast path: stack-resident speculative SIMD16 copy-while-scanning.
                            // `stackCount <= 496` guarantees the 16B speculative store stays within `capacity == 512`.
                            if _fastPath(!output.usingHeap && output.stackCount <= 496 && (end &- pos) >= 16) {
                                let v = UnsafeRawPointer(srcBase + pos).loadUnaligned(as: SIMD16<Int8>.self)
                                UnsafeMutableRawPointer(output.stackBase + output.stackCount).storeBytes(of: v, as: SIMD16<Int8>.self)
                                let m = (v .< vSpaces) .| (v .== vQuotes) .| (v .== vBackslashes)
                                #if arch(x86_64)
                                let p = unsafeBitCast(m, to: SIMD2<UInt64>.self)
                                if _fastPath((p[0] | p[1]) == 0) {
                                    pos &+= 16
                                    output.stackCount &+= 16
                                    continue
                                }
                                let mask = Self.simd16MaskToNibbleBitmask(m)
                                #else
                                let mask = Self.simd16MaskToNibbleBitmask(m)
                                if mask == 0 {
                                    pos &+= 16
                                    output.stackCount &+= 16
                                    continue
                                }
                                #endif
                                let lane = mask.trailingZeroBitCount &>> 2
                                pos &+= lane
                                output.stackCount &+= lane
                                stop = srcBase[pos]
                            } else {
                                // Tail (< 16 bytes remaining) or heap-spilled (> 496 bytes in stack buffer):
                                let chunkStart = pos
                                while (end &- pos) >= 16 {
                                    let v = UnsafeRawPointer(srcBase + pos).loadUnaligned(as: SIMD16<Int8>.self)
                                    let m = (v .< vSpaces) .| (v .== vQuotes) .| (v .== vBackslashes)
                                    #if arch(x86_64)
                                    let p = unsafeBitCast(m, to: SIMD2<UInt64>.self)
                                    if _fastPath((p[0] | p[1]) == 0) {
                                        pos &+= 16
                                        continue
                                    }
                                    let mask = Self.simd16MaskToNibbleBitmask(m)
                                    #else
                                    let mask = Self.simd16MaskToNibbleBitmask(m)
                                    if mask == 0 {
                                        pos &+= 16
                                        continue
                                    }
                                    #endif
                                    pos &+= mask.trailingZeroBitCount &>> 2
                                    break
                                }
                                while pos < end {
                                    let b = srcBase[pos]
                                    if _fastPath(b >= 0x20 && b < 0x80 && b != ._quote && b != ._backslash) {
                                        pos &+= 1
                                        continue
                                    }
                                    break
                                }
                                if pos > chunkStart {
                                    output.append(copying: srcBase + chunkStart, count: pos &- chunkStart)
                                }
                                guard _fastPath(pos < end) else {
                                    self.readOffset = pos
                                    throw JSONError.unexpectedEndOfFile
                                }
                                stop = srcBase[pos]
                            }
                            #else
                            let chunkStart = pos
                            while pos < end {
                                let b = srcBase[pos]
                                if _fastPath(b >= 0x20 && b < 0x80 && b != ._quote && b != ._backslash) {
                                    pos &+= 1
                                    continue
                                }
                                break
                            }
                            if pos > chunkStart {
                                output.append(copying: srcBase + chunkStart, count: pos &- chunkStart)
                            }
                            guard _fastPath(pos < end) else {
                                self.readOffset = pos
                                throw JSONError.unexpectedEndOfFile
                            }
                            stop = srcBase[pos]
                            #endif

                            if _fastPath(stop == ._backslash) {
                                break scanLoop
                            }
                            if _fastPath(stop == ._quote) {
                                self.readOffset = pos &+ 1
                                return output.makeString(isKnownASCII: allASCII)
                            }
                            if stop >= 0x80 {
                                allASCII = false
                                let afterByte = try _consumeNonASCIIInEscapedString(from: pos, srcBase: srcBase, into: &output)
                                pos = self.readOffset
                                if afterByte == ._backslash {
                                    break scanLoop
                                }
                                self.readOffset = pos &+ 1
                                return output.makeString(isKnownASCII: false)
                            }
                            self.readOffset = pos
                            throw JSONError.unescapedControlCharacterInString(ascii: stop, location: .countingLinesAndColumns(upTo: pos, in: localBytes))
                        }
                    }
                    }
                }
            }

            @frozen
            @usableFromInline
            enum ParsedString: ~Escapable {
                case string(String, UTF8Span)
                case span(UTF8Span)
                
                @inlinable
                var buffer: UnsafeRawBufferPointer {
                    switch self {
                    case .string(_, let span), .span(let span):
                        span.span.bytes.withUnsafeBytes {
                            $0
                        }
                    }
                }
            }

            @inlinable
            @inline(__always)
            @_lifetime(copy self)
            mutating func parsedStringContentAndTrailingQuote() throws(_JSONDecodingError) -> ParsedString {
                let startIndex = self.readOffset
                let (byte, isASCII) = try skipUTF8StringTillQuoteOrBackslashOrInvalidCharacterTrackingASCII() ^^ .jsonError

                if _fastPath(byte == ._quote) {
                    let contentEnd = self.readOffset
                    moveReaderIndex(forwardBy: 1)
                    let subspan = bytes.extracting(unchecked: startIndex..<contentEnd)
                    return .span(UTF8Span(unchecked: .init(_bytes: subspan), isKnownASCII: isASCII))
                }

                return try _slowpath_parsedStringAfterFirstStop(startIndex: startIndex, stopByte: byte, firstChunkIsASCII: isASCII)
            }

            @usableFromInline
            @inline(never)
            #if hasFeature(Embedded)
            @_optimize(size)
            #endif
            @_lifetime(copy self)
            mutating func _slowpath_parsedStringAfterFirstStop(
                startIndex: Int,
                stopByte: UInt8,
                firstChunkIsASCII: Bool
            ) throws(_JSONDecodingError) -> ParsedString {
                let output = try _decodeEscapedString(
                    startIndex: startIndex,
                    stopByte: stopByte,
                    firstChunkIsASCII: firstChunkIsASCII
                ) ^^ .jsonError
                let subspan = bytes.extracting(unchecked: Range(uncheckedBounds: (startIndex, readOffset - 1)))
                let fullContentsSpan = UTF8Span(unchecked: .init(_bytes: subspan))
                return .string(output, fullContentsSpan)
            }

            // MARK: - Numbers (SWAR 8-Digit Integer + Clinger/Eisel-Lemire Float64)

            @inlinable
            var _0: UInt8 { 48 }
            @inlinable
            var numericalUpperBound: UInt8 { _0 &+ 10 }

            @usableFromInline @frozen
            enum IntegerParseResult<Result: FixedWidthInteger> {
                case pureInteger(Result)
                case retryAsFloatingPoint
                case notANumber
            }

            /// Checks whether all 4 bytes in a little-endian `UInt32` are ASCII digits `'0'...'9'`.
            @inlinable
            @inline(__always)
            internal static func isFourDigits(_ val: UInt32) -> Bool {
                let a = val &+ 0x4646_4646
                let b = val &- 0x3030_3030
                return ((a | b) & 0x8080_8080) == 0
            }

            /// Converts 4 verified little-endian ASCII digit bytes into their `0...9_999` value.
            @inlinable
            @inline(__always)
            internal static func parseFourDigits(_ val: UInt32) -> UInt64 {
                var v = val &- 0x3030_3030
                v = ((v & 0x0F00_0F00) &>> 8) &+ ((v & 0x000F_000F) &* 10)
                return UInt64(((v & 0x00FF_0000) &>> 16) &+ ((v & 0x0000_00FF) &* 100))
            }

            /// Checks whether all 8 bytes in a little-endian `UInt64` are ASCII digits `'0'...'9'`.
            @inlinable
            @inline(__always)
            internal static func isEightDigits(_ val: UInt64) -> Bool {
                let a = val &+ 0x4646_4646_4646_4646
                let b = val &- 0x3030_3030_3030_3030
                return ((a | b) & 0x8080_8080_8080_8080) == 0
            }

            /// Converts 8 verified little-endian zero-based digit bytes (`0...9` each) into `0...99_999_999`.
            @inlinable
            @inline(__always)
            internal static func parseEightDigitsFromZeroed(_ zeroed: UInt64) -> UInt64 {
                var v = ((zeroed & 0x0F00_0F00_0F00_0F00) &>> 8) &+ ((zeroed & 0x000F_000F_000F_000F) &* 10)
                v = ((v & 0x00FF_0000_00FF_0000) &>> 16) &+ ((v & 0x0000_00FF_0000_00FF) &* 100)
                return ((v & 0x0000_FFFF_0000_0000) &>> 32) &+ ((v & 0x0000_0000_0000_FFFF) &* 10_000)
            }

            /// Carry-free exact non-digit mask for 8 zero-based bytes (`c ^ 0x3030...`):
            /// bit 7 of byte `i` is `1` iff byte `i` was NOT `'0'...'9'`.
            @inlinable
            @inline(__always)
            internal static func nonDigitMask(_ zeroed: UInt64) -> UInt64 {
                (((zeroed & 0x7F7F_7F7F_7F7F_7F7F) &+ 0x7676_7676_7676_7676) | zeroed) & 0x8080_8080_8080_8080
            }

            /// Powers of 10 (`10^0...10^7`) in read-only `__TEXT,__const` for branchless SWAR tail shifts.
            internal static let pow10U64: InlineArray<8, UInt64> = [
                1, 10, 100, 1_000, 10_000, 100_000, 1_000_000, 10_000_000,
            ]

            /// Converts 8 verified little-endian ASCII digit bytes into their `0...99_999_999` value.
            @inlinable
            @inline(__always)
            internal static func parseEightDigits(_ val: UInt64) -> UInt64 {
                parseEightDigitsFromZeroed(val &- 0x3030_3030_3030_3030)
            }

            @inlinable
            @_lifetime(self: copy self)
            internal mutating func _scanRestOfNumberFindingExponent() -> Bool {
                var hasExponent = false
                scanLoop: while let char = peek() {
                    switch char {
                    case ._e, ._E:
                        hasExponent = true
                        fallthrough
                    case _0 ..< numericalUpperBound, ._dot, ._plus, ._minus:
                        moveReaderIndex(forwardBy: 1)
                    default:
                        break scanLoop
                    }
                }
                return hasExponent
            }

            @usableFromInline
            @inline(never)
            @_optimize(size)
            @_lifetime(self: copy self)
            internal mutating func _parseIntegerDigits<Result: FixedWidthInteger>(isNegative: Bool) throws(JSONError) -> IntegerParseResult<Result> {
                let startOffset = readOffset
                guard let firstDigit = read() else {
                    throw JSONError.unexpectedEndOfFile
                }

                if firstDigit == _0 {
                    // Leading zero: no more digits may follow.
                    switch peek() {
                    case .none:
                        return .pureInteger(0)
                    case (_0 ..< numericalUpperBound)?:
                        throw JSONError.numberWithLeadingZero(location: .countingLinesAndColumns(upTo: startOffset, in: bytes))
                    case ._dot, ._e, ._E:
                        self.readOffset = startOffset
                        return .retryAsFloatingPoint
                    default:
                        return .pureInteger(0)
                    }
                }

                guard _fastPath(firstDigit > _0 && firstDigit < numericalUpperBound) else {
                    self.readOffset = startOffset
                    if firstDigit == ._dot || firstDigit == ._e || firstDigit == ._E {
                        return .retryAsFloatingPoint
                    }
                    return .notANumber
                }

                if isNegative && !Result.isSigned {
                    // Non-zero negative integer cannot fit in an unsigned type.
                    while let b = peek(), (b >= _0 && b < numericalUpperBound) {
                        moveReaderIndex(forwardBy: 1)
                    }
                    if let b = peek(), (b == ._dot || b == ._e || b == ._E) {
                        self.readOffset = startOffset
                        return .retryAsFloatingPoint
                    }
                    let string = String._tryFromUTF8(bytes.extracting(startOffset ..< readOffset)) ?? ""
                    throw JSONError.numberIsNotRepresentableInSwift(parsed: string)
                }

                var result = Result(truncatingIfNeeded: firstDigit &- _0)
                if isNegative {
                    result = 0 &- result
                }

                let multiplicand: Result = 10
                while let digit = peek() {
                    let digitValue: Result
                    if _fastPath(digit >= _0 && digit < numericalUpperBound) {
                        moveReaderIndex(forwardBy: 1)
                        digitValue = Result(truncatingIfNeeded: digit &- _0)
                    } else if digit == ._dot || digit == ._e || digit == ._E {
                        self.readOffset = startOffset
                        return .retryAsFloatingPoint
                    } else {
                        break
                    }

                    let overflow1: Bool
                    (result, overflow1) = result.multipliedReportingOverflow(by: multiplicand)
                    let overflow2: Bool
                    (result, overflow2) = isNegative
                    ? result.subtractingReportingOverflow(digitValue)
                    : result.addingReportingOverflow(digitValue)
                    guard _fastPath(!overflow1 && !overflow2) else {
                        if _scanRestOfNumberFindingExponent() {
                            self.readOffset = startOffset
                            return .retryAsFloatingPoint
                        }
                        let string = String._tryFromUTF8(bytes.extracting(startOffset ..< readOffset)) ?? ""
                        throw JSONError.numberIsNotRepresentableInSwift(parsed: string)
                    }
                }
                return .pureInteger(result)
            }

            @inlinable
            @inline(__always)
            @_lifetime(self: copy self)
            mutating func parseInteger<Result: FixedWidthInteger>(as _: Result.Type) throws(JSONError) -> IntegerParseResult<Result> {
                switch peek() {
                case ._minus:
                    moveReaderIndex(forwardBy: 1)
                    let result = try _parseIntegerDigits(isNegative: true) as IntegerParseResult<Result>
                    if case .retryAsFloatingPoint = result {
                        moveReaderIndex(forwardBy: -1)
                    }
                    return result
                default:
                    return try _parseIntegerDigits(isNegative: false)
                }
            }

            @usableFromInline
            @_optimize(size)
            static func isTrueZero(_ buffer: borrowing RawSpan) -> Bool {
                var remainingBuffer = copy buffer
                let nonZeroRange = UInt8(ascii: "1") ... UInt8(ascii: "9")

                @inline(__always)
                func check(_ off: Int, in buffer: borrowing RawSpan) -> Bool? {
                    switch buffer._loadByteUnchecked(off) {
                    case nonZeroRange: return false
                    case UInt8(ascii: "e"), UInt8(ascii: "E"): return true
                    default: return nil
                    }
                }

                while remainingBuffer.byteCount >= 4 {
                    if let res = check(0, in: remainingBuffer) { return res }
                    if let res = check(1, in: remainingBuffer) { return res }
                    if let res = check(2, in: remainingBuffer) { return res }
                    if let res = check(3, in: remainingBuffer) { return res }
                    remainingBuffer = remainingBuffer.extracting(droppingFirst: 4)
                }

                switch remainingBuffer.byteCount {
                case 3:
                    if let res = check(2, in: remainingBuffer) { return res }
                    fallthrough
                case 2:
                    if let res = check(1, in: remainingBuffer) { return res }
                    fallthrough
                case 1:
                    if let res = check(0, in: remainingBuffer) { return res }
                    break
                default:
                    break
                }

                return true
            }

            @usableFromInline
            @inline(never)
            @_optimize(size)
            internal func _errorLeadingZero(at offset: Int) -> JSONError {
                .numberWithLeadingZero(location: .countingLinesAndColumns(upTo: offset, in: bytes))
            }

            @usableFromInline
            @inline(never)
            @_optimize(size)
            internal func _errorUnexpectedNumberChar(_ ascii: UInt8, context: String, at offset: Int) -> JSONError {
                .unexpectedCharacter(context: context, ascii: ascii, location: .countingLinesAndColumns(upTo: offset, in: bytes))
            }

            @usableFromInline
            @inline(never)
            @_optimize(size)
            internal func _errorNumberNotRepresentable(from start: Int, to end: Int) -> JSONError {
                .numberIsNotRepresentableInSwift(parsed: String._tryFromUTF8(bytes.extracting(unchecked: start..<end)) ?? "bad string")
            }

            /// Outlined 4+-digit integer part scanner for `_parseFloatParts` (cold on 1–3 digit coordinates).
            @inline(never)
            @_optimize(size)
            private func _parseFloatLongInt(
                intStart: Int,
                offset: inout Int,
                mantissa: inout UInt64,
                sigDigits: inout Int,
                decimalExponent: inout Int,
                isTruncated: inout Bool
            ) {
                let end = endOffset
                #if _endian(little)
                let avail = end &- intStart
                if avail >= 8 {
                    let c1 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: intStart, as: UInt64.self)
                    if Self.isEightDigits(c1) {
                        mantissa = Self.parseEightDigits(c1)
                        offset = intStart &+ 8
                        let rem = end &- offset
                        if rem >= 8 {
                            let c2 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: UInt64.self)
                            if Self.isEightDigits(c2) {
                                mantissa = mantissa &* 100_000_000 &+ Self.parseEightDigits(c2)
                                offset &+= 8
                            } else if Self.isFourDigits(UInt32(truncatingIfNeeded: c2)) {
                                mantissa = mantissa &* 10_000 &+ Self.parseFourDigits(UInt32(truncatingIfNeeded: c2))
                                offset &+= 4
                            }
                        } else if rem >= 4 {
                            let c4 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: UInt32.self)
                            if Self.isFourDigits(c4) {
                                mantissa = mantissa &* 10_000 &+ Self.parseFourDigits(c4)
                                offset &+= 4
                            }
                        }
                    } else if Self.isFourDigits(UInt32(truncatingIfNeeded: c1)) {
                        mantissa = Self.parseFourDigits(UInt32(truncatingIfNeeded: c1))
                        offset = intStart &+ 4
                    }
                } else if avail >= 4 {
                    let c4 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: intStart, as: UInt32.self)
                    if Self.isFourDigits(c4) {
                        mantissa = Self.parseFourDigits(c4)
                        offset = intStart &+ 4
                    }
                }
                #endif
                let intLimit = min(end, intStart &+ 19)
                while offset < intLimit {
                    let d = bytes._loadByteUnchecked(offset) &- _0
                    if d < 10 {
                        mantissa = mantissa &* 10 &+ UInt64(d)
                        offset &+= 1
                    } else {
                        break
                    }
                }
                sigDigits = offset &- intStart
                if _slowPath(offset < end && (bytes._loadByteUnchecked(offset) &- _0) < 10) {
                    let extraStart = offset
                    while offset < end {
                        let d = bytes._loadByteUnchecked(offset) &- _0
                        if d < 10 {
                            if d != 0 { isTruncated = true }
                            offset &+= 1
                        } else {
                            break
                        }
                    }
                    let extra = offset &- extraStart
                    if extra > 1_000_000 { isTruncated = true }
                    else { decimalExponent &+= extra }
                }
            }

            /// Outlined `[eE][+-]?[0-9]+` exponent parser for `_parseFloatParts`.
            @inline(never)
            @_optimize(size)
            private func _parseFloatExponent(
                eChar: UInt8,
                offset: inout Int,
                decimalExponent: inout Int,
                isTruncated: inout Bool
            ) throws(JSONError) {
                let end = endOffset
                offset &+= 1
                var expNeg = false
                if offset < end {
                    let signChar = bytes._loadByteUnchecked(offset)
                    if signChar == ._minus {
                        expNeg = true
                        offset &+= 1
                    } else if signChar == ._plus {
                        offset &+= 1
                    }
                }
                guard _fastPath(offset < end && (bytes._loadByteUnchecked(offset) &- _0) < 10) else {
                    let bad = offset < end ? bytes._loadByteUnchecked(offset) : eChar
                    throw _errorUnexpectedNumberChar(bad, context: "in number", at: min(offset, end - 1))
                }
                var expVal = 0
                while offset < end {
                    let d = bytes._loadByteUnchecked(offset) &- _0
                    if d < 10 {
                        if expVal < 10_000 {
                            expVal = expVal &* 10 &+ Int(d)
                        } else {
                            isTruncated = true
                        }
                        offset &+= 1
                    } else {
                        break
                    }
                }
                decimalExponent &+= (expNeg ? -expVal : expVal)
            }

            /// Shared concrete RFC 8259 decimal significand + exponent parser for `parseDouble` and `parseFloat`.
            /// Consumes 1–3 integer digits inline (keeping the delimiter byte in a register), uses parallel
            /// GPR 2×8-byte SWAR with branchless tail shifts for fractions, and outlines 4+-digit ints & exponents.
            #if !hasFeature(Embedded)
            @inline(__always)
            #endif
            @_lifetime(self: copy self)
            private mutating func _parseFloatParts(firstByte: UInt8) throws(JSONError) -> (
                mantissa: UInt64,
                decimalExponent: Int,
                isNegative: Bool,
                isTruncated: Bool,
                startIndex: Int,
                endIndex: Int,
                hasExponent: Bool
            ) {
                let startIndex = readOffset
                let end = endOffset
                var offset = startIndex

                var isNegative = false
                var b = firstByte
                if b == ._minus {
                    isNegative = true
                    offset &+= 1
                    guard _fastPath(offset < end) else {
                        throw _errorUnexpectedNumberChar(._minus, context: "at end of number", at: startIndex)
                    }
                    b = bytes._loadByteUnchecked(offset)
                }

                var mantissa: UInt64 = 0
                var sigDigits = 0
                var decimalExponent = 0
                var isTruncated = false
                var nextByte: UInt8 = 0
                var hasNext = false

                // 1. Integer part (RFC 8259: '0' | [1-9][0-9]*); 1–3 digits stay register-only.
                if b == _0 {
                    offset &+= 1
                    if offset < end {
                        let nb = bytes._loadByteUnchecked(offset)
                        if _slowPath((nb &- _0) < 10) {
                            throw _errorLeadingZero(at: startIndex)
                        }
                        nextByte = nb
                        hasNext = true
                    }
                } else if _fastPath(b > _0 && b < numericalUpperBound) {
                    let intStart = offset
                    mantissa = UInt64(b &- _0)
                    sigDigits = 1
                    offset &+= 1
                    if _fastPath(offset < end) {
                        let b1 = bytes._loadByteUnchecked(offset)
                        let d1 = b1 &- _0
                        if d1 < 10 {
                            mantissa = mantissa &* 10 &+ UInt64(d1)
                            sigDigits = 2
                            offset &+= 1
                            if _fastPath(offset < end) {
                                let b2 = bytes._loadByteUnchecked(offset)
                                let d2 = b2 &- _0
                                if d2 < 10 {
                                    mantissa = mantissa &* 10 &+ UInt64(d2)
                                    sigDigits = 3
                                    offset &+= 1
                                    if _fastPath(offset < end) {
                                        let b3 = bytes._loadByteUnchecked(offset)
                                        let d3 = b3 &- _0
                                        if d3 < 10 {
                                            mantissa = mantissa &* 10 &+ UInt64(d3)
                                            sigDigits = 4
                                            offset &+= 1
                                            if _fastPath(offset < end) {
                                                let b4 = bytes._loadByteUnchecked(offset)
                                                if _slowPath((b4 &- _0) < 10) {
                                                    _parseFloatLongInt(
                                                        intStart: intStart,
                                                        offset: &offset,
                                                        mantissa: &mantissa,
                                                        sigDigits: &sigDigits,
                                                        decimalExponent: &decimalExponent,
                                                        isTruncated: &isTruncated
                                                    )
                                                    if offset < end {
                                                        nextByte = bytes._loadByteUnchecked(offset)
                                                        hasNext = true
                                                    }
                                                } else {
                                                    nextByte = b4
                                                    hasNext = true
                                                }
                                            }
                                        } else {
                                            nextByte = b3
                                            hasNext = true
                                        }
                                    }
                                } else {
                                    nextByte = b2
                                    hasNext = true
                                }
                            }
                        } else {
                            nextByte = b1
                            hasNext = true
                        }
                    }
                } else {
                    throw _errorUnexpectedNumberChar(b, context: isNegative ? "after '-' in number" : "at beginning of number", at: offset)
                }

                // 2. Optional fractional part ('.' [0-9]+)
                if _fastPath(hasNext && nextByte == ._dot) {
                    hasNext = false
                    offset &+= 1
                    guard _fastPath(offset < end && (bytes._loadByteUnchecked(offset) &- _0) < 10) else {
                        let bad = offset < end ? bytes._loadByteUnchecked(offset) : ._dot
                        throw _errorUnexpectedNumberChar(bad, context: "in number", at: min(offset, end - 1))
                    }
                    let fracStart = offset

                    if mantissa == 0 {
                        #if _endian(little)
                        while (end &- offset) >= 8 && bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: UInt64.self) == 0x3030_3030_3030_3030 {
                            offset &+= 8
                        }
                        #endif
                        while offset < end && bytes._loadByteUnchecked(offset) == _0 {
                            offset &+= 1
                        }
                    }

                    let budget = 19 &- sigDigits
                    let fastEnd = min(end, offset &+ budget)
                    var fracDone = false

                    #if _endian(little)
                    let avail = end &- offset
                    if _fastPath(budget >= 15 && avail >= 16) {
                        let c0 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: UInt64.self)
                        let c1 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset &+ 8, as: UInt64.self)
                        let x0 = c0 ^ 0x3030_3030_3030_3030
                        let x1 = c1 ^ 0x3030_3030_3030_3030
                        let nd0 = Self.nonDigitMask(x0)
                        let nd1 = Self.nonDigitMask(x1)
                        if _fastPath(nd0 == 0) {
                            let v0 = Self.parseEightDigitsFromZeroed(x0)
                            mantissa = mantissa &* 100_000_000 &+ v0
                            if _fastPath(nd1 != 0) {
                                let k1 = nd1.trailingZeroBitCount &>> 3
                                if _fastPath(k1 > 0) {
                                    let v1 = Self.parseEightDigitsFromZeroed(x1 &<< ((8 &- k1) &<< 3))
                                    mantissa = mantissa &* Self.pow10U64[k1] &+ v1
                                }
                                offset &+= 8 &+ k1
                                nextByte = UInt8(truncatingIfNeeded: c1 &>> (k1 &<< 3))
                                hasNext = true
                                fracDone = true
                            } else if budget >= 16 {
                                let v1 = Self.parseEightDigitsFromZeroed(x1)
                                mantissa = mantissa &* 100_000_000 &+ v1
                                offset &+= 16
                            } else {
                                // budget == 15: consume 7 digits from c1 (total 15) and leave remaining for truncation scan
                                let v1 = Self.parseEightDigitsFromZeroed(x1 &<< 8)
                                mantissa = mantissa &* 10_000_000 &+ v1
                                offset &+= 15
                            }
                        } else {
                            let k0 = nd0.trailingZeroBitCount &>> 3
                            if k0 > 0 {
                                let v0 = Self.parseEightDigitsFromZeroed(x0 &<< ((8 &- k0) &<< 3))
                                mantissa = mantissa &* Self.pow10U64[k0] &+ v0
                                offset &+= k0
                            }
                            nextByte = UInt8(truncatingIfNeeded: c0 &>> (k0 &<< 3))
                            hasNext = true
                            fracDone = true
                        }
                    } else if budget >= 8 && avail >= 8 {
                        let c0 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: UInt64.self)
                        let x0 = c0 ^ 0x3030_3030_3030_3030
                        let nd0 = Self.nonDigitMask(x0)
                        if nd0 == 0 {
                            mantissa = mantissa &* 100_000_000 &+ Self.parseEightDigitsFromZeroed(x0)
                            offset &+= 8
                        } else {
                            let k0 = nd0.trailingZeroBitCount &>> 3
                            if k0 > 0 {
                                let v0 = Self.parseEightDigitsFromZeroed(x0 &<< ((8 &- k0) &<< 3))
                                mantissa = mantissa &* Self.pow10U64[k0] &+ v0
                                offset &+= k0
                            }
                            nextByte = UInt8(truncatingIfNeeded: c0 &>> (k0 &<< 3))
                            hasNext = true
                            fracDone = true
                        }
                    }
                    #endif

                    if !fracDone {
                        while offset < fastEnd {
                            let nb = bytes._loadByteUnchecked(offset)
                            let d = nb &- _0
                            if d < 10 {
                                mantissa = mantissa &* 10 &+ UInt64(d)
                                offset &+= 1
                            } else {
                                nextByte = nb
                                hasNext = true
                                fracDone = true
                                break
                            }
                        }
                    }

                    if mantissa != 0 {
                        let fracConsumed = offset &- fracStart
                        if _slowPath(fracConsumed > 1_000_000) {
                            isTruncated = true
                        } else {
                            decimalExponent &-= fracConsumed
                        }
                    }

                    if _slowPath(!fracDone && offset < end) {
                        let nb = bytes._loadByteUnchecked(offset)
                        if (nb &- _0) < 10 {
                            while offset < end {
                                let tb = bytes._loadByteUnchecked(offset)
                                let d = tb &- _0
                                if d < 10 {
                                    if d != 0 { isTruncated = true }
                                    offset &+= 1
                                } else {
                                    nextByte = tb
                                    hasNext = true
                                    break
                                }
                            }
                        } else {
                            nextByte = nb
                            hasNext = true
                        }
                    }
                }

                // 3. Optional exponent part ([eE] [+-]? [0-9]+)
                var hasExponent = false
                if _slowPath(hasNext && (nextByte == ._e || nextByte == ._E)) {
                    hasExponent = true
                    try _parseFloatExponent(
                        eChar: nextByte,
                        offset: &offset,
                        decimalExponent: &decimalExponent,
                        isTruncated: &isTruncated
                    )
                }

                readOffset = offset
                return (mantissa, decimalExponent, isNegative, isTruncated, startIndex, offset, hasExponent)
            }

            /// Single-pass concrete RFC 8259 `Double` parser using Clinger + split-table lazy-`lo` Eisel-Lemire.
            @usableFromInline
            @_lifetime(self: copy self)
            mutating func parseDouble(firstByte: UInt8) throws(JSONError) -> Double {
                let p = try _parseFloatParts(firstByte: firstByte)
                if p.mantissa == 0 {
                    return p.isNegative ? -0.0 : 0.0
                }
                if !p.isTruncated {
                    if _slowPath(p.decimalExponent > 309 || p.decimalExponent < -343) {
                        throw _errorNumberNotRepresentable(from: p.startIndex, to: p.endIndex)
                    }
                }
                if let fastValue = _FastFloatParser.computeDouble(
                    mantissa: p.mantissa,
                    exponent: p.decimalExponent,
                    isNegative: p.isNegative,
                    isTruncated: p.isTruncated
                ) {
                    return fastValue
                }
                return try _slowpath_parseFloatingPointFallback(startIndex: p.startIndex, endIndex: p.endIndex, hasExponent: p.hasExponent)
            }

            @usableFromInline
            @_lifetime(self: copy self)
            mutating func parseDouble() throws(JSONError) -> Double {
                guard _fastPath(readOffset < endOffset) else {
                    throw JSONError.unexpectedEndOfFile
                }
                return try parseDouble(firstByte: bytes._loadByteUnchecked(readOffset))
            }

            /// Single-pass concrete RFC 8259 `Float` parser using Clinger + binary32 Eisel-Lemire.
            @usableFromInline
            #if hasFeature(Embedded)
            @_optimize(size)
            #endif
            @_lifetime(self: copy self)
            mutating func parseFloat(firstByte: UInt8) throws(JSONError) -> Float {
                let p = try _parseFloatParts(firstByte: firstByte)
                if p.mantissa == 0 {
                    return p.isNegative ? -0.0 : 0.0
                }
                if !p.isTruncated {
                    if _slowPath(p.decimalExponent > 39 || p.decimalExponent < -64) {
                        throw _errorNumberNotRepresentable(from: p.startIndex, to: p.endIndex)
                    }
                }
                if let fastValue = _FastFloatParser.computeFloat(
                    mantissa: p.mantissa,
                    exponent: p.decimalExponent,
                    isNegative: p.isNegative,
                    isTruncated: p.isTruncated
                ) {
                    return fastValue
                }
                return try _slowpath_parseFloatingPointFallback(startIndex: p.startIndex, endIndex: p.endIndex, hasExponent: p.hasExponent)
            }

            @usableFromInline
            @_lifetime(self: copy self)
            mutating func parseFloat() throws(JSONError) -> Float {
                guard _fastPath(readOffset < endOffset) else {
                    throw JSONError.unexpectedEndOfFile
                }
                return try parseFloat(firstByte: bytes._loadByteUnchecked(readOffset))
            }

            @usableFromInline
            @inline(never)
            @_optimize(size)
            internal func _slowpath_parseFloatingPointFallback<Result: BinaryFloatingPoint & PrevalidatedJSONNumberBufferConvertible>(
                startIndex: Int,
                endIndex: Int,
                hasExponent: Bool
            ) throws(JSONError) -> Result {
                let numberLength = endIndex &- startIndex
                let sourceSpan = bytes.extracting(unchecked: startIndex..<endIndex)
                if numberLength < 64 {
                    var stackBuffer = InlineArray<64, UInt8>(repeating: 0)
                    for i in 0..<numberLength {
                        stackBuffer[i] = sourceSpan._loadByteUnchecked(i)
                    }
                    // stackBuffer[numberLength] is guaranteed 0 (NUL-terminated for C-locale strtod_l/strtof_l).
                    let nullTerminatedSpan = stackBuffer.span.bytes.extracting(first: numberLength)
                    return try Self.parseFloatingPointFromBuffer(nullTerminatedSpan, hasExponent: hasExponent, originalSource: bytes)
                } else {
                    let nullTerminatedBuffer = UnsafeMutableRawBufferPointer.allocate(
                        byteCount: numberLength + 1,
                        alignment: 1
                    )
                    defer {
                        nullTerminatedBuffer.deallocate()
                    }
                    sourceSpan.withUnsafeBytes(nullTerminatedBuffer.copyMemory(from:))
                    nullTerminatedBuffer[numberLength] = 0
                    let nullTerminatedSpan = RawSpan(_unsafeBytes: UnsafeRawBufferPointer(nullTerminatedBuffer)).extracting(first: numberLength)
                    return try Self.parseFloatingPointFromBuffer(nullTerminatedSpan, hasExponent: hasExponent, originalSource: bytes)
                }
            }
            
            @usableFromInline
            @inline(never)
            @_optimize(size)
            internal static func parseFloatingPointFromBuffer<Result: BinaryFloatingPoint & PrevalidatedJSONNumberBufferConvertible>(
                _ numberBuffer: RawSpan,
                hasExponent: Bool,
                originalSource: RawSpan
            ) throws(JSONError) -> Result {
                let digitsStartOffset = try Self.prevalidateJSONNumber(from: numberBuffer, hasExponent: hasExponent, fullSource: originalSource)

                if let floatingPoint = Result(prevalidatedBuffer: numberBuffer) {
                    if floatingPoint.isFinite {
                        guard floatingPoint != 0 || Self.isTrueZero(numberBuffer) else {
                            throw JSONError.numberIsNotRepresentableInSwift(parsed: String._tryFromUTF8(numberBuffer) ?? "bad string")
                        }
                        return floatingPoint
                    } else {
                        throw JSONError.numberIsNotRepresentableInSwift(parsed: String._tryFromUTF8(numberBuffer) ?? "bad string")
                    }
                }
                // The platform parser rejected a buffer that passed prevalidation. Report the
                // precise grammar error if there is one, otherwise a typed "not representable"
                // error -- never trap on input bytes.
                throw Self.validateNumber(from: numberBuffer.extracting(unchecked: digitsStartOffset..<numberBuffer.byteCount), fullSource: originalSource, expectingFailure: false)
                    ?? JSONError.numberIsNotRepresentableInSwift(parsed: String._tryFromUTF8(numberBuffer) ?? "bad string")
            }

            @_optimize(size)
            static func validateLeadingZero(in jsonBytes: borrowing RawSpan, fullSource: borrowing RawSpan) throws(JSONError) {
                if jsonBytes.isEmpty {
                    return
                }
                switch jsonBytes._loadByteUnchecked(0) {
                case UInt8(ascii: "."), UInt8(ascii: "e"), UInt8(ascii: "E"):
                    return
                case _asciiNumbers:
                    throw JSONError.numberWithLeadingZero(location: .countingLinesAndColumns(upTo: 0, in: fullSource))
                case let byte:
                    throw JSONError.unexpectedCharacter(context: "in number", ascii: byte, location: .countingLinesAndColumns(upTo: 0, in: fullSource))
                }
            }

            @usableFromInline
            @_optimize(size)
            static func prevalidateJSONNumber(
                from jsonBytes: borrowing RawSpan, hasExponent: Bool, fullSource: borrowing RawSpan
            ) throws(JSONError) -> Int {
                guard !jsonBytes.isEmpty else {
                    // Invariant: only called from the float slow path after parseFloatingPoint
                    // consumed at least one digit, so the buffer is never empty.
                    preconditionFailure("Why was this function called, if there is no 0...9 or -")
                }
                let firstDigitOffset: Int
                switch jsonBytes._loadByteUnchecked(0) {
                case UInt8(ascii: "0"):
                    try validateLeadingZero(in: jsonBytes.extracting(droppingFirst: 1), fullSource: fullSource)
                    firstDigitOffset = 0
                case UInt8(ascii: "1") ... UInt8(ascii: "9"):
                    firstDigitOffset = 0
                case UInt8(ascii: "-"):
                    guard jsonBytes.byteCount > 1 else {
                        throw JSONError.unexpectedCharacter(context: "at end of number", ascii: UInt8(ascii: "-"), location: .countingLinesAndColumns(upTo: 0, in: fullSource))
                    }
                    switch jsonBytes._loadByteUnchecked(1) {
                    case UInt8(ascii: "0"):
                        try validateLeadingZero(in: jsonBytes.extracting(droppingFirst: 2), fullSource: fullSource)
                    case UInt8(ascii: "1") ... UInt8(ascii: "9"):
                        break
                    case let byte:
                        throw JSONError.unexpectedCharacter(context: "after '-' in number", ascii: byte, location: .countingLinesAndColumns(upTo: 1, in: fullSource))
                    }
                    firstDigitOffset = 1
                default:
                    // Invariant: parseFloatingPoint already rejected any first byte other than
                    // `-` or a digit before reaching this slow path.
                    preconditionFailure("Why was this function called, if there is no 0...9 or -")
                }

                if hasExponent {
                    var offset = firstDigitOffset &+ 1
                    exponentLoop: while offset < jsonBytes.byteCount {
                        switch jsonBytes._loadByteUnchecked(offset) {
                        case UInt8(ascii: "e"), UInt8(ascii: "E"):
                            let previous = offset &- 1
                            guard case _asciiNumbers = jsonBytes._loadByteUnchecked(previous) else {
                                throw JSONError.unexpectedCharacter(context: "in number", ascii: jsonBytes._loadByteUnchecked(offset), location: .countingLinesAndColumns(upTo: offset, in: fullSource))
                            }
                            break exponentLoop
                        default:
                            offset &+= 1
                        }
                    }
                }

                let lastOffset = jsonBytes.byteCount - 1
                assert(lastOffset >= 0)
                switch jsonBytes._loadByteUnchecked(lastOffset) {
                case _asciiNumbers:
                    break
                case let lastByte:
                    throw JSONError.unexpectedCharacter(context: "at end of number", ascii: lastByte, location: .countingLinesAndColumns(upTo: lastOffset, in: fullSource))
                }
                return firstDigitOffset
            }

            @usableFromInline
            @_optimize(size)
            static func validateNumber(from jsonBytes: borrowing RawSpan, fullSource: borrowing RawSpan, expectingFailure: Bool) -> JSONError? {
                enum ControlCharacter {
                    case operand
                    case decimalPoint
                    case exp
                    case expOperator
                }
                
                var offset = 0
                let endOffset = jsonBytes.byteCount
                while offset < endOffset {
                    guard _asciiNumbers.contains(jsonBytes._loadByteUnchecked(offset)) else { break }
                    offset &+= 1
                }
                
                var pastControlChar: ControlCharacter = .operand
                var digitsSinceControlChar = offset
                
                while offset < endOffset {
                    let byte = jsonBytes._loadByteUnchecked(offset)
                    switch byte {
                    case _asciiNumbers:
                        digitsSinceControlChar += 1
                    case UInt8(ascii: "."):
                        guard digitsSinceControlChar > 0, pastControlChar == .operand else {
                            return JSONError.unexpectedCharacter(context: "in number", ascii: byte, location: .countingLinesAndColumns(upTo: offset, in: fullSource))
                        }
                        pastControlChar = .decimalPoint
                        digitsSinceControlChar = 0
                        
                    case UInt8(ascii: "e"), UInt8(ascii: "E"):
                        guard digitsSinceControlChar > 0,
                              pastControlChar == .operand || pastControlChar == .decimalPoint
                        else {
                            return JSONError.unexpectedCharacter(context: "in number", ascii: byte, location: .countingLinesAndColumns(upTo: offset, in: fullSource))
                        }
                        pastControlChar = .exp
                        digitsSinceControlChar = 0
                        
                    case UInt8(ascii: "+"), UInt8(ascii: "-"):
                        guard digitsSinceControlChar == 0, pastControlChar == .exp else {
                            return JSONError.unexpectedCharacter(context: "in number", ascii: byte, location: .countingLinesAndColumns(upTo: offset, in: fullSource))
                        }
                        pastControlChar = .expOperator
                        digitsSinceControlChar = 0
                        
                    default:
                        return JSONError.unexpectedCharacter(context: "in number", ascii: byte, location: .countingLinesAndColumns(upTo: offset, in: fullSource))
                    }
                    offset &+= 1
                }
                
                // Invariant (debug aid): `expectingFailure: true` is only passed by callers that
                // have already proven the buffer invalid; no input-reachable caller passes it.
                if expectingFailure {
                    if digitsSinceControlChar > 0 {
                        preconditionFailure("Invalid number expected in \(#function). Input code unit buffer contained valid input.")
                    } else {
                        preconditionFailure("Found trailing non-digit. Number character buffer was not validated with prevalidateJSONNumber()")
                    }
                }
                
                return nil
            }

            /// Outlined: strictly validates `bytes[start..<end]` (as delimited by `skipNumber()`)
            /// against the RFC 8259 number grammar. `skipNumber()` itself is deliberately lax
            /// (it accepts e.g. `1e`, `--1`, `1.e5`), so any path that hands the raw digits to a
            /// caller must validate them first.
            @usableFromInline
            @inline(never)
            @_optimize(size)
            func validateSkippedNumber(from start: Int, to end: Int, containsExponent: Bool) throws(JSONError) {
                let numberBytes = bytes.extracting(unchecked: start..<end)
                let source = bytes.extracting(unchecked: start..<endOffset)
                let digitsStart = try Self.prevalidateJSONNumber(from: numberBytes, hasExponent: containsExponent, fullSource: source)
                if let error = Self.validateNumber(from: numberBytes.extracting(unchecked: digitsStart..<numberBytes.byteCount), fullSource: source, expectingFailure: false) {
                    throw error
                }
            }

            @discardableResult
            @inlinable
            #if hasFeature(Embedded)
            @_optimize(size)
            #endif
            @_lifetime(self: copy self)
            mutating func skipNumber() -> (containsDecimal: Bool, containsExponent: Bool) {
                // If the next byte cannot start a number, consume nothing; callers detect this
                // via an unchanged readOffset (e.g. `decodeNumber()` on `"abc"` or `true`).
                guard let ascii = peek() else {
                    return (false, false)
                }
                switch ascii {
                case _asciiNumbers, UInt8(ascii: "-"):
                    moveReaderIndex(forwardBy: 1)
                default:
                    return (false, false)
                }
                
                var containsDecimal = false
                var containsExponent = false
            Loop:
                while let byte = peek() {
                    if _fastPath(_asciiNumbers.contains(byte)) {
                        moveReaderIndex(forwardBy: 1)
                        continue
                    }
                    switch byte {
                    case UInt8(ascii: "."):
                        containsDecimal = true
                        fallthrough
                    case UInt8(ascii: "+"), UInt8(ascii: "-"):
                        moveReaderIndex(forwardBy: 1)
                    case UInt8(ascii: "e"), UInt8(ascii: "E"):
                        moveReaderIndex(forwardBy: 1)
                        containsExponent = true
                    default:
                        break Loop
                    }
                }
                return (containsDecimal, containsExponent)
            }

            /// Strictly validates and skips a JSON number in a single pass (RFC 8259).
            @usableFromInline
            @_lifetime(self: copy self)
            mutating func validateAndSkipNumber() throws(JSONError) {
                let startIndex = readOffset
                let end = endOffset
                var offset = startIndex

                guard offset < end else {
                    throw JSONError.unexpectedEndOfFile
                }

                var b = bytes._loadByteUnchecked(offset)
                if b == ._minus {
                    offset &+= 1
                    guard offset < end else {
                        throw JSONError.unexpectedCharacter(context: "at end of number", ascii: ._minus, location: .countingLinesAndColumns(upTo: startIndex, in: bytes))
                    }
                    b = bytes._loadByteUnchecked(offset)
                }

                if b == _0 {
                    offset &+= 1
                    if offset < end && (bytes._loadByteUnchecked(offset) &- _0) < 10 {
                        throw JSONError.numberWithLeadingZero(location: .countingLinesAndColumns(upTo: startIndex, in: bytes))
                    }
                } else if b > _0 && b < numericalUpperBound {
                    offset &+= 1
                    #if _endian(little)
                    while (end &- offset) >= 8, Self.isEightDigits(bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: UInt64.self)) {
                        offset &+= 8
                    }
                    #endif
                    while offset < end && (bytes._loadByteUnchecked(offset) &- _0) < 10 {
                        offset &+= 1
                    }
                } else {
                    throw JSONError.unexpectedCharacter(context: "in number", ascii: b, location: .countingLinesAndColumns(upTo: offset, in: bytes))
                }

                if offset < end && bytes._loadByteUnchecked(offset) == ._dot {
                    offset &+= 1
                    guard offset < end, (bytes._loadByteUnchecked(offset) &- _0) < 10 else {
                        let bad = offset < end ? bytes._loadByteUnchecked(offset) : ._dot
                        throw JSONError.unexpectedCharacter(context: "in number", ascii: bad, location: .countingLinesAndColumns(upTo: min(offset, end - 1), in: bytes))
                    }
                    offset &+= 1
                    #if _endian(little)
                    while (end &- offset) >= 8, Self.isEightDigits(bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: UInt64.self)) {
                        offset &+= 8
                    }
                    #endif
                    while offset < end && (bytes._loadByteUnchecked(offset) &- _0) < 10 {
                        offset &+= 1
                    }
                }

                if offset < end {
                    let eChar = bytes._loadByteUnchecked(offset)
                    if eChar == ._e || eChar == ._E {
                        offset &+= 1
                        if offset < end {
                            let s = bytes._loadByteUnchecked(offset)
                            if s == ._plus || s == ._minus {
                                offset &+= 1
                            }
                        }
                        guard offset < end, (bytes._loadByteUnchecked(offset) &- _0) < 10 else {
                            let bad = offset < end ? bytes._loadByteUnchecked(offset) : eChar
                            throw JSONError.unexpectedCharacter(context: "in number", ascii: bad, location: .countingLinesAndColumns(upTo: min(offset, end - 1), in: bytes))
                        }
                        offset &+= 1
                        while offset < end && (bytes._loadByteUnchecked(offset) &- _0) < 10 {
                            offset &+= 1
                        }
                    }
                }

                readOffset = offset
            }

            // MARK: - SIMD16 / SIMD32 String Scanning

            /// Scans forward until encountering `"`, `\`, or any control character `< 0x20`,
            /// returning both the stopping byte and whether every preceding byte was 7-bit ASCII.
            /// Keeps the 1-vector (16-byte) fast path tiny and inline for keys & short strings,
            /// outlining the 32-byte continuation loop so `decodeEachField` and `decode(String.self)`
            /// inline cleanly without register pressure.
            @inlinable
            @inline(__always)
            @_lifetime(self: copy self)
            internal mutating func skipUTF8StringTillQuoteOrBackslashOrInvalidCharacterTrackingASCII() throws(JSONError) -> (byte: UInt8, isASCII: Bool) {
                let end = endOffset
                let offset = readOffset
                guard _fastPath(offset < end) else {
                    throw .unexpectedEndOfFile
                }

                #if !SERIALIZATION_SCALAR_EMBEDDED && !(hasFeature(Embedded) && !(arch(arm64) || arch(x86_64)))
                if _fastPath((end &- offset) >= 16) {
                    let vFirst = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: SIMD16<Int8>.self)
                    let mFirst = (vFirst .< SIMD16<Int8>(repeating: 0x20))
                        .| (vFirst .== SIMD16<Int8>(repeating: 0x22))
                        .| (vFirst .== SIMD16<Int8>(repeating: 0x5C))
                    let maskFirst = Self.simd16MaskToNibbleBitmask(mFirst)
                    if _fastPath(maskFirst != 0) {
                        let lane = maskFirst.trailingZeroBitCount &>> 2
                        let stopOffset = offset &+ lane
                        let stopByte = bytes._loadByteUnchecked(stopOffset)
                        if _fastPath(stopByte < 0x80) {
                            readOffset = stopOffset
                            return (stopByte, true)
                        }
                        return try _skipAndValidateNonASCIIString(from: stopOffset)
                    }
                    return try _skipUTF8StringTrackingASCIIContinue(startAfterFirst16: offset &+ 16)
                }
                #endif

                return try _skipUTF8StringTrackingASCIITail(from: offset)
            }

            @usableFromInline
            @_lifetime(self: copy self)
            internal mutating func _skipUTF8StringTrackingASCIIContinue(
                startAfterFirst16: Int
            ) throws(JSONError) -> (byte: UInt8, isASCII: Bool) {
                let end = endOffset
                var offset = startAfterFirst16
                #if !SERIALIZATION_SCALAR_EMBEDDED && !(hasFeature(Embedded) && !(arch(arm64) || arch(x86_64)))
                let spaces = SIMD16<Int8>(repeating: 0x20)
                let quotes = SIMD16<Int8>(repeating: 0x22)
                let backslashes = SIMD16<Int8>(repeating: 0x5C)

                // 32-byte unrolled signed-Int8 SIMD loop: 1 compare catches both controls (<0x20) and non-ASCII (>=0x80).
                while (end &- offset) >= 32 {
                    let v0 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: SIMD16<Int8>.self)
                    let v1 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset &+ 16, as: SIMD16<Int8>.self)
                    let m0 = (v0 .< spaces) .| (v0 .== quotes) .| (v0 .== backslashes)
                    let m1 = (v1 .< spaces) .| (v1 .== quotes) .| (v1 .== backslashes)
                    #if arch(x86_64)
                    let p = unsafeBitCast(m0 .| m1, to: SIMD2<UInt64>.self)
                    if _fastPath((p[0] | p[1]) == 0) {
                        offset &+= 32
                        continue
                    }
                    #else
                    let combined = Self.simd16MaskToNibbleBitmask(m0 .| m1)
                    if combined == 0 {
                        offset &+= 32
                        continue
                    }
                    #endif
                    let mask0 = Self.simd16MaskToNibbleBitmask(m0)
                    let stopOffset: Int
                    if mask0 != 0 {
                        stopOffset = offset &+ (mask0.trailingZeroBitCount &>> 2)
                    } else {
                        let mask1 = Self.simd16MaskToNibbleBitmask(m1)
                        stopOffset = offset &+ 16 &+ (mask1.trailingZeroBitCount &>> 2)
                    }
                    let stopByte = bytes._loadByteUnchecked(stopOffset)
                    if _fastPath(stopByte < 0x80) {
                        readOffset = stopOffset
                        return (stopByte, true)
                    }
                    return try _skipAndValidateNonASCIIString(from: stopOffset)
                }

                if (end &- offset) >= 16 {
                    let v = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: SIMD16<Int8>.self)
                    let m = (v .< spaces) .| (v .== quotes) .| (v .== backslashes)
                    #if arch(x86_64)
                    let p = unsafeBitCast(m, to: SIMD2<UInt64>.self)
                    if _slowPath((p[0] | p[1]) != 0) {
                        let mask = Self.simd16MaskToNibbleBitmask(m)
                        let stopOffset = offset &+ (mask.trailingZeroBitCount &>> 2)
                        let stopByte = bytes._loadByteUnchecked(stopOffset)
                        if _fastPath(stopByte < 0x80) {
                            readOffset = stopOffset
                            return (stopByte, true)
                        }
                        return try _skipAndValidateNonASCIIString(from: stopOffset)
                    }
                    #else
                    let mask = Self.simd16MaskToNibbleBitmask(m)
                    if mask != 0 {
                        let stopOffset = offset &+ (mask.trailingZeroBitCount &>> 2)
                        let stopByte = bytes._loadByteUnchecked(stopOffset)
                        if _fastPath(stopByte < 0x80) {
                            readOffset = stopOffset
                            return (stopByte, true)
                        }
                        return try _skipAndValidateNonASCIIString(from: stopOffset)
                    }
                    #endif
                    offset &+= 16
                }
                #endif

                while offset < end {
                    let b = bytes._loadByteUnchecked(offset)
                    if b == ._quote || b == ._backslash || b < ._space {
                        readOffset = offset
                        return (b, true)
                    }
                    if _slowPath(b >= 0x80) {
                        return try _skipAndValidateNonASCIIString(from: offset)
                    }
                    offset &+= 1
                }
                readOffset = offset
                throw .unexpectedEndOfFile
            }

            @inline(never)
            @_optimize(size)
            private func _throwInvalidUTF8(at offset: Int) throws(JSONError) -> Never {
                throw JSONError.cannotConvertInputStringDataToUTF8(location: .countingLinesAndColumns(upTo: offset, in: bytes))
            }

            @inline(never)
            @_optimize(size)
            @_lifetime(self: copy self)
            private mutating func _throwTruncatedUTF8(at offset: Int) throws(JSONError) -> Never {
                let end = endOffset
                var j = offset &+ 1
                while j < end {
                    if bytes._loadByteUnchecked(j) == ._quote {
                        throw JSONError.cannotConvertInputStringDataToUTF8(location: .countingLinesAndColumns(upTo: offset, in: bytes))
                    }
                    j &+= 1
                }
                readOffset = end
                throw JSONError.unexpectedEndOfFile
            }

            /// Fused single-pass non-ASCII string scanner and RFC 3629 UTF-8 validator:
            /// - When `utf8Validated == true`, runs the 32B unsigned SIMD skip without re-validating.
            /// - When `utf8Validated == false`, scans and strictly validates UTF-8 in one pass using
            ///   a 2x-unrolled 24-byte NEON CJK (`E1..EC`) burst, 12-byte NEON CJK burst, SIMD16
            ///   signed-Int8 ASCII-gap skip, and RFC 3629 scalar transitions — eliminating the
            ///   second `validateUTF8` pass over every non-ASCII string.
            @usableFromInline
            @inline(never)
            @_lifetime(self: copy self)
            internal mutating func _skipAndValidateNonASCIIString(from nonASCIIOffset: Int) throws(JSONError) -> (byte: UInt8, isASCII: Bool) {
                if _slowPath(utf8Validated) {
                    return try _skipUTF8StringNonASCIIContinue(from: nonASCIIOffset &+ 1)
                }

                let end = endOffset
                var offset = nonASCIIOffset
                #if !SERIALIZATION_SCALAR_EMBEDDED && !(hasFeature(Embedded) && !(arch(arm64) || arch(x86_64)))
                let cjkLo = SIMD16<UInt8>(
                    0xE1, 0x80, 0x80, 0xE1, 0x80, 0x80, 0xE1, 0x80,
                    0x80, 0xE1, 0x80, 0x80, 0x00, 0x00, 0x00, 0x00
                )
                let cjkHi = SIMD16<UInt8>(
                    11, 63, 63, 11, 63, 63, 11, 63,
                    63, 11, 63, 63, 255, 255, 255, 255
                )
                let spaces = SIMD16<Int8>(repeating: 0x20)
                let quotes = SIMD16<Int8>(repeating: 0x22)
                let backslashes = SIMD16<Int8>(repeating: 0x5C)
                #endif

                while offset < end {
                    let b0 = bytes._loadByteUnchecked(offset)
                    if b0 < 0x80 {
                        if b0 == ._quote || b0 == ._backslash || b0 < ._space {
                            readOffset = offset
                            return (b0, false)
                        }
                        offset &+= 1
                        // Fast scalar check for 1–2 byte ASCII gaps (spaces/punctuation between CJK runs)
                        // before paying SIMD16 load/shrn/ctz setup.
                        if offset < end {
                            let b1 = bytes._loadByteUnchecked(offset)
                            if b1 >= 0x80 { continue }
                            if b1 == ._quote || b1 == ._backslash || b1 < ._space {
                                readOffset = offset
                                return (b1, false)
                            }
                            offset &+= 1
                        }
                        #if !SERIALIZATION_SCALAR_EMBEDDED && !(hasFeature(Embedded) && !(arch(arm64) || arch(x86_64)))
                        while (end &- offset) >= 16 {
                            let v = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: SIMD16<Int8>.self)
                            let m = (v .< spaces) .| (v .== quotes) .| (v .== backslashes)
                            #if arch(x86_64)
                            let p = unsafeBitCast(m, to: SIMD2<UInt64>.self)
                            if _fastPath((p[0] | p[1]) == 0) {
                                offset &+= 16
                                continue
                            }
                            let mask = Self.simd16MaskToNibbleBitmask(m)
                            #else
                            let mask = Self.simd16MaskToNibbleBitmask(m)
                            if mask == 0 {
                                offset &+= 16
                                continue
                            }
                            #endif
                            offset &+= mask.trailingZeroBitCount &>> 2
                            let stop = bytes._loadByteUnchecked(offset)
                            if stop < 0x80 {
                                readOffset = offset
                                return (stop, false)
                            }
                            break
                        }
                        #endif
                        continue
                    }

                    // Fast 3-byte BMP/CJK burst (0xE1...0xEC — no overlong/surrogate edge cases).
                    if _fastPath((b0 &- 0xE1) < 12) {
                        #if !SERIALIZATION_SCALAR_EMBEDDED && !(hasFeature(Embedded) && !(arch(arm64) || arch(x86_64)))
                        while (end &- offset) >= 28 {
                            let v0 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: SIMD16<UInt8>.self)
                            let v1 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset &+ 12, as: SIMD16<UInt8>.self)
                            let m0 = (v0 &- cjkLo) .> cjkHi
                            let m1 = (v1 &- cjkLo) .> cjkHi
                            let bad = unsafeBitCast(m0 .| m1, to: SIMD2<UInt64>.self)
                            if _fastPath((bad[0] | bad[1]) == 0) {
                                offset &+= 24
                                continue
                            }
                            let bad0 = unsafeBitCast(m0, to: SIMD2<UInt64>.self)
                            if (bad0[0] | bad0[1]) == 0 {
                                offset &+= 12
                            }
                            break
                        }
                        if (end &- offset) >= 16 {
                            let v0 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: SIMD16<UInt8>.self)
                            let bad0 = unsafeBitCast((v0 &- cjkLo) .> cjkHi, to: SIMD2<UInt64>.self)
                            if (bad0[0] | bad0[1]) == 0 {
                                offset &+= 12
                            }
                        }
                        #endif
                        while offset < end {
                            let c0 = bytes._loadByteUnchecked(offset)
                            if _fastPath((c0 &- 0xE1) < 12) {
                                guard _fastPath(offset &+ 3 <= end) else {
                                    try _throwTruncatedUTF8(at: offset)
                                }
                                guard _fastPath((bytes._loadByteUnchecked(offset &+ 1) & 0xC0) == 0x80 &&
                                                (bytes._loadByteUnchecked(offset &+ 2) & 0xC0) == 0x80) else {
                                    try _throwInvalidUTF8(at: offset)
                                }
                                offset &+= 3
                                continue
                            }
                            if _fastPath(c0 == ._quote) {
                                readOffset = offset
                                return (._quote, false)
                            }
                            break
                        }
                        continue
                    }

                    if b0 >= 0xC2 && b0 <= 0xDF {
                        guard offset &+ 2 <= end else { try _throwTruncatedUTF8(at: offset) }
                        guard (bytes._loadByteUnchecked(offset &+ 1) & 0xC0) == 0x80 else { try _throwInvalidUTF8(at: offset) }
                        offset &+= 2
                    } else if b0 == 0xE0 {
                        guard offset &+ 3 <= end else { try _throwTruncatedUTF8(at: offset) }
                        let b1 = bytes._loadByteUnchecked(offset &+ 1)
                        guard b1 >= 0xA0 && b1 <= 0xBF && (bytes._loadByteUnchecked(offset &+ 2) & 0xC0) == 0x80 else { try _throwInvalidUTF8(at: offset) }
                        offset &+= 3
                    } else if b0 == 0xED {
                        guard offset &+ 3 <= end else { try _throwTruncatedUTF8(at: offset) }
                        let b1 = bytes._loadByteUnchecked(offset &+ 1)
                        guard b1 >= 0x80 && b1 <= 0x9F && (bytes._loadByteUnchecked(offset &+ 2) & 0xC0) == 0x80 else { try _throwInvalidUTF8(at: offset) }
                        offset &+= 3
                    } else if b0 == 0xEE || b0 == 0xEF {
                        guard offset &+ 3 <= end else { try _throwTruncatedUTF8(at: offset) }
                        guard (bytes._loadByteUnchecked(offset &+ 1) & 0xC0) == 0x80 && (bytes._loadByteUnchecked(offset &+ 2) & 0xC0) == 0x80 else { try _throwInvalidUTF8(at: offset) }
                        offset &+= 3
                    } else if b0 == 0xF0 {
                        guard offset &+ 4 <= end else { try _throwTruncatedUTF8(at: offset) }
                        let b1 = bytes._loadByteUnchecked(offset &+ 1)
                        guard b1 >= 0x90 && b1 <= 0xBF && (bytes._loadByteUnchecked(offset &+ 2) & 0xC0) == 0x80 && (bytes._loadByteUnchecked(offset &+ 3) & 0xC0) == 0x80 else { try _throwInvalidUTF8(at: offset) }
                        offset &+= 4
                    } else if b0 >= 0xF1 && b0 <= 0xF3 {
                        guard offset &+ 4 <= end else { try _throwTruncatedUTF8(at: offset) }
                        guard (bytes._loadByteUnchecked(offset &+ 1) & 0xC0) == 0x80 && (bytes._loadByteUnchecked(offset &+ 2) & 0xC0) == 0x80 && (bytes._loadByteUnchecked(offset &+ 3) & 0xC0) == 0x80 else { try _throwInvalidUTF8(at: offset) }
                        offset &+= 4
                    } else if b0 == 0xF4 {
                        guard offset &+ 4 <= end else { try _throwTruncatedUTF8(at: offset) }
                        let b1 = bytes._loadByteUnchecked(offset &+ 1)
                        guard b1 >= 0x80 && b1 <= 0x8F && (bytes._loadByteUnchecked(offset &+ 2) & 0xC0) == 0x80 && (bytes._loadByteUnchecked(offset &+ 3) & 0xC0) == 0x80 else { try _throwInvalidUTF8(at: offset) }
                        offset &+= 4
                    } else {
                        try _throwInvalidUTF8(at: offset)
                    }
                }
                readOffset = offset
                try Self._throwEOF()
            }

            /// Unsigned 32-byte SIMD continuation after a non-ASCII byte (>= 0x80) was seen
            /// on pre-validated UTF-8 input (`utf8Validated == true`).
            @usableFromInline
            @inline(never)
            @_lifetime(self: copy self)
            internal mutating func _skipUTF8StringNonASCIIContinue(from start: Int) throws(JSONError) -> (byte: UInt8, isASCII: Bool) {
                let end = endOffset
                var offset = start
                #if !SERIALIZATION_SCALAR_EMBEDDED && !(hasFeature(Embedded) && !(arch(arm64) || arch(x86_64)))
                let spaces = SIMD16<UInt8>(repeating: ._space)
                let quotes = SIMD16<UInt8>(repeating: ._quote)
                let backslashes = SIMD16<UInt8>(repeating: ._backslash)

                while (end &- offset) >= 32 {
                    let v0 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: SIMD16<UInt8>.self)
                    let v1 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset &+ 16, as: SIMD16<UInt8>.self)
                    let m0 = (v0 .< spaces) .| (v0 .== quotes) .| (v0 .== backslashes)
                    let m1 = (v1 .< spaces) .| (v1 .== quotes) .| (v1 .== backslashes)
                    #if arch(x86_64)
                    let p = unsafeBitCast(m0 .| m1, to: SIMD2<UInt64>.self)
                    if _fastPath((p[0] | p[1]) == 0) {
                        offset &+= 32
                        continue
                    }
                    #else
                    if Self.simd16MaskToNibbleBitmask(m0 .| m1) == 0 {
                        offset &+= 32
                        continue
                    }
                    #endif
                    let mask0 = Self.simd16MaskToNibbleBitmask(m0)
                    let stopOffset: Int
                    if mask0 != 0 {
                        stopOffset = offset &+ (mask0.trailingZeroBitCount &>> 2)
                    } else {
                        let mask1 = Self.simd16MaskToNibbleBitmask(m1)
                        stopOffset = offset &+ 16 &+ (mask1.trailingZeroBitCount &>> 2)
                    }
                    readOffset = stopOffset
                    return (bytes._loadByteUnchecked(stopOffset), false)
                }

                if (end &- offset) >= 16 {
                    let v = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: SIMD16<UInt8>.self)
                    let m = (v .< spaces) .| (v .== quotes) .| (v .== backslashes)
                    #if arch(x86_64)
                    let p = unsafeBitCast(m, to: SIMD2<UInt64>.self)
                    if _slowPath((p[0] | p[1]) != 0) {
                        let mask = Self.simd16MaskToNibbleBitmask(m)
                        let stopOffset = offset &+ (mask.trailingZeroBitCount &>> 2)
                        readOffset = stopOffset
                        return (bytes._loadByteUnchecked(stopOffset), false)
                    }
                    #else
                    let mask = Self.simd16MaskToNibbleBitmask(m)
                    if mask != 0 {
                        let stopOffset = offset &+ (mask.trailingZeroBitCount &>> 2)
                        readOffset = stopOffset
                        return (bytes._loadByteUnchecked(stopOffset), false)
                    }
                    #endif
                    offset &+= 16
                }
                #endif

                while offset < end {
                    let b = bytes._loadByteUnchecked(offset)
                    if b == ._quote || b == ._backslash || b < ._space {
                        readOffset = offset
                        return (b, false)
                    }
                    offset &+= 1
                }
                readOffset = offset
                throw .unexpectedEndOfFile
            }

            /// Strict RFC 4648 Base64 SIMD16 decoder (matching `JSONBase64ByteIterator` semantics:
            /// `A-Za-z0-9+/`, `=` padding only at end <= 2, length % 4 == 0, no whitespace).
            /// Returns decoded byte count on success, or `-1` on invalid input (caller falls back to
            /// `JSONBase64ByteIterator` for exact diagnostic messages).
            @usableFromInline
            internal static func _decodeBase64SIMD16(
                src: UnsafePointer<UInt8>,
                count: Int,
                dst: UnsafeMutablePointer<UInt8>
            ) -> Int {
                guard (count & 3) == 0 else { return -1 }
                if count == 0 { return 0 }

                var padCount = 0
                if src[count &- 1] == UInt8(ascii: "=") {
                    padCount = 1
                    if src[count &- 2] == UInt8(ascii: "=") {
                        padCount = 2
                    }
                }

                let fullEnd = padCount == 0 ? count : (count &- 4)
                var inIdx = 0
                var outIdx = 0

                #if !SERIALIZATION_SCALAR_EMBEDDED && !(hasFeature(Embedded) && !(arch(arm64) || arch(x86_64)))
                let c65 = SIMD16<UInt8>(repeating: 65)
                let c97 = SIMD16<UInt8>(repeating: 97)
                let c48 = SIMD16<UInt8>(repeating: 48)
                let c26 = SIMD16<UInt8>(repeating: 26)
                let c10 = SIMD16<UInt8>(repeating: 10)
                let c43 = SIMD16<UInt8>(repeating: 43)
                let c47 = SIMD16<UInt8>(repeating: 47)
                let dU = SIMD16<UInt8>(repeating: 0xBF)
                let dL = SIMD16<UInt8>(repeating: 0xB9)
                let dD = SIMD16<UInt8>(repeating: 0x04)
                let dP = SIMD16<UInt8>(repeating: 0x13)
                let dS = SIMD16<UInt8>(repeating: 0x10)
                #if !arch(wasm32)
                let sh2 = SIMD4<UInt8>(repeating: 2)
                let sh4 = SIMD4<UInt8>(repeating: 4)
                let sh6 = SIMD4<UInt8>(repeating: 6)
                #endif

                while (fullEnd &- inIdx) >= 16 {
                    let v = UnsafeRawPointer(src + inIdx).loadUnaligned(as: SIMD16<UInt8>.self)
                    let u = unsafeBitCast((v &- c65) .< c26, to: SIMD16<UInt8>.self)
                    let l = unsafeBitCast((v &- c97) .< c26, to: SIMD16<UInt8>.self)
                    let d = unsafeBitCast((v &- c48) .< c10, to: SIMD16<UInt8>.self)
                    let p = unsafeBitCast(v .== c43, to: SIMD16<UInt8>.self)
                    let sl = unsafeBitCast(v .== c47, to: SIMD16<UInt8>.self)
                    let valid = unsafeBitCast(u | l | d | p | sl, to: SIMD2<UInt64>.self)
                    if _slowPath((valid[0] & valid[1]) != ~UInt64(0)) {
                        return -1
                    }
                    let delta = (u & dU) | (l & dL) | (d & dD) | (p & dP) | (sl & dS)
                    let s = v &+ delta

                    #if arch(wasm32)
                    // Wasm simd128: pack 4 groups via SIMD4<UInt32> shifts + 1 i8x16.shuffle + 2 extracts.
                    let u32 = unsafeBitCast(s, to: SIMD4<UInt32>.self)
                    let merged = ((u32 & 0x0000_003F) &<< 2)
                        | ((u32 & 0x0000_3000) &>> 12)
                        | ((u32 & 0x0000_0F00) &<< 4)
                        | ((u32 & 0x003C_0000) &>> 10)
                        | ((u32 & 0x0003_0000) &<< 6)
                        | ((u32 & 0x3F00_0000) &>> 8)
                    let packed = unsafeBitCast(merged, to: SIMD16<UInt8>.self)
                    let out = SIMD16<UInt8>(
                        packed[0], packed[1], packed[2], packed[4],
                        packed[5], packed[6], packed[8], packed[9],
                        packed[10], packed[12], packed[13], packed[14],
                        0, 0, 0, 0
                    )
                    let out64 = unsafeBitCast(out, to: SIMD2<UInt64>.self)
                    let out32 = unsafeBitCast(out, to: SIMD4<UInt32>.self)
                    UnsafeMutableRawPointer(dst + outIdx).storeBytes(of: out64[0], as: UInt64.self)
                    UnsafeMutableRawPointer(dst + outIdx + 8).storeBytes(of: out32[2], as: UInt32.self)
                    #else
                    let ac = s.evenHalf
                    let bd = s.oddHalf
                    let a = ac.evenHalf
                    let c = ac.oddHalf
                    let b = bd.evenHalf
                    let d4 = bd.oddHalf

                    let o0 = (a &<< sh2) | (b &>> sh4)
                    let o1 = (b &<< sh4) | (c &>> sh2)
                    let o2 = (c &<< sh6) | d4

                    #if _endian(little)
                    let lo8 = SIMD8<UInt8>(o0[0], o1[0], o2[0], o0[1], o1[1], o2[1], o0[2], o1[2])
                    let hi4 = SIMD4<UInt8>(o2[2], o0[3], o1[3], o2[3])
                    UnsafeMutableRawPointer(dst + outIdx).storeBytes(of: unsafeBitCast(lo8, to: UInt64.self), as: UInt64.self)
                    UnsafeMutableRawPointer(dst + outIdx + 8).storeBytes(of: unsafeBitCast(hi4, to: UInt32.self), as: UInt32.self)
                    #else
                    dst[outIdx &+ 0] = o0[0]; dst[outIdx &+ 1] = o1[0]; dst[outIdx &+ 2] = o2[0]
                    dst[outIdx &+ 3] = o0[1]; dst[outIdx &+ 4] = o1[1]; dst[outIdx &+ 5] = o2[1]
                    dst[outIdx &+ 6] = o0[2]; dst[outIdx &+ 7] = o1[2]; dst[outIdx &+ 8] = o2[2]
                    dst[outIdx &+ 9] = o0[3]; dst[outIdx &+ 10] = o1[3]; dst[outIdx &+ 11] = o2[3]
                    #endif
                    #endif

                    inIdx &+= 16
                    outIdx &+= 12
                }
                #endif

                @inline(__always)
                func decodeChar(_ ch: UInt8) -> UInt8 {
                    if ch &- 65 < 26 { return ch &- 65 }
                    if ch &- 97 < 26 { return ch &- 71 }
                    if ch &- 48 < 10 { return ch &+ 4 }
                    if ch == 43 { return 62 }
                    if ch == 47 { return 63 }
                    return 0xFF
                }

                while inIdx < fullEnd {
                    let v0 = decodeChar(src[inIdx])
                    let v1 = decodeChar(src[inIdx &+ 1])
                    let v2 = decodeChar(src[inIdx &+ 2])
                    let v3 = decodeChar(src[inIdx &+ 3])
                    if _slowPath(((v0 | v1 | v2 | v3) & 0xC0) != 0) {
                        return -1
                    }
                    dst[outIdx] = (v0 &<< 2) | (v1 &>> 4)
                    dst[outIdx &+ 1] = (v1 &<< 4) | (v2 &>> 2)
                    dst[outIdx &+ 2] = (v2 &<< 6) | v3
                    inIdx &+= 4
                    outIdx &+= 3
                }

                if padCount == 1 {
                    let v0 = decodeChar(src[inIdx])
                    let v1 = decodeChar(src[inIdx &+ 1])
                    let v2 = decodeChar(src[inIdx &+ 2])
                    if _slowPath(((v0 | v1 | v2) & 0xC0) != 0) {
                        return -1
                    }
                    dst[outIdx] = (v0 &<< 2) | (v1 &>> 4)
                    dst[outIdx &+ 1] = (v1 &<< 4) | (v2 &>> 2)
                    outIdx &+= 2
                } else if padCount == 2 {
                    let v0 = decodeChar(src[inIdx])
                    let v1 = decodeChar(src[inIdx &+ 1])
                    if _slowPath(((v0 | v1) & 0xC0) != 0) {
                        return -1
                    }
                    dst[outIdx] = (v0 &<< 2) | (v1 &>> 4)
                    outIdx &+= 1
                }

                return outIdx
            }

            @usableFromInline
            @inline(never)
            @_lifetime(self: copy self)
            internal mutating func _skipUTF8StringTrackingASCIITail(from start: Int) throws(JSONError) -> (byte: UInt8, isASCII: Bool) {
                let end = endOffset
                var offset = start
                while offset < end {
                    let b = bytes._loadByteUnchecked(offset)
                    if b == ._quote || b == ._backslash || b < ._space {
                        readOffset = offset
                        return (b, true)
                    }
                    if _slowPath(b >= 0x80) {
                        return try _skipAndValidateNonASCIIString(from: offset)
                    }
                    offset &+= 1
                }
                readOffset = offset
                throw .unexpectedEndOfFile
            }

            @_alwaysEmitIntoClient
            @inlinable
            @_lifetime(self: copy self)
            internal mutating func skipUTF8StringTillQuoteOrBackslashOrInvalidCharacter() throws(JSONError) -> UInt8 {
                return try skipUTF8StringTillQuoteOrBackslashOrInvalidCharacterTrackingASCII().byte
            }

            @inlinable
            @inline(__always)
            @_lifetime(self: copy self)
            internal mutating func skipUTF8StringTillQuoteOrBackslash() throws(JSONError) -> UInt8 {
                let end = endOffset
                let offset = readOffset
                guard _fastPath(offset < end) else {
                    throw JSONError.unexpectedEndOfFile
                }

                #if !SERIALIZATION_SCALAR_EMBEDDED && !(hasFeature(Embedded) && !(arch(arm64) || arch(x86_64)))
                if _fastPath((end &- offset) >= 16) {
                    let vFirst = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: SIMD16<UInt8>.self)
                    let mFirst = (vFirst .== SIMD16<UInt8>(repeating: ._quote))
                        .| (vFirst .== SIMD16<UInt8>(repeating: ._backslash))
                    let maskFirst = Self.simd16MaskToNibbleBitmask(mFirst)
                    if _fastPath(maskFirst != 0) {
                        let stopOffset = offset &+ (maskFirst.trailingZeroBitCount &>> 2)
                        readOffset = stopOffset
                        return bytes._loadByteUnchecked(stopOffset)
                    }
                    return try _skipUTF8StringTillQuoteOrBackslashContinue(from: offset &+ 16)
                }
                #endif

                return try _skipUTF8StringTillQuoteOrBackslashTail(from: offset)
            }

            @usableFromInline
            @_lifetime(self: copy self)
            internal mutating func _skipUTF8StringTillQuoteOrBackslashContinue(from start: Int) throws(JSONError) -> UInt8 {
                #if !SERIALIZATION_SCALAR_EMBEDDED && !(hasFeature(Embedded) && !(arch(arm64) || arch(x86_64)))
                let end = endOffset
                var offset = start
                let quotes = SIMD16<UInt8>(repeating: ._quote)
                let backslashes = SIMD16<UInt8>(repeating: ._backslash)

                while (end &- offset) >= 32 {
                    let v0 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: SIMD16<UInt8>.self)
                    let v1 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset &+ 16, as: SIMD16<UInt8>.self)
                    let m0 = (v0 .== quotes) .| (v0 .== backslashes)
                    let m1 = (v1 .== quotes) .| (v1 .== backslashes)
                    #if arch(x86_64)
                    let p = unsafeBitCast(m0 .| m1, to: SIMD2<UInt64>.self)
                    if _fastPath((p[0] | p[1]) == 0) {
                        offset &+= 32
                        continue
                    }
                    #else
                    let combined = Self.simd16MaskToNibbleBitmask(m0 .| m1)
                    if combined == 0 {
                        offset &+= 32
                        continue
                    }
                    #endif
                    let mask0 = Self.simd16MaskToNibbleBitmask(m0)
                    if mask0 != 0 {
                        let stopOffset = offset &+ (mask0.trailingZeroBitCount &>> 2)
                        readOffset = stopOffset
                        return bytes._loadByteUnchecked(stopOffset)
                    }
                    let mask1 = Self.simd16MaskToNibbleBitmask(m1)
                    let stopOffset = offset &+ 16 &+ (mask1.trailingZeroBitCount &>> 2)
                    readOffset = stopOffset
                    return bytes._loadByteUnchecked(stopOffset)
                }

                if (end &- offset) >= 16 {
                    let v = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: SIMD16<UInt8>.self)
                    let m = (v .== quotes) .| (v .== backslashes)
                    #if arch(x86_64)
                    let p = unsafeBitCast(m, to: SIMD2<UInt64>.self)
                    if _slowPath((p[0] | p[1]) != 0) {
                        let mask = Self.simd16MaskToNibbleBitmask(m)
                        let stopOffset = offset &+ (mask.trailingZeroBitCount &>> 2)
                        readOffset = stopOffset
                        return bytes._loadByteUnchecked(stopOffset)
                    }
                    #else
                    let mask = Self.simd16MaskToNibbleBitmask(m)
                    if mask != 0 {
                        let stopOffset = offset &+ (mask.trailingZeroBitCount &>> 2)
                        readOffset = stopOffset
                        return bytes._loadByteUnchecked(stopOffset)
                    }
                    #endif
                    offset &+= 16
                }

                return try _skipUTF8StringTillQuoteOrBackslashTail(from: offset)
                #else
                return try _skipUTF8StringTillQuoteOrBackslashTail(from: start)
                #endif
            }

            @usableFromInline
            @inline(never)
            @_lifetime(self: copy self)
            internal mutating func _skipUTF8StringTillQuoteOrBackslashTail(from start: Int) throws(JSONError) -> UInt8 {
                let end = endOffset
                var offset = start
                while offset < end {
                    let b = bytes._loadByteUnchecked(offset)
                    if b == ._quote || b == ._backslash {
                        readOffset = offset
                        return b
                    }
                    offset &+= 1
                }
                readOffset = offset
                throw JSONError.unexpectedEndOfFile
            }

            @inlinable
            @_lifetime(self: copy self)
            mutating func skipUTF8StringTillNextUnescapedQuote() throws(JSONError) {
                while try skipUTF8StringTillQuoteOrBackslash() == ._backslash {
                    // Non-validating fast skip: advance past `\` and its escaped byte so
                    // malformed `\u` sequences like `\u005\"` cannot swallow a following `\`
                    // and misclassify the escaped `"` as a closing quote.
                    try requireRemainingBytes(2)
                    moveReaderIndex(forwardBy: 2)
                }
            }

            /// Strictly skips string contents after opening quote through closing quote,
            /// validating control characters (< 0x20), escape sequences, and UTF-8 (in-pass via
            /// `_skipAndValidateNonASCIIString`) without heap allocations.
            @inlinable
            @_lifetime(self: copy self)
            mutating func skipStringStrict() throws(JSONError) {
                while true {
                    let (byte, _) = try skipUTF8StringTillQuoteOrBackslashOrInvalidCharacterTrackingASCII()
                    if _fastPath(byte == ._quote) {
                        moveReaderIndex(forwardBy: 1) // consume closing quote
                        return
                    } else if byte == ._backslash {
                        moveReaderIndex(forwardBy: 1) // consume backslash
                        try _validateEscapeSequence()
                    } else {
                        throw JSONError.unescapedControlCharacterInString(ascii: byte, location: .countingLinesAndColumns(upTo: readOffset, in: bytes))
                    }
                }
            }

            // MARK: - SIMD16 Structural Scanning (fastSkipValue & Strict Raw-Slice Validator)

            /// Skips a single JSON value (string, number, boolean, null, object, or array)
            /// with zero heap allocations and no recursion, validating container nesting
            /// up to `maxDepth` (clamped to 512) using a fixed stack bitset and SIMD16 structural
            /// scanning. Scalar values stay inline without stack-canary overhead; nested containers
            /// dispatch to `fastSkipContainer`.
            @_lifetime(self: copy self)
            mutating func fastSkipValue(maxDepth: Int) throws(JSONError) {
                let first = try consumeWhitespaceAndPeek()
                switch first {
                case ._quote:
                    moveReaderIndex(forwardBy: 1)
                    try skipUTF8StringTillNextUnescapedQuote()
                    moveReaderIndex(forwardBy: 1)
                    return
                case ._openbrace, ._openbracket:
                    try fastSkipContainer(openByte: first, maxDepth: maxDepth)
                    return
                case UInt8(ascii: "t"), UInt8(ascii: "f"):
                    _ = try readBool()
                    return
                case UInt8(ascii: "n"):
                    try readNull()
                    return
                case UInt8(ascii: "-"), _asciiNumbers:
                    _ = skipNumber()
                    return
                default:
                    throw _errorUnexpectedNumberChar(first, context: "while skipping JSON value", at: readOffset)
                }
            }

            /// Packs four 16-lane byte masks (64 bytes total) into a 64-bit bitmask
            /// where bit `i` (`0..<64`) is 1 iff byte `i` matched.
            /// Uses `.evenHalf` instead of `SIMD8(truncatingIfNeeded:)` so Swift 6.4.2
            /// never outlines a `bl` call inside hot loops: lowers to pure inline NEON
            /// `4 and.16b + 7 usra.8h + 3 uzp1.16b + xtn.8b + fmov` (16 instructions, zero spills).
            @inlinable
            @inline(__always)
            internal static func simd64MaskToBitmask(
                _ m0: SIMDMask<SIMD16<Int8>>,
                _ m1: SIMDMask<SIMD16<Int8>>,
                _ m2: SIMDMask<SIMD16<Int8>>,
                _ m3: SIMDMask<SIMD16<Int8>>
            ) -> UInt64 {
                #if _endian(little)
                let bitMask = unsafeBitCast(SIMD2<UInt64>(repeating: 0x8040_2010_0804_0201), to: SIMD16<UInt8>.self)
                let w0 = unsafeBitCast(unsafeBitCast(m0, to: SIMD16<UInt8>.self) & bitMask, to: SIMD8<UInt16>.self)
                let w1 = unsafeBitCast(unsafeBitCast(m1, to: SIMD16<UInt8>.self) & bitMask, to: SIMD8<UInt16>.self)
                let w2 = unsafeBitCast(unsafeBitCast(m2, to: SIMD16<UInt8>.self) & bitMask, to: SIMD8<UInt16>.self)
                let w3 = unsafeBitCast(unsafeBitCast(m3, to: SIMD16<UInt8>.self) & bitMask, to: SIMD8<UInt16>.self)
                let b0 = unsafeBitCast(w0 &+ (w0 &>> 8), to: SIMD16<UInt8>.self).evenHalf
                let b1 = unsafeBitCast(w1 &+ (w1 &>> 8), to: SIMD16<UInt8>.self).evenHalf
                let b2 = unsafeBitCast(w2 &+ (w2 &>> 8), to: SIMD16<UInt8>.self).evenHalf
                let b3 = unsafeBitCast(w3 &+ (w3 &>> 8), to: SIMD16<UInt8>.self).evenHalf
                let q0 = unsafeBitCast(SIMD16<UInt8>(lowHalf: b0, highHalf: b1), to: SIMD8<UInt16>.self)
                let q1 = unsafeBitCast(SIMD16<UInt8>(lowHalf: b2, highHalf: b3), to: SIMD8<UInt16>.self)
                let c0 = unsafeBitCast(q0 &+ (q0 &>> 8), to: SIMD16<UInt8>.self).evenHalf
                let c1 = unsafeBitCast(q1 &+ (q1 &>> 8), to: SIMD16<UInt8>.self).evenHalf
                let r = unsafeBitCast(SIMD16<UInt8>(lowHalf: c0, highHalf: c1), to: SIMD8<UInt16>.self)
                let out = unsafeBitCast(r &+ (r &>> 8), to: SIMD16<UInt8>.self).evenHalf
                return unsafeBitCast(out, to: UInt64.self)
                #else
                var result: UInt64 = 0
                for i in 0..<16 { if m0[i] { result |= UInt64(1) &<< i } }
                for i in 0..<16 { if m1[i] { result |= UInt64(1) &<< (i &+ 16) } }
                for i in 0..<16 { if m2[i] { result |= UInt64(1) &<< (i &+ 32) } }
                for i in 0..<16 { if m3[i] { result |= UInt64(1) &<< (i &+ 48) } }
                return result
                #endif
            }

            /// Packs a single 16-lane byte mask into bits `0..<16` of a `UInt64`
            /// (with upper 48 bits guaranteed zero), avoiding any outlined helper calls.
            @inlinable
            @inline(__always)
            internal static func simd16MaskToBitmask(_ m: SIMDMask<SIMD16<Int8>>) -> UInt64 {
                #if _endian(little)
                let bitMask = unsafeBitCast(SIMD2<UInt64>(repeating: 0x8040_2010_0804_0201), to: SIMD16<UInt8>.self)
                let lanes = unsafeBitCast(unsafeBitCast(m, to: SIMD16<UInt8>.self) & bitMask, to: SIMD2<UInt64>.self)
                let mul: UInt64 = 0x0101_0101_0101_0101
                let lo = (lanes[0] &* mul) &>> 56
                let hi = ((lanes[1] &* mul) &>> 56) &<< 8
                return lo | hi
                #else
                var result: UInt64 = 0
                for i in 0..<16 { if m[i] { result |= UInt64(1) &<< i } }
                return result
                #endif
            }

            /// Computes the 64-bit prefix-XOR string-interior mask for a 64-byte chunk.
            /// Given `unescapedQuotes` (1-bits at unescaped `"` bytes) and `prevInString`
            /// (`0` if entering outside a string, `~0` if entering inside a string),
            /// returns a mask whose bit `i` is `1` for opening `"` and interior bytes,
            /// and `0` for closing `"` and bytes outside strings.
            @inlinable
            @inline(__always)
            internal static func prefixXorInString(_ unescapedQuotes: UInt64, prevInString: UInt64) -> UInt64 {
                var m = unescapedQuotes
                m ^= m &<< 1
                m ^= m &<< 2
                m ^= m &<< 4
                m ^= m &<< 8
                m ^= m &<< 16
                m ^= m &<< 32
                return m ^ prevInString
            }

            /// Computes the 16-bit prefix-XOR string-interior mask (in bits `0..<16`, upper bits 0)
            /// for a 16-byte chunk.
            @inlinable
            @inline(__always)
            internal static func prefixXorInString16(_ unescapedQuotes: UInt64, prevInString: UInt64) -> UInt64 {
                var m = unescapedQuotes
                m ^= m &<< 1
                m ^= m &<< 2
                m ^= m &<< 4
                m ^= m &<< 8
                return (m ^ prevInString) & 0xFFFF
            }

            /// Computes which byte positions in a 64-byte chunk are escaped by an immediately
            /// preceding odd run of backslashes (using 2-byte `\` escape rules), carrying
            /// `prevEscaped` (`0` or `1`) across chunk boundaries.
            @inlinable
            @inline(__always)
            internal static func computeEscapedMask(
                backslashes bsMask: UInt64,
                prevEscaped: UInt64
            ) -> (escaped: UInt64, nextPrevEscaped: UInt64) {
                let evenBits: UInt64 = 0x5555_5555_5555_5555
                let bsEff = bsMask & ~prevEscaped
                let starts = bsEff & ~(bsEff &<< 1)
                let evenSum = bsEff &+ (starts & evenBits)
                let evenSpan = evenSum ^ bsEff
                let followsEff = (bsEff &<< 1) | prevEscaped
                let escaped = followsEff & (evenSpan ^ evenBits)
                let nextPrevEscaped = (bsEff & ~escaped) &>> 63
                return (escaped, nextPrevEscaped)
            }

            /// Computes which byte positions in a 16-byte chunk (bits `0..<16`, upper bits 0)
            /// are escaped by an immediately preceding odd run of backslashes, carrying
            /// `prevEscaped` (`0` or `1`) across chunk boundaries.
            @inlinable
            @inline(__always)
            internal static func computeEscapedMask16(
                backslashes bsMask: UInt64,
                prevEscaped: UInt64
            ) -> (escaped: UInt64, nextPrevEscaped: UInt64) {
                let evenBits: UInt64 = 0x5555_5555_5555_5555
                let bsEff = bsMask & ~prevEscaped
                let starts = bsEff & ~(bsEff &<< 1)
                let evenSum = bsEff &+ (starts & evenBits)
                let evenSpan = evenSum ^ bsEff
                let followsEff = ((bsEff &<< 1) | prevEscaped) & 0xFFFF
                let escaped = followsEff & (evenSpan ^ evenBits)
                let nextPrevEscaped = (bsEff & ~escaped) &>> 15
                return (escaped, nextPrevEscaped)
            }

            @usableFromInline
            @inline(never)
            @_lifetime(self: copy self)
            internal mutating func fastSkipContainer(openByte: UInt8, maxDepth: Int) throws(JSONError) {
                guard _fastPath(maxDepth > 0) else {
                    throw JSONError.tooManyNestedArraysOrDictionaries(location: sourceLocation)
                }
                assert(openByte == ._openbrace || openByte == ._openbracket)
                let end = endOffset
                var offset = readOffset &+ 1

                // Fast path for empty containers (`{}` / `[]`): '{'+2 == '}', '['+2 == ']'.
                if _fastPath(offset < end), bytes._loadByteUnchecked(offset) == (openByte &+ 2) {
                    readOffset = offset &+ 1
                    return
                }

                let limit = min(maxDepth, 512)
                // 512-bit stack bitset: bit = 1 for '{', bit = 0 for '['.
                var kindBits = InlineArray<8, UInt64>(repeating: 0)
                #if !SERIALIZATION_SCALAR_EMBEDDED && !(hasFeature(Embedded) && !(arch(arm64) || arch(x86_64)))
                var depth = 1
                if openByte == ._openbrace {
                    kindBits[0] = 1
                }

                // Cross-block string/escape carry state:
                // - `prevInString` is `0` outside a string or `~0` inside a string.
                // - `prevEscaped` is `0` or `1`; invariant: `prevEscaped == 1 => prevInString == ~0`.
                var prevInString: UInt64 = 0
                var prevEscaped: UInt64 = 0

                let vQuote = SIMD16<UInt8>(repeating: ._quote)
                let vBackslash = SIMD16<UInt8>(repeating: ._backslash)
                let vOr20 = SIMD16<UInt8>(repeating: 0x20)
                let vOpen = SIMD16<UInt8>(repeating: 0x7B)
                let vClose = SIMD16<UInt8>(repeating: 0x7D)

                // Branchless 64-byte SIMD chunk loop: skips over quotes, strings, and escaped
                // characters without exiting the SIMD loop on every `"`.
                while (end &- offset) >= 64 {
                    let v0 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: SIMD16<UInt8>.self)
                    let v1 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset &+ 16, as: SIMD16<UInt8>.self)
                    let v2 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset &+ 32, as: SIMD16<UInt8>.self)
                    let v3 = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset &+ 48, as: SIMD16<UInt8>.self)

                    let mQ0 = v0 .== vQuote
                    let mQ1 = v1 .== vQuote
                    let mQ2 = v2 .== vQuote
                    let mQ3 = v3 .== vQuote

                    let mBS0 = v0 .== vBackslash
                    let mBS1 = v1 .== vBackslash
                    let mBS2 = v2 .== vBackslash
                    let mBS3 = v3 .== vBackslash

                    let c0 = v0 | vOr20
                    let c1 = v1 | vOr20
                    let c2 = v2 | vOr20
                    let c3 = v3 | vOr20
                    let mB0 = (c0 .== vOpen) .| (c0 .== vClose)
                    let mB1 = (c1 .== vOpen) .| (c1 .== vClose)
                    let mB2 = (c2 .== vOpen) .| (c2 .== vClose)
                    let mB3 = (c3 .== vOpen) .| (c3 .== vClose)

                    let qMask = Self.simd64MaskToBitmask(mQ0, mQ1, mQ2, mQ3)
                    let anyBS = unsafeBitCast((mBS0 .| mBS1) .| (mBS2 .| mBS3), to: SIMD2<UInt64>.self)

                    let stringMask: UInt64
                    let nextPrevInString: UInt64
                    let nextPrevEscaped: UInt64

                    if _fastPath(((anyBS[0] | anyBS[1]) | prevEscaped) == 0) {
                        stringMask = Self.prefixXorInString(qMask, prevInString: prevInString)
                        nextPrevInString = UInt64(bitPattern: Int64(bitPattern: stringMask) &>> 63)
                        nextPrevEscaped = 0
                    } else {
                        let bsMask = Self.simd64MaskToBitmask(mBS0, mBS1, mBS2, mBS3)
                        let (escaped, nextEsc) = Self.computeEscapedMask(backslashes: bsMask, prevEscaped: prevEscaped)
                        let unescapedQuotes = qMask & ~escaped
                        let candidateStringMask = Self.prefixXorInString(unescapedQuotes, prevInString: prevInString)
                        // Guard: if any backslash occurred outside a string (malformed JSON such as `{\"a\":1}`),
                        // fall back to sequential scanning for this 64-byte chunk so `\` outside a string
                        // cannot falsely escape a following `"`.
                        if _slowPath((bsMask & ~candidateStringMask) != 0) {
                            let res = try _fastSkipContainerScalarRange(
                                startOffset: offset,
                                scanEnd: offset &+ 64,
                                initialDepth: depth,
                                limit: limit,
                                kindBits: &kindBits,
                                initialPrevInString: prevInString,
                                initialPrevEscaped: prevEscaped
                            )
                            if res.finished {
                                return
                            }
                            offset = res.offset
                            depth = res.depth
                            prevInString = res.prevInString
                            prevEscaped = res.prevEscaped
                            continue
                        }
                        stringMask = candidateStringMask
                        nextPrevInString = UInt64(bitPattern: Int64(bitPattern: stringMask) &>> 63)
                        nextPrevEscaped = nextEsc
                    }

                    let braceMask = Self.simd64MaskToBitmask(mB0, mB1, mB2, mB3)
                    var structMask = braceMask & ~stringMask

                    while structMask != 0 {
                        let tz = structMask.trailingZeroBitCount
                        structMask &= structMask &- 1
                        let pos = offset &+ tz
                        let b = bytes._loadByteUnchecked(pos)
                        if b == ._openbrace {
                            guard _fastPath(depth < limit) else {
                                readOffset = pos
                                throw JSONError.tooManyNestedArraysOrDictionaries(location: sourceLocation)
                            }
                            kindBits[depth &>> 6] |= (UInt64(1) &<< (depth & 63))
                            depth &+= 1
                        } else if b == ._openbracket {
                            guard _fastPath(depth < limit) else {
                                readOffset = pos
                                throw JSONError.tooManyNestedArraysOrDictionaries(location: sourceLocation)
                            }
                            kindBits[depth &>> 6] &= ~(UInt64(1) &<< (depth & 63))
                            depth &+= 1
                        } else if b == ._closebrace {
                            depth &-= 1
                            guard _fastPath((kindBits[depth &>> 6] & (UInt64(1) &<< (depth & 63))) != 0) else {
                                readOffset = pos
                                throw JSONError.unexpectedCharacter(context: "mismatched closing brace", ascii: b, location: sourceLocation)
                            }
                            if depth == 0 {
                                readOffset = pos &+ 1
                                return
                            }
                        } else {
                            // Only '{', '[', '}', ']' match braceMask.
                            depth &-= 1
                            guard _fastPath((kindBits[depth &>> 6] & (UInt64(1) &<< (depth & 63))) == 0) else {
                                readOffset = pos
                                throw JSONError.unexpectedCharacter(context: "mismatched closing bracket", ascii: b, location: sourceLocation)
                            }
                            if depth == 0 {
                                readOffset = pos &+ 1
                                return
                            }
                        }
                    }

                    prevInString = nextPrevInString
                    prevEscaped = nextPrevEscaped
                    offset &+= 64
                }

                // Branchless 16-byte SIMD chunk loop for both small containers (< 64 bytes on entry)
                // and the < 64-byte tail following the 64-byte main loop.
                while (end &- offset) >= 16 {
                    let v = bytes.unsafeLoadUnaligned(fromUncheckedByteOffset: offset, as: SIMD16<UInt8>.self)
                    let mQ = v .== vQuote
                    let mBS = v .== vBackslash
                    let c = v | vOr20
                    let mB = (c .== vOpen) .| (c .== vClose)

                    let qMask = Self.simd16MaskToBitmask(mQ)
                    let anyBS = unsafeBitCast(mBS, to: SIMD2<UInt64>.self)

                    let stringMask: UInt64
                    let nextPrevInString: UInt64
                    let nextPrevEscaped: UInt64

                    if _fastPath(((anyBS[0] | anyBS[1]) | prevEscaped) == 0) {
                        stringMask = Self.prefixXorInString16(qMask, prevInString: prevInString)
                        nextPrevInString = 0 &- (stringMask &>> 15)
                        nextPrevEscaped = 0
                    } else {
                        let bsMask = Self.simd16MaskToBitmask(mBS)
                        let (escaped, nextEsc) = Self.computeEscapedMask16(backslashes: bsMask, prevEscaped: prevEscaped)
                        let unescapedQuotes = qMask & ~escaped
                        let candidateStringMask = Self.prefixXorInString16(unescapedQuotes, prevInString: prevInString)
                        if _slowPath((bsMask & ~candidateStringMask) != 0) {
                            let res = try _fastSkipContainerScalarRange(
                                startOffset: offset,
                                scanEnd: offset &+ 16,
                                initialDepth: depth,
                                limit: limit,
                                kindBits: &kindBits,
                                initialPrevInString: prevInString,
                                initialPrevEscaped: prevEscaped
                            )
                            if res.finished {
                                return
                            }
                            offset = res.offset
                            depth = res.depth
                            prevInString = res.prevInString
                            prevEscaped = res.prevEscaped
                            continue
                        }
                        stringMask = candidateStringMask
                        nextPrevInString = 0 &- (stringMask &>> 15)
                        nextPrevEscaped = nextEsc
                    }

                    let braceMask = Self.simd16MaskToBitmask(mB)
                    var structMask = braceMask & ~stringMask

                    while structMask != 0 {
                        let tz = structMask.trailingZeroBitCount
                        structMask &= structMask &- 1
                        let pos = offset &+ tz
                        let b = bytes._loadByteUnchecked(pos)
                        if b == ._openbrace {
                            guard _fastPath(depth < limit) else {
                                readOffset = pos
                                throw JSONError.tooManyNestedArraysOrDictionaries(location: sourceLocation)
                            }
                            kindBits[depth &>> 6] |= (UInt64(1) &<< (depth & 63))
                            depth &+= 1
                        } else if b == ._openbracket {
                            guard _fastPath(depth < limit) else {
                                readOffset = pos
                                throw JSONError.tooManyNestedArraysOrDictionaries(location: sourceLocation)
                            }
                            kindBits[depth &>> 6] &= ~(UInt64(1) &<< (depth & 63))
                            depth &+= 1
                        } else if b == ._closebrace {
                            depth &-= 1
                            guard _fastPath((kindBits[depth &>> 6] & (UInt64(1) &<< (depth & 63))) != 0) else {
                                readOffset = pos
                                throw JSONError.unexpectedCharacter(context: "mismatched closing brace", ascii: b, location: sourceLocation)
                            }
                            if depth == 0 {
                                readOffset = pos &+ 1
                                return
                            }
                        } else {
                            // Only '{', '[', '}', ']' match braceMask.
                            depth &-= 1
                            guard _fastPath((kindBits[depth &>> 6] & (UInt64(1) &<< (depth & 63))) == 0) else {
                                readOffset = pos
                                throw JSONError.unexpectedCharacter(context: "mismatched closing bracket", ascii: b, location: sourceLocation)
                            }
                            if depth == 0 {
                                readOffset = pos &+ 1
                                return
                            }
                        }
                    }

                    prevInString = nextPrevInString
                    prevEscaped = nextPrevEscaped
                    offset &+= 16
                }

                // Remaining < 16 bytes scalar tail.
                if offset < end {
                    let res = try _fastSkipContainerScalarRange(
                        startOffset: offset,
                        scanEnd: end,
                        initialDepth: depth,
                        limit: limit,
                        kindBits: &kindBits,
                        initialPrevInString: prevInString,
                        initialPrevEscaped: prevEscaped
                    )
                    if res.finished {
                        return
                    }
                }
                #else
                if openByte == ._openbrace {
                    kindBits[0] = 1
                }
                if offset < end {
                    let res = try _fastSkipContainerScalarRange(
                        startOffset: offset,
                        scanEnd: end,
                        initialDepth: 1,
                        limit: limit,
                        kindBits: &kindBits,
                        initialPrevInString: 0,
                        initialPrevEscaped: 0
                    )
                    if res.finished {
                        return
                    }
                }
                #endif

                readOffset = end
                throw JSONError.unexpectedEndOfFile
            }

            @usableFromInline
            @frozen
            internal struct _ScalarSkipResult {
                @usableFromInline var finished: Bool
                @usableFromInline var offset: Int
                @usableFromInline var depth: Int
                @usableFromInline var prevInString: UInt64
                @usableFromInline var prevEscaped: UInt64
                @inlinable init(finished: Bool, offset: Int, depth: Int, prevInString: UInt64, prevEscaped: UInt64) {
                    self.finished = finished
                    self.offset = offset
                    self.depth = depth
                    self.prevInString = prevInString
                    self.prevEscaped = prevEscaped
                }
            }

            /// Outlined sequential byte-by-byte scanner for the `< 16`-byte tail and the rare
            /// malformed bare-backslash-outside-string fallback. Taking state by value keeps
            /// `offset`, `depth`, `prevInString`, and `prevEscaped` in CPU registers inside
            /// `fastSkipContainer`'s hot 64-byte and 16-byte SIMD loops.
            @usableFromInline
            @inline(never)
            @_optimize(size)
            @_lifetime(self: copy self)
            internal mutating func _fastSkipContainerScalarRange(
                startOffset: Int,
                scanEnd: Int,
                initialDepth: Int,
                limit: Int,
                kindBits: inout InlineArray<8, UInt64>,
                initialPrevInString: UInt64,
                initialPrevEscaped: UInt64
            ) throws(JSONError) -> _ScalarSkipResult {
                var inString = initialPrevInString != 0
                var escaped = initialPrevEscaped != 0
                var cur = startOffset
                var depth = initialDepth
                while cur < scanEnd {
                    let b = bytes._loadByteUnchecked(cur)
                    if inString {
                        if escaped {
                            escaped = false
                        } else if b == ._backslash {
                            escaped = true
                        } else if b == ._quote {
                            inString = false
                        }
                        cur &+= 1
                    } else {
                        switch b {
                        case ._quote:
                            inString = true
                            cur &+= 1
                        case ._openbrace:
                            guard _fastPath(depth < limit) else {
                                readOffset = cur
                                throw JSONError.tooManyNestedArraysOrDictionaries(location: sourceLocation)
                            }
                            kindBits[depth &>> 6] |= (UInt64(1) &<< (depth & 63))
                            depth &+= 1
                            cur &+= 1
                        case ._openbracket:
                            guard _fastPath(depth < limit) else {
                                readOffset = cur
                                throw JSONError.tooManyNestedArraysOrDictionaries(location: sourceLocation)
                            }
                            kindBits[depth &>> 6] &= ~(UInt64(1) &<< (depth & 63))
                            depth &+= 1
                            cur &+= 1
                        case ._closebrace:
                            depth &-= 1
                            guard _fastPath((kindBits[depth &>> 6] & (UInt64(1) &<< (depth & 63))) != 0) else {
                                readOffset = cur
                                throw JSONError.unexpectedCharacter(context: "mismatched closing brace", ascii: b, location: sourceLocation)
                            }
                            cur &+= 1
                            if depth == 0 {
                                readOffset = cur
                                return _ScalarSkipResult(finished: true, offset: cur, depth: 0, prevInString: 0, prevEscaped: 0)
                            }
                        case ._closebracket:
                            depth &-= 1
                            guard _fastPath((kindBits[depth &>> 6] & (UInt64(1) &<< (depth & 63))) == 0) else {
                                readOffset = cur
                                throw JSONError.unexpectedCharacter(context: "mismatched closing bracket", ascii: b, location: sourceLocation)
                            }
                            cur &+= 1
                            if depth == 0 {
                                readOffset = cur
                                return _ScalarSkipResult(finished: true, offset: cur, depth: 0, prevInString: 0, prevEscaped: 0)
                            }
                        default:
                            cur &+= 1
                        }
                    }
                }
                return _ScalarSkipResult(
                    finished: false,
                    offset: cur,
                    depth: depth,
                    prevInString: inString ? ~UInt64(0) : 0,
                    prevEscaped: escaped ? 1 : 0
                )
            }

            /// Strictly validates and skips a single JSON value with zero heap allocations and no recursion,
            /// using a 512-bit stack bitset and SIMD16 string/whitespace scanning.
            @discardableResult
            @inlinable
            @inline(__always)
            @_lifetime(self: copy self)
            mutating func validateAndSkipValue(maxDepth: Int, allowTrailingCommas: Bool) throws(JSONError) -> Bool {
                try _validateAndSkip(midObject: false, maxDepth: maxDepth, allowTrailingCommas: allowTrailingCommas)
            }

            /// Strictly validates and skips the remainder of an already-opened JSON object
            /// (`midContainer == true`), leaving `readOffset` positioned AT the closing `}`
            /// (NOT past it) so the enclosing `DictionaryDecoder._finish()` consumes `}` cleanly.
            @discardableResult
            @inlinable
            @inline(__always)
            @_lifetime(self: copy self)
            mutating func validateAndSkipRestOfObjectLeavingCloseBrace(maxDepth: Int, allowTrailingCommas: Bool) throws(JSONError) -> Bool {
                try _validateAndSkip(midObject: true, maxDepth: maxDepth, allowTrailingCommas: allowTrailingCommas)
            }

            /// Unified iterative strict JSON value / mid-object validator and skipper.
            /// Outlined so callers (`skipValue`, `withRawJSONBytes`, `encodeValidatedRawJSON`, `decodingError`)
            /// share a single compiled state machine.
            @discardableResult
            @usableFromInline
            @inline(never)
            #if hasFeature(Embedded)
            @_optimize(size)
            #endif
            @_lifetime(self: copy self)
            internal mutating func _validateAndSkip(midObject: Bool, maxDepth: Int, allowTrailingCommas: Bool) throws(JSONError) -> Bool {
                var kindBits = InlineArray<8, UInt64>(repeating: 0)
                let limit: Int
                var depth: Int

                if midObject {
                    let first = try consumeWhitespaceAndPeek()
                    if first == ._closebrace {
                        return true
                    }
                    limit = min(max(maxDepth, 1), 512)
                    kindBits[0] = 1
                    depth = 1
                    guard first == ._quote else {
                        throw JSONError.unexpectedCharacter(context: "at beginning of object key", ascii: first, location: sourceLocation)
                    }
                    moveReaderIndex(forwardBy: 1)
                    try skipStringStrict()
                    let firstColon = try consumeWhitespaceAndPeek()
                    try expectObjectKeyValueColon(firstColon)
                    moveReaderIndex(forwardBy: 1)
                } else {
                    limit = min(max(maxDepth, 0), 512)
                    depth = 0
                }

                mainLoop: while true {
                    let byte = try consumeWhitespaceAndPeek()
                    switch byte {
                    case ._quote:
                        moveReaderIndex(forwardBy: 1)
                        try skipStringStrict()
                    case ._openbrace:
                        guard depth < limit else {
                            throw JSONError.tooManyNestedArraysOrDictionaries(location: sourceLocation)
                        }
                        let word = depth &>> 6
                        let mask: UInt64 = 1 &<< (depth & 63)
                        kindBits[word] |= mask
                        depth &+= 1
                        moveReaderIndex(forwardBy: 1)

                        let next = try consumeWhitespaceAndPeek()
                        if next == ._closebrace {
                            moveReaderIndex(forwardBy: 1)
                            depth &-= 1
                        } else {
                            guard next == ._quote else {
                                throw JSONError.unexpectedCharacter(context: "at beginning of object key", ascii: next, location: sourceLocation)
                            }
                            moveReaderIndex(forwardBy: 1)
                            try skipStringStrict()
                            let colon = try consumeWhitespaceAndPeek()
                            try expectObjectKeyValueColon(colon)
                            moveReaderIndex(forwardBy: 1)
                            continue mainLoop
                        }
                    case ._openbracket:
                        guard depth < limit else {
                            throw JSONError.tooManyNestedArraysOrDictionaries(location: sourceLocation)
                        }
                        let word = depth &>> 6
                        let mask: UInt64 = 1 &<< (depth & 63)
                        kindBits[word] &= ~mask
                        depth &+= 1
                        moveReaderIndex(forwardBy: 1)

                        let next = try consumeWhitespaceAndPeek()
                        if next == ._closebracket {
                            moveReaderIndex(forwardBy: 1)
                            depth &-= 1
                        } else {
                            continue mainLoop
                        }
                    case UInt8(ascii: "t"), UInt8(ascii: "f"):
                        _ = try readBool()
                    case UInt8(ascii: "n"):
                        try readNull()
                    case ._minus, _asciiNumbers:
                        try validateAndSkipNumber()
                    default:
                        throw JSONError.unexpectedCharacter(context: "while scanning JSON value", ascii: byte, location: sourceLocation)
                    }

                    while depth > 0 {
                        let sep = try consumeWhitespaceAndPeek()
                        let parentIdx = depth &- 1
                        let isObject = (kindBits[parentIdx &>> 6] & (1 &<< (parentIdx & 63))) != 0
                        if isObject {
                            if sep == ._comma {
                                moveReaderIndex(forwardBy: 1)
                                let keyStart = try consumeWhitespaceAndPeek()
                                if keyStart == ._closebrace {
                                    guard allowTrailingCommas else {
                                        throw JSONError.unexpectedCharacter(context: "trailing comma in object", ascii: keyStart, location: sourceLocation)
                                    }
                                    if midObject && depth == 1 {
                                        return true
                                    }
                                    moveReaderIndex(forwardBy: 1)
                                    depth &-= 1
                                    continue
                                }
                                guard keyStart == ._quote else {
                                    throw JSONError.unexpectedCharacter(context: "at beginning of object key", ascii: keyStart, location: sourceLocation)
                                }
                                moveReaderIndex(forwardBy: 1)
                                try skipStringStrict()
                                let colon = try consumeWhitespaceAndPeek()
                                try expectObjectKeyValueColon(colon)
                                moveReaderIndex(forwardBy: 1)
                                continue mainLoop
                            } else if sep == ._closebrace {
                                if midObject && depth == 1 {
                                    return true
                                }
                                moveReaderIndex(forwardBy: 1)
                                depth &-= 1
                            } else {
                                throw JSONError.unexpectedCharacter(context: "in object", ascii: sep, location: sourceLocation)
                            }
                        } else {
                            if sep == ._comma {
                                moveReaderIndex(forwardBy: 1)
                                let elemStart = try consumeWhitespaceAndPeek()
                                if elemStart == ._closebracket {
                                    guard allowTrailingCommas else {
                                        throw JSONError.unexpectedCharacter(context: "trailing comma in array", ascii: elemStart, location: sourceLocation)
                                    }
                                    moveReaderIndex(forwardBy: 1)
                                    depth &-= 1
                                    continue
                                }
                                continue mainLoop
                            } else if sep == ._closebracket {
                                moveReaderIndex(forwardBy: 1)
                                depth &-= 1
                            } else {
                                throw JSONError.unexpectedCharacter(context: "in array", ascii: sep, location: sourceLocation)
                            }
                        }
                    }

                    return true
                }
            }
        }

    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension JSONParserDecoder.ParserState.DocumentReader {
    @inlinable
    @inline(__always)
    func expectBeginningOfObject(_ ascii: UInt8) throws(JSONError) {
        guard _fastPath(ascii == ._openbrace) else {
            try _throwUnexpectedCharacter(context: "at beginning of object", ascii: ascii)
        }
    }
    
    // Returns false if end of object is found
    @discardableResult
    @inlinable
    @inline(__always)
    func expectBeginningOfObjectKey(_ ascii: UInt8, orEndOfObjectAfterTrailingQuote allowEndOfObject: Bool = false) throws(JSONError) -> Bool {
        if _fastPath(ascii == ._quote) {
            return true
        }
        if allowEndOfObject && ascii == ._closebrace {
            return false
        }
        try _throwUnexpectedCharacter(context: "at beginning of object key", ascii: ascii)
    }
    
    @inlinable
    @inline(__always)
    func expectObjectKeyValueColon(_ ascii: UInt8) throws(JSONError) {
        guard _fastPath(ascii == ._colon) else {
            try _throwUnexpectedCharacter(context: "in between object key and value", ascii: ascii)
        }
    }
    
    @inlinable
    @inline(__always)
    func expectBeginningOfArray(_ ascii: UInt8) throws(JSONError) {
        guard _fastPath(ascii == ._openbracket) else {
            try _throwUnexpectedCharacter(context: "at beginning of array", ascii: ascii)
        }
    }
    
    @inlinable
    @inline(__always)
    func expectArrayComma(_ ascii: UInt8) throws(JSONError) {
        guard _fastPath(ascii == ._comma) else {
            try _throwUnexpectedCharacter(context: "in between array values", ascii: ascii)
        }
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension JSONParserDecoder.ParserState {
    @usableFromInline
    @inline(never)
    @_optimize(size)
    func decodingError(expectedTypeDescription: String) -> CodingError.Decoding {
        var reader = self.reader
        do throws(JSONError) {
            let byte = try reader.consumeWhitespaceAndPeek()
            let actualValueDescription: String
            switch byte {
            case ._quote:
                actualValueDescription = "string"
            case ._openbrace:
                actualValueDescription = "object"
            case ._openbracket:
                actualValueDescription = "array"
            case UInt8(ascii: "t"), UInt8(ascii: "f"):
                actualValueDescription = "boolean"
            case UInt8(ascii: "n"):
                actualValueDescription = "null"
            case ._minus, _asciiNumbers:
                actualValueDescription = "number"
            default:
                throw JSONError.unexpectedCharacter(ascii: byte, location: reader.sourceLocation)
            }

            let remainingDepth = max(0, self.maximumDepth - self.depth)
            try reader.validateAndSkipValue(
                maxDepth: remainingDepth,
                allowTrailingCommas: true
            )
            return CodingError.typeMismatch(
                expectedTypeDescription: expectedTypeDescription,
                actualValueDescription: actualValueDescription,
                at: self.codingPath
            )
        } catch {
            return error.at(self.codingPath)
        }
    }
}
