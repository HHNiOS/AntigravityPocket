import Combine
import Foundation
import SwiftUI
import SwiptermKit
import UIKit

private enum IDEL10n {
    static var isVietnamese: Bool {
        Locale.preferredLanguages.first?.lowercased().hasPrefix("vi") == true
    }

    static func t(_ en: String, _ vi: String) -> String {
        isVietnamese ? vi : en
    }
}

enum IDEWorkspaceSource: String, CaseIterable {
    case ubuntu = "Ubuntu"
    case workspace = "Workspace"
}

struct IDEOpenTab: Identifiable, Equatable {
    let id: String
    let name: String
    let path: String
    let source: IDEWorkspaceSource
    var content: String
    var savedContent: String

    var isDirty: Bool { content != savedContent }
}

struct IDEEntry: Identifiable, Hashable {
    let id: String
    let name: String
    let path: String
    let isDirectory: Bool
    let size: Int64
}

struct AntigravityIDEView: View {
    @ObservedObject var agent: AntigravityAgentEngine
    @ObservedObject var workspace: AntigravityWorkspace
    let system: LinuxSystem
    @Binding var pendingIDEFile: (path: String, source: IDEWorkspaceSource)?
    let onSendToAgent: (String, String) -> Void

    @State private var source: IDEWorkspaceSource = .ubuntu
    @State private var currentFolder: String = ""
    @State private var entries: [IDEEntry] = []
    @State private var isLoadingTree = false

    @State private var openTabs: [IDEOpenTab] = []
    @State private var activeTabID: String?

    @State private var showExplorerSheet = false
    @State private var showConsole = false
    @State private var consoleOutput = ""
    @State private var isRunningCommand = false
    @State private var customRunCommand = ""
    @State private var showRunSheet = false

    @State private var showNewFileAlert = false
    @State private var newFileName = ""
    @State private var statusBanner: String?

    private var activeTabIndex: Int? {
        guard let activeTabID else { return nil }
        return openTabs.firstIndex(where: { $0.id == activeTabID })
    }

    private var activeTab: IDEOpenTab? {
        guard let idx = activeTabIndex else { return nil }
        return openTabs[idx]
    }

    var body: some View {
        NavigationStackCompat {
            ZStack {
                Color(red: 0.043, green: 0.055, blue: 0.078).ignoresSafeArea()

                VStack(spacing: 0) {
                    projectHeaderBar
                    if !openTabs.isEmpty {
                        openTabsStrip
                    }
                    editorArea
                    if showConsole {
                        consoleDrawer
                    }
                }
            }
            .navigationTitle("IDE")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showExplorerSheet = true
                    } label: {
                        Image(systemName: "sidebar.left")
                            .foregroundColor(.white)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        if let tab = activeTab, tab.isDirty {
                            Button {
                                saveActiveTab()
                            } label: {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundColor(Color(red: 0.133, green: 0.773, blue: 0.369))
                            }
                        }
                        Button {
                            runActiveProject()
                        } label: {
                            Image(systemName: isRunningCommand ? "hourglass" : "play.fill")
                                .foregroundColor(Color(red: 0.133, green: 0.773, blue: 0.369))
                        }
                        .disabled(isRunningCommand)

                        Menu {
                            Button {
                                showNewFileAlert = true
                            } label: {
                                Label(IDEL10n.t("New File", "Tạo tệp mới"), systemImage: "doc.badge.plus")
                            }
                            if activeTab != nil {
                                Button {
                                    saveActiveTab()
                                } label: {
                                    Label(IDEL10n.t("Save File", "Lưu tệp"), systemImage: "square.and.arrow.down")
                                }
                                Button {
                                    if let tab = activeTab {
                                        onSendToAgent(tab.path, IDEL10n.t("Explain or improve this file.", "Giải thích hoặc cải thiện tệp này."))
                                    }
                                } label: {
                                    Label(IDEL10n.t("Ask Agent About File", "Hỏi Trợ lý về tệp này"), systemImage: "sparkles")
                                }
                            }
                            Button {
                                showRunSheet = true
                            } label: {
                                Label(IDEL10n.t("Custom Run Command...", "Lệnh chạy tuỳ chỉnh..."), systemImage: "terminal")
                            }
                            Button {
                                showConsole.toggle()
                            } label: {
                                Label(showConsole ? IDEL10n.t("Hide Console", "Ẩn Console") : IDEL10n.t("Show Console", "Hiện Console"), systemImage: "rectangle.bottomthird.inset.filled")
                            }
                            Divider()
                            Button {
                                loadFolder(currentFolder)
                            } label: {
                                Label(IDEL10n.t("Refresh Folder", "Làm mới thư mục"), systemImage: "arrow.clockwise")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .foregroundColor(.white)
                        }
                    }
                }
            }
            .task {
                if entries.isEmpty {
                    loadFolder(currentFolder)
                }
            }
            .onChangeCompat(of: pendingIDEFile?.path ?? "") { _ in
                if let req = pendingIDEFile {
                    source = req.source
                    openEntry(path: req.path, isDirectory: false)
                    pendingIDEFile = nil
                }
            }
            .sheet(isPresented: $showExplorerSheet) {
                IDEExplorerSheet(
                    source: $source,
                    currentFolder: $currentFolder,
                    entries: $entries,
                    isLoading: $isLoadingTree,
                    onSelectSource: { newSrc in
                        source = newSrc
                        currentFolder = ""
                        loadFolder("")
                    },
                    onNavigate: { path in
                        loadFolder(path)
                    },
                    onOpenFile: { entry in
                        openEntry(path: entry.path, isDirectory: false)
                        showExplorerSheet = false
                    },
                    onCreateFile: {
                        showExplorerSheet = false
                        showNewFileAlert = true
                    }
                )
            }
            .sheet(isPresented: $showRunSheet) {
                NavigationStackCompat {
                    Form {
                        Section(IDEL10n.t("Run Command in Current Folder", "Chạy lệnh trong thư mục hiện tại")) {
                            TextField("make package / python3 main.py", text: $customRunCommand)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button(IDEL10n.t("Run", "Chạy")) {
                                showRunSheet = false
                                executeInConsole(customRunCommand)
                            }
                            .disabled(customRunCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .navigationTitle(IDEL10n.t("Run Command", "Chạy lệnh"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(IDEL10n.t("Close", "Đóng")) { showRunSheet = false }
                        }
                    }
                }
            }
            .alert(IDEL10n.t("New File", "Tạo tệp mới"), isPresented: $showNewFileAlert) {
                TextField("main.py", text: $newFileName)
                    .textInputAutocapitalization(.never)
                Button(IDEL10n.t("Create", "Tạo")) {
                    createFile()
                }
                Button(IDEL10n.t("Cancel", "Huỷ"), role: .cancel) { newFileName = "" }
            }
            .alert("IDE", isPresented: Binding(
                get: { statusBanner != nil },
                set: { if !$0 { statusBanner = nil } }
            )) {
                Button("OK", role: .cancel) { statusBanner = nil }
            } message: {
                Text(statusBanner ?? "")
            }
        }
    }

    // MARK: - Subviews

    private var projectHeaderBar: some View {
        HStack(spacing: 10) {
            Button {
                showExplorerSheet = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 12))
                        .foregroundColor(Color(red: 0.22, green: 0.74, blue: 0.97))
                    Text(folderDisplayTitle)
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(Color(red: 0.08, green: 0.10, blue: 0.14))
                .cornerRadius(8)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.10), lineWidth: 1))
            }

            Text(source.rawValue)
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundColor(Color(white: 0.75))
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.06))
                .cornerRadius(6)

            Spacer()

            Button {
                showConsole.toggle()
            } label: {
                Image(systemName: "terminal")
                    .font(.system(size: 13))
                    .foregroundColor(showConsole ? Color(red: 0.133, green: 0.773, blue: 0.369) : Color(white: 0.75))
                    .frame(width: 32, height: 32)
                    .background(Color.white.opacity(0.06))
                    .cornerRadius(8)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(red: 0.055, green: 0.070, blue: 0.10))
    }

    private var folderDisplayTitle: String {
        if currentFolder.isEmpty {
            return source == .ubuntu ? "~" : "Workspace"
        }
        return (currentFolder as NSString).lastPathComponent
    }

    private var openTabsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(openTabs) { tab in
                    let isActive = tab.id == activeTabID
                    HStack(spacing: 6) {
                        Button {
                            activeTabID = tab.id
                        } label: {
                            HStack(spacing: 5) {
                                if tab.isDirty {
                                    Circle()
                                        .fill(Color.orange)
                                        .frame(width: 6, height: 6)
                                }
                                Text(tab.name)
                                    .font(.system(size: 12, weight: isActive ? .semibold : .regular, design: .monospaced))
                                    .foregroundColor(isActive ? .white : Color(white: 0.65))
                                    .lineLimit(1)
                            }
                        }
                        Button {
                            closeTab(tab.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundColor(Color(white: 0.55))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(isActive ? Color(red: 0.11, green: 0.14, blue: 0.21) : Color.white.opacity(0.04))
                    .cornerRadius(8)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(isActive ? Color(red: 0.22, green: 0.74, blue: 0.97).opacity(0.55) : Color.clear, lineWidth: 1)
                    )
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(Color(red: 0.05, green: 0.06, blue: 0.09))
    }

    @ViewBuilder
    private var editorArea: some View {
        if let idx = activeTabIndex {
            VStack(spacing: 0) {
                CodeEditor(
                    text: Binding(
                        get: { openTabs[idx].content },
                        set: { openTabs[idx].content = $0 }
                    ),
                    textStyle: .footnote
                )
                .padding(.horizontal, 8)
                .background(Color(red: 0.043, green: 0.055, blue: 0.078))

                quickSymbolBar(tabIndex: idx)
            }
        } else {
            VStack(spacing: 14) {
                Spacer()
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 34))
                    .foregroundColor(Color(red: 0.22, green: 0.74, blue: 0.97))
                Text(IDEL10n.t("AstraPocket IDE", "AstraPocket IDE"))
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(.white)
                Text(IDEL10n.t("Open a project folder or pick a file to start editing & running.", "Mở một thư mục dự án hoặc chọn tệp để bắt đầu code & chạy."))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)

                HStack(spacing: 12) {
                    Button {
                        showExplorerSheet = true
                    } label: {
                        Label(IDEL10n.t("Open Folder", "Mở thư mục"), systemImage: "folder.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(.black)
                            .padding(.horizontal, 16)
                            .frame(height: 44)
                            .background(Color.white)
                            .cornerRadius(12)
                    }

                    Button {
                        showNewFileAlert = true
                    } label: {
                        Label(IDEL10n.t("New File", "Tạo tệp"), systemImage: "doc.badge.plus")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .frame(height: 44)
                            .background(Color.white.opacity(0.08))
                            .cornerRadius(12)
                    }
                }
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func quickSymbolBar(tabIndex: Int) -> some View {
        let symbols = ["    ", "{", "}", "(", ")", "[", "]", ";", "\"", "'", "->", "//", "#"]
        return HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(symbols, id: \.self) { sym in
                        Button {
                            openTabs[tabIndex].content.append(sym)
                        } label: {
                            Text(sym == "    " ? "TAB" : sym)
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundColor(.white)
                                .padding(.horizontal, 9)
                                .frame(height: 30)
                                .background(Color.white.opacity(0.07))
                                .cornerRadius(7)
                        }
                    }
                }
            }
            Button {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            } label: {
                Image(systemName: "keyboard.chevron.compact.down")
                    .font(.system(size: 13))
                    .foregroundColor(Color(white: 0.78))
                    .frame(width: 34, height: 30)
                    .background(Color.white.opacity(0.07))
                    .cornerRadius(7)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(red: 0.06, green: 0.075, blue: 0.105))
    }

    private var consoleDrawer: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(isRunningCommand ? Color.orange : Color(red: 0.133, green: 0.773, blue: 0.369))
                        .frame(width: 7, height: 7)
                    Text(isRunningCommand ? IDEL10n.t("Running...", "Đang chạy...") : IDEL10n.t("Output", "Kết quả"))
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white)
                }
                Spacer()
                if !consoleOutput.isEmpty, let tab = activeTab {
                    Button(IDEL10n.t("Ask Agent", "Hỏi Trợ lý")) {
                        onSendToAgent(tab.path, "Fix or explain this output:\n```\n\(consoleOutput.suffix(3000))\n```")
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.cyan)
                    .padding(.trailing, 8)
                }
                Button(IDEL10n.t("Clear", "Xoá")) {
                    consoleOutput = ""
                }
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .padding(.trailing, 8)
                Button {
                    showConsole = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(red: 0.07, green: 0.09, blue: 0.13))

            ScrollView {
                Text(consoleOutput.isEmpty ? IDEL10n.t("Ready.", "Sẵn sàng.") : consoleOutput)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(Color(white: 0.88))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(height: 165)
            .background(Color(red: 0.03, green: 0.04, blue: 0.06))
        }
        .overlay(Rectangle().frame(height: 1).foregroundColor(Color.white.opacity(0.10)), alignment: .top)
    }

    // MARK: - Actions

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func loadFolder(_ targetPath: String) {
        if source == .workspace {
            let items = (try? workspace.listDir(targetPath)) ?? []
            currentFolder = targetPath
            entries = items.map {
                IDEEntry(id: $0.id, name: $0.name, path: $0.relativePath, isDirectory: $0.isDirectory, size: $0.size)
            }
            return
        }

        guard !isLoadingTree else { return }
        isLoadingTree = true
        Task {
            defer { isLoadingTree = false }
            let targetExpr = targetPath.isEmpty ? "\"$HOME\"" : shellQuote(targetPath)
            let cmd = """
            echo "__IDE_LS_BEGIN__"
            RESOLVED=$(cd \(targetExpr) 2>/dev/null && pwd)
            echo "PWD:$RESOLVED"
            if [ -n "$RESOLVED" ]; then
                find "$RESOLVED" -maxdepth 1 -mindepth 1 -printf '%y\\t%s\\t%f\\n' 2>/dev/null
            fi
            echo "__IDE_LS_END__"
            """
            let raw = await agent.runUbuntuShell(cmd, system: system, timeoutSeconds: 20)
            var block = raw.replacingOccurrences(of: "\r", with: "")
            if let b = block.range(of: "__IDE_LS_BEGIN__") {
                block = String(block[b.upperBound...])
            }
            if let e = block.range(of: "__IDE_LS_END__") {
                block = String(block[..<e.lowerBound])
            }
            var resolvedDir = targetPath
            var parsed: [IDEEntry] = []
            for line in block.components(separatedBy: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("PWD:") {
                    let dir = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !dir.isEmpty { resolvedDir = dir }
                    continue
                }
                let cols = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
                guard cols.count == 3 else { continue }
                let kind = cols[0].trimmingCharacters(in: .whitespaces)
                let size = Int64(cols[1].trimmingCharacters(in: .whitespaces)) ?? 0
                let name = cols[2].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                let fullPath = resolvedDir == "/" ? "/\(name)" : "\(resolvedDir)/\(name)"
                parsed.append(IDEEntry(id: fullPath, name: name, path: fullPath, isDirectory: kind == "d", size: size))
            }
            currentFolder = resolvedDir
            entries = parsed.sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }
    }

    private func openEntry(path: String, isDirectory: Bool) {
        if isDirectory {
            loadFolder(path)
            return
        }
        let tabID = "\(source.rawValue):\(path)"
        if openTabs.contains(where: { $0.id == tabID }) {
            activeTabID = tabID
            return
        }
        if source == .workspace {
            if let text = try? workspace.readFile(path) {
                let tab = IDEOpenTab(
                    id: tabID,
                    name: (path as NSString).lastPathComponent,
                    path: path,
                    source: .workspace,
                    content: text,
                    savedContent: text
                )
                openTabs.append(tab)
                activeTabID = tab.id
                let parent = (path as NSString).deletingLastPathComponent
                loadFolder(parent)
            } else {
                statusBanner = IDEL10n.t("Binary file cannot be opened in IDE.", "Tệp nhị phân không thể mở trong trình sửa code.")
            }
            return
        }

        Task {
            guard let fs = system.guestFileSystem else {
                statusBanner = IDEL10n.t("Ubuntu VM is not ready.", "Ubuntu chưa khởi động xong.")
                return
            }
            do {
                let data = try await fs.contents(of: path)
                guard let text = String(data: data, encoding: .utf8) else {
                    statusBanner = IDEL10n.t("Binary file cannot be opened in IDE.", "Tệp nhị phân không thể mở trong trình sửa code.")
                    return
                }
                let tab = IDEOpenTab(
                    id: tabID,
                    name: (path as NSString).lastPathComponent,
                    path: path,
                    source: .ubuntu,
                    content: text,
                    savedContent: text
                )
                openTabs.append(tab)
                activeTabID = tab.id
                let parent = (path as NSString).deletingLastPathComponent
                loadFolder(parent.isEmpty ? "/" : parent)
            } catch {
                statusBanner = error.localizedDescription
            }
        }
    }

    private func saveActiveTab() {
        guard let idx = activeTabIndex else { return }
        let tab = openTabs[idx]
        if tab.source == .workspace {
            do {
                try workspace.writeFile(tab.path, content: tab.content)
                openTabs[idx].savedContent = tab.content
            } catch {
                statusBanner = error.localizedDescription
            }
            return
        }
        Task {
            do {
                try await system.guestFileSystem?.writeFile(tab.path, contents: Data(tab.content.utf8), permissions: 0o644)
                openTabs[idx].savedContent = tab.content
            } catch {
                statusBanner = error.localizedDescription
            }
        }
    }

    private func closeTab(_ id: String) {
        openTabs.removeAll { $0.id == id }
        if activeTabID == id {
            activeTabID = openTabs.last?.id
        }
    }

    private func createFile() {
        let name = newFileName.trimmingCharacters(in: .whitespacesAndNewlines)
        newFileName = ""
        guard !name.isEmpty else { return }
        if source == .workspace {
            let path = currentFolder.isEmpty ? name : "\(currentFolder)/\(name)"
            try? workspace.writeFile(path, content: "")
            openEntry(path: path, isDirectory: false)
        } else {
            let base = currentFolder.isEmpty ? "/root" : currentFolder
            let path = base == "/" ? "/\(name)" : "\(base)/\(name)"
            Task {
                do {
                    try await system.guestFileSystem?.writeFile(path, contents: Data(), permissions: 0o644)
                    openEntry(path: path, isDirectory: false)
                } catch {
                    statusBanner = error.localizedDescription
                }
            }
        }
    }

    private func runActiveProject() {
        saveActiveTab()
        let cmd: String
        if let tab = activeTab {
            let lower = tab.name.lowercased()
            let folder = tab.source == .ubuntu ? (tab.path as NSString).deletingLastPathComponent : ""
            if tab.source == .workspace {
                statusBanner = IDEL10n.t("Switch to an Ubuntu folder or file to execute in Linux.", "Mở thư mục hoặc tệp trong Ubuntu để chạy lệnh Linux.")
                return
            }
            let qFile = shellQuote(tab.path)
            let qDir = shellQuote(folder.isEmpty ? "." : folder)
            if lower == "makefile" || entries.contains(where: { $0.name == "Makefile" }) {
                cmd = "cd \(qDir) && ([ -r /etc/profile.d/pocket-theos.sh ] && . /etc/profile.d/pocket-theos.sh; command -v pocket-theos >/dev/null 2>&1 && pocket-theos build \(qDir) || make -j1)"
            } else if lower.hasSuffix(".py") {
                cmd = "cd \(qDir) && python3 \(qFile)"
            } else if lower.hasSuffix(".sh") {
                cmd = "cd \(qDir) && bash \(qFile)"
            } else if lower.hasSuffix(".js") || lower.hasSuffix(".mjs") {
                cmd = "cd \(qDir) && node \(qFile)"
            } else if lower.hasSuffix(".c") {
                cmd = "cd \(qDir) && clang \(qFile) -o /var/tmp/ide_out && /var/tmp/ide_out"
            } else if lower.hasSuffix(".cpp") || lower.hasSuffix(".cc") {
                cmd = "cd \(qDir) && clang++ \(qFile) -o /var/tmp/ide_out && /var/tmp/ide_out"
            } else {
                showRunSheet = true
                return
            }
        } else if source == .ubuntu && entries.contains(where: { $0.name == "Makefile" }) {
            let qDir = shellQuote(currentFolder.isEmpty ? "." : currentFolder)
            cmd = "cd \(qDir) && ([ -r /etc/profile.d/pocket-theos.sh ] && . /etc/profile.d/pocket-theos.sh; command -v pocket-theos >/dev/null 2>&1 && pocket-theos build \(qDir) || make -j1)"
        } else {
            showRunSheet = true
            return
        }
        executeInConsole(cmd)
    }

    private func executeInConsole(_ command: String) {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isRunningCommand else { return }
        showConsole = true
        isRunningCommand = true
        consoleOutput = "$ \(trimmed)\n"
        Task {
            let out = await agent.runUbuntuShell(trimmed, system: system, timeoutSeconds: 180)
            consoleOutput += out
            isRunningCommand = false
        }
    }
}

private struct IDEExplorerSheet: View {
    @Binding var source: IDEWorkspaceSource
    @Binding var currentFolder: String
    @Binding var entries: [IDEEntry]
    @Binding var isLoading: Bool
    let onSelectSource: (IDEWorkspaceSource) -> Void
    let onNavigate: (String) -> Void
    let onOpenFile: (IDEEntry) -> Void
    let onCreateFile: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStackCompat {
            VStack(spacing: 0) {
                Picker("Source", selection: Binding(
                    get: { source },
                    set: { onSelectSource($0) }
                )) {
                    ForEach(IDEWorkspaceSource.allCases, id: \.self) { s in
                        Text(s.rawValue).tag(s)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)

                List {
                    if !currentFolder.isEmpty && currentFolder != "/" {
                        Button(".. (\(currentFolder))") {
                            let parent = (currentFolder as NSString).deletingLastPathComponent
                            onNavigate(source == .ubuntu && parent.isEmpty ? "/" : parent)
                        }
                        .font(.system(size: 13.5, design: .monospaced))
                    }

                    if isLoading {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(IDEL10n.t("Loading...", "Đang tải..."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    } else {
                        ForEach(entries) { entry in
                            Button {
                                if entry.isDirectory {
                                    onNavigate(entry.path)
                                } else {
                                    onOpenFile(entry)
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: entry.isDirectory ? "folder.fill" : "doc.text")
                                        .foregroundColor(entry.isDirectory ? Color(red: 0.22, green: 0.74, blue: 0.97) : .secondary)
                                    Text(entry.name)
                                        .font(.system(size: 14, design: .monospaced))
                                        .foregroundColor(.white)
                                    Spacer()
                                    if entry.isDirectory {
                                        Image(systemName: "chevron.right")
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(IDEL10n.t("Project Explorer", "Thư mục dự án"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(IDEL10n.t("Close", "Đóng")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        onCreateFile()
                    } label: {
                        Image(systemName: "doc.badge.plus")
                    }
                }
            }
        }
    }
}
