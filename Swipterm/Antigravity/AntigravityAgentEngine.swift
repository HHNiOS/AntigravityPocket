import Combine
import Foundation
import SwiptermKit

struct AGChatMessage: Identifiable, Equatable {
    let id: UUID = UUID()
    let role: String
    var text: String
    var tools: [String]
}

@MainActor
final class AntigravityAgentEngine: ObservableObject {
    @Published var messages: [AGChatMessage] = []
    @Published var isThinking = false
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

    func saveAPIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        apiKey = trimmed
        AGKeychain.save(trimmed, account: "gemini_api_key")
        Task { await fetchAvailableModels() }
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
                return rawName.replacingOccurrences(of: "models/", with: "")
            }
            if !fetched.isEmpty {
                availableModels = fetched
                if !fetched.contains(selectedModel), let first = fetched.first {
                    selectedModel = first
                }
            }
        } catch {
            // Keep existing defaults if offline
        }
    }

    func resetChat() {
        messages.removeAll()
        historyContents.removeAll()
        errorMessage = nil
    }

    func send(_ prompt: String, workspace: AntigravityWorkspace, system: LinuxSystem) async {
        let clean = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !isThinking else { return }
        guard !apiKey.isEmpty else {
            errorMessage = "Tap the key icon above to set your Gemini API Key."
            return
        }

        errorMessage = nil
        isThinking = true
        defer { isThinking = false }

        messages.append(AGChatMessage(role: "user", text: clean, tools: []))
        historyContents.append(["role": "user", "parts": [["text": clean]]])

        var activeTools: [String] = []

        for _ in 0..<10 {
            do {
                let response = try await callGemini(workspace: workspace)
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
                    return
                }

                var responseParts: [[String: Any]] = []
                for call in functionCalls {
                    activeTools.append(call.name)
                    let result = await executeTool(name: call.name, args: call.args, workspace: workspace, system: system)
                    responseParts.append([
                        "functionResponse": [
                            "name": call.name,
                            "response": ["result": result]
                        ]
                    ])
                }
                historyContents.append(["role": "user", "parts": responseParts])
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        }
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
            let termination = await process.termination
            terminal.close()
            let output = await reader.value
            if !output.isEmpty {
                return output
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

    private func callGemini(workspace: AntigravityWorkspace) async throws -> [String: Any] {
        let urlString = "https://generativelanguage.googleapis.com/v1beta/models/\(selectedModel):generateContent?key=\(apiKey)"
        guard let url = URL(string: urlString) else {
            throw NSError(domain: "AntigravityAgent", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid Gemini URL"])
        }

        let skillList = workspace.skills.map { "- /\($0.name): \($0.description)" }.joined(separator: "\n")
        let systemPrompt = """
        You are Antigravity running locally on iOS inside Swipterm (Ubuntu ARM64).
        \(workspace.rulesContent)
        Available custom skills in .agent/skills:
        \(skillList.isEmpty ? "(none)" : skillList)
        Use list_dir/read_file/write_file/edit_file/search_files for Documents/Workspace, and run_command to execute inside Ubuntu.
        """

        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": systemPrompt]]],
            "contents": historyContents,
            "tools": [["functionDeclarations": toolDeclarations]]
        ]

        var req = URLRequest(url: url, timeoutInterval: 45)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
            let msg = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw NSError(domain: "GeminiAPI", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "GeminiAPI", code: -2, userInfo: [NSLocalizedDescriptionKey: "Invalid JSON response"])
        }
        return json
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
