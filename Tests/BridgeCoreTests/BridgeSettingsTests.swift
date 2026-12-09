import Testing
import Foundation
@testable import BridgeCore

@Suite("Persisted settings")
struct BridgeSettingsTests {

    /// Synthesized `Codable` ignores default values for missing keys, so a
    /// non-optional addition makes every existing `settings.json` fail to
    /// decode and `ProfileStore.load()` fall back to starter profiles — losing
    /// the user's profiles without a word. Every new field must be optional,
    /// and this is the test that says so.
    @Test("settings written before a field existed still decode")
    func decodesSettingsWithoutNewerFields() throws {
        let json = """
        {
          "profiles": [],
          "port": 8788,
          "gatewayToken": "cb-test",
          "startServerAtLaunch": true,
          "logCapacity": 300
        }
        """

        let settings = try JSONDecoder().decode(BridgeSettings.self, from: Data(json.utf8))

        #expect(settings.port == 8788)
        #expect(settings.confirmClaudeRestart == nil)
        // nil means "ask", so an upgrade never silently starts closing the
        // user's app without warning.
        #expect(settings.shouldConfirmClaudeRestart)
    }

    @Test("suppressing the confirmation survives a save and load")
    func roundTripsSuppression() throws {
        var settings = BridgeSettings(gatewayToken: "cb-test")
        settings.confirmClaudeRestart = false

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(BridgeSettings.self, from: data)

        #expect(decoded.shouldConfirmClaudeRestart == false)
    }
}

@Suite("Family tier ordering")
struct FamilyTierOrderTests {

    /// A tier missing from `byStrength` would disappear from the Models list
    /// and from the served list rather than fail loudly, so the coverage is
    /// pinned here instead of being left to whoever adds the next tier.
    @Test("every tier appears in the display order")
    func byStrengthCoversEveryTier() {
        #expect(Set(FamilyTier.byStrength) == Set(FamilyTier.allCases))
    }

    @Test("the display order is strongest first")
    func byStrengthIsStrongestFirst() {
        #expect(FamilyTier.byStrength == [.opus, .sonnet, .haiku])
    }
}

/// The Models list is one row per family, so a tier holding two models has an
/// entry no row displays — while `enabledModels` still serves it. That put a
/// model in Claude Desktop's picker that Settings never showed, and it is what
/// these pin.
@Suite("One model per tier")
struct TierCollapseTests {

    @Test("a tier holding two models is collapsed on load")
    func collapsesDuplicateTierModels() throws {
        let url = try Self.write(BridgeSettings(
            profiles: [Profile(name: "p", models: [
                ModelMapping(upstreamID: "first", tier: .sonnet),
                ModelMapping(upstreamID: "second", tier: .sonnet),
            ])],
            gatewayToken: "cb-test"
        ))
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let loaded = ProfileStore(fileURL: url).load()

        #expect(loaded.profiles[0].models.map(\.upstreamID) == ["first"])
        // One model per tier makes it the tier's default by definition.
        #expect(loaded.profiles[0].models[0].isFamilyDefault)
    }

    @Test("the model actually being served is the one that survives")
    func keepsTheServedModel() throws {
        let url = try Self.write(BridgeSettings(
            profiles: [Profile(name: "p", models: [
                ModelMapping(upstreamID: "off", tier: .sonnet, enabled: false),
                ModelMapping(upstreamID: "on", tier: .sonnet),
            ])],
            gatewayToken: "cb-test"
        ))
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let loaded = ProfileStore(fileURL: url).load()

        #expect(loaded.profiles[0].models.map(\.upstreamID) == ["on"])
    }

    @Test("a tier the user switched off stays switched off")
    func keepsADisabledTier() throws {
        let url = try Self.write(BridgeSettings(
            profiles: [Profile(name: "p", models: [
                ModelMapping(upstreamID: "kept", tier: .haiku, enabled: false),
                ModelMapping(upstreamID: "dropped", tier: .haiku, enabled: false),
            ])],
            gatewayToken: "cb-test"
        ))
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let loaded = ProfileStore(fileURL: url).load()
        let kept = loaded.profiles[0].models

        #expect(kept.map(\.upstreamID) == ["kept"])
        #expect(kept[0].enabled == false)
    }

    @Test("a tier the profile never had is not invented")
    func doesNotInventTiers() throws {
        let url = try Self.write(BridgeSettings(
            profiles: [Profile(name: "p", models: [
                ModelMapping(upstreamID: "only", tier: .opus),
            ])],
            gatewayToken: "cb-test"
        ))
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let loaded = ProfileStore(fileURL: url).load()

        #expect(loaded.profiles[0].models.map(\.tier) == [.opus])
    }

    @Test("the collapse is written back, so the next launch sees it too")
    func persistsTheCollapse() throws {
        let url = try Self.write(BridgeSettings(
            profiles: [Profile(name: "p", models: [
                ModelMapping(upstreamID: "a", tier: .sonnet),
                ModelMapping(upstreamID: "b", tier: .sonnet),
            ])],
            gatewayToken: "cb-test"
        ))
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = ProfileStore(fileURL: url)

        #expect(store.needsTierCollapse())

        try store.save(store.load())

        #expect(!store.needsTierCollapse())
    }

    /// Writes `settings` to a fresh temporary file and returns its URL.
    private static func write(_ settings: BridgeSettings) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cb-\(UUID().uuidString)")
            .appendingPathComponent("settings.json")
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try JSONEncoder().encode(settings).write(to: url)
        return url
    }
}
