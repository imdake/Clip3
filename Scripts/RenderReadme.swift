import AppKit
import SwiftUI

/// 通过 `make readme-preview` 生成文档配图。
///
/// 离屏绘制欢迎页、历史、图片预览和设置详情，不启动 Clip3App、注册热键或采集屏幕。
/// 示例使用独立偏好域、命名剪贴板和内存历史，不读取日常剪贴板或已保存的记录。
@MainActor @main
enum ReadmePreview {
    /// 识别结果直接复用海报上的三行文字。即使不同系统的 Vision 排版不同，
    /// 两种语言的缩略图、搜索结果和图片预览也始终使用相同的示例内容。
    private struct Example {
        let language: AppLanguage
        let query: String
        let title: String
        let date: String
        let venue: String
        let notes: [String]
        let meetingQuery: String
        let directions: [String]
        let instructions: [AIInstruction]

        var recognizedText: String { [title, date, venue].joined(separator: "\n") }

        static let chinese = Example(
            language: .simplified, query: "海湾", title: "海风音乐节", date: "8 月 16 日    18:30", venue: "海湾公园 · 草坪舞台",
            notes: [
                "海湾公园 · 西门集合\n地铁 2 号线，B 口步行 5 分钟",
                "海湾日落时间  18:52",
                "周六去海湾听现场，记得带上野餐垫、相机和备用电池。",
            ],
            meetingQuery: "海湾 西门",
            directions: [
                "海湾公园西门有饮水点，带好水杯。",
                "散场后从海湾公园西门出，沿河走到地铁站。",
                "海湾公园 · 西门到草坪舞台\n穿过花园，在喷泉处左转。",
                "海湾公园西门 · 17:45 集合\n认准黄色的野餐垫。",
            ],
            instructions: [
                AIInstruction(name: "提取日程", prompt: "按时间列出活动、地点和集合时间。缺失的信息留空。"),
                AIInstruction(name: "写一条群通知", prompt: "把集合安排写成一条简短的群消息，保留时间和地标。"),
                AIInstruction(name: "整理出行清单", prompt: "把需要携带的物品整理成清单，每行一项。"),
                AIInstruction(name: "拆解步行路线", prompt: "按行走顺序列出转弯和地标，每步一句。"),
                AIInstruction(name: "核对活动变更", prompt: "对比两版通知，只列出有变化的时间、地点和入场要求。"),
            ])

        static let english = Example(
            language: .english, query: "Bay", title: "Sunset Live", date: "August 16    6:30 PM",
            venue: "Bay Park · Main Stage",
            notes: [
                "Meet at the west gate of Bay Park.\nTake Line 2 and walk 5 minutes from Exit B.",
                "Sunset at Bay Park    6:52 PM",
                "Bring a picnic blanket and a camera to Bay Park on Saturday.",
            ],
            meetingQuery: "Bay west",
            directions: [
                "Refill your water bottle at the west gate of Bay Park.",
                "After the show, leave Bay Park by the west gate and follow the river to the station.",
                "Bay Park · West gate to Main Stage\nTurn left at the fountain past the garden.",
                "Bay Park west gate · Meet at 5:45 PM\nLook for the yellow picnic blanket.",
            ],
            instructions: [
                AIInstruction(
                    name: "Extract a schedule",
                    prompt: "List events, places and meeting times in order. Leave missing details blank."),
                AIInstruction(
                    name: "Write a group message",
                    prompt: "Turn the plan into a short message. Keep the meeting time and landmarks."),
                AIInstruction(name: "Make a packing list", prompt: "List the things to bring, one per line."),
                AIInstruction(
                    name: "Break down directions", prompt: "List turns and landmarks in order, one step per line."),
                AIInstruction(
                    name: "Compare event updates",
                    prompt: "Only list changes to times, venues and entry rules between the two notices."),
            ])
    }

    // MARK: - 示例海报

    private static func color(_ rgb: Int) -> NSColor {
        NSColor(
            srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    /// 原创海报只用本地绘图，不依赖网络图片、外部字体或他人的活动资料。
    private static func poster(for example: Example) throws -> Data {
        let image = NSImage(size: NSSize(width: 960, height: 480))
        image.lockFocus()
        let bounds = NSRect(origin: .zero, size: image.size)
        NSGradient(colors: [color(0xffbe85), color(0xef7296), color(0x7945ce), color(0x242077)])!.draw(
            in: bounds, angle: 70)
        NSGradient(starting: color(0xff925f), ending: color(0xfff5bb))!.draw(
            in: NSBezierPath(ovalIn: NSRect(x: 625, y: 52, width: 235, height: 235)), angle: 90)
        for (idx, shade) in [0x9f51af, 0x6945bb, 0x372799, 0x151967].enumerated() {
            let d = CGFloat(idx)
            let wave = NSBezierPath()
            wave.move(to: .zero)
            wave.line(to: NSPoint(x: 0, y: 125 - 25 * d))
            wave.curve(
                to: NSPoint(x: 960, y: 235 - 56 * d),
                controlPoint1: NSPoint(x: 340, y: 0 + 58 * d),
                controlPoint2: NSPoint(x: 600, y: 260 - 95 * d))
            wave.line(to: NSPoint(x: 960, y: 0))
            wave.close()
            color(shade).setFill()
            wave.fill()
        }
        for (x, y, r) in [(629, 355, 4), (577, 276, 8), (842, 391, 9), (880, 337, 4), (705, 407, 3), (796, 312, 4)] {
            let star = NSBezierPath()
            star.move(to: NSPoint(x: x - r, y: y))
            star.line(to: NSPoint(x: x + r, y: y))
            star.move(to: NSPoint(x: x, y: y - r))
            star.line(to: NSPoint(x: x, y: y + r))
            star.lineWidth = 2
            NSColor.white.setStroke()
            star.stroke()
        }
        func title(_ value: String, y: CGFloat, size: CGFloat, weight: NSFont.Weight) {
            (value as NSString).draw(
                at: NSPoint(x: 66, y: y),
                withAttributes: [
                    .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: NSColor.white,
                ])
        }
        title(example.title, y: 292, size: 86, weight: .heavy)
        title(example.date, y: 231, size: 36, weight: .semibold)
        title(example.venue, y: 179, size: 31, weight: .medium)
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
            let png = rep.representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        return png
    }

    // MARK: - 离屏渲染

    /// 预览图在后台解码。等到应用真正装入图片后再绘制，超时则保留原来的文档配图。
    private static func hasPreviewImage(_ view: NSView) -> Bool {
        if let scroll = view as? ImagePreviewScrollView {
            return (scroll.documentView as? NSImageView)?.image != nil
        }
        return view.subviews.contains(where: hasPreviewImage)
    }

    /// 取视图自己的绘制结果，不读取屏幕像素。统一使用 2 倍分辨率。
    private static func capture(_ view: NSView) throws -> NSImage {
        view.layoutSubtreeIfNeeded()
        let size = view.bounds.size
        let rep = try bitmap(size)
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }

    private static func bitmap(_ size: NSSize) throws -> NSBitmapImageRep {
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0)
        else { throw CocoaError(.fileWriteUnknown) }
        rep.size = size
        return rep
    }

    // MARK: - 生成流程

    static func main() throws {
        // 每种语言在独立进程中运行，防止 AppKit 复用上一次加载的菜单标题和语言偏好。
        // 只传输出路径时仍生成中文配图，兼容原来的命令。
        let arguments = CommandLine.arguments
        let language = arguments.count == 3 ? arguments[2] : AppLanguage.simplified.rawValue
        guard (2...3).contains(arguments.count),
            let example = [Example.chinese, .english].first(where: { $0.language.rawValue == language })
        else {
            FileHandle.standardError.write(Data("Usage: clip3-readme <output.png> [zh-Hans|en]\n".utf8))
            exit(2)
        }
        UserDefaults.standard.register(defaults: ["appLanguage": example.language.rawValue])
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let suite = "Clip3.readme.\(UUID())"
        let board = NSPasteboard.withUniqueName()
        guard let defaults = UserDefaults(suiteName: suite) else { throw CocoaError(.fileReadUnknown) }
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }
        let state = AppState(defaults: defaults, pasteboard: board, storageDirectory: nil)
        state.setRecording(true)
        for note in example.notes { state.saveGeneratedText(note) }
        if let id = state.history.entries.first?.id { state.togglePin(id) }
        board.clearContents()
        guard board.setData(try poster(for: example), forType: .png) else { throw CocoaError(.fileWriteUnknown) }
        state.poll()
        guard let entry = state.history.entries.first, entry.kind == .image else {
            throw CocoaError(.fileReadCorruptFile)
        }
        state.ai.saveOCR(
            entry.id, OCRRecord(status: .success, text: example.recognizedText, cacheKey: "sample", engine: .local))
        state.preparePanel()
        state.query = example.query
        guard state.filteredEntries.count == example.notes.count + 1, state.filteredEntries.first?.id == entry.id else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let window = HistoryPanel.makeHistoryWindow()
        window.appearance = NSAppearance(named: .aqua)
        let view = HistoryPanelView(
            state: state, select: { _, _ in }, insertText: { _ in }, preview: { _ in },
            settings: {}, dismiss: {}, focusSearch: {})
        let host = NSHostingView(rootView: view.environment(\.controlActiveState, .key).preferredColorScheme(.light))
        window.contentView = host
        let controller = ContentPreviewController(state: state, entry: entry)
        guard let preview = controller.window, let frame = preview.contentView?.superview else {
            throw CocoaError(.fileWriteUnknown)
        }
        preview.appearance = NSAppearance(named: .darkAqua)
        preview.setFrame(NSRect(x: 0, y: 0, width: 540, height: 540), display: false)
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            host.layoutSubtreeIfNeeded()
            frame.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            guard ContinuousClock.now < deadline else { throw CocoaError(.fileReadUnknown) }
        } while !hasPreviewImage(frame)
        // 让适应窗口的缩放状态及缩略图在同一轮主线程更新中完成布局。
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        let destination = URL(fileURLWithPath: arguments[1])
        try write(
            [(try capture(host), .light), (try capture(frame), .dark)],
            size: NSSize(width: 1080, height: 640), to: destination)
        withExtendedLifetime((controller, window)) {}
        try gallery(example, state: state, panel: view, beside: destination)
    }

    // MARK: - README 操作示例

    /// 先生成首页全景，再在同一个内存历史里补充路线。用真实的筛选和固定逻辑，
    /// 保证结果中不会混入只有一个关键词的备忘或原图。
    private static func gallery(_ example: Example, state: AppState, panel: HistoryPanelView, beside cover: URL) throws
    {
        let directory = cover.deletingLastPathComponent()
        let stem = cover.deletingPathExtension().lastPathComponent

        // 每张图单独保存。README 并排展示时两列等高，读者也可以单独放大一张。
        func render<Content: View>(_ name: String, _ scheme: ColorScheme, size: NSSize, content: Content) throws {
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false
            )
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let root = LocalizedRoot { content }
                .environment(\.controlActiveState, .key)
                .preferredColorScheme(scheme)
            let host = NSHostingView(rootView: root)
            host.sizingOptions = []
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            // Form 的原生列表和弹出菜单在下一轮主线程布局时才会装入内容。
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            let image = try capture(host)
            withExtendedLifetime(window) {}
            try write(
                [(image, scheme)], size: NSSize(width: 560, height: max(608, size.height + 68)),
                to: directory.appendingPathComponent("\(stem)-\(name).png"))
        }

        try render("welcome", .light, size: NSSize(width: 470, height: 470), content: WelcomeView { _ in })
        for note in example.directions {
            guard state.saveGeneratedText(note) else { throw CocoaError(.fileWriteUnknown) }
        }
        state.typeFilter = .text
        state.query = example.meetingQuery
        let matches = state.filteredEntries
        guard matches.count == example.directions.count + 1, let first = matches.first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        state.selectedID = first.id
        state.togglePin(first.id)
        try render("search", .dark, size: NSSize(width: 410, height: 540), content: panel)

        // 只取设置右栏，给真实的分组表单保留原窗口的宽度。用静态指令演示配置，
        // 不填服务地址或密钥，不发起请求，也不改变实际用户的语言偏好。
        let ai = state.ai
        if example.language == .english { ai.setLanguage("English") }
        for instruction in example.instructions { ai.saveInstruction(instruction) }
        // 详情配图比实际窗口高一些，让识别方式下方的两段隐私说明无需滚动就能看全。
        let size = NSSize(width: 489, height: 610)
        try render(
            "ocr", .light, size: size,
            content: settingsDetail(L("AI 服务"), form: AIServiceSettingsView(state: state, ai: ai)))
        try render(
            "instructions", .dark, size: size,
            content: settingsDetail(L("AI 指令"), form: AIInstructionSettingsView(ai: ai)))
    }

    /// 主应用的页名由 AppKit 标题栏绘制，离屏展示详情时沿用同样的字号和左边距。
    private static func settingsDetail(_ title: String, form: some View) -> some View {
        VStack(spacing: 0) {
            Text(title).font(.system(size: 15, weight: .semibold))
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .background(.bar)
            form
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    /// 单图和首页全景共用画布。按实际窗口尺寸居中绘制，避免拉伸文字和图标。
    private static func write(_ views: [(NSImage, ColorScheme)], size: NSSize, to destination: URL) throws {
        let canvas = NSRect(origin: .zero, size: size)
        let bitmap = try bitmap(canvas.size)
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw CocoaError(.fileWriteUnknown) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        // 单图按浅色在左、深色在右共用一条渐变，README 并排排列时两边的色彩可衔接。
        var backdrop = canvas
        if views.count == 1 {
            backdrop.size.width *= 2
            if views[0].1 == .dark { backdrop.origin.x = -canvas.width }
        }
        NSGradient(colors: [color(0x86bdfa), color(0xbcc6ff), color(0xf9def3)])!.draw(in: backdrop, angle: 32)
        let gap: CGFloat = 30
        let width = views.reduce(CGFloat.zero) { $0 + $1.0.size.width } + gap * CGFloat(views.count - 1)
        var x = (size.width - width) / 2
        for (image, scheme) in views {
            NSGraphicsContext.saveGraphicsState()
            let rect = NSRect(origin: NSPoint(x: x, y: (size.height - image.size.height) / 2), size: image.size)
            x += image.size.width + gap
            let outline = NSBezierPath(roundedRect: rect, xRadius: 16, yRadius: 16)
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 30
            shadow.shadowOffset = NSSize(width: 0, height: -12)
            shadow.shadowColor = color(0x182963).withAlphaComponent(0.35)
            NSGraphicsContext.saveGraphicsState()
            shadow.set()
            (scheme == .light ? color(0xf4f6ff) : color(0x26262b)).setFill()
            outline.fill()
            NSGraphicsContext.restoreGraphicsState()
            outline.addClip()
            image.draw(in: rect)
            NSColor.white.withAlphaComponent(0.23).setStroke()
            outline.stroke()
            NSGraphicsContext.restoreGraphicsState()
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: destination, options: .atomic)
    }
}
