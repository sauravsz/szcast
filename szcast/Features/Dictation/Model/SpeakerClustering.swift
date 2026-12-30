import Foundation

enum SpeakerClusterer {
    struct LocalEmbedding: Sendable {
        var vector: [Float]
        var start: TimeInterval
        var end: TimeInterval
        var localSpeakerIndex: Int
    }

    static func l2Normalize(_ v: [Float]) -> [Float] {
        var sumSq: Float = 0
        for x in v { sumSq += x * x }
        let norm = sqrt(sumSq)
        guard norm > 1e-6 else { return v }
        return v.map { $0 / norm }
    }

    static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0
        var normA: Float = 0
        var normB: Float = 0
        for i in a.indices {
            dot += a[i] * b[i]
            normA += a[i] * a[i]
            normB += b[i] * b[i]
        }
        let denom = sqrt(normA) * sqrt(normB)
        return denom > 1e-6 ? dot / denom : 0
    }

    /// Average-linkage agglomerative clustering on L2-normalized speaker embeddings.
    static func cluster(
        embeddings: [LocalEmbedding],
        targetSpeakerCount: Int?,
        similarityThreshold: Float = 0.52
    ) -> [Int] {
        guard !embeddings.isEmpty else { return [] }
        let clampedTarget = targetSpeakerCount.map { max(1, min(12, $0)) }
        var clusters: [[Int]] = embeddings.indices.map { [$0] }
        let normalized = embeddings.map { l2Normalize($0.vector) }

        while clusters.count > 1 {
            if let clampedTarget, clusters.count <= clampedTarget { break }
            var bestPair: (Int, Int)?
            var bestSim: Float = -Float.greatestFiniteMagnitude
            for i in 0..<(clusters.count - 1) {
                for j in (i + 1)..<clusters.count {
                    let sim = averageSimilarity(clusters[i], clusters[j], vectors: normalized)
                    if sim > bestSim {
                        bestSim = sim
                        bestPair = (i, j)
                    }
                }
            }
            guard let (i, j) = bestPair else { break }
            if clampedTarget == nil && bestSim < similarityThreshold { break }
            clusters[i].append(contentsOf: clusters[j])
            clusters.remove(at: j)
        }

        // Order clusters deterministically by earliest speaking appearance.
        let ordered = clusters.sorted { lhs, rhs in
            let lStart = lhs.map { embeddings[$0].start }.min() ?? 0
            let rStart = rhs.map { embeddings[$0].start }.min() ?? 0
            return lStart < rStart
        }

        var assignments = [Int](repeating: 0, count: embeddings.count)
        for (clusterID, memberIndices) in ordered.enumerated() {
            for idx in memberIndices {
                assignments[idx] = clusterID
            }
        }
        return assignments
    }

    private static func averageSimilarity(_ lhs: [Int], _ rhs: [Int], vectors: [[Float]]) -> Float {
        var total: Float = 0
        var count = 0
        for a in lhs {
            for b in rhs {
                total += cosineSimilarity(vectors[a], vectors[b])
                count += 1
            }
        }
        return count > 0 ? total / Float(count) : 0
    }

    /// Minimum cumulative speech before a diarized voice counts as a distinct speaker in auto mode.
    static let minimumDistinctVoiceSeconds: TimeInterval = 2.0

    /// Drops/folds brief stray voices (`< 2s` cumulative speech) when auto-diarization finds longer speakers.
    static func pruneStraySpeakers(
        in turns: [SpeakerTurn],
        autoSpeakerMode: Bool,
        minimumVoiceSeconds: TimeInterval = minimumDistinctVoiceSeconds,
        labelPrefix: String = "Speaker"
    ) -> [SpeakerTurn] {
        guard autoSpeakerMode, !turns.isEmpty else { return turns }
        var durations: [String: TimeInterval] = [:]
        var firstSeen: [String: TimeInterval] = [:]
        for turn in turns {
            let duration = max(0, turn.end - turn.start)
            durations[turn.speaker, default: 0] += duration
            if firstSeen[turn.speaker] == nil || turn.start < firstSeen[turn.speaker]! {
                firstSeen[turn.speaker] = turn.start
            }
        }
        let validSpeakers = Set(durations.filter { $0.value >= minimumVoiceSeconds }.keys)
        guard !validSpeakers.isEmpty, validSpeakers.count < durations.count else { return turns }

        // Keep chronological order and fold stray blips into nearest surviving speaker turn.
        var remapped: [SpeakerTurn] = []
        remapped.reserveCapacity(turns.count)
        for index in turns.indices {
            var turn = turns[index]
            if !validSpeakers.contains(turn.speaker) {
                let prevSpeaker = remapped.last?.speaker
                let nextSpeaker = turns[(index + 1)...].first { validSpeakers.contains($0.speaker) }?.speaker
                turn.speaker = prevSpeaker ?? nextSpeaker ?? validSpeakers.max {
                    (durations[$0] ?? 0) < (durations[$1] ?? 0)
                }!
            }
            if var last = remapped.last, last.speaker == turn.speaker, turn.start - last.end <= 0.6 {
                last.end = max(last.end, turn.end)
                remapped[remapped.count - 1] = last
            } else {
                remapped.append(turn)
            }
        }
        // Renumber surviving speakers 1..N in earliest-appearance order when prefix matches cleanly.
        let orderedValid = durations.keys
            .filter { validSpeakers.contains($0) }
            .sorted { (firstSeen[$0] ?? 0) < (firstSeen[$1] ?? 0) }
        var renameMap: [String: String] = [:]
        for (idx, oldName) in orderedValid.enumerated() where oldName.hasPrefix(labelPrefix + " ") {
            renameMap[oldName] = "\(labelPrefix) \(idx + 1)"
        }
        guard !renameMap.isEmpty else { return remapped }
        var normalized: [SpeakerTurn] = []
        for var turn in remapped {
            if let mapped = renameMap[turn.speaker] { turn.speaker = mapped }
            if var last = normalized.last, last.speaker == turn.speaker, turn.start - last.end <= 0.6 {
                last.end = max(last.end, turn.end)
                normalized[normalized.count - 1] = last
            } else {
                normalized.append(turn)
            }
        }
        return normalized
    }
}

enum DictationVADChunker {
    struct SpeechSpan: Equatable, Sendable {
        var startSample: Int
        var endSample: Int
    }

    /// Groups raw speech probability windows into padded, gap-merged speech spans.
    static func speechSpans(
        probabilities: [Float],
        hopSamples: Int,
        windowSamples: Int,
        totalSamples: Int,
        threshold: Float = 0.45,
        padSamples: Int = 6_400,
        mergeGapSamples: Int = 5_600
    ) -> [SpeechSpan] {
        guard totalSamples > 0, !probabilities.isEmpty else { return [] }
        var raw = [SpeechSpan]()
        var activeStart: Int?

        for (index, prob) in probabilities.enumerated() {
            let start = index * hopSamples
            let end = min(totalSamples, start + windowSamples)
            if prob >= threshold {
                if activeStart == nil { activeStart = max(0, start - padSamples) }
            } else if let s = activeStart {
                raw.append(SpeechSpan(startSample: s, endSample: min(totalSamples, end + padSamples)))
                activeStart = nil
            }
        }
        if let s = activeStart {
            raw.append(SpeechSpan(startSample: s, endSample: totalSamples))
        }
        guard !raw.isEmpty else { return [] }

        var merged = [raw[0]]
        for span in raw.dropFirst() {
            if span.startSample - merged[merged.count - 1].endSample <= mergeGapSamples {
                merged[merged.count - 1].endSample = max(merged[merged.count - 1].endSample, span.endSample)
            } else {
                merged.append(span)
            }
        }
        return merged
    }

    /// Returns one outer-edge-trimmed span across all detected speech (equivalent to
    /// `maxSpeechDuration = .infinity`) so pauses never split sentences or reset the decoder.
    static func outerTrimSpan(
        from rawSpans: [SpeechSpan],
        totalSamples: Int,
        minimumSpeechSamples: Int = 4_800,
        leadingGuardSamples: Int = 2_400,
        trailingGuardSamples: Int = 2_400,
        hasUsableEnergy: (Int, Int) -> Bool
    ) -> SpeechSpan? {
        guard totalSamples > 0, !rawSpans.isEmpty else { return nil }
        let clamped = rawSpans.compactMap { span -> SpeechSpan? in
            let start = max(0, min(totalSamples, span.startSample))
            let end = max(0, min(totalSamples, span.endSample))
            return end > start ? SpeechSpan(startSample: start, endSample: end) : nil
        }.sorted { lhs, rhs in
            lhs.startSample == rhs.startSample ? lhs.endSample < rhs.endSample : lhs.startSample < rhs.startSample
        }
        guard !clamped.isEmpty else { return nil }

        // Sum non-overlapping speech length so overlapping raw spans cannot inflate duration.
        var mergedStart = clamped[0].startSample
        var mergedEnd = clamped[0].endSample
        var totalSpeechSamples = 0
        for span in clamped.dropFirst() {
            if span.startSample <= mergedEnd {
                mergedEnd = max(mergedEnd, span.endSample)
            } else {
                totalSpeechSamples += mergedEnd - mergedStart
                mergedStart = span.startSample
                mergedEnd = span.endSample
            }
        }
        totalSpeechSamples += mergedEnd - mergedStart
        guard totalSpeechSamples >= minimumSpeechSamples else { return nil }

        var start = clamped[0].startSample
        var end = mergedEnd
        if start > leadingGuardSamples, hasUsableEnergy(0, start) {
            start = 0
        }
        if totalSamples - end > trailingGuardSamples, hasUsableEnergy(end, totalSamples) {
            end = totalSamples
        }
        return SpeechSpan(startSample: start, endSample: end)
    }

    /// Fallback fast RMS energy VAD for tests or when Silero VAD weights aren't installed yet.
    static func energySpeechSpans(
        samples: [Float],
        sampleRate: Int = 16_000,
        windowMs: Int = 256,
        thresholdRMS: Float = 0.004
    ) -> [SpeechSpan] {
        let hopSamples = max(1, (sampleRate * windowMs) / 1000)
        var probs = [Float]()
        var idx = 0
        while idx < samples.count {
            let end = min(samples.count, idx + hopSamples)
            var sumSq: Float = 0
            for i in idx..<end { sumSq += samples[i] * samples[i] }
            let rms = sqrt(sumSq / Float(max(1, end - idx)))
            probs.append(rms >= thresholdRMS ? 1.0 : 0.0)
            idx += hopSamples
        }
        return speechSpans(
            probabilities: probs,
            hopSamples: hopSamples,
            windowSamples: hopSamples,
            totalSamples: samples.count
        )
    }
}
