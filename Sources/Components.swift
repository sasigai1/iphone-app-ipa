import SwiftUI
import UIKit
import CryptoKit
import UniformTypeIdentifiers

extension Color {
    /// Monochrome palette: ink on paper (inverts in dark mode).
    static let brand = Color(uiColor: .label)
    static let brand2 = Color(uiColor: .secondaryLabel)
    static let onBrand = Color(uiColor: .systemBackground)
    static let cardBG = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.11, alpha: 1) : .white })
    static let pageBG = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .black : UIColor(white: 0.965, alpha: 1) })
    static let hairline = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.12) : UIColor(white: 0, alpha: 0.08) })
}

extension LinearGradient {
    /// Fixed dark "ink" gradient for hero cards that always carry white text.
    static let brand = LinearGradient(colors: [Color(white: 0.20), Color(white: 0.03)], startPoint: .topLeading, endPoint: .bottomTrailing)
}

// MARK: - Image cache

final class ImageCache {
    static let shared = ImageCache()
    private let mem = NSCache<NSString, UIImage>()
    private var dir: URL {
        let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("covers")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    private func file(_ url: String) -> URL {
        let name = Insecure.MD5.hash(data: Data(url.utf8)).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(name)
    }
    func cached(_ url: String) -> UIImage? {
        if let i = mem.object(forKey: url as NSString) { return i }
        if let d = try? Data(contentsOf: file(url)), let i = UIImage(data: d) { mem.setObject(i, forKey: url as NSString); return i }
        return nil
    }
    func load(_ url: String) async -> UIImage? {
        if let i = cached(url) { return i }
        guard let d = try? await Net.shared.fetchData(url), let i = UIImage(data: d) else { return nil }
        mem.setObject(i, forKey: url as NSString)
        try? d.write(to: file(url))
        return i
    }
}

struct CoverView: View {
    let url: String
    let title: String
    var author: String = ""
    var corner: CGFloat = 8
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let img = image {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    placeholder(geo.size)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).stroke(Color.black.opacity(0.06), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.14), radius: 5, x: 0, y: 3)
        .task(id: url) {
            guard !url.isEmpty else { image = nil; return }
            if let c = ImageCache.shared.cached(url) { image = c; return }
            image = await ImageCache.shared.load(url)
        }
    }

    private func placeholder(_ size: CGSize) -> some View {
        let palettes: [[Color]] = [
            [Color(white: 0.16), Color(white: 0.04)],
            [Color(white: 0.30), Color(white: 0.12)],
            [Color(white: 0.42), Color(white: 0.22)],
            [Color(white: 0.24), Color(white: 0.08)],
            [Color(white: 0.36), Color(white: 0.18)],
            [Color(white: 0.12), Color(white: 0.02)],
        ]
        let idx = abs(title.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }) % palettes.count
        return ZStack {
            LinearGradient(colors: palettes[idx], startPoint: .top, endPoint: .bottom)
            Rectangle().fill(Color.white.opacity(0.12)).frame(width: max(2, size.width * 0.04)).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, size.width * 0.08)
            VStack(spacing: size.height * 0.04) {
                Text(title)
                    .font(.system(size: max(10, size.width * 0.15), weight: .bold, design: .serif))
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .minimumScaleFactor(0.6)
                if !author.isEmpty {
                    Text(author)
                        .font(.system(size: max(8, size.width * 0.085)))
                        .foregroundColor(.white.opacity(0.8))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, size.width * 0.14)
        }
    }
}

struct TagChip: View {
    let text: String
    var color: Color = .brand
    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .overlay(Capsule().stroke(color.opacity(0.35), lineWidth: 0.5))
            .foregroundColor(color.opacity(0.85))
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, width: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > maxW, x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
            width = max(width, x)
        }
        return CGSize(width: min(width, maxW), height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
    }
}

struct SearchBookRow: View {
    let book: SearchBook
    var sourcesCount: Int = 1
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            CoverView(url: book.coverUrl, title: book.name, author: book.author, corner: 6)
                .frame(width: 66)
            VStack(alignment: .leading, spacing: 5) {
                Text(book.name).font(.headline).lineLimit(1)
                HStack(spacing: 6) {
                    if !book.author.isEmpty {
                        Label(book.author, systemImage: "person").labelStyle(.titleOnly)
                            .font(.subheadline).foregroundColor(.secondary).lineLimit(1)
                    }
                    if !book.wordCount.isEmpty { Text("· \(book.wordCount)").font(.caption).foregroundColor(.secondary).lineLimit(1) }
                }
                if !book.kind.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(Array(book.kind.split(separator: ",").prefix(3).enumerated()), id: \.offset) { _, k in
                            TagChip(text: String(k).trimmed)
                        }
                    }
                }
                if !book.intro.isEmpty {
                    Text(book.intro.replacingOccurrences(of: "\n", with: " ")).font(.caption).foregroundColor(.secondary).lineLimit(2)
                } else if !book.latestChapter.isEmpty {
                    Text("最新：\(book.latestChapter)").font(.caption).foregroundColor(.secondary).lineLimit(1)
                }
                HStack(spacing: 4) {
                    Image(systemName: "dot.radiowaves.left.and.right").font(.caption2)
                    Text(sourcesCount > 1 ? "\(book.originName) 等 \(sourcesCount) 个来源" : book.originName).font(.caption2)
                }
                .foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String
    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().stroke(Color.hairline, lineWidth: 1).frame(width: 110, height: 110)
                Image(systemName: icon).font(.system(size: 40, weight: .ultraLight)).foregroundColor(.brand)
            }
            Text(title).font(.system(.title3, design: .serif).weight(.semibold))
            Text(message).font(.subheadline).foregroundColor(.secondary).multilineTextAlignment(.center).padding(.horizontal, 40)
        }
    }
}

struct BrandButtonStyle: ButtonStyle {
    var filled = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 18).padding(.vertical, 11)
            .frame(maxWidth: .infinity)
            .background {
                if filled { Capsule().fill(Color.brand) }
                else { Capsule().stroke(Color.brand, lineWidth: 1) }
            }
            .foregroundColor(filled ? .onBrand : .brand)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

func formatDuration(_ seconds: Int) -> String {
    let m = seconds / 60
    if m < 60 { return "\(m) 分钟" }
    let h = Double(seconds) / 3600
    return String(format: "%.1f 小时", h)
}

func relativeTime(_ d: Date) -> String {
    if d == .distantPast { return "从未" }
    let f = RelativeDateTimeFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.unitsStyle = .short
    return f.localizedString(for: d, relativeTo: Date())
}

struct Toast: ViewModifier {
    @Binding var text: String?
    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let t = text {
                Text(t)
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .shadow(radius: 8)
                    .padding(.bottom, 90)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { withAnimation { text = nil } }
                    }
            }
        }
        .animation(.spring(response: 0.35), value: text)
    }
}

extension View {
    func toast(_ text: Binding<String?>) -> some View { modifier(Toast(text: text)) }
}

// MARK: - Document picker (UIKit, avoids SwiftUI .fileImporter conflicts)

final class DocPicker: NSObject, UIDocumentPickerDelegate {
    static let shared = DocPicker()
    private var handler: (@MainActor ([URL]) -> Void)?

    static func present(types: [UTType], multiple: Bool = true, _ done: @escaping @MainActor ([URL]) -> Void) {
        shared.handler = done
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        vc.allowsMultipleSelection = multiple
        vc.delegate = shared
        DispatchQueue.main.async {
            guard var top = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first?.rootViewController else { return }
            while let p = top.presentedViewController { top = p }
            top.present(vc, animated: true)
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let h = handler; handler = nil
        Task { @MainActor in h?(urls) }
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { handler = nil }
}

enum TextDecode {
    static func string(_ d: Data) -> String? {
        var s = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .utf16) ?? String(data: d, encoding: Net.gb18030)
        if s?.hasPrefix("\u{FEFF}") == true { s?.removeFirst() }
        return s
    }
}
