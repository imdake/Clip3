import AppKit
import Combine
import SwiftUI

#if SWIFT_PACKAGE
import Clip3Core
#endif

/// 在独立的标准窗口中预览一条记录。系统标题栏负责拖动，resizable 负责边缘缩放。
/// 切换应用后预览仍然保留。原记录被删除或淘汰后，窗口随之关闭。
@MainActor
final class ContentPreviewController: NSWindowController, NSWindowDelegate {
    var onClose: (() -> Void)?
    private var observation: AnyCancellable?

    init(state: AppState, entry: HistoryEntry) {
        // 图片需要更多空间展示细节，文字则采用较窄的阅读宽度。
        // 两类窗口分别记忆用户调整后的尺寸与位置，避免打开文字时沿用大图窗口。
        let isImage = entry.kind == .image
        let initialSize = isImage ? NSSize(width: 920, height: 700) : NSSize(width: 560, height: 420)
        // 在 Clip3 的偏好域内分别保存两个窗口的几何信息，读写时使用相同的键。
        let autosaveName = isImage ? "Clip3ImagePreview" : "Clip3TextPreview"
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = entry.kind == .image ? L("图片预览") : L("完整内容")
        window.contentMinSize = NSSize(width: 460, height: 340)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setFrameAutosaveName(autosaveName)
        if !window.setFrameUsingName(autosaveName) { window.center() }
        let closePreview: () -> Void = { [weak self] in self?.close() }
        window.contentView = NSHostingView(
            rootView: LocalizedRoot {
                ContentPreviewView(state: state, entry: entry, close: closePreview)
            })
        // @Published 在写入前通知。下一轮主队列再检查，以读取完成变更的历史。
        observation = state.objectWillChange.sink { [weak self, weak state] _ in
            DispatchQueue.main.async {
                guard let self, let state else { return }
                guard state.history.entries.contains(where: { $0.id == entry.id }) else {
                    self.close()
                    return
                }
                self.window?.title = entry.kind == .image ? L("图片预览") : L("完整内容")
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("Use init(state:entry:)") }
    func windowWillClose(_ notification: Notification) {
        observation = nil
        onClose?()
    }
}

// MARK: - 预览内容与识别结果

/// 使用打开时的原件生成预览，并按记录 ID 获取最新的 OCR 状态。
/// 识别结果更新只刷新文字区域，避免重复解码图片并重置用户的缩放位置。
private struct ContentPreviewView: View {
    @ObservedObject var state: AppState
    let entry: HistoryEntry
    let close: () -> Void
    @State private var image: NSImage?
    @State private var loading = true
    @StateObject private var zoom = PreviewZoomState()
    @StateObject private var ocrDialogs = OCRDialogState()
    private var current: HistoryEntry { state.history.entries.first { $0.id == entry.id } ?? entry }

    var body: some View {
        VStack(spacing: 0) {
            if entry.kind == .image {
                HStack(spacing: 12) {
                    Button {
                        zoom.request(.out)
                    } label: {
                        Image(systemName: "minus.magnifyingglass")
                    }
                    .help(L("缩小")).accessibilityLabel(L("缩小"))
                    Text(Double(zoom.scale).formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 48)
                    Button {
                        zoom.request(.in)
                    } label: {
                        Image(systemName: "plus.magnifyingglass")
                    }
                    .help(L("放大")).accessibilityLabel(L("放大"))
                    Divider().frame(height: 16)
                    Button(L("适应窗口")) { zoom.request(.fit) }
                    Button("100%") { zoom.request(.actual) }
                    Spacer()
                }
                .disabled(image == nil)
                .padding(12)
                Divider()
                ZStack {
                    Color(nsColor: .underPageBackgroundColor)
                    if let image {
                        ZoomableImageView(image: image, zoom: zoom)
                    } else if loading {
                        ProgressView()
                    } else {
                        Text(L("图片无法预览，原始内容可能已损坏或缺失。")).foregroundStyle(.secondary).padding()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(current.ocr?.status.label ?? L("未识别文字")).foregroundStyle(.secondary)
                            if let result = current.ocr {
                                Text(result.sourceLabel).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        OCRRecognitionMenu(ai: state.ai, entry: current, dialogs: ocrDialogs)
                    }
                    if let error = current.ocr?.error {
                        Text(error).font(.caption).foregroundStyle(.orange).lineLimit(2)
                    }
                    if let text = current.ocr?.text, !text.isEmpty {
                        ReadOnlyTextView(text: text).frame(minHeight: 60, idealHeight: 100, maxHeight: 140)
                    }
                    Text(L("双指捏合缩放，双指滚动查看图片。"))
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(12)
            } else {
                ReadOnlyTextView(text: entry.text).padding(12)
                if entry.kind == .richText {
                    Text(L("插入时由目标应用决定是否保留格式。在历史面板按 ⌘↩ 可插入纯文本。"))
                        .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
                }
            }
            HStack {
                Text(ByteCountFormatter.string(fromByteCount: entry.byteCount, countStyle: .file)).font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L("完成"), action: close).keyboardShortcut(.cancelAction)
            }.padding(12)
        }
        .modifier(OCRDialogs(ai: state.ai, dialogs: ocrDialogs))
        .frame(minWidth: 460, minHeight: 340)
        .task(id: entry.contentID) {
            if entry.kind == .image {
                do {
                    let content = try await state.content(for: entry)
                    let cgImage = await Task.detached(priority: .userInitiated) { ClipboardCodec.previewImage(content) }
                        .value
                    if !Task.isCancelled, let cgImage {
                        image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                    }
                } catch {
                    // 读取失败时保留只读错误占位，不能据此删除原始记录。
                }
            }
            loading = false
        }
    }
}

// MARK: - 图片缩放与滚动

/// 按钮发出的命令和滚动视图回报的缩放比例分别传递。
/// 每次命令带有独立的 revision，连续按两次放大应执行两次，
/// 而比例更新或其他界面刷新不应重放上一次命令。
@MainActor
final class PreviewZoomState: ObservableObject {
    enum Command { case fit, actual, `in`, out }
    @Published var scale: CGFloat = 1
    @Published private(set) var revision = UUID()
    private(set) var command: Command = .fit
    func request(_ command: Command) {
        self.command = command
        revision = UUID()
    }
}

/// 在 SwiftUI 中复用 NSScrollView，由 AppKit 处理触控板捏合、滚轮和平移。
/// 使用解码后的预览图作为文档，避免对历史列表中的缩略图反复放大。
struct ZoomableImageView: NSViewRepresentable {
    let image: NSImage
    @ObservedObject var zoom: PreviewZoomState

    func makeNSView(context: Context) -> ImagePreviewScrollView {
        let scroll = ImagePreviewScrollView()
        scroll.scaleChanged = { [weak zoom] value in
            DispatchQueue.main.async { if zoom?.scale != value { zoom?.scale = value } }
        }
        return scroll
    }
    func updateNSView(_ view: ImagePreviewScrollView, context: Context) {
        view.setImage(image)
        if view.lastCommand != zoom.revision {
            view.lastCommand = zoom.revision
            view.apply(zoom.command)
        }
    }
}

/// 保留手动缩放时选定的比例。换图或明确选择适应窗口时恢复自动适配。
@MainActor
final class ImagePreviewScrollView: NSScrollView {
    var scaleChanged: ((CGFloat) -> Void)?
    var lastCommand: UUID?
    private let imageView = NSImageView()
    private var fitMode = true
    private var fitting = false
    private var scaleObservation: NSKeyValueObservation?

    init() {
        super.init(frame: .zero)
        contentView = CenteredImageClipView()
        hasHorizontalScroller = true
        hasVerticalScroller = true
        autohidesScrollers = true
        borderType = .noBorder
        drawsBackground = false
        allowsMagnification = true
        minMagnification = 0.01
        maxMagnification = 16
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        documentView = imageView
        scaleObservation = observe(\.magnification, options: [.new]) { [weak self] _, change in
            guard let value = change.newValue else { return }
            MainActor.assumeIsolated { self?.scaleChanged?(value) }
        }
    }
    required init?(coder: NSCoder) { fatalError("Use init()") }

    func setImage(_ image: NSImage) {
        guard imageView.image !== image else { return }
        imageView.image = image
        imageView.setFrameSize(image.size)
        fitMode = true
        needsLayout = true
    }

    override func layout() {
        super.layout()
        if fitMode { fitImage() }
    }

    /// 适应模式随窗口大小重新计算。手动缩放后不再随 layout 自动回弹。
    /// 更新 magnification 会触发布局，因此用 fitting 防止重入。
    private func fitImage() {
        guard !fitting, imageView.frame.width > 0, contentSize.width > 0, contentSize.height > 0 else { return }
        fitting = true
        let ratio = min(contentSize.width / imageView.frame.width, contentSize.height / imageView.frame.height, 1)
        let target = min(maxMagnification, max(minMagnification, ratio))
        if abs(magnification - target) > 0.0001 { magnification = target }
        fitting = false
    }

    func apply(_ command: PreviewZoomState.Command) {
        switch command {
        case .fit:
            fitMode = true
            fitImage()
        case .actual:
            fitMode = false
            zoomTo(1)
        case .in:
            fitMode = false
            zoomTo(magnification * 1.25)
        case .out:
            fitMode = false
            zoomTo(magnification / 1.25)
        }
    }
    private func zoomTo(_ scale: CGFloat) {
        let center = NSPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
        setMagnification(min(maxMagnification, max(minMagnification, scale)), centeredAt: center)
    }
    override func magnify(with event: NSEvent) {
        fitMode = false
        super.magnify(with: event)
    }
    override func smartMagnify(with event: NSEvent) {
        if fitMode { apply(.actual) } else { apply(.fit) }
    }
}

/// 当图片小于可视区时居中；放大超过可视区后恢复正常滚动边界。
private final class CenteredImageClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        if let documentView {
            if documentView.frame.width < rect.width { rect.origin.x = (documentView.frame.width - rect.width) / 2 }
            if documentView.frame.height < rect.height { rect.origin.y = (documentView.frame.height - rect.height) / 2 }
        }
        return rect
    }
}
