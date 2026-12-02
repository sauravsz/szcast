import Foundation

/// Cryptographically random password and passphrase generator modeled after KeeRedux PasswordMaker.
enum KdbxPasswordGenerator {
    enum Mode: String, Sendable, CaseIterable {
        case random
        case passphrase
    }

    enum Strength: String, Sendable {
        case weak = "Weak"
        case fair = "Fair"
        case strong = "Strong"
        case veryStrong = "Very Strong"
    }

    struct Config: Sendable, Equatable {
        var mode: Mode = .random
        var length: Int = 22
        var includeLowercase: Bool = true
        var includeUppercase: Bool = true
        var includeDigits: Bool = true
        var includeSymbols: Bool = true
        var excludeAmbiguous: Bool = true
        var excludeHardToRead: Bool = false
        var requireEachPool: Bool = true
        var wordCount: Int = 5
        var wordSeparator: String = "-"
        var capitalizeWords: Bool = true
        var includePassphraseDigit: Bool = true
    }

    private static let lowercase = "abcdefghijklmnopqrstuvwxyz"
    private static let uppercase = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
    private static let digits = "0123456789"
    private static let symbols = "+-=_@#$%^&;:,.<>/~\\[](){}?!|*'\"`"
    private static let ambiguousChars = Set("{}[]()/\\'\"`~,;:.<>")
    private static let hardToReadChars = Set("0125lIOSZ;:,.[](){}!|")

    static func generate(config: Config = Config()) -> String {
        switch config.mode {
        case .random:
            return generateRandom(config: config)
        case .passphrase:
            return generatePassphrase(config: config)
        }
    }

    static func estimateEntropyBits(_ password: String) -> Double {
        guard !password.isEmpty else { return 0 }
        var pool = 0
        if password.contains(where: \.isLowercase) { pool += 26 }
        if password.contains(where: \.isUppercase) { pool += 26 }
        if password.contains(where: \.isNumber) { pool += 10 }
        if password.contains(where: { !$0.isLetter && !$0.isNumber }) { pool += 32 }
        guard pool > 0 else { return 0 }
        return Double(password.count) * log2(Double(pool))
    }

    static func strength(for password: String) -> Strength {
        let bits = estimateEntropyBits(password)
        if bits >= 90 { return .veryStrong }
        if bits >= 64 { return .strong }
        if bits >= 40 { return .fair }
        return .weak
    }

    private static func generateRandom(config: Config) -> String {
        var pools: [[Character]] = []
        func filtered(_ chars: String) -> [Character] {
            chars.filter { ch in
                if config.excludeAmbiguous && ambiguousChars.contains(ch) { return false }
                if config.excludeHardToRead && hardToReadChars.contains(ch) { return false }
                return true
            }
        }
        if config.includeLowercase {
            let p = filtered(lowercase); if !p.isEmpty { pools.append(p) }
        }
        if config.includeUppercase {
            let p = filtered(uppercase); if !p.isEmpty { pools.append(p) }
        }
        if config.includeDigits {
            let p = filtered(digits); if !p.isEmpty { pools.append(p) }
        }
        if config.includeSymbols {
            let p = filtered(symbols); if !p.isEmpty { pools.append(p) }
        }
        if pools.isEmpty {
            pools = [Array(lowercase + uppercase + digits)]
        }

        let targetLength = max(4, min(128, config.length))
        let combined = pools.flatMap { $0 }
        var rng = SystemRandomNumberGenerator()
        var chars: [Character] = []
        chars.reserveCapacity(targetLength)

        if config.requireEachPool {
            for pool in pools.prefix(targetLength) {
                if let pick = pool.randomElement(using: &rng) {
                    chars.append(pick)
                }
            }
        }
        while chars.count < targetLength {
            if let pick = combined.randomElement(using: &rng) {
                chars.append(pick)
            }
        }
        chars.shuffle(using: &rng)
        return String(chars)
    }

    private static func generatePassphrase(config: Config) -> String {
        let count = max(3, min(12, config.wordCount))
        var rng = SystemRandomNumberGenerator()
        var words: [String] = []
        words.reserveCapacity(count)
        for _ in 0..<count {
            let raw = wordBank.randomElement(using: &rng) ?? "anchor"
            words.append(config.capitalizeWords ? raw.capitalized : raw)
        }
        if config.includePassphraseDigit, let idx = words.indices.randomElement(using: &rng) {
            words[idx].append(String(Int.random(in: 0...99, using: &rng)))
        }
        return words.joined(separator: config.wordSeparator)
    }

    private static let wordBank: [String] = [
        "acorn", "active", "admire", "advent", "agate", "agile", "alder", "almond",
        "alpine", "amber", "anchor", "angel", "antler", "anvil", "apex", "apricot",
        "arcade", "arctic", "ardent", "armor", "arrow", "aspen", "astral", "atlas",
        "aurora", "autumn", "avalanche", "axiom", "azure", "bacon", "badge", "badger",
        "bamboo", "banjo", "banner", "banyan", "barber", "barley", "barrel", "basalt",
        "basket", "beacon", "beaver", "belfry", "beryl", "bison", "blade", "blazer",
        "bloom", "blossom", "bluff", "bolt", "bonfire", "bonsai", "border", "boulder",
        "bounce", "bounty", "braid", "branch", "brandy", "brass", "brave", "breeze",
        "brick", "bridge", "bright", "brisk", "broad", "bronze", "brook", "brush",
        "bubble", "bucket", "buckler", "budget", "buffalo", "builder", "bundle", "bunker",
        "burrow", "butter", "button", "cabin", "cactus", "cadence", "cairn", "calico",
        "calm", "camel", "cameo", "camera", "camper", "canary", "candle", "canyon",
        "canvas", "caper", "capsule", "caravan", "carbon", "cardinal", "cargo", "caribou",
        "carol", "carpet", "carrot", "carve", "cascade", "cashew", "castle", "catalog",
        "catch", "cedar", "celadon", "celery", "cellar", "cement", "center", "ceramic",
        "chime", "chisel", "choice", "chord", "chrome", "cider", "cinder", "cinema",
        "cipher", "circle", "citadel", "citrus", "clamor", "clarion", "clarity", "clay",
        "clever", "cliff", "climate", "climb", "cloak", "clock", "clover", "cluster",
        "coach", "coastal", "cobalt", "cobble", "cocoa", "coconut", "coffee", "coil",
        "comet", "comma", "compass", "comrade", "concept", "concert", "condor", "conifer",
        "copper", "coral", "corner", "coronet", "cosmos", "cottage", "cotton", "cougar",
        "council", "country", "courier", "course", "court", "cove", "covert", "cradle",
        "craft", "crane", "crater", "crayon", "creek", "crescent", "crest", "cricket",
        "crimson", "crisp", "crocus", "cross", "crown", "cruise", "crumb", "crunch",
        "crystal", "cuboid", "cuckoo", "culvert", "cupola", "curate", "curfew", "curtain",
        "cushion", "custom", "cycle", "cypress", "dagger", "dahlia", "daily", "daisy",
        "dancer", "dandelion", "dapple", "daring", "dart", "dawn", "daybreak", "deacon",
        "debris", "decade", "decree", "deep", "deer", "delta", "deluge", "denim",
        "desert", "design", "detail", "device", "dewdrop", "diagram", "dial", "diamond",
        "diary", "diesel", "digital", "dignity", "dinghy", "dinner", "diorama", "diploma",
        "direct", "disco", "distant", "diver", "dock", "doctor", "dolphin", "domain",
        "domino", "donkey", "dorado", "dormer", "double", "dove", "draft", "dragon",
        "drama", "drape", "drawer", "dream", "drift", "drizzle", "drone", "droplet",
        "druid", "drum", "dryad", "duet", "duke", "dune", "durable", "dusk",
        "dusty", "eagle", "early", "earth", "easel", "easter", "echo", "eclipse",
        "eddy", "edifice", "editor", "egret", "elder", "electra", "element", "elm",
        "ember", "emblem", "emerald", "empire", "encore", "energy", "engine", "enigma",
        "enlist", "enamel", "envoy", "epoch", "equinox", "ermine", "errand", "escape",
        "escort", "estate", "etching", "ether", "evergreen", "exact", "exhibit", "exotic",
        "expand", "expert", "explore", "express", "fable", "fabric", "facet", "factor",
        "falcon", "family", "fancy", "faraday", "farmer", "fashion", "fasten", "fathom",
        "feather", "fedora", "feline", "fellow", "fennel", "ferret", "ferry", "festive",
        "fiber", "ficus", "fiddle", "field", "fiesta", "figment", "figure", "filbert",
        "filter", "finale", "finch", "finger", "finish", "firefly", "firm", "fisher",
        "fjord", "flagon", "flame", "flank", "flannel", "flare", "flash", "flask",
        "fleet", "flicker", "flight", "flint", "float", "flock", "flora", "flounder",
        "flourish", "flower", "fluent", "flute", "focus", "foggy", "foliage", "folio",
        "forest", "forge", "formal", "fortress", "fortune", "fossil", "foster", "fountain",
        "foxglove", "frame", "frank", "fresco", "fresh", "friend", "frigate", "frost",
        "fruit", "fulcrum", "funnel", "fusion", "future", "gable", "gadget", "galaxy",
        "galley", "gallon", "gallop", "gambit", "garden", "garlic", "garnet", "garrison",
        "garter", "gazebo", "gazelle", "gecko", "gemini", "general", "genius", "gentle",
        "genuine", "geyser", "ghost", "giant", "gibbon", "ginger", "giraffe", "glacier",
        "glade", "glamour", "glance", "glass", "gleam", "glider", "glimpse", "glint",
        "glisten", "globe", "gloom", "glory", "gloss", "glove", "glow", "glucose",
        "gnome", "goblet", "golden", "gondola", "gopher", "gorge", "gossamer", "gourd",
        "grace", "grade", "grain", "granite", "grape", "graphic", "gravel", "gravity",
        "grebe", "green", "grid", "griffin", "grill", "grit", "groove", "grotto",
        "ground", "grove", "growth", "grumble", "guard", "guava", "guest", "guide",
        "guild", "guitar", "gull", "gusto", "gutter", "habitat", "haddock", "hail",
        "halcyon", "hammer", "hammock", "hamper", "harbor", "harmony", "harness", "harp",
        "harvest", "haven", "hawk", "hazel", "health", "hearth", "heather", "heaven",
        "hedge", "helium", "helmet", "hemlock", "herald", "herbal", "hermit", "hero",
        "heron", "hickory", "hidden", "highland", "hiking", "hilltop", "hinge", "hippo",
        "history", "hockey", "hollow", "holly", "homestead", "honey", "honor", "horizon",
        "hornet", "horse", "hostel", "hotel", "hound", "house", "hover", "huddle",
        "human", "humble", "humid", "hummingbird", "humor", "hunter", "hurdle", "husk",
        "hyacinth", "hybrid", "hydra", "hyena", "icicle", "icon", "ideal", "idyll",
        "igloo", "ignite", "iguana", "image", "impact", "impulse", "incense", "inch",
        "indigo", "indoor", "infant", "influx", "ingot", "inlet", "inner", "input",
        "insect", "inside", "insight", "instant", "intake", "intact", "intent", "iris",
        "iron", "island", "ivory", "jacket", "jade", "jaguar", "jasper", "javelin",
        "jazz", "jelly", "jester", "jet", "jewel", "jigsaw", "jingle", "jockey",
        "jolly", "journal", "journey", "joyful", "jubilee", "judge", "juggle", "juice",
        "juniper", "jungle", "junior", "jupiter", "just", "karma", "kayak", "keel",
        "keeper", "kelp", "kennel", "kernel", "kestrel", "kettle", "keynote", "khaki",
        "kiln", "kimono", "kindred", "kinetic", "king", "kiosk", "kite", "kitten",
        "kiwi", "knight", "knoll", "knot", "koala", "komodo", "krypton", "kudos",
        "label", "labor", "lace", "ladder", "lagoon", "lakeside", "lambda", "lamp",
        "lance", "land", "lantern", "lapis", "larch", "lark", "laser", "lasso",
        "latch", "later", "lathe", "latitude", "lattice", "laurel", "lava", "lavender",
        "lawn", "layer", "leader", "leaf", "league", "leap", "leather", "ledge",
        "legacy", "legend", "legion", "lemon", "lemur", "lens", "lentil", "leopard",
        "letter", "level", "lever", "liberty", "library", "lichen", "lifeboat", "lift",
        "light", "lilac", "lily", "limber", "lime", "limit", "linden", "linen",
        "linger", "link", "linnet", "lion", "liquid", "listen", "little", "lizard",
        "llama", "lobster", "local", "locket", "locust", "lodge", "loft", "logic",
        "loiter", "longbow", "lookout", "loom", "loop", "lotus", "lounge", "loyal",
        "lucid", "luck", "lumber", "lunar", "lunch", "lupine", "lute", "luxury",
        "lynx", "lyric", "macaw", "mace", "machine", "magenta", "magic", "magma",
        "magnet", "magpie", "mahogany", "maiden", "major", "maker", "mallet", "mammal",
        "mammoth", "mandarin", "mango", "manor", "mantel", "mantis", "maple", "marble",
        "march", "margin", "marina", "marine", "market", "marlin", "marmot", "maroon",
        "marsh", "marten", "marvel", "mascot", "mason", "master", "matrix", "matter",
        "meadow", "measure", "medal", "median", "medley", "meerkat", "mellow", "melody",
        "melon", "member", "memoir", "memory", "mentor", "mercury", "meridian", "merit",
        "mesa", "meteor", "method", "metric", "mica", "micro", "midday", "middle",
        "mighty", "mimic", "mineral", "minnow", "minor", "mint", "minute", "mirage",
        "mirror", "mirth", "misty", "mitten", "mobile", "mocha", "modal", "model",
        "modern", "module", "mohair", "molar", "moment", "monarch", "monday", "money",
        "monk", "monkey", "monolith", "monsoon", "month", "moose", "moral", "morning",
        "mortar", "mosaic", "moss", "motel", "motif", "motion", "motive", "motor",
        "mound", "mountain", "mouse", "muffin", "mulberry", "mule", "mullet", "mural",
        "muscle", "museum", "music", "musk", "mustard", "mutual", "myrtle", "mystery",
        "myth", "nadir", "napkin", "narrow", "narwhal", "native", "nature", "nautilus",
        "naval", "nebula", "nectar", "needle", "neon", "neptune", "nerve", "nestle",
        "network", "neutral", "newton", "nexus", "nickel", "nimbus", "noble", "nocturne",
        "nomad", "noodle", "nordic", "normal", "north", "notable", "notice", "notion",
        "novel", "nozzle", "nuance", "nugget", "number", "nutmeg", "nylon", "oak",
        "oasis", "oatmeal", "object", "oboe", "obscure", "observe", "obsidian", "obtain",
        "ocean", "ocelot", "ochre", "octave", "october", "octopus", "oddity", "office",
        "offset", "olive", "omega", "omen", "onion", "onyx", "opal", "open",
        "opera", "opinion", "optical", "option", "oracle", "orange", "orbit", "orchard",
        "orchid", "order", "oregano", "organ", "orient", "origin", "oriole", "ornate",
        "osprey", "ostrich", "otter", "outlet", "output", "outset", "oval", "oven",
        "overture", "owl", "oxford", "oxygen", "oyster", "ozone", "pacific", "paddle",
        "padlock", "pagoda", "paint", "palace", "palette", "palm", "palomino", "pampas",
        "panda", "panel", "panther", "pantry", "papaya", "paper", "paprika", "parade",
        "parcel", "parch", "pardon", "parent", "parka", "parlor", "parrot", "parse",
        "parsley", "partridge", "passage", "pastel", "pasture", "patch", "patent", "path",
        "patina", "patio", "patrol", "pattern", "pause", "paver", "pavilion", "pebble",
        "pecan", "pedal", "pegasus", "pelican", "pellet", "pencil", "pendulum", "penguin",
        "pennant", "peony", "pepper", "percent", "perch", "perfect", "peril", "period",
        "permit", "persimmon", "petal", "petrel", "pewter", "phantom", "phase", "pheasant",
        "phoenix", "photon", "piano", "picnic", "picture", "pier", "pigeon", "pigment",
        "pilgrim", "pillar", "pillow", "pilot", "pine", "pinnacle", "pioneer", "piper",
        "pirate", "pistachio", "piston", "pitcher", "pivot", "pixel", "pizza", "placid",
        "plain", "planet", "plank", "plant", "plasma", "plaster", "plateau", "platter",
        "player", "plaza", "pleat", "pledge", "plenty", "plinth", "plover", "plume",
        "plummet", "plunge", "plural", "plush", "pocket", "poem", "poet", "point",
        "polar", "pollen", "polo", "polygon", "pomelo", "pond", "ponder", "pony",
        "poplar", "poppy", "porch", "portal", "porter", "portrait", "postal", "poster",
        "potter", "pouch", "poultry", "powder", "power", "prairie", "praline", "prism",
        "private", "prize", "probe", "process", "prodigy", "profile", "program", "project",
        "promise", "prompt", "prong", "proof", "proper", "proton", "proverb", "provide",
        "prowl", "prune", "public", "pudding", "puffin", "pulley", "pulse", "puma",
        "pumpkin", "punch", "pupil", "puppet", "pure", "purple", "purse", "pursue",
        "puzzle", "pyramid", "python", "quail", "quake", "quality", "quantum", "quarry",
        "quartet", "quartz", "quasar", "quaver", "queen", "quest", "quick", "quiet",
        "quill", "quilt", "quince", "quiver", "quota", "quote", "rabbit", "raccoon",
        "racer", "radar", "radial", "radiant", "radius", "raffle", "raft", "ragtime",
        "rail", "rainbow", "raisin", "rally", "ramble", "rampart", "ranch", "random",
        "range", "ranger", "rapid", "raptor", "rascal", "rather", "ratio", "raven",
        "ravine", "razor", "reach", "react", "reader", "ready", "realm", "reason",
        "rebel", "reboot", "recall", "recipe", "reckon", "record", "recruit", "redwood",
        "reed", "reef", "refine", "reflex", "reform", "refuge", "regal", "region",
        "relay", "relic", "relief", "relish", "remedy", "remote", "render", "renew",
        "renown", "repair", "repeat", "reply", "report", "rescue", "reserve", "resin",
        "resort", "result", "resume", "retail", "retain", "retina", "retreat", "return",
        "reveal", "reverie", "review", "revive", "reward", "rhythm", "ribbon", "rice",
        "ridge", "rifle", "rigging", "rigid", "ripple", "risen", "risk", "ritual",
        "rival", "river", "rivet", "roam", "roast", "robin", "robot", "robust",
        "rock", "rocket", "rodeo", "rogue", "roller", "roman", "romp", "rooster",
        "root", "rope", "rosary", "rose", "rosin", "roster", "rostrum", "rotate",
        "rotor", "route", "rover", "royal", "rubber", "ruby", "rudder", "rugby",
        "ruin", "ruler", "rumble", "rumor", "runner", "rural", "russet", "rustic"
    ]
}
