import AppKit
import Foundation

/// Reads and writes Claude Desktop's third-party inference configuration.
///
/// Claude Desktop on 3P keeps a small library of named configurations at
/// `~/Library/Application Support/Claude-3p/configLibrary/`: one `<uuid>.json`
/// per entry, plus a `_meta.json` naming them and recording which one is
/// applied. Pointing Claude Desktop at the bridge is a matter of writing one
/// entry and setting `appliedId` to it.
///
/// Two things this deliberately does not do: it never deletes or edits entries
/// it did not create, and it never touches the managed-preferences domain. When
/// an MDM profile is present it wins outright and anything written here is
/// ignored, so the caller is told rather than silently doing nothing.
///
/// Applying an entry also lifts Claude Desktop's deployment-mode pin — see
/// ``DeploymentMode``. Without that, a user who once chose "Claude.ai" in
/// Claude Desktop's mode chooser is stranded on first-party models no matter
/// what is written to the library.
public struct ClaudeDesktopConfig: Sendable {

    /// The name the bridge gives its own entry. Entries are matched by this
    /// name so a reinstall reuses the same slot instead of piling up.
    public static let entryName = "Claude Bridge"

    public enum ConfigError: LocalizedError {
        case noConfigDirectory
        case unreadableMeta(String)
        case unknownEntry(String)

        public var errorDescription: String? {
            switch self {
            case .noConfigDirectory:
                return "Claude Desktop's third-party config folder wasn't found. Enable Developer Mode in Claude Desktop (Help ▸ Troubleshooting) and open Developer ▸ Configure Third-Party Inference once, so the folder is created."
            case .unreadableMeta(let detail):
                return "Claude Desktop's config index could not be read: \(detail)"
            case .unknownEntry(let name):
                return "Claude Desktop no longer has a configuration named \(name)."
            }
        }
    }

    /// One named entry in Claude Desktop's configuration library.
    ///
    /// Claude Desktop names its own bootstrap entry "Default", and users rarely
    /// rename the ones they add, so the name alone does not say where an entry
    /// points. `detail` carries that, and the UI shows the two together.
    public struct ConfigEntry: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        /// Where this entry sends inference, in as few characters as possible:
        /// a host and port for a gateway, the provider's name otherwise, and
        /// nil for an entry nobody has configured yet.
        public var detail: String?

        public init(id: String, name: String, detail: String? = nil) {
            self.id = id
            self.name = name
            self.detail = detail
        }

        /// What to put on a menu item — "Default (localhost:4000)".
        public var label: String {
            guard let detail else { return name }
            return "\(name) (\(detail))"
        }
    }

    /// Summarises an entry for `ConfigEntry.detail`, reading the same fields
    /// Claude Desktop does.
    private func detail(forEntry id: String) -> String? {
        guard let config = try? readEntry(id), case .object(let fields) = config else { return nil }

        if let url = fields["inferenceGatewayBaseUrl"]?.stringValue,
           let parsed = URL(string: url), let host = parsed.host {
            if let port = parsed.port { return "\(host):\(port)" }
            return host
        }
        // Vertex, Bedrock and friends carry no base URL of their own.
        if let provider = fields["inferenceProvider"]?.stringValue { return provider }
        return nil
    }

    /// What the bridge can tell the user about the current wiring.
    public struct Status: Sendable, Equatable {
        public var configDirectoryExists: Bool
        public var claudeDesktopInstalled: Bool
        public var bridgeEntryApplied: Bool
        /// Base URL recorded in the applied entry, whoever wrote it.
        public var appliedBaseURL: String?
        public var appliedEntryName: String?
        /// An MDM profile overrides everything written locally.
        public var managedProfilePresent: Bool
        /// Every entry in the library except the bridge's own — the
        /// configurations "restore" can hand Claude Desktop back to. Empty when
        /// the bridge's entry is the only one there is.
        public var restorableEntries: [ConfigEntry] = []
        /// Claude Desktop is off third-party inference entirely and using
        /// Anthropic's own models.
        public var usingAnthropicModels: Bool = false
        /// Claude Desktop has persisted `"deploymentMode": "1p"` in its own
        /// settings file, which makes every launch first-party regardless of
        /// `appliedId`. While that pin holds, even our own applied entry is
        /// ignored — see ``DeploymentMode``.
        public var deploymentModePinnedFirstParty: Bool = false
    }

    public var configDirectory: URL
    public var claudeAppURL: URL

    public init(
        configDirectory: URL = ClaudeDesktopConfig.defaultConfigDirectory,
        claudeAppURL: URL = URL(fileURLWithPath: "/Applications/Claude.app")
    ) {
        self.configDirectory = configDirectory
        self.claudeAppURL = claudeAppURL
    }

    public static var defaultConfigDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude-3p/configLibrary")
    }

    /// `/Library/Managed Preferences/<user>/com.anthropic.claudefordesktop.plist`
    /// — present only on MDM-managed machines.
    public static var managedProfileURL: URL {
        URL(fileURLWithPath: "/Library/Managed Preferences")
            .appendingPathComponent(NSUserName())
            .appendingPathComponent("com.anthropic.claudefordesktop.plist")
    }

    // MARK: - Reading

    private var metaURL: URL { configDirectory.appendingPathComponent("_meta.json") }
    private func entryURL(_ id: String) -> URL {
        configDirectory.appendingPathComponent("\(id).json")
    }

    /// Claude Desktop's own settings file, next to the library rather than in
    /// it. It holds the user's preferences and the deployment-mode pin.
    var deploymentModeURL: URL {
        configDirectory.deletingLastPathComponent()
            .appendingPathComponent("claude_desktop_config.json")
    }

    // MARK: - Deployment mode

    /// The deployment mode Claude Desktop persists for itself, in the top-level
    /// `deploymentMode` key of its own settings file.
    ///
    /// Since the deployment-mode chooser appeared, a launch reads the library
    /// at all only when the persisted value is not `"1p"`: the loader resolves
    /// first-party while the pin holds, whatever `appliedId` points at. A
    /// single "Claude.ai" click in the chooser — especially with "don't ask
    /// again" — therefore silently strands every later bridge switch, which is
    /// how "it restarts Claude Desktop but keeps the old models" happens. The
    /// values mirror the app's own: it only honours `"1p"` and `"3p"`.
    public enum DeploymentMode: String, Sendable {
        case firstParty = "1p"
        case thirdParty = "3p"
    }

    /// The persisted pin, or nil when Claude Desktop has no preference stored —
    /// file absent, key absent, a value it would not honour, or a file it
    /// could not parse. nil means the chooser may appear, and a library entry
    /// is honoured.
    public func readDeploymentMode() -> DeploymentMode? {
        guard let data = try? Data(contentsOf: deploymentModeURL),
              case .object(let fields)? = try? JSONValue.decode(data)
        else { return nil }
        return DeploymentMode(rawValue: fields["deploymentMode"]?.stringValue ?? "")
    }

    /// Sets the pin, changing only the `deploymentMode` key.
    ///
    /// The same file holds the user's preferences, so it round-trips through
    /// `JSONValue` and every other key survives untouched. A file that does
    /// not parse as an object is left alone: Claude Desktop treats a pin it
    /// cannot read as "no preference" — the state a third-party switch wants
    /// anyway — and overwriting would cost the user their preferences to fix
    /// nothing.
    private func setDeploymentMode(_ mode: DeploymentMode) throws {
        var fields: [String: JSONValue] = [:]
        if FileManager.default.fileExists(atPath: deploymentModeURL.path) {
            guard case .object(let existing)? = (try? Data(contentsOf: deploymentModeURL))
                .flatMap({ try? JSONValue.decode($0) })
            else { return }
            if existing["deploymentMode"]?.stringValue == mode.rawValue { return }
            fields = existing
        }
        fields["deploymentMode"] = .string(mode.rawValue)

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try writeAtomically(try enc.encode(JSONValue.object(fields)), to: deploymentModeURL)
    }

    public func status() -> Status {
        let fm = FileManager.default
        let meta = (try? readMeta()) ?? Meta()
        let applied = meta.appliedId.flatMap { id in
            meta.entries.first { $0.id == id }
        }
        let appliedConfig = meta.appliedId.flatMap { try? readEntry($0) }

        return Status(
            configDirectoryExists: fm.fileExists(atPath: configDirectory.path),
            claudeDesktopInstalled: fm.fileExists(atPath: claudeAppURL.path),
            bridgeEntryApplied: applied?.name == Self.entryName,
            appliedBaseURL: appliedConfig?["inferenceGatewayBaseUrl"]?.stringValue,
            appliedEntryName: applied?.name,
            managedProfilePresent: fm.fileExists(atPath: Self.managedProfileURL.path),
            restorableEntries: meta.entries
                .filter { $0.name != Self.entryName }
                .map { ConfigEntry(id: $0.id, name: $0.name, detail: detail(forEntry: $0.id)) },
            usingAnthropicModels: !Self.isLibraryID(meta.appliedId),
            deploymentModePinnedFirstParty: readDeploymentMode() == .firstParty
        )
    }

    /// Claude Desktop only treats `appliedId` as a library reference when it
    /// looks like one of its own ids — its loader tests it against
    /// `/^[a-f0-9-]{36}$/` and otherwise reads no configuration at all.
    static func isLibraryID(_ id: String?) -> Bool {
        let allowed = Set("0123456789abcdef-")
        guard let id, id.count == 36 else { return false }
        return id.allSatisfy(allowed.contains)
    }

    // MARK: - Writing

    /// Writes the bridge's entry, makes it the applied one, and lifts any
    /// first-party deployment-mode pin — without the pin lifted, Claude
    /// Desktop never reads the entry back.
    ///
    /// - Returns: the id that was applied beforehand, so the caller can offer
    ///   to put it back.
    @discardableResult
    public func applyBridgeEntry(port: UInt16, apiKey: String) throws -> String? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: configDirectory.path) else { throw ConfigError.noConfigDirectory }

        var meta = try readMeta()
        let previousAppliedId = meta.appliedId

        // Reuse our slot if it already exists, so switching back and forth does
        // not litter the library.
        let id = meta.entries.first { $0.name == Self.entryName }?.id ?? UUID().uuidString.lowercased()

        // Claude Desktop's Setup screen stores everything else the user
        // configures in gateway mode in this same file: managed MCP servers,
        // tool policies, SSH hosts and so on. Writing a fresh object wiped all
        // of it on every switch back to the bridge, so only our own keys are
        // set and the rest is carried over. An entry that does not parse as an
        // object is replaced: it is ours, and the bridge cannot work without it.
        var fields: [String: JSONValue] = [:]
        if case .object(let existing)? = try? readEntry(id) {
            fields = existing
        }
        let ours: [String: JSONValue] = [
            "inferenceProvider": "gateway",
            "inferenceGatewayBaseUrl": .string("http://127.0.0.1:\(port)"),
            "inferenceGatewayApiKey": .string(apiKey),
            "inferenceGatewayAuthScheme": "bearer",
            "inferenceCredentialKind": "static",
            // The bridge serves GET /v1/models and tags every entry with
            // `anthropic_family_tier`, which is what lets non-Claude model IDs
            // through Claude Desktop's discovery filter.
            "modelDiscoveryEnabled": true,
        ]
        fields.merge(ours) { _, new in new }
        try writeAtomically(try JSONValue.object(fields).encoded(), to: entryURL(id))

        if !meta.entries.contains(where: { $0.id == id }) {
            meta.entries.append(Meta.Entry(id: id, name: Self.entryName))
        }
        meta.appliedId = id
        try writeMeta(meta)
        try setDeploymentMode(.thirdParty)

        return previousAppliedId == id ? nil : previousAppliedId
    }

    /// Takes Claude Desktop off third-party inference, back to Anthropic's own
    /// models.
    ///
    /// There is no library entry for this: Claude Desktop reads a configuration
    /// only when `appliedId` looks like one of its ids, and falls back to
    /// first-party inference when it does not. Blanking it is therefore the
    /// documented-by-behaviour off switch, and it leaves every entry in place
    /// so switching back is just another `applyEntry`.
    ///
    /// The deployment-mode pin is set to match, so Claude Desktop stays on
    /// Anthropic's models without asking again — the same choice, recorded the
    /// way Claude Desktop records its own.
    public func applyAnthropicModels() throws {
        var meta = try readMeta()
        meta.appliedId = ""
        try writeMeta(meta)
        try setDeploymentMode(.firstParty)
    }

    /// Points Claude Desktop at any entry already in its library, by id.
    ///
    /// This is how the user switches back to a configuration the bridge did not
    /// create. It touches `appliedId` — and the deployment-mode pin, which
    /// every library entry needs lifted — and nothing else, so each entry's
    /// own contents stay exactly as Claude Desktop left them.
    ///
    /// - Returns: the entry Claude Desktop now points at.
    @discardableResult
    public func applyEntry(id: String) throws -> ConfigEntry {
        var meta = try readMeta()
        guard let entry = meta.entries.first(where: { $0.id == id }) else {
            throw ConfigError.unknownEntry(id)
        }
        meta.appliedId = entry.id
        try writeMeta(meta)
        try setDeploymentMode(.thirdParty)
        return ConfigEntry(id: entry.id, name: entry.name)
    }

    // MARK: - Relaunching

    /// Quits Claude Desktop and starts it again.
    ///
    /// Needed after any config change: Claude Desktop reads the inference
    /// configuration and discovers the model list once, at launch. This closes
    /// the user's app, so callers must confirm before invoking it.
    public func restartClaudeDesktop() async throws {
        // `osascript quit` gives the app a chance to save state, unlike a
        // signal.
        let quit = Process()
        quit.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        quit.arguments = ["-e", "tell application \"Claude\" to quit"]
        try? quit.run()
        quit.waitUntilExit()

        // Wait for the process to actually go away before relaunching, or the
        // new instance attaches to the dying one.
        for _ in 0..<40 where isClaudeRunning() {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        _ = try await NSWorkspace.shared.openApplication(at: claudeAppURL, configuration: config)
    }

    public func isClaudeRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == "com.anthropic.claudefordesktop"
        }
    }

    // MARK: - _meta.json

    struct Meta: Codable {
        struct Entry: Codable, Equatable {
            var id: String
            var name: String
        }
        var appliedId: String?
        var entries: [Entry] = []
    }

    func readMeta() throws -> Meta {
        guard let data = try? Data(contentsOf: metaURL) else { return Meta() }
        do {
            return try JSONDecoder().decode(Meta.self, from: data)
        } catch {
            throw ConfigError.unreadableMeta(error.localizedDescription)
        }
    }

    func readEntry(_ id: String) throws -> JSONValue {
        try JSONValue.decode(try Data(contentsOf: entryURL(id)))
    }

    private func writeMeta(_ meta: Meta) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try writeAtomically(try enc.encode(meta), to: metaURL)
    }

    /// Writes via a temporary file and a rename. Claude Desktop may read these
    /// files at launch while the bridge is writing them, and a half-written
    /// `_meta.json` would leave the app with no usable configuration.
    private func writeAtomically(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        // Our entry carries the gateway token as `inferenceGatewayApiKey`.
        // `_meta.json` holds no secret, but it goes through the same path and
        // the mode costs nothing.
        try FilePermissions.restrictToOwner(url)
    }
}
