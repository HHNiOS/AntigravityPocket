import Combine
import Foundation
import SwiptermKit

struct AGChatMessage: Identifiable, Codable, Equatable {
    let id: UUID
    let role: String
    var text: String
    var tools: [String]
    var attachedFiles: [String]
    var timestamp: Date

    init(
        id: UUID = UUID(),
        role: String,
        text: String,
        tools: [String] = [],
        attachedFiles: [String] = [],
        timestamp: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.tools = tools
        self.attachedFiles = attachedFiles
        self.timestamp = timestamp
    }
}

struct AGChatSession: Identifiable, Codable, Equatable {
    let id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var model: String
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
    @Published var selectedModel: String = "gemini-4-hydrogen-medium"
    @Published var apiKey: String = AGKeychain.load(account: "gemini_api_key")
    @Published var availableModels: [String] = [
        "gemini-4-hydrogen-medium",
        "gemini-4-neon-medium",
        "gemini-4-carbon-medium",
        "gemini-2.5-pro",
        "gemini-2.5-flash"
    ]

    private var historyContents: [[String: Any]] = []
    private var activeTask: Task<Void, Never>?
    private let sessionsFileURL: URL

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Antigravity", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.sessionsFileURL = dir.appendingPathComponent("sessions.json")
        loadSessions()
    }

    var currentSessionTitle: String {
        if let id = currentSessionID, let session = sessions.first(where: { $0.id == id }) {
            return session.title
        }
        return "New Chat"
    }

    func saveAPIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        apiKey = trimmed
        errorMessage = nil
        AGKeychain.save(trimmed, account: "gemini_api_key")
        Task { await fetchAvailableModels() }
    }

    func cancelCurrentRun() {
        activeTask?.cancel()
        activeTask = nil
        isThinking = false
        activeToolName = nil
    }

    func fetchAvailableModels() async {
        guard !apiKey.isEmpty,
              let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models?key=\(apiKey)") else {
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
                    selectedModel = preferred.first(where: { fetched.contains($0) }) ?? fetched.first!
                }
            }
        } catch {
            // Keep existing defaults if offline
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
        selectedModel = session.model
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
                selectedModel = next.model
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
            if !first.model.isEmpty {
                selectedModel = first.model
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
        workspace: AntigravityWorkspace,
        system: LinuxSystem
    ) async {
        let clean = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!clean.isEmpty || !attachedFiles.isEmpty), !isThinking else { return }
        guard !apiKey.isEmpty else {
            errorMessage = "Tap the key icon above to set your Gemini API Key."
            return
        }

        errorMessage = nil
        isThinking = true
        activeToolName = nil

        let displayPrompt = clean.isEmpty ? "Analyze attached files." : clean
        ensureActiveSession(firstPrompt: displayPrompt)
        messages.append(AGChatMessage(role: "user", text: displayPrompt, tools: [], attachedFiles: attachedFiles))

        let savedHistoryCount = historyContents.count
        let enrichedPrompt = buildEnrichedPrompt(displayPrompt, attachedFiles: attachedFiles, workspace: workspace)
        historyContents.append(["role": "user", "parts": [["text": enrichedPrompt]]])
        persistCurrentSession()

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
        }

        activeTask = task
        await task.value
    }

    private func buildEnrichedPrompt(
        _ prompt: String,
        attachedFiles: [String],
        workspace: AntigravityWorkspace
    ) -> String {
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
                if let content = try? workspace.readFile(relPath) {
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

    private func runInUbuntu(_ command: String, system: LinuxSystem) async -> String {
        guard let runtime = await system.runningRuntime() else {
            return "[Ubuntu VM is not running yet. Switch to the Terminal tab to wait for boot.]"
        }
        do {
            let terminal = try runtime.makeTerminal(size: LinuxTerminal.Size(columns: 100, rows: 30))
            let cfg = LinuxProcess.Configuration(
                executablePath: "/bin/bash",
                arguments: ["-lc", command],
                environment: [
                    "PATH": "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
                    "TERM": "xterm-256color",
                    "HOME": "/root"
                ],
                workingDirectory: "/root",
                standardInput: .null,
                standardOutput: .terminal(terminal),
                standardError: .terminal(terminal)
            )
            let process = try await runtime.spawn(cfg)
            let reader = Task.detached {
                var collected = Data()
                while let data = await terminal.read() {
                    collected.append(data)
                }
                return String(data: collected, encoding: .utf8) ?? ""
            }
            let timeoutTask = Task {
                try? await Task.sleep(nanoseconds: 90_000_000_000)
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
                return timedOut ? output + "\n[Timed out after 90s]" : output
            }
            if timedOut {
                return "[Command timed out after 90s with no output]"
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
                    selectedModel = fallback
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

        let skillList = workspace.skills.map { "- /\($0.name): \($0.description)" }.joined(separator: "\n")
        let systemPrompt = """
        You are Antigravity running locally on iOS inside Swipterm (Ubuntu ARM64).
        \(workspace.rulesContent)
        Available custom skills in .agent/skills:
        \(skillList.isEmpty ? "(none)" : skillList)
        Use list_dir/read_file/write_file/edit_file/search_files/extract_archive for Documents/Workspace, and run_command to execute inside Ubuntu.
        """

        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": systemPrompt]]],
            "contents": historyContents,
            "tools": [["functionDeclarations": toolDeclarations]]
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

    private static func parseAPIError(data: Data, statusCode: Int) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = json["error"] as? [String: Any],
           let message = err["message"] as? String {
            let prefix = statusCode == 429 ? "HTTP 429 (Quota/Rate limit — try switching model or waiting): " : "HTTP \(statusCode): "
            return prefix + message
        }
        let raw = String(data: data, encoding: .utf8) ?? "HTTP \(statusCode)"
        return "HTTP \(statusCode): \(raw)"
    }

    private var toolDeclarations: [[String: Any]] {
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
}
