import Combine
import Foundation
import Security

struct AGWorkspaceFile: Identifiable, Hashable {
    let id: String
    let name: String
    let relativePath: String
    let isDirectory: Bool
    let size: Int64
}

struct AGSkill: Identifiable, Hashable {
    let id: String
    let name: String
    let description: String
    let body: String
}

enum AGKeychain {
    private static let service = "com.antigravity.swipterm.keys"

    static func save(_ value: String, account: String) {
        guard let data = value.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var insert = query
        insert[kSecValueData as String] = data
        SecItemAdd(insert as CFDictionary, nil)
    }

    static func load(account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let str = String(data: data, encoding: .utf8) else {
            return ""
        }
        return str
    }
}

@MainActor
final class AntigravityWorkspace: ObservableObject {
    @Published var currentRelativePath: String = ""
    @Published var files: [AGWorkspaceFile] = []
    @Published var skills: [AGSkill] = []
    @Published var rulesContent: String = ""

    let rootURL: URL
    private let fm = FileManager.default

    init() {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.rootURL = docs.appendingPathComponent("Workspace", isDirectory: true).standardizedFileURL
        bootstrap()
        refresh()
    }

    private func bootstrap() {
        try? fm.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let skillsDir = rootURL.appendingPathComponent(".agent/skills", isDirectory: true)
        try? fm.createDirectory(at: skillsDir, withIntermediateDirectories: true)

        let geminiMD = rootURL.appendingPathComponent("GEMINI.md")
        if !fm.fileExists(atPath: geminiMD.path) {
            let starter = """
            # Antigravity Rules
            - Operate strictly inside Documents/Workspace.
            - Use run_command to execute code inside the Ubuntu container.
            """
            try? starter.write(to: geminiMD, atomically: true, encoding: .utf8)
        }
    }

    func resolveSafeURL(_ relativePath: String) throws -> URL {
        let trimmed = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let candidate = trimmed.isEmpty ? rootURL : rootURL.appendingPathComponent(trimmed).standardizedFileURL
        guard candidate.path == rootURL.path || candidate.path.hasPrefix(rootURL.path + "/") else {
            throw NSError(domain: "AntigravityWorkspace", code: 403, userInfo: [NSLocalizedDescriptionKey: "Access outside Documents/Workspace is blocked"])
        }
        return candidate
    }

    func refresh() {
        files = (try? listDir(currentRelativePath)) ?? []
        loadSkillsAndRules()
    }

    func listDir(_ relativePath: String) throws -> [AGWorkspaceFile] {
        let target = try resolveSafeURL(relativePath)
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
        let urls = try fm.contentsOfDirectory(at: target, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        return urls.compactMap { url in
            let vals = try? url.resourceValues(forKeys: Set(keys))
            let isDir = vals?.isDirectory ?? false
            let size = Int64(vals?.fileSize ?? 0)
            let rel = url.path.replacingOccurrences(of: rootURL.path + "/", with: "")
            return AGWorkspaceFile(id: rel, name: url.lastPathComponent, relativePath: rel, isDirectory: isDir, size: size)
        }.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    func readFile(_ relativePath: String) throws -> String {
        let target = try resolveSafeURL(relativePath)
        return try String(contentsOf: target, encoding: .utf8)
    }

    func writeFile(_ relativePath: String, content: String) throws {
        let target = try resolveSafeURL(relativePath)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: target, atomically: true, encoding: .utf8)
        refresh()
    }

    func editFile(_ relativePath: String, target: String, replacement: String) throws {
        let current = try readFile(relativePath)
        guard current.contains(target) else {
            throw NSError(domain: "AntigravityWorkspace", code: 404, userInfo: [NSLocalizedDescriptionKey: "Target snippet not found in \(relativePath)"])
        }
        try writeFile(relativePath, content: current.replacingOccurrences(of: target, with: replacement))
    }

    func searchFiles(query: String) -> [String] {
        guard !query.isEmpty,
              let enumerator = fm.enumerator(at: rootURL, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        var matches: [String] = []
        for case let fileURL as URL in enumerator {
            guard (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let text = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
            let rel = fileURL.path.replacingOccurrences(of: rootURL.path + "/", with: "")
            for (idx, line) in text.components(separatedBy: "\n").enumerated() {
                if line.localizedCaseInsensitiveContains(query) {
                    matches.append("\(rel):\(idx + 1): \(line.trimmingCharacters(in: .whitespaces))")
                    if matches.count >= 40 { return matches }
                }
            }
        }
        return matches
    }

    func loadSkillsAndRules() {
        let geminiMD = rootURL.appendingPathComponent("GEMINI.md")
        rulesContent = (try? String(contentsOf: geminiMD, encoding: .utf8)) ?? ""

        let skillsDir = rootURL.appendingPathComponent(".agent/skills", isDirectory: true)
        guard let dirs = try? fm.contentsOfDirectory(at: skillsDir, includingPropertiesForKeys: [.isDirectoryKey]) else {
            skills = []
            return
        }
        var loaded: [AGSkill] = []
        for dir in dirs {
            let md = dir.appendingPathComponent("SKILL.md")
            guard let raw = try? String(contentsOf: md, encoding: .utf8) else { continue }
            let name = dir.lastPathComponent
            let descLine = raw.components(separatedBy: "\n").first(where: { $0.contains("description:") }) ?? ""
            let desc = descLine.replacingOccurrences(of: "description:", with: "").trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            loaded.append(AGSkill(id: name, name: name, description: desc, body: raw))
        }
        skills = loaded.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
