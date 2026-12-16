import Foundation

#if SWIFT_PACKAGE
import Clip3Core
#endif

/// 所有记录共用同一个单击设置。插入回到原来的编辑器，复制只更新系统剪贴板，
/// 预览只打开窗口。图片即使已经识别出文字，默认操作处理的也仍然是原图。
enum HistoryClickAction: String, CaseIterable {
    case insert, copy, preview

    var title: String {
        switch self {
        case .insert: return L("插入")
        case .copy: return L("复制")
        case .preview: return L("预览")
        }
    }
    var symbol: String {
        switch self {
        case .insert: return "text.insert"
        case .copy: return "doc.on.doc"
        case .preview: return "eye"
        }
    }
    /// 单击预览时，悬停按钮提供复制入口。单击插入或复制时，悬停按钮提供预览入口。
    var alternate: Self { self == .preview ? .copy : .preview }

    /// 保留用户在 0.4.5 中明确选择的复制或预览。0.4.5 默认的“复制”没有落盘，
    /// 因此没有主动更改设置的人升级即可恢复单击插入，不必重新操作开关。
    /// 更早两个开关的 true 含义不同，不能合并成一个“开启”再统一解释为复制。
    static func load(from defaults: UserDefaults) -> Self {
        if let raw = defaults.string(forKey: "historyClickAction"), let action = Self(rawValue: raw) {
            return action
        }
        if let insert = defaults.object(forKey: "insertOnClick") as? Bool { return insert ? .insert : .preview }
        if let copy = defaults.object(forKey: "copyOnClick") as? Bool { return copy ? .copy : .preview }
        return .insert
    }

    /// 只分派一次。预览直接走窗口控制器，不创建复制任务，也不触发辅助功能授权。
    @MainActor
    func perform(
        _ entry: HistoryEntry, select: (UUID, HistoryAction) -> Void,
        preview: (HistoryEntry) -> Void
    ) {
        switch self {
        case .insert: select(entry.id, .insertOriginal)
        case .copy: select(entry.id, .copyOriginal)
        case .preview: preview(entry)
        }
    }
}

/// 主操作与“仅用文字”的显式菜单分开，避免将 OCR 识别结果当作原图发送。
/// 写入目标失败时不能降级为复制，更不能弹出“已复制”掩盖插入错误。
enum HistoryAction {
    case insertOriginal, insertText, copyOriginal, copyText

    var isInsertion: Bool {
        switch self {
        case .insertOriginal, .insertText: return true
        case .copyOriginal, .copyText: return false
        }
    }

    /// 根据本次操作选择需要的内容表示，并在读取前后按记录 ID 核对其是否仍存在。
    /// 原件可能需要异步读取。如果期间原记录被删除，即使又复制了相同内容，
    /// 也应终止旧请求，避免在用户取消后更改剪贴板或输入框。
    @MainActor
    func perform(id: UUID, in state: AppState, insert: (ClipboardContent) async throws -> Void) async throws {
        try Task.checkCancellation()
        guard let entry = state.history.entries.first(where: { $0.id == id }) else { throw CancellationError() }
        let content: ClipboardContent
        if self == .insertText || self == .copyText || (self == .insertOriginal && entry.kind == .text) {
            // 纯文本已经完整保存在历史元数据里。直接交给插入流程，避免额外的磁盘等待。
            guard !entry.actionText.isEmpty else { throw TextInsertion.Failure.unsupported }
            content = .plainText(entry.actionText)
        } else {
            content = try await state.content(for: entry)
        }
        try Task.checkCancellation()
        guard state.history.entries.contains(where: { $0.id == id }) else { throw CancellationError() }
        if isInsertion { return try await insert(content) }
        guard state.write(content) != nil else { throw CopyFailure() }
    }

    private struct CopyFailure: LocalizedError {
        var errorDescription: String? { L("写入剪贴板失败，请重试") }
    }
}

extension HistoryEntry {
    /// 仅供 ⌘↩ 和富文本的纯文字菜单判断可用性，不能用来决定单击或普通回车的行为。
    /// 图片的 OCR 结果必须由用户在菜单里明确选择，避免误插整段识别文字。
    var canInsertText: Bool { kind != .image && !text.isEmpty }
    fileprivate var actionText: String { kind == .image ? ocr?.text ?? "" : text }
}
