import SwiftUI
import UIKit

enum Theme {
    static let cyan = Color(red: 0.13, green: 0.86, blue: 0.98)
    static let violet = Color(red: 0.58, green: 0.42, blue: 1.0)
    static let red = Color(red: 1.0, green: 0.30, blue: 0.36)
    static let amber = Color(red: 1.0, green: 0.71, blue: 0.20)
    static let green = Color(red: 0.20, green: 0.86, blue: 0.55)
    static let blue = Color(red: 0.30, green: 0.55, blue: 1.0)
    static let pink = Color(red: 1.0, green: 0.42, blue: 0.70)

    static let accentGradient = LinearGradient(colors: [cyan, violet], startPoint: .leading, endPoint: .trailing)

    static func dyn(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }

    static let bgTop = dyn(light: UIColor(red: 0.93, green: 0.95, blue: 1.0, alpha: 1), dark: UIColor(red: 0.02, green: 0.05, blue: 0.13, alpha: 1))
    static let bgMid = dyn(light: UIColor(red: 0.95, green: 0.94, blue: 1.0, alpha: 1), dark: UIColor(red: 0.04, green: 0.08, blue: 0.20, alpha: 1))
    static let bgBottom = dyn(light: UIColor(red: 0.98, green: 0.98, blue: 1.0, alpha: 1), dark: UIColor(red: 0.05, green: 0.03, blue: 0.14, alpha: 1))
    static let cardStroke = dyn(light: UIColor(white: 0, alpha: 0.06), dark: UIColor(white: 1, alpha: 0.10))
    static let subtle = dyn(light: UIColor(white: 0, alpha: 0.05), dark: UIColor(white: 1, alpha: 0.06))
    static let gridLine = dyn(light: UIColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 0.10), dark: UIColor(red: 0.3, green: 0.9, blue: 1.0, alpha: 0.08))

    static let palette: [Color] = [cyan, violet, pink, amber, green, blue, red,
                                   Color(red: 0.5, green: 0.9, blue: 0.3), Color(red: 0.9, green: 0.5, blue: 0.2),
                                   Color(red: 0.4, green: 0.7, blue: 0.9), Color(red: 0.8, green: 0.6, blue: 1.0), Color.gray]

    static func color(for index: Int) -> Color { palette[abs(index) % palette.count] }

    static func hex(_ s: String) -> Color? {
        var h = s.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        return Color(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }

    static func sentimentColor(_ s: String) -> Color {
        if s.contains("负") || s == "negative" { return red }
        if s.contains("正") || s == "positive" { return green }
        return Color.gray
    }

    static func priorityColor(_ p: String) -> Color {
        switch p.uppercased() {
        case "P0": return red
        case "P1": return amber
        case "P2": return cyan
        default: return Color.gray
        }
    }

    static func statusColor(_ s: String) -> Color {
        switch s {
        case "alert", "error", "down", "high", "critical", "exploding", "red": return red
        case "warning", "watch", "degraded", "medium", "notice", "rising", "amber", "expired": return amber
        case "ok", "normal", "healthy", "low", "stable", "success", "green", "valid": return green
        case "unconfigured", "dead", "none": return Color.gray
        default: return cyan
        }
    }

    static func platformIcon(_ p: String) -> String {
        if p.contains("微博") || p == "weibo" { return "w.circle.fill" }
        if p.contains("知乎") || p == "zhihu" { return "z.circle.fill" }
        if p.contains("小红书") || p == "xhs" { return "book.closed.circle.fill" }
        if p.contains("抖音") || p == "douyin" { return "music.note" }
        if p.contains("B站") || p == "bilibili" { return "play.tv.fill" }
        if p.contains("快手") || p == "kuaishou" { return "video.circle.fill" }
        if p.contains("贴吧") || p == "tieba" { return "bubble.left.and.bubble.right.fill" }
        if p.contains("头条") || p == "toutiao" { return "newspaper.fill" }
        if p.contains("微信") || p == "wechat" { return "message.circle.fill" }
        if p.contains("豆瓣") || p == "douban" { return "d.circle.fill" }
        if p.lowercased().contains("twitter") || p == "x" { return "x.circle.fill" }
        if p.contains("新闻") || p == "news" { return "globe.asia.australia.fill" }
        return "antenna.radiowaves.left.and.right"
    }
}

/// 深海军蓝渐变 + 雷达网格背景
struct RadarBackground: View {
    @Environment(\.colorScheme) private var scheme
    var animated = true
    @State private var spin = false

    var body: some View {
        ZStack {
            LinearGradient(colors: [Theme.bgTop, Theme.bgMid, Theme.bgBottom], startPoint: .top, endPoint: .bottom)
            GeometryReader { geo in
                let size = max(geo.size.width, geo.size.height) * 1.1
                ZStack {
                    ForEach(1..<6) { i in
                        Circle()
                            .stroke(Theme.gridLine, lineWidth: 1)
                            .frame(width: size * CGFloat(i) / 5, height: size * CGFloat(i) / 5)
                    }
                    Rectangle().fill(Theme.gridLine).frame(width: 1, height: size)
                    Rectangle().fill(Theme.gridLine).frame(width: size, height: 1)
                    if animated {
                        Circle()
                            .fill(AngularGradient(gradient: Gradient(colors: [Theme.cyan.opacity(scheme == .dark ? 0.14 : 0.08), .clear, .clear, .clear]), center: .center))
                            .frame(width: size, height: size)
                            .rotationEffect(.degrees(spin ? 360 : 0))
                            .animation(.linear(duration: 9).repeatForever(autoreverses: false), value: spin)
                    }
                }
                .position(x: geo.size.width * 0.85, y: geo.size.height * 0.12)
            }
            RadialGradient(colors: [Theme.violet.opacity(scheme == .dark ? 0.22 : 0.10), .clear], center: .bottomLeading, startRadius: 10, endRadius: 420)
            RadialGradient(colors: [Theme.cyan.opacity(scheme == .dark ? 0.16 : 0.08), .clear], center: .topTrailing, startRadius: 10, endRadius: 380)
        }
        .ignoresSafeArea()
        .onAppear { spin = true }
        .allowsHitTesting(false)
    }
}

struct GlassModifier: ViewModifier {
    var padding: CGFloat = 14
    var radius: CGFloat = 18
    var tint: Color? = nil
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: radius, style: .continuous).fill(.ultraThinMaterial)
                    if let t = tint {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(LinearGradient(colors: [t.opacity(0.16), t.opacity(0.03)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(LinearGradient(colors: [(tint ?? Color.white).opacity(0.35), Theme.cardStroke, Theme.cardStroke], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.12), radius: 10, x: 0, y: 6)
    }
}

extension View {
    func glass(padding: CGFloat = 14, radius: CGFloat = 18, tint: Color? = nil) -> some View {
        modifier(GlassModifier(padding: padding, radius: radius, tint: tint))
    }

    func radarPage() -> some View {
        self.background(RadarBackground())
            .scrollContentBackground(.hidden)
    }
}

struct Pill: View {
    let text: String
    var color: Color = Theme.cyan
    var icon: String? = nil
    var filled = false

    var body: some View {
        HStack(spacing: 4) {
            if let i = icon { Image(systemName: i).font(.system(size: 10, weight: .bold)) }
            Text(text).font(.system(size: 11, weight: .semibold)).lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .foregroundStyle(filled ? Color.white : color)
        .background(Capsule().fill(filled ? color : color.opacity(0.15)))
        .overlay(Capsule().stroke(color.opacity(filled ? 0 : 0.35), lineWidth: 0.5))
    }
}

struct SectionHeader: View {
    let title: String
    var icon: String = "sparkles"
    var trailing: String? = nil
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.accentGradient)
            Text(title).font(.system(size: 15, weight: .bold))
            Spacer()
            if let t = trailing { Text(t).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct StatTile: View {
    let title: String
    let value: String
    var icon: String = "chart.bar.fill"
    var color: Color = Theme.cyan
    var sub: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 12, weight: .bold)).foregroundStyle(color)
                Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(value).font(.system(size: 22, weight: .bold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
            if let s = sub { Text(s).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
        }
        .glass(padding: 12, radius: 16, tint: color)
    }
}

struct StatusDot: View {
    let color: Color
    var pulse = false
    @State private var anim = false
    var body: some View {
        ZStack {
            if pulse {
                Circle().fill(color.opacity(0.35)).frame(width: 16, height: 16)
                    .scaleEffect(anim ? 1.4 : 0.6).opacity(anim ? 0 : 1)
                    .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false), value: anim)
            }
            Circle().fill(color).frame(width: 8, height: 8).shadow(color: color, radius: 4)
        }
        .frame(width: 16, height: 16)
        .onAppear { anim = true }
    }
}

struct PriorityBar: View {
    let p0: Int, p1: Int, p2: Int, p3: Int
    var body: some View {
        let total = max(1, p0 + p1 + p2 + p3)
        GeometryReader { g in
            HStack(spacing: 1) {
                seg(p0, total, g.size.width, Theme.red)
                seg(p1, total, g.size.width, Theme.amber)
                seg(p2, total, g.size.width, Theme.cyan)
                seg(p3, total, g.size.width, Color.gray.opacity(0.5))
            }
        }
        .frame(height: 6)
        .clipShape(Capsule())
        .background(Capsule().fill(Theme.subtle))
    }

    @ViewBuilder
    private func seg(_ v: Int, _ total: Int, _ w: CGFloat, _ c: Color) -> some View {
        if v > 0 { Rectangle().fill(c).frame(width: max(2, w * CGFloat(v) / CGFloat(total))) }
    }
}

struct SentimentBar: View {
    let pos: Double, neu: Double, neg: Double
    var body: some View {
        let total = max(1, pos + neu + neg)
        GeometryReader { g in
            HStack(spacing: 1) {
                Rectangle().fill(Theme.green).frame(width: g.size.width * pos / total)
                Rectangle().fill(Color.gray.opacity(0.45)).frame(width: g.size.width * neu / total)
                Rectangle().fill(Theme.red).frame(width: g.size.width * neg / total)
            }
        }
        .frame(height: 6)
        .clipShape(Capsule())
        .background(Capsule().fill(Theme.subtle))
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var color: Color? = nil
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(color.map { AnyShapeStyle($0) } ?? AnyShapeStyle(Theme.accentGradient))
            )
            .shadow(color: (color ?? Theme.cyan).opacity(0.35), radius: 10, y: 4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.25), value: configuration.isPressed)
    }
}

struct GhostButtonStyle: ButtonStyle {
    var color: Color = Theme.cyan
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(color)
            .padding(.vertical, 8)
            .padding(.horizontal, 12)
            .background(Capsule().fill(color.opacity(configuration.isPressed ? 0.25 : 0.12)))
            .overlay(Capsule().stroke(color.opacity(0.3), lineWidth: 0.5))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
    }
}
