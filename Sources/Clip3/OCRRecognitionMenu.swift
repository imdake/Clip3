import SwiftUI

#if SWIFT_PACKAGE
import Clip3Core
#endif

/// 确认状态由承载菜单的窗口持有，不放在临时 contextMenu 内部。
/// 菜单选中即销毁时，确认框仍能由稳定的窗口根视图展示。
@MainActor
final class OCRDialogState: ObservableObject {
    struct RemoteRequest {
        let entry: HistoryEntry
        let service: AIServiceConfiguration
        let originalResolution: Bool
        var destination: String { (try? service.endpoint().host) ?? service.name }
    }
    @Published var pending: RemoteRequest?
    @Published var error: String?
}

/// 预览与历史菜单共用识别入口。主操作跟随用户选择的引擎；
/// 远端手动识别始终先展示目的地，不因本地失败而自动上传图片。
struct OCRRecognitionMenu: View {
    @ObservedObject var ai: AIController
    let entry: HistoryEntry
    @ObservedObject var dialogs: OCRDialogState

    var body: some View {
        Menu {
            Button(L("使用本地识别")) { ai.recognize(entry, engine: .local) }
            Button(L("使用视觉模型识别…")) { requestRemote(original: false) }
            Button(L("按原分辨率使用视觉模型识别…")) { requestRemote(original: true) }
        } label: {
            Text(ai.settings.ocrEngine == .local ? L("本地识别") : L("视觉模型识别"))
        } primaryAction: {
            if ai.settings.ocrEngine == .local {
                ai.recognize(entry, engine: .local)
            } else {
                requestRemote(original: false)
            }
        }
    }

    private func requestRemote(original: Bool) {
        guard let service = ai.service(vision: true), !service.visionModel.isEmpty else {
            dialogs.error = L("请先选择视觉模型服务。")
            return
        }
        dialogs.pending = .init(entry: entry, service: service, originalResolution: original)
    }
}

/// 每个窗口拥有独立的确认框，避免同时打开多个预览时重复弹出同一确认。
struct OCRDialogs: ViewModifier {
    @ObservedObject var ai: AIController
    @ObservedObject var dialogs: OCRDialogState

    func body(content: Content) -> some View {
        content.alert(
            L("使用视觉模型识别？"),
            isPresented: Binding(
                get: { dialogs.pending != nil }, set: { if !$0 { dialogs.pending = nil } }), presenting: dialogs.pending
        ) { request in
            Button(L("取消"), role: .cancel) { dialogs.pending = nil }
            Button(L("发送并识别")) {
                // 确认的是屏幕中展示的服务快照；期间服务若变化，不得向新地址发送。
                guard let current = ai.service(vision: true), current.id == request.service.id,
                    current.revision == request.service.revision
                else {
                    dialogs.error = L("识别服务已更改，请重新确认发送目的地。")
                    return
                }
                ai.recognize(request.entry, originalResolution: request.originalResolution, engine: .visionModel)
            }
        } message: { request in
            Text(L("这张图片将发送到 %@，可能产生调用费用。本地识别结果会在成功后更新。", request.destination))
        }
        .alert(
            L("图片文字识别"),
            isPresented: Binding(
                get: { dialogs.error != nil }, set: { if !$0 { dialogs.error = nil } })
        ) {
            Button(L("好")) { dialogs.error = nil }
        } message: {
            Text(dialogs.error ?? "")
        }
    }
}
