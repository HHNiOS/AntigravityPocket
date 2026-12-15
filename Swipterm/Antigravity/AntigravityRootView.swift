import Perception
import SwiftUI

struct AntigravityRootView: View {
    let services: AppServices
    let sessionManager: TerminalSessionManager
    @Binding var showSettings: Bool

    @StateObject private var workspace = AntigravityWorkspace()
    @StateObject private var agent = AntigravityAgentEngine()
    @State private var selectedTab = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            AGAgentView(
                agent: agent,
                workspace: workspace,
                system: services.system,
                showSettings: $showSettings
            )
            .tabItem {
                Label("Agent", systemImage: "sparkles")
            }
            .tag(0)

            AGFilesView(workspace: workspace)
                .tabItem {
                    Label("Files", systemImage: "folder")
                }
                .tag(1)

            TerminalContainerView(sessionManager: sessionManager, showSettings: $showSettings)
                .tabItem {
                    Label("Terminal", systemImage: "terminal")
                }
                .tag(2)
        }
        .tint(.white)
        .preferredColorScheme(.dark)
    }
}

private struct AGAgentView: View {
    @ObservedObject var agent: AntigravityAgentEngine
    @ObservedObject var workspace: AntigravityWorkspace
    let system: LinuxSystem
    @Binding var showSettings: Bool

    @State private var promptText = ""
    @State private var showKeySheet = false
    @State private var keyDraft = ""

    private var activeSlashQuery: String? {
        guard !promptText.hasSuffix(" "), !promptText.hasSuffix("\n") else { return nil }
        let parts = promptText.split(whereSeparator: { $0.isWhitespace })
        guard let last = parts.last, last.hasPrefix("/") else { return nil }
        return String(last.dropFirst())
    }

    private var matchingSkills: [AGSkill] {
        guard let q = activeSlashQuery else { return [] }
        if q.isEmpty { return workspace.skills }
        return workspace.skills.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationStackCompat {
            ZStack {
                Color(red: 0.03, green: 0.03, blue: 0.04).ignoresSafeArea()

                VStack(spacing: 0) {
                    if agent.messages.isEmpty {
                        Spacer()
                        VStack(spacing: 10) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 30))
                                .foregroundColor(Color(white: 0.7))
                            Text("Antigravity")
                                .font(.system(size: 22, weight: .bold))
                                .foregroundColor(.white)
                            Text("Ubuntu ARM64 • Documents/Workspace")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 16) {
                                    ForEach(agent.messages) { msg in
                                        AGMessageRow(message: msg)
                                            .id(msg.id)
                                    }
                                }
                                .padding(16)
                            }
                            .onChangeCompat(of: agent.messages.count) { _ in
                                if let last = agent.messages.last {
                                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                                }
                            }
                        }
                    }

                    if let err = agent.errorMessage {
                        Text(err)
                            .font(.caption)
                            .foregroundColor(.red)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.10))
                    }

                    if !matchingSkills.isEmpty {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(matchingSkills) { skill in
                                    Button {
                                        if let idx = promptText.lastIndex(of: "/") {
                                            promptText = String(promptText[..<idx]) + "/\(skill.name) "
                                        }
                                    } label: {
                                        HStack {
                                            Text("/\(skill.name)")
                                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                                .foregroundColor(.white)
                                            Text(skill.description)
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                                .lineLimit(1)
                                            Spacer()
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 9)
                                    }
                                    .buttonStyle(.plain)
                                    Divider().opacity(0.25)
                                }
                            }
                        }
                        .frame(maxHeight: 180)
                        .background(Color(red: 0.09, green: 0.09, blue: 0.12))
                        .cornerRadius(12)
                        .padding(.horizontal, 12)
                    }

                    composerBar
                }
            }
            .navigationTitle("Antigravity")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                if !agent.apiKey.isEmpty {
                    await agent.fetchAvailableModels()
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 12) {
                        Button { showSettings = true } label: {
                            Image(systemName: "gearshape")
                                .foregroundColor(Color(white: 0.8))
                        }
                        Button {
                            keyDraft = agent.apiKey
                            showKeySheet = true
                        } label: {
                            Image(systemName: agent.apiKey.isEmpty ? "key" : "key.fill")
                                .foregroundColor(agent.apiKey.isEmpty ? .orange : .green)
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        agent.resetChat()
                    } label: {
                        Image(systemName: "square.and.pencil")
                            .foregroundColor(Color(white: 0.8))
                    }
                }
            }
            .sheet(isPresented: $showKeySheet) {
                NavigationStackCompat {
                    Form {
                        Section("Gemini API Key") {
                            SecureField("AIza...", text: $keyDraft)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button("Save Key") {
                                agent.saveAPIKey(keyDraft)
                                showKeySheet = false
                            }
                        }
                    }
                    .navigationTitle("API Key")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { showKeySheet = false }
                        }
                    }
                }
            }
        }
    }

    private var composerBar: some View {
        let canSend = !promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !agent.isThinking

        return VStack(spacing: 8) {
            TextField("Ask anything, / for skills...", text: $promptText)
                .font(.system(size: 14.5))
                .foregroundColor(.white)

            HStack(spacing: 8) {
                Menu {
                    ForEach(agent.availableModels, id: \.self) { m in
                        Button {
                            agent.selectedModel = m
                        } label: {
                            HStack {
                                Text(m)
                                if agent.selectedModel == m { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(agent.selectedModel)
                            .font(.system(size: 11.5, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9))
                    }
                    .foregroundColor(Color(white: 0.78))
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .background(Color.white.opacity(0.06))
                    .cornerRadius(8)
                }

                Spacer()

                Button {
                    let txt = promptText
                    promptText = ""
                    Task { await agent.send(txt, workspace: workspace, system: system) }
                } label: {
                    Image(systemName: agent.isThinking ? "hourglass" : "arrow.up")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(canSend ? .black : Color(white: 0.45))
                        .frame(width: 30, height: 30)
                        .background(canSend ? Color.white : Color(white: 0.16))
                        .clipShape(Circle())
                }
                .disabled(!canSend)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(red: 0.08, green: 0.08, blue: 0.10))
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.10), lineWidth: 1))
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

private struct AGMessageRow: View {
    let message: AGChatMessage

    var body: some View {
        if message.role == "user" {
            HStack {
                Spacer(minLength: 44)
                Text(message.text)
                    .font(.system(size: 14.5))
                    .foregroundColor(Color(white: 0.95))
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color(red: 0.12, green: 0.12, blue: 0.14))
                    .cornerRadius(14)
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.08), lineWidth: 1))
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if !message.tools.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(Set(message.tools)).sorted(), id: \.self) { t in
                                Text(t)
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundColor(Color(white: 0.72))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.white.opacity(0.06))
                                    .cornerRadius(6)
                            }
                        }
                    }
                }
                Text(message.text)
                    .font(.system(size: 14.5))
                    .foregroundColor(Color(white: 0.90))
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct AGFilesView: View {
    @ObservedObject var workspace: AntigravityWorkspace
    @State private var selectedFile: AGWorkspaceFile?
    @State private var fileContent = ""
    @State private var showNewFileAlert = false
    @State private var newFileName = ""

    var body: some View {
        NavigationStackCompat {
            List {
                if !workspace.currentRelativePath.isEmpty {
                    Button("..") {
                        workspace.currentRelativePath = (workspace.currentRelativePath as NSString).deletingLastPathComponent
                        workspace.refresh()
                    }
                    .font(.system(size: 14, design: .monospaced))
                    .listRowBackground(Color(red: 0.08, green: 0.08, blue: 0.10))
                }

                ForEach(workspace.files) { item in
                    Button {
                        if item.isDirectory {
                            workspace.currentRelativePath = item.relativePath
                            workspace.refresh()
                        } else {
                            fileContent = (try? workspace.readFile(item.relativePath)) ?? ""
                            selectedFile = item
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: item.isDirectory ? "folder.fill" : "doc.text")
                                .foregroundColor(item.isDirectory ? Color(white: 0.8) : .secondary)
                            Text(item.name)
                                .font(.system(size: 14, design: .monospaced))
                                .foregroundColor(.white)
                            Spacer()
                        }
                    }
                    .listRowBackground(Color(red: 0.08, green: 0.08, blue: 0.10))
                }
            }
            .listStyle(.insetGrouped)
            .modifier(HideScrollContentBackgroundModifier())
            .background(Color(red: 0.03, green: 0.03, blue: 0.04))
            .navigationTitle("Workspace")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showNewFileAlert = true } label: {
                        Image(systemName: "doc.badge.plus")
                    }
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
                                    try? workspace.writeFile(file.relativePath, content: fileContent)
                                    selectedFile = nil
                                }
                            }
                        }
                }
            }
            .alert("New File", isPresented: $showNewFileAlert) {
                TextField("main.py", text: $newFileName)
                    .textInputAutocapitalization(.never)
                Button("Create") {
                    let path = workspace.currentRelativePath.isEmpty
                        ? newFileName
                        : "\(workspace.currentRelativePath)/\(newFileName)"
                    try? workspace.writeFile(path, content: "")
                    newFileName = ""
                }
                Button("Cancel", role: .cancel) { newFileName = "" }
            }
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
