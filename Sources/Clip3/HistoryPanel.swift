import AppKit
import SwiftUI

#if SWIFT_PACKAGE
import Clip3Core
#endif

/// 在同一面板内搜索、筛选并操作历史记录。
///
/// 固定、删除和识别由对应的状态对象处理。复制、预览与跨应用插入则交给
/// `PanelController`，让鼠标和键盘操作共用同一套会话与焦点检查。
struct HistoryPanelView: View {
    @ObservedObject var state: AppState
    let select: (UUID, HistoryAction) -> Void
    let insertText: (String) -> Void
    let preview: (HistoryEntry) -> Void
    let settings: () -> Void
    let dismiss: () -> Void
    let focusSearch: () -> Void
    @Environment(\.controlActiveState) private var activeState
    @State private var confirmClear = false
    @StateObject private var ocrDialogs = OCRDialogState()
    @State private var hoveredEntryID: UUID?

    var body: some View {
        // 一次刷新只执行一次筛选，列表、空状态和选中项使用同一份结果。
        let entries = state.filteredEntries
        return VStack(spacing: 0) {
            // 标题整行（含上下留白）作为拖动区域，交互按钮单独叠在右侧。
            // 不让透明拖动视图覆盖搜索框、类型按钮或设置/关闭按钮。
            ZStack(alignment: .trailing) {
                HStack {
                    Text(verbatim: Clip3Brand.name).font(.title3.weight(.semibold))
                    Spacer()
                }
                .padding(.horizontal, 18)
                .frame(height: 58)
                .overlay { WindowDragArea() }

                HStack(spacing: 4) {
                    Menu {
                        Button(L("全部清除"), role: .destructive) { confirmClear = true }
                            .disabled(state.history.ordinaryCount == 0 || state.isLoading || state.storageError != nil)
                        Text(L("清除所有未固定记录，不受当前筛选影响"))
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 24, height: 28)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24)
                    .help(L("更多操作")).accessibilityLabel(L("更多操作"))
                    Button(action: settings) { Image(systemName: "gearshape").frame(width: 28, height: 28) }
                        .help(L("设置")).accessibilityLabel(L("设置"))
                    Button(action: dismiss) { Image(systemName: "xmark").frame(width: 28, height: 28) }
                        .help(L("关闭")).accessibilityLabel(L("关闭历史"))
                }
                .buttonStyle(.plain)
                .padding(.trailing, 12)
            }

            // 搜索与类型合并为一条轻量工具栏。高频操作保持直接可见，
            // 低频且有破坏性的清空收进标题栏菜单，不与搜索/筛选争夺注意力。
            HStack(spacing: 8) {
                HistorySearchField(query: $state.query)
                    .frame(minWidth: 100, maxWidth: .infinity)
                if !state.query.isEmpty {
                    Button {
                        state.query = ""
                        focusSearch()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(L("清除搜索"))
                }
                Divider().frame(height: 16)
                HistoryFilterControl(selection: state.typeFilter) { filter in
                    state.typeFilter = filter
                    // 重复点已选类型也要保留输入焦点，此时 onChange 不会再次触发。
                    focusSearch()
                }
            }
            // 行高由右侧按钮撑开。原先在整行外侧的上下各 5pt 留白现在也可以点击。
            .padding(.horizontal, 10)
            .modifier(HistoryInsetSurface(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(
                        activeState == .key ? Color.accentColor.opacity(0.45) : Color(nsColor: .separatorColor),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)

            if !state.canReadClipboard && state.recordingEnabled {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.shield")
                    Text(L("需要允许剪贴板访问，才能在后台记录。"))
                    Spacer(minLength: 0)
                    Button(L("设置"), action: settings).buttonStyle(.link)
                }
                .font(.system(size: 11)).foregroundStyle(.orange)
                .padding(.horizontal, 18).padding(.bottom, 10)
            }

            if let error = state.storageError {
                HStack(alignment: .top) {
                    Image(systemName: "exclamationmark.triangle")
                    Text(error).lineLimit(3)
                    Spacer(minLength: 0)
                    Button(L("重试")) { state.retryStorage() }
                }
                .font(.caption).foregroundStyle(.orange).padding(.horizontal, 18).padding(.bottom, 10)
            }

            if state.isLoading {
                ProgressView(L("正在载入本地历史…")).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries.isEmpty {
                VStack(spacing: 12) {
                    Image(
                        systemName: state.typeFilter == .all && state.query.isEmpty
                            ? "clipboard" : state.typeFilter.symbol
                    )
                    .font(.system(size: 33, weight: .light)).foregroundStyle(.tertiary)
                    Text(state.query.isEmpty && state.typeFilter == .all ? L("还没有复制记录") : L("没有找到匹配内容"))
                        .font(.system(size: 14, weight: .medium))
                    Text(
                        state.query.isEmpty && state.typeFilter == .all
                            ? (state.recordingEnabled
                                ? L("去其他应用复制文字或图片，\n再按 %@ 回到这里。", String(describing: state.shortcut.display))
                                : L("开启记录后，\n接下来复制的内容会保存在本机。"))
                            : L("试试其他类型或更短的关键词。")
                    )
                    .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    if !state.recordingEnabled { Button(L("开启记录")) { state.setRecording(true) } }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // LazyVStack 延迟构建行，长文本只绘制摘要；正文仍完整保留在模型中。
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(entries) { entry in
                                entryRow(entry).id(entry.id)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 3)
                        .padding(.bottom, 14)
                    }
                    .onChange(of: state.selectedID) { _, id in
                        if let id { proxy.scrollTo(id, anchor: .center) }
                    }
                }
            }

        }
        .frame(width: 410, height: 540)
        .modifier(NativePanelSurface())
        // 无标题栏浮层没有标准 NSWindow 外框，显式在内部补齐四周描边。
        // strokeBorder 不越过宿主圆角裁切边界，避免左/下边缘像被切掉。
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .onChange(of: state.query) { _, _ in state.selectedID = entries.first?.id }
        .onChange(of: state.typeFilter) { _, _ in
            state.selectedID = entries.first?.id
        }
        .onChange(of: entries.map(\.id)) { _, ids in
            // 查询和 OCR 结果变化也可能让当前条目移出可见集合。
            if let selected = state.selectedID, !ids.contains(selected) { state.selectedID = nil }
        }
        .sheet(isPresented: Binding(get: { state.ai.output != nil }, set: { if !$0 { state.ai.dismissOutput() } })) {
            AIResultView(state: state, ai: state.ai, insertText: insertText)
        }
        .modifier(OCRDialogs(ai: state.ai, dialogs: ocrDialogs))
        .alert(L("清空未固定记录？"), isPresented: $confirmClear) {
            Button(L("取消"), role: .cancel) {}
            Button(L("清空"), role: .destructive) { state.clearHistory() }
        } message: {
            Text(L("固定项将保留，此操作不会改变当前系统剪贴板。"))
        }
        .alert(
            L("AI 操作"),
            isPresented: Binding(get: { state.ai.errorMessage != nil }, set: { if !$0 { state.ai.errorMessage = nil } })
        ) {
            Button(L("好")) { state.ai.errorMessage = nil }
            Button(L("打开设置")) {
                state.ai.errorMessage = nil
                settings()
            }
        } message: {
            Text(state.ai.errorMessage ?? "")
        }
    }

    // MARK: - 历史卡片与操作菜单

    /// 所有类型共用同一组主操作和辅助操作。悬停只控制可见性，不抢走键盘选中项。
    /// 正文和右侧控件使用平级按钮，点击预览、复制、菜单或图钉不会触发第二个动作。
    private func entryRow(_ entry: HistoryEntry) -> some View {
        let layout = HistoryCardLayout(entry: entry)
        let primary = state.historyClickAction
        let alternate = primary.alternate
        return HStack(alignment: .top, spacing: 12) {
            Button {
                state.selectedID = entry.id
                primary.perform(entry, select: select, preview: preview)
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    if entry.kind == .image {
                        HStack(alignment: .top, spacing: 12) {
                            HistoryThumbnail(state: state, entry: entry)
                                .frame(width: 92, height: 88)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                            if !state.query.isEmpty, let text = entry.ocr?.text, !text.isEmpty {
                                Text(String(text.prefix(220))).lineLimit(4)
                            }
                            Spacer(minLength: 0)
                        }
                    } else {
                        Text(entry.text.isEmpty ? L("富文本内容") : String(entry.text.prefix(600)))
                            .font(.system(size: 13)).lineLimit(layout.lineLimit)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    Spacer(minLength: 0)
                    if entry.kind == .image, let ocr = entry.ocr {
                        Text(ocr.status.label).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .frame(height: layout.contentHeight, alignment: .topLeading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(entry.kind == .image ? L("图片") : String(entry.text.prefix(80)))
            .accessibilityHint(primary.title)
            .accessibilityIdentifier("historyPrimaryAction." + entry.id.uuidString)

            VStack(alignment: .trailing, spacing: 0) {
                HStack(spacing: 4) {
                    // 此按钮与正文按钮平级，点击预览/复制不会冒泡触发默认操作。
                    // 用 opacity 保留布局槽，悬停出现时不挤动菜单、图钉或正文。
                    Button {
                        state.selectedID = entry.id
                        alternate.perform(entry, select: select, preview: preview)
                    } label: {
                        Image(systemName: alternate.symbol)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help(alternate.title)
                    .accessibilityLabel(alternate.title)
                    .accessibilityIdentifier("historyAlternateAction." + entry.id.uuidString)
                    .opacity(hoveredEntryID == entry.id ? 1 : 0)
                    .allowsHitTesting(hoveredEntryID == entry.id)
                    .accessibilityHidden(hoveredEntryID != entry.id)
                    Menu {
                        entryActions(entry)
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 24, height: 24)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24)
                    .help(L("更多操作")).accessibilityLabel(L("更多操作"))
                }
                Spacer(minLength: 0)
                Button {
                    state.togglePin(entry.id)
                } label: {
                    Image(systemName: entry.isPinned ? "pin.fill" : "pin")
                        .frame(width: 24, height: 24)
                        .foregroundStyle(entry.isPinned ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(entry.isPinned ? L("取消固定") : L("固定"))
                .accessibilityLabel(entry.isPinned ? L("取消固定") : L("固定"))
            }
            .frame(width: 52, height: layout.contentHeight)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onHover { hovering in
            if hovering { hoveredEntryID = entry.id } else if hoveredEntryID == entry.id { hoveredEntryID = nil }
        }
        .modifier(HistoryInsetSurface(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(
                    state.selectedID == entry.id ? Color.accentColor : Color(nsColor: .separatorColor),
                    // 普通卡片用完整 1pt，避免半点描边在深色背景及不同缩放下显得断续。
                    lineWidth: state.selectedID == entry.id ? 2 : 1
                )
                .allowsHitTesting(false)
        }
        .contextMenu { entryActions(entry) }
    }

    /// 右键菜单与卡片的更多按钮共用命令。始终保留原件操作，另外提供
    /// 富文本的纯文本版本和图片已识别的文字，避免点击原件时隐式转换格式。
    @ViewBuilder private func entryActions(_ entry: HistoryEntry) -> some View {
        Button(L("复制")) { select(entry.id, .copyOriginal) }
        Button(L("插入")) { select(entry.id, .insertOriginal) }
        if entry.kind == .richText && entry.canInsertText {
            Button(L("复制纯文本")) { select(entry.id, .copyText) }
            Button(L("插入纯文本")) { select(entry.id, .insertText) }
        }
        if entry.kind == .image {
            Button(L("复制识别文字")) { select(entry.id, .copyText) }.disabled(entry.ocr?.text.isEmpty != false)
            Button(L("插入识别文字")) { select(entry.id, .insertText) }.disabled(entry.ocr?.text.isEmpty != false)
            OCRRecognitionMenu(ai: state.ai, entry: entry, dialogs: ocrDialogs)
            if entry.ocr?.status == .running || entry.ocr?.status == .queued {
                Button(L("取消识别")) { state.ai.cancelOCR(entry.id) }
            }
        }
        Menu(L("AI 处理")) {
            Button(L("翻译为%@", String(describing: state.ai.settings.targetLanguage))) {
                state.ai.runText(
                    entry: entry, title: L("翻译"),
                    instruction:
                        "Translate the input into \(state.ai.settings.targetLanguage). Preserve meaning and formatting."
                )
            }
            Menu(L("润色")) {
                Button(L("纠正语法")) {
                    state.ai.runText(
                        entry: entry, title: L("纠正语法"),
                        instruction: "Correct grammar and spelling while preserving the input language and meaning.")
                }
                Button(L("简洁表达")) {
                    state.ai.runText(
                        entry: entry, title: L("简洁表达"),
                        instruction:
                            "Rewrite the input concisely in its original language without losing key information.")
                }
                Button(L("正式语气")) {
                    state.ai.runText(
                        entry: entry, title: L("正式语气"),
                        instruction:
                            "Rewrite in a professional, formal tone in the original language, preserving meaning.")
                }
            }
            Button(L("总结要点")) {
                state.ai.runText(
                    entry: entry, title: L("总结"),
                    instruction: "Summarize the input as concise bullet points in the original language.")
            }
            if !state.ai.settings.instructions.isEmpty {
                Divider()
                ForEach(state.ai.settings.instructions) { instruction in
                    Button(instruction.name) {
                        state.ai.runText(entry: entry, title: instruction.name, instruction: instruction.prompt)
                    }
                }
            }
        }.disabled(entry.kind == .image && entry.ocr?.text.isEmpty != false)
        Button(L("查看完整内容")) { preview(entry) }
        Button(entry.isPinned ? L("取消固定") : L("固定")) { state.togglePin(entry.id) }
        Divider()
        Button(L("删除"), role: .destructive) { state.delete(entry.id) }
    }
}

// MARK: - 缩略图与只读文本

/// 缩略图按需异步加载。任务取消时不把旧图片塞进已复用的行，避免列表快速滚动时闪图。
private struct HistoryThumbnail: View {
    @ObservedObject var state: AppState
    let entry: HistoryEntry
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Color.primary.opacity(0.04)
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }.task(id: entry.contentID) {
            let loaded = await state.image(for: entry)
            if !Task.isCancelled { image = loaded }
        }
    }
}

/// NSTextView 的只读模式允许选字和 Command+C，但不会让用户误以为正在修改历史正文。
/// 使用原生文本布局，长文本不必一次构建整棵 SwiftUI Text 视图。
struct ReadOnlyTextView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let view = NSTextView()
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.drawsBackground = false
        view.font = .systemFont(ofSize: 13)
        view.textContainerInset = NSSize(width: 8, height: 8)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.string = text
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        if let view = scroll.documentView as? NSTextView, view.string != text { view.string = text }
    }
}

// MARK: - 面板背景与窗口拖动

/// 主面板使用 macOS 原生材质及语义色，自动适配明暗主题和减少透明度设置。
/// 搜索框和卡片叠加轻量语义色，让它们与浮层材质保持一致的明暗层次。
private struct NativePanelSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(Color(nsColor: .windowBackgroundColor))
        } else {
            content.background(.regularMaterial)
        }
    }
}

/// 搜索与卡片共用的轻量底色。深色 controlBackgroundColor 是接近黑色的实色，
/// 直接铺在半透明浮层上会产生过强反差，因此只将底色以 30% 混合到现有材质中。
/// 透明度只作用于背景，不影响文字、缩略图、按钮或选中描边。
private struct HistoryInsetSurface: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let fill =
            reduceTransparency
            ? Color(nsColor: .windowBackgroundColor)
            : Color(nsColor: .controlBackgroundColor).opacity(0.30)
        content.background(fill, in: RoundedRectangle(cornerRadius: cornerRadius))
    }
}

/// 把标题区域的鼠标按下交给 AppKit 的原生窗口拖动循环。
/// 由 performDrag 处理屏幕缩放、多显示器与拖动过程中的事件。
/// 透明 NSView 覆盖标题文字，可避免 SwiftUI 内部命中测试把按下事件消费掉。
private struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}

// MARK: - 卡片尺寸与类型筛选

/// 固定三档卡片高度，按实际文字排版选择，不靠字符数猜测。
/// 中文、英文、手动换行在相同宽度下占用的行数不同，使用系统字体测量才能合理分档。
/// 卡片高度不受悬停、选中或 OCR 状态变化影响，避免列表在交互时上下跳动。
@MainActor
private enum HistoryCardLayout {
    case compact, regular, expanded

    var height: CGFloat {
        switch self {
        case .compact: return 72
        case .regular: return 104
        case .expanded: return 144
        }
    }
    var contentHeight: CGFloat { height - 24 }  // 上下各 12pt 内边距。
    var lineLimit: Int {
        switch self {
        case .compact: return 2
        case .regular: return 4
        case .expanded: return 7
        }
    }

    init(entry: HistoryEntry) {
        // 图片始终用大档，容纳缩略图与识别状态；OCR 完成后无需改变图片行高度。
        guard entry.kind != .image else {
            self = .expanded
            return
        }
        let font = NSFont.systemFont(ofSize: 13)
        // 面板 410 - 两侧列表边距 32 - 卡片内边距 24 - 按钮槽 52 - 列间距 12 = 290。
        // 预览/复制按钮隐藏时仍保留按钮槽，测量和实际展示始终使用同一宽度。
        let width: CGFloat = 290
        let text = String(entry.text.prefix(600))
        let rect = (text as NSString).boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        let lineHeight = NSLayoutManager().defaultLineHeight(for: font)
        if rect.height <= lineHeight * 2 + 1 {
            self = .compact
        } else if rect.height <= lineHeight * 4 + 1 {
            self = .regular
        } else {
            self = .expanded
        }
    }
}

/// 类型筛选器保留原生 Button 的键盘操作、辅助功能和按下反馈。
/// 图标外观为 26 × 26pt，原来的 2pt 间距分别交给左右按钮各 1pt，
/// 因而 110pt 宽度内没有点击空洞。命中范围覆盖整个 36pt 行高，选中底色不放大。
struct HistoryFilterControl: View {
    let selection: HistoryFilter
    let select: (HistoryFilter) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(HistoryFilter.allCases) { filter in
                let selected = selection == filter
                let edge = filter == HistoryFilter.allCases.first || filter == HistoryFilter.allCases.last
                HistoryFilterButton(filter: filter, selected: selected) { select(filter) }
                    .frame(width: edge ? 27 : 28, height: 36)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 5).fill(.primary.opacity(0.10))
                                .frame(width: 26, height: 26)
                        }
                    }
            }
        }
    }
}

/// 整个 NSButton 都是点击目标，不受图标透明部分、轮廓或是否绘制选中背景影响。
/// 仅覆盖首击行为，保留 AppKit 对拖离按钮取消、键盘操作与辅助功能的支持。
private struct HistoryFilterButton: NSViewRepresentable {
    let filter: HistoryFilter
    let selected: Bool
    let select: () -> Void

    final class Button: NSButton {
        var select: (() -> Void)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        @objc func choose() { select?() }
    }

    func makeNSView(context: Context) -> Button {
        let button = Button(frame: .zero)
        button.isBordered = false
        button.title = ""
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.image = NSImage(systemSymbolName: filter.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        button.target = button
        button.action = #selector(Button.choose)
        button.setAccessibilityIdentifier("historyTypeFilter." + filter.rawValue)
        return button
    }

    func updateNSView(_ button: Button, context: Context) {
        button.select = select
        button.toolTip = filter.title
        button.setAccessibilityLabel(filter.title)
        button.setAccessibilitySelected(selected)
        button.contentTintColor = selected ? .labelColor : .secondaryLabelColor
    }
}
