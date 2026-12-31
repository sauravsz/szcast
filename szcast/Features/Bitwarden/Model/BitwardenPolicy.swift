import Foundation
import Security

struct BitwardenSession: Sendable {
    private(set) var generation = UUID()

    mutating func invalidate() { generation = UUID() }

    func accepts(_ ticket: UUID) -> Bool {
        ticket == generation && !Task.isCancelled
    }

    static func mayWrite(unlocked: Bool, offline: Bool, busy: Bool, needsRefresh: Bool) -> Bool {
        unlocked && !offline && !busy && !needsRefresh
    }
}

enum BitwardenOrder: String, CaseIterable {
    case name, recent, favorites

    var title: String {
        switch self {
        case .name: String(localized: "Name")
        case .recent: String(localized: "Recently updated")
        case .favorites: String(localized: "Favorites first")
        }
    }

    func precedes(_ left: BitwardenItem, _ right: BitwardenItem) -> Bool {
        switch self {
        case .favorites where left.favorite != right.favorite: return left.favorite
        case .recent where left.revisionDate != right.revisionDate:
            return (left.revisionDate ?? .distantPast) > (right.revisionDate ?? .distantPast)
        default:
            let result = left.name.localizedStandardCompare(right.name)
            return result == .orderedSame ? left.id < right.id : result == .orderedAscending
        }
    }
}

struct BitwardenQuery {
    private let terms: [String]

    init(_ text: String) {
        terms = text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }

    func matches(_ item: BitwardenItem) -> Bool {
        let sites = item.uris.map(\.uri).joined(separator: " ")
        let fields = [item.name, item.username, sites, item.folderName ?? "", item.notes,
                      item.identity?.fullName ?? "", item.identity?.email ?? "", item.card?.brand ?? ""]
        let text = fields.joined(separator: " ").lowercased()
        return terms.allSatisfy { term in
            let pair = term.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2, !pair[1].isEmpty else { return text.contains(term) }
            let value = String(pair[1])
            switch pair[0] {
            case "name": return item.name.lowercased().contains(value)
            case "user": return item.username.lowercased().contains(value)
            case "site": return sites.lowercased().contains(value)
            case "folder": return item.folderName?.lowercased().contains(value) == true
            case "is" where value == "favorite": return item.favorite
            case "has" where value == "passkey": return item.hasPasskey
            default: return text.contains(term)
            }
        }
    }
}

/// Validates and sanitizes organization/collection assignment rules for Bitwarden items.
enum BitwardenAssignmentPolicy {
    enum ValidationError: Equatable, Sendable {
        case organizationChangeUnsupported
        case missingOrganizationKey
        case collectionRequired
    }

    static func sanitizedCollectionIDs(
        _ selected: [String],
        organizationID: String?,
        availableCollections: [BitwardenCollection],
        existingCollectionIDs: [String] = []
    ) -> [String] {
        guard let organizationID, !organizationID.isEmpty else { return [] }
        let orgCollectionIDs = Set(
            availableCollections
                .filter { $0.organizationId == organizationID }
                .map(\.id))
        let existingSet = Set(existingCollectionIDs)
        var seen = Set<String>()
        var result: [String] = []
        for id in selected where !id.isEmpty && (orgCollectionIDs.contains(id) || existingSet.contains(id)) {
            if seen.insert(id).inserted {
                result.append(id)
            }
        }
        return result
    }

    static func validate(
        draftOrganizationID: String?,
        existingOrganizationID: String?,
        collectionIDs: [String],
        hasOrganizationKey: Bool,
        existingCollectionIDs: [String] = []
    ) -> ValidationError? {
        let normalizedDraft = draftOrganizationID.flatMap { $0.isEmpty ? nil : $0 }
        let normalizedExisting = existingOrganizationID.flatMap { $0.isEmpty ? nil : $0 }
        if let existing = normalizedExisting, normalizedDraft != existing {
            return .organizationChangeUnsupported
        }
        guard let orgID = normalizedDraft, !orgID.isEmpty else { return nil }
        guard hasOrganizationKey else { return .missingOrganizationKey }
        if collectionIDs.isEmpty && (normalizedExisting == nil || !existingCollectionIDs.isEmpty) {
            return .collectionRequired
        }
        return nil
    }
}

/// Cryptographically unbiased passphrase generator backed by a curated 1,024-word list (10 bits/word).
enum BitwardenPassphraseGenerator {
    enum Mode: String, CaseIterable, Identifiable, Sendable {
        case password
        case passphrase

        var id: String { rawValue }
    }

    struct Config: Equatable, Sendable {
        var wordCount: Int = 5
        var separator: String = "-"
        var capitalize: Bool = true
        var includeNumber: Bool = false
    }

    static let minWordCount = 3
    static let maxWordCount = 12
    static let defaultSeparators = ["-", " ", "_", "."]

    static func clampedWordCount(_ count: Int) -> Int {
        min(maxWordCount, max(minWordCount, count))
    }

    static func estimatedEntropyBits(for config: Config) -> Double {
        let count = Double(clampedWordCount(config.wordCount))
        let wordBits = count * log2(Double(wordList.count))
        let numberBits = config.includeNumber ? (log2(10.0) + log2(count)) : 0.0
        return wordBits + numberBits
    }

    static func generate(config: Config = Config()) -> String {
        generate(config: config) { upperBound in
            unbiasedRandomIndex(upperBound: upperBound)
        }
    }

    static func generate(config: Config, randomIndex: (Int) -> Int) -> String {
        let count = clampedWordCount(config.wordCount)
        var words: [String] = []
        words.reserveCapacity(count)
        for _ in 0..<count {
            let rawIndex = randomIndex(wordList.count)
            let safeIndex = min(max(0, rawIndex), wordList.count - 1)
            let word = wordList[safeIndex]
            if config.capitalize, let first = word.first {
                words.append(first.uppercased() + word.dropFirst())
            } else {
                words.append(word)
            }
        }
        if config.includeNumber, !words.isEmpty {
            let rawSlot = randomIndex(words.count)
            let slot = min(max(0, rawSlot), words.count - 1)
            let rawDigit = randomIndex(10)
            let digit = min(max(0, rawDigit), 9)
            words[slot].append(String(digit))
        }
        return words.joined(separator: config.separator)
    }

    /// Rejection-sampled CSPRNG index in `0..<upperBound` without modulo bias.
    static func unbiasedRandomIndex(upperBound: Int) -> Int {
        precondition(upperBound > 0, "upperBound must be positive")
        let bound = UInt64(upperBound)
        let threshold = (0 &- bound) % bound
        var candidate: UInt64 = 0
        while true {
            let status = withUnsafeMutableBytes(of: &candidate) { buffer -> OSStatus in
                guard let base = buffer.baseAddress else { return errSecInternalComponent }
                return SecRandomCopyBytes(kSecRandomDefault, buffer.count, base)
            }
            if status != errSecSuccess {
                var rng = SystemRandomNumberGenerator()
                return Int(UInt64.random(in: 0..<bound, using: &rng))
            }
            if candidate >= threshold {
                return Int(candidate % bound)
            }
        }
    }

    /// 1,024 distinct, common, readable lowercase ASCII words (exact 10 bits per word).
    static let wordList: [String] = [
        "abbey", "above", "acorn", "across", "actor", "adapt", "adobe", "agent", "agile", "agree", "ahead",
        "aisle", "alarm", "album", "alert", "align", "alive", "alley", "allow", "alloy", "almost", "aloft",
        "alone", "along", "aloud", "alpha", "alter", "amaze", "amber", "amend", "ample", "anchor", "angel",
        "angle", "anode", "anvil", "apart", "apple", "apply", "april", "apron", "arbor", "arch", "ardent",
        "arena", "argon", "argue", "arise", "armor", "aroma", "arrow", "aside", "aspen", "asset", "atlas",
        "atoll", "attic", "audio", "autumn", "avocado", "awake", "aware", "axiom", "azure", "bacon", "badge",
        "bagel", "baker", "balmy", "balsa", "bamboo", "banjo", "barge", "barn", "barrel", "basic", "basil",
        "basin", "basket", "batch", "bathe", "baton", "beach", "beacon", "bean", "bear", "beard", "beige",
        "bench", "berry", "bevel", "bicep", "bicycle", "birch", "bison", "bistro", "blade", "blanket",
        "blaze", "blend", "blink", "bloom", "blossom", "bluff", "board", "boast", "boat", "bobby", "bonus",
        "book", "booth", "border", "bounce", "bowl", "brace", "braid", "brain", "branch", "brash", "brass",
        "bravo", "bread", "breeze", "brick", "bridge", "bright", "brine", "briny", "brisk", "broad", "brook",
        "broom", "broth", "brown", "brush", "bubble", "bucket", "buckle", "buddy", "budge", "build", "bulb",
        "bulge", "bulky", "bunch", "bundle", "bunny", "buoy", "burst", "butter", "button", "buyer", "cabin",
        "cable", "cactus", "caddie", "caddy", "calm", "camel", "cameo", "camera", "camp", "canal", "candle",
        "candy", "canoe", "canon", "canyon", "cape", "caper", "carat", "cargo", "carol", "carpet", "carrot",
        "carry", "cart", "carve", "casing", "castle", "cater", "cause", "cedar", "celery", "cello", "chaff",
        "chain", "chair", "chalet", "chalk", "chance", "chard", "charm", "chart", "chase", "cheap", "check",
        "cheer", "cherry", "chess", "chest", "chick", "chief", "child", "chili", "chime", "china", "chip",
        "chirp", "chord", "chore", "chose", "chunk", "churn", "cider", "cinch", "circa", "circle", "citrus",
        "civic", "civil", "claim", "clamp", "clank", "clash", "clasp", "class", "clay", "clean", "clear",
        "cleft", "clerk", "click", "cliff", "climb", "clink", "cloak", "clock", "clone", "close", "cloth",
        "cloud", "clove", "clover", "cluck", "clump", "clung", "coach", "coast", "cocoa", "codex", "coffee",
        "coil", "coils", "coin", "comet", "comic", "comma", "compass", "conch", "condo", "cone", "conic",
        "copper", "coral", "corgi", "corks", "corn", "cotton", "couch", "could", "count", "coupe", "court",
        "cove", "cover", "covet", "cozy", "craft", "crane", "crate", "creak", "cream", "credo", "creed",
        "creek", "cress", "crest", "crisp", "crop", "cross", "crowd", "crown", "crumb", "cube", "cubic",
        "cumin", "cupid", "curio", "curly", "curry", "curve", "curvy", "cushion", "cycle", "daily", "dairy",
        "daisy", "dance", "datum", "dawn", "daybreak", "delay", "delta", "denim", "depot", "depth", "derby",
        "desk", "diamond", "diary", "dime", "dimer", "diner", "diode", "disco", "dish", "dock", "dome",
        "domino", "donor", "donut", "door", "doubt", "dove", "dozen", "draft", "dragon", "drain", "drama",
        "drape", "draw", "drawl", "drawn", "dream", "dress", "dried", "drift", "drill", "drink", "drive",
        "drop", "drove", "drum", "dryer", "dune", "dusk", "dusky", "eagle", "early", "earth", "easel", "echo",
        "edge", "effort", "elbow", "elder", "elect", "elite", "ember", "emerald", "empty", "enact", "engine",
        "enjoy", "enter", "entry", "epoch", "equal", "equip", "essay", "ether", "event", "exact", "excel",
        "extra", "fable", "facet", "fairy", "faith", "fancy", "favor", "feast", "fence", "ferry", "fetch",
        "fever", "fiber", "field", "fifth", "fifty", "fight", "final", "finch", "first", "fjord", "flair",
        "flake", "flaky", "flame", "flank", "flare", "flash", "flask", "fleet", "flick", "fling", "flint",
        "float", "flock", "flood", "floor", "flora", "floss", "flour", "fluff", "fluid", "fluke", "flume",
        "flush", "flute", "focal", "focus", "foggy", "folio", "force", "forge", "forth", "forty", "forum",
        "found", "foyer", "frail", "frame", "frank", "fresh", "frill", "frisk", "frock", "frond", "front",
        "frost", "froth", "fruit", "fudge", "fugue", "funny", "giant", "given", "giver", "glade", "gland",
        "glare", "glass", "glaze", "gleam", "glean", "glide", "glint", "globe", "gloom", "gloss", "glove",
        "gnome", "going", "goody", "goose", "grace", "grade", "graft", "grail", "grain", "grand", "grant",
        "grape", "graph", "grasp", "grass", "grate", "gravy", "graze", "great", "green", "greet", "grind",
        "grip", "groom", "group", "grove", "grown", "guard", "guess", "guest", "guide", "guild", "guise",
        "gulch", "gusty", "habit", "handy", "happy", "hardy", "haste", "hatch", "haven", "hazel", "heady",
        "heard", "heart", "heath", "heavy", "hedge", "helix", "hello", "hence", "heron", "hilly", "hinge",
        "hippo", "hobby", "hoist", "holly", "homer", "honey", "honor", "horse", "hotel", "hover", "human",
        "humor", "hunter", "icicle", "icon", "ideal", "igloo", "image", "inbox", "index", "ingot", "inlay",
        "inlet", "inner", "input", "iris", "iron", "island", "ivory", "jacket", "jade", "jasmine", "jazz",
        "jelly", "jewel", "jigsaw", "join", "joke", "journal", "judge", "juice", "jungle", "juniper", "kayak",
        "kettle", "kiln", "kite", "kitten", "kiwi", "knee", "kneel", "knit", "knot", "label", "labor",
        "ladle", "lake", "lamb", "lamp", "lance", "land", "lane", "lantern", "lark", "latch", "laurel",
        "lava", "lawn", "leaf", "leap", "ledge", "lemon", "lens", "lentil", "letter", "level", "lever",
        "lilac", "lily", "lime", "linen", "link", "lion", "liquid", "list", "load", "lobby", "lock", "lodge",
        "loft", "logic", "loop", "lotus", "lounge", "loyal", "luck", "lumber", "lunar", "lunch", "lyric",
        "magnet", "mail", "maker", "manor", "maple", "marble", "march", "margin", "mark", "market", "marsh",
        "mask", "mast", "match", "meadow", "medal", "melody", "melon", "memo", "menu", "merge", "merit",
        "mesa", "metal", "meter", "mile", "mill", "millet", "mime", "mint", "mirror", "mist", "mitten",
        "moat", "model", "moon", "moose", "moss", "moth", "motion", "mount", "mouse", "muffin", "mural",
        "music", "mustard", "myth", "napkin", "narrow", "nature", "nectar", "needle", "nest", "nickel",
        "night", "nimble", "node", "north", "note", "notice", "novel", "nozzle", "number", "nutmeg", "oasis",
        "ocean", "olive", "omega", "onion", "opal", "open", "opera", "orange", "orbit", "orchid", "organ",
        "osprey", "otter", "ounce", "oval", "oven", "oyster", "ozone", "paddle", "page", "pail", "paint",
        "palace", "palm", "panda", "panel", "pantry", "paper", "parade", "park", "parrot", "part", "pasta",
        "patch", "path", "patio", "peach", "peak", "peanut", "pear", "pearl", "pebble", "pedal", "pencil",
        "penny", "pepper", "perch", "petal", "pewter", "piano", "picnic", "picture", "pier", "pigeon",
        "pillow", "pilot", "pine", "pink", "pioneer", "pipe", "pitch", "pivot", "pixel", "pizza", "plain",
        "planet", "plank", "plant", "plate", "plaza", "plum", "plume", "pocket", "poem", "poet", "point",
        "poker", "polar", "polish", "pond", "pony", "pool", "porch", "port", "portal", "post", "potato",
        "pouch", "pound", "powder", "power", "prairie", "prism", "prize", "proof", "prose", "pudding", "puff",
        "pulse", "pump", "pumpkin", "pupil", "puppy", "purse", "puzzle", "quartz", "queen", "quest", "quick",
        "quiet", "quill", "quilt", "quince", "radar", "radio", "radish", "raft", "rail", "rain", "raisin",
        "rake", "rally", "ramp", "ranch", "range", "rapid", "raven", "reach", "reed", "reef", "relay",
        "relic", "rest", "ribbon", "rice", "ridge", "ring", "rinse", "ripple", "river", "road", "robin",
        "robot", "rock", "rocket", "roof", "room", "root", "rope", "rose", "rotor", "round", "route", "royal",
        "rubber", "ruby", "rudder", "ruler", "runner", "rush", "rust", "saddle", "safe", "saffron", "sage",
        "sail", "salad", "salmon", "salt", "sand", "sandal", "satin", "sauce", "save", "scale", "scarf",
        "scene", "scoop", "scope", "score", "scout", "scroll", "seal", "seam", "season", "seat", "seed",
        "seek", "sense", "shade", "shadow", "shape", "share", "shell", "shelter", "shield", "shift", "shine",
        "ship", "shirt", "shore", "short", "show", "side", "sight", "signal", "silk", "silver", "simple",
        "skate", "sketch", "skill", "skirt", "sleep", "slice", "slide", "sling", "slope", "slow", "smile",
        "smooth", "snack", "snail", "snap", "snow", "soap", "soar", "sock", "soda", "sofa", "soil", "solar",
        "solid", "song", "sonic", "sound", "south", "space", "spark", "sparrow", "speak", "spear", "spell",
        "spice", "spider", "spike", "spin", "splash", "spoke", "sponge", "spoon", "sport", "spot", "spray",
        "spring", "sprout", "spruce", "square", "squash", "squid", "stable", "stack", "staff", "stage",
        "stair", "stake", "stamp", "stand", "star", "start", "state", "station", "stay", "steam", "steel",
        "steep", "stem", "step", "stew", "stick", "still", "stitch", "stock", "stone", "stool", "stop",
        "store", "storm", "story", "street", "stride", "string", "strip", "stripe", "strong", "studio",
        "study", "style", "summer", "summit", "sunset", "super", "surf", "swallow", "swan", "sway", "sweep",
        "sweet", "swift", "swim", "swing", "swirl", "switch", "table", "tablet", "tackle", "taffy", "tail",
        "talent", "tank", "tape", "target", "task", "tassel", "teal", "team", "teapot", "tempo", "tent",
        "terrace", "text"
    ]
}
