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

    private var isVietnamese: Bool {
        switch appLanguage {
        case "vi": return true
        case "en": return false
        default: return Locale.preferredLanguages.first?.lowercased().hasPrefix("vi") == true
        }
    }

    private func t(_ en: String, _ vi: String) -> String {
        isVietnamese ? vi : en
    }

    var body: some View {
        WithPerceptionTracking {
            @Perception.Bindable var location = location
            NavigationStackCompat(path: $path) {
                Form {
                    #if DEBUG || SIDELOAD
                        Section(t("Engine", "Hệ thống")) {
                            JITRow()
                            caffeinateToggle
                        }
                    #elseif TESTFLIGHT
                        Section(t("Engine", "Hệ thống")) {
                            caffeinateToggle
                        }
                    #else
                        if settings.isCaffeinateAvailable {
                            Section(t("Engine", "Hệ thống")) {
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
                    Section(t("Statistics", "Thống kê")) {
                        NavigationLink(t("Power Usage", "Mức tiêu thụ pin")) {
                            PowerUsageView()
                        }
                    }
                    Section("Terminal") {
                        NavigationLink(t("Ghostty Configuration", "Cấu hình Ghostty")) {
                            GhosttyConfigurationView(settings: settings)
                        }
                    }

                    Section(t("AstraPocket Appearance & Agent", "AstraPocket — Giao diện & Trợ lý")) {
                        Picker(t("Language", "Ngôn ngữ"), selection: $appLanguage) {
                            Text(t("Automatic (System)", "Tự động theo máy")).tag("auto")
                            Text("Tiếng Việt").tag("vi")
                            Text("English").tag("en")
                        }

                        Picker(t("Accent Color", "Màu nhấn"), selection: $accentColorKey) {
                            Text(t("Cyan", "Xanh cyan")).tag("cyan")
                            Text(t("Green", "Xanh lá")).tag("green")
                            Text(t("Purple", "Tím")).tag("purple")
                            Text(t("Orange", "Cam")).tag("orange")
                            Text(t("White", "Trắng")).tag("white")
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(t("Agent Chat Font Size", "Cỡ chữ Chat Trợ lý"))
                                Spacer()
                                Text("\(Int(chatFontSize)) pt")
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $chatFontSize, in: 12...20, step: 0.5)
                        }

                        Toggle(t("Filter agy CLI noise logs", "Lọc log thừa của agy CLI"), isOn: $filterAgyNoise)
                    }

                    Section(t("IDE & Code Editor", "IDE & Trình sửa code")) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(t("Code Font Size", "Cỡ chữ code"))
                                Spacer()
                                Text("\(Int(ideFontSize)) pt")
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $ideFontSize, in: 11...22, step: 1)
                        }

                        Picker(t("Color Theme", "Bảng màu code"), selection: $ideTheme) {
                            Text("Astra Dark").tag("astra_dark")
                            Text("Midnight").tag("midnight")
                            Text("Monokai").tag("monokai")
                            Text("Nord").tag("nord")
                        }

                        Toggle(t("Syntax Highlighting", "Chia màu cú pháp"), isOn: $ideSyntaxHighlight)
                        Toggle(t("Line Numbers", "Hiện số dòng"), isOn: $ideLineNumbers)
                        Toggle(t("Word Wrap", "Tự xuống dòng"), isOn: $ideWordWrap)
                        Toggle(t("Auto-Close Brackets & Quotes", "Tự đóng ngoặc & nháy"), isOn: $ideAutoPair)
                    }
                }
                .navigationTitle(t("Settings", "Cài đặt"))
                .navigationBarTitleDisplayMode(.inline)
                .preferredColorScheme(.dark)
                .modifier(ContainerDestinationModifier(path: $path, dismissSettings: dismiss))
                .modifier(ContainerImporterModifier(isPresented: $isImportingContainer) { creation in
                    path.append(.creation(creation.id))
                })
                .alert(t("No Location Access", "Chưa có quyền vị trí"), isPresented: $location.isPresentingDeniedAlert) {
                    Button(t("Open Settings", "Mở Cài đặt")) {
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
        return Toggle(t("Keep Running in Background", "Duy trì chạy nền"), isOn: Binding {
            isCaffeinateEnabled
        } set: { isEnabled in
            location.setCaffeinateEnabled(isEnabled)
        })
    }
}
