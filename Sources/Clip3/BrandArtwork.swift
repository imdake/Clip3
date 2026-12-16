import AppKit

// 绘图代码采用 MIT。图标设计和生成的图像单独保留版权，详见根目录 ARTWORK.md。
/// Clip3 的表情来自顺时针旋转的「:3」。彩色图标与菜单栏共用笑脸的曲线，
/// 分别绘制纸张和夹子，让 16pt 的菜单栏图形仍有足够的留白。
enum Clip3Brand {
    static let name = "Clip3"

    /// 只绘制单色模板，明暗外观、菜单展开时的高亮色都交给系统处理。
    /// 不在模板里加白底，否则反色时剪贴板中间会变成一整块实色。
    static func statusImage(paused: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: rect.width / 16, y: rect.height / 16)
            NSColor.black.set()

            // 夹子所占的部分留空。外框不穿过夹子，缩小到 1x 仍能分辨两者。
            let outline = NSBezierPath()
            outline.move(to: NSPoint(x: 5.6, y: 12.8))
            outline.line(to: NSPoint(x: 4.5, y: 12.8))
            outline.curve(
                to: NSPoint(x: 2, y: 10.3), controlPoint1: NSPoint(x: 2.9, y: 12.8),
                controlPoint2: NSPoint(x: 2, y: 11.9))
            outline.line(to: NSPoint(x: 2, y: 3.7))
            outline.curve(
                to: NSPoint(x: 4.5, y: 1.2), controlPoint1: NSPoint(x: 2, y: 2.1),
                controlPoint2: NSPoint(x: 2.9, y: 1.2))
            outline.line(to: NSPoint(x: 11.5, y: 1.2))
            outline.curve(
                to: NSPoint(x: 14, y: 3.7), controlPoint1: NSPoint(x: 13.1, y: 1.2),
                controlPoint2: NSPoint(x: 14, y: 2.1))
            outline.line(to: NSPoint(x: 14, y: 10.3))
            outline.curve(
                to: NSPoint(x: 11.5, y: 12.8), controlPoint1: NSPoint(x: 14, y: 11.9),
                controlPoint2: NSPoint(x: 13.1, y: 12.8))
            outline.line(to: NSPoint(x: 10.4, y: 12.8))
            outline.appendRoundedRect(NSRect(x: 5.6, y: 11.6, width: 4.8, height: 3.1), xRadius: 1.3, yRadius: 1.3)
            outline.lineCapStyle = .round
            outline.lineWidth = 1.2
            outline.stroke()

            // 只替换内部标记，切换记录状态时画布与外框完全不动。
            if paused {
                for x: CGFloat in [5.7, 8.7] {
                    rounded(x, 4.1, 1.6, 4.9, radius: 0.8).fill()
                }
            } else {
                for x: CGFloat in [5.35, 9.25] {
                    rounded(x, 7.2, 1.4, 1.85, radius: 0.7).fill()
                }
                drawSmile(center: NSPoint(x: 8, y: 5.32), halfWidth: 3.22, weight: 1.06)
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = name
        return image
    }

    /// 左右两段贝塞尔曲线对称，在中点形成「3」转过来的圆角。用各自画布的单位
    /// 传入线宽，菜单栏和 Finder 小图标可以加粗笔画而不改变笑脸的比例。
    private static func drawSmile(center: NSPoint, halfWidth: CGFloat, weight: CGFloat) {
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: center.x + halfWidth * x, y: center.y + halfWidth * y)
        }
        let smile = NSBezierPath()
        smile.move(to: point(-1, 0))
        smile.curve(to: center, controlPoint1: point(-0.89, -0.43), controlPoint2: point(-0.21, -0.46))
        smile.curve(to: point(1, 0), controlPoint1: point(0.21, -0.46), controlPoint2: point(0.89, -0.43))
        smile.lineWidth = weight
        smile.lineCapStyle = .round
        smile.lineJoinStyle = .round
        smile.stroke()
    }

    /// 1024 单位的设计画布采用 AppKit 左下角原点。蓝色底板外保持透明，
    /// 纸张轮廓、折角和表情都直接绘制到目标尺寸，不依赖外部字体或预览图。
    static func drawApplicationIcon(in rect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / 1024, y: rect.height / 1024)
        let blue = NSColor(srgbRed: 0.105, green: 0.397, blue: 0.965, alpha: 1)
        let small = rect.width <= 32

        blue.setFill()
        tilePath().fill()
        drawPaper()

        // 夹头周围的蓝色间隙把夹子与纸张分开。16px 时圆孔只有约半个像素，
        // 最小两档省去圆孔，加大间隙，避免白色轮廓粘连。
        let gap: CGFloat = small ? 38 : 27
        blue.setFill()
        rounded(402 - gap, 689 - gap, 220 + 2 * gap, 86 + 2 * gap, radius: 30 + gap).fill()
        NSColor.white.setFill()
        rounded(402, 689, 220, 86, radius: 30).fill()
        NSBezierPath(ovalIn: NSRect(x: 452, y: 707, width: 120, height: 120)).fill()
        blue.set()
        if !small {
            NSBezierPath(ovalIn: NSRect(x: 488, y: 743, width: 48, height: 48)).fill()
        }

        // 16px 下两眼各占约一个像素，保留眼睛与嘴之间的空隙。
        let eyeWidth: CGFloat = small ? 62 : 44
        for x: CGFloat in [431, 593] {
            rounded(x - eyeWidth / 2, 510, eyeWidth, 71, radius: eyeWidth / 2).fill()
        }
        drawSmile(center: NSPoint(x: 512, y: small ? 417 : 438), halfWidth: 133, weight: small ? 54 : 34)
    }

    /// 白纸和折角共用斜边。先画整张裁角纸，再覆盖浅蓝色翻页，
    /// 避免两个单独抗锯齿的色块在交界处透出蓝色底板。
    private static func drawPaper() {
        let paper = NSBezierPath()
        paper.move(to: NSPoint(x: 606, y: 212))
        paper.line(to: NSPoint(x: 742, y: 348))
        paper.line(to: NSPoint(x: 742, y: 666))
        paper.curve(
            to: NSPoint(x: 666, y: 742), controlPoint1: NSPoint(x: 742, y: 714),
            controlPoint2: NSPoint(x: 714, y: 742))
        paper.line(to: NSPoint(x: 358, y: 742))
        paper.curve(
            to: NSPoint(x: 282, y: 666), controlPoint1: NSPoint(x: 310, y: 742),
            controlPoint2: NSPoint(x: 282, y: 714))
        paper.line(to: NSPoint(x: 282, y: 288))
        paper.curve(
            to: NSPoint(x: 358, y: 212), controlPoint1: NSPoint(x: 282, y: 240),
            controlPoint2: NSPoint(x: 310, y: 212))
        paper.close()
        NSColor.white.setFill()
        paper.fill()

        let fold = NSBezierPath()
        fold.move(to: NSPoint(x: 606, y: 212))
        fold.line(to: NSPoint(x: 606, y: 282))
        fold.curve(
            to: NSPoint(x: 672, y: 348), controlPoint1: NSPoint(x: 606, y: 319),
            controlPoint2: NSPoint(x: 635, y: 348))
        fold.line(to: NSPoint(x: 742, y: 348))
        fold.close()
        NSColor(srgbRed: 0.61, green: 0.83, blue: 1, alpha: 1).setFill()
        fold.fill()
    }

    /// 底板圆角以连续曲线接入直边，不让四角呈现普通圆弧的突变。
    private static func tilePath() -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 512, y: 924))
        for index in 0..<4 {
            var turn = AffineTransform(translationByX: 512, byY: 512)
            turn.rotate(byDegrees: -90 * CGFloat(index))
            func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
                turn.transform(NSPoint(x: x, y: y))
            }
            path.line(to: point(138, 412))
            path.curve(to: point(355, 355), controlPoint1: point(285, 412), controlPoint2: point(315, 395))
            path.curve(to: point(412, 138), controlPoint1: point(395, 315), controlPoint2: point(412, 285))
            path.line(to: point(412, 0))
        }
        path.close()
        return path
    }

    private static func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, radius: CGFloat) -> NSBezierPath
    {
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: radius, yRadius: radius)
    }
}
