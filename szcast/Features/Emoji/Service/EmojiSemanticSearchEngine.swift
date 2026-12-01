import Foundation

@MainActor
enum EmojiSemanticSearchEngine {
    private static let semanticConceptMap: [String: [String]] = [
        // Emotions & Moods
        "tired": ["🥱", "😴", "💤", "🛏️", "😫", "😩", "😮‍💨"],
        "exhausted": ["🥱", "😴", "💤", "😫", "😩", "🥀", "😮‍💨"],
        "sleepy": ["😴", "🥱", "💤", "🛏️", "🌙"],
        "happy": ["😄", "😊", "🥳", "🎉", "✨", "😁", "🤩", "🥰"],
        "excited": ["🤩", "🥳", "🎉", "🔥", "⚡", "🚀", "🙌"],
        "hyped": ["🔥", "⚡", "🚀", "🤩", "🥳", "🙌"],
        "sad": ["😢", "😭", "💔", "🥺", "😞", "😿"],
        "crying": ["😭", "😢", "🥺", "😿", "🌧️"],
        "heartbroken": ["💔", "🥀", "🥺", "😭", "❤️‍🩹"],
        "angry": ["😡", "🤬", "😤", "👿", "💢", "🔥"],
        "furious": ["🤬", "😡", "😤", "👿", "💥"],
        "confused": ["🤔", "🧐", "🤨", "❓", "❔", "😵‍💫"],
        "thinking": ["🤔", "🧐", "💭", "🧠", "💡"],
        "laughing": ["😂", "🤣", "💀", "😆", "😹"],
        "funny": ["😂", "🤣", "💀", "🃏", "🤡"],
        "cool": ["😎", "🕶️", "🤙", "🧊", "💅", "✨"],
        "chill": ["🧘", "🧊", "🤙", "☕", "🍃"],
        "shocked": ["🤯", "😱", "😲", "💥", "⚡", "🙀"],
        "mindblown": ["🤯", "💥", "✨", "🌌"],
        "love": ["❤️", "😍", "🥰", "💖", "💕", "💌", "🫶"],
        "crush": ["🥰", "😍", "💌", "💓", "👀"],

        // Work, Tech & Productivity
        "coding": ["👨‍💻", "👩‍💻", "💻", "⌨️", "🐛", "🖥️", "⚙️"],
        "programming": ["💻", "👨‍💻", "👩‍💻", "⌨️", "🖥️", "⚡"],
        "developer": ["👨‍💻", "👩‍💻", "💻", "⌨️", "🔧", "🛠️"],
        "bug": ["🐛", "🪲", "⚠️", "🚨", "🔧", "🔍"],
        "terminal": ["💻", "⌨️", "🖥️", "⬛"],
        "meeting": ["📅", "👥", "📹", "📞", "🤝", "📊"],
        "call": ["📞", "📱", "🤙", "🎙️", "🎧"],
        "success": ["🏆", "🥇", "🎯", "👑", "✨", "💯"],
        "winning": ["🏆", "🥇", "🥳", "👑", "🎖️"],
        "launch": ["🚀", "🚢", "📦", "🛰️", "🌟", "🎉"],
        "deploy": ["🚀", "📦", "🚢", "☁️", "⚡"],
        "rocket": ["🚀", "🛰️", "🛸", "🌌"],
        "money": ["💰", "💵", "📈", "💎", "💳", "🤑"],
        "crypto": ["🪙", "₿", "📈", "💎", "⛓️"],
        "rich": ["🤑", "💰", "💵", "💎", "👑"],
        "analytics": ["📈", "📊", "📉", "🔍", "📋"],
        "deadline": ["⏰", "⏳", "🚨", "📅", "🔥"],

        // Food & Drinks
        "coffee": ["☕", "☕️", "🧋", "🥐", "🌅"],
        "caffeine": ["☕", "⚡", "🔋", "🍵"],
        "tea": ["🍵", "🫖", "🧋", "🌿"],
        "food": ["🍕", "🍔", "🌮", "🍜", "🤤", "🍽️"],
        "hungry": ["🤤", "🍕", "🍔", "😋", "🍽️"],
        "dinner": ["🍷", "🍝", "🥩", "🕯️", "🍽️"],
        "lunch": ["🥪", "🥗", "🍱", "🍔", "🌯"],
        "breakfast": ["🥞", "🍳", "🥓", "🥐", "☕"],
        "pizza": ["🍕", "🧀", "🇮🇹"],
        "burger": ["🍔", "🍟", "🥤"],
        "drinks": ["🍻", "🥂", "🍸", "🍹", "🍾"],
        "beer": ["🍺", "🍻", "🥨"],
        "wine": ["🍷", "🍾", "🥂", "🍇"],
        "sweet": ["🍰", "🍩", "🍫", "🍪", "🍦", "🍭"],

        // Activities & Life
        "gym": ["🏋️", "💪", "🏃", "🚴", "🥊", "🏅"],
        "workout": ["💪", "🏋️", "🏃", "🤸", "💦"],
        "running": ["🏃", "👟", "⏱️", "💨"],
        "travel": ["✈️", "🏖️", "🌴", "🗺️", "🧳", "🏝️"],
        "vacation": ["🏖️", "🌴", "🏝️", "🍹", "☀️", "✈️"],
        "flight": ["✈️", "🛫", "🛬", "🎫", "☁️"],
        "party": ["🥳", "🎉", "🎊", "🍾", "🍻", "🎈", "🕺"],
        "celebrate": ["🎉", "🥳", "🥂", "🍾", "🎊", "✨"],
        "music": ["🎵", "🎶", "🎧", "🎸", "🎹", "🎤"],
        "gaming": ["🎮", "🕹️", "👾", "🎲"],
        "clean": ["✨", "🧹", "🧼", "🫧", "🧽"],
        "shopping": ["🛍️", "🛒", "💳", "🏷️"],

        // Approvals & Signs
        "yes": ["👍", "✅", "👌", "🤝", "💯", "🙌"],
        "approved": ["✅", "👍", "🪧", "🎯", "💯"],
        "agree": ["🤝", "👍", "✅", "💯"],
        "no": ["👎", "❌", "🙅", "🚫", "⛔"],
        "fire": ["🔥", "⚡", "💥", "💯", "🌶️"],
        "sparkles": ["✨", "🌟", "💫", "⭐"],
        "star": ["⭐", "🌟", "✨", "💫"],
        "idea": ["💡", "🧠", "✨", "🔍"],
        "security": ["🔒", "🛡️", "🔑", "🔐"]
    ]

    static let weakLocalMatchThreshold = 3
    static let minimumAutoAIQueryLength = 3

    nonisolated static func normalizedQuery(_ raw: String) -> String {
        let trimmed = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let unwrapped =
            trimmed.count > 2 && trimmed.first == ":" && trimmed.last == ":"
            ? String(trimmed.dropFirst().dropLast()) : trimmed
        return unwrapped.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    nonisolated static func systemPrompt(maxResults: Int = 24) -> String {
        """
        You are an emoji search engine. Given a user query (mood, slang, phrase, scenario, object, \
        metaphor, or typo), return up to \(maxResults) standard Unicode emoji characters sorted best \
        match first. Output ONLY emoji characters separated by spaces — no words, numbers, bullets, \
        labels, skin-tone modifiers, or explanations.
        """
    }

    nonisolated static func userPrompt(for query: String) -> String {
        "Query: \(query)"
    }

    nonisolated static func stripThinkBlocks(from text: String) -> String {
        var result = text
        while let open = result.range(of: "<think>", options: .caseInsensitive) {
            if let close = result.range(
                of: "</think>",
                options: .caseInsensitive,
                range: open.upperBound..<result.endIndex
            ) {
                result.removeSubrange(open.lowerBound..<close.upperBound)
            } else {
                result.removeSubrange(open.lowerBound..<result.endIndex)
                break
            }
        }
        return result
    }

    /// Extracts ordered, deduplicated emoji/symbol clusters from model output cleanly.
    nonisolated static func extractGlyphCandidates(from response: String) -> [String] {
        let cleaned = stripThinkBlocks(from: response)
        guard !cleaned.isEmpty else { return [] }

        var seen = Set<String>()
        var candidates: [String] = []

        for character in cleaned {
            let scalars = character.unicodeScalars
            guard let first = scalars.first else { continue }
            if scalars.count == 1, first.isASCII { continue }
            if scalars.allSatisfy({ CharacterSet.whitespacesAndNewlines.contains($0) }) { continue }
            if scalars.count == 1, Self.proseNoiseScalars.contains(first.value) { continue }
            let hasEmojiPresentation = scalars.contains {
                $0.properties.isEmojiPresentation || $0.value == 0xFE0F
                    || $0.value == 0x20E3 || $0.value == 0x200D
            }
            if !hasEmojiPresentation,
               scalars.allSatisfy({ CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0) })
            {
                continue
            }

            let strippedScalars = scalars.filter { !(0x1F3FB...0x1F3FF).contains($0.value) }
            guard !strippedScalars.isEmpty else { continue }
            let normalizedGlyph = String(String.UnicodeScalarView(strippedScalars))
            guard seen.insert(normalizedGlyph).inserted else { continue }
            candidates.append(normalizedGlyph)
        }

        return candidates
    }

    /// Blends local text hits, AI suggestions, and static fallback into one deduplicated Results list.
    nonisolated static func blendResults(
        local: [EmojiEntry],
        ai: [EmojiEntry],
        semanticFallback: [EmojiEntry],
        preferAI: Bool,
        limit: Int
    ) -> [EmojiEntry] {
        guard limit > 0 else { return [] }
        let sources: [[EmojiEntry]] = preferAI
            ? [ai, local, semanticFallback]
            : [local, ai, semanticFallback]

        var seenGlyphs = Set<String>()
        var blended: [EmojiEntry] = []
        blended.reserveCapacity(min(limit, local.count + ai.count + semanticFallback.count))

        for group in sources {
            for entry in group {
                guard seenGlyphs.insert(entry.glyph).inserted else { continue }
                blended.append(entry)
                if blended.count >= limit { return blended }
            }
        }
        return blended
    }

    private nonisolated static let proseNoiseScalars: Set<UInt32> = [
        0x2013, // en dash
        0x2014, // em dash
        0x2018, // left single quote
        0x2019, // right single quote
        0x201C, // left double quote
        0x201D, // right double quote
        0x2022, // bullet
        0x2026, // ellipsis
    ]

    static func search(
        _ query: String,
        in index: EmojiIndex,
        frequent: FrequentEmojiStore,
        limit: Int = 30
    ) -> [EmojiEntry] {
        let cleaned = query.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ":", with: " ")

        guard !cleaned.isEmpty else { return [] }

        var matchedGlyphs = Set<String>()
        var orderedGlyphs: [String] = []

        let tokens = cleaned.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation }).map(String.init)

        // 1. Direct concept match
        for token in tokens {
            if let glyphs = semanticConceptMap[token] {
                for g in glyphs {
                    if !matchedGlyphs.contains(g) {
                        matchedGlyphs.insert(g)
                        orderedGlyphs.append(g)
                    }
                }
            }
        }

        // 2. Substring concept match
        for (concept, glyphs) in semanticConceptMap {
            if cleaned.contains(concept) || tokens.contains(where: { concept.hasPrefix($0) || $0.hasPrefix(concept) }) {
                for g in glyphs {
                    if !matchedGlyphs.contains(g) {
                        matchedGlyphs.insert(g)
                        orderedGlyphs.append(g)
                    }
                }
            }
        }

        return index.resolveEntries(for: orderedGlyphs, limit: limit)
    }
}
