import Perception
import PhotosUI
import SwiftUI
import SwiptermKit
import UIKit
import UniformTypeIdentifiers

enum AGL10n {
    nonisolated static var isVietnamese: Bool {
        let pref = UserDefaults.standard.string(forKey: "ag_app_language") ?? "auto"
        switch pref {
        case "vi": return true
        case "en": return false
        default:
            return Locale.preferredLanguages.first?.lowercased().hasPrefix("vi") == true
        }
    }

    nonisolated static func t(_ en: String, _ vi: String) -> String {
        isVietnamese ? vi : en
    }
}

private enum AGAppearance {
    static func accentColor(for key: String) -> Color {
        switch key {
        case "green": return Color(red: 0.133, green: 0.773, blue: 0.369)
        case "purple": return Color(red: 0.68, green: 0.48, blue: 1.0)
        case "orange": return Color(red: 0.98, green: 0.58, blue: 0.22)
        case "white": return .white
        default: return Color(red: 0.22, green: 0.74, blue: 0.97)
        }
    }
}

struct AntigravityRootView: View {
    let services: AppServices
    let sessionManager: TerminalSessionManager
    @Binding var showSettings: Bool

    @StateObject private var workspace = AntigravityWorkspace()
    @StateObject private var agent = AntigravityAgentEngine()
    @State private var selectedTab = 0
    @State private var pendingAttachments: [String] = []
    @State private var pendingPromptText: String = ""
    @State private var pendingIDEFile: (path: String, source: IDEWorkspaceSource)?
    @AppStorage("ag_accent_color") private var accentKey = "cyan"

    var body: some View {
        TabView(selection: $selectedTab) {
            AGAgentView(
                agent: agent,
                workspace: workspace,
                system: services.system,
                sessionManager: sessionManager,
                selectedTab: $selectedTab,
                showSettings: $showSettings,
                pendingAttachments: $pendingAttachments,
                pendingPromptText: $pendingPromptText
            )
            .tabItem {
                Label(AGL10n.t("Agent", "Trợ lý"), systemImage: "sparkles")
            }
            .tag(0)

            AGFilesView(
                workspace: workspace,
                system: services.system,
                agent: agent,
                onAttachToAgent: { relPath in
                    if !pendingAttachments.contains(relPath) {
                        pendingAttachments.append(relPath)
                    }
                    selectedTab = 0
                },
                onOpenInIDE: { path, source in
                    pendingIDEFile = (path, source)
                    selectedTab = 2
                }
            )
            .tabItem {
                Label(AGL10n.t("Files", "Tệp"), systemImage: "folder")
            }
            .tag(1)

            AntigravityIDEView(
                agent: agent,
                workspace: workspace,
                system: services.system,
                pendingIDEFile: $pendingIDEFile,
                onSendToAgent: { path, note in
                    if !pendingAttachments.contains(path) {
                        pendingAttachments.append(path)
                    }
                    pendingPromptText = note
                    selectedTab = 0
                },
                onOpenInTerminal: { directory, command in
                    let dirExpr = (directory.isEmpty || directory == "~")
                        ? "\"$HOME\""
                        : "'" + directory.replacingOccurrences(of: "'", with: "'\\''") + "'"
                    let folderName = (directory.isEmpty || directory == "~") ? "~" : (directory as NSString).lastPathComponent
                    let envPrefix = "[ -r /etc/profile.d/pocket-theos.sh ] && . /etc/profile.d/pocket-theos.sh; cd \(dirExpr) 2>/dev/null"
                    let shellCmd: String
                    let title: String
                    if let command, !command.isEmpty {
                        shellCmd = "\(envPrefix); \(command); exec \"${SHELL:-/bin/bash}\" -l"
                        title = "Run: \(folderName)"
                    } else {
                        shellCmd = "\(envPrefix); pwd; exec \"${SHELL:-/bin/bash}\" -l"
                        title = "IDE: \(folderName)"
                    }
                    let shortcut = TerminalShortcut(name: title, command: shellCmd)
                    sessionManager.addSession(shortcut: shortcut)
                    selectedTab = 3
                }
            )
            .tabItem {
                Label("IDE", systemImage: "chevron.left.forwardslash.chevron.right")
            }
            .tag(2)

            TerminalContainerView(sessionManager: sessionManager, showSettings: $showSettings)
                .tabItem {
                    Label("Terminal", systemImage: "terminal")
                }
                .tag(3)
        }
        .tint(AGAppearance.accentColor(for: accentKey))
        .preferredColorScheme(.dark)
        .onChangeCompat(of: selectedTab) { _ in
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }
}

// MARK: - Agent Chat View

private struct AGAgentView: View {
    @ObservedObject var agent: AntigravityAgentEngine
    @ObservedObject var workspace: AntigravityWorkspace
    let system: LinuxSystem
    let sessionManager: TerminalSessionManager
    @Binding var selectedTab: Int
    @Binding var showSettings: Bool
    @Binding var pendingAttachments: [String]
    @Binding var pendingPromptText: String

    @State private var promptText = ""
    @State private var showKeySheet = false
    @State private var showModelPickerSheet = false
    @State private var keyDraft = ""
    @State private var showSessionsSheet = false
    @State private var showWorkspacePicker = false
    @State private var showPhotoPicker = false
    @State private var showTheosSheet = false
    @State private var showGitSheet = false
    @State private var pendingImages: [Data] = []
    @State private var showSkillBrowser = false
    @State private var didInitialSync = false
    @FocusState private var isPromptFocused: Bool

    private var activeSlashQuery: String? {
        guard !promptText.hasSuffix(" "), !promptText.hasSuffix("\n") else { return nil }
        let parts = promptText.split(whereSeparator: { $0.isWhitespace })
        guard let last = parts.last, last.hasPrefix("/") else { return nil }
        return String(last.dropFirst())
    }

    private var matchingSkills: [AGSkill] {
        if showSkillBrowser {
            return workspace.skills
        }
        guard let q = activeSlashQuery else { return [] }
        if q.isEmpty { return workspace.skills }
        return workspace.skills.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.description.localizedCaseInsensitiveContains(q)
        }
    }

    private var matchingSlashCommands: [AGSlashCommand] {
        if showSkillBrowser {
            return AGSlashCommand.defaults
        }
        guard let q = activeSlashQuery else { return [] }
        if q.isEmpty { return AGSlashCommand.defaults }
        return AGSlashCommand.defaults.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.description.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        NavigationStackCompat {
            ZStack {
                Color(red: 0.03, green: 0.03, blue: 0.04).ignoresSafeArea()

                VStack(spacing: 0) {
                    if agent.messages.isEmpty {
                        emptyStateView
                    } else {
                        messageListView
                    }

                    if let err = agent.errorMessage {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .padding(.top, 2)
                            Text(err)
                                .font(.caption)
                                .lineLimit(6)
                                .textSelection(.enabled)
                            Spacer()
                            Button {
                                agent.errorMessage = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2)
                            }
                        }
                        .foregroundColor(.red)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.red.opacity(0.12))
                    }

                    if !matchingSkills.isEmpty || !matchingSlashCommands.isEmpty {
                        skillSuggestionPanel
                    }

                    composerBar
                }

                if showModelPickerSheet {
                    Color.black.opacity(0.32)
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(.easeOut(duration: 0.14)) {
                                showModelPickerSheet = false
                            }
                        }

                    VStack {
                        Spacer()
                        AGModelPopoverCard(
                            agent: agent,
                            system: system,
                            isPresented: $showModelPickerSheet
                        )
                        .padding(.horizontal, 12)
                        .padding(.bottom, 58)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottomLeading)))
                }
            }
            .navigationTitle(agent.currentSessionTitle)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                guard !didInitialSync else { return }
                didInitialSync = true
                Task {
                    await agent.fetchAvailableModels(system: system)
                    if system.state == .running {
                        await agent.refreshAgyAuthStatus(system: system)
                        await agent.refreshPocketTheosStatus(system: system)
                    }
                }
            }
            .onChangeCompat(of: system.state) { newState in
                if newState == .running {
                    Task {
                        await agent.refreshAgyAuthStatus(system: system)
                        await agent.fetchAvailableModels(system: system)
                        await agent.refreshPocketTheosStatus(system: system)
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 14) {
                        Button { showSessionsSheet = true } label: {
                            Image(systemName: "bubble.left.and.bubble.right")
                                .foregroundColor(Color(white: 0.85))
                        }
                        Button {
                            keyDraft = agent.apiKey
                            showKeySheet = true
                        } label: {
                            let configured: Bool = {
                                switch agent.selectedProvider {
                                case .antigravityCLI:
                                    return agent.isAgySignedIn || !agent.apiKey.isEmpty
                                case .opencode:
                                    return true
                                default:
                                    return !agent.apiKey.isEmpty
                                }
                            }()
                            Image(systemName: configured ? "key.fill" : "key")
                                .foregroundColor(configured ? .green : .orange)
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 14) {
                        Button {
                            isPromptFocused = false
                            agent.newChat()
                        } label: {
                            Image(systemName: "square.and.pencil")
                                .foregroundColor(Color(white: 0.85))
                        }
                        Menu {
                            Button {
                                showGitSheet = true
                            } label: {
                                Label("Git", systemImage: "arrow.triangle.branch")
                            }
                            if let currentID = agent.currentSessionID,
                               let session = agent.sessions.first(where: { $0.id == currentID }),
                               !session.messages.isEmpty {
                                Button {
                                    AGChatExportHelper.share(session: session, agent: agent)
                                } label: {
                                    Label(AGL10n.t("Export Markdown", "Xuất Markdown"), systemImage: "square.and.arrow.up")
                                }
                            }
                            Button {
                                showTheosSheet = true
                            } label: {
                                Label(
                                    "PocketTheos",
                                    systemImage: agent.isTheosInstalled ? "hammer.fill" : "hammer"
                                )
                            }
                            Button {
                                showSettings = true
                            } label: {
                                Label(AGL10n.t("Settings", "Cài đặt"), systemImage: "gearshape")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .foregroundColor(Color(white: 0.85))
                        }
                    }
                }
            }
            .sheet(isPresented: $showKeySheet) {
                AGProviderSettingsSheet(
                    agent: agent,
                    system: system,
                    isPresented: $showKeySheet,
                    onOpenAgyLogin: {
                        showKeySheet = false
                        agent.saveProviderSettings(provider: .antigravityCLI, key: "", baseURL: "", system: system)
                        let shortcut = TerminalShortcut(
                            name: "Antigravity CLI",
                            command: "export PATH=\"$HOME/.local/bin:$HOME/.antigravity/bin:/usr/local/bin:/run/host-bin:$PATH\"; command -v agy >/dev/null 2>&1 || curl -fsSL https://antigravity.google/cli/install.sh | bash; exec agy"
                        )
                        sessionManager.addSession(shortcut: shortcut)
                        selectedTab = 3
                    },
                    onOpenOAuthTerminal: {
                        showKeySheet = false
                        agent.saveProviderSettings(provider: .opencode, key: "", baseURL: AGAIProvider.opencode.defaultBaseURL, system: system)
                        let shortcut = TerminalShortcut(
                            name: "OpenCode OAuth",
                            command: "export PATH=\"$HOME/.opencode/bin:$HOME/.local/bin:$PATH\"; command -v opencode >/dev/null 2>&1 || curl -fsSL https://opencode.ai/install | bash; exec opencode auth login"
                        )
                        sessionManager.addSession(shortcut: shortcut)
                        selectedTab = 3
                    }
                )
            }
            .sheet(isPresented: $showTheosSheet) {
                AGPocketTheosSheet(
                    agent: agent,
                    system: system,
                    sessionManager: sessionManager,
                    selectedTab: $selectedTab,
                    isPresented: $showTheosSheet
                )
            }
            .sheet(isPresented: $showGitSheet) {
                AGGitSheet(
                    agent: agent,
                    system: system,
                    isPresented: $showGitSheet
                )
            }
            .sheet(isPresented: $showSessionsSheet) {
                AGSessionListSheet(agent: agent, isPresented: $showSessionsSheet)
            }
            .sheet(isPresented: $showWorkspacePicker) {
                AGWorkspacePickerSheet(
                    workspace: workspace,
                    system: system,
                    agent: agent,
                    selectedPaths: $pendingAttachments,
                    isPresented: $showWorkspacePicker
                )
            }
            .sheet(isPresented: $showPhotoPicker) {
                AGPhotoPickerSheet { pickedData in
                    pendingImages.append(contentsOf: pickedData)
                }
            }
            .onChangeCompat(of: pendingPromptText) { newText in
                let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                if promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    promptText = trimmed
                } else {
                    promptText += "\n" + trimmed
                }
                pendingPromptText = ""
            }
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "sparkles")
                .font(.system(size: 34))
                .foregroundColor(Color(white: 0.75))
            Text("Antigravity")
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(.white)
            Text("Ubuntu ARM64 • Documents/Workspace")
                .font(.caption)
                .foregroundColor(.secondary)
            if !workspace.skills.isEmpty {
                Text("\(workspace.skills.count) skills ready • Type / or tap /")
                    .font(.caption2)
                    .foregroundColor(Color(white: 0.55))
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            isPromptFocused = false
            showSkillBrowser = false
        }
    }

    private var messageListView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(agent.messages) { msg in
                        AGMessageRow(
                            message: msg,
                            isBusy: agent.isThinking,
                            canRevert: agent.checkpointIDForMessage(msg.id) != nil,
                            onDeleteAndRevert: {
                                Task {
                                    if let draft = await agent.deleteMessageAndRevert(
                                        msg.id,
                                        workspace: workspace,
                                        system: system
                                    ) {
                                        if promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                           !draft.text.isEmpty {
                                            promptText = draft.text
                                        }
                                        if pendingImages.isEmpty, !draft.images.isEmpty {
                                            pendingImages = draft.images
                                        }
                                        isPromptFocused = true
                                    }
                                }
                            },
                            onDelete: {
                                agent.deleteMessage(msg.id)
                            }
                        )
                        .equatable()
                        .id(msg.id)
                    }
                    if agent.isThinking {
                        HStack(spacing: 8) {
                            ProgressView()
                                .scaleEffect(0.8)
                                .tint(.white)
                            Text(agent.activeToolName.map { AGL10n.t("Running \($0)...", "Đang chạy \($0)...") } ?? AGL10n.t("Thinking...", "Đang suy nghĩ..."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(.horizontal, 4)
                        .id("thinking-indicator")
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("bottom-anchor")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .modifier(ScrollDismissesKeyboardCompatModifier())
            .onTapGesture {
                isPromptFocused = false
                showSkillBrowser = false
            }
            .onAppear {
                proxy.scrollTo("bottom-anchor", anchor: .bottom)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
            }
            .onChangeCompat(of: agent.currentSessionID) { _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
            }
            .onChangeCompat(of: agent.messages.count) { _ in
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
            }
            .onChangeCompat(of: agent.messages.last?.text) { _ in
                if agent.isThinking {
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
            }
            .onChangeCompat(of: agent.isThinking) { thinking in
                if thinking {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("bottom-anchor", anchor: .bottom)
                    }
                }
            }
        }
    }

    private var skillSuggestionPanel: some View {
        VStack(spacing: 0) {
            HStack {
                Text(AGL10n.t("Commands & Skills", "Lệnh nhanh & Skills"))
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.secondary)
                Spacer()
                if showSkillBrowser {
                    Button("Close") { showSkillBrowser = false }
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 4)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(matchingSkills) { skill in
                        Button {
                            insertSkill(skill)
                        } label: {
                            HStack(spacing: 8) {
                                Text("/\(skill.name)")
                                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                    .foregroundColor(.white)
                                if !skill.description.isEmpty {
                                    Text(skill.description)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                        }
                        .buttonStyle(.plain)
                        Divider().opacity(0.2)
                    }
                    ForEach(matchingSlashCommands) { cmd in
                        Button {
                            insertSlashCommand(cmd)
                        } label: {
                            HStack(spacing: 8) {
                                Text("/\(cmd.name)")
                                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                    .foregroundColor(Color(red: 0.56, green: 0.82, blue: 1.0))
                                Text(cmd.description)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                        }
                        .buttonStyle(.plain)
                        Divider().opacity(0.2)
                    }
                }
            }
            .frame(maxHeight: 210)
        }
        .background(Color(red: 0.09, green: 0.09, blue: 0.12))
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.10), lineWidth: 1))
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    private func insertSkill(_ skill: AGSkill) {
        if let idx = promptText.lastIndex(of: "/"), !showSkillBrowser {
            promptText = String(promptText[..<idx]) + "/\(skill.name) "
        } else {
            let prefix = promptText.isEmpty || promptText.hasSuffix(" ") || promptText.hasSuffix("\n") ? "" : " "
            promptText += "\(prefix)/\(skill.name) "
        }
        showSkillBrowser = false
    }

    private func insertSlashCommand(_ cmd: AGSlashCommand) {
        if let idx = promptText.lastIndex(of: "/"), !showSkillBrowser {
            promptText = String(promptText[..<idx]) + cmd.template
        } else {
            let prefix = promptText.isEmpty || promptText.hasSuffix(" ") || promptText.hasSuffix("\n") ? "" : "\n"
            promptText += prefix + cmd.template
        }
        showSkillBrowser = false
        isPromptFocused = true
    }

    private var composerBar: some View {
        let hasText = !promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let canSend = (hasText || !pendingAttachments.isEmpty || !pendingImages.isEmpty) && !agent.isThinking

        return VStack(alignment: .leading, spacing: 8) {
            if !pendingImages.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(pendingImages.enumerated()), id: \.offset) { idx, imgData in
                            if let uiImg = UIImage(data: imgData) {
                                ZStack(alignment: .topTrailing) {
                                    Image(uiImage: uiImg)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 52, height: 52)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                    Button {
                                        pendingImages.remove(at: idx)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 14))
                                            .foregroundColor(.white)
                                            .background(Color.black.opacity(0.6).clipShape(Circle()))
                                    }
                                    .offset(x: 4, y: -4)
                                }
                                .padding(.top, 4)
                            }
                        }
                    }
                }
            }

            if !pendingAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(pendingAttachments, id: \.self) { path in
                            HStack(spacing: 5) {
                                Image(systemName: "doc.text")
                                    .font(.system(size: 10))
                                    .foregroundColor(Color(white: 0.75))
                                Text((path as NSString).lastPathComponent)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Button {
                                    pendingAttachments.removeAll { $0 == path }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 12))
                                        .foregroundColor(Color(white: 0.55))
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.08))
                            .cornerRadius(8)
                        }
                    }
                }
            }

            AGPromptTextField(text: $promptText)
                .focused($isPromptFocused)

            HStack(spacing: 8) {
                Button {
                    isPromptFocused = false
                    showPhotoPicker = true
                } label: {
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Color(white: 0.82))
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.06))
                        .cornerRadius(8)
                }

                Button {
                    isPromptFocused = false
                    workspace.refresh()
                    showWorkspacePicker = true
                } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Color(white: 0.82))
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.06))
                        .cornerRadius(8)
                }

                Button {
                    workspace.refresh()
                    showSkillBrowser.toggle()
                } label: {
                    Text("/")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundColor(showSkillBrowser ? .black : Color(white: 0.82))
                        .frame(width: 28, height: 28)
                        .background(showSkillBrowser ? Color.white : Color.white.opacity(0.06))
                        .cornerRadius(8)
                }

                Button {
                    isPromptFocused = false
                    withAnimation(.easeOut(duration: 0.16)) {
                        showModelPickerSheet.toggle()
                    }
                } label: {
                    let parts = AGModelGroup.pillParts(for: agent.selectedModel)
                    HStack(spacing: 4) {
                        Text(parts.name)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        if let tier = parts.tier {
                            Text(tier)
                                .font(.system(size: 11.5, weight: .regular))
                                .foregroundColor(Color(white: 0.58))
                                .lineLimit(1)
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundColor(Color(white: 0.55))
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .background(Color.white.opacity(0.06))
                    .cornerRadius(8)
                }

                if !agent.messages.isEmpty {
                    let ratio = agent.contextUsageRatio
                    let meterColor: Color = ratio > 0.85 ? .red : (ratio > 0.6 ? .orange : Color(white: 0.62))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(AntigravityAgentEngine.formattedTokenCount(agent.estimatedContextTokens))/\(AntigravityAgentEngine.formattedTokenCount(agent.contextWindowLimit))")
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundColor(meterColor)
                            .lineLimit(1)
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.10))
                                Capsule().fill(meterColor).frame(width: max(2, geo.size.width * CGFloat(ratio)))
                            }
                        }
                        .frame(width: 48, height: 2.5)
                    }
                    .padding(.horizontal, 7)
                    .frame(height: 28)
                    .background(Color.white.opacity(0.04))
                    .cornerRadius(8)
                }

                Spacer()

                if isPromptFocused {
                    Button {
                        isPromptFocused = false
                    } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                            .font(.system(size: 13))
                            .foregroundColor(Color(white: 0.7))
                            .frame(width: 28, height: 28)
                    }
                }

                if agent.isThinking {
                    Button {
                        agent.cancelCurrentRun()
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 30, height: 30)
                            .background(Color.red.opacity(0.85))
                            .clipShape(Circle())
                    }
                } else {
                    Button {
                        let txt = promptText
                        let files = pendingAttachments
                        let imgs = pendingImages
                        promptText = ""
                        pendingAttachments = []
                        pendingImages = []
                        showSkillBrowser = false
                        isPromptFocused = false
                        Task {
                            await agent.send(
                                txt,
                                attachedFiles: files,
                                attachedImages: imgs,
                                workspace: workspace,
                                system: system
                            )
                        }
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(canSend ? .black : Color(white: 0.45))
                            .frame(width: 30, height: 30)
                            .background(canSend ? Color.white : Color(white: 0.16))
                            .clipShape(Circle())
                    }
                    .disabled(!canSend)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(red: 0.08, green: 0.08, blue: 0.10))
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.10), lineWidth: 1))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

}

private struct AGProviderSettingsSheet: View {
    @ObservedObject var agent: AntigravityAgentEngine
    let system: LinuxSystem
    @Binding var isPresented: Bool
    let onOpenAgyLogin: () -> Void
    let onOpenOAuthTerminal: () -> Void

    @State private var provider: AGAIProvider = .gemini
    @State private var apiKey = ""
    @State private var baseURL = ""
    @State private var authCodeInput = ""
    @State private var cliStatus = ""
    @State private var isSettingUp = false
    @State private var lastAutoSubmittedCode = ""

    var body: some View {
        NavigationStackCompat {
            Form {
                Section(AGL10n.t("Provider", "Nhà cung cấp")) {
                    Picker(AGL10n.t("Provider", "Nhà cung cấp"), selection: $provider) {
                        ForEach(AGAIProvider.allCases) { p in
                            Text(p.displayName).tag(p)
                        }
                    }
                    .pickerStyle(.menu)
                    .onChangeCompat(of: provider) { newProvider in
                        apiKey = agent.apiKey(for: newProvider)
                        baseURL = agent.baseURL(for: newProvider)
                        cliStatus = ""
                        Task {
                            if newProvider == .antigravityCLI {
                                await agent.refreshAgyAuthStatus(system: system)
                            }
                        }
                    }
                }

                if provider == .antigravityCLI {
                    Section {
                        HStack(spacing: 10) {
                            Image(systemName: agent.isAgySignedIn ? "checkmark.seal.fill" : "exclamationmark.circle")
                                .foregroundColor(agent.isAgySignedIn ? .green : .orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(agent.isAgySignedIn ? AGL10n.t("Signed in", "Đã đăng nhập") : AGL10n.t("Not signed in", "Chưa đăng nhập"))
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(.white)
                                if !agent.agyAccountSummary.isEmpty {
                                    Text(agent.agyAccountSummary)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            Spacer()
                            Button {
                                Task { await agent.refreshAgyAuthStatus(system: system) }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                                    .font(.caption)
                            }
                        }

                        Button {
                            authCodeInput = ""
                            lastAutoSubmittedCode = ""
                            agent.startAgyInAppLogin(system: system, forceSwitchAccount: agent.isAgySignedIn)
                        } label: {
                            HStack {
                                Label(
                                    agent.isAgySignedIn ? AGL10n.t("Switch Google Account", "Đổi tài khoản Google") : AGL10n.t("Sign in with Google", "Đăng nhập Google"),
                                    systemImage: "person.badge.key.fill"
                                )
                                .foregroundColor(.white)
                                Spacer()
                                if agent.isAgyAuthRunning { ProgressView() }
                            }
                        }

                        if let authURL = agent.agyAuthURL {
                            Button {
                                UIApplication.shared.open(authURL)
                            } label: {
                                Label(AGL10n.t("Open in Safari", "Mở lại Safari"), systemImage: "safari.fill")
                                    .foregroundColor(.cyan)
                            }

                            if agent.agyAuthNeedsManualCode {
                                HStack(spacing: 8) {
                                    TextField("Code (4/...)", text: $authCodeInput)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                    Button(AGL10n.t("Verify", "Xác nhận")) {
                                        if let clip = UIPasteboard.general.string,
                                           !clip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                            authCodeInput = AntigravityAgentEngine.extractOAuthCode(from: clip)
                                        }
                                        agent.submitAgyAuthCode(authCodeInput)
                                    }
                                    .buttonStyle(.borderedProminent)
                                }
                            } else {
                                Text(AGL10n.t("Auto-callback enabled.", "Tự động nhận callback."))
                                    .font(.caption)
                                    .foregroundColor(.green)
                            }
                        }

                        Menu {
                            Button {
                                guard !isSettingUp else { return }
                                isSettingUp = true
                                cliStatus = "Installing / updating agy..."
                                Task {
                                    let out = await agent.installAntigravityCLI(system: system)
                                    cliStatus = out
                                    isSettingUp = false
                                }
                            } label: {
                                Label(AGL10n.t("Install / Update agy", "Cài / Cập nhật agy"), systemImage: "arrow.down.circle")
                            }
                            Button {
                                onOpenAgyLogin()
                            } label: {
                                Label(AGL10n.t("Open in Terminal", "Mở Terminal"), systemImage: "terminal")
                            }
                            if agent.isAgySignedIn {
                                Button(role: .destructive) {
                                    Task { await agent.logoutAgy(system: system) }
                                } label: {
                                    Label(AGL10n.t("Sign Out", "Đăng xuất"), systemImage: "rectangle.portrait.and.arrow.right")
                                }
                            }
                        } label: {
                            HStack {
                                Label(AGL10n.t("CLI Tools", "Công cụ CLI"), systemImage: "wrench.and.screwdriver")
                                    .foregroundColor(.secondary)
                                Spacer()
                                if isSettingUp { ProgressView() }
                            }
                        }
                    } header: {
                        Text("Antigravity CLI")
                    }

                    let combinedStatus = !agent.agyAuthStatus.isEmpty ? agent.agyAuthStatus : cliStatus
                    if !combinedStatus.isEmpty {
                        Section(AGL10n.t("Status", "Trạng thái")) {
                            Text(combinedStatus)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }
                } else if provider == .opencode {
                    Section {
                        Button {
                            onOpenOAuthTerminal()
                        } label: {
                            Label(AGL10n.t("OAuth Login (Terminal)", "Đăng nhập OAuth"), systemImage: "person.badge.key.fill")
                                .foregroundColor(.white)
                        }

                        Button {
                            guard !isSettingUp else { return }
                            isSettingUp = true
                            cliStatus = "Starting OpenCode server..."
                            Task {
                                let out = await agent.setupAndStartOpenCode(system: system)
                                cliStatus = out
                                isSettingUp = false
                            }
                        } label: {
                            HStack {
                                Label(AGL10n.t("Install & Start OpenCode", "Cài & Chạy OpenCode"), systemImage: "play.circle.fill")
                                Spacer()
                                if isSettingUp { ProgressView() }
                            }
                        }
                    } header: {
                        Text("OpenCode")
                    } footer: {
                        Text(AGL10n.t("Run OpenCode in Ubuntu for subscription OAuth.", "Chạy OpenCode trong Ubuntu để dùng gói đăng ký OAuth."))
                    }

                    if !cliStatus.isEmpty {
                        Section(AGL10n.t("Status", "Trạng thái")) {
                            Text(cliStatus)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }
                } else {
                    Section("\(provider.displayName) API Key") {
                        SecureField(provider == .gemini ? "AIza..." : "sk-...", text: $apiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }

                if provider != .gemini && provider != .antigravityCLI {
                    Section("Endpoint") {
                        TextField("https://api.example.com/v1", text: $baseURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                    }
                }

            }
            .navigationTitle(AGL10n.t("API & Provider", "API & Nhà cung cấp"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AGL10n.t("Close", "Đóng")) {
                        agent.cancelAgyLogin()
                        isPresented = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(AGL10n.t("Save", "Lưu")) {
                        agent.saveProviderSettings(
                            provider: provider,
                            key: apiKey,
                            baseURL: baseURL,
                            system: system
                        )
                        isPresented = false
                    }
                    .font(.system(size: 15, weight: .semibold))
                }
            }
            .onChangeCompat(of: agent.agyAuthURLTrigger) { _ in
                if let url = agent.agyAuthURL {
                    UIApplication.shared.open(url)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                system.pendingOpenURL = nil
                if agent.isAgyAuthRunning && agent.agyAuthURL != nil {
                    tryAutoPasteOAuthCodeFromClipboard()
                }
                if provider == .antigravityCLI {
                    Task {
                        await agent.refreshAgyAuthStatus(system: system)
                    }
                }
            }
            .onAppear {
                provider = agent.selectedProvider
                apiKey = agent.apiKey(for: provider)
                baseURL = agent.baseURL(for: provider)
                Task {
                    if system.state == .running {
                        await agent.refreshAgyAuthStatus(system: system)
                    }
                }
            }
            .onDisappear {
                if !isPresented {
                    agent.cancelAgyLogin()
                }
            }
        }
    }

    private func tryAutoPasteOAuthCodeFromClipboard() {
        guard agent.isAgyAuthRunning,
              let code = AntigravityAgentEngine.looksLikeClipboardOAuthCode(UIPasteboard.general.string),
              code != lastAutoSubmittedCode else {
            return
        }
        lastAutoSubmittedCode = code
        authCodeInput = code
        agent.submitAgyAuthCode(code)
    }
}

// MARK: - Grouped Model Picker (Stable Scroll + Thinking Tiers)

private struct AGModelVariant: Identifiable, Hashable {
    let fullID: String
    let tierKey: String
    var id: String { fullID }

    var tierLabel: String {
        switch tierKey.lowercased() {
        case "minimal": "Minimal"
        case "low": "Low"
        case "medium": "Medium"
        case "high": "High"
        case "xhigh": "Extra High"
        case "max": "Max"
        case "thinking": "Thinking"
        default: tierKey.capitalized
        }
    }

    var sortOrder: Int {
        switch tierKey.lowercased() {
        case "minimal": 0
        case "low": 1
        case "medium": 2
        case "high": 3
        case "xhigh": 4
        case "max": 5
        case "thinking": 6
        default: 9
        }
    }
}

private struct AGModelGroup: Identifiable, Hashable {
    let baseID: String
    let displayName: String
    let variants: [AGModelVariant]
    var id: String { baseID }

    private static let tierSuffixes = ["minimal", "low", "medium", "high", "xhigh", "max"]

    static func split(_ fullID: String) -> (base: String, tier: String?) {
        if fullID == "agy-default" {
            return ("agy-default", nil)
        }
        let parts = fullID.split(separator: "-").map(String.init)
        if parts.count >= 2, let last = parts.last?.lowercased(), tierSuffixes.contains(last) {
            return (parts.dropLast().joined(separator: "-"), last)
        }
        return (fullID, nil)
    }

    static func displayTitle(for baseID: String) -> String {
        let lower = baseID.lowercased()
        if lower == "agy-default" {
            return "Auto"
        }
        let raw = baseID.split(separator: "/").last.map(String.init) ?? baseID
        // Collapse versions like "gemini-4-hydrogen" -> "Gemini Hydrogen" and "claude-sonnet-5-5-thinking" -> "Claude Sonnet 5.5"
        var tokens = raw.split(separator: "-").map(String.init)
        if tokens.count >= 2 && tokens[0].lowercased() == "gemini" && tokens[1] == "4" {
            tokens.remove(at: 1)
        }
        if tokens.last?.lowercased() == "thinking" && tokens.count > 1 {
            tokens.removeLast()
        }
        var merged: [String] = []
        var i = 0
        while i < tokens.count {
            let t = tokens[i]
            if i + 1 < tokens.count,
               t.allSatisfy(\.isNumber),
               tokens[i + 1].allSatisfy(\.isNumber) {
                merged.append("\(t).\(tokens[i + 1])")
                i += 2
                continue
            }
            switch t.lowercased() {
            case "gpt": merged.append("GPT")
            case "4o": merged.append("4o")
            case "api": merged.append("API")
            default: merged.append(t.prefix(1).uppercased() + t.dropFirst())
            }
            i += 1
        }
        return merged.joined(separator: " ")
    }

    static func pillParts(for fullID: String) -> (name: String, tier: String?) {
        if fullID == "agy-default" { return ("Auto", nil) }
        let (base, tier) = split(fullID)
        let name = displayTitle(for: base)
        let tierText = tier.map { AGModelVariant(fullID: fullID, tierKey: $0).tierLabel }
        return (name, tierText)
    }

    static func compactLabel(for fullID: String) -> String {
        let parts = pillParts(for: fullID)
        if let tier = parts.tier {
            return "\(parts.name) \(tier)"
        }
        return parts.name
    }

    static func group(_ models: [String]) -> [AGModelGroup] {
        var order: [String] = []
        var map: [String: [AGModelVariant]] = [:]
        var seenIDs = Set<String>()

        for raw in models {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seenIDs.insert(id).inserted else { continue }
            let (base, tier) = split(id)
            if map[base] == nil {
                order.append(base)
                map[base] = []
            }
            map[base]?.append(AGModelVariant(fullID: id, tierKey: tier ?? "default"))
        }

        return order.map { base in
            let sorted = (map[base] ?? []).sorted { $0.sortOrder < $1.sortOrder }
            return AGModelGroup(baseID: base, displayName: displayTitle(for: base), variants: sorted)
        }
    }

    func preferredVariantID(matching currentID: String) -> String {
        let (_, curTier) = Self.split(currentID)
        if let curTier, let matched = variants.first(where: { $0.tierKey.lowercased() == curTier.lowercased() }) {
            return matched.fullID
        }
        if let med = variants.first(where: { $0.tierKey.lowercased() == "medium" }) {
            return med.fullID
        }
        return variants.first?.fullID ?? baseID
    }
}

private struct AGModelPopoverCard: View {
    @ObservedObject var agent: AntigravityAgentEngine
    let system: LinuxSystem
    @Binding var isPresented: Bool

    @State private var snapshotModels: [String] = []
    @State private var expandedGroup: AGModelGroup?
    @State private var isRefreshing = false
    @State private var showCustomModelInput = false
    @State private var customModelDraft = ""

    private var groupedModels: [AGModelGroup] {
        AGModelGroup.group(snapshotModels)
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            // Left floating card: Model list
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Text("Model")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(white: 0.56))
                    Spacer()
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            showCustomModelInput.toggle()
                        }
                    } label: {
                        Image(systemName: showCustomModelInput ? "minus" : "plus")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(Color(white: 0.56))
                    }
                    Button {
                        guard !isRefreshing else { return }
                        isRefreshing = true
                        Task {
                            await agent.fetchAvailableModels(for: agent.selectedProvider, system: system)
                            snapshotModels = agent.models(for: agent.selectedProvider)
                            isRefreshing = false
                        }
                    } label: {
                        if isRefreshing {
                            ProgressView()
                                .scaleEffect(0.65)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(Color(white: 0.56))
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)

                if showCustomModelInput {
                    HStack(spacing: 6) {
                        TextField("Custom model ID", text: $customModelDraft)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(.white)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.06))
                            .cornerRadius(6)
                        Button(AGL10n.t("Use", "Dùng")) {
                            let trimmed = customModelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            agent.selectModel(trimmed, system: system)
                            snapshotModels = agent.models(for: agent.selectedProvider)
                            customModelDraft = ""
                            showCustomModelInput = false
                            withAnimation(.easeOut(duration: 0.12)) {
                                isPresented = false
                            }
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Color.white)
                        .cornerRadius(6)
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                }

                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 1)

                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(groupedModels) { group in
                            let activeVariant = group.variants.first { $0.fullID == agent.selectedModel }
                            let isGroupActive = (activeVariant != nil)
                            let isExpanded = (expandedGroup?.baseID == group.baseID)
                            let shownTier: String? = {
                                if let v = activeVariant, group.variants.count > 1 { return v.tierLabel }
                                if group.variants.count > 1 {
                                    let pref = group.preferredVariantID(matching: agent.selectedModel)
                                    return group.variants.first(where: { $0.fullID == pref })?.tierLabel
                                }
                                return nil
                            }()

                            Button {
                                if group.variants.count > 1 {
                                    withAnimation(.easeOut(duration: 0.14)) {
                                        expandedGroup = isExpanded ? nil : group
                                    }
                                } else if let only = group.variants.first {
                                    agent.selectModel(only.fullID, system: system)
                                    withAnimation(.easeOut(duration: 0.12)) {
                                        isPresented = false
                                    }
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Text(group.displayName)
                                        .font(.system(size: 13.5, weight: isGroupActive ? .semibold : .medium))
                                        .foregroundColor(.white)
                                        .lineLimit(1)
                                    if let shownTier {
                                        Text(shownTier)
                                            .font(.system(size: 12.5))
                                            .foregroundColor(Color(white: 0.55))
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    if isGroupActive {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundColor(.white)
                                    }
                                    if group.variants.count > 1 {
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundColor(isExpanded ? .white : Color(white: 0.45))
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 9)
                                .background(
                                    (isExpanded || isGroupActive)
                                        ? Color.white.opacity(isExpanded ? 0.12 : 0.06)
                                        : Color.clear
                                )
                                .cornerRadius(7)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 280)

                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 1)

                HStack(spacing: 6) {
                    Text(agent.selectedProvider.displayName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Color(white: 0.72))
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            }
            .frame(maxWidth: expandedGroup != nil ? 232 : 290)
            .fixedSize(horizontal: false, vertical: true)
            .background(Color(red: 0.085, green: 0.070, blue: 0.095))
            .cornerRadius(13)
            .overlay(
                RoundedRectangle(cornerRadius: 13)
                    .stroke(Color.white.opacity(0.11), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.55), radius: 18, x: 0, y: 8)

            // Right floating submenu: Thinking effort (matches Antigravity desktop)
            if let group = expandedGroup {
                VStack(alignment: .leading, spacing: 0) {
                    Text(AGL10n.t("Thinking effort", "Thinking effort"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(white: 0.56))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)

                    Rectangle()
                        .fill(Color.white.opacity(0.08))
                        .frame(height: 1)

                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(group.variants) { variant in
                            let isSelected = (variant.fullID == agent.selectedModel)
                            Button {
                                agent.selectModel(variant.fullID, system: system)
                                withAnimation(.easeOut(duration: 0.12)) {
                                    isPresented = false
                                }
                            } label: {
                                HStack {
                                    Text(variant.tierLabel)
                                        .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                                        .foregroundColor(.white)
                                        .lineLimit(1)
                                    Spacer(minLength: 8)
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundColor(.white)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(isSelected ? Color.white.opacity(0.10) : Color.clear)
                                .cornerRadius(7)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(6)
                }
                .frame(width: 132)
                .fixedSize(horizontal: false, vertical: true)
                .background(Color(red: 0.085, green: 0.070, blue: 0.095))
                .cornerRadius(13)
                .overlay(
                    RoundedRectangle(cornerRadius: 13)
                        .stroke(Color.white.opacity(0.11), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.55), radius: 18, x: 0, y: 8)
                .transition(.opacity.combined(with: .move(edge: .leading)))
            }

            Spacer(minLength: 0)
        }
        .onAppear {
            snapshotModels = agent.models(for: agent.selectedProvider)
        }
    }
}

// MARK: - Dedicated PocketTheos Low-RAM Environment Sheet

private struct AGPocketTheosSheet: View {
    @ObservedObject var agent: AntigravityAgentEngine
    let system: LinuxSystem
    let sessionManager: TerminalSessionManager
    @Binding var selectedTab: Int
    @Binding var isPresented: Bool

    @State private var sdkVersion = "14.5"
    @State private var projectKind = "tweak"
    @State private var projectScheme = "rootless"
    @State private var projectName = "MyPocketTweak"
    @State private var bundleFilter = "com.apple.springboard"
    @State private var isCreatingProject = false

    private let sdkChoices = ["14.5", "15.6", "16.5"]

    var body: some View {
        NavigationStackCompat {
            Form {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: agent.isTheosInstalled ? "checkmark.seal.fill" : "hammer.circle")
                            .foregroundColor(agent.isTheosInstalled ? .green : .cyan)
                            .font(.system(size: 20))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("PocketTheos for Swipterm ARM64")
                                .font(.system(size: 14.5, weight: .semibold))
                            Text(agent.theosStatusSummary)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        if agent.isInstallingTheos {
                            ProgressView()
                        }
                    }

                    Picker("iOS SDK", selection: $sdkVersion) {
                        ForEach(sdkChoices, id: \.self) { v in
                            Text("iPhoneOS \(v) SDK").tag(v)
                        }
                    }
                    .pickerStyle(.segmented)

                    Button {
                        Task { await agent.installPocketTheos(sdkVersion: sdkVersion, system: system) }
                    } label: {
                        Label(
                            agent.isTheosInstalled ? "Reinstall / Switch SDK" : "Install PocketTheos",
                            systemImage: "arrow.down.circle.fill"
                        )
                        .foregroundColor(.cyan)
                    }
                    .disabled(agent.isInstallingTheos)

                    HStack {
                        Button {
                            Task { await agent.runPocketTheosDoctor(system: system) }
                        } label: {
                            Label("Doctor Test", systemImage: "stethoscope")
                        }
                        .disabled(agent.isInstallingTheos)

                        Spacer()

                        Button {
                            system.reclaimMemory()
                            Task {
                                let out = await agent.runUbuntuShell("pocket-theos clean-ram 2>/dev/null || rm -rf /tmp/theos* /var/tmp/theos-tmp/*", system: system, timeoutSeconds: 20)
                                agent.theosInstallLog += "\n" + out + "\n"
                                system.reclaimMemory()
                            }
                        } label: {
                            Label("Free VM RAM", systemImage: "memorychip")
                                .foregroundColor(.orange)
                        }
                    }
                } header: {
                    Text("Custom Low-RAM Toolchain")
                } footer: {
                    Text("Replaces the 3.5 GB Swift tarball & /tmp RAM tmpfs with native ARM64 Clang + ld64.lld + custom Mach-O libclang_rt.ios.a + Procursus ldid + host-streamed iPhoneOS.sdk (<150 MB peak RAM).")
                }

                Section("Quick Project Generator") {
                    Picker("Template", selection: $projectKind) {
                        Text("Jailbreak Tweak").tag("tweak")
                        Text("Jailed Dylib (IPA)").tag("jailed")
                        Text("ARM64 CLI Tool").tag("tool")
                    }

                    if projectKind == "tweak" {
                        Picker("Package Scheme", selection: $projectScheme) {
                            Text("Rootless (/var/jb)").tag("rootless")
                            Text("Rootful (/Library)").tag("rootful")
                        }
                        .pickerStyle(.segmented)
                    }

                    TextField("Project Name (e.g. SmokedMenu)", text: $projectName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    if projectKind != "tool" {
                        TextField("Target Bundle ID", text: $bundleFilter)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    Button {
                        createAndBuildSampleProject(buildImmediately: true)
                    } label: {
                        HStack {
                            Label("Create & Build", systemImage: "hammer.fill")
                            Spacer()
                            if isCreatingProject { ProgressView() }
                        }
                    }
                    .disabled(!agent.isTheosInstalled || agent.isInstallingTheos || isCreatingProject)

                    Button {
                        isPresented = false
                        let shortcut = TerminalShortcut(
                            name: "PocketTheos Shell",
                            command: "[ -r /etc/profile.d/pocket-theos.sh ] && . /etc/profile.d/pocket-theos.sh; mkdir -p \"$HOME/projects\" && cd \"$HOME/projects\"; pocket-theos help; exec \"${SHELL:-/bin/bash}\" -l"
                        )
                        sessionManager.addSession(shortcut: shortcut)
                        selectedTab = 3
                    } label: {
                        Label("Open in Terminal", systemImage: "terminal")
                            .foregroundColor(.secondary)
                    }
                }

                if !agent.theosInstallLog.isEmpty {
                    Section("Console Output") {
                        ScrollView {
                            Text(agent.theosInstallLog)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(Color(white: 0.88))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(minHeight: 160, maxHeight: 260)
                    }
                }
            }
            .navigationTitle("PocketTheos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { isPresented = false }
                }
            }
            .task {
                if system.state == .running {
                    await agent.refreshPocketTheosStatus(system: system)
                }
            }
        }
    }

    private func sanitizeIdentifier(_ raw: String, fallback: String) -> String {
        let filtered = raw.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "." }
        return filtered.isEmpty ? fallback : filtered
    }

    private func createAndBuildSampleProject(buildImmediately: Bool) {
        guard !isCreatingProject else { return }
        isCreatingProject = true
        let cleanName = sanitizeIdentifier(projectName, fallback: "MyPocketTweak").replacingOccurrences(of: ".", with: "_")
        let cleanBundle = sanitizeIdentifier(bundleFilter, fallback: "com.apple.springboard")
        let kind = projectKind
        let scheme = projectScheme
        agent.theosInstallLog = "[PocketTheos] Scaffolding \(cleanName) (\(kind), \(scheme))...\n"

        Task {
            let buildStep = buildImmediately ? " && pocket-theos build \"$HOME/projects/\(cleanName)\"" : ""
            let cmd = """
            [ -r /etc/profile.d/pocket-theos.sh ] && . /etc/profile.d/pocket-theos.sh
            mkdir -p "$HOME/projects" && cd "$HOME/projects"
            rm -rf "\(cleanName)"
            pocket-theos new '\(kind)' '\(cleanName)' '\(cleanBundle)' '\(scheme)'\(buildStep)
            """
            let out = await agent.runUbuntuShell(cmd, system: system, timeoutSeconds: 240)
            agent.theosInstallLog += out + "\n"
            system.reclaimMemory()
            isCreatingProject = false
        }
    }
}

// MARK: - Message Row & Markdown Renderer

private struct AGMessageRow: View, Equatable {
    let message: AGChatMessage
    let isBusy: Bool
    let canRevert: Bool
    let onDeleteAndRevert: () -> Void
    let onDelete: () -> Void

    static func == (lhs: AGMessageRow, rhs: AGMessageRow) -> Bool {
        lhs.message == rhs.message && lhs.isBusy == rhs.isBusy && lhs.canRevert == rhs.canRevert
    }

    var body: some View {
        if message.role == "user" {
            HStack {
                Spacer(minLength: 44)
                VStack(alignment: .trailing, spacing: 6) {
                    if let imgs = message.attachedImages, !imgs.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(Array(imgs.prefix(4).enumerated()), id: \.offset) { _, imgData in
                                let side: CGFloat = imgs.count == 1 ? 168 : 76
                                AGAttachedImageThumbnail(data: imgData, side: side)
                            }
                        }
                    }
                    if !message.attachedFiles.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(message.attachedFiles, id: \.self) { path in
                                Label((path as NSString).lastPathComponent, systemImage: "doc.text")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(Color(white: 0.8))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.white.opacity(0.08))
                                    .cornerRadius(6)
                            }
                        }
                    }
                    Text(message.text)
                        .font(.system(size: 14.5))
                        .foregroundColor(Color(white: 0.96))
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color(red: 0.13, green: 0.13, blue: 0.16))
                        .cornerRadius(14)
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.08), lineWidth: 1))
                        .contextMenu {
                            Button {
                                UIPasteboard.general.string = message.text
                            } label: {
                                Label(AGL10n.t("Copy", "Sao chép"), systemImage: "doc.on.doc")
                            }
                            if canRevert {
                                Button(role: .destructive) {
                                    onDeleteAndRevert()
                                } label: {
                                    Label(AGL10n.t("Delete & Revert", "Xoá & Hoàn tác"), systemImage: "arrow.uturn.backward.circle")
                                }
                                .disabled(isBusy)
                                Button(role: .destructive) {
                                    onDelete()
                                } label: {
                                    Label(AGL10n.t("Delete Only", "Chỉ xoá"), systemImage: "trash")
                                }
                                .disabled(isBusy)
                            } else {
                                Button(role: .destructive) {
                                    onDelete()
                                } label: {
                                    Label(AGL10n.t("Delete", "Xoá"), systemImage: "trash")
                                }
                                .disabled(isBusy)
                            }
                        }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if !message.tools.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(Set(message.tools)).sorted(), id: \.self) { t in
                                HStack(spacing: 4) {
                                    Image(systemName: "wrench.and.screwdriver")
                                        .font(.system(size: 9))
                                    Text(t)
                                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                                }
                                .foregroundColor(Color(white: 0.72))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.white.opacity(0.06))
                                .cornerRadius(6)
                            }
                        }
                    }
                }
                if let diffs = message.diffs, !diffs.isEmpty {
                    AGDiffCardsView(diffs: diffs)
                }
                AGMarkdownView(markdown: message.text)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .contextMenu {
                Button {
                    UIPasteboard.general.string = message.text
                } label: {
                    Label(AGL10n.t("Copy", "Sao chép"), systemImage: "doc.on.doc")
                }
                if canRevert {
                    Button(role: .destructive) {
                        onDeleteAndRevert()
                    } label: {
                        Label(AGL10n.t("Delete & Revert", "Xoá & Hoàn tác"), systemImage: "arrow.uturn.backward.circle")
                    }
                    .disabled(isBusy)
                    Button(role: .destructive) {
                        onDelete()
                    } label: {
                        Label(AGL10n.t("Delete Only", "Chỉ xoá"), systemImage: "trash")
                    }
                    .disabled(isBusy)
                } else {
                    Button(role: .destructive) {
                        onDelete()
                    } label: {
                        Label(AGL10n.t("Delete", "Xoá"), systemImage: "trash")
                    }
                    .disabled(isBusy)
                }
            }
        }
    }
}

private enum AGMarkdownBlock: Identifiable {
    case text(id: Int, content: String)
    case code(id: Int, language: String, code: String)
    case table(id: Int, headers: [String], alignments: [HorizontalAlignment], rows: [[String]])

    var id: Int {
        switch self {
        case let .text(id, _): return id
        case let .code(id, _, _): return id
        case let .table(id, _, _, _): return id
        }
    }
}

private func agInlineMarkdownText(_ input: String) -> Text {
    let options = AttributedString.MarkdownParsingOptions(
        interpretedSyntax: .inlineOnlyPreservingWhitespace
    )
    if let attr = try? AttributedString(markdown: input, options: options) {
        return Text(attr)
    }
    return Text(input)
}

private struct AGMarkdownView: View {
    let markdown: String

    private var blocks: [AGMarkdownBlock] {
        var result: [AGMarkdownBlock] = []
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var textLines: [String] = []
        var codeLines: [String] = []
        var inCode = false
        var codeLang = ""
        var nextID = 0

        func flushPlainText(_ linesToFlush: inout [String]) {
            let joined = linesToFlush.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                result.append(.text(id: nextID, content: joined))
                nextID += 1
            }
            linesToFlush.removeAll()
        }

        func flushText() {
            guard !textLines.isEmpty else { return }
            var plainBuffer: [String] = []
            var i = 0
            while i < textLines.count {
                if i + 1 < textLines.count,
                   let (headers, alignments) = Self.parseTableHeader(textLines[i], separator: textLines[i + 1]) {
                    flushPlainText(&plainBuffer)
                    var rows: [[String]] = []
                    var j = i + 2
                    while j < textLines.count {
                        let rowLine = textLines[j]
                        let trimmedRow = rowLine.trimmingCharacters(in: .whitespaces)
                        if trimmedRow.isEmpty || !Self.hasUnescapedPipe(rowLine) {
                            break
                        }
                        if !trimmedRow.hasPrefix("|") && (
                            trimmedRow.hasPrefix("#") ||
                            trimmedRow.hasPrefix("> ") ||
                            trimmedRow.hasPrefix("- ") ||
                            trimmedRow.hasPrefix("* ")
                        ) {
                            break
                        }
                        var cells = Self.splitTableRow(rowLine)
                        if cells.count < headers.count {
                            cells.append(contentsOf: repeatElement("", count: headers.count - cells.count))
                        } else if cells.count > headers.count {
                            cells = Array(cells.prefix(headers.count))
                        }
                        rows.append(cells)
                        j += 1
                    }
                    result.append(.table(id: nextID, headers: headers, alignments: alignments, rows: rows))
                    nextID += 1
                    i = j
                } else {
                    plainBuffer.append(textLines[i])
                    i += 1
                }
            }
            flushPlainText(&plainBuffer)
            textLines.removeAll()
        }

        func flushCode() {
            let joined = codeLines.joined(separator: "\n")
            result.append(.code(id: nextID, language: codeLang, code: joined))
            nextID += 1
            codeLines.removeAll()
            codeLang = ""
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode {
                    flushCode()
                    inCode = false
                } else {
                    flushText()
                    inCode = true
                    codeLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                }
            } else if inCode {
                codeLines.append(line)
            } else {
                textLines.append(line)
            }
        }
        if inCode {
            flushCode()
        } else {
            flushText()
        }
        return result
    }

    private static func hasUnescapedPipe(_ line: String) -> Bool {
        var escaped = false
        for ch in line {
            if escaped {
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "|" {
                return true
            }
        }
        return false
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") {
            s.removeFirst()
        }
        if s.hasSuffix("|") && !s.hasSuffix("\\|") {
            s.removeLast()
        }
        var cells: [String] = []
        var current = ""
        var escaped = false
        for ch in s {
            if escaped {
                if ch == "|" {
                    current.append("|")
                } else {
                    current.append("\\")
                    current.append(ch)
                }
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "|" {
                cells.append(normalizeCellBreaks(current.trimmingCharacters(in: .whitespaces)))
                current = ""
            } else {
                current.append(ch)
            }
        }
        if escaped {
            current.append("\\")
        }
        cells.append(normalizeCellBreaks(current.trimmingCharacters(in: .whitespaces)))
        return cells
    }

    private static func normalizeCellBreaks(_ cell: String) -> String {
        cell
            .replacingOccurrences(of: "<br/>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br />", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive)
    }

    private static func parseTableHeader(_ headerLine: String, separator separatorLine: String) -> ([String], [HorizontalAlignment])? {
        guard hasUnescapedPipe(headerLine), hasUnescapedPipe(separatorLine) else {
            return nil
        }
        let headers = splitTableRow(headerLine)
        let sepCells = splitTableRow(separatorLine)
        guard !headers.isEmpty, headers.count == sepCells.count else {
            return nil
        }
        var alignments: [HorizontalAlignment] = []
        alignments.reserveCapacity(sepCells.count)
        for cell in sepCells {
            guard cell.range(of: "^:?-{1,}:?$", options: .regularExpression) != nil else {
                return nil
            }
            if cell.hasPrefix(":") && cell.hasSuffix(":") {
                alignments.append(.center)
            } else if cell.hasSuffix(":") {
                alignments.append(.trailing)
            } else {
                alignments.append(.leading)
            }
        }
        return (headers, alignments)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { block in
                switch block {
                case let .text(_, content):
                    AGRichTextBlock(text: content)
                case let .code(_, language, code):
                    AGCodeBlockView(language: language, code: code)
                case let .table(_, headers, alignments, rows):
                    AGMarkdownTableView(headers: headers, alignments: alignments, rows: rows)
                }
            }
        }
    }
}

private struct AGRichTextBlock: View {
    let text: String
    @AppStorage("ag_chat_font_size") private var chatFontSize: Double = 14.5

    private var normalizedLines: [String] {
        let raw = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var out: [String] = []
        var prevEmpty = false
        for line in raw {
            let isEmpty = line.trimmingCharacters(in: .whitespaces).isEmpty
            if isEmpty {
                if !prevEmpty && !out.isEmpty {
                    out.append("")
                }
                prevEmpty = true
            } else {
                out.append(line)
                prevEmpty = false
            }
        }
        while out.last?.isEmpty == true {
            out.removeLast()
        }
        return out
    }

    var body: some View {
        if text.count > 16_000 {
            Text(text)
                .font(.system(size: CGFloat(chatFontSize)))
                .lineSpacing(3)
                .foregroundColor(Color(white: 0.92))
                .textSelection(.enabled)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(normalizedLines.enumerated()), id: \.offset) { _, rawLine in
                    lineView(rawLine)
                }
            }
            .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func lineView(_ rawLine: String) -> some View {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            Color.clear.frame(height: 4)
        } else if trimmed.hasPrefix("### ") {
            inlineMarkdown(String(trimmed.dropFirst(4)))
                .font(.system(size: 15.5, weight: .bold))
                .foregroundColor(.white)
                .padding(.top, 4)
        } else if trimmed.hasPrefix("## ") {
            inlineMarkdown(String(trimmed.dropFirst(3)))
                .font(.system(size: 16.5, weight: .bold))
                .foregroundColor(.white)
                .padding(.top, 6)
        } else if trimmed.hasPrefix("# ") {
            inlineMarkdown(String(trimmed.dropFirst(2)))
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(.white)
                .padding(.top, 6)
        } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            HStack(alignment: .top, spacing: 6) {
                Text("•")
                    .font(.system(size: CGFloat(chatFontSize), weight: .bold))
                    .foregroundColor(Color(white: 0.65))
                inlineMarkdown(String(trimmed.dropFirst(2)))
                    .font(.system(size: CGFloat(chatFontSize)))
                    .lineSpacing(3)
                    .foregroundColor(Color(white: 0.92))
            }
        } else if trimmed.hasPrefix("> ") {
            HStack(spacing: 8) {
                Rectangle()
                    .fill(Color.white.opacity(0.28))
                    .frame(width: 3)
                inlineMarkdown(String(trimmed.dropFirst(2)))
                    .font(.system(size: CGFloat(max(12, chatFontSize - 0.5))))
                    .lineSpacing(2.5)
                    .foregroundColor(Color(white: 0.80))
            }
            .padding(.vertical, 2)
        } else {
            inlineMarkdown(rawLine)
                .font(.system(size: CGFloat(chatFontSize)))
                .lineSpacing(3)
                .foregroundColor(Color(white: 0.92))
        }
    }

    private func inlineMarkdown(_ input: String) -> Text {
        agInlineMarkdownText(input)
    }
}

private struct AGMarkdownTableView: View {
    let headers: [String]
    let alignments: [HorizontalAlignment]
    let rows: [[String]]

    @AppStorage("ag_chat_font_size") private var chatFontSize: Double = 14.5

    private var bodyFontSize: CGFloat {
        CGFloat(max(12.0, chatFontSize - 1.0))
    }

    private var columnWidths: [CGFloat] {
        let charWidth = max(7.6, bodyFontSize * 0.58)
        return (0..<headers.count).map { col in
            var maxLen = Self.visibleLineLength(headers[col])
            for row in rows where col < row.count {
                maxLen = max(maxLen, Self.visibleLineLength(row[col]))
            }
            let estimated = CGFloat(maxLen) * charWidth + 24
            return min(240, max(44, estimated))
        }
    }

    private static func visibleLineLength(_ raw: String) -> Int {
        let stripped = raw
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "~~", with: "")
            .replacingOccurrences(of: "`", with: "")
        return stripped
            .components(separatedBy: "\n")
            .map(\.count)
            .max() ?? 0
    }

    var body: some View {
        let widths = columnWidths
        ScrollView(.horizontal, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                tableRow(cells: headers, widths: widths, isHeader: true, rowIndex: -1)
                Rectangle()
                    .fill(Color.white.opacity(0.16))
                    .frame(height: 1)

                ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                    tableRow(cells: row, widths: widths, isHeader: false, rowIndex: rowIndex)
                    if rowIndex < rows.count - 1 {
                        Rectangle()
                            .fill(Color.white.opacity(0.08))
                            .frame(height: 1)
                    }
                }
            }
            .textSelection(.enabled)
        }
        .background(Color(red: 0.07, green: 0.07, blue: 0.09))
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.10), lineWidth: 1))
    }

    @ViewBuilder
    private func tableRow(cells: [String], widths: [CGFloat], isHeader: Bool, rowIndex: Int) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(0..<headers.count, id: \.self) { col in
                let cellText = col < cells.count ? cells[col] : ""
                let colAlignment = col < alignments.count ? alignments[col] : .leading
                agInlineMarkdownText(cellText)
                    .font(.system(size: bodyFontSize, weight: isHeader ? .semibold : .regular))
                    .lineSpacing(2.5)
                    .foregroundColor(isHeader ? .white : Color(white: 0.90))
                    .multilineTextAlignment(textAlignment(for: colAlignment))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(width: widths[col], alignment: frameAlignment(for: colAlignment))
                    .fixedSize(horizontal: false, vertical: true)

                if col < headers.count - 1 {
                    Rectangle()
                        .fill(Color.white.opacity(isHeader ? 0.14 : 0.08))
                        .frame(width: 1)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(
            isHeader
                ? Color.white.opacity(0.08)
                : (rowIndex % 2 == 1 ? Color.white.opacity(0.03) : Color.clear)
        )
    }

    private func textAlignment(for alignment: HorizontalAlignment) -> TextAlignment {
        switch alignment {
        case .center: return .center
        case .trailing: return .trailing
        default: return .leading
        }
    }

    private func frameAlignment(for alignment: HorizontalAlignment) -> Alignment {
        switch alignment {
        case .center: return .top
        case .trailing: return .topTrailing
        default: return .topLeading
        }
    }
}

private struct AGAttachedImageThumbnail: View {
    let data: Data
    let side: CGFloat
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.white.opacity(0.06))
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.12), lineWidth: 1))
        .task(id: data) {
            let decoded = await Task.detached(priority: .utility) {
                UIImage(data: data)
            }.value
            if !Task.isCancelled {
                image = decoded
            }
        }
    }
}

private struct AGCodeBlockView: View {
    let language: String
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(Color(white: 0.65))
                Spacer()
                Button {
                    UIPasteboard.general.string = code
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        copied = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        Text(copied ? "Copied" : "Copy")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(copied ? .green : Color(white: 0.75))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.05))

            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundColor(Color(white: 0.92))
                    .textSelection(.enabled)
                    .padding(10)
            }
        }
        .background(Color(red: 0.07, green: 0.07, blue: 0.09))
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.10), lineWidth: 1))
    }
}

// MARK: - Chat Sessions Sheet

private struct AGSessionListSheet: View {
    @ObservedObject var agent: AntigravityAgentEngine
    @Binding var isPresented: Bool
    @State private var renamingSession: AGChatSession?
    @State private var renameDraft = ""
    @State private var searchText = ""

    private var filteredSessions: [AGChatSession] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return agent.sessions }
        return agent.sessions.filter { session in
            if session.title.localizedCaseInsensitiveContains(q) { return true }
            return session.messages.contains { $0.text.localizedCaseInsensitiveContains(q) }
        }
    }

    var body: some View {
        NavigationStackCompat {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                    TextField(AGL10n.t("Search chats or messages...", "Tìm đoạn chat hoặc nội dung..."), text: $searchText)
                        .font(.system(size: 14))
                        .autocorrectionDisabled()
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(white: 0.10))
                .cornerRadius(10)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                List {
                    if filteredSessions.isEmpty {
                        Text(searchText.isEmpty
                             ? AGL10n.t("No saved conversations yet.", "Chưa có đoạn chat nào.")
                             : AGL10n.t("No matching conversations.", "Không tìm thấy đoạn chat phù hợp."))
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(filteredSessions) { session in
                            Button {
                                agent.selectSession(session.id)
                                isPresented = false
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(session.title)
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundColor(.white)
                                            .lineLimit(1)
                                        Text("\(session.messages.count) msgs • \(session.model)")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    if session.id == agent.currentSessionID {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundColor(.white)
                                    }
                                }
                            }
                            .contextMenu {
                                Button {
                                    AGChatExportHelper.share(session: session, agent: agent)
                                } label: {
                                    Label(AGL10n.t("Export Markdown", "Xuất Markdown"), systemImage: "square.and.arrow.up")
                                }
                                Button("Rename") {
                                    renameDraft = session.title
                                    renamingSession = session
                                }
                                Button("Delete", role: .destructive) {
                                    agent.deleteSession(session.id)
                                }
                            }
                        }
                        .onDelete { offsets in
                            let toDelete = offsets.map { filteredSessions[$0].id }
                            for id in toDelete {
                                agent.deleteSession(id)
                            }
                        }
                    }
                }
            }
            .navigationTitle(AGL10n.t("Chats", "Đoạn chat"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AGL10n.t("Close", "Đóng")) { isPresented = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        agent.newChat()
                        isPresented = false
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                }
            }
            .alert("Rename Chat", isPresented: Binding(
                get: { renamingSession != nil },
                set: { if !$0 { renamingSession = nil } }
            )) {
                TextField("Title", text: $renameDraft)
                Button("Save") {
                    if let session = renamingSession {
                        agent.renameSession(session.id, title: renameDraft)
                    }
                    renamingSession = nil
                }
                Button("Cancel", role: .cancel) { renamingSession = nil }
            }
        }
    }
}

// MARK: - Workspace File Picker Sheet (Prompt Attachments)

private struct AGWorkspacePickerSheet: View {
    @ObservedObject var workspace: AntigravityWorkspace
    let system: LinuxSystem
    @ObservedObject var agent: AntigravityAgentEngine
    @Binding var selectedPaths: [String]
    @Binding var isPresented: Bool

    @State private var pickerMode: AGFileMode = .ubuntu
    @State private var ubuntuPath: String = ""
    @State private var ubuntuEntries: [AGWorkspaceFile] = []
    @State private var isLoadingUbuntu = false
    @State private var query = ""
    @State private var showImporter = false
    @State private var statusMessage: String?

    private var filteredWorkspaceFiles: [AGWorkspaceFile] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return workspace.allFiles }
        return workspace.allFiles.filter { $0.relativePath.localizedCaseInsensitiveContains(q) }
    }

    private var filteredUbuntuEntries: [AGWorkspaceFile] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return ubuntuEntries }
        return ubuntuEntries.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationStackCompat {
            VStack(spacing: 0) {
                Picker("Location", selection: $pickerMode) {
                    ForEach(AGFileMode.allCases, id: \.self) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(red: 0.03, green: 0.03, blue: 0.04))

                List {
                    if let msg = statusMessage {
                        Section {
                            Text(msg)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    if pickerMode == .ubuntu {
                        Section {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach([("~", ""), ("/", "/"), ("/root", "/root"), ("/tmp", "/tmp")], id: \.0) { label, target in
                                        Button(label) {
                                            loadUbuntuDir(target)
                                        }
                                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        .foregroundColor(.cyan)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(Color.cyan.opacity(0.12))
                                        .cornerRadius(7)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }

                        Section(ubuntuPath.isEmpty ? "Ubuntu (~)" : ubuntuPath) {
                            if !ubuntuPath.isEmpty && ubuntuPath != "/" {
                                Button(".. (\(ubuntuPath))") {
                                    let parent = (ubuntuPath as NSString).deletingLastPathComponent
                                    loadUbuntuDir(parent.isEmpty ? "/" : parent)
                                }
                                .font(.system(size: 13.5, design: .monospaced))
                                .foregroundColor(Color(white: 0.78))
                            }

                            if isLoadingUbuntu {
                                HStack(spacing: 8) {
                                    ProgressView()
                                    Text(AGL10n.t("Loading Ubuntu directory...", "Đang tải thư mục Ubuntu..."))
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            } else if filteredUbuntuEntries.isEmpty {
                                Text(AGL10n.t("No matching items.", "Không có mục phù hợp."))
                                    .foregroundColor(.secondary)
                            } else {
                                ForEach(filteredUbuntuEntries) { entry in
                                    let isSelected = selectedPaths.contains(entry.relativePath)
                                    Button {
                                        if entry.isDirectory {
                                            loadUbuntuDir(entry.relativePath)
                                        } else if isSelected {
                                            selectedPaths.removeAll { $0 == entry.relativePath }
                                        } else {
                                            selectedPaths.append(entry.relativePath)
                                        }
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: entry.isDirectory ? "folder.fill" : (isSelected ? "checkmark.circle.fill" : "circle"))
                                                .foregroundColor(entry.isDirectory ? .cyan : (isSelected ? .green : .secondary))
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(entry.name)
                                                    .font(.system(size: 14, design: .monospaced))
                                                    .foregroundColor(.white)
                                                if !entry.isDirectory {
                                                    Text(entry.relativePath)
                                                        .font(.caption2)
                                                        .foregroundColor(.secondary)
                                                        .lineLimit(1)
                                                }
                                            }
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
                    } else {
                        Section {
                            Button {
                                showImporter = true
                            } label: {
                                Label(AGL10n.t("Import External File into Workspace", "Nhập tệp từ iPhone vào Workspace"), systemImage: "square.and.arrow.down")
                                    .foregroundColor(.white)
                            }
                        }

                        Section("Documents/Workspace (\(filteredWorkspaceFiles.count))") {
                            if filteredWorkspaceFiles.isEmpty {
                                Text(AGL10n.t("No matching files in Workspace.", "Không có tệp phù hợp trong Workspace."))
                                    .foregroundColor(.secondary)
                            } else {
                                ForEach(filteredWorkspaceFiles) { file in
                                    let isSelected = selectedPaths.contains(file.relativePath)
                                    Button {
                                        if isSelected {
                                            selectedPaths.removeAll { $0 == file.relativePath }
                                        } else {
                                            selectedPaths.append(file.relativePath)
                                        }
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                                .foregroundColor(isSelected ? .green : .secondary)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(file.name)
                                                    .font(.system(size: 14, design: .monospaced))
                                                    .foregroundColor(.white)
                                                Text(file.relativePath)
                                                    .font(.caption2)
                                                    .foregroundColor(.secondary)
                                            }
                                            Spacer()
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: AGL10n.t("Search files...", "Tìm tệp..."))
            .navigationTitle(AGL10n.t("Attach Files", "Đính kèm tệp"))
            .navigationBarTitleDisplayMode(.inline)
            .preferredColorScheme(.dark)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(AGL10n.t("Done", "Xong")) { isPresented = false }
                }
            }
            .onAppear {
                if pickerMode == .ubuntu && ubuntuEntries.isEmpty {
                    loadUbuntuDir(ubuntuPath)
                }
            }
            .onChangeCompat(of: pickerMode) { newMode in
                if newMode == .ubuntu && ubuntuEntries.isEmpty {
                    loadUbuntuDir(ubuntuPath)
                } else if newMode == .workspace {
                    workspace.refresh()
                }
            }
            .sheet(isPresented: $showImporter) {
                AGImportDocumentPickerSheet(
                    allowedContentTypes: [.item, .data, .archive, .zip],
                    allowsMultipleSelection: true
                ) { urls in
                    var importedCount = 0
                    for url in urls {
                        if let rel = try? workspace.importExternalURL(url, into: "") {
                            if !selectedPaths.contains(rel) {
                                selectedPaths.append(rel)
                            }
                            importedCount += 1
                        }
                    }
                    statusMessage = AGL10n.t("Imported & attached \(importedCount) file(s).", "Đã nhập và đính kèm \(importedCount) tệp.")
                }
            }
        }
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func loadUbuntuDir(_ targetPath: String) {
        guard !isLoadingUbuntu else { return }
        isLoadingUbuntu = true
        Task {
            defer { isLoadingUbuntu = false }
            let targetExpr = targetPath.isEmpty ? "\"$HOME\"" : shellQuote(targetPath)
            let cmd = """
            echo "__LS_BEGIN__"
            RESOLVED=$(cd \(targetExpr) 2>/dev/null && pwd)
            echo "PWD:$RESOLVED"
            if [ -n "$RESOLVED" ]; then
                find "$RESOLVED" -maxdepth 1 -mindepth 1 -printf '%y\\t%s\\t%f\\n' 2>/dev/null
            fi
            echo "__LS_END__"
            """
            let raw = await agent.runUbuntuShell(cmd, system: system, timeoutSeconds: 20)
            var block = raw.replacingOccurrences(of: "\r", with: "")
            if let b = block.range(of: "__LS_BEGIN__") {
                block = String(block[b.upperBound...])
            }
            if let e = block.range(of: "__LS_END__") {
                block = String(block[..<e.lowerBound])
            }
            var resolvedDir = targetPath
            var parsed: [AGWorkspaceFile] = []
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
                parsed.append(AGWorkspaceFile(id: fullPath, name: name, relativePath: fullPath, isDirectory: kind == "d", size: size))
            }
            ubuntuPath = resolvedDir
            ubuntuEntries = parsed.sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }
    }
}

// MARK: - Files Tab (Ubuntu + Workspace)

private enum AGFileMode: String, CaseIterable {
    case ubuntu = "Ubuntu"
    case workspace = "Workspace"
}

private struct AGFileClipboardItem: Equatable {
    let path: String
    let name: String
    let source: AGFileMode
    let isCut: Bool
    let isDirectory: Bool
}

private struct AGFilesView: View {
    @ObservedObject var workspace: AntigravityWorkspace
    let system: LinuxSystem
    @ObservedObject var agent: AntigravityAgentEngine
    let onAttachToAgent: (String) -> Void
    let onOpenInIDE: (String, IDEWorkspaceSource) -> Void

    @State private var mode: AGFileMode = .ubuntu
    @State private var ubuntuPath: String = ""
    @State private var ubuntuFiles: [AGWorkspaceFile] = []
    @State private var isLoadingUbuntu = false

    @State private var selectedFile: AGWorkspaceFile?
    @State private var fileContent = ""
    @State private var showNewFileAlert = false
    @State private var newFileName = ""
    @State private var showNewFolderAlert = false
    @State private var newFolderName = ""
    @State private var renamingItem: AGWorkspaceFile?
    @State private var renameDraft = ""
    @State private var clipboardItem: AGFileClipboardItem?
    @State private var showImporter = false
    @State private var alertMessage: String?

    private var displayedFiles: [AGWorkspaceFile] {
        mode == .ubuntu ? ubuntuFiles : workspace.files
    }

    var body: some View {
        NavigationStackCompat {
            VStack(spacing: 0) {
                Picker("Location", selection: $mode) {
                    ForEach(AGFileMode.allCases, id: \.self) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(red: 0.03, green: 0.03, blue: 0.04))

                if let clip = clipboardItem {
                    HStack(spacing: 10) {
                        Image(systemName: clip.isCut ? "scissors" : "doc.on.doc")
                            .font(.caption)
                            .foregroundColor(.cyan)
                        Text("\(clip.isCut ? AGL10n.t("Cut", "Cắt") : AGL10n.t("Copied", "Đã sao chép")): \(clip.name)")
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Spacer()
                        Button(AGL10n.t("Paste Here", "Dán vào đây")) {
                            pasteClipboard()
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.cyan)
                        .cornerRadius(7)
                        Button {
                            clipboardItem = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color(red: 0.08, green: 0.10, blue: 0.14))
                }

                List {
                    if mode == .ubuntu {
                        if !ubuntuPath.isEmpty && ubuntuPath != "/" {
                            Button(".. (\(ubuntuPath))") {
                                let parent = (ubuntuPath as NSString).deletingLastPathComponent
                                loadUbuntuDir(parent.isEmpty ? "/" : parent)
                            }
                            .font(.system(size: 13.5, design: .monospaced))
                            .foregroundColor(Color(white: 0.78))
                            .listRowBackground(Color(red: 0.08, green: 0.08, blue: 0.10))
                        }
                    } else if !workspace.currentRelativePath.isEmpty {
                        Button(".. (\(workspace.currentRelativePath))") {
                            workspace.currentRelativePath = (workspace.currentRelativePath as NSString).deletingLastPathComponent
                            workspace.refresh()
                        }
                        .font(.system(size: 13.5, design: .monospaced))
                        .foregroundColor(Color(white: 0.78))
                        .listRowBackground(Color(red: 0.08, green: 0.08, blue: 0.10))
                    }

                    if isLoadingUbuntu && mode == .ubuntu {
                        HStack(spacing: 8) {
                            ProgressView().tint(.white)
                            Text("Loading Ubuntu directory...")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .listRowBackground(Color(red: 0.08, green: 0.08, blue: 0.10))
                    } else if displayedFiles.isEmpty {
                        Text(mode == .ubuntu
                             ? (system.state == .running ? "Folder is empty." : "Ubuntu VM is booting... Pull or tap Refresh.")
                             : "Workspace is empty. Import files or tap + to create one.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .listRowBackground(Color(red: 0.08, green: 0.08, blue: 0.10))
                    }

                    ForEach(displayedFiles) { item in
                        Button {
                            handleTap(item)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: iconName(for: item))
                                    .foregroundColor(item.isDirectory ? Color(white: 0.85) : (item.isArchive ? .orange : .secondary))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(.system(size: 14, design: .monospaced))
                                        .foregroundColor(.white)
                                    if !item.isDirectory {
                                        Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                    }
                                }
                                Spacer()
                                if item.isArchive {
                                    Text("UNZIP")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundColor(.orange)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(Color.orange.opacity(0.15))
                                        .cornerRadius(5)
                                }
                            }
                        }
                        .listRowBackground(Color(red: 0.08, green: 0.08, blue: 0.10))
                        .contextMenu {
                            if !item.isDirectory {
                                Button {
                                    onOpenInIDE(item.relativePath, mode == .ubuntu ? .ubuntu : .workspace)
                                } label: {
                                    Label(AGL10n.t("Open in IDE", "Mở trong IDE"), systemImage: "chevron.left.forwardslash.chevron.right")
                                }
                                Button {
                                    onAttachToAgent(item.relativePath)
                                } label: {
                                    Label("Attach to Agent Prompt", systemImage: "paperclip")
                                }
                            }
                            if item.isArchive {
                                Button {
                                    extract(item)
                                } label: {
                                    Label("Extract Archive", systemImage: "archivebox")
                                }
                            }
                            Button {
                                renameDraft = item.name
                                renamingItem = item
                            } label: {
                                Label(AGL10n.t("Rename", "Đổi tên"), systemImage: "pencil")
                            }
                            Button {
                                clipboardItem = AGFileClipboardItem(
                                    path: item.relativePath,
                                    name: item.name,
                                    source: mode,
                                    isCut: false,
                                    isDirectory: item.isDirectory
                                )
                            } label: {
                                Label(AGL10n.t("Copy", "Sao chép"), systemImage: "doc.on.doc")
                            }
                            Button {
                                clipboardItem = AGFileClipboardItem(
                                    path: item.relativePath,
                                    name: item.name,
                                    source: mode,
                                    isCut: true,
                                    isDirectory: item.isDirectory
                                )
                            } label: {
                                Label(AGL10n.t("Cut", "Cắt"), systemImage: "scissors")
                            }
                            Button {
                                exportItem(item, asShare: false)
                            } label: {
                                Label(
                                    item.isDirectory
                                        ? AGL10n.t("Export Folder (.zip) to iPhone", "Xuất thư mục (.zip) ra iPhone")
                                        : AGL10n.t("Save to iPhone Files", "Lưu vào Tệp iPhone"),
                                    systemImage: "square.and.arrow.up"
                                )
                            }
                            Button {
                                exportItem(item, asShare: true)
                            } label: {
                                Label(AGL10n.t("Share...", "Chia sẻ..."), systemImage: "square.and.arrow.up.on.square")
                            }
                            Button(role: .destructive) {
                                deleteItem(item)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                deleteItem(item)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .modifier(HideScrollContentBackgroundModifier())
                .background(Color(red: 0.03, green: 0.03, blue: 0.04))
            }
            .background(Color(red: 0.03, green: 0.03, blue: 0.04))
            .navigationTitle(mode == .ubuntu ? (ubuntuPath.isEmpty ? "Ubuntu" : (ubuntuPath as NSString).lastPathComponent) : "Workspace")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                if mode == .ubuntu && ubuntuFiles.isEmpty {
                    loadUbuntuDir(ubuntuPath)
                }
            }
            .onChangeCompat(of: mode) { newMode in
                if newMode == .ubuntu && ubuntuFiles.isEmpty {
                    loadUbuntuDir(ubuntuPath)
                } else if newMode == .workspace {
                    workspace.refresh()
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 12) {
                        Button {
                            showImporter = true
                        } label: {
                            Image(systemName: "square.and.arrow.down")
                        }
                        if mode == .ubuntu {
                            Menu {
                                Button("Home (~)") { loadUbuntuDir("") }
                                Button("Root (/)") { loadUbuntuDir("/") }
                                Button("/root") { loadUbuntuDir("/root") }
                                Button("/tmp") { loadUbuntuDir("/tmp") }
                                Divider()
                                Button("Refresh") { loadUbuntuDir(ubuntuPath) }
                                if !ubuntuPath.isEmpty && ubuntuPath != "/" {
                                    Button {
                                        let name = (ubuntuPath as NSString).lastPathComponent
                                        let currentFolderItem = AGWorkspaceFile(
                                            id: ubuntuPath,
                                            name: name.isEmpty ? "ubuntu_folder" : name,
                                            relativePath: ubuntuPath,
                                            isDirectory: true,
                                            size: 0
                                        )
                                        exportItem(currentFolderItem, asShare: false)
                                    } label: {
                                        Label(AGL10n.t("Export Current Folder (.zip)", "Xuất thư mục này (.zip)"), systemImage: "square.and.arrow.up")
                                    }
                                }
                            } label: {
                                Image(systemName: "arrow.clockwise.circle")
                            }
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 14) {
                        Button { showNewFolderAlert = true } label: {
                            Image(systemName: "folder.badge.plus")
                        }
                        Button { showNewFileAlert = true } label: {
                            Image(systemName: "doc.badge.plus")
                        }
                    }
                }
            }
            .sheet(isPresented: $showImporter) {
                AGImportDocumentPickerSheet(
                    allowedContentTypes: [.item, .data, .archive, .zip],
                    allowsMultipleSelection: true
                ) { urls in
                    handleImport(.success(urls))
                }
            }
            .sheet(item: $selectedFile) { file in
                NavigationStackCompat {
                    TextEditor(text: $fileContent)
                        .font(.system(size: 13, design: .monospaced))
                        .padding(8)
                        .navigationTitle(file.name)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close") { selectedFile = nil }
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Save") {
                                    saveEditedFile(file)
                                }
                            }
                        }
                }
            }
            .alert("New File", isPresented: $showNewFileAlert) {
                TextField("main.py", text: $newFileName)
                    .textInputAutocapitalization(.never)
                Button("Create") {
                    createNewFile()
                }
                Button("Cancel", role: .cancel) { newFileName = "" }
            }
            .alert("New Folder", isPresented: $showNewFolderAlert) {
                TextField("folder_name", text: $newFolderName)
                    .textInputAutocapitalization(.never)
                Button("Create") {
                    createNewFolder()
                }
                Button("Cancel", role: .cancel) { newFolderName = "" }
            }
            .alert(AGL10n.t("Rename", "Đổi tên"), isPresented: Binding(
                get: { renamingItem != nil },
                set: { if !$0 { renamingItem = nil } }
            )) {
                TextField(AGL10n.t("New name", "Tên mới"), text: $renameDraft)
                    .textInputAutocapitalization(.never)
                Button(AGL10n.t("Save", "Lưu")) {
                    if let target = renamingItem {
                        renameItem(target, to: renameDraft)
                    }
                    renamingItem = nil
                }
                Button(AGL10n.t("Cancel", "Huỷ"), role: .cancel) { renamingItem = nil }
            }
            .alert("Files", isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("OK", role: .cancel) { alertMessage = nil }
            } message: {
                Text(alertMessage ?? "")
            }
        }
    }

    private func iconName(for item: AGWorkspaceFile) -> String {
        if item.isDirectory { return "folder.fill" }
        if item.isArchive { return "doc.zipper" }
        return "doc.text"
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func loadUbuntuDir(_ targetPath: String) {
        guard !isLoadingUbuntu else { return }
        isLoadingUbuntu = true
        Task {
            defer { isLoadingUbuntu = false }
            let targetExpr = targetPath.isEmpty ? "\"$HOME\"" : shellQuote(targetPath)
            let cmd = """
            echo "__LS_BEGIN__"
            RESOLVED=$(cd \(targetExpr) 2>/dev/null && pwd)
            echo "PWD:$RESOLVED"
            if [ -n "$RESOLVED" ]; then
                find "$RESOLVED" -maxdepth 1 -mindepth 1 -printf '%y\\t%s\\t%f\\n' 2>/dev/null
            fi
            echo "__LS_END__"
            """
            let raw = await agent.runUbuntuShell(cmd, system: system)
            var block = raw.replacingOccurrences(of: "\r", with: "")
            if let b = block.range(of: "__LS_BEGIN__") {
                block = String(block[b.upperBound...])
            }
            if let e = block.range(of: "__LS_END__") {
                block = String(block[..<e.lowerBound])
            }
            var resolvedDir = targetPath
            var parsed: [AGWorkspaceFile] = []
            for line in block.components(separatedBy: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("PWD:") {
                    let dir = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !dir.isEmpty {
                        resolvedDir = dir
                    }
                    continue
                }
                let cols = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
                guard cols.count == 3 else { continue }
                let kind = cols[0].trimmingCharacters(in: .whitespaces)
                let size = Int64(cols[1].trimmingCharacters(in: .whitespaces)) ?? 0
                let name = cols[2].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                let fullPath = resolvedDir == "/" ? "/\(name)" : "\(resolvedDir)/\(name)"
                parsed.append(AGWorkspaceFile(
                    id: fullPath,
                    name: name,
                    relativePath: fullPath,
                    isDirectory: kind == "d",
                    size: size
                ))
            }
            ubuntuPath = resolvedDir
            ubuntuFiles = parsed.sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }
    }

    private func handleTap(_ item: AGWorkspaceFile) {
        if mode == .ubuntu {
            if item.isDirectory {
                loadUbuntuDir(item.relativePath)
            } else if item.isArchive {
                extract(item)
            } else {
                Task {
                    guard let fs = system.guestFileSystem else {
                        alertMessage = "Ubuntu filesystem is not ready."
                        return
                    }
                    do {
                        let data = try await fs.contents(of: item.relativePath)
                        if let text = String(data: data, encoding: .utf8) {
                            fileContent = text
                            selectedFile = item
                        } else {
                            alertMessage = "Binary file cannot be opened in text editor. Long-press to attach to Agent."
                        }
                    } catch {
                        alertMessage = error.localizedDescription
                    }
                }
            }
        } else {
            if item.isDirectory {
                workspace.currentRelativePath = item.relativePath
                workspace.refresh()
            } else if item.isArchive {
                extract(item)
            } else if let text = try? workspace.readFile(item.relativePath) {
                fileContent = text
                selectedFile = item
            } else {
                alertMessage = "Binary file cannot be opened in text editor. Long-press to attach to Agent."
            }
        }
    }

    private func saveEditedFile(_ file: AGWorkspaceFile) {
        if mode == .ubuntu {
            Task {
                do {
                    try await system.guestFileSystem?.writeFile(file.relativePath, contents: Data(fileContent.utf8), permissions: 0o644)
                    selectedFile = nil
                    loadUbuntuDir(ubuntuPath)
                } catch {
                    alertMessage = error.localizedDescription
                }
            }
        } else {
            try? workspace.writeFile(file.relativePath, content: fileContent)
            selectedFile = nil
        }
    }

    private func createNewFile() {
        let name = newFileName.trimmingCharacters(in: .whitespacesAndNewlines)
        newFileName = ""
        guard !name.isEmpty else { return }
        if mode == .ubuntu {
            let base = ubuntuPath.isEmpty ? "/root" : ubuntuPath
            let full = base == "/" ? "/\(name)" : "\(base)/\(name)"
            Task {
                do {
                    try await system.guestFileSystem?.writeFile(full, contents: Data(), permissions: 0o644)
                    loadUbuntuDir(base)
                } catch {
                    alertMessage = error.localizedDescription
                }
            }
        } else {
            let path = workspace.currentRelativePath.isEmpty ? name : "\(workspace.currentRelativePath)/\(name)"
            try? workspace.writeFile(path, content: "")
        }
    }

    private func createNewFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        newFolderName = ""
        guard !name.isEmpty else { return }
        if mode == .ubuntu {
            let base = ubuntuPath.isEmpty ? "/root" : ubuntuPath
            let full = base == "/" ? "/\(name)" : "\(base)/\(name)"
            Task {
                do {
                    try await system.guestFileSystem?.createDirectory(full, withIntermediateDirectories: true)
                    loadUbuntuDir(base)
                } catch {
                    alertMessage = error.localizedDescription
                }
            }
        } else {
            let path = workspace.currentRelativePath.isEmpty ? name : "\(workspace.currentRelativePath)/\(name)"
            try? workspace.createDirectory(path)
        }
    }

    private func deleteItem(_ item: AGWorkspaceFile) {
        if mode == .ubuntu {
            Task {
                let qPath = shellQuote(item.relativePath)
                let cmd = "(rm -rf \(qPath) 2>&1 || sudo -n rm -rf \(qPath) 2>&1) && echo '__RM_OK__'"
                let out = await agent.runUbuntuShell(cmd, system: system)
                if !out.contains("__RM_OK__") {
                    let cleaned = out.trimmingCharacters(in: .whitespacesAndNewlines)
                    alertMessage = AGL10n.t(
                        "Delete failed: \(cleaned.isEmpty ? "Unknown error" : cleaned)",
                        "Xoá thất bại: \(cleaned.isEmpty ? "Lỗi không xác định" : cleaned)"
                    )
                }
                loadUbuntuDir(ubuntuPath)
            }
        } else {
            do {
                try workspace.deleteItem(item.relativePath)
            } catch {
                alertMessage = AGL10n.t(
                    "Delete failed: \(error.localizedDescription)",
                    "Xoá thất bại: \(error.localizedDescription)"
                )
            }
        }
    }

    private func renameItem(_ item: AGWorkspaceFile, to rawName: String) {
        let newName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, newName != item.name else { return }
        if newName.contains("/") {
            alertMessage = AGL10n.t("File name cannot contain '/'.", "Tên tệp không được chứa ký tự '/'.")
            return
        }
        if mode == .ubuntu {
            let parent = (item.relativePath as NSString).deletingLastPathComponent
            let dest = parent == "/" ? "/\(newName)" : "\(parent)/\(newName)"
            Task {
                let out = await agent.runUbuntuShell("mv \(shellQuote(item.relativePath)) \(shellQuote(dest)) 2>&1", system: system)
                let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty && !trimmed.hasPrefix("[Exited 0]") {
                    alertMessage = trimmed
                }
                loadUbuntuDir(ubuntuPath)
            }
        } else {
            let parent = (item.relativePath as NSString).deletingLastPathComponent
            let destRel = parent.isEmpty ? newName : "\(parent)/\(newName)"
            let srcURL = workspace.rootURL.appendingPathComponent(item.relativePath)
            let destURL = workspace.rootURL.appendingPathComponent(destRel)
            do {
                try FileManager.default.moveItem(at: srcURL, to: destURL)
                workspace.refresh()
            } catch {
                alertMessage = error.localizedDescription
            }
        }
    }

    private func pasteClipboard() {
        guard let clip = clipboardItem else { return }
        if clip.source == .ubuntu && mode == .ubuntu {
            let destDir = ubuntuPath.isEmpty ? "/root" : ubuntuPath
            let dest = destDir == "/" ? "/\(clip.name)" : "\(destDir)/\(clip.name)"
            if clip.isCut && clip.path == dest {
                clipboardItem = nil
                return
            }
            Task {
                let cmd = clip.isCut
                    ? "mv \(shellQuote(clip.path)) \(shellQuote(dest)) 2>&1"
                    : "cp -a \(shellQuote(clip.path)) \(shellQuote(dest)) 2>&1"
                let out = await agent.runUbuntuShell(cmd, system: system, timeoutSeconds: 120)
                let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty && !trimmed.hasPrefix("[Exited 0]") {
                    alertMessage = trimmed
                }
                if clip.isCut { clipboardItem = nil }
                loadUbuntuDir(destDir)
            }
            return
        }

        if clip.source == .workspace && mode == .workspace {
            let destRel = workspace.currentRelativePath.isEmpty ? clip.name : "\(workspace.currentRelativePath)/\(clip.name)"
            let srcURL = workspace.rootURL.appendingPathComponent(clip.path)
            let destURL = workspace.rootURL.appendingPathComponent(destRel)
            do {
                if clip.isCut {
                    try FileManager.default.moveItem(at: srcURL, to: destURL)
                    clipboardItem = nil
                } else {
                    try FileManager.default.copyItem(at: srcURL, to: destURL)
                }
                workspace.refresh()
            } catch {
                alertMessage = error.localizedDescription
            }
            return
        }

        // Cross-source copy/move between Ubuntu and Workspace (files only)
        if clip.isDirectory {
            alertMessage = AGL10n.t("Switch to the same location (Ubuntu or Workspace) to copy/move folders.", "Hãy chuyển về cùng vị trí (Ubuntu hoặc Workspace) để sao chép/cắt thư mục.")
            return
        }
        Task {
            guard let fs = system.guestFileSystem else {
                alertMessage = AGL10n.t("Ubuntu filesystem is not ready.", "Hệ thống tệp Ubuntu chưa sẵn sàng.")
                return
            }
            do {
                if clip.source == .ubuntu && mode == .workspace {
                    let data = try await fs.contents(of: clip.path)
                    let destRel = workspace.currentRelativePath.isEmpty ? clip.name : "\(workspace.currentRelativePath)/\(clip.name)"
                    let destURL = workspace.rootURL.appendingPathComponent(destRel)
                    try data.write(to: destURL, options: .atomic)
                    if clip.isCut {
                        _ = await agent.runUbuntuShell("rm -f \(shellQuote(clip.path))", system: system)
                        clipboardItem = nil
                    }
                    workspace.refresh()
                } else if clip.source == .workspace && mode == .ubuntu {
                    let srcURL = workspace.rootURL.appendingPathComponent(clip.path)
                    let data = try Data(contentsOf: srcURL, options: .mappedIfSafe)
                    let destDir = ubuntuPath.isEmpty ? "/root" : ubuntuPath
                    let dest = destDir == "/" ? "/\(clip.name)" : "\(destDir)/\(clip.name)"
                    try await fs.writeFile(dest, contents: data, permissions: 0o644)
                    if clip.isCut {
                        try? workspace.deleteItem(clip.path)
                        clipboardItem = nil
                    }
                    loadUbuntuDir(destDir)
                }
            } catch {
                alertMessage = error.localizedDescription
            }
        }
    }

    private func handleImport(_ result: Result<[URL], any Error>) {
        switch result {
        case let .success(urls):
            if mode == .ubuntu {
                let currentDir = ubuntuPath
                Task {
                    let base: String
                    if !currentDir.isEmpty {
                        base = currentDir
                    } else {
                        let home = await agent.runUbuntuShell("printf '%s' \"$HOME\"", system: system, timeoutSeconds: 10)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        base = home.hasPrefix("/") ? home : "/root"
                    }
                    var imported: [String] = []
                    guard let fs = system.guestFileSystem else {
                        alertMessage = AGL10n.t("Ubuntu filesystem is not ready.", "Hệ thống tệp Ubuntu chưa sẵn sàng.")
                        return
                    }
                    for url in urls {
                        let accessed = url.startAccessingSecurityScopedResource()
                        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                        do {
                            let data = try Data(contentsOf: url, options: .mappedIfSafe)
                            let dest = base == "/" ? "/\(url.lastPathComponent)" : "\(base)/\(url.lastPathComponent)"
                            try await fs.writeFile(dest, contents: data, permissions: 0o644)
                            imported.append(url.lastPathComponent)
                        } catch {
                            alertMessage = error.localizedDescription
                        }
                    }
                    if !imported.isEmpty {
                        alertMessage = AGL10n.t("Imported to Ubuntu: \(imported.joined(separator: ", "))", "Đã nhập vào Ubuntu: \(imported.joined(separator: ", "))")
                        loadUbuntuDir(base)
                    }
                }
            } else {
                var imported: [String] = []
                for url in urls {
                    do {
                        let rel = try workspace.importExternalURL(url, into: workspace.currentRelativePath)
                        imported.append((rel as NSString).lastPathComponent)
                    } catch {
                        alertMessage = error.localizedDescription
                    }
                }
                if !imported.isEmpty {
                    alertMessage = "Imported: \(imported.joined(separator: ", "))"
                }
            }
        case let .failure(err):
            alertMessage = err.localizedDescription
        }
    }

    private func extract(_ item: AGWorkspaceFile) {
        if mode == .ubuntu {
            Task {
                let archive = item.relativePath
                let parent = (archive as NSString).deletingLastPathComponent
                let baseName = AntigravityWorkspace.stripArchiveExtension(item.name)
                let dest = parent == "/" ? "/\(baseName)" : "\(parent)/\(baseName)"
                let qArchive = shellQuote(archive)
                let qDest = shellQuote(dest)
                let lower = item.name.lowercased()
                let cmd: String
                if lower.hasSuffix(".zip") {
                    cmd = "mkdir -p \(qDest) && (unzip -o \(qArchive) -d \(qDest) || python3 -m zipfile -e \(qArchive) \(qDest) || busybox unzip -o \(qArchive) -d \(qDest) || 7z x -y -o\(qDest) \(qArchive)) 2>&1 && echo '__EXTRACT_OK__'"
                } else {
                    cmd = "mkdir -p \(qDest) && tar -xf \(qArchive) -C \(qDest) 2>&1 && echo '__EXTRACT_OK__'"
                }
                let out = await agent.runUbuntuShell(cmd, system: system)
                if out.contains("__EXTRACT_OK__") {
                    alertMessage = "Extracted to \(dest)/"
                    loadUbuntuDir(ubuntuPath)
                    return
                }
                if let fs = system.guestFileSystem {
                    do {
                        try await extractViaGuestFileSystem(archivePath: archive, destPath: dest, fs: fs)
                        alertMessage = "Extracted to \(dest)/"
                        loadUbuntuDir(ubuntuPath)
                        return
                    } catch {
                        alertMessage = "Extract failed: \(error.localizedDescription)"
                        return
                    }
                }
                let cleaned = out.trimmingCharacters(in: .whitespacesAndNewlines)
                alertMessage = "Extract failed: \(cleaned.isEmpty ? "Unknown error" : cleaned)"
            }
        } else {
            do {
                let dest = try workspace.extractArchive(item.relativePath)
                alertMessage = "Extracted to \(dest)/"
            } catch {
                alertMessage = "Extract failed: \(error.localizedDescription)"
            }
        }
    }

    private func extractViaGuestFileSystem(archivePath: String, destPath: String, fs: LinuxFileSystem) async throws {
        let archiveData = try await fs.contents(of: archivePath)
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ag_extract_\(UUID().uuidString)_\((archivePath as NSString).lastPathComponent)")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try archiveData.write(to: tempURL, options: .atomic)

        try await fs.createDirectory(destPath, withIntermediateDirectories: true)
        let reader = try LinuxArchiveReader(contentsOf: tempURL)
        while let entry = try reader.next() {
            let cleaned = entry.name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !cleaned.isEmpty, cleaned != "." else { continue }
            let components = cleaned.split(separator: "/").map(String.init)
            guard !components.contains("..") else { continue }
            let rel = components.joined(separator: "/")
            let outPath = destPath == "/" ? "/\(rel)" : "\(destPath)/\(rel)"
            if entry.name.hasSuffix("/") {
                try await fs.createDirectory(outPath, withIntermediateDirectories: true)
            } else {
                let parentPath = (outPath as NSString).deletingLastPathComponent
                if !parentPath.isEmpty && parentPath != "/" {
                    try await fs.createDirectory(parentPath, withIntermediateDirectories: true)
                }
                let entryData = try reader.readToEnd()
                try await fs.writeFile(outPath, contents: entryData, permissions: 0o644)
            }
        }
    }

    private func exportItem(_ item: AGWorkspaceFile, asShare: Bool) {
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AGExport-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        if mode == .workspace {
            let srcURL = workspace.rootURL.appendingPathComponent(item.relativePath, isDirectory: item.isDirectory)
            let destURL = stagingDir.appendingPathComponent(item.name, isDirectory: item.isDirectory)
            Task {
                defer { try? FileManager.default.removeItem(at: stagingDir) }
                do {
                    try FileManager.default.copyItem(at: srcURL, to: destURL)
                    if asShare {
                        try await HostModalPresenter.share([.file(destURL)])
                    } else {
                        _ = try await HostModalPresenter.presentDocumentPicker(.export([destURL]))
                    }
                } catch {
                    alertMessage = AGL10n.t("Export failed: \(error.localizedDescription)", "Xuất thất bại: \(error.localizedDescription)")
                }
            }
            return
        }

        Task {
            defer { try? FileManager.default.removeItem(at: stagingDir) }
            guard let fs = system.guestFileSystem else {
                alertMessage = AGL10n.t("Ubuntu filesystem is not ready.", "Hệ thống tệp Ubuntu chưa sẵn sàng.")
                return
            }
            do {
                let exportURL: URL
                if item.isDirectory {
                    let parent = (item.relativePath as NSString).deletingLastPathComponent
                    let safeParent = parent.isEmpty ? "/" : parent
                    let baseName = item.name.isEmpty ? "folder" : item.name
                    let guestZip = "/var/tmp/ag_export_\(UUID().uuidString).zip"
                    let cmd = """
                    EXPORT_PARENT=\(shellQuote(safeParent))
                    EXPORT_NAME=\(shellQuote(baseName))
                    EXPORT_OUT=\(shellQuote(guestZip))
                    rm -f "$EXPORT_OUT"
                    cd "$EXPORT_PARENT" && (zip -rq "$EXPORT_OUT" "$EXPORT_NAME" 2>/dev/null || python3 -c "import os, zipfile; out=os.environ['EXPORT_OUT']; root=os.environ['EXPORT_NAME']; z=zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED); [z.write(os.path.join(r, f)) for r, _, fs in os.walk(root) for f in fs]; z.close()")
                    """
                    _ = await agent.runUbuntuShell(cmd, system: system, timeoutSeconds: 120)
                    let data = try await fs.contents(of: guestZip)
                    _ = await agent.runUbuntuShell("rm -f \(shellQuote(guestZip))", system: system, timeoutSeconds: 15)
                    exportURL = stagingDir.appendingPathComponent("\(baseName).zip")
                    try data.write(to: exportURL, options: .atomic)
                } else {
                    let data = try await fs.contents(of: item.relativePath)
                    exportURL = stagingDir.appendingPathComponent(item.name)
                    try data.write(to: exportURL, options: .atomic)
                }

                if asShare {
                    try await HostModalPresenter.share([.file(exportURL)])
                } else {
                    _ = try await HostModalPresenter.presentDocumentPicker(.export([exportURL]))
                }
            } catch {
                alertMessage = AGL10n.t("Export failed: \(error.localizedDescription)", "Xuất thất bại: \(error.localizedDescription)")
            }
        }
    }
}

// MARK: - Compatibility Helpers

private struct AGImportDocumentPickerSheet: UIViewControllerRepresentable {
    let allowedContentTypes: [UTType]
    let allowsMultipleSelection: Bool
    let onPick: ([URL]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: allowedContentTypes, asCopy: true)
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void

        init(onPick: @escaping ([URL]) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }
    }
}

private struct AGPromptTextField: View {
    @Binding var text: String

    private var placeholder: String {
        AGL10n.t("Ask anything, / for skills...", "Hỏi bất cứ điều gì, gõ / để chọn skill...")
    }

    var body: some View {
        if #available(iOS 16.0, *) {
            TextField(placeholder, text: $text, axis: .vertical)
                .lineLimit(1...5)
                .font(.system(size: 14.5))
                .foregroundColor(.white)
        } else {
            TextField(placeholder, text: $text)
                .font(.system(size: 14.5))
                .foregroundColor(.white)
        }
    }
}

private struct HideScrollContentBackgroundModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.scrollContentBackground(.hidden)
        } else {
            content
        }
    }
}

private struct ScrollDismissesKeyboardCompatModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.scrollDismissesKeyboard(.interactively)
        } else {
            content
        }
    }
}

private struct AGPhotoPickerSheet: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let onPick: ([Data]) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.selectionLimit = 4
        config.filter = .images
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: AGPhotoPickerSheet

        init(parent: AGPhotoPickerSheet) {
            self.parent = parent
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            let providers = results.map(\.itemProvider).filter { $0.canLoadObject(ofClass: UIImage.self) }
            guard !providers.isEmpty else {
                parent.dismiss()
                return
            }
            let parent = self.parent
            Task { @MainActor in
                var collected: [Data] = []
                for provider in providers {
                    if let data = await Self.loadCompressedJPEG(from: provider) {
                        collected.append(data)
                    }
                }
                if !collected.isEmpty {
                    parent.onPick(collected)
                }
                parent.dismiss()
            }
        }

        private nonisolated static func loadCompressedJPEG(from provider: NSItemProvider) async -> Data? {
            await withCheckedContinuation { continuation in
                provider.loadObject(ofClass: UIImage.self) { object, _ in
                    guard let image = object as? UIImage,
                          let jpeg = compressedJPEG(from: image) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: jpeg)
                }
            }
        }

        private nonisolated static func compressedJPEG(from image: UIImage) -> Data? {
            let maxDim: CGFloat = 1600
            let size = image.size
            let scale = min(1.0, maxDim / max(size.width, size.height))
            let targetSize = CGSize(width: size.width * scale, height: size.height * scale)
            let renderer = UIGraphicsImageRenderer(size: targetSize)
            let resized = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: targetSize))
            }
            return resized.jpegData(compressionQuality: 0.8)
        }
    }
}

// MARK: - Slash Command Templates

private struct AGSlashCommand: Identifiable {
    let id: String
    let name: String
    let description: String
    let template: String

    static let defaults: [AGSlashCommand] = [
        AGSlashCommand(
            id: "fix",
            name: "fix",
            description: AGL10n.t("Diagnose and fix bug/error", "Tìm và sửa lỗi trong code"),
            template: "Fix the bug or error below and explain the root cause:\n"
        ),
        AGSlashCommand(
            id: "review",
            name: "review",
            description: AGL10n.t("Review code quality & edge cases", "Review code, lỗi tiềm ẩn & hiệu năng"),
            template: "Review this code for bugs, edge cases, performance, and readability:\n"
        ),
        AGSlashCommand(
            id: "explain",
            name: "explain",
            description: AGL10n.t("Explain how code works", "Giải thích chi tiết cách hoạt động"),
            template: "Explain how this works step by step:\n"
        ),
        AGSlashCommand(
            id: "refactor",
            name: "refactor",
            description: AGL10n.t("Clean up and modularize code", "Tối ưu & refactor code gọn gàng hơn"),
            template: "Refactor this code to be cleaner, safer, and more modular:\n"
        ),
        AGSlashCommand(
            id: "test",
            name: "test",
            description: AGL10n.t("Generate unit tests", "Viết unit test cho code"),
            template: "Write unit tests covering normal and edge cases for:\n"
        ),
        AGSlashCommand(
            id: "theos",
            name: "theos",
            description: AGL10n.t("Build & fix PocketTheos project", "Build & sửa lỗi project PocketTheos"),
            template: "Build this PocketTheos project and fix any compile errors:\n"
        )
    ]
}

// MARK: - Chat Markdown Export Helper

private enum AGChatExportHelper {
    @MainActor
    static func share(session: AGChatSession, agent: AntigravityAgentEngine) {
        let md = agent.exportMarkdown(for: session)
        let safeTitle = session.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = (safeTitle.isEmpty ? "chat-export" : safeTitle) + ".md"
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        do {
            try md.write(to: tempURL, atomically: true, encoding: .utf8)
            Task { @MainActor in
                try? await HostModalPresenter.share([.file(tempURL)])
            }
        } catch {
            agent.errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Visual Diff Viewer

private struct AGDiffCardsView: View {
    let diffs: [AGFileDiff]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(diffs) { diff in
                AGDiffCardView(diff: diff, initiallyExpanded: diffs.count == 1 && diff.lines.count <= 24)
            }
        }
    }
}

private struct AGDiffCardView: View {
    let diff: AGFileDiff
    @State private var isExpanded: Bool

    init(diff: AGFileDiff, initiallyExpanded: Bool) {
        self.diff = diff
        self._isExpanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "doc.badge.gearshape")
                        .font(.system(size: 11))
                        .foregroundColor(Color(white: 0.72))
                    Text((diff.path as NSString).lastPathComponent)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text("+\(diff.addedCount)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundColor(.green)
                    Text("-\(diff.removedCount)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundColor(.red)
                    Spacer()
                    Button {
                        let raw = diff.lines.map { "\($0.kind)\($0.text)" }.joined(separator: "\n")
                        UIPasteboard.general.string = raw
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11))
                            .foregroundColor(Color(white: 0.65))
                    }
                    .buttonStyle(.plain)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(Color(white: 0.55))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.05))
            }
            .buttonStyle(.plain)

            if isExpanded {
                ScrollView(.horizontal, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(diff.lines) { line in
                            let bg: Color = {
                                if line.kind == "+" { return Color.green.opacity(0.14) }
                                if line.kind == "-" { return Color.red.opacity(0.14) }
                                return Color.clear
                            }()
                            let fg: Color = {
                                if line.kind == "+" { return Color(red: 0.68, green: 0.96, blue: 0.74) }
                                if line.kind == "-" { return Color(red: 0.98, green: 0.68, blue: 0.68) }
                                return Color(white: 0.75)
                            }()
                            HStack(spacing: 6) {
                                Text(line.kind)
                                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                    .foregroundColor(fg)
                                    .frame(width: 12, alignment: .center)
                                Text(line.text.isEmpty ? " " : line.text)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundColor(fg)
                                    .textSelection(.enabled)
                                Spacer(minLength: 8)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 1.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(bg)
                        }
                        if diff.truncated {
                            Text("...diff truncated...")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .background(Color(red: 0.06, green: 0.06, blue: 0.08))
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.09), lineWidth: 1))
    }
}

// MARK: - Git Sheet (Ubuntu Repo Manager)

private struct AGGitSheet: View {
    @ObservedObject var agent: AntigravityAgentEngine
    let system: LinuxSystem
    @Binding var isPresented: Bool

    @State private var repoPath = ""
    @State private var discoveredRepos: [String] = []
    @State private var branchName = "—"
    @State private var statusText = ""
    @State private var diffText = ""
    @State private var commitMessage = ""
    @State private var outputLog = ""
    @State private var isLoading = false

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    var body: some View {
        NavigationStackCompat {
            List {
                Section(AGL10n.t("Repository (Ubuntu)", "Kho Git (Ubuntu)")) {
                    HStack(spacing: 8) {
                        TextField("/root/project", text: $repoPath)
                            .font(.system(size: 13, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        Button {
                            Task { await refreshGit() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .disabled(isLoading || repoPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if !discoveredRepos.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(discoveredRepos, id: \.self) { repo in
                                    Button {
                                        repoPath = repo
                                        Task { await refreshGit() }
                                    } label: {
                                        Text((repo as NSString).lastPathComponent)
                                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                            .foregroundColor(repoPath == repo ? .black : .white)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(repoPath == repo ? Color.white : Color.white.opacity(0.08))
                                            .cornerRadius(6)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    HStack {
                        Label(AGL10n.t("Branch", "Nhánh"), systemImage: "arrow.triangle.branch")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(branchName)
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(.white)
                    }
                }

                Section(AGL10n.t("Status", "Trạng thái")) {
                    if isLoading {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(AGL10n.t("Running git...", "Đang chạy git..."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    } else if statusText.isEmpty {
                        Text(AGL10n.t("Working tree clean or not loaded.", "Không có thay đổi hoặc chưa tải."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text(statusText)
                            .font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                    }

                    HStack(spacing: 10) {
                        Button(AGL10n.t("Stage All", "Stage tất cả")) {
                            Task { await runGitAction("git add -A") }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isLoading || repoPath.isEmpty)

                        Button(AGL10n.t("Pull", "Pull")) {
                            Task { await runGitAction("git pull") }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isLoading || repoPath.isEmpty)

                        Button(AGL10n.t("Push", "Push")) {
                            Task { await runGitAction("git push") }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isLoading || repoPath.isEmpty)
                    }
                }

                Section(AGL10n.t("Commit", "Commit")) {
                    TextField(AGL10n.t("Commit message...", "Nội dung commit..."), text: $commitMessage)
                        .font(.system(size: 13.5))
                    Button(AGL10n.t("Commit Staged", "Commit")) {
                        let msg = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !msg.isEmpty else { return }
                        Task {
                            await runGitAction("git commit -m \(Self.shellQuote(msg))")
                            commitMessage = ""
                        }
                    }
                    .disabled(isLoading || repoPath.isEmpty || commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if !diffText.isEmpty {
                    Section(AGL10n.t("Diff", "Diff")) {
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(diffText)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                }

                if !outputLog.isEmpty {
                    Section(AGL10n.t("Output", "Kết quả")) {
                        Text(outputLog)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundColor(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("Git")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AGL10n.t("Close", "Đóng")) { isPresented = false }
                }
            }
            .task {
                await discoverRepos()
            }
        }
    }

    private func discoverRepos() async {
        guard system.state == .running else {
            outputLog = AGL10n.t("Ubuntu VM is not running yet.", "Ubuntu VM chưa chạy.")
            return
        }
        isLoading = true
        let cmd = "find \"$HOME\" /mnt -maxdepth 3 -name .git -type d 2>/dev/null | sed 's|/\\.git$||' | head -n 12"
        let out = await agent.runUbuntuShell(cmd, system: system, timeoutSeconds: 15)
        let repos = out
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("[") }
        discoveredRepos = repos
        if repoPath.isEmpty, let first = repos.first {
            repoPath = first
            await refreshGit()
        } else {
            isLoading = false
        }
    }

    private func refreshGit() async {
        let path = repoPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }
        isLoading = true
        let q = Self.shellQuote(path)
        let cmd = """
        cd \(q) 2>/dev/null || { echo "__ERR__Invalid path"; exit 0; }
        echo "__BRANCH__$(git branch --show-current 2>/dev/null)"
        echo "__STATUS__"
        git status --short 2>&1
        echo "__DIFF__"
        git diff --stat 2>/dev/null
        git diff 2>/dev/null | head -n 120
        """
        let out = await agent.runUbuntuShell(cmd, system: system, timeoutSeconds: 20)
        if out.contains("__ERR__") {
            outputLog = out
            isLoading = false
            return
        }
        let partsStatus = out.components(separatedBy: "__STATUS__\n")
        if let header = partsStatus.first {
            let branchLine = header.components(separatedBy: .newlines).first(where: { $0.hasPrefix("__BRANCH__") }) ?? ""
            branchName = branchLine.replacingOccurrences(of: "__BRANCH__", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if branchName.isEmpty { branchName = "HEAD" }
        }
        if partsStatus.count > 1 {
            let rest = partsStatus[1].components(separatedBy: "__DIFF__\n")
            statusText = rest[0].trimmingCharacters(in: .whitespacesAndNewlines)
            if rest.count > 1 {
                diffText = rest[1].trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                diffText = ""
            }
        }
        isLoading = false
    }

    private func runGitAction(_ gitCmd: String) async {
        let path = repoPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }
        isLoading = true
        let cmd = "cd \(Self.shellQuote(path)) && \(gitCmd) 2>&1"
        outputLog = await agent.runUbuntuShell(cmd, system: system, timeoutSeconds: 45)
        await refreshGit()
    }
}
