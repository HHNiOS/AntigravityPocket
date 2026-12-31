import Combine
import Foundation
import Security
import SwiptermKit

struct AGWorkspaceFile: Identifiable, Hashable {
    let id: String
    let name: String
    let relativePath: String
    let isDirectory: Bool
    let size: Int64

    var isArchive: Bool {
        let lower = name.lowercased()
        return lower.hasSuffix(".zip")
            || lower.hasSuffix(".tar")
            || lower.hasSuffix(".tar.gz")
            || lower.hasSuffix(".tgz")
            || lower.hasSuffix(".tar.xz")
            || lower.hasSuffix(".txz")
            || lower.hasSuffix(".tar.bz2")
            || lower.hasSuffix(".tbz2")
            || lower.hasSuffix(".tar.zst")
    }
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
    @Published var allFiles: [AGWorkspaceFile] = []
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
            - Operate strictly inside Documents/Workspace or the Ubuntu ARM64 container.
            - Use run_command to execute code inside the Ubuntu container.
            - For iOS tweaks / Mach-O dylibs / deb packages, ALWAYS use `pocket-theos` (`$HOME/theos`) instead of upstream `install-theos` to prevent RAM overflow on iOS.
            - Store large temporary archives or build intermediates in `/var/tmp` (disk-backed), NEVER in `/tmp` (RAM tmpfs).
            """
            try? starter.write(to: geminiMD, atomically: true, encoding: .utf8)
        }

        let pocketTheosSkillDir = skillsDir.appendingPathComponent("pocket-theos", isDirectory: true)
        let pocketTheosSkillMD = pocketTheosSkillDir.appendingPathComponent("SKILL.md")
        if !fm.fileExists(atPath: pocketTheosSkillMD.path) {
            try? fm.createDirectory(at: pocketTheosSkillDir, withIntermediateDirectories: true)
            let skillContent = """
            ---
            name: pocket-theos
            description: Low-RAM custom Theos toolchain for Swipterm Ubuntu ARM64 on iOS (pocket-theos install, doctor, new, build)
            ---

            # PocketTheos (Swipterm iOS ARM64 Low-RAM Theos)

            Never run upstream `install-theos` (its 3.5 GB Swift tarball + `/tmp` tmpfs + multi-threaded `git index-pack` causes iOS Jetsam OOM).
            Always use `pocket-theos` inside Ubuntu:

            - Install / repair toolchain & SDK: `pocket-theos install`
            - Verify compiler, `ld64.lld`, `ldid`, and `iPhoneOS.sdk`: `pocket-theos doctor`
            - Scaffold project:
              - Rootless tweak (`/var/jb`): `pocket-theos new tweak MyTweak com.target.app rootless`
              - Rootful tweak: `pocket-theos new tweak MyTweak com.target.app rootful`
              - Jailed dylib (ESign / Feather / Sideloadly): `pocket-theos new jailed MyMenu com.target.app`
            - Compile with low-RAM guard (`TMPDIR=/var/tmp/theos-tmp`, `-j1`, gzip deb): `pocket-theos build /path/to/project`
            """
            try? skillContent.write(to: pocketTheosSkillMD, atomically: true, encoding: .utf8)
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
        allFiles = collectAllFiles()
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

    private func collectAllFiles(limit: Int = 300) -> [AGWorkspaceFile] {
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var items: [AGWorkspaceFile] = []
        for case let url as URL in enumerator {
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            let isDir = vals?.isDirectory ?? false
            guard !isDir else { continue }
            let size = Int64(vals?.fileSize ?? 0)
            let rel = url.path.replacingOccurrences(of: rootURL.path + "/", with: "")
            items.append(AGWorkspaceFile(id: rel, name: url.lastPathComponent, relativePath: rel, isDirectory: false, size: size))
            if items.count >= limit { break }
        }
        return items.sorted { $0.relativePath.localizedCaseInsensitiveCompare($1.relativePath) == .orderedAscending }
    }

    func readFile(_ relativePath: String) throws -> String {
        let target = try resolveSafeURL(relativePath)
        let maxReadBytes = 1_048_576
        if let attrs = try? fm.attributesOfItem(atPath: target.path),
           let fileSize = (attrs[.size] as? NSNumber)?.intValue,
           fileSize > maxReadBytes {
            let handle = try FileHandle(forReadingFrom: target)
            defer { try? handle.close() }
            let prefixData = handle.readData(ofLength: 524_288)
            let text = String(decoding: prefixData, as: UTF8.self)
            return "\(text)\n\n...[truncated: file is \(fileSize) bytes, showing first 512 KB]"
        }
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

    func createDirectory(_ relativePath: String) throws {
        let target = try resolveSafeURL(relativePath)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        refresh()
    }

    func deleteItem(_ relativePath: String) throws {
        let target = try resolveSafeURL(relativePath)
        guard target.path != rootURL.path else { return }
        try fm.removeItem(at: target)
        refresh()
    }

    @discardableResult
    func importExternalURL(_ externalURL: URL, into relativeDir: String) throws -> String {
        let accessed = externalURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                externalURL.stopAccessingSecurityScopedResource()
            }
        }
        let destDir = try resolveSafeURL(relativeDir)
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        let destURL = destDir.appendingPathComponent(externalURL.lastPathComponent).standardizedFileURL
        guard destURL.path.hasPrefix(rootURL.path + "/") else {
            throw NSError(domain: "AntigravityWorkspace", code: 403, userInfo: [NSLocalizedDescriptionKey: "Invalid destination path"])
        }
        if fm.fileExists(atPath: destURL.path) {
            try fm.removeItem(at: destURL)
        }
        try fm.copyItem(at: externalURL, to: destURL)
        refresh()
        return destURL.path.replacingOccurrences(of: rootURL.path + "/", with: "")
    }

    @discardableResult
    func extractArchive(_ relativePath: String) throws -> String {
        let archiveURL = try resolveSafeURL(relativePath)
        let baseName = Self.stripArchiveExtension(archiveURL.lastPathComponent)
        let parentDir = archiveURL.deletingLastPathComponent()
        let destRoot = parentDir.appendingPathComponent(baseName, isDirectory: true).standardizedFileURL
        guard destRoot.path.hasPrefix(rootURL.path + "/") else {
            throw NSError(domain: "AntigravityWorkspace", code: 403, userInfo: [NSLocalizedDescriptionKey: "Invalid extraction path"])
        }
        try fm.createDirectory(at: destRoot, withIntermediateDirectories: true)

        let reader = try LinuxArchiveReader(contentsOf: archiveURL)
        while let entry = try reader.next() {
            let cleaned = entry.name
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !cleaned.isEmpty, cleaned != "." else { continue }
            let components = cleaned.split(separator: "/").map(String.init)
            guard !components.contains("..") else { continue }

            let outURL = destRoot.appendingPathComponent(components.joined(separator: "/")).standardizedFileURL
            guard outURL.path == destRoot.path || outURL.path.hasPrefix(destRoot.path + "/") else { continue }

            if entry.name.hasSuffix("/") {
                try fm.createDirectory(at: outURL, withIntermediateDirectories: true)
            } else {
                try fm.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data = try reader.readToEnd()
                try data.write(to: outURL, options: .atomic)
            }
        }
        refresh()
        return destRoot.path.replacingOccurrences(of: rootURL.path + "/", with: "")
    }

    private static func stripArchiveExtension(_ name: String) -> String {
        let lower = name.lowercased()
        for ext in [".tar.gz", ".tar.xz", ".tar.bz2", ".tar.zst", ".tgz", ".txz", ".tbz2", ".zip", ".tar"] {
            if lower.hasSuffix(ext) {
                let end = name.index(name.endIndex, offsetBy: -ext.count)
                let stem = String(name[..<end])
                return stem.isEmpty ? "extracted" : stem
            }
        }
        return name + "_extracted"
    }

    func searchFiles(query: String) -> [String] {
        guard !query.isEmpty,
              let enumerator = fm.enumerator(
                  at: rootURL,
                  includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                  options: [.skipsHiddenFiles]
              ) else {
            return []
        }
        let maxSearchFileBytes = 1_048_576
        var matches: [String] = []
        for case let fileURL as URL in enumerator {
            let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard vals?.isRegularFile == true,
                  (vals?.fileSize ?? 0) <= maxSearchFileBytes,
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
