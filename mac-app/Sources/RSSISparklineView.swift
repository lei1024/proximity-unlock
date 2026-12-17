import AppKit

/// 菜单里的一条「近 60 秒 RSSI 曲线」。
/// 画出原始样本的折线，以及一条虚线表示当前解锁阈值——调阈值时一眼能看出该选哪档。
final class RSSISparklineView: NSView {

    var points: [(rssi: Int, time: TimeInterval)] = []
    var nowTime: TimeInterval = 0
    var threshold: Int = -60
    var windowSeconds: TimeInterval = 60.0

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let _ = NSGraphicsContext.current else { return }
        let w = bounds.width
        let h = bounds.height
        let pad: CGFloat = 5

        // 纵轴自动缩放：数据 + 阈值，各留 4 dB 余量
        let vals = points.map { $0.rssi } + [threshold]
        let lo = vals.min() ?? -80
        let hi = vals.max() ?? -50
        let minV = Double(lo - 4)
        let maxV = Double(hi + 4)
        let span = max(maxV - minV, 1)

        func yFor(_ rssi: Int) -> CGFloat {
            let f = (maxV - Double(rssi)) / span
            return pad + CGFloat(f) * (h - pad * 2)
        }
        func xFor(_ t: TimeInterval) -> CGFloat {
            let start = nowTime - windowSeconds
            let f = (t - start) / windowSeconds
            return CGFloat(max(0.0, min(1.0, f))) * w
        }

        // 阈值虚线
        let thY = yFor(threshold)
        NSColor.systemOrange.withAlphaComponent(0.85).setStroke()
        let thPath = NSBezierPath()
        thPath.move(to: NSPoint(x: 0, y: thY))
        thPath.line(to: NSPoint(x: w, y: thY))
        thPath.lineWidth = 1
        thPath.setLineDash([3, 3], count: 2, phase: 0)
        thPath.stroke()

        // 信号折线
        let visible = points.filter { nowTime - $0.time <= windowSeconds }
        if visible.count >= 2 {
            let path = NSBezierPath()
            var started = false
            for p in visible {
                let pt = NSPoint(x: xFor(p.time), y: yFor(p.rssi))
                if !started { path.move(to: pt); started = true } else { path.line(to: pt) }
            }
            NSColor.controlAccentColor.setStroke()
            path.lineWidth = 1.5
            path.lineJoinStyle = .round
            path.lineCapStyle = .round
            path.stroke()
        }

        // 角落标注
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let footer = "阈值 \(threshold) dBm · 近 60 秒" as NSString
        footer.draw(at: NSPoint(x: 4, y: h - 13), withAttributes: attrs)
    }
}
