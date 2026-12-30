import Perception
import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(ContainerStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(HostLocation.self) private var location
    let dismiss: () -> Void
    @State private var path: [ContainerRoute] = []
    @State private var isImportingContainer = false

    @AppStorage("ag_app_language") private var appLanguage = "auto"
    @AppStorage("ag_accent_color") private var accentColorKey = "cyan"
    @AppStorage("ag_chat_font_size") private var chatFontSize: Double = 14.5
    @AppStorage("ag_filter_agy_noise") private var filterAgyNoise = true
    @AppStorage("ide_font_size") private var ideFontSize: Double = 13.5
    @AppStorage("ide_theme") private var ideTheme = "astra_dark"
    @AppStorage("ide_syntax_highlight") private var ideSyntaxHighlight = true
    @AppStorage("ide_line_numbers") private var ideLineNumbers = true
    @AppStorage("ide_word_wrap") private var ideWordWrap = true
    @AppStorage("ide_auto_pair") private var ideAutoPair = true

    var body: some View {
        WithPerceptionTracking {
            @Perception.Bindable var location = location
            NavigationStackCompat(path: $path) {
                Form {
                    #if DEBUG || SIDELOAD
                        Section("Engine") {
                            JITRow()
                            caffeinateToggle
                        }
                    #elseif TESTFLIGHT
                        Section("Engine") {
                            caffeinateToggle
                        }
                    #else
                        if settings.isCaffeinateAvailable {
                            Section("Engine") {
                                caffeinateToggle
                            }
                        }
                    #endif
                    ContainerListSection {
                        path.append(.newContainer)
                    } onImport: {
                        isImportingContainer = true
                    } row: { container in
                        NavigationLinkCompat(value: ContainerRoute.container(container.id), path: $path) {
                            ContainerLabel(container: container)
                        }
                    } creationRow: { creation in
                        NavigationLinkCompat(value: ContainerRoute.creation(creation.id), path: $path) {
                            ContainerCreationLabel(creation: creation)
                        }
                    }
                    HostMountsSection(path: $path)
                    Section("Statistics") {
                        NavigationLink("Power Usage") {
                            PowerUsageView()
                        }
                    }
                    Section("Terminal") {
                        NavigationLink("Ghostty Configuration") {
                            GhosttyConfigurationView(settings: settings)
                        }
                    }

                    Section("AstraPocket — Giao diện & Trợ lý") {
                        Picker("Ngôn ngữ / Language", selection: $appLanguage) {
                            Text("Tự động (Auto)").tag("auto")
                            Text("Tiếng Việt").tag("vi")
                            Text("English").tag("en")
                        }

                        Picker("Màu nhấn / Accent", selection: $accentColorKey) {
                            Text("Cyan").tag("cyan")
                            Text("Green").tag("green")
                            Text("Purple").tag("purple")
                            Text("Orange").tag("orange")
                            Text("White").tag("white")
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Cỡ chữ Chat AI")
                                Spacer()
                                Text("\(Int(chatFontSize)) pt")
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $chatFontSize, in: 12...20, step: 0.5)
                        }

                        Toggle("Lọc log thừa của agy CLI", isOn: $filterAgyNoise)
                    }

                    Section("IDE & Code Editor") {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Cỡ chữ Code")
                                Spacer()
                                Text("\(Int(ideFontSize)) pt")
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $ideFontSize, in: 11...22, step: 1)
                        }

                        Picker("Bảng màu Code", selection: $ideTheme) {
                            Text("Astra Dark").tag("astra_dark")
                            Text("Midnight").tag("midnight")
                            Text("Monokai").tag("monokai")
                            Text("Nord").tag("nord")
                        }

                        Toggle("Chia màu cú pháp", isOn: $ideSyntaxHighlight)
                        Toggle("Hiện số dòng", isOn: $ideLineNumbers)
                        Toggle("Tự xuống dòng", isOn: $ideWordWrap)
                        Toggle("Tự đóng ngoặc & nháy", isOn: $ideAutoPair)
                    }
                }
                .navigationTitle("Settings")
                .navigationBarTitleDisplayMode(.inline)
                .preferredColorScheme(.dark)
                .modifier(ContainerDestinationModifier(path: $path, dismissSettings: dismiss))
                .modifier(ContainerImporterModifier(isPresented: $isImportingContainer) { creation in
                    path.append(.creation(creation.id))
                })
                .alert("No Location Access", isPresented: $location.isPresentingDeniedAlert) {
                    Button("Open Settings") {
                        UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
                    }
                    Button("OK", role: .cancel) {}
                }
            }
            .onAppear {
                location.isSettingsVisible = true
            }
            .onDisappear {
                location.isSettingsVisible = false
                location.isPresentingDeniedAlert = false
            }
            .interactiveDismissDisabled(!store.exportProgress.isEmpty)
        }
    }

    private var caffeinateToggle: some View {
        let isCaffeinateEnabled = settings.isCaffeinateEnabled
        return Toggle("Keep Running in Background", isOn: Binding {
            isCaffeinateEnabled
        } set: { isEnabled in
            location.setCaffeinateEnabled(isEnabled)
        })
    }
}
