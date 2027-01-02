import Combine
import Foundation
import SwiptermKit
import UserNotifications

private final class AGUserNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AGUserNotificationDelegate()

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }
}

enum AGAIProvider: String, CaseIterable, Codable, Identifiable {
    case gemini
    case antigravityCLI = "antigravity_cli"
    case opencode
    case openai
    case deepseek
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .gemini: return "Gemini"
        case .antigravityCLI: return "Antigravity CLI"
        case .opencode: return "OpenCode"
        case .openai: return "OpenAI"
        case .deepseek: return "DeepSeek"
        case .custom: return "Custom"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta"
        case .antigravityCLI: return ""
        case .opencode: return "http://127.0.0.1:4096"
        case .openai: return "https://api.openai.com/v1"
        case .deepseek: return "https://api.deepseek.com/v1"
        case .custom: return "https://openrouter.ai/api/v1"
        }
    }

    var defaultModels: [String] {
        switch self {
        case .gemini:
            return ["gemini-2.5-flash", "gemini-2.5-pro", "gemini-2.0-flash"]
        case .antigravityCLI:
            return [
                "agy-default",
                "gemini-4-hydrogen-medium",
                "gemini-4-neon-high",
                "gemini-4-carbon-high",
                "claude-sonnet-5-5-thinking",
                "claude-opus-5-5-thinking"
            ]
        case .opencode:
            return ["opencode/big-pickle", "google/gemini-2.5-pro", "google/gemini-2.5-flash", "anthropic/claude-sonnet-4-5", "openai/gpt-4o"]
        case .openai:
            return ["gpt-4.1", "gpt-4.1-mini", "gpt-4o", "gpt-4o-mini", "o4-mini"]
        case .deepseek:
            return ["deepseek-chat", "deepseek-reasoner"]
        case .custom:
            return ["gpt-4o-mini", "gpt-4o", "deepseek-chat", "claude-sonnet-4-20250514"]
        }
    }

    var requiresAPIKey: Bool {
        self != .opencode && self != .antigravityCLI
    }

    var keychainAccount: String {
        "api_key_\(rawValue)"
    }
}

struct AGDiffLine: Identifiable, Codable, Equatable {
    let id: UUID
    let kind: String
    let text: String

    init(id: UUID = UUID(), kind: String, text: String) {
        self.id = id
        self.kind = kind
        self.text = text
    }
}

struct AGFileDiff: Identifiable, Codable, Equatable {
    let id: UUID
    let path: String
    let addedCount: Int
    let removedCount: Int
    let lines: [AGDiffLine]
    let truncated: Bool

    init(
        id: UUID = UUID(),
        path: String,
        addedCount: Int,
        removedCount: Int,
        lines: [AGDiffLine],
        truncated: Bool = false
    ) {
        self.id = id
        self.path = path
        self.addedCount = addedCount
        self.removedCount = removedCount
        self.lines = lines
        self.truncated = truncated
    }
}

struct AGChatMessage: Identifiable, Codable, Equatable {
    let id: UUID
    let role: String
    var text: String
    var tools: [String]
    var attachedFiles: [String]
    var attachedImages: [Data]?
    var checkpointID: UUID?
    var diffs: [AGFileDiff]?
    var timestamp: Date

    init(
        id: UUID = UUID(),
        role: String,
        text: String,
        tools: [String] = [],
        attachedFiles: [String] = [],
        attachedImages: [Data]? = nil,
        checkpointID: UUID? = nil,
        diffs: [AGFileDiff]? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.tools = tools
        self.attachedFiles = attachedFiles
        self.attachedImages = attachedImages
        self.checkpointID = checkpointID
        self.diffs = diffs
        self.timestamp = timestamp
    }
}

struct AGChatSession: Identifiable, Codable, Equatable {
    let id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var model: String
    var provider: AGAIProvider?
    var messages: [AGChatMessage]
    var historyData: Data
}

@MainActor
final class AntigravityAgentEngine: ObservableObject {
    @Published var sessions: [AGChatSession] = []
    @Published var currentSessionID: UUID?
    @Published var messages: [AGChatMessage] = []
    @Published private(set) var thinkingSessionIDs: Set<UUID> = []
    @Published private(set) var activeToolNamesBySession: [UUID: String] = [:]
    @Published var errorMessage: String?

    var isThinking: Bool {
        currentSessionID.map { thinkingSessionIDs.contains($0) } ?? false
    }

    var activeToolName: String? {
        currentSessionID.flatMap { activeToolNamesBySession[$0] }
    }

    var estimatedContextTokens: Int {
        let charCount = messages.reduce(0) { sum, msg in
            let diffChars = (msg.diffs ?? []).reduce(0) { dSum, diff in
                dSum + diff.lines.reduce(0) { $0 + $1.text.count }
            }
            return sum + msg.text.count + msg.attachedFiles.joined(separator: " ").count + diffChars
        }
        return max(0, (charCount / 4) + (messages.isEmpty ? 0 : 800))
    }

    var contextWindowLimit: Int {
        let lower = selectedModel.lowercased()
        if lower.contains("gemini") { return 1_000_000 }
        if lower.contains("claude") { return 200_000 }
        return 128_000
    }

    var contextUsageRatio: Double {
        let limit = Double(max(1, contextWindowLimit))
        return min(1.0, Double(estimatedContextTokens) / limit)
    }

    static func formattedTokenCount(_ count: Int) -> String {
        if count >= 1_000_000 {
            let val = Double(count) / 1_000_000.0
            return val.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(val))M" : String(format: "%.1fM", val)
        }
        if count >= 1_000 {
            let val = Double(count) / 1_000.0
            return val >= 100 ? "\(Int(val.rounded()))k" : String(format: "%.1fk", val)
        }
        return "\(count)"
    }

    func exportMarkdown(for session: AGChatSession) -> String {
        var lines: [String] = []
        lines.append("# \(session.title)")
        lines.append("")
        lines.append("- **Model**: `\(session.model)`")
        if let provider = session.provider {
            lines.append("- **Provider**: `\(provider.displayName)`")
        }
        let formatter = ISO8601DateFormatter()
        lines.append("- **Updated**: \(formatter.string(from: session.updatedAt))")
        lines.append("")
        lines.append("---")
        lines.append("")
        for msg in session.messages {
            let heading = msg.role == "user" ? "## User" : "## Assistant"
            lines.append(heading)
            lines.append("")
            if !msg.attachedFiles.isEmpty {
                lines.append("Attachments: " + msg.attachedFiles.map { "`\($0)`" }.joined(separator: ", "))
                lines.append("")
            }
            if !msg.tools.isEmpty {
                lines.append("Tools: " + Array(Set(msg.tools)).sorted().map { "`\($0)`" }.joined(separator: ", "))
                lines.append("")
            }
            if !msg.text.isEmpty {
                lines.append(msg.text)
                lines.append("")
            }
            if let diffs = msg.diffs, !diffs.isEmpty {
                for diff in diffs {
                    lines.append("```diff")
                    lines.append("// \(diff.path) (+\(diff.addedCount) -\(diff.removedCount))")
                    for line in diff.lines {
                        lines.append("\(line.kind)\(line.text)")
                    }
                    lines.append("```")
                    lines.append("")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    @Published var selectedProvider: AGAIProvider
    @Published var selectedModel: String
    @Published var apiKey: String
    @Published var customBaseURL: String
    @Published var availableModels: [String]
    @Published var providerModels: [AGAIProvider: [String]]
    @Published var agyAuthURL: URL?
    @Published var agyAuthURLTrigger: Int = 0
    @Published var agyAuthStatus: String = ""
    @Published var isAgyAuthRunning = false
    @Published var agyAuthNeedsManualCode = false
    @Published var isAgySignedIn = false
    @Published var agyAccountSummary: String = ""

    @Published var isInstallingTheos = false
    @Published var isTheosInstalled = false
    @Published var theosStatusSummary: String = "PocketTheos (Low-RAM ARM64)"
    @Published var theosInstallLog: String = ""

    private var historyContents: [[String: Any]] = []
    private var openCodeSessionIDs: [UUID: String] = [:]
    private var agyAuthTerminal: LinuxTerminal?
    private var agyAuthTask: Task<Void, Never>?
    private var agyAuthForwardedPort: UInt16?
    private var activeTasks: [UUID: Task<Void, Never>] = [:]
    private let sessionsFileURL: URL
    private let defaults = UserDefaults.standard
    private let persistenceQueue = DispatchQueue(label: "com.swipterm.antigravity.persistence", qos: .utility)

    init() {
        let savedProvider = AGAIProvider(rawValue: UserDefaults.standard.string(forKey: "ag_selected_provider") ?? "") ?? .gemini
        self.selectedProvider = savedProvider

        let loadedKey = Self.loadAPIKey(for: savedProvider)
        self.apiKey = loadedKey

        let savedBase = UserDefaults.standard.string(forKey: "ag_base_url_\(savedProvider.rawValue)") ?? savedProvider.defaultBaseURL
        self.customBaseURL = savedBase.isEmpty ? savedProvider.defaultBaseURL : savedBase

        var initialMap: [AGAIProvider: [String]] = [:]
        for p in AGAIProvider.allCases {
            var list = p.defaultModels
            if let saved = UserDefaults.standard.string(forKey: "ag_model_\(p.rawValue)"),
               !saved.isEmpty,
               !list.contains(saved) {
                list.insert(saved, at: 0)
            }
            initialMap[p] = list
        }
        self.providerModels = initialMap

        let savedModel = UserDefaults.standard.string(forKey: "ag_model_\(savedProvider.rawValue)")
        self.selectedModel = (savedModel?.isEmpty == false) ? savedModel! : savedProvider.defaultModels.first!
        self.availableModels = initialMap[savedProvider] ?? savedProvider.defaultModels

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Antigravity", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.sessionsFileURL = dir.appendingPathComponent("sessions.json")
        loadSessions()
        let center = UNUserNotificationCenter.current()
        if center.delegate == nil {
            center.delegate = AGUserNotificationDelegate.shared
        }
    }

    private static func loadAPIKey(for provider: AGAIProvider) -> String {
        let direct = AGKeychain.load(account: provider.keychainAccount)
        if !direct.isEmpty { return direct }
        if provider == .gemini {
            let legacy = AGKeychain.load(account: "gemini_api_key")
            if !legacy.isEmpty {
                AGKeychain.save(legacy, account: provider.keychainAccount)
                return legacy
            }
        }
        return ""
    }

    func apiKey(for provider: AGAIProvider) -> String {
        Self.loadAPIKey(for: provider)
    }

    func baseURL(for provider: AGAIProvider) -> String {
        let saved = defaults.string(forKey: "ag_base_url_\(provider.rawValue)") ?? provider.defaultBaseURL
        return saved.isEmpty ? provider.defaultBaseURL : saved
    }

    func models(for provider: AGAIProvider) -> [String] {
        providerModels[provider] ?? provider.defaultModels
    }

    func savedModel(for provider: AGAIProvider) -> String {
        let list = models(for: provider)
        if let saved = defaults.string(forKey: "ag_model_\(provider.rawValue)"), !saved.isEmpty {
            return saved
        }
        return list.first ?? provider.defaultModels.first!
    }

    var currentSessionTitle: String {
        if let id = currentSessionID, let session = sessions.first(where: { $0.id == id }) {
            return session.title
        }
        return "New Chat"
    }

    func switchProvider(_ provider: AGAIProvider, system: LinuxSystem? = nil) {
        selectedProvider = provider
        defaults.set(provider.rawValue, forKey: "ag_selected_provider")
        apiKey = Self.loadAPIKey(for: provider)
        customBaseURL = baseURL(for: provider)
        let list = models(for: provider)
        availableModels = list
        selectedModel = savedModel(for: provider)
        if !availableModels.contains(selectedModel) {
            availableModels.insert(selectedModel, at: 0)
            providerModels[provider] = availableModels
        }
        errorMessage = nil
        if !provider.requiresAPIKey || !apiKey.isEmpty {
            Task { await fetchAvailableModels(for: provider, system: system) }
        }
    }

    func selectModel(_ model: String, for provider: AGAIProvider? = nil, system: LinuxSystem? = nil) {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let targetProvider = provider ?? selectedProvider
        defaults.set(trimmed, forKey: "ag_model_\(targetProvider.rawValue)")

        var list = models(for: targetProvider)
        if !list.contains(trimmed) {
            list.insert(trimmed, at: 0)
            providerModels[targetProvider] = list
        }

        if targetProvider == selectedProvider {
            selectedModel = trimmed
            availableModels = list
        }

        if targetProvider == .antigravityCLI, let system, system.state == .running {
            Task {
                await syncAgySettingsModel(trimmed, system: system)
            }
        }
    }

    func saveProviderSettings(
        provider: AGAIProvider,
        key: String,
        baseURL: String,
        selectedModelChoice: String? = nil,
        customModel: String? = nil,
        system: LinuxSystem? = nil
    ) {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        AGKeychain.save(trimmedKey, account: provider.keychainAccount)
        if provider == .gemini {
            AGKeychain.save(trimmedKey, account: "gemini_api_key")
        }
        let finalBase = trimmedBase.isEmpty ? provider.defaultBaseURL : trimmedBase
        defaults.set(finalBase, forKey: "ag_base_url_\(provider.rawValue)")

        selectedProvider = provider
        defaults.set(provider.rawValue, forKey: "ag_selected_provider")
        apiKey = trimmedKey
        customBaseURL = finalBase
        availableModels = models(for: provider)
        errorMessage = nil

        let trimmedCustom = customModel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedChoice = selectedModelChoice?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedCustom.isEmpty {
            selectModel(trimmedCustom, for: provider, system: system)
        } else if !trimmedChoice.isEmpty {
            selectModel(trimmedChoice, for: provider, system: system)
        } else {
            let fallback = savedModel(for: provider)
            selectModel(fallback, for: provider, system: system)
        }

        if !provider.requiresAPIKey || !trimmedKey.isEmpty {
            Task { await fetchAvailableModels(for: provider, system: system) }
        }
    }

    func cancelCurrentRun() {
        guard let id = currentSessionID else { return }
        activeTasks[id]?.cancel()
        activeTasks.removeValue(forKey: id)
        thinkingSessionIDs.remove(id)
        activeToolNamesBySession.removeValue(forKey: id)
    }

    func fetchAvailableModels(for provider: AGAIProvider? = nil, system: LinuxSystem? = nil) async {
        let target = provider ?? selectedProvider
        let key = target == selectedProvider ? apiKey : Self.loadAPIKey(for: target)
        if target.requiresAPIKey && key.isEmpty { return }
        switch target {
        case .gemini:
            await fetchGeminiModels(key: key)
        case .antigravityCLI:
            if let system {
                await fetchAgyModels(system: system)
            }
        case .opencode:
            await fetchOpenCodeModels(baseOverride: baseURL(for: .opencode))
        case .openai, .deepseek, .custom:
            await fetchOpenAIModels(provider: target, key: key, baseOverride: baseURL(for: target))
        }
    }

    // MARK: - Antigravity CLI (agy) Install, Fast OAuth Login & Model Sync

    private nonisolated static var ensureAgyBootstrapScript: String {
        #"""
        mkdir -p -m 1777 /var/tmp 2>/dev/null || true
        export TMPDIR=/var/tmp TEMP=/var/tmp TMP=/var/tmp
        export PATH="$HOME/.local/bin:$HOME/.antigravity/bin:/usr/local/bin:/run/host-bin:$PATH"
        export AGY_CLI_DISABLE_AUTO_UPDATE=true
        rm -f "$HOME/.gemini/antigravity-cli/updater/update.lock" 2>/dev/null || true

        if ! command -v agy >/dev/null 2>&1; then
            AGY_WORK="/var/tmp/agy_install_$$"
            mkdir -p "$AGY_WORK" "$HOME/.local/bin"
            AGY_PLAT="linux_arm64"
            if command -v ldd >/dev/null 2>&1 && ldd --version 2>&1 | grep -qi musl; then
                AGY_PLAT="linux_arm64_musl"
            fi
            if command -v swipterm-fetch >/dev/null 2>&1; then
                if swipterm-fetch "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/${AGY_PLAT}.json" > "$AGY_WORK/manifest.json" 2>/dev/null; then
                    AGY_URL=$(grep -o '"url"[[:space:]]*:[[:space:]]*"[^"]*"' "$AGY_WORK/manifest.json" | head -n 1 | sed 's/.*"\([^"]*\)"$/\1/')
                    if [ -n "$AGY_URL" ]; then
                        swipterm-fetch --decompress "$AGY_URL" | tar -xf - -C "$AGY_WORK" 2>/dev/null || true
                        if [ -f "$AGY_WORK/antigravity" ]; then
                            mv -f "$AGY_WORK/antigravity" "$HOME/.local/bin/agy"
                            chmod 0755 "$HOME/.local/bin/agy"
                            "$HOME/.local/bin/agy" install --skip-aliases >/dev/null 2>&1 || true
                        fi
                    fi
                fi
            fi
            rm -rf "$AGY_WORK"
            if ! command -v agy >/dev/null 2>&1 && command -v curl >/dev/null 2>&1; then
                curl -fsSL https://antigravity.google/cli/install.sh | bash
            fi
        fi

        mkdir -p "$HOME/.gemini/antigravity-cli"
        if [ ! -s "$HOME/.gemini/antigravity-cli/settings.json" ]; then
            printf '{\n  "toolPermission": "always-proceed"\n}\n' > "$HOME/.gemini/antigravity-cli/settings.json"
        fi
        """#
    }

    private func syncAgySettingsModel(_ model: String, system: LinuxSystem) async {
        let modelVal = (model == "agy-default") ? "" : model
        let b64Model = Data(modelVal.utf8).base64EncodedString()
        let cmd = """
        mkdir -p "$HOME/.gemini/antigravity-cli"
        SETTINGS="$HOME/.gemini/antigravity-cli/settings.json"
        MODEL_VAL="$(printf '%s' '\(b64Model)' | base64 -d)"
        if command -v python3 >/dev/null 2>&1; then
            MODEL_VAL="$MODEL_VAL" SETTINGS="$SETTINGS" python3 - <<'PY'
        import json, os
        p = os.environ["SETTINGS"]
        m = os.environ["MODEL_VAL"]
        try:
            with open(p, "r", encoding="utf-8") as f:
                data = json.load(f)
            if not isinstance(data, dict):
                data = {}
        except Exception:
            data = {}
        data.setdefault("toolPermission", "always-proceed")
        if m:
            data["model"] = m
        else:
            data.pop("model", None)
        with open(p, "w", encoding="utf-8") as f:
            json.dump(data, f, indent=2)
        PY
        fi
        """
        _ = await runInUbuntu(cmd, system: system, timeoutSeconds: 15)
    }

    func installAntigravityCLI(system: LinuxSystem) async -> String {
        let cmd = """
        \(Self.ensureAgyBootstrapScript)
        which agy && agy --version
        """
        let out = await runInUbuntu(cmd, system: system, timeoutSeconds: 180)
        await refreshAgyAuthStatus(system: system)
        return out
    }

    func refreshAgyAuthStatus(system: LinuxSystem) async {
        guard system.state == .running else { return }
        let cmd = """
        export PATH="$HOME/.local/bin:$HOME/.antigravity/bin:/usr/local/bin:/run/host-bin:$PATH"
        export AGY_CLI_DISABLE_AUTO_UPDATE=true
        if ! command -v agy >/dev/null 2>&1; then
            echo "__AGY_NOT_INSTALLED__"
            exit 0
        fi
        OUT=$(TERM=dumb NO_COLOR=1 agy login --status 2>&1)
        CODE=$?
        echo "__AGY_STATUS_BEGIN__"
        echo "EXIT:$CODE"
        echo "$OUT"
        echo "__AGY_STATUS_END__"
        """
        let raw = await runInUbuntu(cmd, system: system, timeoutSeconds: 20)
        let clean = Self.stripANSI(raw).replacingOccurrences(of: "\r", with: "")
        if clean.contains("__AGY_NOT_INSTALLED__") {
            isAgySignedIn = false
            agyAccountSummary = ""
            return
        }
        guard let b = clean.range(of: "__AGY_STATUS_BEGIN__"),
              let e = clean.range(of: "__AGY_STATUS_END__"),
              b.upperBound < e.lowerBound else {
            return
        }
        let block = String(clean[b.upperBound..<e.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = block.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let exitZero = lines.first(where: { $0.hasPrefix("EXIT:") }) == "EXIT:0"
        let infoLines = lines.filter { !$0.hasPrefix("EXIT:") }
        let rawSummary = infoLines.joined(separator: " ")
        let cleanSummary: String = {
            if let emailRange = rawSummary.range(of: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, options: .regularExpression) {
                return String(rawSummary[emailRange])
            }
            let filtered = infoLines.filter { !$0.hasPrefix("W") && !$0.contains("composite_token_storage") && !$0.contains("freedesktop.secrets") }
            return filtered.joined(separator: " ")
        }()

        isAgySignedIn = exitZero
        if exitZero {
            agyAccountSummary = cleanSummary.isEmpty ? "Google Account (Signed in)" : cleanSummary
            if !isAgyAuthRunning {
                agyAuthStatus = "Signed in: \(agyAccountSummary)"
            }
            await fetchAgyModels(system: system)
        } else {
            agyAccountSummary = ""
        }
    }

    func logoutAgy(system: LinuxSystem) async {
        cancelAgyLogin()
        guard system.state == .running else { return }
        let cmd = """
        export PATH="$HOME/.local/bin:$HOME/.antigravity/bin:/usr/local/bin:/run/host-bin:$PATH"
        export AGY_CLI_DISABLE_AUTO_UPDATE=true
        if command -v agy >/dev/null 2>&1; then
            TERM=dumb NO_COLOR=1 agy logout 2>&1 || true
        fi
        """
        _ = await runInUbuntu(cmd, system: system, timeoutSeconds: 25)
        isAgySignedIn = false
        agyAccountSummary = ""
        agyAuthURL = nil
        agyAuthStatus = "Signed out. Tap 'Sign in with Google' to connect another account."
    }

    func startAgyInAppLogin(system: LinuxSystem, forceSwitchAccount: Bool = false) {
        cancelAgyLogin()
        guard system.state == .running else {
            agyAuthStatus = "Ubuntu VM is not running yet."
            return
        }
        isAgyAuthRunning = true
        agyAuthURL = nil
        agyAuthNeedsManualCode = false
        agyAuthForwardedPort = nil
        agyAuthStatus = forceSwitchAccount ? "Đang đổi tài khoản Google..." : "Đang chuẩn bị đăng nhập agy..."

        agyAuthTask = Task { @MainActor in
            defer {
                if let port = self.agyAuthForwardedPort {
                    system.network.setForwarding(ContainerPort(.tcp, port), enabled: false)
                    self.agyAuthForwardedPort = nil
                }
            }
            do {
                let logoutStep = forceSwitchAccount ? "TERM=dumb NO_COLOR=1 agy logout >/dev/null 2>&1 || true" : ""
                let cmd = """
                \(Self.ensureAgyBootstrapScript)
                if ! command -v agy >/dev/null 2>&1; then
                    echo "__AGY_INSTALL_FAILED__"
                    exit 1
                fi
                \(logoutStep)
                if TERM=dumb NO_COLOR=1 agy login --status >/dev/null 2>&1; then
                    echo "__AGY_ALREADY_SIGNED_IN__"
                    TERM=dumb NO_COLOR=1 agy login --status 2>&1 || true
                    exit 0
                fi
                echo "__AGY_OAUTH_WAIT__"
                FAKE_BIN="/var/tmp/agy_nobrowser"
                mkdir -p "$FAKE_BIN"
                for b in xdg-open open sensible-browser x-www-browser gio; do
                    ln -sf /bin/true "$FAKE_BIN/$b"
                done
                PATH="$FAKE_BIN:$PATH" BROWSER=/bin/true TERM=dumb NO_COLOR=1 exec agy login
                """
                // Wide 2048-column PTY prevents long Google OAuth2 URLs from wrapping across lines
                let handle = try await system.openSession(columns: 2048, rows: 24, command: cmd)
                let terminal = handle.terminal
                let process = handle.process
                self.agyAuthTerminal = terminal

                let reader = Task.detached { [weak self] in
                    var buffer = ""
                    while let data = await terminal.read() {
                        guard let chunk = String(data: data, encoding: .utf8) else { continue }
                        buffer += Self.stripANSI(chunk).replacingOccurrences(of: "\r", with: "")
                        if buffer.count > 24000 {
                            buffer = String(buffer.suffix(12000))
                        }
                        if buffer.contains("__AGY_INSTALL_FAILED__") {
                            await MainActor.run {
                                self?.agyAuthStatus = "Failed to install agy CLI. Check internet connection."
                            }
                            break
                        }
                        if let url = Self.extractOAuthURL(from: buffer) {
                            await MainActor.run {
                                guard let self, self.agyAuthURL == nil else { return }
                                if let port = Self.extractLoopbackPort(from: url) {
                                    system.network.setForwarding(ContainerPort(.tcp, port), enabled: true)
                                    self.agyAuthForwardedPort = port
                                    self.agyAuthNeedsManualCode = false
                                    self.agyAuthStatus = "Đăng nhập Google xong trình duyệt sẽ tự xác thực (không cần copy mã)."
                                } else {
                                    self.agyAuthNeedsManualCode = true
                                    self.agyAuthStatus = "Đăng nhập Google, copy mã xác nhận rồi quay lại đây để tự dán."
                                }
                                self.agyAuthURL = url
                                self.agyAuthURLTrigger &+= 1
                            }
                        }
                    }
                    return buffer
                }

                let termStatus = await process.termination
                terminal.close()
                let finalBuffer = await reader.value
                self.agyAuthTerminal = nil
                self.isAgyAuthRunning = false

                await refreshAgyAuthStatus(system: system)
                if self.isAgySignedIn {
                    self.agyAuthURL = nil
                    self.switchProvider(.antigravityCLI, system: system)
                    self.agyAuthStatus = "Signed in (\(self.agyAccountSummary)). Antigravity CLI activated!"
                } else if case let .exited(code) = termStatus, code != 0, !Task.isCancelled {
                    let tail = finalBuffer.components(separatedBy: "\n")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty && !$0.hasPrefix("__AGY_") }
                        .suffix(3)
                        .joined(separator: " | ")
                    self.agyAuthStatus = tail.isEmpty ? "Login exited (\(code)). Try again." : "Login failed: \(tail)"
                }
            } catch {
                self.agyAuthTerminal = nil
                self.isAgyAuthRunning = false
                if !Task.isCancelled {
                    self.agyAuthStatus = "Login error: \(error.localizedDescription)"
                }
            }
        }
    }

    nonisolated static func extractOAuthURL(from text: String) -> URL? {
        let patterns = [
            #"https://accounts\.google\.com/[^\s\r\n"'<>]+"#,
            #"https://[^\s\r\n"'<>]*(?:oauth|auth|signin|login)[^\s\r\n"'<>]+"#
        ]
        for pat in patterns {
            if let range = text.range(of: pat, options: .regularExpression) {
                let raw = String(text[range]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;)"))
                if let url = URL(string: raw) {
                    return url
                }
            }
        }
        return nil
    }

    nonisolated static func extractLoopbackPort(from url: URL) -> UInt16? {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let redirectRaw = items.first(where: { $0.name == "redirect_uri" })?.value,
              let redirectComps = URLComponents(string: redirectRaw),
              let host = redirectComps.host?.lowercased(),
              host == "127.0.0.1" || host == "localhost" || host == "::1",
              let port = redirectComps.port,
              port > 0, port <= 65535 else {
            return nil
        }
        return UInt16(port)
    }

    nonisolated static func extractOAuthCode(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if (trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")),
           let comps = URLComponents(string: trimmed),
           let codeItem = comps.queryItems?.first(where: { $0.name == "code" })?.value,
           !codeItem.isEmpty {
            return codeItem
        }
        return trimmed
    }

    nonisolated static func looksLikeClipboardOAuthCode(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let extracted = extractOAuthCode(from: raw)
        guard extracted.count >= 16, extracted.count <= 512 else { return nil }
        if extracted.contains(" ") || extracted.contains("\n") || extracted.contains("\t") {
            return nil
        }
        if extracted.hasPrefix("http://") || extracted.hasPrefix("https://") {
            return nil
        }
        // Google OAuth authorization codes commonly start with "4/" or contain URL-safe token chars
        if extracted.hasPrefix("4/") {
            return extracted
        }
        return nil
    }

    func submitAgyAuthCode(_ rawCode: String) {
        let code = Self.extractOAuthCode(from: rawCode)
        guard !code.isEmpty, let terminal = agyAuthTerminal else { return }
        agyAuthStatus = "Verifying authorization code with Google..."
        Task.detached {
            await terminal.write(Data((code + "\r").utf8))
        }
    }

    func cancelAgyLogin() {
        agyAuthTask?.cancel()
        agyAuthTask = nil
        agyAuthTerminal?.close()
        agyAuthTerminal = nil
        isAgyAuthRunning = false
    }

    func fetchAgyModels(system: LinuxSystem) async {
        guard system.state == .running else { return }
        let cmd = """
        export PATH="$HOME/.local/bin:$HOME/.antigravity/bin:/usr/local/bin:/run/host-bin:$PATH"
        export AGY_CLI_DISABLE_AUTO_UPDATE=true
        if command -v agy >/dev/null 2>&1; then
            echo "__AGY_MODELS_BEGIN__"
            TERM=dumb NO_COLOR=1 agy models 2>&1 || true
            echo "__AGY_MODELS_END__"
        fi
        """
        let raw = await runInUbuntu(cmd, system: system, timeoutSeconds: 25)
        let clean = Self.stripANSI(raw).replacingOccurrences(of: "\r", with: "")
        guard let b = clean.range(of: "__AGY_MODELS_BEGIN__"),
              let e = clean.range(of: "__AGY_MODELS_END__"),
              b.upperBound < e.lowerBound else {
            return
        }
        let body = String(clean[b.upperBound..<e.lowerBound])
        let parsed = Self.parseAgyModelsOutput(body)

        var merged: [String] = ["agy-default"]
        if !parsed.isEmpty {
            for m in parsed where !merged.contains(m) {
                merged.append(m)
            }
        } else {
            for fallback in AGAIProvider.antigravityCLI.defaultModels where !merged.contains(fallback) {
                merged.append(fallback)
            }
        }
        let currentSaved = savedModel(for: .antigravityCLI)
        if !currentSaved.isEmpty, !merged.contains(currentSaved) {
            merged.insert(currentSaved, at: 1)
        }
        providerModels[.antigravityCLI] = merged
        if selectedProvider == .antigravityCLI {
            availableModels = merged
        }
    }

    nonisolated static func parseAgyModelsOutput(_ output: String) -> [String] {
        var results: [String] = []
        let slugRegex = try? NSRegularExpression(
            pattern: #"\b(?:gemini-[a-z0-9.\-]+|claude-[a-z0-9.\-]+|gemma-[a-z0-9.\-]+|gpt-[a-z0-9.\-]+)\b"#,
            options: [.caseInsensitive]
        )

        for rawLine in output.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let lower = line.lowercased()
            if lower.contains("error:") || lower.contains("not signed in") || lower.contains("authentication") {
                continue
            }
            let nsRange = NSRange(line.startIndex..., in: line)
            if let slugRegex {
                for match in slugRegex.matches(in: line, range: nsRange) {
                    if let r = Range(match.range, in: line) {
                        let token = String(line[r]).lowercased()
                        if !results.contains(token) {
                            results.append(token)
                        }
                    }
                }
            }
        }
        return results
    }

    // MARK: - PocketTheos (Dedicated Low-RAM iOS ARM64 Theos Environment)

    func refreshPocketTheosStatus(system: LinuxSystem) async {
        guard system.state == .running else { return }
        let cmd = """
        export PATH="$HOME/.local/bin:/usr/local/bin:$PATH"
        THEOS_DIR="${THEOS:-$HOME/theos}"
        echo "__THEOS_STATUS_BEGIN__"
        if [ -x "$THEOS_DIR/toolchain/linux/iphone/bin/clang" ] && [ -x "$THEOS_DIR/toolchain/linux/iphone/bin/ldid" ] && [ -d "$THEOS_DIR/sdks" ]; then
            SDKS=$(ls -1 "$THEOS_DIR/sdks" 2>/dev/null | grep '\\.sdk$' | tr '\\n' ' ')
            echo "INSTALLED:1"
            echo "SDKS:$SDKS"
        else
            echo "INSTALLED:0"
        fi
        echo "__THEOS_STATUS_END__"
        """
        let raw = await runInUbuntu(cmd, system: system, timeoutSeconds: 15)
        let clean = Self.stripANSI(raw).replacingOccurrences(of: "\r", with: "")
        guard let b = clean.range(of: "__THEOS_STATUS_BEGIN__"),
              let e = clean.range(of: "__THEOS_STATUS_END__"),
              b.upperBound < e.lowerBound else {
            return
        }
        let block = String(clean[b.upperBound..<e.lowerBound])
        if block.contains("INSTALLED:1") {
            isTheosInstalled = true
            let sdksLine = block.components(separatedBy: "\n").first(where: { $0.hasPrefix("SDKS:") }) ?? ""
            let sdks = String(sdksLine.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            theosStatusSummary = sdks.isEmpty ? "Installed ($HOME/theos)" : "Ready • \(sdks)"
        } else {
            isTheosInstalled = false
            theosStatusSummary = "Not installed (Low-RAM PocketTheos ready)"
        }
    }

    func installPocketTheos(sdkVersion: String = "14.5", system: LinuxSystem) async {
        guard !isInstallingTheos else { return }
        guard system.state == .running else {
            theosInstallLog = "Ubuntu VM is not running yet. Boot Ubuntu first."
            return
        }
        isInstallingTheos = true
        theosInstallLog = "[PocketTheos] Starting low-RAM iOS toolchain & SDK installation (iOS \(sdkVersion) SDK)...\n"
        defer {
            isInstallingTheos = false
            system.reclaimMemory()
        }

        let targetUser = system.activeDefaultUser
        let script = Self.buildPocketTheosInstallScript(targetUser: targetUser, sdkVersion: sdkVersion)

        do {
            let handle = try await system.openSession(columns: 160, rows: 32, user: "root", command: script)
            let terminal = handle.terminal
            let process = handle.process

            let reclaimLoop = Task { @MainActor in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    guard !Task.isCancelled else { break }
                    system.reclaimMemory()
                }
            }

            let reader = Task.detached { [weak self] in
                while let data = await terminal.read() {
                    guard let chunk = String(data: data, encoding: .utf8) else { continue }
                    let cleaned = Self.stripANSI(chunk).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                    await MainActor.run {
                        guard let self else { return }
                        self.theosInstallLog += cleaned
                        if self.theosInstallLog.count > 24000 {
                            self.theosInstallLog = String(self.theosInstallLog.suffix(18000))
                        }
                    }
                }
            }

            _ = await process.termination
            reclaimLoop.cancel()
            terminal.close()
            await reader.value
            await refreshPocketTheosStatus(system: system)
        } catch {
            theosInstallLog += "\n[Error] \(error.localizedDescription)\n"
        }
    }

    func runPocketTheosDoctor(system: LinuxSystem) async {
        guard !isInstallingTheos, system.state == .running else { return }
        isInstallingTheos = true
        theosInstallLog = "[PocketTheos] Running toolchain & Mach-O arm64 dylib smoke test...\n"
        defer {
            isInstallingTheos = false
            system.reclaimMemory()
        }
        let out = await runInUbuntu("export PATH=\"$HOME/.local/bin:/usr/local/bin:$PATH\"; pocket-theos doctor", system: system, timeoutSeconds: 120)
        theosInstallLog += Self.stripANSI(out)
        await refreshPocketTheosStatus(system: system)
    }

    func setupAndStartOpenCode(system: LinuxSystem) async -> String {
        let cmd = """
        export PATH="$HOME/.opencode/bin:$HOME/.local/bin:$PATH"
        if ! command -v opencode >/dev/null 2>&1; then
            curl -fsSL https://opencode.ai/install | bash
        fi
        export PATH="$HOME/.opencode/bin:$HOME/.local/bin:$PATH"
        if ! pgrep -f "opencode serve" >/dev/null 2>&1; then
            nohup opencode serve --port 4096 --hostname 0.0.0.0 >/var/tmp/opencode.log 2>&1 &
            sleep 2
        fi
        pgrep -af "opencode serve" || tail -n 10 /var/tmp/opencode.log
        """
        let output = await runInUbuntu(cmd, system: system)
        system.network.setForwarding(ContainerPort(.tcp, 4096), enabled: true)
        await fetchOpenCodeModels(baseOverride: baseURL(for: .opencode))
        return output
    }

    private func fetchOpenCodeModels(baseOverride: String? = nil) async {
        let base = Self.normalizedBaseURL(baseOverride ?? customBaseURL)
        guard let url = URL(string: "\(base)/provider") else { return }
        do {
            let (data, resp) = try await URLSession.shared.data(from: url)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let all = json["all"] as? [[String: Any]] else { return }
            var found: [String] = []
            for item in all {
                guard let pid = item["id"] as? String,
                      let models = item["models"] as? [String: Any] else { continue }
                for mid in models.keys.sorted() {
                    found.append("\(pid)/\(mid)")
                }
            }
            if !found.isEmpty {
                providerModels[.opencode] = found
                if selectedProvider == .opencode {
                    availableModels = found
                    if !found.contains(selectedModel), let first = found.first {
                        selectModel(first, for: .opencode)
                    }
                }
            }
        } catch {
            // Keep defaults if OpenCode server is not running yet
        }
    }

    private func fetchGeminiModels(key: String? = nil) async {
        let activeKey = key ?? apiKey
        guard !activeKey.isEmpty,
              let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models?key=\(activeKey)") else {
            return
        }
        do {
            let (data, resp) = try await URLSession.shared.data(from: url)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let models = json["models"] as? [[String: Any]] else { return }

            let fetched: [String] = models.compactMap { item in
                guard let methods = item["supportedGenerationMethods"] as? [String],
                      methods.contains("generateContent"),
                      let rawName = item["name"] as? String else { return nil }
                let name = rawName.replacingOccurrences(of: "models/", with: "")
                let lower = name.lowercased()
                if lower.contains("tts") || lower.contains("image") || lower.contains("embedding") || lower.contains("aqa") {
                    return nil
                }
                return name
            }
            if !fetched.isEmpty {
                providerModels[.gemini] = fetched
                if selectedProvider == .gemini {
                    availableModels = fetched
                    if !fetched.contains(selectedModel) {
                        let preferred = ["gemini-2.5-flash", "gemini-2.5-pro", "gemini-2.0-flash"]
                        let chosen = preferred.first(where: { fetched.contains($0) }) ?? fetched.first!
                        selectModel(chosen, for: .gemini)
                    }
                }
            }
        } catch {
            // Keep existing defaults if offline
        }
    }

    private func fetchOpenAIModels(provider: AGAIProvider, key: String, baseOverride: String) async {
        let base = Self.normalizedBaseURL(baseOverride)
        guard !key.isEmpty, let url = URL(string: "\(base)/models") else { return }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = json["data"] as? [[String: Any]] else { return }

            let fetched = list.compactMap { $0["id"] as? String }
                .filter { id in
                    let lower = id.lowercased()
                    return !lower.contains("embedding") && !lower.contains("whisper") && !lower.contains("tts") && !lower.contains("dall-e")
                }
                .sorted()
            if !fetched.isEmpty {
                providerModels[provider] = fetched
                if selectedProvider == provider {
                    availableModels = fetched
                    if !fetched.contains(selectedModel) {
                        selectModel(fetched.first!, for: provider)
                    }
                }
            }
        } catch {
            // Keep defaults if endpoint doesn't expose /models
        }
    }

    // MARK: - Session Management

    func newChat() {
        persistCurrentSession()
        let session = AGChatSession(
            id: UUID(),
            title: "New Chat",
            createdAt: Date(),
            updatedAt: Date(),
            model: selectedModel,
            provider: selectedProvider,
            messages: [],
            historyData: Data("[]".utf8)
        )
        sessions.insert(session, at: 0)
        currentSessionID = session.id
        messages = []
        historyContents = []
        errorMessage = nil
        saveSessionsToDisk()
    }

    func selectSession(_ id: UUID) {
        guard id != currentSessionID else { return }
        persistCurrentSession()
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        currentSessionID = session.id
        messages = session.messages
        if let p = session.provider, p != selectedProvider {
            switchProvider(p)
        }
        if !session.model.isEmpty {
            selectModel(session.model)
        }
        errorMessage = nil
        if let decoded = try? JSONSerialization.jsonObject(with: session.historyData) as? [[String: Any]] {
            historyContents = decoded
        } else {
            historyContents = []
        }
    }

    func deleteSession(_ id: UUID) {
        activeTasks[id]?.cancel()
        activeTasks.removeValue(forKey: id)
        thinkingSessionIDs.remove(id)
        activeToolNamesBySession.removeValue(forKey: id)
        openCodeSessionIDs.removeValue(forKey: id)
        if let deleted = sessions.first(where: { $0.id == id }) {
            let cpIDs = deleted.messages.compactMap(\.checkpointID)
            if !cpIDs.isEmpty {
                Task.detached(priority: .utility) {
                    AGWorkspaceCheckpointManager.deleteCheckpoints(cpIDs)
                }
            }
        }
        sessions.removeAll { $0.id == id }
        if currentSessionID == id {
            if let next = sessions.first {
                currentSessionID = next.id
                messages = next.messages
                if let p = next.provider, p != selectedProvider {
                    switchProvider(p)
                }
                if !next.model.isEmpty {
                    selectModel(next.model)
                }
                if let decoded = try? JSONSerialization.jsonObject(with: next.historyData) as? [[String: Any]] {
                    historyContents = decoded
                } else {
                    historyContents = []
                }
            } else {
                currentSessionID = nil
                messages = []
                historyContents = []
            }
        }
        errorMessage = nil
        saveSessionsToDisk()
    }

    func renameSession(_ id: UUID, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].title = trimmed
        sessions[idx].updatedAt = Date()
        saveSessionsToDisk()
    }

    func resetChat() {
        newChat()
    }

    private func deletionEndIndex(startingAt idx: Int) -> Int {
        guard messages[idx].role == "user" else { return idx + 1 }
        var end = idx + 1
        while end < messages.count && messages[end].role != "user" {
            end += 1
        }
        return end
    }

    func deleteMessage(_ id: UUID) {
        guard !isThinking,
              let idx = messages.firstIndex(where: { $0.id == id }) else { return }
        let endIdx = deletionEndIndex(startingAt: idx)
        let removedCPs = messages[idx..<endIdx].compactMap(\.checkpointID)
        messages.removeSubrange(idx..<endIdx)
        if !removedCPs.isEmpty {
            Task.detached(priority: .utility) {
                AGWorkspaceCheckpointManager.deleteCheckpoints(removedCPs)
            }
        }
        rebuildHistoryFromMessages()
        persistCurrentSession()
    }

    func checkpointIDForMessage(_ id: UUID) -> UUID? {
        guard let idx = messages.firstIndex(where: { $0.id == id }) else { return nil }
        if let cp = messages[idx].checkpointID {
            return cp
        }
        if messages[idx].role == "assistant" {
            for j in stride(from: idx - 1, through: 0, by: -1) {
                if messages[j].role == "user" {
                    return messages[j].checkpointID
                }
            }
        }
        return nil
    }

    @discardableResult
    func deleteMessageAndRevert(
        _ id: UUID,
        workspace: AntigravityWorkspace,
        system: LinuxSystem
    ) async -> (text: String, images: [Data])? {
        guard !isThinking,
              let idx = messages.firstIndex(where: { $0.id == id }) else { return nil }

        var cutIndex = idx
        var targetCheckpointID = messages[idx].checkpointID
        if targetCheckpointID == nil && messages[idx].role == "assistant" {
            for j in stride(from: idx - 1, through: 0, by: -1) {
                if messages[j].role == "user" {
                    if let cp = messages[j].checkpointID {
                        targetCheckpointID = cp
                        cutIndex = j
                    }
                    break
                }
            }
        }

        let revertedPrompt: (text: String, images: [Data])? = messages[cutIndex].role == "user"
            ? (text: messages[cutIndex].text, images: messages[cutIndex].attachedImages ?? [])
            : nil

        if let cpID = targetCheckpointID {
            await revertToCheckpoint(cpID, workspace: workspace, system: system)
            let obsoleteCPs = messages[cutIndex...].compactMap(\.checkpointID)
            messages.removeSubrange(cutIndex...)
            await cleanupCheckpoints(obsoleteCPs, system: system)
        } else {
            let endIdx = deletionEndIndex(startingAt: idx)
            messages.removeSubrange(idx..<endIdx)
        }

        rebuildHistoryFromMessages()
        persistCurrentSession()
        return revertedPrompt
    }

    private func revertToCheckpoint(
        _ checkpointID: UUID,
        workspace: AntigravityWorkspace,
        system: LinuxSystem
    ) async {
        let rootURL = workspace.rootURL
        let restored = await Task.detached(priority: .userInitiated) {
            AGWorkspaceCheckpointManager.restoreWorkspace(rootURL: rootURL, checkpointID: checkpointID)
        }.value
        if restored {
            workspace.refresh()
        }
        if system.state == .running {
            await restoreUbuntuCheckpoint(checkpointID, system: system)
        }
    }

    private func cleanupCheckpoints(_ ids: [UUID], system: LinuxSystem) async {
        guard !ids.isEmpty else { return }
        await Task.detached(priority: .utility) {
            AGWorkspaceCheckpointManager.deleteCheckpoints(ids)
        }.value
        if system.state == .running {
            let paths = ids.map { Self.shellQuote("/var/tmp/ag_checkpoints/\($0.uuidString)") }.joined(separator: " ")
            _ = await runInUbuntu("rm -rf \(paths)", system: system, timeoutSeconds: 15)
        }
    }

    private static let ubuntuCheckpointFindFilter = """
    \\( -path './.antigravity' -o -path './.local' -o -path './.cache' -o -path './.npm' -o -path './.config' -o -path './.opencode' -o -path './.ssh' -o -path './.gnupg' -o -path './theos' -o -path '*/.git' -o -path '*/node_modules' -o -path '*/.theos' -o -path '*/.build' -o -path '*/packages' \\) -prune -o -type f -size -5120k ! -name '*.deb' ! -name '*.ipa' ! -name '*.zip' ! -name '*.tar*' -print
    """

    private func captureUbuntuCheckpoint(_ checkpointID: UUID, system: LinuxSystem) async {
        let cpDir = "/var/tmp/ag_checkpoints/\(checkpointID.uuidString)"
        let script = """
        CP_DIR=\(Self.shellQuote(cpDir))
        mkdir -p "$CP_DIR"
        cd "$HOME" || exit 0
        find . \(Self.ubuntuCheckpointFindFilter) > "$CP_DIR/files.txt" 2>/dev/null || true
        if [ -s "$CP_DIR/files.txt" ]; then
            tar -cf "$CP_DIR/snapshot.tar" -T "$CP_DIR/files.txt" 2>/dev/null || true
        fi
        """
        _ = await runInUbuntu(script, system: system, timeoutSeconds: 30)
    }

    private func restoreUbuntuCheckpoint(_ checkpointID: UUID, system: LinuxSystem) async {
        let cpDir = "/var/tmp/ag_checkpoints/\(checkpointID.uuidString)"
        let script = """
        CP_DIR=\(Self.shellQuote(cpDir))
        [ -d "$CP_DIR" ] || exit 0
        cd "$HOME" || exit 0
        find . \(Self.ubuntuCheckpointFindFilter) > "$CP_DIR/current.txt" 2>/dev/null || true
        if [ -s "$CP_DIR/files.txt" ]; then
            grep -Fxvf "$CP_DIR/files.txt" "$CP_DIR/current.txt" | while IFS= read -r f; do
                rm -f "$f"
            done
        else
            while IFS= read -r f; do
                rm -f "$f"
            done < "$CP_DIR/current.txt"
        fi
        if [ -s "$CP_DIR/snapshot.tar" ]; then
            tar -xf "$CP_DIR/snapshot.tar" -C "$HOME" 2>/dev/null || true
        fi
        rm -f "$CP_DIR/current.txt"
        """
        _ = await runInUbuntu(script, system: system, timeoutSeconds: 30)
    }

    private func rebuildHistoryFromMessages() {
        historyContents = messages.map { msg in
            let role = msg.role == "assistant" ? "model" : "user"
            return ["role": role, "parts": [["text": msg.text]]]
        }
    }

    private func requestNotificationPermissionIfNeeded() {
        let center = UNUserNotificationCenter.current()
        if center.delegate == nil {
            center.delegate = AGUserNotificationDelegate.shared
        }
        Task {
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            }
        }
    }

    private func postCompletionNotification(reply: String) {
        let center = UNUserNotificationCenter.current()
        if center.delegate == nil {
            center.delegate = AGUserNotificationDelegate.shared
        }
        let cleaned = reply
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let preview: String
        if cleaned.isEmpty {
            preview = "AI Agent has finished responding."
        } else if cleaned.count > 160 {
            preview = String(cleaned.prefix(160)) + "..."
        } else {
            preview = cleaned
        }

        let title = currentSessionTitle == "New Chat" ? "Antigravity Agent" : currentSessionTitle
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = preview
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "ag-reply-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        Task {
            do {
                let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
                guard granted else { return }
                try await center.add(request)
            } catch {
                // Ignore notification delivery errors
            }
        }
    }

    private func ensureActiveSession(firstPrompt: String) {
        if currentSessionID == nil || !sessions.contains(where: { $0.id == currentSessionID }) {
            let title = Self.deriveTitle(from: firstPrompt)
            let session = AGChatSession(
                id: UUID(),
                title: title,
                createdAt: Date(),
                updatedAt: Date(),
                model: selectedModel,
                provider: selectedProvider,
                messages: [],
                historyData: Data("[]".utf8)
            )
            sessions.insert(session, at: 0)
            currentSessionID = session.id
        } else if let id = currentSessionID,
                  let idx = sessions.firstIndex(where: { $0.id == id }),
                  sessions[idx].messages.isEmpty,
                  sessions[idx].title == "New Chat" {
            sessions[idx].title = Self.deriveTitle(from: firstPrompt)
        }
    }

    private func persistCurrentSession() {
        guard let id = currentSessionID else { return }
        persistSession(id)
    }

    private func persistSession(
        _ sessionID: UUID,
        history: [[String: Any]]? = nil,
        model: String? = nil,
        provider: AGAIProvider? = nil
    ) {
        guard let idx = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        if sessionID == currentSessionID {
            if let history {
                historyContents = history
            }
            trimHistoryIfNeeded()
            sessions[idx].messages = messages
            sessions[idx].model = model ?? selectedModel
            sessions[idx].provider = provider ?? selectedProvider
            if let encoded = try? JSONSerialization.data(withJSONObject: historyContents) {
                sessions[idx].historyData = encoded
            }
        } else {
            if let history {
                let trimmed = Self.trimmedHistory(history)
                if let encoded = try? JSONSerialization.data(withJSONObject: trimmed) {
                    sessions[idx].historyData = encoded
                }
            }
            if let model {
                sessions[idx].model = model
            }
            if let provider {
                sessions[idx].provider = provider
            }
        }
        sessions[idx].updatedAt = Date()
        sessions.sort { $0.updatedAt > $1.updatedAt }
        saveSessionsToDisk()
    }

    private func sessionMessages(for sessionID: UUID) -> [AGChatMessage] {
        if currentSessionID == sessionID {
            return messages
        }
        return sessions.first(where: { $0.id == sessionID })?.messages ?? []
    }

    private func sessionHistoryContents(for sessionID: UUID) -> [[String: Any]] {
        if currentSessionID == sessionID {
            return historyContents
        }
        guard let data = sessions.first(where: { $0.id == sessionID })?.historyData,
              let decoded = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return decoded
    }

    private func appendMessage(_ message: AGChatMessage, to sessionID: UUID) {
        if currentSessionID == sessionID {
            messages.append(message)
        } else if let idx = sessions.firstIndex(where: { $0.id == sessionID }) {
            sessions[idx].messages.append(message)
            sessions[idx].updatedAt = Date()
        }
    }

    private func updateMessage(id messageID: UUID, in sessionID: UUID, mutate: (inout AGChatMessage) -> Void) {
        if currentSessionID == sessionID {
            if let idx = messages.firstIndex(where: { $0.id == messageID }) {
                mutate(&messages[idx])
            }
        } else if let sIdx = sessions.firstIndex(where: { $0.id == sessionID }),
                  let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == messageID }) {
            mutate(&sessions[sIdx].messages[mIdx])
        }
    }

    private func removeEmptyMessage(id messageID: UUID, in sessionID: UUID) {
        if currentSessionID == sessionID {
            if let idx = messages.firstIndex(where: { $0.id == messageID }),
               messages[idx].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                messages.remove(at: idx)
            }
        } else if let sIdx = sessions.firstIndex(where: { $0.id == sessionID }),
                  let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == messageID }),
                  sessions[sIdx].messages[mIdx].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sessions[sIdx].messages.remove(at: mIdx)
        }
    }

    private func upsertFinalAssistantMessage(streamID: UUID, text: String, tools: [String], in sessionID: UUID) {
        if currentSessionID == sessionID {
            if let idx = messages.firstIndex(where: { $0.id == streamID }) {
                messages[idx].text = text
                messages[idx].tools = tools
            } else {
                messages.append(AGChatMessage(role: "assistant", text: text, tools: tools))
            }
        } else if let sIdx = sessions.firstIndex(where: { $0.id == sessionID }) {
            if let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == streamID }) {
                sessions[sIdx].messages[mIdx].text = text
                sessions[sIdx].messages[mIdx].tools = tools
            } else {
                sessions[sIdx].messages.append(AGChatMessage(role: "assistant", text: text, tools: tools))
            }
            sessions[sIdx].updatedAt = Date()
        }
    }

    private func setError(_ message: String, for sessionID: UUID) {
        if currentSessionID == sessionID {
            errorMessage = message
        } else {
            appendMessage(AGChatMessage(role: "assistant", text: "⚠️ \(message)"), to: sessionID)
        }
    }

    private func trimHistoryIfNeeded() {
        historyContents = Self.trimmedHistory(historyContents)
    }

    private static func trimmedHistory(_ history: [[String: Any]]) -> [[String: Any]] {
        var result = history
        let maxEntries = 32
        if result.count > maxEntries {
            result = Array(result.suffix(maxEntries))
        }
        // Strip heavy inlineData base64 image payloads from older turns so RAM/sessions.json stay lean.
        let keepRawImagesFrom = max(0, result.count - 2)
        for i in 0..<keepRawImagesFrom {
            guard var parts = result[i]["parts"] as? [[String: Any]] else { continue }
            var changed = false
            for j in parts.indices where parts[j]["inlineData"] != nil {
                parts[j] = ["text": "[image omitted from older history]"]
                changed = true
            }
            if changed {
                result[i]["parts"] = parts
            }
        }
        return result
    }

    private func loadSessions() {
        guard let data = try? Data(contentsOf: sessionsFileURL),
              let decoded = try? JSONDecoder().decode([AGChatSession].self, from: data),
              !decoded.isEmpty else {
            return
        }
        sessions = decoded.sorted { $0.updatedAt > $1.updatedAt }
        if let first = sessions.first {
            currentSessionID = first.id
            messages = first.messages
            if let p = first.provider, p != selectedProvider {
                switchProvider(p)
            }
            if !first.model.isEmpty {
                selectModel(first.model)
            }
            if let hist = try? JSONSerialization.jsonObject(with: first.historyData) as? [[String: Any]] {
                historyContents = hist
            }
        }
    }

    private func saveSessionsToDisk() {
        let snapshot = sessions
        let url = sessionsFileURL
        persistenceQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    private static func deriveTitle(from prompt: String) -> String {
        let singleLine = prompt
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if singleLine.isEmpty { return "New Chat" }
        if singleLine.count <= 36 { return singleLine }
        return String(singleLine.prefix(36)) + "..."
    }

    // MARK: - Messaging & Tool Calling

    func send(
        _ prompt: String,
        attachedFiles: [String] = [],
        attachedImages: [Data] = [],
        workspace: AntigravityWorkspace,
        system: LinuxSystem
    ) async {
        let clean = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!clean.isEmpty || !attachedFiles.isEmpty || !attachedImages.isEmpty), !isThinking else { return }
        if selectedProvider.requiresAPIKey && apiKey.isEmpty {
            errorMessage = AGL10n.t(
                "Tap the key icon above to set your \(selectedProvider.displayName) API Key.",
                "Nhấn biểu tượng chìa khoá ở trên để nhập API Key cho \(selectedProvider.displayName)."
            )
            return
        }

        errorMessage = nil
        requestNotificationPermissionIfNeeded()

        let displayPrompt = clean.isEmpty ? (attachedImages.isEmpty ? "Analyze attached files." : "Analyze attached image(s).") : clean
        ensureActiveSession(firstPrompt: displayPrompt)
        guard let targetSessionID = currentSessionID else { return }

        let runProvider = selectedProvider
        var runModel = selectedModel
        let runAPIKey = apiKey
        let runBaseURL = customBaseURL

        thinkingSessionIDs.insert(targetSessionID)
        activeToolNamesBySession.removeValue(forKey: targetSessionID)

        let checkpointID = UUID()
        let rootURL = workspace.rootURL
        await Task.detached(priority: .userInitiated) {
            AGWorkspaceCheckpointManager.captureWorkspace(rootURL: rootURL, checkpointID: checkpointID)
        }.value
        if system.state == .running {
            await captureUbuntuCheckpoint(checkpointID, system: system)
        }

        guard thinkingSessionIDs.contains(targetSessionID),
              sessions.contains(where: { $0.id == targetSessionID }) else {
            return
        }

        let priorMessages = sessionMessages(for: targetSessionID)
        appendMessage(AGChatMessage(
            role: "user",
            text: displayPrompt,
            tools: [],
            attachedFiles: attachedFiles,
            attachedImages: attachedImages.isEmpty ? nil : attachedImages,
            checkpointID: checkpointID
        ), to: targetSessionID)

        var sessionHistory = sessionHistoryContents(for: targetSessionID)
        let savedHistoryCount = sessionHistory.count
        let enrichedPrompt = await buildEnrichedPrompt(displayPrompt, attachedFiles: attachedFiles, workspace: workspace, system: system)

        guard thinkingSessionIDs.contains(targetSessionID),
              sessions.contains(where: { $0.id == targetSessionID }) else {
            return
        }

        let task = Task { @MainActor in
            var activeTools: [String] = []
            var completedSuccessfully = false
            var finalReplyForNotification: String?

            defer {
                if !completedSuccessfully {
                    sessionHistory = Array(sessionHistory.prefix(savedHistoryCount))
                }
                thinkingSessionIDs.remove(targetSessionID)
                activeToolNamesBySession.removeValue(forKey: targetSessionID)
                activeTasks.removeValue(forKey: targetSessionID)
                if sessions.contains(where: { $0.id == targetSessionID }) {
                    persistSession(
                        targetSessionID,
                        history: runProvider == .gemini ? sessionHistory : nil,
                        model: runModel,
                        provider: runProvider
                    )
                }
                if completedSuccessfully {
                    postCompletionNotification(reply: finalReplyForNotification ?? "")
                }
            }

            if runProvider == .antigravityCLI {
                do {
                    let activeLabel = runModel == "agy-default" ? "default" : runModel
                    activeToolNamesBySession[targetSessionID] = "agy · \(activeLabel)"
                    let placeholder = AGChatMessage(role: "assistant", text: "", tools: ["agy · \(activeLabel)"])
                    let streamID = placeholder.id
                    appendMessage(placeholder, to: targetSessionID)
                    do {
                        let (reply, usedModel) = try await sendViaAntigravityCLI(
                            prompt: enrichedPrompt,
                            attachedImages: attachedImages,
                            priorMessages: priorMessages,
                            model: runModel,
                            apiKey: runAPIKey,
                            system: system,
                            onUpdate: { [weak self] partial in
                                self?.updateMessage(id: streamID, in: targetSessionID) { $0.text = partial }
                            }
                        )
                        upsertFinalAssistantMessage(streamID: streamID, text: reply, tools: ["agy · \(usedModel)"], in: targetSessionID)
                        finalReplyForNotification = reply
                        completedSuccessfully = true
                        return
                    } catch {
                        removeEmptyMessage(id: streamID, in: targetSessionID)
                        throw error
                    }
                } catch is CancellationError {
                    return
                } catch {
                    setError(error.localizedDescription, for: targetSessionID)
                    return
                }
            } else if runProvider == .opencode {
                do {
                    system.network.setForwarding(ContainerPort(.tcp, 4096), enabled: true)
                    let reply = try await sendViaOpenCode(
                        prompt: enrichedPrompt,
                        sessionID: targetSessionID,
                        model: runModel,
                        baseURL: runBaseURL,
                        system: system
                    )
                    appendMessage(AGChatMessage(role: "assistant", text: reply, tools: ["opencode"]), to: targetSessionID)
                    finalReplyForNotification = reply
                    completedSuccessfully = true
                    return
                } catch is CancellationError {
                    return
                } catch {
                    setError(error.localizedDescription, for: targetSessionID)
                    return
                }
            } else if runProvider == .gemini {
                var userParts: [[String: Any]] = [["text": enrichedPrompt]]
                for imgData in attachedImages {
                    userParts.append([
                        "inlineData": [
                            "mimeType": "image/jpeg",
                            "data": imgData.base64EncodedString()
                        ]
                    ])
                }
                sessionHistory.append(["role": "user", "parts": userParts])
                persistSession(targetSessionID, history: sessionHistory, model: runModel, provider: runProvider)

                let placeholder = AGChatMessage(role: "assistant", text: "", tools: activeTools)
                let streamID = placeholder.id
                appendMessage(placeholder, to: targetSessionID)

                let maxToolIterations = 25
                for _ in 0..<maxToolIterations {
                    if Task.isCancelled {
                        removeEmptyMessage(id: streamID, in: targetSessionID)
                        return
                    }
                    do {
                        let (response, resolvedModel) = try await callGeminiWithRetry(
                            workspace: workspace,
                            history: sessionHistory,
                            model: runModel,
                            apiKey: runAPIKey
                        ) { [weak self] partial in
                            self?.updateMessage(id: streamID, in: targetSessionID) { $0.text = partial }
                        }
                        if resolvedModel != runModel {
                            runModel = resolvedModel
                            if currentSessionID == targetSessionID && selectedProvider == .gemini {
                                selectModel(resolvedModel)
                            }
                        }
                        if Task.isCancelled {
                            removeEmptyMessage(id: streamID, in: targetSessionID)
                            return
                        }

                        guard let candidates = response["candidates"] as? [[String: Any]],
                              let content = candidates.first?["content"] as? [String: Any],
                              let parts = content["parts"] as? [[String: Any]] else {
                            removeEmptyMessage(id: streamID, in: targetSessionID)
                            setError(AGL10n.t("Empty response from Gemini API.", "API Gemini trả về phản hồi rỗng."), for: targetSessionID)
                            return
                        }

                        sessionHistory.append(["role": "model", "parts": parts])

                        var functionCalls: [(name: String, args: [String: Any])] = []
                        var textChunks: [String] = []

                        for part in parts {
                            if let txt = part["text"] as? String, !txt.isEmpty {
                                textChunks.append(txt)
                            }
                            if let fc = part["functionCall"] as? [String: Any],
                               let name = fc["name"] as? String {
                                functionCalls.append((name: name, args: fc["args"] as? [String: Any] ?? [:]))
                            }
                        }

                        if functionCalls.isEmpty {
                            let finalText = textChunks.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                            upsertFinalAssistantMessage(streamID: streamID, text: finalText, tools: activeTools, in: targetSessionID)
                            finalReplyForNotification = finalText
                            completedSuccessfully = true
                            return
                        }

                        var responseParts: [[String: Any]] = []
                        for call in functionCalls {
                            if Task.isCancelled { return }
                            activeTools.append(call.name)
                            activeToolNamesBySession[targetSessionID] = call.name
                            updateMessage(id: streamID, in: targetSessionID) { $0.tools = activeTools }
                            let result = await executeTool(
                                name: call.name,
                                args: call.args,
                                workspace: workspace,
                                system: system
                            ) { [weak self] diff in
                                self?.updateMessage(id: streamID, in: targetSessionID) {
                                    var list = $0.diffs ?? []
                                    list.append(diff)
                                    $0.diffs = list
                                }
                            }
                            responseParts.append([
                                "functionResponse": [
                                    "name": call.name,
                                    "response": ["result": result]
                                ]
                            ])
                        }
                        sessionHistory.append(["role": "user", "parts": responseParts])
                    } catch is CancellationError {
                        removeEmptyMessage(id: streamID, in: targetSessionID)
                        return
                    } catch {
                        removeEmptyMessage(id: streamID, in: targetSessionID)
                        setError(error.localizedDescription, for: targetSessionID)
                        return
                    }
                }
                removeEmptyMessage(id: streamID, in: targetSessionID)
                setError(AGL10n.t(
                    "Reached max tool iterations (\(maxToolIterations)). The model kept calling tools without a final reply.",
                    "Đã đạt giới hạn \(maxToolIterations) lượt gọi công cụ liên tiếp mà AI chưa trả lời xong."
                ), for: targetSessionID)
            } else {
                var openAIMessages: [[String: Any]] = [
                    ["role": "system", "content": buildSystemPrompt(workspace: workspace)]
                ]
                for msg in priorMessages {
                    let role = msg.role == "assistant" ? "assistant" : "user"
                    openAIMessages.append(["role": role, "content": msg.text])
                }
                if attachedImages.isEmpty {
                    openAIMessages.append(["role": "user", "content": enrichedPrompt])
                } else {
                    var contentItems: [[String: Any]] = [["type": "text", "text": enrichedPrompt]]
                    for imgData in attachedImages {
                        contentItems.append([
                            "type": "image_url",
                            "image_url": ["url": "data:image/jpeg;base64,\(imgData.base64EncodedString())"]
                        ])
                    }
                    openAIMessages.append(["role": "user", "content": contentItems])
                }
                persistSession(targetSessionID, model: runModel, provider: runProvider)

                let placeholder = AGChatMessage(role: "assistant", text: "", tools: activeTools)
                let streamID = placeholder.id
                appendMessage(placeholder, to: targetSessionID)

                let maxToolIterations = 25
                for _ in 0..<maxToolIterations {
                    if Task.isCancelled {
                        removeEmptyMessage(id: streamID, in: targetSessionID)
                        return
                    }
                    do {
                        let response = try await callOpenAICompatible(
                            messages: openAIMessages,
                            model: runModel,
                            apiKey: runAPIKey,
                            baseURL: runBaseURL
                        ) { [weak self] partial in
                            self?.updateMessage(id: streamID, in: targetSessionID) { $0.text = partial }
                        }
                        if Task.isCancelled {
                            removeEmptyMessage(id: streamID, in: targetSessionID)
                            return
                        }

                        guard let choices = response["choices"] as? [[String: Any]],
                              let message = choices.first?["message"] as? [String: Any] else {
                            removeEmptyMessage(id: streamID, in: targetSessionID)
                            setError(AGL10n.t(
                                "Empty response from \(runProvider.displayName) API.",
                                "API \(runProvider.displayName) trả về phản hồi rỗng."
                            ), for: targetSessionID)
                            return
                        }

                        let textContent = (message["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let toolCalls = message["tool_calls"] as? [[String: Any]] ?? []

                        if toolCalls.isEmpty {
                            upsertFinalAssistantMessage(streamID: streamID, text: textContent, tools: activeTools, in: targetSessionID)
                            finalReplyForNotification = textContent
                            completedSuccessfully = true
                            return
                        }

                        var assistantEntry: [String: Any] = [
                            "role": "assistant",
                            "tool_calls": toolCalls
                        ]
                        if let content = message["content"] as? String {
                            assistantEntry["content"] = content
                        }
                        if let reasoning = message["reasoning_content"] as? String {
                            assistantEntry["reasoning_content"] = reasoning
                        }
                        openAIMessages.append(assistantEntry)

                        for tc in toolCalls {
                            if Task.isCancelled { return }
                            let callID = tc["id"] as? String ?? UUID().uuidString
                            let fn = tc["function"] as? [String: Any] ?? [:]
                            let name = fn["name"] as? String ?? ""
                            let rawArgs = fn["arguments"] as? String ?? "{}"
                            let args = (try? JSONSerialization.jsonObject(with: Data(rawArgs.utf8)) as? [String: Any]) ?? [:]

                            activeTools.append(name)
                            activeToolNamesBySession[targetSessionID] = name
                            updateMessage(id: streamID, in: targetSessionID) { $0.tools = activeTools }
                            let result = await executeTool(
                                name: name,
                                args: args,
                                workspace: workspace,
                                system: system
                            ) { [weak self] diff in
                                self?.updateMessage(id: streamID, in: targetSessionID) {
                                    var list = $0.diffs ?? []
                                    list.append(diff)
                                    $0.diffs = list
                                }
                            }
                            openAIMessages.append([
                                "role": "tool",
                                "tool_call_id": callID,
                                "content": result
                            ])
                        }
                    } catch is CancellationError {
                        removeEmptyMessage(id: streamID, in: targetSessionID)
                        return
                    } catch {
                        removeEmptyMessage(id: streamID, in: targetSessionID)
                        setError(error.localizedDescription, for: targetSessionID)
                        return
                    }
                }
                removeEmptyMessage(id: streamID, in: targetSessionID)
                setError(AGL10n.t(
                    "Reached max tool iterations (\(maxToolIterations)). The model kept calling tools without a final reply.",
                    "Đã đạt giới hạn \(maxToolIterations) lượt gọi công cụ liên tiếp mà AI chưa trả lời xong."
                ), for: targetSessionID)
            }
        }

        activeTasks[targetSessionID] = task
        await task.value
    }

    private func buildSystemPrompt(workspace: AntigravityWorkspace) -> String {
        let skillList = workspace.skills.map { "- /\($0.name): \($0.description)" }.joined(separator: "\n")
        return """
        You are Antigravity running locally on iOS inside Swipterm (Ubuntu ARM64).
        \(workspace.rulesContent)
        Available custom skills in .agent/skills:
        \(skillList.isEmpty ? "(none)" : skillList)
        Use list_dir/read_file/write_file/edit_file/search_files/extract_archive for Documents/Workspace, web_search/fetch_url for online docs & search, and run_command to execute inside Ubuntu.
        """
    }

    private func buildEnrichedPrompt(
        _ prompt: String,
        attachedFiles: [String],
        workspace: AntigravityWorkspace,
        system: LinuxSystem
    ) async -> String {
        var blocks: [String] = [prompt]

        let tokens = prompt.split(whereSeparator: { $0.isWhitespace })
        let matchedSkills = workspace.skills.filter { skill in
            tokens.contains { $0 == "/\(skill.name)" }
        }
        if !matchedSkills.isEmpty {
            for skill in matchedSkills {
                blocks.append("""
                <invoked_skill name="\(skill.name)">
                \(skill.body)
                </invoked_skill>
                """)
            }
        }

        if !attachedFiles.isEmpty {
            for relPath in attachedFiles {
                if relPath.hasPrefix("/"), let fs = system.guestFileSystem,
                   let data = try? await fs.contents(of: relPath),
                   let content = String(data: data, encoding: .utf8) {
                    let clipped = content.count > 24000
                        ? String(content.prefix(24000)) + "\n...[truncated]"
                        : content
                    blocks.append("""
                    <attached_file path="\(relPath)">
                    \(clipped)
                    </attached_file>
                    """)
                } else if relPath.hasPrefix("/") {
                    blocks.append("<attached_file path=\"\(relPath)\">[Binary or unreadable file in Ubuntu at \(relPath)]</attached_file>")
                } else if let content = try? workspace.readFile(relPath) {
                    let clipped = content.count > 24000
                        ? String(content.prefix(24000)) + "\n...[truncated]"
                        : content
                    blocks.append("""
                    <attached_file path="\(relPath)">
                    \(clipped)
                    </attached_file>
                    """)
                } else {
                    blocks.append("<attached_file path=\"\(relPath)\">[Binary or non-UTF8 file in Documents/Workspace/\(relPath)]</attached_file>")
                }
            }
        }

        return blocks.joined(separator: "\n\n")
    }

    private func executeTool(
        name: String,
        args: [String: Any],
        workspace: AntigravityWorkspace,
        system: LinuxSystem,
        onDiff: ((AGFileDiff) -> Void)? = nil
    ) async -> String {
        do {
            switch name {
            case "list_dir":
                let path = args["path"] as? String ?? ""
                let items = try workspace.listDir(path)
                return items.map { ($0.isDirectory ? "[DIR] " : "[FILE] ") + $0.relativePath }.joined(separator: "\n")
            case "read_file":
                let path = args["path"] as? String ?? ""
                return try workspace.readFile(path)
            case "write_file":
                let path = args["path"] as? String ?? ""
                let content = args["content"] as? String ?? ""
                let prev = (try? workspace.readFile(path)) ?? ""
                try workspace.writeFile(path, content: content)
                if let diff = Self.buildFileDiff(path: path, oldText: prev, newText: content) {
                    onDiff?(diff)
                }
                return "Wrote \(path)"
            case "edit_file":
                let path = args["path"] as? String ?? ""
                let target = args["target"] as? String ?? ""
                let replacement = args["replacement"] as? String ?? ""
                let prev = (try? workspace.readFile(path)) ?? ""
                try workspace.editFile(path, target: target, replacement: replacement)
                let next = (try? workspace.readFile(path)) ?? ""
                if let diff = Self.buildFileDiff(path: path, oldText: prev, newText: next) {
                    onDiff?(diff)
                }
                return "Edited \(path)"
            case "search_files":
                let query = args["query"] as? String ?? ""
                let hits = workspace.searchFiles(query: query)
                return hits.isEmpty ? "No matches." : hits.joined(separator: "\n")
            case "extract_archive":
                let path = args["path"] as? String ?? ""
                let dest = try workspace.extractArchive(path)
                return "Extracted \(path) -> \(dest)"
            case "run_command":
                let cmd = args["command"] as? String ?? ""
                return await runInUbuntu(cmd, system: system)
            case "web_search":
                let query = args["query"] as? String ?? ""
                return await performWebSearch(query: query)
            case "fetch_url":
                let url = args["url"] as? String ?? ""
                return await performFetchURL(urlString: url)
            default:
                return "Unknown tool: \(name)"
            }
        } catch {
            return "Tool error: \(error.localizedDescription)"
        }
    }

    private static func buildFileDiff(path: String, oldText: String, newText: String, maxLines: Int = 140) -> AGFileDiff? {
        guard oldText != newText else { return nil }
        let oldLines = oldText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let newLines = newText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let diff = newLines.difference(from: oldLines)

        var removedIndices = Set<Int>()
        var insertedIndices = Set<Int>()
        for change in diff {
            switch change {
            case let .remove(offset, _, _):
                removedIndices.insert(offset)
            case let .insert(offset, _, _):
                insertedIndices.insert(offset)
            }
        }

        let addedCount = insertedIndices.count
        let removedCount = removedIndices.count
        guard addedCount > 0 || removedCount > 0 else { return nil }

        var resultLines: [AGDiffLine] = []
        var i = 0
        var j = 0
        var truncated = false
        while i < oldLines.count || j < newLines.count {
            if resultLines.count >= maxLines {
                truncated = true
                break
            }
            if i < oldLines.count && removedIndices.contains(i) {
                resultLines.append(AGDiffLine(kind: "-", text: oldLines[i]))
                i += 1
            } else if j < newLines.count && insertedIndices.contains(j) {
                resultLines.append(AGDiffLine(kind: "+", text: newLines[j]))
                j += 1
            } else if i < oldLines.count && j < newLines.count {
                let nearChange = (max(0, i - 2)...min(oldLines.count - 1, i + 2)).contains { removedIndices.contains($0) }
                    || (max(0, j - 2)...min(newLines.count - 1, j + 2)).contains { insertedIndices.contains($0) }
                if nearChange {
                    resultLines.append(AGDiffLine(kind: " ", text: newLines[j]))
                }
                i += 1
                j += 1
            } else if i < oldLines.count {
                resultLines.append(AGDiffLine(kind: "-", text: oldLines[i]))
                i += 1
            } else if j < newLines.count {
                resultLines.append(AGDiffLine(kind: "+", text: newLines[j]))
                j += 1
            }
        }

        return AGFileDiff(
            path: path,
            addedCount: addedCount,
            removedCount: removedCount,
            lines: resultLines,
            truncated: truncated
        )
    }

    private func performFetchURL(urlString: String) async -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return "Invalid URL: \(urlString)"
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status >= 200 && status < 400 else {
                return "HTTP \(status) fetching \(trimmed)"
            }
            let raw = String(decoding: data.prefix(262_144), as: UTF8.self)
            let stripped = Self.stripHTMLToPlainText(raw)
            if stripped.count > 16_000 {
                return String(stripped.prefix(16_000)) + "\n\n...[truncated]"
            }
            return stripped.isEmpty ? "(Empty page)" : stripped
        } catch {
            return "fetch_url error: \(error.localizedDescription)"
        }
    }

    private func performWebSearch(query: String) async -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://html.duckduckgo.com/html/?q=\(encoded)") else {
            return "Invalid search query."
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status >= 200 && status < 400 else {
                return "Search HTTP \(status)"
            }
            let html = String(decoding: data, as: UTF8.self)
            let results = Self.parseDuckDuckGoHTML(html, limit: 8)
            if results.isEmpty {
                return "No search results found for: \(trimmed)"
            }
            return results.enumerated().map { idx, item in
                let snippetLine = item.snippet.isEmpty ? "" : "\n   \(item.snippet)"
                return "\(idx + 1). **\(item.title)**\n   \(item.url)\(snippetLine)"
            }.joined(separator: "\n\n")
        } catch {
            return "web_search error: \(error.localizedDescription)"
        }
    }

    private static func stripHTMLToPlainText(_ html: String) -> String {
        var text = html
        let blockPatterns = [
            "(?is)<script[^>]*>.*?</script>",
            "(?is)<style[^>]*>.*?</style>",
            "(?is)<noscript[^>]*>.*?</noscript>"
        ]
        for pattern in blockPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
            }
        }
        if let tagRegex = try? NSRegularExpression(pattern: "(?is)<[^>]+>") {
            text = tagRegex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
        }
        text = decodeHTMLEntities(text)
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.joined(separator: "\n")
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    private static func parseDuckDuckGoHTML(_ html: String, limit: Int) -> [(title: String, url: String, snippet: String)] {
        guard let linkRegex = try? NSRegularExpression(pattern: #"(?is)<a[^>]*class="[^"]*result__a[^"]*"[^>]*href="([^"]+)"[^>]*>(.*?)</a>"#),
              let snippetRegex = try? NSRegularExpression(pattern: #"(?is)<a[^>]*class="[^"]*result__snippet[^"]*"[^>]*>(.*?)</a>"#) else {
            return []
        }
        let nsHTML = html as NSString
        let fullRange = NSRange(location: 0, length: nsHTML.length)
        let linkMatches = linkRegex.matches(in: html, range: fullRange)
        let snippetMatches = snippetRegex.matches(in: html, range: fullRange)

        var items: [(title: String, url: String, snippet: String)] = []
        for (idx, match) in linkMatches.prefix(limit).enumerated() {
            guard match.numberOfRanges >= 3 else { continue }
            var href = decodeHTMLEntities(nsHTML.substring(with: match.range(at: 1)))
            if let comps = URLComponents(string: href.hasPrefix("//") ? "https:" + href : href),
               let uddg = comps.queryItems?.first(where: { $0.name == "uddg" })?.value {
                href = uddg
            } else if href.hasPrefix("//") {
                href = "https:" + href
            }
            let title = stripHTMLToPlainText(nsHTML.substring(with: match.range(at: 2)))
            var snippet = ""
            if idx < snippetMatches.count, snippetMatches[idx].numberOfRanges >= 2 {
                snippet = stripHTMLToPlainText(nsHTML.substring(with: snippetMatches[idx].range(at: 1)))
            }
            if !title.isEmpty {
                items.append((title: title, url: href, snippet: snippet))
            }
        }
        return items
    }

    func runUbuntuShell(_ command: String, system: LinuxSystem, timeoutSeconds: Int = 180) async -> String {
        await runInUbuntu(command, system: system, timeoutSeconds: timeoutSeconds)
    }

    private func runInUbuntu(
        _ command: String,
        system: LinuxSystem,
        timeoutSeconds: Int = 180,
        onChunk: (@Sendable (String) -> Void)? = nil
    ) async -> String {
        guard system.state == .running else {
            return "[Ubuntu VM is not running yet. Switch to the Terminal tab to wait for boot.]"
        }
        let wrappedCommand = """
        mkdir -p -m 1777 /var/tmp /var/tmp/theos-tmp 2>/dev/null || true
        export TMPDIR=/var/tmp TEMP=/var/tmp TMP=/var/tmp
        export THEOS="${THEOS:-$HOME/theos}"
        export PATH="$HOME/.local/bin:$HOME/.antigravity/bin:/usr/local/bin:/run/host-bin:$THEOS/bin:$PATH"
        \(command)
        """
        do {
            let handle = try await system.openSession(columns: 160, rows: 30, command: wrappedCommand)
            let terminal = handle.terminal
            let process = handle.process
            let reclaimLoop = Task { @MainActor in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    guard !Task.isCancelled else { break }
                    system.reclaimMemory()
                }
            }
            let reader = Task.detached {
                let maxHeadBytes = 128 * 1024
                let maxTailBytes = 384 * 1024
                var headData = Data()
                var tailData = Data()
                var totalBytes = 0
                var truncated = false
                while let data = await terminal.read() {
                    totalBytes += data.count
                    if !truncated {
                        if headData.count + data.count <= maxHeadBytes {
                            headData.append(data)
                        } else {
                            let remainingHead = max(0, maxHeadBytes - headData.count)
                            if remainingHead > 0 {
                                headData.append(data.prefix(remainingHead))
                            }
                            tailData.append(data.dropFirst(remainingHead))
                            truncated = true
                        }
                    } else {
                        tailData.append(data)
                        if tailData.count > maxTailBytes {
                            tailData.removeFirst(tailData.count - maxTailBytes)
                        }
                    }
                    if let onChunk, let chunk = String(data: data, encoding: .utf8), !chunk.isEmpty {
                        onChunk(chunk)
                    }
                }
                if !truncated {
                    return String(decoding: headData, as: UTF8.self)
                }
                let headText = String(decoding: headData, as: UTF8.self)
                let tailText = String(decoding: tailData, as: UTF8.self)
                return "\(headText)\n...[truncated \(totalBytes - maxHeadBytes - tailData.count) bytes]...\n\(tailText)"
            }
            let timeoutTask = Task {
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds) * 1_000_000_000)
                guard !Task.isCancelled else { return }
                try? process.send(.kill)
                terminal.close()
            }
            let termination = await withTaskCancellationHandler {
                await process.termination
            } onCancel: {
                Task.detached(priority: .utility) {
                    try? process.send(.kill)
                    terminal.close()
                }
            }
            let timedOut = timeoutTask.isCancelled == false && {
                if case let .signaled(sig) = termination, sig.rawValue == 9 { return true }
                return false
            }()
            reclaimLoop.cancel()
            timeoutTask.cancel()
            terminal.close()
            system.reclaimMemory()
            let rawOutput = await reader.value
            let output = Self.clipToolOutput(rawOutput, limit: 12_000)
            if !output.isEmpty {
                return timedOut ? output + "\n[Timed out after \(timeoutSeconds)s]" : output
            }
            if timedOut {
                return "[Command timed out after \(timeoutSeconds)s with no output]"
            }
            switch termination {
            case let .exited(code):
                return "[Exited \(code)]"
            case let .signaled(signal):
                return "[Signaled \(signal.rawValue)]"
            }
        } catch {
            return "[Exec Error] \(error.localizedDescription)"
        }
    }

    private nonisolated static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func clipToolOutput(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let head = text.prefix(limit / 3)
        let tail = text.suffix((limit * 2) / 3)
        return "\(head)\n\n...[truncated \(text.count - limit) chars]...\n\n\(tail)"
    }

    // MARK: - Gemini Transport

    private func callGeminiWithRetry(
        workspace: AntigravityWorkspace,
        history: [[String: Any]],
        model: String,
        apiKey: String,
        onTextUpdate: (@MainActor (String) -> Void)? = nil
    ) async throws -> ([String: Any], String) {
        do {
            let res = try await callGemini(workspace: workspace, history: history, model: model, apiKey: apiKey, onTextUpdate: onTextUpdate)
            return (res, model)
        } catch let err as NSError where err.code == 429 || err.code == 404 {
            if err.code == 429 {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if let retryOk = try? await callGemini(workspace: workspace, history: history, model: model, apiKey: apiKey, onTextUpdate: onTextUpdate) {
                    return (retryOk, model)
                }
            }

            let preferredFallbacks = [
                "gemini-2.5-flash",
                "gemini-2.5-flash-lite",
                "gemini-2.0-flash",
                "gemini-2.0-flash-lite",
                "gemini-2.5-pro"
            ]
            var candidates: [String] = preferredFallbacks.filter { $0 != model && availableModels.contains($0) }
            for m in availableModels where m != model && !candidates.contains(m) && m.lowercased().contains("flash") {
                candidates.append(m)
            }
            for fallback in candidates.prefix(4) {
                if Task.isCancelled { throw CancellationError() }
                if let ok = try? await callGemini(workspace: workspace, history: history, model: fallback, apiKey: apiKey, onTextUpdate: onTextUpdate) {
                    return (ok, fallback)
                }
            }
            throw err
        }
    }

    private func callGemini(
        workspace: AntigravityWorkspace,
        history: [[String: Any]],
        model: String,
        apiKey: String,
        onTextUpdate: (@MainActor (String) -> Void)? = nil
    ) async throws -> [String: Any] {
        let urlString = "https://generativelanguage.googleapis.com/v1beta/models/\(model):streamGenerateContent?alt=sse&key=\(apiKey)"
        guard let url = URL(string: urlString) else {
            throw NSError(domain: "AntigravityAgent", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid Gemini URL"])
        }

        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": buildSystemPrompt(workspace: workspace)]]],
            "contents": history,
            "tools": [["functionDeclarations": geminiToolDeclarations]]
        ]

        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
            var errData = Data()
            for try await byte in bytes {
                errData.append(byte)
                if errData.count >= 65_536 { break }
            }
            let msg = Self.parseAPIError(data: errData, statusCode: http.statusCode)
            throw NSError(domain: "GeminiAPI", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: msg])
        }

        let throttler = AGStreamUIThrottler(minIntervalNs: 100_000_000) { live in
            onTextUpdate?(live)
        }
        var streamedText = ""
        var nonTextParts: [[String: Any]] = []

        for try await rawLine in bytes.lines {
            if Task.isCancelled {
                await throttler.flushAndStop()
                throw CancellationError()
            }
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("data:") else { continue }
            let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let candidates = json["candidates"] as? [[String: Any]],
                  let content = candidates.first?["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]] else {
                continue
            }
            for part in parts {
                if let txt = part["text"] as? String, !txt.isEmpty {
                    streamedText += txt
                    throttler.schedule(streamedText)
                } else if part["functionCall"] != nil {
                    nonTextParts.append(part)
                }
            }
        }
        await throttler.flushAndStop()

        var finalParts: [[String: Any]] = []
        if !streamedText.isEmpty {
            finalParts.append(["text": streamedText])
        }
        finalParts.append(contentsOf: nonTextParts)
        return ["candidates": [["content": ["role": "model", "parts": finalParts]]]]
    }

    // MARK: - Antigravity CLI (agy) Transport

    private func sendViaAntigravityCLI(
        prompt: String,
        attachedImages: [Data],
        priorMessages: [AGChatMessage],
        model: String,
        apiKey: String,
        system: LinuxSystem,
        onUpdate: (@MainActor (String) -> Void)? = nil
    ) async throws -> (text: String, usedModel: String) {
        var imagePaths: [String] = []
        if !attachedImages.isEmpty, let fs = system.guestFileSystem {
            try? await fs.createDirectory("/var/tmp", permissions: 0o777, withIntermediateDirectories: true)
            let stamp = Int(Date().timeIntervalSince1970)
            for (idx, data) in attachedImages.enumerated() {
                let path = "/var/tmp/agy_img_\(stamp)_\(idx).jpg"
                if (try? await fs.writeFile(path, contents: data, permissions: 0o644)) != nil {
                    imagePaths.append(path)
                }
            }
        }

        var fullPrompt = ""
        if !priorMessages.isEmpty {
            let recent = priorMessages.suffix(8).map { msg in
                let label = msg.role == "assistant" ? "Assistant" : "User"
                return "\(label): \(msg.text)"
            }.joined(separator: "\n\n")
            fullPrompt += "Previous conversation:\n\(recent)\n\n"
        }
        if !imagePaths.isEmpty {
            let refs = imagePaths.map { "@\($0)" }.joined(separator: " ")
            fullPrompt += "Attached images: \(refs)\n\n"
        }
        fullPrompt += "User:\n\(prompt)"

        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelFlag: String
        if trimmedModel.isEmpty || trimmedModel == "agy-default" {
            modelFlag = ""
        } else {
            modelFlag = "--model \(Self.shellQuote(trimmedModel))"
        }

        let keyExport: String
        if !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            keyExport = "export GEMINI_API_KEY=\(Self.shellQuote(apiKey.trimmingCharacters(in: .whitespacesAndNewlines)))"
        } else {
            keyExport = ""
        }

        let cleanupPaths = imagePaths.map { Self.shellQuote($0) }.joined(separator: " ")
        let b64 = Data(fullPrompt.utf8).base64EncodedString()
        let cmd = """
        \(Self.ensureAgyBootstrapScript)
        \(keyExport)
        PROMPT_FILE="/var/tmp/agy_prompt_$$.txt"
        printf '%s' '\(b64)' | base64 -d > "$PROMPT_FILE"
        echo "__AGY_BEGIN__"
        AGY_CLI_DISABLE_AUTO_UPDATE=true TERM=dumb NO_COLOR=1 agy -p "$(cat "$PROMPT_FILE")" \(modelFlag) --dangerously-skip-permissions --output-format text < /dev/null
        AGY_CODE=$?
        echo ""
        echo "__AGY_EXIT__:$AGY_CODE"
        echo "__AGY_END__"
        rm -f "$PROMPT_FILE" \(cleanupPaths)
        """
        let shouldFilter = UserDefaults.standard.object(forKey: "ag_filter_agy_noise") as? Bool ?? true
        let streamBuffer = AGStreamAccumulator(filterNoise: shouldFilter)
        let throttler = AGStreamUIThrottler(minIntervalNs: 150_000_000) { live in
            onUpdate?(live)
        }
        let raw = await runInUbuntu(cmd, system: system, timeoutSeconds: 600) { chunk in
            guard onUpdate != nil else { return }
            if let live = streamBuffer.appendAndExtract(chunk) {
                throttler.schedule(live)
            }
        }
        await throttler.flushAndStop()
        var cleaned = Self.stripANSI(raw).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if let beginRange = cleaned.range(of: "__AGY_BEGIN__") {
            cleaned = String(cleaned[beginRange.upperBound...])
        }
        if let endRange = cleaned.range(of: "__AGY_END__") {
            cleaned = String(cleaned[..<endRange.lowerBound])
        }
        var exitCode = 0
        if let exitRange = cleaned.range(of: "__AGY_EXIT__:([0-9]+)", options: .regularExpression) {
            let tag = String(cleaned[exitRange])
            exitCode = Int(tag.replacingOccurrences(of: "__AGY_EXIT__:", with: "")) ?? 0
            cleaned.removeSubrange(exitRange)
        }
        if shouldFilter {
            cleaned = Self.filterAgyNoiseLines(cleaned)
        }
        cleaned = cleaned
            .replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if exitCode != 0 && !cleaned.isEmpty {
            throw NSError(domain: "AntigravityCLI", code: exitCode, userInfo: [
                NSLocalizedDescriptionKey: AGL10n.t(
                    "agy (\(trimmedModel.isEmpty ? "default" : trimmedModel)) exited \(exitCode): \(cleaned)",
                    "agy (\(trimmedModel.isEmpty ? "mặc định" : trimmedModel)) thoát với mã \(exitCode): \(cleaned)"
                )
            ])
        }
        if cleaned.isEmpty {
            throw NSError(domain: "AntigravityCLI", code: -1, userInfo: [
                NSLocalizedDescriptionKey: AGL10n.t(
                    "Empty output from agy. Open Key -> Antigravity CLI -> Sign in with Google (Pro), or pick another Model AI.",
                    "agy không trả về kết quả. Mở Chìa khoá -> Antigravity CLI -> Đăng nhập Google (Pro), hoặc chọn Model AI khác."
                )
            ])
        }
        let usedLabel = (trimmedModel.isEmpty || trimmedModel == "agy-default") ? "default" : trimmedModel
        return (cleaned, usedLabel)
    }

    private nonisolated final class AGStreamAccumulator: @unchecked Sendable {
        private let lock = NSLock()
        private let filterNoise: Bool
        private var text = ""
        private var lastEmitted = ""
        private var lastExtractTime: UInt64 = 0
        private let maxBufferChars = 192_000

        init(filterNoise: Bool) {
            self.filterNoise = filterNoise
        }

        func appendAndExtract(_ chunk: String) -> String? {
            lock.withLock {
                text.append(chunk)
                if text.count > maxBufferChars {
                    // Keep prefix before/around __AGY_BEGIN__ and recent tail to bound memory
                    let keepTail = maxBufferChars - 4096
                    text = String(text.prefix(4096)) + "\n...[streaming truncated]...\n" + String(text.suffix(keepTail))
                }
                let now = DispatchTime.now().uptimeNanoseconds
                // Skip expensive regex extraction if called more often than every 120ms
                if now - lastExtractTime < 120_000_000 {
                    return nil
                }
                lastExtractTime = now
                let live = AntigravityAgentEngine.extractLiveAgyText(from: text, filterNoise: filterNoise)
                guard !live.isEmpty, live != lastEmitted else { return nil }
                lastEmitted = live
                return live
            }
        }
    }

    private nonisolated final class AGStreamUIThrottler: @unchecked Sendable {
        private let lock = NSLock()
        private let minIntervalNs: UInt64
        private let handler: @MainActor (String) -> Void
        private var pendingText: String?
        private var flushTask: Task<Void, Never>?
        private var lastDeliveredNs: UInt64 = 0
        private var stopped = false

        init(minIntervalNs: UInt64, handler: @escaping @MainActor (String) -> Void) {
            self.minIntervalNs = minIntervalNs
            self.handler = handler
        }

        func schedule(_ text: String) {
            let shouldLaunch: Bool = lock.withLock {
                guard !stopped else { return false }
                pendingText = text
                if flushTask != nil { return false }
                return true
            }
            guard shouldLaunch else { return }
            let task = Task { [weak self] in
                guard let self else { return }
                let now = DispatchTime.now().uptimeNanoseconds
                let elapsed = now >= self.lastDeliveredNs ? (now - self.lastDeliveredNs) : self.minIntervalNs
                if elapsed < self.minIntervalNs {
                    try? await Task.sleep(nanoseconds: self.minIntervalNs - elapsed)
                }
                let next: String? = self.lock.withLock {
                    self.flushTask = nil
                    guard !self.stopped else { return nil }
                    let value = self.pendingText
                    self.pendingText = nil
                    self.lastDeliveredNs = DispatchTime.now().uptimeNanoseconds
                    return value
                }
                if let next {
                    await self.handler(next)
                }
            }
            lock.withLock {
                if !stopped {
                    flushTask = task
                } else {
                    task.cancel()
                }
            }
        }

        func flushAndStop() async {
            let (task, leftover) = lock.withLock { () -> (Task<Void, Never>?, String?) in
                stopped = true
                let t = flushTask
                flushTask = nil
                let l = pendingText
                pendingText = nil
                return (t, l)
            }
            task?.cancel()
            if let leftover {
                await handler(leftover)
            }
        }
    }

    private nonisolated static let ansiRegex = try? NSRegularExpression(
        pattern: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]",
        options: []
    )

    private nonisolated static let multiNewlineRegex = try? NSRegularExpression(
        pattern: "\\n{3,}",
        options: []
    )

    private nonisolated static let agyNoiseRegexes: [NSRegularExpression] = [
        #"^root agent idle;\s*waiting for \d+ background task\(s\) to finish.*$"#,
        #"^waiting for \d+ background task\(s\).*$"#,
        #"^\[?background task\(s\) running.*$"#,
        #"^resuming root agent.*$"#,
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    private nonisolated static func extractLiveAgyText(from raw: String, filterNoise: Bool) -> String {
        var s = stripANSI(raw)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard let beginRange = s.range(of: "__AGY_BEGIN__") else {
            return ""
        }
        s = String(s[beginRange.upperBound...])
        if let exitIdx = s.range(of: "__AGY_EXIT__:")?.lowerBound {
            s = String(s[..<exitIdx])
        }
        if let endIdx = s.range(of: "__AGY_END__")?.lowerBound {
            s = String(s[..<endIdx])
        }
        if filterNoise {
            s = filterAgyNoiseLines(s)
        }
        return s
            .replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .newlines)
    }

    private nonisolated static func filterAgyNoiseLines(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        let kept = lines.filter { line in
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty { return true }
            let range = NSRange(t.startIndex..<t.endIndex, in: t)
            for regex in agyNoiseRegexes {
                if regex.firstMatch(in: t, options: [], range: range) != nil {
                    return false
                }
            }
            return true
        }
        return kept.joined(separator: "\n")
    }

    private nonisolated static func stripANSI(_ text: String) -> String {
        guard let regex = ansiRegex else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
    }

    // MARK: - PocketTheos Builder Script

    private nonisolated static func buildPocketTheosInstallScript(targetUser: String, sdkVersion: String) -> String {
        let safeUser = shellQuote(targetUser.isEmpty ? "root" : targetUser)
        let safeSDK = ["14.5", "15.6", "16.5"].contains(sdkVersion) ? sdkVersion : "14.5"
        return #"""
        set -eu
        TARGET_USER=\#(safeUser)
        SDK_VER='\#(safeSDK)'

        drop_mem() {
            sync 2>/dev/null || true
            echo 3 > /proc/sys/vm/drop_caches 2>/dev/null || true
        }

        echo "==> [1/6] Configuring disk-backed /var/tmp & memory guard..."
        rm -rf /tmp/theos* /tmp/swipterm-theos* /tmp/swift* 2>/dev/null || true
        mkdir -p -m 1777 /var/tmp /var/tmp/theos-tmp
        export TMPDIR=/var/tmp TEMP=/var/tmp TMP=/var/tmp
        export DEBIAN_FRONTEND=noninteractive
        export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/run/host-bin:$PATH"

        USER_HOME=$(grep "^${TARGET_USER}:" /etc/passwd 2>/dev/null | cut -d: -f6 || true)
        if [ -z "$USER_HOME" ] || [ ! -d "$USER_HOME" ]; then
            USER_HOME="/root"
            TARGET_USER="root"
        fi
        TARGET_GROUP=$(id -gn "$TARGET_USER" 2>/dev/null || echo "$TARGET_USER")
        THEOS_DIR="$USER_HOME/theos"
        WORK_DIR="/var/tmp/pocket-theos-work"
        rm -rf "$WORK_DIR"
        mkdir -p "$WORK_DIR" "$THEOS_DIR"
        drop_mem

        SWAP_TOTAL=$(awk '/^SwapTotal:/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)
        if [ "${SWAP_TOTAL:-0}" -eq 0 ] && [ ! -f /var/tmp/pocket.swap ]; then
            if dd if=/dev/zero of=/var/tmp/pocket.swap bs=1M count=512 status=none 2>/dev/null; then
                chmod 0600 /var/tmp/pocket.swap
                if mkswap /var/tmp/pocket.swap >/dev/null 2>&1 && swapon /var/tmp/pocket.swap >/dev/null 2>&1; then
                    echo "    Enabled 512MB disk swap (/var/tmp/pocket.swap)."
                else
                    rm -f /var/tmp/pocket.swap
                fi
            fi
        fi

        echo "==> [2/6] Installing modular ARM64 LLVM/Clang + ld64.lld (staged low-RAM apt)..."
        APT_OPTS="-y --no-install-recommends -o APT::Cache-Start=8388608 -o Acquire::Languages=none -o Dpkg::Use-Pty=0"
        apt-get update -o Acquire::Languages=none
        drop_mem
        apt-get install $APT_OPTS ca-certificates curl perl make fakeroot dpkg dpkg-dev xz-utils zstd unzip file
        apt-get clean
        drop_mem
        apt-get install $APT_OPTS clang lld llvm
        apt-get clean
        rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*.deb
        drop_mem

        fetch_stream_tgz() {
            url="$1"
            dest="$2"
            mkdir -p "$dest"
            if command -v swipterm-fetch >/dev/null 2>&1; then
                swipterm-fetch --decompress "$url" | tar -xf - --strip-components=1 -C "$dest"
            else
                curl -fsSL "$url" | gzip -dc | tar -xf - --strip-components=1 -C "$dest"
            fi
            drop_mem
        }

        echo "==> [3/6] Streaming Theos core & Logos/NIC modules (zero git index-pack RAM)..."
        fetch_stream_tgz "https://codeload.github.com/theos/theos/tar.gz/refs/heads/master" "$THEOS_DIR"
        fetch_stream_tgz "https://codeload.github.com/theos/dm.pl/tar.gz/refs/heads/master" "$THEOS_DIR/vendor/dm.pl"
        fetch_stream_tgz "https://codeload.github.com/theos/headers/tar.gz/refs/heads/master" "$THEOS_DIR/vendor/include"
        fetch_stream_tgz "https://codeload.github.com/theos/lib/tar.gz/refs/heads/master" "$THEOS_DIR/vendor/lib"
        fetch_stream_tgz "https://codeload.github.com/theos/logos/tar.gz/refs/heads/master" "$THEOS_DIR/vendor/logos"
        fetch_stream_tgz "https://codeload.github.com/theos/nic/tar.gz/refs/heads/master" "$THEOS_DIR/vendor/nic"
        fetch_stream_tgz "https://codeload.github.com/theos/templates/tar.gz/refs/heads/master" "$THEOS_DIR/vendor/templates"
        touch "$THEOS_DIR/vendor/include/.git" "$THEOS_DIR/vendor/lib/.git" "$THEOS_DIR/vendor/logos/.git" "$THEOS_DIR/vendor/dm.pl/.git"

        echo "==> [4/6] Building PocketTheos Darwin ARM64 Mach-O cross-driver & ldid..."
        REAL_CLANG=$(command -v clang)
        REAL_CLANGXX=$(command -v clang++)
        REAL_LLD=$(command -v ld64.lld || ls /usr/lib/llvm-*/bin/ld64.lld 2>/dev/null | tail -n 1)
        if [ -z "$REAL_LLD" ]; then
            echo "ERROR: ld64.lld not found!"
            exit 1
        fi
        LLVM_BIN_DIR=$(dirname "$REAL_LLD")
        find_llvm_tool() {
            command -v "$1" 2>/dev/null || ([ -x "$LLVM_BIN_DIR/$1" ] && echo "$LLVM_BIN_DIR/$1") || ls /usr/lib/llvm-*/bin/"$1" 2>/dev/null | tail -n 1 || true
        }

        REAL_AR=$(find_llvm_tool llvm-ar)
        REAL_RANLIB=$(find_llvm_tool llvm-ranlib)
        REAL_LIPO=$(find_llvm_tool llvm-lipo)
        REAL_STRIP=$(find_llvm_tool llvm-strip)
        REAL_NM=$(find_llvm_tool llvm-nm)
        REAL_OBJDUMP=$(find_llvm_tool llvm-objdump)
        REAL_OTOOL=$(find_llvm_tool llvm-otool)
        REAL_INSTALL_NAME=$(find_llvm_tool llvm-install-name-tool)
        REAL_LIBTOOL=$(find_llvm_tool llvm-libtool-darwin)

        HOST_RES=$("$REAL_CLANG" -print-resource-dir)
        CUSTOM_RES="$THEOS_DIR/toolchain/clang-resource"
        rm -rf "$CUSTOM_RES"
        mkdir -p "$CUSTOM_RES/lib/darwin"
        ln -sfn "$HOST_RES/include" "$CUSTOM_RES/include"

        cat > "$WORK_DIR/darwin_rt.c" <<'CEOF'
        typedef unsigned int uint32_t;
        typedef int int32_t;
        typedef unsigned long size_t;

        extern void *dlsym(void *handle, const char *symbol);
        #define RTLD_DEFAULT ((void *)-2)

        typedef void (*icache_fn)(void *, size_t);
        void __clear_cache(void *start, void *end) {
            icache_fn fn = (icache_fn)dlsym(RTLD_DEFAULT, "sys_icache_invalidate");
            if (fn && end > start) {
                fn(start, (size_t)((char *)end - (char *)start));
            }
        }

        typedef struct {
            uint32_t platform;
            uint32_t version;
        } dyld_build_version_t;

        typedef int (*avail_fn)(uint32_t count, dyld_build_version_t versions[]);

        int32_t __isPlatformVersionAtLeast(uint32_t platform, uint32_t major, uint32_t minor, uint32_t subminor) {
            avail_fn fn = (avail_fn)dlsym(RTLD_DEFAULT, "_availability_version_check");
            if (fn) {
                uint32_t packed = ((major & 0xffffu) << 16) | ((minor & 0xffu) << 8) | (subminor & 0xffu);
                dyld_build_version_t v = { platform, packed };
                return fn(1, &v) ? 1 : 0;
            }
            return major <= 15 ? 1 : 0;
        }

        int32_t __isOSVersionAtLeast(int32_t major, int32_t minor, int32_t subminor) {
            return __isPlatformVersionAtLeast(2u, (uint32_t)major, (uint32_t)minor, (uint32_t)subminor);
        }
        CEOF

        "$REAL_CLANG" -target arm64-apple-ios12.0 -ffreestanding -fno-builtin -fno-stack-protector -O2 -c "$WORK_DIR/darwin_rt.c" -o "$WORK_DIR/rt_arm64.o"
        "$REAL_CLANG" -target arm64e-apple-ios14.0 -ffreestanding -fno-builtin -fno-stack-protector -O2 -c "$WORK_DIR/darwin_rt.c" -o "$WORK_DIR/rt_arm64e.o"
        "$REAL_AR" rcs "$WORK_DIR/librt_arm64.a" "$WORK_DIR/rt_arm64.o"
        "$REAL_AR" rcs "$WORK_DIR/librt_arm64e.a" "$WORK_DIR/rt_arm64e.o"
        if [ -n "$REAL_LIPO" ]; then
            "$REAL_LIPO" -create "$WORK_DIR/librt_arm64.a" "$WORK_DIR/librt_arm64e.a" -output "$CUSTOM_RES/lib/darwin/libclang_rt.ios.a"
        else
            cp "$WORK_DIR/librt_arm64.a" "$CUSTOM_RES/lib/darwin/libclang_rt.ios.a"
        fi
        cp "$CUSTOM_RES/lib/darwin/libclang_rt.ios.a" "$CUSTOM_RES/lib/darwin/libclang_rt.osx.a"

        TBIN="$THEOS_DIR/toolchain/linux/iphone/bin"
        mkdir -p "$TBIN"

        cat > "$TBIN/ld" <<LDEOF
        #!/usr/bin/env bash
        args=()
        has_pv=0
        has_arch=0
        min_ver="14.0"
        arr=("\$@")
        for ((i=0; i<\${#arr[@]}; i++)); do
            a="\${arr[\$i]}"
            case "\$a" in
                -platform_version)
                    has_pv=1
                    args+=("\$a")
                    ;;
                -arch)
                    has_arch=1
                    args+=("\$a")
                    ;;
                -iphoneos_version_min|-ios_version_min)
                    i=\$((i+1))
                    min_ver="\${arr[\$i]:-14.0}"
                    ;;
                -multiply_defined)
                    i=\$((i+1))
                    ;;
                *)
                    args+=("\$a")
                    ;;
            esac
        done
        extra=()
        [ "\$has_arch" -eq 0 ] && extra+=("-arch" "arm64")
        [ "\$has_pv" -eq 0 ] && extra+=("-platform_version" "ios" "\$min_ver" "${SDK_VER}")
        exec "$REAL_LLD" "\${extra[@]}" "\${args[@]}"
        LDEOF
        chmod 0755 "$TBIN/ld"

        write_cc_wrapper() {
            out_bin="$1"
            real_cc="$2"
            cat > "$out_bin" <<WEOF
        #!/bin/sh
        if [ "\$#" -eq 1 ] && { [ "\$1" = "-dumpversion" ] || [ "\$1" = "--version" ] || [ "\$1" = "-v" ]; }; then
            exec "$real_cc" "\$@"
        fi
        export TMPDIR="\${TMPDIR:-/var/tmp/theos-tmp}"
        mkdir -p "\$TMPDIR" 2>/dev/null || true
        THEOS_ROOT="\$(CDPATH= cd -- "\$(dirname -- "\$0")/../../../.." && pwd)"
        RES_DIR="\$THEOS_ROOT/toolchain/clang-resource"
        LD_WRAP="\$THEOS_ROOT/toolchain/linux/iphone/bin/ld"
        HAS_TARGET=0
        for a in "\$@"; do
            case "\$a" in
                -target|--target=*) HAS_TARGET=1 ;;
            esac
        done
        set -- "\$@" __END_ARGS__
        while [ "\$1" != "__END_ARGS__" ]; do
            arg="\$1"
            shift
            case "\$arg" in
                -multiply_defined)
                    if [ "\$1" != "__END_ARGS__" ]; then shift; fi
                    continue
                    ;;
                -Xlinker)
                    if [ "\$1" = "-multiply_defined" ]; then
                        shift
                        if [ "\$1" = "-Xlinker" ]; then shift; fi
                        if [ "\$1" != "__END_ARGS__" ]; then shift; fi
                        continue
                    fi
                    ;;
            esac
            set -- "\$@" "\$arg"
        done
        shift
        if [ "\$HAS_TARGET" -eq 0 ]; then
            exec "$real_cc" --target=arm64-apple-ios14.0 --ld-path="\$LD_WRAP" -resource-dir "\$RES_DIR" -Wno-unused-command-line-argument "\$@"
        fi
        exec "$real_cc" --ld-path="\$LD_WRAP" -resource-dir "\$RES_DIR" -Wno-unused-command-line-argument "\$@"
        WEOF
            chmod 0755 "$out_bin"
        }

        write_cc_wrapper "$TBIN/clang" "$REAL_CLANG"
        write_cc_wrapper "$TBIN/clang++" "$REAL_CLANGXX"
        [ -n "$REAL_AR" ] && ln -sfn "$REAL_AR" "$TBIN/ar"
        [ -n "$REAL_RANLIB" ] && ln -sfn "$REAL_RANLIB" "$TBIN/ranlib"
        [ -n "$REAL_LIPO" ] && ln -sfn "$REAL_LIPO" "$TBIN/lipo"
        [ -n "$REAL_NM" ] && ln -sfn "$REAL_NM" "$TBIN/nm"
        [ -n "$REAL_OBJDUMP" ] && ln -sfn "$REAL_OBJDUMP" "$TBIN/objdump"
        [ -n "$REAL_OTOOL" ] && ln -sfn "$REAL_OTOOL" "$TBIN/otool"
        [ -n "$REAL_INSTALL_NAME" ] && ln -sfn "$REAL_INSTALL_NAME" "$TBIN/install_name_tool"
        if [ -n "$REAL_LIBTOOL" ]; then
            ln -sfn "$REAL_LIBTOOL" "$TBIN/libtool"
        elif [ -n "$REAL_AR" ]; then
            ln -sfn "$REAL_AR" "$TBIN/libtool"
        fi

        cat > "$TBIN/strip" <<SEOF
        #!/bin/sh
        if [ -x "$REAL_STRIP" ]; then
            "$REAL_STRIP" "\$@" 2>/dev/null && exit 0
        fi
        exit 0
        SEOF
        chmod 0755 "$TBIN/strip"

        LDID_URL="https://github.com/ProcursusTeam/ldid/releases/download/v2.1.5-procursus8/ldid_linux_aarch64"
        if command -v swipterm-fetch >/dev/null 2>&1; then
            swipterm-fetch "$LDID_URL" > "$TBIN/ldid"
        else
            curl -fsSL "$LDID_URL" -o "$TBIN/ldid"
        fi
        chmod 0755 "$TBIN/ldid"
        ln -sfn "$TBIN/ldid" /usr/local/bin/ldid
        drop_mem

        echo "==> [5/6] Streaming iPhoneOS${SDK_VER}.sdk (host zero-RAM decompression)..."
        mkdir -p "$THEOS_DIR/sdks"
        SDK_URL="https://github.com/theos/sdks/releases/download/master-146e41f/iPhoneOS${SDK_VER}.sdk.tar.xz"
        rm -rf "$THEOS_DIR/sdks/iPhoneOS${SDK_VER}.sdk"
        if command -v swipterm-fetch >/dev/null 2>&1; then
            swipterm-fetch --decompress "$SDK_URL" | tar -xf - -C "$THEOS_DIR/sdks"
        else
            curl -fsSL "$SDK_URL" -o "$WORK_DIR/sdk.tar.xz"
            xz -dc --memlimit-decompress=48MiB "$WORK_DIR/sdk.tar.xz" | tar -xf - -C "$THEOS_DIR/sdks"
            rm -f "$WORK_DIR/sdk.tar.xz"
        fi
        ln -sfn "$THEOS_DIR/sdks/iPhoneOS${SDK_VER}.sdk" "$THEOS_DIR/sdks/iPhoneOS.sdk"
        drop_mem

        mkdir -p /etc/profile.d
        cat > /etc/profile.d/pocket-theos.sh <<PEOF
        export THEOS="$THEOS_DIR"
        export TMPDIR="\${TMPDIR:-/var/tmp/theos-tmp}"
        export _THEOS_DEB_PACKAGE_COMPRESSION_FORMAT=gzip
        case ":\$PATH:" in
            *":$THEOS_DIR/bin:"*) ;;
            *) export PATH="$THEOS_DIR/bin:\$PATH" ;;
        esac
        PEOF
        chmod 0755 /etc/profile.d/pocket-theos.sh

        for rc in "$USER_HOME/.bashrc" "$USER_HOME/.profile"; do
            touch "$rc"
            if ! grep -q "pocket-theos.sh" "$rc" 2>/dev/null; then
                printf '\n[ -r /etc/profile.d/pocket-theos.sh ] && . /etc/profile.d/pocket-theos.sh\n' >> "$rc"
            fi
        done

        cat > /usr/local/bin/pocket-theos <<'PTEOF'
        #!/bin/sh
        set -eu
        [ -r /etc/profile.d/pocket-theos.sh ] && . /etc/profile.d/pocket-theos.sh
        export THEOS="${THEOS:-$HOME/theos}"
        export TMPDIR="/var/tmp/theos-tmp"
        export TEMP="/var/tmp/theos-tmp"
        export TMP="/var/tmp/theos-tmp"
        export _THEOS_DEB_PACKAGE_COMPRESSION_FORMAT=gzip
        mkdir -p "$TMPDIR" 2>/dev/null || true

        drop_caches_safe() {
            sync 2>/dev/null || true
            if [ "$(id -u)" -eq 0 ]; then
                echo 3 > /proc/sys/vm/drop_caches 2>/dev/null || true
            fi
        }

        cmd="${1:-help}"
        shift || true

        case "$cmd" in
            doctor)
                echo "[PocketTheos Doctor]"
                echo "  THEOS   : $THEOS"
                echo "  TMPDIR  : $TMPDIR (disk-backed)"
                MEM_AVAIL=$(awk '/^MemAvailable:/ {printf "%.0f MB", $2/1024}' /proc/meminfo 2>/dev/null || echo "unknown")
                echo "  RAM Free: $MEM_AVAIL"
                SDK_PATH=$(ls -d "$THEOS"/sdks/iPhoneOS*.sdk 2>/dev/null | head -n 1 || true)
                if [ -z "$SDK_PATH" ]; then
                    echo "  ERROR: No iPhoneOS.sdk found in $THEOS/sdks"
                    exit 1
                fi
                echo "  SDK     : $(basename "$SDK_PATH")"
                TEST_DIR="/var/tmp/theos-tmp/doctor_$$"
                mkdir -p "$TEST_DIR"
                cat > "$TEST_DIR/smoke.m" <<'MEOF'
        #import <Foundation/Foundation.h>
        __attribute__((constructor)) static void pocket_init(void) {
            if (@available(iOS 14.0, *)) {
                @autoreleasepool { NSLog(@"[PocketTheos] Ready"); }
            }
        }
        MEOF
                "$THEOS/toolchain/linux/iphone/bin/clang" \
                    -target arm64-apple-ios14.0 \
                    -isysroot "$SDK_PATH" \
                    -dynamiclib -fobjc-arc \
                    -framework Foundation \
                    "$TEST_DIR/smoke.m" -o "$TEST_DIR/libsmoke.dylib"
                "$THEOS/toolchain/linux/iphone/bin/ldid" -S "$TEST_DIR/libsmoke.dylib"
                FILE_INFO=$(file "$TEST_DIR/libsmoke.dylib")
                rm -rf "$TEST_DIR"
                drop_caches_safe
                echo "  Mach-O  : $FILE_INFO"
                echo "  Result  : OK (arm64 Mach-O .dylib compiled, linked via ld64.lld, signed via ldid)"
                ;;

            new)
                KIND="${1:-tweak}"
                NAME="${2:-MyPocketTweak}"
                BUNDLE="${3:-com.apple.springboard}"
                SCHEME="${4:-rootless}"
                DEST="./$NAME"
                mkdir -p "$DEST"
                SDK_NUM=$(ls -1 "$THEOS/sdks" 2>/dev/null | sed -n 's/^iPhoneOS\([0-9.]*\)\.sdk$/\1/p' | sort -V | tail -n 1)
                SDK_NUM="${SDK_NUM:-14.5}"
                SCHEME_LINE=""
                ARCH_VAL="arm64"
                if [ "$KIND" = "jailed" ]; then
                    SCHEME_LINE="# Jailed IPA injection dylib (ESign / Feather / Sideloadly)"
                elif [ "$SCHEME" = "rootless" ]; then
                    SCHEME_LINE="THEOS_PACKAGE_SCHEME = rootless"
                fi

                if [ "$KIND" = "tool" ]; then
                    cat > "$DEST/Makefile" <<EOF
        TARGET := iphone:clang:${SDK_NUM}:14.0
        ARCHS = ${ARCH_VAL}
        DEBUG = 0
        MODULES = 0
        _THEOS_DEB_PACKAGE_COMPRESSION_FORMAT = gzip
        ${SCHEME_LINE}

        include \$(THEOS)/makefiles/common.mk

        TOOL_NAME = ${NAME}
        ${NAME}_FILES = main.m
        ${NAME}_CFLAGS = -fobjc-arc

        include \$(THEOS_MAKE_PATH)/tool.mk
        EOF
                    cat > "$DEST/main.m" <<'EOF'
        #import <Foundation/Foundation.h>
        #include <stdio.h>

        int main(int argc, char *argv[]) {
            @autoreleasepool {
                printf("Hello from PocketTheos ARM64!\n");
            }
            return 0;
        }
        EOF
                else
                    cat > "$DEST/Makefile" <<EOF
        TARGET := iphone:clang:${SDK_NUM}:14.0
        ARCHS = ${ARCH_VAL}
        DEBUG = 0
        MODULES = 0
        _THEOS_DEB_PACKAGE_COMPRESSION_FORMAT = gzip
        ${SCHEME_LINE}

        include \$(THEOS)/makefiles/common.mk

        TWEAK_NAME = ${NAME}
        ${NAME}_FILES = Tweak.x
        ${NAME}_CFLAGS = -fobjc-arc
        ${NAME}_FRAMEWORKS = UIKit Foundation

        include \$(THEOS_MAKE_PATH)/tweak.mk
        EOF
                    if [ "$KIND" = "jailed" ]; then
                        sed -i '/_LIBRARIES/d' "$DEST/Makefile" 2>/dev/null || true
                        echo "${NAME}_LOGOS_DEFAULT_GENERATOR = internal" >> "$DEST/Makefile"
                        cat > "$DEST/Tweak.x" <<EOF
        #import <UIKit/UIKit.h>

        __attribute__((constructor))
        static void ${NAME}_Entry(void) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                NSLog(@"[${NAME}] Loaded inside %@", [[NSBundle mainBundle] bundleIdentifier]);
            });
        }
        EOF
                    else
                        cat > "$DEST/Tweak.x" <<EOF
        #import <UIKit/UIKit.h>

        %ctor {
            NSLog(@"[${NAME}] Initialized");
        }
        EOF
                    fi
                fi

                LOWER_PKG=$(printf '%s' "$NAME" | tr 'A-Z_' 'a-z-')
                cat > "$DEST/control" <<EOF
        Package: com.pocket.${LOWER_PKG}
        Name: ${NAME}
        Version: 1.0.0
        Architecture: $( [ "$SCHEME" = "rootless" ] && [ "$KIND" != "jailed" ] && echo "iphoneos-arm64" || echo "iphoneos-arm" )
        Description: Built with PocketTheos on iOS Ubuntu ARM64
        Maintainer: PocketTheos
        Author: PocketTheos
        Section: Tweaks
        Depends: $( [ "$KIND" = "jailed" ] && echo "firmware (>= 14.0)" || echo "mobilesubstrate (>= 0.9.5000)" )
        EOF
                cat > "$DEST/${NAME}.plist" <<EOF
        { Filter = { Bundles = ( "${BUNDLE}" ); }; }
        EOF
                echo "Created PocketTheos project at $DEST"
                ;;

            build)
                DIR="${1:-.}"
                cd "$DIR"
                MEM_KB=$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo 2>/dev/null || echo 800000)
                JOBS=1
                if [ "${MEM_KB:-0}" -gt 1600000 ]; then
                    JOBS=2
                fi
                echo "[PocketTheos] Building in $(pwd) with -j${JOBS} (low-RAM disk TMPDIR, gzip package)..."
                make package -j"$JOBS" _THEOS_DEB_PACKAGE_COMPRESSION_FORMAT=gzip
                mkdir -p packages
                find .theos/obj -name "*.dylib" -exec cp -f {} packages/ \; 2>/dev/null || true
                drop_caches_safe
                echo "[PocketTheos] Artifacts in $(pwd)/packages:"
                ls -lh packages/
                ;;

            clean-ram)
                rm -rf /tmp/theos* /var/tmp/theos-tmp/* 2>/dev/null || true
                drop_caches_safe
                echo "[PocketTheos] Cleared temporary build buffers."
                ;;

            *)
                echo "PocketTheos — Custom Low-RAM Theos for Swipterm iOS Ubuntu ARM64"
                echo "Usage:"
                echo "  pocket-theos doctor"
                echo "  pocket-theos new <tweak|jailed|tool> <Name> [BundleID] [rootless|rootful]"
                echo "  pocket-theos build [project_dir]"
                echo "  pocket-theos clean-ram"
                ;;
        esac
        PTEOF
        chmod 0755 /usr/local/bin/pocket-theos

        rm -rf "$WORK_DIR"
        chown -R "$TARGET_USER:$TARGET_GROUP" "$THEOS_DIR"
        drop_mem

        echo "==> [6/6] Verifying PocketTheos installation..."
        su - "$TARGET_USER" -c "/usr/local/bin/pocket-theos doctor"
        echo "==> PocketTheos installed cleanly at $THEOS_DIR!"
        """#
    }

    // MARK: - OpenCode Server Transport

    private func sendViaOpenCode(
        prompt: String,
        sessionID: UUID,
        model: String,
        baseURL: String,
        system: LinuxSystem
    ) async throws -> String {
        let base = Self.normalizedBaseURL(baseURL)
        if openCodeSessionIDs[sessionID] == nil {
            do {
                openCodeSessionIDs[sessionID] = try await createOpenCodeSession(base: base)
            } catch {
                _ = await setupAndStartOpenCode(system: system)
                openCodeSessionIDs[sessionID] = try await createOpenCodeSession(base: base)
            }
        }
        guard let sid = openCodeSessionIDs[sessionID],
              let url = URL(string: "\(base)/session/\(sid)/message") else {
            throw NSError(domain: "OpenCode", code: -1, userInfo: [
                NSLocalizedDescriptionKey: AGL10n.t("Invalid OpenCode URL: \(base)", "URL OpenCode không hợp lệ: \(base)")
            ])
        }

        var payload: [String: Any] = [
            "parts": [["type": "text", "text": prompt]]
        ]
        if let slash = model.firstIndex(of: "/") {
            let pid = String(model[..<slash])
            let mid = String(model[model.index(after: slash)...])
            if !pid.isEmpty, !mid.isEmpty {
                payload["model"] = ["providerID": pid, "modelID": mid]
            }
        }

        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
            let msg = Self.parseAPIError(data: data, statusCode: http.statusCode)
            throw NSError(domain: "OpenCode", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "OpenCode", code: -2, userInfo: [
                NSLocalizedDescriptionKey: AGL10n.t("Invalid OpenCode JSON response", "Phản hồi JSON từ OpenCode không hợp lệ")
            ])
        }
        let parts = json["parts"] as? [[String: Any]] ?? []
        let texts = parts.compactMap { part -> String? in
            guard (part["type"] as? String) == "text" else { return nil }
            return part["text"] as? String
        }
        let joined = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? "[Empty OpenCode response]" : joined
    }

    private func createOpenCodeSession(base: String) async throws -> String {
        guard let url = URL(string: "\(base)/session") else {
            throw NSError(domain: "OpenCode", code: -1, userInfo: [
                NSLocalizedDescriptionKey: AGL10n.t("Invalid OpenCode URL", "URL OpenCode không hợp lệ")
            ])
        }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["title": currentSessionTitle])
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode < 400,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["id"] as? String else {
            throw NSError(domain: "OpenCode", code: -3, userInfo: [
                NSLocalizedDescriptionKey: AGL10n.t(
                    "OpenCode server not ready on \(base). Open Key -> OpenCode and tap Install & Start.",
                    "Máy chủ OpenCode chưa sẵn sàng tại \(base). Mở Chìa khoá -> OpenCode rồi nhấn Cài & Chạy."
                )
            ])
        }
        return id
    }

    // MARK: - OpenAI / DeepSeek / Custom Transport

    private static func normalizedBaseURL(_ raw: String) -> String {
        var base = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if base.hasSuffix("/chat/completions") {
            base = String(base.dropLast("/chat/completions".count))
        }
        return base
    }

    private func callOpenAICompatible(
        messages: [[String: Any]],
        model: String,
        apiKey: String,
        baseURL: String,
        onTextUpdate: (@MainActor (String) -> Void)? = nil
    ) async throws -> [String: Any] {
        let base = Self.normalizedBaseURL(baseURL)
        guard let url = URL(string: "\(base)/chat/completions") else {
            throw NSError(domain: "AntigravityAgent", code: -1, userInfo: [
                NSLocalizedDescriptionKey: AGL10n.t("Invalid Base URL: \(base)", "Base URL không hợp lệ: \(base)")
            ])
        }

        do {
            return try await postOpenAI(url: url, messages: messages, model: model, apiKey: apiKey, includeTools: true, onTextUpdate: onTextUpdate)
        } catch let err as NSError where err.code == 400 || err.code == 422 {
            // Some third-party OpenAI-compatible gateways/models reject the `tools` parameter
            return try await postOpenAI(url: url, messages: messages, model: model, apiKey: apiKey, includeTools: false, onTextUpdate: onTextUpdate)
        }
    }

    private func postOpenAI(
        url: URL,
        messages: [[String: Any]],
        model: String,
        apiKey: String,
        includeTools: Bool,
        onTextUpdate: (@MainActor (String) -> Void)? = nil
    ) async throws -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "messages": messages,
            "stream": true
        ]
        if includeTools {
            body["tools"] = openAIToolDeclarations
        }

        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
            var errData = Data()
            for try await byte in bytes {
                errData.append(byte)
                if errData.count >= 65_536 { break }
            }
            let msg = Self.parseAPIError(data: errData, statusCode: http.statusCode)
            throw NSError(domain: "OpenAIAPI", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: msg])
        }

        if let http = resp as? HTTPURLResponse,
           let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
           contentType.contains("application/json") {
            var jsonData = Data()
            for try await byte in bytes {
                jsonData.append(byte)
            }
            guard let json = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
                throw NSError(domain: "OpenAIAPI", code: -2, userInfo: [
                    NSLocalizedDescriptionKey: AGL10n.t("Invalid JSON response", "Phản hồi JSON không hợp lệ")
                ])
            }
            return json
        }

        let throttler = AGStreamUIThrottler(minIntervalNs: 100_000_000) { live in
            onTextUpdate?(live)
        }
        var streamedText = ""
        var streamedReasoning = ""
        var toolCallsByIndex: [Int: (id: String, name: String, arguments: String)] = [:]
        var sawSSEData = false
        var rawFallbackBuffer = ""

        for try await rawLine in bytes.lines {
            if Task.isCancelled {
                await throttler.flushAndStop()
                throw CancellationError()
            }
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if !sawSSEData && !line.hasPrefix("data:") {
                if !line.isEmpty {
                    rawFallbackBuffer += line
                }
                continue
            }
            guard line.hasPrefix("data:") else { continue }
            sawSSEData = true
            let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let choice = choices.first else {
                continue
            }

            if let delta = choice["delta"] as? [String: Any] {
                if let content = delta["content"] as? String, !content.isEmpty {
                    streamedText += content
                    throttler.schedule(streamedText)
                }
                if let reasoning = delta["reasoning_content"] as? String, !reasoning.isEmpty {
                    streamedReasoning += reasoning
                }
                if let tcDeltas = delta["tool_calls"] as? [[String: Any]] {
                    for tc in tcDeltas {
                        let idx = tc["index"] as? Int ?? 0
                        var entry = toolCallsByIndex[idx] ?? (id: UUID().uuidString, name: "", arguments: "")
                        if let tcID = tc["id"] as? String, !tcID.isEmpty {
                            entry.id = tcID
                        }
                        if let fn = tc["function"] as? [String: Any] {
                            if let name = fn["name"] as? String, !name.isEmpty {
                                entry.name += name
                            }
                            if let args = fn["arguments"] as? String, !args.isEmpty {
                                entry.arguments += args
                            }
                        }
                        toolCallsByIndex[idx] = entry
                    }
                }
            } else if choice["message"] is [String: Any] {
                await throttler.flushAndStop()
                return json
            }
        }
        await throttler.flushAndStop()

        if !sawSSEData && !rawFallbackBuffer.isEmpty,
           let fallbackData = rawFallbackBuffer.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: fallbackData) as? [String: Any] {
            return json
        }

        var messageDict: [String: Any] = [
            "role": "assistant",
            "content": streamedText
        ]
        if !streamedReasoning.isEmpty {
            messageDict["reasoning_content"] = streamedReasoning
        }
        if !toolCallsByIndex.isEmpty {
            let sortedCalls: [[String: Any]] = toolCallsByIndex.keys.sorted().compactMap { idx in
                guard let entry = toolCallsByIndex[idx] else { return nil }
                return [
                    "id": entry.id,
                    "type": "function",
                    "function": [
                        "name": entry.name,
                        "arguments": entry.arguments
                    ]
                ]
            }
            messageDict["tool_calls"] = sortedCalls
        }
        return ["choices": [["message": messageDict]]]
    }

    private static func parseAPIError(data: Data, statusCode: Int) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = json["error"] as? [String: Any],
           let message = err["message"] as? String {
            let prefix = statusCode == 429
                ? AGL10n.t("HTTP 429 (Quota/Rate limit): ", "HTTP 429 (Hết hạn mức / Quá tải): ")
                : "HTTP \(statusCode): "
            return prefix + message
        }
        let raw = String(data: data, encoding: .utf8) ?? "HTTP \(statusCode)"
        return "HTTP \(statusCode): \(raw)"
    }

    // MARK: - Tool Schemas

    private var geminiToolDeclarations: [[String: Any]] {
        [
            [
                "name": "list_dir",
                "description": "List files and folders inside Documents/Workspace.",
                "parameters": [
                    "type": "OBJECT",
                    "properties": ["path": ["type": "STRING", "description": "Relative path (empty for root)"]]
                ]
            ],
            [
                "name": "read_file",
                "description": "Read a UTF-8 text file inside Documents/Workspace.",
                "parameters": [
                    "type": "OBJECT",
                    "properties": ["path": ["type": "STRING"]],
                    "required": ["path"]
                ]
            ],
            [
                "name": "write_file",
                "description": "Create or overwrite a file inside Documents/Workspace.",
                "parameters": [
                    "type": "OBJECT",
                    "properties": [
                        "path": ["type": "STRING"],
                        "content": ["type": "STRING"]
                    ],
                    "required": ["path", "content"]
                ]
            ],
            [
                "name": "edit_file",
                "description": "Replace an exact target snippet in a file inside Documents/Workspace.",
                "parameters": [
                    "type": "OBJECT",
                    "properties": [
                        "path": ["type": "STRING"],
                        "target": ["type": "STRING"],
                        "replacement": ["type": "STRING"]
                    ],
                    "required": ["path", "target", "replacement"]
                ]
            ],
            [
                "name": "search_files",
                "description": "Search for a text query across Documents/Workspace.",
                "parameters": [
                    "type": "OBJECT",
                    "properties": ["query": ["type": "STRING"]],
                    "required": ["query"]
                ]
            ],
            [
                "name": "extract_archive",
                "description": "Extract a .zip or .tar archive inside Documents/Workspace.",
                "parameters": [
                    "type": "OBJECT",
                    "properties": ["path": ["type": "STRING"]],
                    "required": ["path"]
                ]
            ],
            [
                "name": "run_command",
                "description": "Execute a shell command inside the running Ubuntu Linux container.",
                "parameters": [
                    "type": "OBJECT",
                    "properties": ["command": ["type": "STRING"]],
                    "required": ["command"]
                ]
            ],
            [
                "name": "web_search",
                "description": "Search the web for documentation, APIs, errors, or articles.",
                "parameters": [
                    "type": "OBJECT",
                    "properties": ["query": ["type": "STRING"]],
                    "required": ["query"]
                ]
            ],
            [
                "name": "fetch_url",
                "description": "Fetch and extract readable text from an HTTP/HTTPS URL.",
                "parameters": [
                    "type": "OBJECT",
                    "properties": ["url": ["type": "STRING"]],
                    "required": ["url"]
                ]
            ]
        ]
    }

    private var openAIToolDeclarations: [[String: Any]] {
        [
            [
                "type": "function",
                "function": [
                    "name": "list_dir",
                    "description": "List files and folders inside Documents/Workspace.",
                    "parameters": [
                        "type": "object",
                        "properties": ["path": ["type": "string", "description": "Relative path (empty for root)"]]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "read_file",
                    "description": "Read a UTF-8 text file inside Documents/Workspace.",
                    "parameters": [
                        "type": "object",
                        "properties": ["path": ["type": "string"]],
                        "required": ["path"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "write_file",
                    "description": "Create or overwrite a file inside Documents/Workspace.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "path": ["type": "string"],
                            "content": ["type": "string"]
                        ],
                        "required": ["path", "content"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "edit_file",
                    "description": "Replace an exact target snippet in a file inside Documents/Workspace.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "path": ["type": "string"],
                            "target": ["type": "string"],
                            "replacement": ["type": "string"]
                        ],
                        "required": ["path", "target", "replacement"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "search_files",
                    "description": "Search for a text query across Documents/Workspace.",
                    "parameters": [
                        "type": "object",
                        "properties": ["query": ["type": "string"]],
                        "required": ["query"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "extract_archive",
                    "description": "Extract a .zip or .tar archive inside Documents/Workspace.",
                    "parameters": [
                        "type": "object",
                        "properties": ["path": ["type": "string"]],
                        "required": ["path"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "run_command",
                    "description": "Execute a shell command inside the running Ubuntu Linux container.",
                    "parameters": [
                        "type": "object",
                        "properties": ["command": ["type": "string"]],
                        "required": ["command"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "web_search",
                    "description": "Search the web for documentation, APIs, errors, or articles.",
                    "parameters": [
                        "type": "object",
                        "properties": ["query": ["type": "string"]],
                        "required": ["query"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "fetch_url",
                    "description": "Fetch and extract readable text from an HTTP/HTTPS URL.",
                    "parameters": [
                        "type": "object",
                        "properties": ["url": ["type": "string"]],
                        "required": ["url"]
                    ]
                ]
            ]
        ]
    }
}
