import BridgeCore
import SwiftUI

/// Edits one profile: where the backend is, and which of its models to expose.
struct ProfileEditor: View {
    @Bindable var state: AppState
    @Binding var profile: Profile

    @State private var apiKey: String = ""
    @State private var health: HealthChecker.Health = .unknown
    @State private var discovering = false
    @State private var discovery: AppState.DiscoveryResult?

    // Not a grouped `Form`: on current macOS that style centres its sections
    // in a column of roughly 700pt however wide the window is, and the model
    // table — five columns of long model names — needs the whole width. These
    // cards reproduce the grouped look and fill the window instead.
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                SettingsCard("Connection") {
                    SettingsRow("Name") {
                        TextField("Name", text: $profile.name)
                            .settingsField()
                    }
                    Divider()
                    SettingsRow("API format") {
                        Picker("API format", selection: $profile.backend.kind) {
                            Text("OpenAI-compatible").tag(BackendKind.openai)
                            Text("Anthropic-compatible").tag(BackendKind.anthropic)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    .help("OpenAI backends are translated. Anthropic backends are passed through untouched, which preserves prompt caching.")
                    Divider()
                    SettingsRow("Base URL") {
                        TextField("Base URL", text: $profile.backend.baseURL)
                            .textContentType(.URL)
                            .autocorrectionDisabled()
                            .settingsField()
                    }
                    Text(pathHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 8)
                    Divider()
                    SettingsRow("Auth") {
                        Picker("Auth", selection: $profile.backend.authScheme) {
                            ForEach(AuthScheme.allCases, id: \.self) { scheme in
                                Text(scheme.displayName).tag(scheme)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }

                    if profile.backend.authScheme != .none {
                        Divider()
                        SettingsRow("API key") {
                            SecureField("API key", text: $apiKey)
                                .settingsField()
                                .onSubmit(saveKey)
                                .onChange(of: apiKey) { _, _ in saveKey() }
                        }
                    } else if profile.backend.keychainAccount != nil {
                        // A leftover from when this profile did use a key. It is
                        // never read while auth is off, but it is still sitting in
                        // the keychain.
                        Divider()
                        SettingsRow("Stored key") {
                            Text("Unused — this backend needs no credential")
                                .foregroundStyle(.secondary)
                            Button("Forget") { state.forgetStoredKey(for: profile.id) }
                        }
                    }

                    Divider()
                    SettingsRow("Reasoning output") {
                        Picker("Reasoning output", selection: $profile.backend.reasoningMode) {
                            ForEach(ReasoningMode.allCases, id: \.self) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    .help("Reasoning models emit a scratchpad alongside their answer. Anthropic thinking blocks are signed and cannot be forged, so the scratchpad is either dropped or shown as ordinary text.")
                    .disabled(profile.backend.kind == .anthropic)
                }

                SettingsCard {
                    HStack(spacing: 10) {
                        Button("Test Connection") { Task { await test() } }
                        HealthBadge(health: health)
                        Spacer()
                    }
                    .padding(.vertical, 8)
                }

                SettingsCard {
                    if let unavailable = discovery?.unavailable, !unavailable.isEmpty {
                        unavailableBanner(unavailable)
                        Divider()
                    }
                    TierTable(profile: $profile, served: state.servedModels(for: profile.id))
                } header: {
                    modelsHeader
                } footer: {
                    Text("""
                        Each Claude family is backed by one model. The family name is what gets \
                        the model into Claude Desktop at all: models are advertised under their \
                        tier name, because Claude Desktop rejects ids containing a non-Anthropic \
                        vendor name. Your model's real name is what you see in the picker. The \
                        tier also decides the work it gets — sub-agents go to Haiku, the main \
                        conversation to whichever tier you select in Claude Desktop.
                        """)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: profile.id) {
            // Same reasoning as AppState.apiKey(for:): do not prompt for a
            // secret this profile has no use for.
            if profile.backend.authScheme != .none, let account = profile.backend.keychainAccount {
                apiKey = await Keychain.get(account: account) ?? ""
            } else {
                apiKey = ""
            }
            await test()
            await state.refreshServedModels(for: profile.id)
        }
        // Editing where the backend lives invalidates what it was known to
        // serve; keeping the old set would flag exactly the wrong rows.
        .onChange(of: profile.backend.baseURL) { _, _ in invalidateDiscovery() }
        .onChange(of: profile.backend.kind) { _, _ in invalidateDiscovery() }
    }

    private var modelsHeader: some View {
        HStack {
            Text("Models")
            Spacer()
            if let summary = discoverySummary {
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button {
                Task { await discover() }
            } label: {
                if discovering {
                    ProgressView().controlSize(.small)
                } else {
                    Label("Discover", systemImage: "arrow.clockwise")
                }
            }
            .disabled(discovering)
        }
    }

    private var pathHint: String {
        switch profile.backend.kind {
        case .openai:
            return "Requests go to \(profile.backend.normalizedBase)/chat/completions"
        case .anthropic:
            return "Requests go to \(profile.backend.normalizedBase)/v1/messages"
        }
    }

    private func saveKey() {
        // Give the profile a keychain slot the first time a key is entered.
        let account = profile.backend.keychainAccount ?? UUID().uuidString
        profile.backend.keychainAccount = account
        let secret = apiKey
        Task { try? await Keychain.set(secret, account: account) }
    }

    private func invalidateDiscovery() {
        discovery = nil
        state.invalidateDiscovery(for: profile.id)
    }

    private func test() async {
        health = .checking
        health = await state.health(of: profile)
    }

    private func discover() async {
        discovering = true
        discovery = nil
        discovery = await state.discoverModels(for: profile.id)
        discovering = false
        await test()
    }

    private var discoverySummary: String? {
        guard let discovery else { return nil }
        if discovery.failed { return "Backend listed no models" }
        var parts: [String] = []
        if discovery.added > 0 { parts.append("added \(discovery.added)") }
        if !discovery.removed.isEmpty { parts.append("removed \(discovery.removed.count)") }
        return parts.isEmpty ? "Up to date" : parts.joined(separator: ", ").capitalizedFirst
    }

    /// Models configured here that the backend does not serve.
    ///
    /// Almost always the result of pointing a profile at a different URL: the
    /// previous backend's models stay behind and get advertised to Claude
    /// Desktop, which then sends this backend a model ID it has never heard of.
    @ViewBuilder
    private func unavailableBanner(_ unavailable: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(
                "\(unavailable.count) model\(unavailable.count == 1 ? " you added is" : "s you added are") not served by this backend",
                systemImage: "exclamationmark.triangle.fill"
            )
            .foregroundStyle(.orange)

            Text(unavailable.prefix(6).joined(separator: ", ")
                 + (unavailable.count > 6 ? ", and \(unavailable.count - 6) more" : ""))
                .font(.caption)
                .foregroundStyle(.secondary)

            Button("Remove Them") {
                state.removeUnavailableModels(for: profile.id)
                discovery?.unavailable = []
            }
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }
}

/// A titled, rounded group of rows — the grouped-form look without the
/// grouped form's fixed column width.
struct SettingsCard<Content: View, Header: View, Footer: View>: View {
    @ViewBuilder var content: Content
    @ViewBuilder var header: Header
    @ViewBuilder var footer: Footer

    init(
        @ViewBuilder content: () -> Content,
        @ViewBuilder header: () -> Header,
        @ViewBuilder footer: () -> Footer
    ) {
        self.content = content()
        self.header = header()
        self.footer = footer()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
                .font(.headline)
                .padding(.horizontal, 10)
            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quinary, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator.opacity(0.6)))
            footer
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
        }
    }
}

extension SettingsCard where Header == EmptyView, Footer == EmptyView {
    init(@ViewBuilder content: () -> Content) {
        self.init(content: content, header: { EmptyView() }, footer: { EmptyView() })
    }
}

extension SettingsCard where Header == Text, Footer == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { Text(title) }, footer: { EmptyView() })
    }
}

/// Label on the left, control on the right, as a grouped form lays out a row.
struct SettingsRow<Control: View>: View {
    let label: String
    @ViewBuilder var control: Control

    init(_ label: String, @ViewBuilder control: () -> Control) {
        self.label = label
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
            Spacer(minLength: 24)
            control
        }
        .padding(.vertical, 8)
    }
}

private extension View {
    /// A borderless, right-aligned text field that grows up to a readable width.
    func settingsField() -> some View {
        labelsHidden()
            .textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: 480)
    }
}

struct HealthBadge: View {
    let health: HealthChecker.Health

    var body: some View {
        HStack(spacing: 5) {
            switch health {
            case .checking:
                ProgressView().controlSize(.small)
            default:
                Circle().fill(color).frame(width: 8, height: 8)
            }
            Text(health.summary)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var color: Color {
        switch health {
        case .reachable: return .green
        case .unreachable: return .red
        case .checking, .unknown: return .secondary
        }
    }
}

/// One row per Claude family: the family is fixed, you choose the model behind
/// it.
///
/// This replaced a flat list of every model the backend advertises. That list
/// grew with the backend — sixteen models meant sixteen rows, three of them
/// interesting — while what Claude Desktop can offer is one model per family.
/// The tier is the decision the user actually makes, so the tier is the row.
private struct TierTable: View {
    @Binding var profile: Profile
    /// Model IDs the backend confirmed. `nil` when discovery has not run or
    /// the backend has no model endpoint, in which case nothing is flagged.
    var served: Set<String>?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ForEach(FamilyTier.byStrength, id: \.self) { tier in
                TierRow(
                    profile: $profile,
                    tier: tier,
                    isUnavailable: isUnavailable(tier),
                    choices: served ?? []
                )
                Divider()
            }
        }
    }

    private func isUnavailable(_ tier: FamilyTier) -> Bool {
        guard let served,
              let model = profile.models.first(where: { $0.tier == tier }),
              !model.upstreamID.isEmpty else { return false }
        return !served.contains(model.upstreamID)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("On").frame(width: 32)
            Text("Claude family").frame(width: 100, alignment: .leading)
            Text("Model ID").frame(maxWidth: .infinity, alignment: .leading)
            Text("Shown as").frame(minWidth: 140, maxWidth: .infinity, alignment: .leading)
            Spacer().frame(width: 22)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.vertical, 4)
    }
}

private struct TierRow: View {
    @Binding var profile: Profile
    var tier: FamilyTier
    var isUnavailable = false
    /// Model IDs the backend reported, offered as a dropdown on the ID field.
    var choices: Set<String> = []

    /// Where this tier's model lives in the list, if it has one.
    private var index: Int? {
        profile.models.firstIndex(where: { $0.tier == tier })
    }

    var body: some View {
        HStack(spacing: 8) {
            // Outside a Form a Toggle defaults to a checkbox; the switch is
            // what this table has always shown.
            Toggle("", isOn: enabledBinding)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .frame(width: 32)
                .disabled(index == nil)
                .help(index == nil ? "Choose a model first" : "Serve this family")

            Text(tier.displayName)
                .frame(width: 100, alignment: .leading)

            HStack(spacing: 4) {
                if isUnavailable {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .help("This backend did not list this model")
                }
                // Inside a grouped Form a titled TextField renders its title
                // as a row label and squeezes the field itself to nothing, so
                // the hint goes in `prompt` and the label stays hidden.
                TextField("Model ID", text: idBinding, prompt: Text("model-id"))
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                if !choices.isEmpty {
                    // Picking beats typing: these names are long, exact, and
                    // easy to get subtly wrong.
                    Menu {
                        ForEach(choices.sorted(), id: \.self) { id in
                            Button(id) { assign(id) }
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            TextField("Shown as", text: labelBinding, prompt: Text(promptLabel))
                .labelsHidden()
                .textFieldStyle(.plain)
                .foregroundStyle(.secondary)
                .frame(minWidth: 140, maxWidth: .infinity, alignment: .leading)

            Button {
                clear()
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .frame(width: 22)
            .disabled(index == nil)
        }
        .padding(.vertical, 3)
        .opacity(isEnabled ? 1 : 0.5)
    }

    private var isEnabled: Bool {
        index.map { profile.models[$0].enabled } ?? false
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { index.map { profile.models[$0].enabled } ?? false },
            set: { newValue in
                guard let index else { return }
                profile.models[index].enabled = newValue
            }
        )
    }

    private var idBinding: Binding<String> {
        Binding(get: { index.map { profile.models[$0].upstreamID } ?? "" },
                set: { assign($0) })
    }

    private var labelBinding: Binding<String> {
        Binding(
            get: { index.flatMap { profile.models[$0].displayName } ?? "" },
            set: { newValue in
                guard let index else { return }
                profile.models[index].displayName = newValue.isEmpty ? nil : newValue
            }
        )
    }

    /// What the "Shown as" field hints at: the real model name, which is what
    /// the picker labels the entry with when no override is set.
    private var promptLabel: String {
        guard let index, !profile.models[index].upstreamID.isEmpty else { return "model-id" }
        return profile.models[index].upstreamID
    }

    /// Points this tier at `id`, creating the entry when the tier had none.
    ///
    /// Replaces in place rather than appending, so a tier never ends up with
    /// two models behind it: one row is one model. Emptying the field removes
    /// the entry, which is also how a family is turned off entirely.
    private func assign(_ id: String) {
        if id.isEmpty {
            if let index { profile.models.remove(at: index) }
            return
        }
        if let index {
            profile.models[index].upstreamID = id
        } else {
            profile.models.append(ModelMapping(
                upstreamID: id,
                tier: tier,
                isFamilyDefault: true,
                origin: .manual
            ))
        }
    }

    private func clear() {
        guard let index else { return }
        profile.models.remove(at: index)
    }
}

private extension String {
    var capitalizedFirst: String {
        guard let first else { return self }
        return first.uppercased() + dropFirst()
    }
}
