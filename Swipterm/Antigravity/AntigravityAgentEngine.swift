import Combine
import Foundation
import SwiptermKit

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
            return ["gemini-2.5-flash", "gemini-2.5-pro", "gemini-2.0-flash", "gemini-4-hydrogen-medium"]
        case .antigravityCLI:
            return ["agy-default", "gemini-4-hydrogen-medium", "gemini-2.5-pro", "gemini-2.5-flash"]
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

struct AGChatMessage: Identifiable, Codable, Equatable {
    let id: UUID
    let role: String
    var text: String
    var tools: [String]
    var attachedFiles: [String]
    var attachedImages: [Data]?
    var timestamp: Date

    init(
        id: UUID = UUID(),
        role: String,
        text: String,
        tools: [String] = [],
        attachedFiles: [String] = [],
        attachedImages: [Data]? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.tools = tools
        self.attachedFiles = attachedFiles
        self.attachedImages = attachedImages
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
    @Published var isThinking = false
    @Published var activeToolName: String?
    @Published var errorMessage: String?

    @Published var selectedProvider: AGAIProvider
    @Published var selectedModel: String
    @Published var apiKey: String
    @Published var customBaseURL: String
    @Published var availableModels: [String]
    @Published var agyAuthURL: URL?
    @Published var agyAuthStatus: String = ""
    @Published var isAgyAuthRunning = false

    private var historyContents: [[String: Any]] = []
    private var openCodeSessionID: String?
    private var agyAuthTerminal: LinuxTerminal?
    private var agyAuthTask: Task<Void, Never>?
    private var activeTask: Task<Void, Never>?
    private let sessionsFileURL: URL
    private let defaults = UserDefaults.standard

    init() {
        let savedProvider = AGAIProvider(rawValue: UserDefaults.standard.string(forKey: "ag_selected_provider") ?? "") ?? .gemini
        self.selectedProvider = savedProvider

        let loadedKey = Self.loadAPIKey(for: savedProvider)
        self.apiKey = loadedKey

        let savedBase = UserDefaults.standard.string(forKey: "ag_base_url_\(savedProvider.rawValue)") ?? savedProvider.defaultBaseURL
        self.customBaseURL = savedBase.isEmpty ? savedProvider.defaultBaseURL : savedBase

        let savedModel = UserDefaults.standard.string(forKey: "ag_model_\(savedProvider.rawValue)")
        self.selectedModel = (savedModel?.isEmpty == false) ? savedModel! : savedProvider.defaultModels.first!
        self.availableModels = savedProvider.defaultModels

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Antigravity", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.sessionsFileURL = dir.appendingPathComponent("sessions.json")
        loadSessions()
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

    var currentSessionTitle: String {
        if let id = currentSessionID, let session = sessions.first(where: { $0.id == id }) {
            return session.title
        }
        return "New Chat"
    }

    func switchProvider(_ provider: AGAIProvider) {
        selectedProvider = provider
        defaults.set(provider.rawValue, forKey: "ag_selected_provider")
        apiKey = Self.loadAPIKey(for: provider)
        customBaseURL = baseURL(for: provider)
        availableModels = provider.defaultModels
        let savedModel = defaults.string(forKey: "ag_model_\(provider.rawValue)")
        selectedModel = (savedModel?.isEmpty == false) ? savedModel! : provider.defaultModels.first!
        errorMessage = nil
        if !apiKey.isEmpty {
            Task { await fetchAvailableModels() }
        }
    }

    func selectModel(_ model: String) {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        selectedModel = trimmed
        defaults.set(trimmed, forKey: "ag_model_\(selectedProvider.rawValue)")
        if !availableModels.contains(trimmed) {
            availableModels.insert(trimmed, at: 0)
        }
    }

    func saveProviderSettings(
        provider: AGAIProvider,
        key: String,
        baseURL: String,
        customModel: String? = nil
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
        availableModels = provider.defaultModels
        errorMessage = nil

        if let customModel, !customModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            selectModel(customModel)
        } else {
            let savedModel = defaults.string(forKey: "ag_model_\(provider.rawValue)")
            selectedModel = (savedModel?.isEmpty == false) ? savedModel! : provider.defaultModels.first!
        }

        if !trimmedKey.isEmpty {
            Task { await fetchAvailableModels() }
        }
    }

    func cancelCurrentRun() {
        activeTask?.cancel()
        activeTask = nil
        isThinking = false
        activeToolName = nil
    }

    func fetchAvailableModels() async {
        if selectedProvider.requiresAPIKey && apiKey.isEmpty { return }
        switch selectedProvider {
        case .gemini:
            await fetchGeminiModels()
        case .antigravityCLI:
            break
        case .opencode:
            await fetchOpenCodeModels()
        case .openai, .deepseek, .custom:
            await fetchOpenAIModels()
        }
    }

    func installAntigravityCLI(system: LinuxSystem) async -> String {
        let cmd = """
        export PATH="$HOME/.local/bin:$HOME/.antigravity/bin:/usr/local/bin:$PATH"
        if ! command -v agy >/dev/null 2>&1; then
            curl -fsSL https://antigravity.google/cli/install.sh | bash
        fi
        export PATH="$HOME/.local/bin:$HOME/.antigravity/bin:/usr/local/bin:$PATH"
        which agy && agy --version
        """
        return await runInUbuntu(cmd, system: system)
    }

    func startAgyInAppLogin(system: LinuxSystem) {
        cancelAgyLogin()
        guard system.state == .running else {
            agyAuthStatus = "Ubuntu VM is not running yet."
            return
        }
        isAgyAuthRunning = true
        agyAuthURL = nil
        agyAuthStatus = "Starting agy login..."

        agyAuthTask = Task { @MainActor in
            do {
                let cmd = """
                export PATH="$HOME/.local/bin:$HOME/.antigravity/bin:/usr/local/bin:$PATH"
                if ! command -v agy >/dev/null 2>&1; then
                    curl -fsSL https://antigravity.google/cli/install.sh | bash
                fi
                export PATH="$HOME/.local/bin:$HOME/.antigravity/bin:/usr/local/bin:$PATH"
                exec agy
                """
                let handle = try await system.openSession(columns: 120, rows: 30, command: cmd)
                let terminal = handle.terminal
                let process = handle.process
                self.agyAuthTerminal = terminal

                let reader = Task.detached { [weak self] in
                    var buffer = ""
                    while let data = await terminal.read() {
                        guard let chunk = String(data: data, encoding: .utf8) else { continue }
                        buffer += Self.stripANSI(chunk)
                        if buffer.count > 16000 {
                            buffer = String(buffer.suffix(8000))
                        }
                        if let range = buffer.range(
                            of: "https://accounts\\.google\\.com/o/oauth2/auth[^\\s\\r\\n]+",
                            options: .regularExpression
                        ) {
                            let urlString = String(buffer[range])
                            if let url = URL(string: urlString) {
                                await MainActor.run {
                                    if self?.agyAuthURL == nil {
                                        self?.agyAuthURL = url
                                        self?.agyAuthStatus = "Tap 'Open Google Login', copy the code, and paste it below."
                                    }
                                }
                            }
                        }
                        if buffer.contains("Antigravity CLI") && buffer.contains("@") && buffer.contains(">") {
                            await MainActor.run {
                                self?.agyAuthStatus = "Signed in! You can save and start chatting."
                                self?.isAgyAuthRunning = false
                            }
                            try? process.send(.kill)
                            terminal.close()
                            break
                        }
                    }
                }
                _ = await process.termination
                terminal.close()
                await reader.value
            } catch {
                self.agyAuthStatus = "Login error: \(error.localizedDescription)"
            }
            self.agyAuthTerminal = nil
            self.isAgyAuthRunning = false
        }
    }

    func submitAgyAuthCode(_ code: String) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let terminal = agyAuthTerminal else { return }
        agyAuthStatus = "Verifying authorization code..."
        Task.detached {
            await terminal.write(Data((trimmed + "\r").utf8))
        }
    }

    func cancelAgyLogin() {
        agyAuthTask?.cancel()
        agyAuthTask = nil
        agyAuthTerminal?.close()
        agyAuthTerminal = nil
        isAgyAuthRunning = false
    }

    func setupAndStartOpenCode(system: LinuxSystem) async -> String {
        let cmd = """
        export PATH="$HOME/.opencode/bin:$HOME/.local/bin:$PATH"
        if ! command -v opencode >/dev/null 2>&1; then
            curl -fsSL https://opencode.ai/install | bash
        fi
        export PATH="$HOME/.opencode/bin:$HOME/.local/bin:$PATH"
        if ! pgrep -f "opencode serve" >/dev/null 2>&1; then
            nohup opencode serve --port 4096 --hostname 0.0.0.0 >/tmp/opencode.log 2>&1 &
            sleep 2
        fi
        pgrep -af "opencode serve" || tail -n 10 /tmp/opencode.log
        """
        let output = await runInUbuntu(cmd, system: system)
        system.network.setForwarding(LinuxPort(.tcp, 4096), enabled: true)
        await fetchOpenCodeModels()
        return output
    }

    private func fetchOpenCodeModels() async {
        let base = Self.normalizedBaseURL(customBaseURL)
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
                availableModels = found
                if !found.contains(selectedModel), let first = found.first {
                    selectModel(first)
                }
            }
        } catch {
            // Keep defaults if OpenCode server is not running yet
        }
    }

    private func fetchGeminiModels() async {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models?key=\(apiKey)") else {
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
                availableModels = fetched
                if !fetched.contains(selectedModel) {
                    let preferred = ["gemini-2.5-flash", "gemini-2.5-pro", "gemini-2.0-flash"]
                    let chosen = preferred.first(where: { fetched.contains($0) }) ?? fetched.first!
                    selectModel(chosen)
                }
            }
        } catch {
            // Keep existing defaults if offline
        }
    }

    private func fetchOpenAIModels() async {
        let base = Self.normalizedBaseURL(customBaseURL)
        guard let url = URL(string: "\(base)/models") else { return }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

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
                availableModels = fetched
                if !fetched.contains(selectedModel) {
                    selectModel(fetched.first!)
                }
            }
        } catch {
            // Keep defaults if endpoint doesn't expose /models
        }
    }

    // MARK: - Session Management

    func newChat() {
        persistCurrentSession()
        openCodeSessionID = nil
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
        guard let id = currentSessionID,
              let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].messages = messages
        sessions[idx].model = selectedModel
        sessions[idx].provider = selectedProvider
        sessions[idx].updatedAt = Date()
        if let encoded = try? JSONSerialization.data(withJSONObject: historyContents) {
            sessions[idx].historyData = encoded
        }
        sessions.sort { $0.updatedAt > $1.updatedAt }
        saveSessionsToDisk()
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
        guard let data = try? JSONEncoder().encode(sessions) else { return }
        try? data.write(to: sessionsFileURL, options: .atomic)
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
            errorMessage = "Tap the key icon above to set your \(selectedProvider.displayName) API Key."
            return
        }

        errorMessage = nil
        isThinking = true
        activeToolName = nil

        let displayPrompt = clean.isEmpty ? (attachedImages.isEmpty ? "Analyze attached files." : "Analyze attached image(s).") : clean
        ensureActiveSession(firstPrompt: displayPrompt)

        let priorMessages = messages
        messages.append(AGChatMessage(
            role: "user",
            text: displayPrompt,
            tools: [],
            attachedFiles: attachedFiles,
            attachedImages: attachedImages.isEmpty ? nil : attachedImages
        ))

        let savedHistoryCount = historyContents.count
        let enrichedPrompt = await buildEnrichedPrompt(displayPrompt, attachedFiles: attachedFiles, workspace: workspace, system: system)

        let task = Task { @MainActor in
            var activeTools: [String] = []
            var completedSuccessfully = false

            defer {
                if !completedSuccessfully {
                    historyContents = Array(historyContents.prefix(savedHistoryCount))
                }
                isThinking = false
                activeToolName = nil
                activeTask = nil
                persistCurrentSession()
            }

            if selectedProvider == .antigravityCLI {
                do {
                    activeToolName = "agy"
                    let reply = try await sendViaAntigravityCLI(
                        prompt: enrichedPrompt,
                        attachedImages: attachedImages,
                        priorMessages: priorMessages,
                        system: system
                    )
                    messages.append(AGChatMessage(role: "assistant", text: reply, tools: ["agy"]))
                    completedSuccessfully = true
                    return
                } catch is CancellationError {
                    return
                } catch {
                    errorMessage = error.localizedDescription
                    return
                }
            } else if selectedProvider == .opencode {
                do {
                    system.network.setForwarding(LinuxPort(.tcp, 4096), enabled: true)
                    let reply = try await sendViaOpenCode(prompt: enrichedPrompt, system: system)
                    messages.append(AGChatMessage(role: "assistant", text: reply, tools: ["opencode"]))
                    completedSuccessfully = true
                    return
                } catch is CancellationError {
                    return
                } catch {
                    errorMessage = error.localizedDescription
                    return
                }
            } else if selectedProvider == .gemini {
                var userParts: [[String: Any]] = [["text": enrichedPrompt]]
                for imgData in attachedImages {
                    userParts.append([
                        "inlineData": [
                            "mimeType": "image/jpeg",
                            "data": imgData.base64EncodedString()
                        ]
                    ])
                }
                historyContents.append(["role": "user", "parts": userParts])
                persistCurrentSession()

                for _ in 0..<12 {
                    if Task.isCancelled { return }
                    do {
                        let response = try await callGeminiWithRetry(workspace: workspace)
                        if Task.isCancelled { return }

                        guard let candidates = response["candidates"] as? [[String: Any]],
                              let content = candidates.first?["content"] as? [String: Any],
                              let parts = content["parts"] as? [[String: Any]] else {
                            errorMessage = "Empty response from Gemini API"
                            return
                        }

                        historyContents.append(["role": "model", "parts": parts])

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
                            messages.append(AGChatMessage(role: "assistant", text: finalText, tools: activeTools))
                            completedSuccessfully = true
                            return
                        }

                        var responseParts: [[String: Any]] = []
                        for call in functionCalls {
                            if Task.isCancelled { return }
                            activeTools.append(call.name)
                            activeToolName = call.name
                            let result = await executeTool(name: call.name, args: call.args, workspace: workspace, system: system)
                            responseParts.append([
                                "functionResponse": [
                                    "name": call.name,
                                    "response": ["result": result]
                                ]
                            ])
                        }
                        historyContents.append(["role": "user", "parts": responseParts])
                    } catch is CancellationError {
                        return
                    } catch {
                        errorMessage = error.localizedDescription
                        return
                    }
                }
                errorMessage = "Reached max tool iterations (12)."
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
                persistCurrentSession()

                for _ in 0..<12 {
                    if Task.isCancelled { return }
                    do {
                        let response = try await callOpenAICompatible(messages: openAIMessages)
                        if Task.isCancelled { return }

                        guard let choices = response["choices"] as? [[String: Any]],
                              let message = choices.first?["message"] as? [String: Any] else {
                            errorMessage = "Empty response from \(selectedProvider.displayName) API"
                            return
                        }

                        let textContent = (message["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let toolCalls = message["tool_calls"] as? [[String: Any]] ?? []

                        if toolCalls.isEmpty {
                            messages.append(AGChatMessage(role: "assistant", text: textContent, tools: activeTools))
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
                            activeToolName = name
                            let result = await executeTool(name: name, args: args, workspace: workspace, system: system)
                            openAIMessages.append([
                                "role": "tool",
                                "tool_call_id": callID,
                                "content": result
                            ])
                        }
                    } catch is CancellationError {
                        return
                    } catch {
                        errorMessage = error.localizedDescription
                        return
                    }
                }
                errorMessage = "Reached max tool iterations (12)."
            }
        }

        activeTask = task
        await task.value
    }

    private func buildSystemPrompt(workspace: AntigravityWorkspace) -> String {
        let skillList = workspace.skills.map { "- /\($0.name): \($0.description)" }.joined(separator: "\n")
        return """
        You are Antigravity running locally on iOS inside Swipterm (Ubuntu ARM64).
        \(workspace.rulesContent)
        Available custom skills in .agent/skills:
        \(skillList.isEmpty ? "(none)" : skillList)
        Use list_dir/read_file/write_file/edit_file/search_files/extract_archive for Documents/Workspace, and run_command to execute inside Ubuntu.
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
        system: LinuxSystem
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
                try workspace.writeFile(path, content: content)
                return "Wrote \(path)"
            case "edit_file":
                let path = args["path"] as? String ?? ""
                let target = args["target"] as? String ?? ""
                let replacement = args["replacement"] as? String ?? ""
                try workspace.editFile(path, target: target, replacement: replacement)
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
            default:
                return "Unknown tool: \(name)"
            }
        } catch {
            return "Tool error: \(error.localizedDescription)"
        }
    }

    func runUbuntuShell(_ command: String, system: LinuxSystem, timeoutSeconds: Int = 180) async -> String {
        await runInUbuntu(command, system: system, timeoutSeconds: timeoutSeconds)
    }

    private func runInUbuntu(_ command: String, system: LinuxSystem, timeoutSeconds: Int = 180) async -> String {
        guard system.state == .running else {
            return "[Ubuntu VM is not running yet. Switch to the Terminal tab to wait for boot.]"
        }
        do {
            let handle = try await system.openSession(columns: 120, rows: 30, command: command)
            let terminal = handle.terminal
            let process = handle.process
            let reader = Task.detached {
                var collected = Data()
                while let data = await terminal.read() {
                    collected.append(data)
                }
                return String(data: collected, encoding: .utf8) ?? ""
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
                try? process.send(.kill)
                terminal.close()
            }
            let timedOut = timeoutTask.isCancelled == false && {
                if case let .signaled(sig) = termination, sig.rawValue == 9 { return true }
                return false
            }()
            timeoutTask.cancel()
            terminal.close()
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

    private static func clipToolOutput(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let head = text.prefix(limit / 3)
        let tail = text.suffix((limit * 2) / 3)
        return "\(head)\n\n...[truncated \(text.count - limit) chars]...\n\n\(tail)"
    }

    // MARK: - Gemini Transport

    private func callGeminiWithRetry(workspace: AntigravityWorkspace) async throws -> [String: Any] {
        do {
            return try await callGemini(workspace: workspace, model: selectedModel)
        } catch let err as NSError where err.code == 429 || err.code == 404 {
            if err.code == 429 {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if let retryOk = try? await callGemini(workspace: workspace, model: selectedModel) {
                    return retryOk
                }
            }

            let preferredFallbacks = [
                "gemini-2.5-flash",
                "gemini-2.5-flash-lite",
                "gemini-2.0-flash",
                "gemini-2.0-flash-lite",
                "gemini-2.5-pro"
            ]
            var candidates: [String] = preferredFallbacks.filter { $0 != selectedModel && availableModels.contains($0) }
            for m in availableModels where m != selectedModel && !candidates.contains(m) && m.lowercased().contains("flash") {
                candidates.append(m)
            }
            for fallback in candidates.prefix(4) {
                if Task.isCancelled { throw CancellationError() }
                if let ok = try? await callGemini(workspace: workspace, model: fallback) {
                    selectModel(fallback)
                    return ok
                }
            }
            throw err
        }
    }

    private func callGemini(workspace: AntigravityWorkspace, model: String) async throws -> [String: Any] {
        let urlString = "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent?key=\(apiKey)"
        guard let url = URL(string: urlString) else {
            throw NSError(domain: "AntigravityAgent", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid Gemini URL"])
        }

        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": buildSystemPrompt(workspace: workspace)]]],
            "contents": historyContents,
            "tools": [["functionDeclarations": geminiToolDeclarations]]
        ]

        var req = URLRequest(url: url, timeoutInterval: 60)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
            let msg = Self.parseAPIError(data: data, statusCode: http.statusCode)
            throw NSError(domain: "GeminiAPI", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "GeminiAPI", code: -2, userInfo: [NSLocalizedDescriptionKey: "Invalid JSON response"])
        }
        return json
    }

    // MARK: - Antigravity CLI (agy) Transport

    private func sendViaAntigravityCLI(
        prompt: String,
        attachedImages: [Data],
        priorMessages: [AGChatMessage],
        system: LinuxSystem
    ) async throws -> String {
        var imagePaths: [String] = []
        if !attachedImages.isEmpty, let fs = system.guestFileSystem {
            let stamp = Int(Date().timeIntervalSince1970)
            for (idx, data) in attachedImages.enumerated() {
                let path = "/tmp/agy_img_\(stamp)_\(idx).jpg"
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

        let cleanupPaths = imagePaths.map { "'\($0)'" }.joined(separator: " ")
        let b64 = Data(fullPrompt.utf8).base64EncodedString()
        let cmd = """
        export PATH="$HOME/.local/bin:$HOME/.antigravity/bin:/usr/local/bin:$PATH"
        if ! command -v agy >/dev/null 2>&1; then
            curl -fsSL https://antigravity.google/cli/install.sh | bash
        fi
        export PATH="$HOME/.local/bin:$HOME/.antigravity/bin:/usr/local/bin:$PATH"
        printf '%s' '\(b64)' | base64 -d > /tmp/agy_prompt.txt
        echo "__AGY_BEGIN__"
        TERM=dumb agy -p "$(cat /tmp/agy_prompt.txt)" --output-format text < /dev/null
        echo ""
        echo "__AGY_END__"
        rm -f /tmp/agy_prompt.txt \(cleanupPaths)
        """
        let raw = await runInUbuntu(cmd, system: system, timeoutSeconds: 600)
        var cleaned = Self.stripANSI(raw).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if let beginRange = cleaned.range(of: "__AGY_BEGIN__") {
            cleaned = String(cleaned[beginRange.upperBound...])
        }
        if let endRange = cleaned.range(of: "__AGY_END__") {
            cleaned = String(cleaned[..<endRange.lowerBound])
        }
        cleaned = cleaned
            .replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty {
            throw NSError(domain: "AntigravityCLI", code: -1, userInfo: [NSLocalizedDescriptionKey: "Empty output from agy. Make sure you signed in via Key -> Antigravity CLI -> Sign in with Google (Pro)."])
        }
        return cleaned
    }

    private nonisolated static func stripANSI(_ text: String) -> String {
        text.replacingOccurrences(
            of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]",
            with: "",
            options: .regularExpression
        )
    }

    // MARK: - OpenCode Server Transport

    private func sendViaOpenCode(prompt: String, system: LinuxSystem) async throws -> String {
        let base = Self.normalizedBaseURL(customBaseURL)
        if openCodeSessionID == nil {
            do {
                openCodeSessionID = try await createOpenCodeSession(base: base)
            } catch {
                _ = await setupAndStartOpenCode(system: system)
                openCodeSessionID = try await createOpenCodeSession(base: base)
            }
        }
        guard let sid = openCodeSessionID,
              let url = URL(string: "\(base)/session/\(sid)/message") else {
            throw NSError(domain: "OpenCode", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid OpenCode URL: \(base)"])
        }

        var payload: [String: Any] = [
            "parts": [["type": "text", "text": prompt]]
        ]
        if let slash = selectedModel.firstIndex(of: "/") {
            let pid = String(selectedModel[..<slash])
            let mid = String(selectedModel[selectedModel.index(after: slash)...])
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
            throw NSError(domain: "OpenCode", code: -2, userInfo: [NSLocalizedDescriptionKey: "Invalid OpenCode JSON response"])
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
            throw NSError(domain: "OpenCode", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid OpenCode URL"])
        }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["title": currentSessionTitle])
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode < 400,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["id"] as? String else {
            throw NSError(domain: "OpenCode", code: -3, userInfo: [NSLocalizedDescriptionKey: "OpenCode server not ready on \(base). Open Key -> OpenCode and tap Install & Start."])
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

    private func callOpenAICompatible(messages: [[String: Any]]) async throws -> [String: Any] {
        let base = Self.normalizedBaseURL(customBaseURL)
        guard let url = URL(string: "\(base)/chat/completions") else {
            throw NSError(domain: "AntigravityAgent", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid Base URL: \(base)"])
        }

        do {
            return try await postOpenAI(url: url, messages: messages, includeTools: true)
        } catch let err as NSError where err.code == 400 || err.code == 422 {
            // Some third-party OpenAI-compatible gateways/models reject the `tools` parameter
            return try await postOpenAI(url: url, messages: messages, includeTools: false)
        }
    }

    private func postOpenAI(url: URL, messages: [[String: Any]], includeTools: Bool) async throws -> [String: Any] {
        var body: [String: Any] = [
            "model": selectedModel,
            "messages": messages
        ]
        if includeTools {
            body["tools"] = openAIToolDeclarations
        }

        var req = URLRequest(url: url, timeoutInterval: 90)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
            let msg = Self.parseAPIError(data: data, statusCode: http.statusCode)
            throw NSError(domain: "OpenAIAPI", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "OpenAIAPI", code: -2, userInfo: [NSLocalizedDescriptionKey: "Invalid JSON response"])
        }
        return json
    }

    private static func parseAPIError(data: Data, statusCode: Int) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = json["error"] as? [String: Any],
           let message = err["message"] as? String {
            let prefix = statusCode == 429 ? "HTTP 429 (Quota/Rate limit): " : "HTTP \(statusCode): "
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
            ]
        ]
    }
}
