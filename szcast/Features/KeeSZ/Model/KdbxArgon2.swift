import Foundation

/// Pure Swift RFC 9106 Argon2d / Argon2id key derivation for KDBX 4.
enum KdbxArgon2 {
    enum Variant: UInt32, Sendable {
        case argon2d = 0
        case argon2id = 2
    }

    enum Argon2Error: Error, Equatable {
        case invalidParameters
    }

    private static let blockWords = 128
    private static let syncPoints = 4
    private static let version: UInt32 = 0x13

    /// Raw pointer holder scoped strictly to disjoint lane writes within one sync slice.
    private struct MemoryArena: @unchecked Sendable {
        let base: UnsafeMutablePointer<UInt64>
        let totalWords: Int
    }

    static func derive(
        password: [UInt8],
        salt: [UInt8],
        variant: Variant,
        memoryBytes: UInt64,
        iterations: UInt64,
        parallelism: UInt32,
        secretKey: [UInt8] = [],
        associatedData: [UInt8] = [],
        outputLength: Int = 32
    ) throws -> [UInt8] {
        let lanes = Int(parallelism)
        let passes = Int(iterations)
        let memoryKiB = Int(memoryBytes / 1024)
        guard lanes >= 1, passes >= 1, memoryKiB >= 8 * lanes,
              outputLength >= 4, salt.count >= 8
        else {
            throw Argon2Error.invalidParameters
        }

        let segmentLength = (memoryKiB / (lanes * syncPoints))
        let laneLength = segmentLength * syncPoints
        let memoryBlocks = laneLength * lanes

        let initialHash = buildInitialHash(
            password: password, salt: salt, variant: variant,
            lanes: UInt32(lanes), outputLength: UInt32(outputLength),
            memoryKiB: UInt32(memoryKiB), iterations: UInt32(passes),
            secretKey: secretKey, associatedData: associatedData)

        let totalWords = memoryBlocks * blockWords
        let memory = UnsafeMutablePointer<UInt64>.allocate(capacity: totalWords)
        memory.initialize(repeating: 0, count: totalWords)
        defer {
            memory.update(repeating: 0, count: totalWords)
            memory.deallocate()
        }

        seedInitialBlocks(
            memory: memory, initialHash: initialHash, lanes: lanes, laneLength: laneLength)

        let arena = MemoryArena(base: memory, totalWords: totalWords)
        for pass in 0..<passes {
            for slice in 0..<syncPoints {
                if lanes == 1 {
                    fillSegment(
                        arena: arena, pass: pass, lane: 0, slice: slice,
                        variant: variant, passes: passes, lanes: lanes,
                        segmentLength: segmentLength, laneLength: laneLength,
                        memoryBlocks: memoryBlocks)
                } else {
                    DispatchQueue.concurrentPerform(iterations: lanes) { lane in
                        fillSegment(
                            arena: arena, pass: pass, lane: lane, slice: slice,
                            variant: variant, passes: passes, lanes: lanes,
                            segmentLength: segmentLength, laneLength: laneLength,
                            memoryBlocks: memoryBlocks)
                    }
                }
            }
        }

        return finalizeOutput(
            memory: memory, lanes: lanes, laneLength: laneLength, outputLength: outputLength)
    }

    private static func buildInitialHash(
        password: [UInt8], salt: [UInt8], variant: Variant,
        lanes: UInt32, outputLength: UInt32, memoryKiB: UInt32, iterations: UInt32,
        secretKey: [UInt8], associatedData: [UInt8]
    ) -> [UInt8] {
        var hasher = KdbxBlake2b(outputLength: 64)
        func feedLE32(_ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { hasher.update($0) }
        }
        func feedBytes(_ bytes: [UInt8]) {
            feedLE32(UInt32(bytes.count))
            if !bytes.isEmpty { hasher.update(bytes) }
        }
        feedLE32(lanes)
        feedLE32(outputLength)
        feedLE32(memoryKiB)
        feedLE32(iterations)
        feedLE32(version)
        feedLE32(variant.rawValue)
        feedBytes(password)
        feedBytes(salt)
        feedBytes(secretKey)
        feedBytes(associatedData)
        return hasher.finalize()
    }

    private static func seedInitialBlocks(
        memory: UnsafeMutablePointer<UInt64>,
        initialHash: [UInt8],
        lanes: Int,
        laneLength: Int
    ) {
        var input = [UInt8](repeating: 0, count: 72)
        for i in 0..<64 { input[i] = initialHash[i] }

        for lane in 0..<lanes {
            let laneU32 = UInt32(lane).littleEndian
            input[68] = UInt8(truncatingIfNeeded: laneU32)
            input[69] = UInt8(truncatingIfNeeded: laneU32 >> 8)
            input[70] = UInt8(truncatingIfNeeded: laneU32 >> 16)
            input[71] = UInt8(truncatingIfNeeded: laneU32 >> 24)

            for blockIndex in 0..<2 {
                let idxU32 = UInt32(blockIndex).littleEndian
                input[64] = UInt8(truncatingIfNeeded: idxU32)
                input[65] = UInt8(truncatingIfNeeded: idxU32 >> 8)
                input[66] = UInt8(truncatingIfNeeded: idxU32 >> 16)
                input[67] = UInt8(truncatingIfNeeded: idxU32 >> 24)
                let blockBytes = KdbxBlake2b.longHash(input, outputLength: 1024)
                let dst = memory + (lane * laneLength + blockIndex) * blockWords
                storeBlock(blockBytes, into: dst)
            }
        }
    }

    private static func fillSegment(
        arena: MemoryArena,
        pass: Int,
        lane: Int,
        slice: Int,
        variant: Variant,
        passes: Int,
        lanes: Int,
        segmentLength: Int,
        laneLength: Int,
        memoryBlocks: Int
    ) {
        let memory = arena.base
        let dataIndependent = variant == .argon2id && pass == 0 && slice < 2

        let addressBlock = UnsafeMutablePointer<UInt64>.allocate(capacity: blockWords)
        let inputBlock = UnsafeMutablePointer<UInt64>.allocate(capacity: blockWords)
        let tmpR = UnsafeMutablePointer<UInt64>.allocate(capacity: blockWords)
        let tmpZ = UnsafeMutablePointer<UInt64>.allocate(capacity: blockWords)
        defer {
            addressBlock.deallocate()
            inputBlock.deallocate()
            tmpR.deallocate()
            tmpZ.deallocate()
        }

        if dataIndependent {
            inputBlock.initialize(repeating: 0, count: blockWords)
            inputBlock[0] = UInt64(pass)
            inputBlock[1] = UInt64(lane)
            inputBlock[2] = UInt64(slice)
            inputBlock[3] = UInt64(memoryBlocks)
            inputBlock[4] = UInt64(passes)
            inputBlock[5] = UInt64(variant.rawValue)
        }

        let startIndex = (pass == 0 && slice == 0) ? 2 : 0
        if startIndex >= segmentLength { return }

        var curOffset = lane * laneLength + slice * segmentLength + startIndex
        var prevOffset = (curOffset == lane * laneLength)
            ? (lane * laneLength + laneLength - 1)
            : (curOffset - 1)

        for index in startIndex..<segmentLength {
            if curOffset % laneLength == 1 {
                prevOffset = curOffset - 1
            }

            let pseudoRand: UInt64
            if dataIndependent {
                let addrIndex = index % blockWords
                if addrIndex == 0 {
                    inputBlock[6] &+= 1
                    computeAddressBlock(input: inputBlock, output: addressBlock, tmp: tmpR)
                }
                pseudoRand = addressBlock[addrIndex]
            } else {
                pseudoRand = memory[prevOffset * blockWords]
            }

            let refLane: Int
            if pass == 0 && slice == 0 {
                refLane = lane
            } else {
                refLane = Int(UInt32(truncatingIfNeeded: pseudoRand >> 32) % UInt32(lanes))
            }

            let refIndex = indexAlpha(
                pass: pass, slice: slice, index: index,
                pseudoRand: UInt32(truncatingIfNeeded: pseudoRand),
                sameLane: refLane == lane, segmentLength: segmentLength, laneLength: laneLength)
            let refOffset = refLane * laneLength + refIndex

            fillBlock(
                prev: memory + prevOffset * blockWords,
                ref: memory + refOffset * blockWords,
                next: memory + curOffset * blockWords,
                xorWithNext: pass != 0,
                tmpR: tmpR,
                tmpZ: tmpZ)

            prevOffset = curOffset
            curOffset += 1
        }
    }

    @inline(__always)
    private static func indexAlpha(
        pass: Int, slice: Int, index: Int, pseudoRand: UInt32,
        sameLane: Bool, segmentLength: Int, laneLength: Int
    ) -> Int {
        let refAreaSize: Int
        if pass == 0 {
            if slice == 0 {
                refAreaSize = index - 1
            } else if sameLane {
                refAreaSize = slice * segmentLength + index - 1
            } else {
                refAreaSize = slice * segmentLength - (index == 0 ? 1 : 0)
            }
        } else if sameLane {
            refAreaSize = laneLength - segmentLength + index - 1
        } else {
            refAreaSize = laneLength - segmentLength - (index == 0 ? 1 : 0)
        }

        let relPos1 = (UInt64(pseudoRand) &* UInt64(pseudoRand)) >> 32
        let relPos2 = (UInt64(refAreaSize) &* relPos1) >> 32
        let relPos = refAreaSize - 1 - Int(relPos2)

        let startPosition = (pass == 0 || slice == syncPoints - 1)
            ? 0
            : (slice + 1) * segmentLength
        return (startPosition + relPos) % laneLength
    }

    private static func computeAddressBlock(
        input: UnsafePointer<UInt64>,
        output: UnsafeMutablePointer<UInt64>,
        tmp: UnsafeMutablePointer<UInt64>
    ) {
        for i in 0..<blockWords {
            tmp[i] = input[i]
            output[i] = input[i]
        }
        permuteBlock(tmp)
        for i in 0..<blockWords {
            output[i] ^= tmp[i]
            tmp[i] = output[i]
        }
        permuteBlock(tmp)
        for i in 0..<blockWords {
            output[i] ^= tmp[i]
        }
    }

    private static func fillBlock(
        prev: UnsafePointer<UInt64>,
        ref: UnsafePointer<UInt64>,
        next: UnsafeMutablePointer<UInt64>,
        xorWithNext: Bool,
        tmpR: UnsafeMutablePointer<UInt64>,
        tmpZ: UnsafeMutablePointer<UInt64>
    ) {
        for i in 0..<blockWords {
            let xored = prev[i] ^ ref[i]
            tmpR[i] = xored
            tmpZ[i] = xored
        }
        permuteBlock(tmpZ)
        if xorWithNext {
            for i in 0..<blockWords {
                next[i] = next[i] ^ tmpR[i] ^ tmpZ[i]
            }
        } else {
            for i in 0..<blockWords {
                next[i] = tmpR[i] ^ tmpZ[i]
            }
        }
    }

    private static func permuteBlock(_ z: UnsafeMutablePointer<UInt64>) {
        // Apply Blake2 round P across 8 rows, then across 8 columns of 16-byte pairs.
        for row in 0..<8 {
            let base = row * 16
            roundP(
                &z[base], &z[base + 1], &z[base + 2], &z[base + 3],
                &z[base + 4], &z[base + 5], &z[base + 6], &z[base + 7],
                &z[base + 8], &z[base + 9], &z[base + 10], &z[base + 11],
                &z[base + 12], &z[base + 13], &z[base + 14], &z[base + 15])
        }
        for col in 0..<8 {
            let c = col * 2
            roundP(
                &z[c], &z[c + 1], &z[c + 16], &z[c + 17],
                &z[c + 32], &z[c + 33], &z[c + 48], &z[c + 49],
                &z[c + 64], &z[c + 65], &z[c + 80], &z[c + 81],
                &z[c + 96], &z[c + 97], &z[c + 112], &z[c + 113])
        }
    }

    @inline(__always)
    private static func fBlaMka(_ x: UInt64, _ y: UInt64) -> UInt64 {
        let lowX = UInt64(UInt32(truncatingIfNeeded: x))
        let lowY = UInt64(UInt32(truncatingIfNeeded: y))
        return x &+ y &+ 2 &* (lowX &* lowY)
    }

    @inline(__always)
    private static func rotr64(_ x: UInt64, _ n: UInt64) -> UInt64 {
        (x >> n) | (x << (64 - n))
    }

    @inline(__always)
    private static func mixG(
        _ a: inout UInt64, _ b: inout UInt64, _ c: inout UInt64, _ d: inout UInt64
    ) {
        a = fBlaMka(a, b)
        d = rotr64(d ^ a, 32)
        c = fBlaMka(c, d)
        b = rotr64(b ^ c, 24)
        a = fBlaMka(a, b)
        d = rotr64(d ^ a, 16)
        c = fBlaMka(c, d)
        b = rotr64(b ^ c, 63)
    }

    @inline(__always)
    private static func roundP(
        _ v0: inout UInt64, _ v1: inout UInt64, _ v2: inout UInt64, _ v3: inout UInt64,
        _ v4: inout UInt64, _ v5: inout UInt64, _ v6: inout UInt64, _ v7: inout UInt64,
        _ v8: inout UInt64, _ v9: inout UInt64, _ v10: inout UInt64, _ v11: inout UInt64,
        _ v12: inout UInt64, _ v13: inout UInt64, _ v14: inout UInt64, _ v15: inout UInt64
    ) {
        mixG(&v0, &v4, &v8, &v12)
        mixG(&v1, &v5, &v9, &v13)
        mixG(&v2, &v6, &v10, &v14)
        mixG(&v3, &v7, &v11, &v15)
        mixG(&v0, &v5, &v10, &v15)
        mixG(&v1, &v6, &v11, &v12)
        mixG(&v2, &v7, &v8, &v13)
        mixG(&v3, &v4, &v9, &v14)
    }

    private static func finalizeOutput(
        memory: UnsafePointer<UInt64>,
        lanes: Int,
        laneLength: Int,
        outputLength: Int
    ) -> [UInt8] {
        var finalWords = [UInt64](repeating: 0, count: blockWords)
        for lane in 0..<lanes {
            let offset = (lane * laneLength + laneLength - 1) * blockWords
            for i in 0..<blockWords {
                finalWords[i] ^= memory[offset + i]
            }
        }
        var finalBytes = [UInt8](repeating: 0, count: 1024)
        for i in 0..<blockWords {
            let le = finalWords[i].littleEndian
            let base = i * 8
            finalBytes[base] = UInt8(truncatingIfNeeded: le)
            finalBytes[base + 1] = UInt8(truncatingIfNeeded: le >> 8)
            finalBytes[base + 2] = UInt8(truncatingIfNeeded: le >> 16)
            finalBytes[base + 3] = UInt8(truncatingIfNeeded: le >> 24)
            finalBytes[base + 4] = UInt8(truncatingIfNeeded: le >> 32)
            finalBytes[base + 5] = UInt8(truncatingIfNeeded: le >> 40)
            finalBytes[base + 6] = UInt8(truncatingIfNeeded: le >> 48)
            finalBytes[base + 7] = UInt8(truncatingIfNeeded: le >> 56)
        }
        return KdbxBlake2b.longHash(finalBytes, outputLength: outputLength)
    }

    private static func storeBlock(_ bytes: [UInt8], into dst: UnsafeMutablePointer<UInt64>) {
        for i in 0..<blockWords {
            let b = i * 8
            dst[i] = UInt64(bytes[b])
                | (UInt64(bytes[b + 1]) << 8)
                | (UInt64(bytes[b + 2]) << 16)
                | (UInt64(bytes[b + 3]) << 24)
                | (UInt64(bytes[b + 4]) << 32)
                | (UInt64(bytes[b + 5]) << 40)
                | (UInt64(bytes[b + 6]) << 48)
                | (UInt64(bytes[b + 7]) << 56)
        }
    }
}
