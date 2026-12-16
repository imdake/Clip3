import AppKit
import ApplicationServices
import Carbon.HIToolbox

#if SWIFT_PACKAGE
import Clip3Core
#endif

/// 一次插入只执行一种写入。目标与可用机制在焦点就绪后确定，直到发送前仍可取消。
/// 临时粘贴通过闭包注入，与用户显式选择“复制”分开，避免出现成功提示或重复操作。
@MainActor
struct TextInsertion {
    /// `uncertain` 表示目标可能已写入部分或全部内容。即使仍然聚焦，也不能自动重试。
    enum Failure: LocalizedError {
        case permission, focus, unsupported, uncertain, clipboard

        var errorDescription: String? {
            switch self {
            case .permission: return L("未插入：当前版本的系统授权未生效")
            case .focus: return L("未插入，请先将光标放到目标输入框")
            case .unsupported: return L("此处不支持直接插入，请手动选择复制")
            case .clipboard: return L("无法安全暂存剪贴板，请手动选择复制")
            case .uncertain: return L("插入未确认，请检查目标输入框")
            }
        }
    }

    /// 只绑定这一次操作的焦点。测试可注入内存文本视图，不需要授权测试进程
    /// 控制其他应用，也不需要向用户的真实输入框发送任何事件。
    let stillFocused: () -> Bool
    let replaceSelection: ((String) -> Bool)?
    let typeCharacters: (([UniChar]) -> Bool)?
    var paste: ((ClipboardContent) async throws -> Void)? = nil
    var prefersPaste = false
    /// 仅在没有直接选区写入、原本需要逐段模拟输入时考虑批量粘贴。
    /// 不具备剪贴板读取条件的调用方继续使用原有字符路径。
    var canBatchPaste: () -> Bool = { false }

    /// 文本可以使用系统选区接口。原图和富文本需要目标应用自行挑选支持的格式，
    /// 整体交给一次临时粘贴，不把正文拆成模拟键盘事件，也不把图片替换成识别结果。
    func insert(_ content: ClipboardContent) async throws {
        if content.kind == .text { return try await insert(content.text) }
        try Task.checkCancellation()
        guard stillFocused() else { throw Failure.focus }
        guard let paste else { throw Failure.unsupported }
        try await paste(content)
    }

    /// 选择一种适合当前编辑器和整段文字的写入方式。
    /// 网页和自绘编辑器优先接收粘贴事件，原生控件优先替换选区。
    /// 只有无法直接替换选区的控件才需要在分组输入与整段粘贴之间选择。
    func insert(_ text: String) async throws {
        try Task.checkCancellation()
        guard !text.isEmpty, stillFocused() else { throw Failure.focus }
        // 网页和自绘编辑器需要走自身的粘贴处理（包括输入事件、撤销与多行缩进）。
        // 即使它们宣称选区可写，也不能先写一次再用粘贴“碰碰运气”。
        if prefersPaste, let paste { return try await paste(.plainText(text)) }
        if let replaceSelection {
            // AXSelectedText 只替换选区，零长度选区即插入点。绝不读取或重写整个
            // AXValue。写入超时不能证明目标没收到，不能再模拟一次输入导致重复。
            guard replaceSelection(text) else { throw Failure.uncertain }
            return
        }

        // 部分控件提供文本选区但不允许直接写入。只对已确认可编辑的控件输入
        // 普通字符，不模拟 Return、Tab 或其他控制键，避免在聊天框中触发发送。
        guard let typeCharacters, let chunks = Self.unicodeChunks(text) else {
            // 包含换行、Tab 或超长的文本整体粘贴，绝不先输入一部分、再发回车或重发全文。
            guard let paste else { throw Failure.unsupported }
            return try await paste(.plainText(text))
        }
        // 8 组之间已有 7 次 8ms 的等待，长消息逐段输入还会扩大中途失焦的窗口。
        // 只在第一个字符发出前选择一次路径。投递后即便没有光标反馈也不能补打全文。
        if chunks.count > 8, let paste, canBatchPaste() {
            return try await paste(.plainText(text))
        }
        for (index, chunk) in chunks.enumerated() {
            if index > 0 { try await Task.sleep(nanoseconds: 8_000_000) }
            try Task.checkCancellation()
            guard stillFocused(), typeCharacters(chunk) else {
                throw index == 0 ? Failure.unsupported : Failure.uncertain
            }
        }
    }

    /// 键盘事件携带的是 UTF-16 单元。按完整 Character 切分，避免把代理对、
    /// 组合音标或家庭 emoji 截断。先检查全文，避免写到一半才发现无法安全输入。
    /// 长文本只走单次选区写入或整体粘贴，避免积压数千次异步键盘事件。
    static func unicodeChunks(_ text: String) -> [[UniChar]]? {
        guard !text.isEmpty, text.utf16.count <= 4096,
            !text.unicodeScalars.contains(where: { $0.value < 32 || (127...159).contains($0.value) }),
            !text.contains(where: { $0.isNewline })
        else { return nil }
        var chunks: [[UniChar]] = []
        var buffer: [UniChar] = []
        for character in text {
            let units = String(character).utf16
            guard units.count <= 20 else { return nil }
            if buffer.count + units.count > 20 {
                chunks.append(buffer)
                buffer = []
            }
            buffer.append(contentsOf: units)
        }
        if !buffer.isEmpty { chunks.append(buffer) }
        return chunks
    }

    /// 应用回到前台和网页编辑器恢复焦点是两个时刻。过渡期既可能拿不到焦点，
    /// 也可能先读到一个无编辑能力的窗口或容器。仅重试“准备输入”，实际写入由调用方执行一次。
    static func waitForReadyInput(
        timeout: Duration = .milliseconds(750),
        retryInterval: Duration = .milliseconds(20),
        probe: () throws -> TextInsertion
    ) async throws -> TextInsertion {
        let deadline = ContinuousClock.now + timeout
        while true {
            try Task.checkCancellation()
            do {
                let input = try probe()
                try Task.checkCancellation()
                return input
            } catch let error as Failure where error == .focus || error == .unsupported {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else { throw error }
                try await Task.sleep(for: retryInterval)
            }
        }
    }
}
