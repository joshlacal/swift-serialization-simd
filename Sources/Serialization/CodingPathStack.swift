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

// MARK: - Shared Decoder CodingPath Stack (Zero-Closure Container Frames)

/// Flat 16-byte coding-path entry shared by `JSONParserDecoder` and `CBORParserDecoder`.
/// - Root sentinel (index 0): `keyStart == -2`
/// - Empty dictionary (before first key): `keyStart == -3`
/// - Array: `keyStart == -1`, `keyEndOrIndex == currentIndex` (`-1` before first element)
/// - Dictionary with key: `keyStart >= 0`, `keyEndOrIndex == keyEnd` (byte offsets into `reader.bytes`)
@usableFromInline
@frozen
internal struct _DecoderCodingPathEntry {
    @usableFromInline var keyStart: Int
    @usableFromInline var keyEndOrIndex: Int

    @inlinable
    @inline(__always)
    init(keyStart: Int, keyEndOrIndex: Int) {
        self.keyStart = keyStart
        self.keyEndOrIndex = keyEndOrIndex
    }

    @inlinable
    @inline(__always)
    static var root: Self { Self(keyStart: -2, keyEndOrIndex: -1) }

    @inlinable
    @inline(__always)
    static var emptyDictionary: Self { Self(keyStart: -3, keyEndOrIndex: 0) }

    @inlinable
    @inline(__always)
    static var emptyArray: Self { Self(keyStart: -1, keyEndOrIndex: -1) }
}

@usableFromInline
@frozen
internal struct _DecoderCodingPathStorage {
    @usableFromInline var entries: UnsafeMutablePointer<_DecoderCodingPathEntry>
    @usableFromInline var count: Int
    @usableFromInline var capacity: Int
    @usableFromInline var inUse: Bool

    @usableFromInline
    @inline(never)
    @_optimize(size)
    static func _allocateNew(capacity: Int) -> UnsafeMutablePointer<_DecoderCodingPathStorage> {
        let entries = UnsafeMutablePointer<_DecoderCodingPathEntry>.allocate(capacity: capacity)
        entries[0] = .root
        let ptr = UnsafeMutablePointer<_DecoderCodingPathStorage>.allocate(capacity: 1)
        ptr.initialize(to: _DecoderCodingPathStorage(
            entries: entries,
            count: 1,
            capacity: capacity,
            inUse: true
        ))
        return ptr
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    static func _grow(_ storage: UnsafeMutablePointer<_DecoderCodingPathStorage>) {
        let oldCap = storage.pointee.capacity
        let newCap = Swift.max(oldCap &* 2, 32)
        let newEntries = UnsafeMutablePointer<_DecoderCodingPathEntry>.allocate(capacity: newCap)
        newEntries.initialize(from: storage.pointee.entries, count: storage.pointee.count)
        storage.pointee.entries.deallocate()
        storage.pointee.entries = newEntries
        storage.pointee.capacity = newCap
    }

    @inlinable
    @inline(__always)
    static func pushDictionary(_ storage: UnsafeMutablePointer<_DecoderCodingPathStorage>) -> Int {
        let idx = storage.pointee.count
        if _slowPath(idx >= storage.pointee.capacity) {
            _grow(storage)
        }
        storage.pointee.entries[idx] = .emptyDictionary
        storage.pointee.count = idx &+ 1
        return idx
    }

    @inlinable
    @inline(__always)
    static func pushArray(_ storage: UnsafeMutablePointer<_DecoderCodingPathStorage>) -> Int {
        let idx = storage.pointee.count
        if _slowPath(idx >= storage.pointee.capacity) {
            _grow(storage)
        }
        storage.pointee.entries[idx] = .emptyArray
        storage.pointee.count = idx &+ 1
        return idx
    }
}

#if !hasFeature(Embedded) && (canImport(Darwin) || canImport(Glibc) || canImport(Bionic) || canImport(Musl))
#if canImport(Darwin)
private func _destroyDecoderCodingPathTLS(_ raw: UnsafeMutableRawPointer) {
    let ptr = raw.assumingMemoryBound(to: _DecoderCodingPathStorage.self)
    ptr.pointee.entries.deallocate()
    ptr.deallocate()
}
#else
private func _destroyDecoderCodingPathTLS(_ raw: UnsafeMutableRawPointer?) {
    guard let raw else { return }
    let ptr = raw.assumingMemoryBound(to: _DecoderCodingPathStorage.self)
    ptr.pointee.entries.deallocate()
    ptr.deallocate()
}
#endif

private let _decoderCodingPathTLSKey: pthread_key_t = {
    var key = pthread_key_t()
    _ = pthread_key_create(&key, _destroyDecoderCodingPathTLS)
    return key
}()
#endif

/// RAII owner of a `_DecoderCodingPathStorage` across one top-level decode operation.
/// Reuses a zero-allocation thread-local slab on POSIX platforms and transparently allocates
/// a temporary slab on re-entrant decodes or Embedded Swift.
@usableFromInline
@frozen
internal struct _DecoderCodingPathOwner: ~Copyable {
    @usableFromInline let ptr: UnsafeMutablePointer<_DecoderCodingPathStorage>
    @usableFromInline let isTemporary: Bool

    @usableFromInline
    @inline(__always)
    init(ptr: UnsafeMutablePointer<_DecoderCodingPathStorage>, isTemporary: Bool) {
        self.ptr = ptr
        self.isTemporary = isTemporary
    }

    @usableFromInline
    @inline(never)
    static func acquire() -> _DecoderCodingPathOwner {
        #if !hasFeature(Embedded) && (canImport(Darwin) || canImport(Glibc) || canImport(Bionic) || canImport(Musl))
        let key = _decoderCodingPathTLSKey
        if let raw = pthread_getspecific(key) {
            let storage = raw.assumingMemoryBound(to: _DecoderCodingPathStorage.self)
            if _fastPath(!storage.pointee.inUse) {
                storage.pointee.inUse = true
                storage.pointee.count = 1
                storage.pointee.entries[0] = .root
                return _DecoderCodingPathOwner(ptr: storage, isTemporary: false)
            }
            return _DecoderCodingPathOwner(
                ptr: _DecoderCodingPathStorage._allocateNew(capacity: 32),
                isTemporary: true
            )
        }
        let fresh = _DecoderCodingPathStorage._allocateNew(capacity: 32)
        if pthread_setspecific(key, fresh) == 0 {
            return _DecoderCodingPathOwner(ptr: fresh, isTemporary: false)
        }
        return _DecoderCodingPathOwner(ptr: fresh, isTemporary: true)
        #else
        return _DecoderCodingPathOwner(
            ptr: _DecoderCodingPathStorage._allocateNew(capacity: 16),
            isTemporary: true
        )
        #endif
    }

    @usableFromInline
    @inline(never)
    static func _release(_ ptr: UnsafeMutablePointer<_DecoderCodingPathStorage>, isTemporary: Bool) {
        if isTemporary {
            ptr.pointee.entries.deallocate()
            ptr.deallocate()
            return
        }
        if _slowPath(ptr.pointee.capacity > 256) {
            ptr.pointee.entries.deallocate()
            let shrunk = UnsafeMutablePointer<_DecoderCodingPathEntry>.allocate(capacity: 32)
            shrunk[0] = .root
            ptr.pointee.entries = shrunk
            ptr.pointee.capacity = 32
        }
        ptr.pointee.count = 1
        ptr.pointee.inUse = false
    }

    @inlinable
    @inline(__always)
    func _endScope() {}

    deinit {
        Self._release(ptr, isTemporary: isTemporary)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension _DecoderCodingPathStorage {
    @usableFromInline
    @inline(never)
    @_optimize(size)
    static func buildJSONCodingPath(
        _ storage: UnsafePointer<_DecoderCodingPathStorage>,
        in bytes: RawSpan
    ) -> CodingPath {
        let total = storage.pointee.count
        guard total > 1 else { return CodingPath([]) }
        var components: [CodingPath.Component] = []
        components.reserveCapacity(total &- 1)
        let entries = storage.pointee.entries
        var i = 1
        while i < total {
            let entry = entries[i]
            if entry.keyStart == -1 {
                if entry.keyEndOrIndex != -1 {
                    components.append(.index(entry.keyEndOrIndex))
                }
            } else if entry.keyStart >= 0 {
                let rawKey = bytes.extracting(unchecked: entry.keyStart..<entry.keyEndOrIndex)
                let decoded = rawKey.withUnsafeBytes {
                    JSONParserDecoder.CodingPathNode.decodedDictionaryKey($0)
                }
                components.append(.stringKey(decoded))
            }
            i &+= 1
        }
        return CodingPath(components)
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    static func buildCBORCodingPath(
        _ storage: UnsafePointer<_DecoderCodingPathStorage>,
        in bytes: RawSpan
    ) -> CodingPath {
        let total = storage.pointee.count
        guard total > 1 else { return CodingPath([]) }
        var components: [CodingPath.Component] = []
        components.reserveCapacity(total &- 1)
        let entries = storage.pointee.entries
        var i = 1
        while i < total {
            let entry = entries[i]
            if entry.keyStart == -1 {
                if entry.keyEndOrIndex != -1 {
                    components.append(.index(entry.keyEndOrIndex))
                }
            } else if entry.keyStart >= 0 {
                let rawKey = bytes.extracting(unchecked: entry.keyStart..<entry.keyEndOrIndex)
                let str = String._tryFromUTF8(rawKey) ?? ""
                components.append(.stringKey(str))
            }
            i &+= 1
        }
        return CodingPath(components)
    }
}

// MARK: - Shared Encoder Session Slab (Zero-Closure Root Encode Entry Points)

/// Thread-local raw memory slab backing `NewJSONEncoder` and `NewCBOREncoder` root sessions.
/// Holds uninitialized `State` storage, a 512-byte stack-replacement output scratch buffer, and
/// a reusable 32-deep `CodingPathNode` buffer (`32 * 32 = 1024` bytes) without tying global TLS
/// destructors to `@available(macOS 26, *)` Swift types.
@usableFromInline
@frozen
internal struct _RawEncoderTLSBox {
    @usableFromInline static var defaultNodesBytes: Int { 32 * 32 }
    @usableFromInline static var maxRetainedNodesBytes: Int { 256 * 32 }
    @usableFromInline static var stateSlabBytes: Int { 256 }
    @usableFromInline static var scratchBytes: Int { 512 }

    @usableFromInline var nodesRaw: UnsafeMutableRawPointer
    @usableFromInline var nodesByteCapacity: Int
    @usableFromInline var scratch512: UnsafeMutableRawPointer
    @usableFromInline var stateRaw: UnsafeMutableRawPointer
    @usableFromInline var inUse: Bool

    @usableFromInline
    @inline(never)
    @_optimize(size)
    static func _allocateNew() -> UnsafeMutablePointer<_RawEncoderTLSBox> {
        let nodesRaw = UnsafeMutableRawPointer.allocate(byteCount: defaultNodesBytes, alignment: 16)
        let scratch = UnsafeMutableRawPointer.allocate(byteCount: scratchBytes, alignment: 16)
        let stateRaw = UnsafeMutableRawPointer.allocate(byteCount: stateSlabBytes, alignment: 16)
        let ptr = UnsafeMutablePointer<_RawEncoderTLSBox>.allocate(capacity: 1)
        ptr.initialize(to: _RawEncoderTLSBox(
            nodesRaw: nodesRaw,
            nodesByteCapacity: defaultNodesBytes,
            scratch512: scratch,
            stateRaw: stateRaw,
            inUse: true
        ))
        return ptr
    }

    @usableFromInline
    @inline(never)
    @_optimize(size)
    static func _destroy(_ ptr: UnsafeMutablePointer<_RawEncoderTLSBox>) {
        ptr.pointee.nodesRaw.deallocate()
        ptr.pointee.scratch512.deallocate()
        ptr.pointee.stateRaw.deallocate()
        ptr.deallocate()
    }
}

#if !hasFeature(Embedded) && (canImport(Darwin) || canImport(Glibc) || canImport(Bionic) || canImport(Musl))
#if canImport(Darwin)
private func _destroyEncoderTLSBox(_ raw: UnsafeMutableRawPointer) {
    _RawEncoderTLSBox._destroy(raw.assumingMemoryBound(to: _RawEncoderTLSBox.self))
}
#else
private func _destroyEncoderTLSBox(_ raw: UnsafeMutableRawPointer?) {
    guard let raw else { return }
    _RawEncoderTLSBox._destroy(raw.assumingMemoryBound(to: _RawEncoderTLSBox.self))
}
#endif

private let _jsonEncoderTLSKey: pthread_key_t = {
    var key = pthread_key_t()
    _ = pthread_key_create(&key, _destroyEncoderTLSBox)
    return key
}()

private let _cborEncoderTLSKey: pthread_key_t = {
    var key = pthread_key_t()
    _ = pthread_key_create(&key, _destroyEncoderTLSBox)
    return key
}()
#endif

@usableFromInline
internal enum _EncoderTLSPool {
    @usableFromInline
    @inline(never)
    static func acquireJSON() -> (box: UnsafeMutablePointer<_RawEncoderTLSBox>, isTemporary: Bool) {
        #if !hasFeature(Embedded) && (canImport(Darwin) || canImport(Glibc) || canImport(Bionic) || canImport(Musl))
        return _acquire(key: _jsonEncoderTLSKey)
        #else
        return (_RawEncoderTLSBox._allocateNew(), true)
        #endif
    }

    @usableFromInline
    @inline(never)
    static func acquireCBOR() -> (box: UnsafeMutablePointer<_RawEncoderTLSBox>, isTemporary: Bool) {
        #if !hasFeature(Embedded) && (canImport(Darwin) || canImport(Glibc) || canImport(Bionic) || canImport(Musl))
        return _acquire(key: _cborEncoderTLSKey)
        #else
        return (_RawEncoderTLSBox._allocateNew(), true)
        #endif
    }

    #if !hasFeature(Embedded) && (canImport(Darwin) || canImport(Glibc) || canImport(Bionic) || canImport(Musl))
    @inline(never)
    private static func _acquire(key: pthread_key_t) -> (box: UnsafeMutablePointer<_RawEncoderTLSBox>, isTemporary: Bool) {
        if let raw = pthread_getspecific(key) {
            let box = raw.assumingMemoryBound(to: _RawEncoderTLSBox.self)
            if _fastPath(!box.pointee.inUse) {
                box.pointee.inUse = true
                return (box, false)
            }
            return (_RawEncoderTLSBox._allocateNew(), true)
        }
        let fresh = _RawEncoderTLSBox._allocateNew()
        if pthread_setspecific(key, fresh) == 0 {
            return (fresh, false)
        }
        return (fresh, true)
    }
    #endif

    @usableFromInline
    @inline(never)
    static func release(_ box: UnsafeMutablePointer<_RawEncoderTLSBox>, isTemporary: Bool) {
        if isTemporary {
            _RawEncoderTLSBox._destroy(box)
            return
        }
        if _slowPath(box.pointee.nodesByteCapacity > _RawEncoderTLSBox.maxRetainedNodesBytes) {
            box.pointee.nodesRaw.deallocate()
            box.pointee.nodesRaw = UnsafeMutableRawPointer.allocate(
                byteCount: _RawEncoderTLSBox.defaultNodesBytes,
                alignment: 16
            )
            box.pointee.nodesByteCapacity = _RawEncoderTLSBox.defaultNodesBytes
        }
        box.pointee.inUse = false
    }
}
