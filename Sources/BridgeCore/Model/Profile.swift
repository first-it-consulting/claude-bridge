import Foundation

/// The Claude model families Claude Desktop knows about. A backend model is
/// advertised under one of these tiers so it survives Claude Desktop's
/// "is this recognisably a Claude model?" discovery filter.
public enum FamilyTier: String, Codable, CaseIterable, Sendable {
    case haiku, sonnet, opus

    /// Strongest first.
    ///
    /// `allCases` is declaration order, which is weakest first — the order the
    /// enum happens to be written in, not an order anyone chose. The Models
    /// list and the models we advertise both read strongest to weakest, so
    /// that order lives here rather than being spelled out at each call site.
    public static var byStrength: [FamilyTier] { [.opus, .sonnet, .haiku] }

    /// Position in `byStrength`, for sorting.
    public var strengthRank: Int {
        FamilyTier.byStrength.firstIndex(of: self) ?? FamilyTier.byStrength.count
    }

    public var displayName: String {
        switch self {
        case .haiku: return "Haiku"
        case .sonnet: return "Sonnet"
        case .opus: return "Opus"
        }
    }
}

/// Which wire protocol the upstream provider speaks.
public enum BackendKind: String, Codable, CaseIterable, Sendable {
    /// OpenAI `/chat/completions`. Ollama, LM Studio, llama.cpp, vLLM,
    /// OpenRouter, Groq, Together, and most everything else.
    case openai
    /// Anthropic `/v1/messages`. LiteLLM in passthrough, Portkey, Bedrock
    /// proxies, api.anthropic.com itself.
    case anthropic
}

/// How the upstream credential is presented.
public enum AuthScheme: String, Codable, CaseIterable, Sendable {
    case bearer      // Authorization: Bearer <key>
    case xApiKey     // x-api-key: <key>
    case none

    public var displayName: String {
        switch self {
        case .bearer: return "Bearer"
        case .xApiKey: return "x-api-key"
        case .none: return "None"
        }
    }
}

/// What to do with `reasoning_content` / `reasoning` deltas that reasoning
/// models (qwen3, gpt-oss, deepseek-r1) emit alongside their answer.
///
/// Anthropic `thinking` blocks carry a signature that Claude Desktop replays on
/// the next turn and an OpenAI backend cannot produce, so the default is to
/// drop reasoning rather than forge one.
public enum ReasoningMode: String, Codable, CaseIterable, Sendable {
    case drop
    case asText

    public var displayName: String {
        switch self {
        case .drop: return "Discard"
        case .asText: return "Show as text"
        }
    }
}

/// One upstream endpoint.
public struct Backend: Codable, Hashable, Sendable {
    public var kind: BackendKind
    /// Base URL including any version prefix the provider expects, e.g.
    /// `http://localhost:11434/v1`. The bridge appends `/chat/completions`
    /// or `/messages`.
    public var baseURL: String
    public var authScheme: AuthScheme
    /// Keychain account holding the API key. The key itself never touches disk.
    public var keychainAccount: String?
    public var extraHeaders: [String: String]
    public var reasoningMode: ReasoningMode
    /// Seconds to wait for the upstream response.
    public var requestTimeout: Double

    public init(
        kind: BackendKind = .openai,
        baseURL: String = "http://localhost:11434/v1",
        authScheme: AuthScheme = .none,
        keychainAccount: String? = nil,
        extraHeaders: [String: String] = [:],
        reasoningMode: ReasoningMode = .drop,
        requestTimeout: Double = 600
    ) {
        self.kind = kind
        self.baseURL = baseURL
        self.authScheme = authScheme
        self.keychainAccount = keychainAccount
        self.extraHeaders = extraHeaders
        self.reasoningMode = reasoningMode
        self.requestTimeout = requestTimeout
    }

    /// `baseURL` with any trailing slash removed.
    public var normalizedBase: String {
        var s = baseURL.trimmingCharacters(in: .whitespaces)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    public func endpointURL(path: String) -> URL? {
        URL(string: normalizedBase + path)
    }
}

/// Where a model entry came from, which decides whether discovery may remove
/// it again.
public enum ModelOrigin: String, Codable, Sendable {
    /// Listed by the backend. Discovery owns it, so discovery may drop it when
    /// the backend stops listing it.
    case discovered
    /// Typed in by hand. Kept even when the backend does not advertise it —
    /// some backends serve models their `/v1/models` never mentions.
    case manual
}

/// One backend model, and how it should appear in Claude Desktop's picker.
public struct ModelMapping: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    /// The model ID the upstream expects, e.g. `qwen3-coder:30b`.
    public var upstreamID: String
    /// Label shown in Claude Desktop. Defaults to `upstreamID`.
    public var displayName: String?
    public var tier: FamilyTier
    /// Winner when several models claim the same tier.
    public var isFamilyDefault: Bool
    public var enabled: Bool
    /// Clamp for `max_tokens` when the backend has a smaller ceiling than the
    /// value Claude Desktop asks for. `nil` passes the request through.
    public var maxOutputTokens: Int?
    /// When false the bridge strips `tools` from the request instead of
    /// letting the backend reject it.
    public var supportsTools: Bool
    /// Optional so settings written before this existed still decode; those
    /// entries were all produced by discovery, so they are treated as such.
    public var origin: ModelOrigin?

    public init(
        id: UUID = UUID(),
        upstreamID: String,
        displayName: String? = nil,
        tier: FamilyTier = .sonnet,
        isFamilyDefault: Bool = false,
        enabled: Bool = true,
        maxOutputTokens: Int? = nil,
        supportsTools: Bool = true,
        origin: ModelOrigin? = nil
    ) {
        self.id = id
        self.upstreamID = upstreamID
        self.displayName = displayName
        self.tier = tier
        self.isFamilyDefault = isFamilyDefault
        self.enabled = enabled
        self.maxOutputTokens = maxOutputTokens
        self.supportsTools = supportsTools
        self.origin = origin
    }

    /// Whether discovery is allowed to remove this entry.
    public var isDiscoveryOwned: Bool { (origin ?? .discovered) == .discovered }

    public var label: String {
        if let name = displayName?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
            return name
        }
        return upstreamID
    }
}

/// A named, switchable configuration: one backend plus its model list.
public struct Profile: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var backend: Backend
    public var models: [ModelMapping]
    /// Ask the backend for its model list and merge anything new in.
    public var autoDiscoverModels: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        backend: Backend = Backend(),
        models: [ModelMapping] = [],
        autoDiscoverModels: Bool = true
    ) {
        self.id = id
        self.name = name
        self.backend = backend
        self.models = models
        self.autoDiscoverModels = autoDiscoverModels
    }

    /// The models the bridge will actually serve.
    ///
    /// A row whose ID is still blank is one the user is part-way through
    /// adding. Serving it would advertise a model with an empty id to Claude
    /// Desktop and put a nameless entry in its picker.
    public var enabledModels: [ModelMapping] {
        models.filter { $0.enabled && !$0.upstreamID.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// Whether any tier carries more than one model.
    ///
    /// The Models list is one row per family, so a second model on a tier is an
    /// entry no row displays — while `enabledModels` still serves it. That is
    /// how a model the user never chose reached Claude Desktop's picker.
    public var hasDuplicateTierModels: Bool {
        var seen = Set<FamilyTier>()
        return !models.allSatisfy { seen.insert($0.tier).inserted }
    }

    /// Reduces every tier to a single model, in place.
    ///
    /// Discovery used to append a row for each model the backend listed, so a
    /// profile written by an earlier version can hold several models on one
    /// tier. The tier rows bind to the first and leave the rest out of sight,
    /// yet they are still advertised.
    ///
    /// What survives is the entry the row would show: the first one actually
    /// being served, else the tier's first entry, so a tier the user switched
    /// off stays switched off rather than disappearing. Tiers with no models
    /// stay absent — this never invents a row.
    public mutating func collapseTierModels() {
        var collapsed: [ModelMapping] = []
        for tier in FamilyTier.allCases {
            let inTier = models.filter { $0.tier == tier }
            guard !inTier.isEmpty else { continue }
            let served = inTier.first {
                $0.enabled && !$0.upstreamID.trimmingCharacters(in: .whitespaces).isEmpty
            }
            var kept = served ?? inTier[0]
            // With one model per tier it is the tier's default by definition.
            // Leaving a stale `false` would leave the tier without one, which
            // is the state `ModelCatalog.withFamilyDefaults` exists to undo.
            kept.isFamilyDefault = true
            collapsed.append(kept)
        }
        models = collapsed
    }

    /// One entry as Claude Desktop sees it, paired with the mapping behind it.
    public struct ServedModel: Sendable, Hashable {
        /// The id advertised on `GET /v1/models` and sent back on requests.
        public var advertisedID: String
        /// What to call it in the picker.
        public var displayName: String
        public var mapping: ModelMapping
    }

    /// The served list, with ids Claude Desktop will actually accept.
    ///
    /// Claude Desktop filters the model list twice, and the two filters
    /// disagree. Discovery keeps a model when its id looks Anthropic-ish *or*
    /// it carries `anthropic_family_tier`. The picker that the discovered list
    /// then feeds re-filters on the **id alone**, tier field ignored, against a
    /// vendor denylist — `qwen`, `llama`, `gemma`, `gpt`, `mistral` and some
    /// forty more. A local model therefore passes discovery and vanishes before
    /// it reaches the picker, which surfaces as "your organization's model list
    /// hasn't loaded yet" with `picker = 0 (empty)` in Claude Desktop's log.
    ///
    /// That second filter does have one unconditional pass: an id matching
    /// `^(sonnet|opus|haiku|fable|mythos)(-[\d.]+)?$` is accepted without
    /// further checks. So models are advertised under their tier name, with a
    /// numeric suffix for the second and later model in a tier. The real name
    /// still reaches the user, because the picker labels each entry with the
    /// `display_name` from the same response.
    ///
    /// This also gives one backend model a distinct id per tier for free, which
    /// is what lets a single loaded model back Haiku, Sonnet and Opus at once.
    public var servedModels: [ServedModel] {
        var countPerTier: [FamilyTier: Int] = [:]

        // Strongest family first, which is the order Claude Desktop's picker
        // lists them in. Sorted here rather than by reordering `models`, so
        // `defaultModel` — the fallback for a name that matches nothing — keeps
        // pointing at whatever the user configured first.
        return enabledModels
            .sorted { $0.tier.strengthRank < $1.tier.strengthRank }
            .map { mapping in
                let used = countPerTier[mapping.tier, default: 0]
                countPerTier[mapping.tier] = used + 1
                // "sonnet", then "sonnet-2", "sonnet-3", … all of which satisfy
                // the tier-alias pattern.
                let advertised = used == 0 ? mapping.tier.rawValue : "\(mapping.tier.rawValue)-\(used + 1)"

                let name: String
                if let explicit = mapping.displayName?.trimmingCharacters(in: .whitespaces), !explicit.isEmpty {
                    name = explicit
                } else {
                    // The tier goes in the label. Claude Desktop adds one of its
                    // own — "(sonnet)", "(opus)" — but only to tell apart
                    // entries sharing a display name, so a family whose model is
                    // the only one of its name showed no tier at all. Naming the
                    // tier here makes every entry distinct and every entry
                    // labelled.
                    name = "\(mapping.upstreamID) (\(mapping.tier.rawValue))"
                }
                return ServedModel(advertisedID: advertised, displayName: name, mapping: mapping)
            }
    }

    /// The mapping Claude Desktop should land on when it opens the picker:
    /// the flagged family default, else the first enabled model.
    public var defaultModel: ModelMapping? {
        enabledModels.first(where: \.isFamilyDefault) ?? enabledModels.first
    }
}
