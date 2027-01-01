import Combine
import Foundation
import SwiftUI
import SwiptermKit
import UIKit

private enum IDEL10n {
    static var isVietnamese: Bool {
        let pref = UserDefaults.standard.string(forKey: "ag_app_language") ?? "auto"
        switch pref {
        case "vi": return true
        case "en": return false
        default:
            return Locale.preferredLanguages.first?.lowercased().hasPrefix("vi") == true
        }
    }

    static func t(_ en: String, _ vi: String) -> String {
        isVietnamese ? vi : en
    }
}

enum IDEWorkspaceSource: String, CaseIterable {
    case ubuntu = "Ubuntu"
    case workspace = "Workspace"
}

enum IDEEditorTheme: String, CaseIterable, Identifiable {
    case astraDark = "astra_dark"
    case midnight = "midnight"
    case monokai = "monokai"
    case nord = "nord"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .astraDark: "Astra Dark"
        case .midnight: "Midnight"
        case .monokai: "Monokai"
        case .nord: "Nord"
        }
    }

    var editorBackground: UIColor {
        switch self {
        case .astraDark: UIColor(red: 0.035, green: 0.035, blue: 0.047, alpha: 1)
        case .midnight: UIColor(red: 0.043, green: 0.055, blue: 0.078, alpha: 1)
        case .monokai: UIColor(red: 0.094, green: 0.094, blue: 0.106, alpha: 1)
        case .nord: UIColor(red: 0.078, green: 0.098, blue: 0.137, alpha: 1)
        }
    }

    var gutterBackground: UIColor {
        switch self {
        case .astraDark: UIColor(red: 0.052, green: 0.052, blue: 0.068, alpha: 1)
        case .midnight: UIColor(red: 0.055, green: 0.070, blue: 0.102, alpha: 1)
        case .monokai: UIColor(red: 0.118, green: 0.118, blue: 0.133, alpha: 1)
        case .nord: UIColor(red: 0.094, green: 0.118, blue: 0.165, alpha: 1)
        }
    }

    var textColor: UIColor {
        UIColor(red: 0.90, green: 0.92, blue: 0.95, alpha: 1)
    }

    var keywordColor: UIColor {
        switch self {
        case .astraDark, .midnight: UIColor(red: 0.77, green: 0.52, blue: 0.99, alpha: 1)
        case .monokai: UIColor(red: 0.98, green: 0.31, blue: 0.45, alpha: 1)
        case .nord: UIColor(red: 0.51, green: 0.63, blue: 0.76, alpha: 1)
        }
    }

    var typeColor: UIColor {
        switch self {
        case .astraDark, .midnight: UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1)
        case .monokai: UIColor(red: 0.40, green: 0.85, blue: 0.94, alpha: 1)
        case .nord: UIColor(red: 0.53, green: 0.75, blue: 0.82, alpha: 1)
        }
    }

    var directiveColor: UIColor {
        switch self {
        case .astraDark, .midnight: UIColor(red: 0.96, green: 0.45, blue: 0.71, alpha: 1)
        case .monokai: UIColor(red: 0.99, green: 0.59, blue: 0.12, alpha: 1)
        case .nord: UIColor(red: 0.92, green: 0.80, blue: 0.55, alpha: 1)
        }
    }

    var stringColor: UIColor {
        switch self {
        case .astraDark, .midnight: UIColor(red: 0.98, green: 0.75, blue: 0.25, alpha: 1)
        case .monokai: UIColor(red: 0.90, green: 0.86, blue: 0.45, alpha: 1)
        case .nord: UIColor(red: 0.64, green: 0.75, blue: 0.55, alpha: 1)
        }
    }

    var numberColor: UIColor {
        switch self {
        case .astraDark, .midnight: UIColor(red: 0.20, green: 0.83, blue: 0.60, alpha: 1)
        case .monokai: UIColor(red: 0.68, green: 0.51, blue: 1.00, alpha: 1)
        case .nord: UIColor(red: 0.71, green: 0.56, blue: 0.68, alpha: 1)
        }
    }

    var commentColor: UIColor {
        UIColor(red: 0.44, green: 0.49, blue: 0.57, alpha: 1)
    }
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

@MainActor
final class IDEEditorController: ObservableObject {
    weak var textView: UITextView?

    func insertAtCursor(_ snippet: String) {
        guard let tv = textView else { return }
        if !tv.isFirstResponder {
            tv.becomeFirstResponder()
        }
        tv.insertText(snippet)
    }

    func undo() {
        textView?.undoManager?.undo()
    }

    func redo() {
        textView?.undoManager?.redo()
    }
}

private enum IDESyntaxHighlighter {
    static func languageBadge(for filename: String) -> (label: String, color: Color) {
        let lower = filename.lowercased()
        if lower == "makefile" || lower.hasSuffix(".mk") {
            return ("Makefile", .orange)
        }
        if lower.hasSuffix(".x") || lower.hasSuffix(".xm") {
            return ("Logos", Color(red: 0.96, green: 0.45, blue: 0.71))
        }
        if lower.hasSuffix(".swift") {
            return ("Swift", Color(red: 0.98, green: 0.45, blue: 0.24))
        }
        if lower.hasSuffix(".m") {
            return ("Obj-C", Color(red: 0.22, green: 0.74, blue: 0.97))
        }
        if lower.hasSuffix(".mm") {
            return ("Obj-C++", Color(red: 0.22, green: 0.74, blue: 0.97))
        }
        if lower.hasSuffix(".c") || lower.hasSuffix(".cpp") || lower.hasSuffix(".cc") || lower.hasSuffix(".h") || lower.hasSuffix(".hpp") {
            return ("C/C++", Color(red: 0.38, green: 0.65, blue: 0.98))
        }
        if lower.hasSuffix(".py") {
            return ("Python", Color(red: 0.98, green: 0.80, blue: 0.22))
        }
        if lower.hasSuffix(".js") || lower.hasSuffix(".mjs") || lower.hasSuffix(".jsx") {
            return ("JS", Color(red: 0.98, green: 0.82, blue: 0.25))
        }
        if lower.hasSuffix(".ts") || lower.hasSuffix(".tsx") {
            return ("TS", Color(red: 0.22, green: 0.74, blue: 0.97))
        }
        if lower.hasSuffix(".sh") || lower.hasSuffix(".zsh") || lower.hasSuffix(".bash") {
            return ("Shell", Color(red: 0.20, green: 0.83, blue: 0.60))
        }
        if lower.hasSuffix(".json") {
            return ("JSON", .yellow)
        }
        if lower.hasSuffix(".plist") || lower.hasSuffix(".xml") || lower.hasSuffix(".html") {
            return ("XML", .mint)
        }
        if lower.hasSuffix(".md") {
            return ("Markdown", .purple)
        }
        return ("Text", Color(white: 0.7))
    }

    private static let numberRegex = try? NSRegularExpression(pattern: "\\b(0x[0-9a-fA-F]+|[0-9]+(\\.[0-9]+)?)\\b")
    private static let typeRegex = try? NSRegularExpression(pattern: "\\b([A-Z][A-Za-z0-9_]{1,}|BOOL|NSInteger|NSUInteger|CGFloat|CGRect|CGPoint|CGSize|UIView|UIViewController|UIWindow|UIButton|UILabel|UIColor|UIImage|UIFont|UIApplication|NSObject|NSString|NSArray|NSDictionary|NSNumber|NSData|NSError|NSURL|NSBundle|NSNotification|NSNotificationCenter|IMP|SEL|Class|Protocol|CALayer|CADisplayLink|DispatchQueue|dispatch_queue_t|CFStringRef|CFTypeRef|CGImageRef|Data|String|Int|Double|Bool|View|some|Any|Void)\\b")
    private static let keywordRegex = try? NSRegularExpression(pattern: "\\b(import|include|define|if|else|elif|endif|for|while|do|switch|case|default|break|continue|return|goto|func|def|class|struct|enum|union|protocol|extension|let|var|const|static|private|public|protected|internal|fileprivate|final|override|virtual|inline|constexpr|constinit|consteval|explicit|mutable|friend|noexcept|decltype|alignof|alignas|namespace|using|template|typename|operator|new|delete|static_cast|reinterpret_cast|const_cast|dynamic_cast|async|await|try|catch|throw|throws|guard|defer|in|is|as|nil|null|nullptr|None|self|super|this|true|false|YES|NO|void|bool|int|short|char|long|float|double|unsigned|signed|volatile|sizeof|typeof|typedef|extern|auto|id|instancetype|weak|strong|copy|assign|retain|nonatomic|readonly|readwrite|nullable|nonnull|null_unspecified|size_t|ssize_t|uint8_t|int8_t|uint16_t|int16_t|uint32_t|int32_t|uint64_t|int64_t|uintptr_t|intptr_t|export|local|then|fi|done|esac|function|from|with|yield|lambda|pass|raise|not|and|or)\\b")
    private static let directiveRegex = try? NSRegularExpression(pattern: "(%[a-zA-Z_]+|#[a-zA-Z_]+|@[a-zA-Z_]+)")
    private static let stringRegex = try? NSRegularExpression(pattern: "(@?\"(?:\\\\.|[^\"\\\\\\n])*\"|'(?:\\\\.|[^'\\\\\\n])*')")
    private static let slashCommentRegex = try? NSRegularExpression(pattern: "(//[^\\n]*|/\\*[\\s\\S]*?\\*/)")
    private static let hashCommentRegex = try? NSRegularExpression(pattern: "(#[^\\n]*)")

    static func highlight(
        _ text: String,
        filename: String,
        fontSize: CGFloat,
        theme: IDEEditorTheme,
        enabled: Bool
    ) -> NSAttributedString {
        let font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3.5

        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: theme.textColor,
            .paragraphStyle: paragraph,
        ]
        let attr = NSMutableAttributedString(string: text, attributes: baseAttrs)
        guard enabled, !text.isEmpty else {
            return attr
        }

        let fullLength = (text as NSString).length
        let nsRange = NSRange(location: 0, length: min(fullLength, 150_000))
        let lower = filename.lowercased()
        let usesHashComments = lower.hasSuffix(".py")
            || lower.hasSuffix(".sh")
            || lower.hasSuffix(".zsh")
            || lower.hasSuffix(".bash")
            || lower == "makefile"
            || lower.hasSuffix(".mk")
            || lower == "control"
            || lower.hasSuffix(".yml")
            || lower.hasSuffix(".yaml")

        apply(numberRegex, color: theme.numberColor, in: attr, range: nsRange)
        apply(typeRegex, color: theme.typeColor, in: attr, range: nsRange)
        apply(keywordRegex, color: theme.keywordColor, in: attr, range: nsRange)
        if !usesHashComments {
            apply(directiveRegex, color: theme.directiveColor, in: attr, range: nsRange)
        }
        apply(stringRegex, color: theme.stringColor, in: attr, range: nsRange)
        if usesHashComments {
            apply(hashCommentRegex, color: theme.commentColor, in: attr, range: nsRange)
        } else {
            apply(slashCommentRegex, color: theme.commentColor, in: attr, range: nsRange)
        }
        return attr
    }

    private static func apply(
        _ regex: NSRegularExpression?,
        color: UIColor,
        in attr: NSMutableAttributedString,
        range: NSRange
    ) {
        guard let regex else { return }
        regex.enumerateMatches(in: attr.string, options: [], range: range) { match, _, _ in
            if let r = match?.range, r.location != NSNotFound {
                attr.addAttribute(.foregroundColor, value: color, range: r)
            }
        }
    }
}

private final class IDELineNumberGutterView: UIView {
    weak var textView: UITextView?
    var fontSize: CGFloat = 13.5
    var lineNumberColor: UIColor = UIColor(white: 0.42, alpha: 1)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        contentMode = .redraw
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), let tv = textView else { return }
        ctx.setFillColor((backgroundColor ?? .clear).cgColor)
        ctx.fill(rect)

        let font = UIFont.monospacedDigitSystemFont(ofSize: max(10, fontSize - 2), weight: .regular)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: lineNumberColor,
        ]

        let nsText = tv.text as NSString
        let totalLen = nsText.length
        let layoutManager = tv.layoutManager
        let container = tv.textContainer
        let topInset = tv.textContainerInset.top - tv.contentOffset.y

        if totalLen == 0 {
            ("1" as NSString).draw(
                in: CGRect(x: 4, y: topInset, width: bounds.width - 10, height: font.lineHeight + 4),
                withAttributes: attrs
            )
            return
        }

        let visibleRect = CGRect(
            x: 0,
            y: max(0, tv.contentOffset.y - 40),
            width: tv.bounds.width,
            height: tv.bounds.height + 80
        )
        let visibleGlyphRange = layoutManager.glyphRange(forBoundingRect: visibleRect, in: container)
        let visibleCharRange = layoutManager.characterRange(forGlyphRange: visibleGlyphRange, actualGlyphRange: nil)

        var lineNum = 1
        var scanIdx = 0
        while scanIdx < visibleCharRange.location && scanIdx < totalLen {
            let lineRange = nsText.lineRange(for: NSRange(location: scanIdx, length: 0))
            lineNum += 1
            let nextIdx = NSMaxRange(lineRange)
            if nextIdx <= scanIdx { break }
            scanIdx = nextIdx
        }

        var idx = visibleCharRange.location
        let maxEnd = NSMaxRange(visibleCharRange)
        while idx < maxEnd && idx < totalLen {
            let lineRange = nsText.lineRange(for: NSRange(location: idx, length: 0))
            let glyphIndex = layoutManager.glyphIndexForCharacter(at: idx)
            let fragRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil, withoutAdditionalLayout: true)
            let y = fragRect.minY + topInset + 1
            let numStr = "\(lineNum)" as NSString
            let size = numStr.size(withAttributes: attrs)
            numStr.draw(at: CGPoint(x: bounds.width - size.width - 7, y: y), withAttributes: attrs)

            lineNum += 1
            let nextIdx = NSMaxRange(lineRange)
            if nextIdx <= idx { break }
            idx = nextIdx
        }

        // Trailing empty newline
        if nsText.hasSuffix("\n") {
            let extraRect = layoutManager.extraLineFragmentRect
            if !extraRect.isEmpty {
                let y = extraRect.minY + topInset + 1
                let numStr = "\(lineNum)" as NSString
                let size = numStr.size(withAttributes: attrs)
                numStr.draw(at: CGPoint(x: bounds.width - size.width - 7, y: y), withAttributes: attrs)
            }
        }
    }
}

private final class IDECodeEditorContainerView: UIView {
    let gutterView = IDELineNumberGutterView()
    let dividerView = UIView()
    let textView = UITextView()
    var showsLineNumbers = true {
        didSet {
            gutterView.isHidden = !showsLineNumbers
            dividerView.isHidden = !showsLineNumbers
            setNeedsLayout()
        }
    }
    var gutterWidth: CGFloat = 40 {
        didSet { setNeedsLayout() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        gutterView.textView = textView
        dividerView.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        addSubview(gutterView)
        addSubview(dividerView)
        addSubview(textView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let gw = showsLineNumbers ? gutterWidth : 0
        gutterView.frame = CGRect(x: 0, y: 0, width: gw, height: bounds.height)
        dividerView.frame = CGRect(x: gw, y: 0, width: showsLineNumbers ? 1 : 0, height: bounds.height)
        let tvX = showsLineNumbers ? gw + 1 : 0
        textView.frame = CGRect(x: tvX, y: 0, width: max(0, bounds.width - tvX), height: bounds.height)
        gutterView.setNeedsDisplay()
    }
}

private struct IDESyntaxCodeEditor: UIViewRepresentable {
    @Binding var text: String
    let filename: String
    let fontSize: CGFloat
    let theme: IDEEditorTheme
    let syntaxHighlighting: Bool
    let showLineNumbers: Bool
    let wordWrap: Bool
    let autoPair: Bool
    let controller: IDEEditorController

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> IDECodeEditorContainerView {
        let container = IDECodeEditorContainerView()
        let tv = container.textView
        tv.delegate = context.coordinator
        tv.autocorrectionType = .no
        tv.autocapitalizationType = .none
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        tv.smartInsertDeleteType = .no
        tv.spellCheckingType = .no
        tv.keyboardAppearance = .dark
        tv.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 16, right: 8)
        tv.alwaysBounceVertical = true
        tv.backgroundColor = theme.editorBackground

        container.backgroundColor = theme.editorBackground
        container.gutterView.backgroundColor = theme.gutterBackground
        controller.textView = tv

        applyConfiguration(to: container, coordinator: context.coordinator, forceHighlight: true)
        return container
    }

    func updateUIView(_ container: IDECodeEditorContainerView, context: Context) {
        context.coordinator.parent = self
        controller.textView = container.textView
        applyConfiguration(to: container, coordinator: context.coordinator, forceHighlight: false)
    }

    private func applyConfiguration(
        to container: IDECodeEditorContainerView,
        coordinator: Coordinator,
        forceHighlight: Bool
    ) {
        let tv = container.textView
        container.backgroundColor = theme.editorBackground
        tv.backgroundColor = theme.editorBackground
        container.gutterView.backgroundColor = theme.gutterBackground
        container.gutterView.fontSize = fontSize
        container.showsLineNumbers = showLineNumbers

        let lineCount = max(1, text.split(separator: "\n", omittingEmptySubsequences: false).count)
        let digits = String(lineCount).count
        container.gutterWidth = CGFloat(max(34, digits * 9 + 16))

        tv.textContainer.widthTracksTextView = wordWrap
        if wordWrap {
            tv.textContainer.size = CGSize(width: max(100, tv.bounds.width), height: CGFloat.greatestFiniteMagnitude)
        } else {
            tv.textContainer.size = CGSize(width: 12_000, height: CGFloat.greatestFiniteMagnitude)
        }

        let styleChanged = coordinator.lastFilename != filename
            || coordinator.lastFontSize != fontSize
            || coordinator.lastTheme != theme
            || coordinator.lastSyntax != syntaxHighlighting

        if forceHighlight || styleChanged || tv.text != text {
            coordinator.lastFilename = filename
            coordinator.lastFontSize = fontSize
            coordinator.lastTheme = theme
            coordinator.lastSyntax = syntaxHighlighting

            let savedRange = tv.selectedRange
            let savedOffset = tv.contentOffset
            let highlighted = IDESyntaxHighlighter.highlight(
                text,
                filename: filename,
                fontSize: fontSize,
                theme: theme,
                enabled: syntaxHighlighting
            )
            coordinator.isProgrammaticUpdate = true
            tv.attributedText = highlighted
            let maxLoc = (tv.text as NSString).length
            let safeLoc = min(savedRange.location, maxLoc)
            let safeLen = min(savedRange.length, max(0, maxLoc - safeLoc))
            tv.selectedRange = NSRange(location: safeLoc, length: safeLen)
            tv.contentOffset = savedOffset
            coordinator.isProgrammaticUpdate = false
        }
        container.gutterView.setNeedsDisplay()
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: IDESyntaxCodeEditor
        var isProgrammaticUpdate = false
        var lastFilename = ""
        var lastFontSize: CGFloat = 0
        var lastTheme: IDEEditorTheme = .astraDark
        var lastSyntax = true

        init(_ parent: IDESyntaxCodeEditor) {
            self.parent = parent
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard parent.autoPair, text.count == 1 else { return true }
            let pairs: [String: String] = ["{": "}", "(": ")", "[": "]", "\"": "\"", "'": "'"]
            guard let closing = pairs[text], range.length == 0 else { return true }
            textView.insertText(text + closing)
            let cur = textView.selectedRange
            if cur.location > 0 {
                textView.selectedRange = NSRange(location: cur.location - 1, length: 0)
            }
            return false
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !isProgrammaticUpdate else { return }
            let currentText = textView.text ?? ""
            parent.text = currentText

            let savedRange = textView.selectedRange
            let savedOffset = textView.contentOffset
            let highlighted = IDESyntaxHighlighter.highlight(
                currentText,
                filename: parent.filename,
                fontSize: parent.fontSize,
                theme: parent.theme,
                enabled: parent.syntaxHighlighting
            )
            isProgrammaticUpdate = true
            textView.attributedText = highlighted
            let maxLoc = (textView.text as NSString).length
            textView.selectedRange = NSRange(location: min(savedRange.location, maxLoc), length: 0)
            textView.contentOffset = savedOffset
            isProgrammaticUpdate = false

            if let container = textView.superview as? IDECodeEditorContainerView {
                container.gutterView.setNeedsDisplay()
            }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            if let container = scrollView.superview as? IDECodeEditorContainerView {
                container.gutterView.setNeedsDisplay()
            }
        }
    }
}

struct AntigravityIDEView: View {
    @ObservedObject var agent: AntigravityAgentEngine
    @ObservedObject var workspace: AntigravityWorkspace
    let system: LinuxSystem
    @Binding var pendingIDEFile: (path: String, source: IDEWorkspaceSource)?
    let onSendToAgent: (String, String) -> Void
    let onOpenInTerminal: (String, String?) -> Void

    @AppStorage("ide_font_size") private var fontSize: Double = 13.5
    @AppStorage("ide_theme") private var themeRaw: String = IDEEditorTheme.astraDark.rawValue
    @AppStorage("ide_syntax_highlight") private var syntaxHighlighting: Bool = true
    @AppStorage("ide_line_numbers") private var showLineNumbers: Bool = true
    @AppStorage("ide_word_wrap") private var wordWrap: Bool = true
    @AppStorage("ide_tab_width") private var tabWidth: Int = 4
    @AppStorage("ide_auto_pair") private var autoPair: Bool = true

    @StateObject private var editorController = IDEEditorController()

    @State private var source: IDEWorkspaceSource = .ubuntu
    @State private var currentFolder: String = ""
    @State private var entries: [IDEEntry] = []
    @State private var isLoadingTree = false

    @State private var openTabs: [IDEOpenTab] = []
    @State private var activeTabID: String?

    @State private var showExplorerSheet = false
    @State private var showIDESettingsSheet = false
    @State private var customRunCommand = ""
    @State private var showRunSheet = false

    @State private var showNewFileAlert = false
    @State private var newFileName = ""
    @State private var statusBanner: String?

    private var selectedTheme: IDEEditorTheme {
        IDEEditorTheme(rawValue: themeRaw) ?? .astraDark
    }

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
                Color(red: 0.03, green: 0.03, blue: 0.04).ignoresSafeArea()

                VStack(spacing: 0) {
                    if !openTabs.isEmpty {
                        openTabsStrip
                    }
                    editorArea
                }
            }
            .navigationTitle("IDE")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showExplorerSheet = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "folder.fill")
                                .font(.system(size: 12.5))
                                .foregroundColor(Color(red: 0.22, green: 0.74, blue: 0.97))
                            Text(folderDisplayTitle)
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .foregroundColor(.white)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(.secondary)
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 14) {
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
                            Image(systemName: "play.fill")
                                .foregroundColor(Color(red: 0.133, green: 0.773, blue: 0.369))
                        }

                        Menu {
                            Button {
                                openCurrentFolderInTerminal(command: nil)
                            } label: {
                                Label(IDEL10n.t("cd to Folder in Terminal", "Tự động cd vào Terminal"), systemImage: "terminal")
                            }
                            Button {
                                showIDESettingsSheet = true
                            } label: {
                                Label(IDEL10n.t("IDE Settings & Font Size...", "Cài đặt IDE & Cỡ chữ..."), systemImage: "slider.horizontal.3")
                            }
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
                                Label(IDEL10n.t("Run Command in Terminal...", "Chạy lệnh ở Terminal..."), systemImage: "play.rectangle")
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
            .sheet(isPresented: $showIDESettingsSheet) {
                IDESettingsSheet(
                    fontSize: $fontSize,
                    themeRaw: $themeRaw,
                    syntaxHighlighting: $syntaxHighlighting,
                    showLineNumbers: $showLineNumbers,
                    wordWrap: $wordWrap,
                    tabWidth: $tabWidth,
                    autoPair: $autoPair,
                    isPresented: $showIDESettingsSheet
                )
            }
            .sheet(isPresented: $showRunSheet) {
                NavigationStackCompat {
                    Form {
                        Section(IDEL10n.t("Run Command in Current Folder", "Chạy lệnh trong thư mục hiện tại")) {
                            TextField("make package / python3 main.py", text: $customRunCommand)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button(IDEL10n.t("Run in Terminal", "Chạy ở Terminal")) {
                                let cmd = customRunCommand.trimmingCharacters(in: .whitespacesAndNewlines)
                                showRunSheet = false
                                openCurrentFolderInTerminal(command: cmd)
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

    private var folderDisplayTitle: String {
        if currentFolder.isEmpty {
            return source == .ubuntu ? "~" : "Workspace"
        }
        return (currentFolder as NSString).lastPathComponent
    }

    private var openTabsStrip: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(openTabs) { tab in
                            let isActive = tab.id == activeTabID
                            let lang = IDESyntaxHighlighter.languageBadge(for: tab.name)
                            HStack(spacing: 6) {
                                Button {
                                    activeTabID = tab.id
                                } label: {
                                    HStack(spacing: 5) {
                                        Circle()
                                            .fill(tab.isDirty ? Color.orange : lang.color)
                                            .frame(width: 7, height: 7)
                                        Text(tab.name)
                                            .font(.system(size: 12, weight: isActive ? .semibold : .regular, design: .monospaced))
                                            .foregroundColor(isActive ? .white : Color(white: 0.58))
                                            .lineLimit(1)
                                    }
                                }
                                Button {
                                    closeTab(tab.id)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundColor(isActive ? Color(white: 0.75) : Color(white: 0.45))
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(isActive ? Color(red: 0.13, green: 0.14, blue: 0.18) : Color(red: 0.07, green: 0.07, blue: 0.09))
                            .cornerRadius(8)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(isActive ? Color(red: 0.22, green: 0.74, blue: 0.97).opacity(0.65) : Color.white.opacity(0.06), lineWidth: 1)
                            )
                        }
                    }
                    .padding(.leading, 12)
                    .padding(.vertical, 7)
                }

                HStack(spacing: 6) {
                    Button {
                        showNewFileAlert = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Color(white: 0.8))
                            .frame(width: 28, height: 28)
                            .background(Color.white.opacity(0.06))
                            .cornerRadius(7)
                    }

                    Button {
                        openCurrentFolderInTerminal(command: nil)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "terminal")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("cd")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                        }
                        .foregroundColor(Color(red: 0.22, green: 0.74, blue: 0.97))
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                        .background(Color(red: 0.22, green: 0.74, blue: 0.97).opacity(0.14))
                        .cornerRadius(7)
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(red: 0.22, green: 0.74, blue: 0.97).opacity(0.35), lineWidth: 1))
                    }
                }
                .padding(.trailing, 12)
            }
            .background(Color(red: 0.055, green: 0.055, blue: 0.07))
            Rectangle().frame(height: 1).foregroundColor(Color.white.opacity(0.08))
        }
    }

    @ViewBuilder
    private var editorArea: some View {
        if let idx = activeTabIndex {
            let tab = openTabs[idx]
            let lang = IDESyntaxHighlighter.languageBadge(for: tab.name)
            let lineCount = max(1, tab.content.split(separator: "\n", omittingEmptySubsequences: false).count)

            VStack(spacing: 0) {
                // Distinct Editor Canvas Container
                VStack(spacing: 0) {
                    // File-vs-Text status strip so code area is clearly separated from file tabs
                    HStack(spacing: 8) {
                        Text(lang.label.uppercased())
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(lang.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(lang.color.opacity(0.14))
                            .cornerRadius(4)

                        Text(tab.path)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(Color(white: 0.55))
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Spacer()

                        Text("\(lineCount)L")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(Color(white: 0.5))

                        Button {
                            showIDESettingsSheet = true
                        } label: {
                            Text("\(Int(fontSize))pt")
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundColor(Color(white: 0.75))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.white.opacity(0.07))
                                .cornerRadius(4)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(red: 0.06, green: 0.06, blue: 0.08))
                    .overlay(Rectangle().frame(height: 1).foregroundColor(Color.white.opacity(0.07)), alignment: .bottom)

                    IDESyntaxCodeEditor(
                        text: Binding(
                            get: { openTabs[idx].content },
                            set: { openTabs[idx].content = $0 }
                        ),
                        filename: tab.name,
                        fontSize: CGFloat(fontSize),
                        theme: selectedTheme,
                        syntaxHighlighting: syntaxHighlighting,
                        showLineNumbers: showLineNumbers,
                        wordWrap: wordWrap,
                        autoPair: autoPair,
                        controller: editorController
                    )
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.white.opacity(0.10), lineWidth: 1)
                )
                .padding(.horizontal, 8)
                .padding(.top, 8)
                .padding(.bottom, 6)

                quickSymbolBar
            }
        } else {
            VStack(spacing: 14) {
                Spacer()
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 34))
                    .foregroundColor(Color(red: 0.22, green: 0.74, blue: 0.97))
                Text("AstraPocket IDE")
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

                Button {
                    openCurrentFolderInTerminal(command: nil)
                } label: {
                    Label(IDEL10n.t("cd to Folder in Terminal", "Mở thư mục ở Terminal (cd)"), systemImage: "terminal")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(Color(red: 0.22, green: 0.74, blue: 0.97))
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(Color(red: 0.22, green: 0.74, blue: 0.97).opacity(0.12))
                        .cornerRadius(10)
                }
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var quickSymbolBar: some View {
        let indent = String(repeating: " ", count: max(2, tabWidth))
        let symbols = [indent, "{", "}", "(", ")", "[", "]", "=", ";", "\"", "'", ":", "/", "->", "//", "#"]
        return HStack(spacing: 6) {
            Button {
                editorController.undo()
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(white: 0.78))
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.07))
                    .cornerRadius(7)
            }

            Button {
                editorController.redo()
            } label: {
                Image(systemName: "arrow.uturn.forward")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(white: 0.78))
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.07))
                    .cornerRadius(7)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(symbols, id: \.self) { sym in
                        Button {
                            editorController.insertAtCursor(sym)
                        } label: {
                            Text(sym == indent ? "TAB" : sym)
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
        .background(Color(red: 0.08, green: 0.08, blue: 0.10))
        .overlay(Rectangle().frame(height: 1).foregroundColor(Color.white.opacity(0.08)), alignment: .top)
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
            do {
                guard let data = try await system.guestFileSystem?.contents(of: path) else {
                    statusBanner = IDEL10n.t("Ubuntu is not booted yet.", "Ubuntu chưa được khởi động.")
                    return
                }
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
                if !parent.isEmpty {
                    loadFolder(parent)
                }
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
        openCurrentFolderInTerminal(command: cmd)
    }

    private func openCurrentFolderInTerminal(command: String?) {
        if source == .workspace {
            statusBanner = IDEL10n.t(
                "Switch to an Ubuntu folder to open in Terminal.",
                "Hãy chuyển sang thư mục Ubuntu để tự động cd vào Terminal."
            )
            return
        }
        let targetDir: String
        if !currentFolder.isEmpty {
            targetDir = currentFolder
        } else if let tab = activeTab, tab.source == .ubuntu {
            targetDir = (tab.path as NSString).deletingLastPathComponent
        } else {
            targetDir = "~"
        }
        let trimmed = command?.trimmingCharacters(in: .whitespacesAndNewlines)
        onOpenInTerminal(targetDir, (trimmed?.isEmpty == false) ? trimmed : nil)
    }
}

private struct IDESettingsSheet: View {
    @Binding var fontSize: Double
    @Binding var themeRaw: String
    @Binding var syntaxHighlighting: Bool
    @Binding var showLineNumbers: Bool
    @Binding var wordWrap: Bool
    @Binding var tabWidth: Int
    @Binding var autoPair: Bool
    @Binding var isPresented: Bool

    private var activeTheme: IDEEditorTheme {
        IDEEditorTheme(rawValue: themeRaw) ?? .astraDark
    }

    var body: some View {
        NavigationStackCompat {
            Form {
                Section(IDEL10n.t("Preview", "Xem trước")) {
                    VStack(alignment: .leading, spacing: 4) {
                        Group {
                            Text("%hook ").foregroundColor(Color(activeTheme.directiveColor))
                            + Text("SBHomeScreenViewController").foregroundColor(Color(activeTheme.typeColor))
                        }
                        Group {
                            Text("- (").foregroundColor(Color(activeTheme.textColor))
                            + Text("void").foregroundColor(Color(activeTheme.keywordColor))
                            + Text(")viewDidAppear:(BOOL)anim {").foregroundColor(Color(activeTheme.textColor))
                        }
                        Group {
                            Text("    ").foregroundColor(Color(activeTheme.textColor))
                            + Text("%orig").foregroundColor(Color(activeTheme.directiveColor))
                            + Text("; ").foregroundColor(Color(activeTheme.textColor))
                            + Text("// loaded").foregroundColor(Color(activeTheme.commentColor))
                        }
                        Group {
                            Text("    NSLog(").foregroundColor(Color(activeTheme.textColor))
                            + Text("@\"AstraPocket\"").foregroundColor(Color(activeTheme.stringColor))
                            + Text(");").foregroundColor(Color(activeTheme.textColor))
                        }
                        Text("}").foregroundColor(Color(activeTheme.textColor))
                    }
                    .font(.system(size: CGFloat(fontSize), design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color(activeTheme.editorBackground))
                    .cornerRadius(8)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.10), lineWidth: 1))
                }
                .listRowBackground(Color(red: 0.08, green: 0.08, blue: 0.10))

                Section(IDEL10n.t("Typography & Colors", "Chữ & Màu sắc")) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(IDEL10n.t("Font Size", "Cỡ chữ"))
                            Spacer()
                            Text("\(Int(fontSize)) pt")
                                .font(.system(.body, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                        Slider(value: $fontSize, in: 11...22, step: 1)
                            .tint(Color(red: 0.22, green: 0.74, blue: 0.97))
                    }

                    Picker(IDEL10n.t("Color Theme", "Bảng màu code"), selection: $themeRaw) {
                        ForEach(IDEEditorTheme.allCases) { theme in
                            Text(theme.displayName).tag(theme.rawValue)
                        }
                    }

                    Toggle(IDEL10n.t("Syntax Highlighting", "Chia màu code"), isOn: $syntaxHighlighting)
                }
                .listRowBackground(Color(red: 0.08, green: 0.08, blue: 0.10))

                Section(IDEL10n.t("Editor Behavior", "Hiển thị & Soạn thảo")) {
                    Toggle(IDEL10n.t("Show Line Numbers", "Hiện số dòng"), isOn: $showLineNumbers)
                    Toggle(IDEL10n.t("Word Wrap", "Tự xuống dòng"), isOn: $wordWrap)
                    Toggle(IDEL10n.t("Auto-Close Brackets & Quotes", "Tự đóng ngoặc & nháy kép"), isOn: $autoPair)
                    Picker(IDEL10n.t("Tab Width", "Độ rộng Tab"), selection: $tabWidth) {
                        Text("2 spaces").tag(2)
                        Text("4 spaces").tag(4)
                    }
                }
                .listRowBackground(Color(red: 0.08, green: 0.08, blue: 0.10))
            }
            .navigationTitle(IDEL10n.t("IDE Settings", "Cài đặt IDE"))
            .navigationBarTitleDisplayMode(.inline)
            .modifier(IDEHiddenScrollBackground())
            .background(Color(red: 0.03, green: 0.03, blue: 0.04))
            .preferredColorScheme(.dark)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(IDEL10n.t("Done", "Xong")) {
                        isPresented = false
                    }
                }
            }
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
                    ForEach(IDEWorkspaceSource.allCases, id: \.self) { src in
                        Text(src.rawValue).tag(src)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)

                List {
                    if !currentFolder.isEmpty && currentFolder != "/" {
                        Button {
                            let parent = (currentFolder as NSString).deletingLastPathComponent
                            onNavigate(parent == currentFolder ? "" : parent)
                        } label: {
                            Label("..", systemImage: "arrow.up.left")
                                .foregroundColor(.secondary)
                        }
                        .listRowBackground(Color(red: 0.08, green: 0.08, blue: 0.10))
                    }

                    if isLoading {
                        HStack {
                            ProgressView()
                            Text(IDEL10n.t("Loading folder...", "Đang tải thư mục..."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .listRowBackground(Color(red: 0.08, green: 0.08, blue: 0.10))
                    }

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
                                    .foregroundColor(entry.isDirectory ? Color(red: 0.22, green: 0.74, blue: 0.97) : Color(white: 0.75))
                                Text(entry.name)
                                    .font(.system(size: 14, design: .monospaced))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Spacer()
                            }
                        }
                        .listRowBackground(Color(red: 0.08, green: 0.08, blue: 0.10))
                    }
                }
                .listStyle(.insetGrouped)
                .modifier(IDEHiddenScrollBackground())
            }
            .background(Color(red: 0.03, green: 0.03, blue: 0.04))
            .navigationTitle(currentFolder.isEmpty ? source.rawValue : (currentFolder as NSString).lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .preferredColorScheme(.dark)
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

private struct IDEHiddenScrollBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.scrollContentBackground(.hidden)
        } else {
            content
        }
    }
}
