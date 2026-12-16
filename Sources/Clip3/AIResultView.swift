import SwiftUI

#if SWIFT_PACKAGE
import Clip3Core
#endif

/// AI 结果默认只在当前预览会话中存在；三个动作明确区分复制、插入和持久保存。
struct AIResultView: View {
    @ObservedObject var state: AppState
    @ObservedObject var ai: AIController
    let insertText: (String) -> Void
    @State private var feedback = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(ai.output?.title ?? L("AI 结果")).font(.headline)
                Spacer()
                Button(L("关闭")) { ai.dismissOutput() }.keyboardShortcut(.cancelAction)
            }
            Text(L("服务：%@", String(describing: ai.output?.serviceName ?? ""))).font(.caption).foregroundStyle(
                .secondary)
            if ai.output?.isRunning == true {
                ProgressView(L("正在处理…")).frame(maxWidth: .infinity, maxHeight: .infinity)
                Button(L("取消请求")) { ai.cancelText() }
            } else if let error = ai.output?.error {
                ContentUnavailableView(L("未完成"), systemImage: "exclamationmark.bubble", description: Text(error))
                Button(L("重试")) { ai.retryText() }
            } else {
                ReadOnlyTextView(text: ai.output?.text ?? "")
                HStack {
                    Button(L("重新生成")) {
                        feedback = ""
                        ai.retryText()
                    }
                    Text(feedback).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("保存为新记录")) {
                        feedback = state.saveGeneratedText(ai.output?.text ?? "") ? L("已加入保存队列") : L("未保存，请检查容量或存储状态")
                    }
                    Button(L("复制")) { feedback = state.write(ai.output?.text ?? "") != nil ? L("已复制") : L("复制失败") }
                    Button(L("插入")) {
                        // 关闭结果页会立即清空 output。先保存这次选中的文字，面板
                        // 控制器会在窗口退出动画结束后再次核对最初的插入目标。
                        let text = ai.output?.text ?? ""
                        ai.dismissOutput()
                        insertText(text)
                    }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20).frame(width: 650, height: 470)
        .background(SheetCloseAction { ai.dismissOutput() })
    }
}
