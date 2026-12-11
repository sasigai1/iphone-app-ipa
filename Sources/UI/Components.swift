import SwiftUI
import SafariServices
import UIKit

// MARK: - 顶层呈现（Safari / 分享）

enum Presenter {
    static func top() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap { $0.windows }.first { $0.isKeyWindow } ?? scenes.first?.windows.first
        var vc = window?.rootViewController
        while let p = vc?.presentedViewController { vc = p }
        return vc
    }

    static func open(_ raw: String) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("//") { s = "https:" + s }
        guard let u = URL(string: s) ?? URL(string: s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""),
              let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            Toast.show("链接无效")
            return
        }
        let vc = SFSafariViewController(url: u)
        vc.preferredControlTintColor = UIColor(Theme.cyan)
        vc.dismissButtonStyle = .close
        top()?.present(vc, animated: true)
    }

    static func share(_ items: [Any]) {
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let pop = vc.popoverPresentationController, let v = top()?.view {
            pop.sourceView = v
            pop.sourceRect = CGRect(x: v.bounds.midX, y: v.bounds.midY, width: 1, height: 1)
        }
        top()?.present(vc, animated: true)
    }
}

// MARK: - Toast

final class Toast: ObservableObject {
    static let shared = Toast()
    @Published var message: String?
    @Published var isError = false
    private var work: DispatchWorkItem?

    static func show(_ msg: String, error: Bool = false) {
        DispatchQueue.main.async {
            shared.work?.cancel()
            withAnimation(.spring(response: 0.35)) {
                shared.message = msg
                shared.isError = error
            }
            if error { Haptics.error() }
            let w = DispatchWorkItem {
                withAnimation(.easeOut) { shared.message = nil }
            }
            shared.work = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: w)
        }
    }

    static func error(_ e: Error) {
        if e is CancellationError { return }
        show(e.localizedDescription, error: true)
    }
}

struct ToastOverlay: View {
    @ObservedObject var toast = Toast.shared
    var body: some View {
        VStack {
            if let m = toast.message {
                HStack(spacing: 8) {
                    Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(toast.isError ? Theme.red : Theme.green)
                    Text(m).font(.subheadline.weight(.medium)).lineLimit(3)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(Capsule().fill(.regularMaterial))
                .overlay(Capsule().stroke(Theme.cardStroke))
                .shadow(color: .black.opacity(0.2), radius: 12, y: 6)
                .padding(.top, 6)
                .transition(.move(edge: .top).combined(with: .opacity))
                .onTapGesture { toast.message = nil }
            }
            Spacer()
        }
        .padding(.horizontal)
        .allowsHitTesting(toast.message != nil)
    }
}

// MARK: - 状态视图

struct Shimmer: ViewModifier {
    @State private var phase: CGFloat = -1
    func body(content: Content) -> some View {
        content
            .overlay(
                GeometryReader { g in
                    LinearGradient(colors: [.clear, Color.white.opacity(0.18), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: g.size.width * 0.6)
                        .offset(x: phase * g.size.width * 1.6)
                }
                .clipped()
            )
            .onAppear {
                withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) { phase = 1 }
            }
    }
}

struct SkeletonBlock: View {
    var height: CGFloat = 14
    var width: CGFloat? = nil
    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Theme.subtle)
            .frame(width: width, height: height)
            .modifier(Shimmer())
    }
}

struct SkeletonCard: View {
    var lines = 3
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SkeletonBlock(height: 16, width: 140)
            ForEach(0..<lines, id: \.self) { i in
                SkeletonBlock(height: 12, width: i == lines - 1 ? 180 : nil)
            }
        }
        .glass()
    }
}

struct SkeletonList: View {
    var count = 4
    var body: some View {
        VStack(spacing: 14) {
            ForEach(0..<count, id: \.self) { _ in SkeletonCard() }
        }
    }
}

struct EmptyState: View {
    var icon: String = "tray"
    var title: String = "暂无数据"
    var message: String? = nil
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(Theme.accentGradient)
            Text(title).font(.headline)
            if let m = message {
                Text(m).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .glass()
    }
}

struct ErrorState: View {
    let message: String
    var retry: (() -> Void)? = nil
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.red)
            Text("加载失败").font(.headline)
            Text(message).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let r = retry {
                Button { Haptics.tap(); r() } label: { Label("重试", systemImage: "arrow.clockwise") }
                    .buttonStyle(GhostButtonStyle())
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .glass(tint: Theme.red)
    }
}

// MARK: - 远程数据页

@MainActor
final class RemoteModel: ObservableObject {
    @Published var data: JSON?
    @Published var error: String?
    @Published var loading = false
    var fetch: () async throws -> JSON

    init(fetch: @escaping () async throws -> JSON) { self.fetch = fetch }

    func load() async {
        loading = true
        defer { loading = false }
        do {
            let d = try await fetch()
            withAnimation(.easeInOut(duration: 0.25)) {
                data = d
                error = nil
            }
        } catch is CancellationError {
        } catch {
            if (error as? URLError)?.code == .cancelled { return }
            self.error = error.localizedDescription
        }
    }
}

/// 通用：滚动页 + 下拉刷新 + 骨架屏 + 错误态
struct RemotePage<Content: View>: View {
    let title: String
    @StateObject private var model: RemoteModel
    let content: (JSON, @escaping () -> Void) -> Content
    var inline: Bool
    var reloadToken: Int
    let fetch: () async throws -> JSON

    init(_ title: String, inline: Bool = false, reloadToken: Int = 0, fetch: @escaping () async throws -> JSON, @ViewBuilder content: @escaping (JSON, @escaping () -> Void) -> Content) {
        self.title = title
        self.fetch = fetch
        self.inline = inline
        self.reloadToken = reloadToken
        _model = StateObject(wrappedValue: RemoteModel(fetch: fetch))
        self.content = content
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if let d = model.data {
                    content(d, { Task { await model.load() } })
                } else if let e = model.error {
                    ErrorState(message: e) { Task { await model.load() } }
                } else {
                    SkeletonList()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .refreshable { Haptics.tap(); await model.load() }
        .background(RadarBackground())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(inline ? .inline : .large)
        .task { if model.data == nil { await model.load() } }
        .onChange(of: reloadToken) { _ in model.fetch = fetch; Task { await model.load() } }
    }
}

/// 嵌入式加载块（用于详情页分区）
struct RemoteSection<Content: View>: View {
    @StateObject private var model: RemoteModel
    let content: (JSON, @escaping () -> Void) -> Content
    let key: String
    let fetch: () async throws -> JSON

    init(key: String, fetch: @escaping () async throws -> JSON, @ViewBuilder content: @escaping (JSON, @escaping () -> Void) -> Content) {
        self.key = key
        self.fetch = fetch
        _model = StateObject(wrappedValue: RemoteModel(fetch: fetch))
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let d = model.data {
                content(d, { Task { await model.load() } })
            } else if let e = model.error {
                ErrorState(message: e) { Task { await model.load() } }
            } else {
                SkeletonList(count: 3)
            }
        }
        .task(id: key) { model.fetch = fetch; await model.load() }
    }
}

// MARK: - 布局

struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, lineH: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > maxW && x > 0 {
                x = 0; y += lineH + spacing; lineH = 0
            }
            x += s.width + spacing
            widest = max(widest, x)
            lineH = max(lineH, s.height)
        }
        return CGSize(width: min(maxW, widest), height: y + lineH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > bounds.maxX && x > bounds.minX {
                x = bounds.minX; y += lineH + spacing; lineH = 0
            }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            lineH = max(lineH, s.height)
        }
    }
}

struct ChipPicker: View {
    let items: [(String, String)]
    @Binding var selection: String
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(items, id: \.0) { item in
                        let on = selection == item.0
                        Button {
                            Haptics.select()
                            withAnimation(.spring(response: 0.3)) { selection = item.0 }
                        } label: {
                            Text(item.1)
                                .font(.system(size: 13, weight: on ? .bold : .medium))
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .foregroundStyle(on ? Color.white : Color.primary)
                                .background(
                                    Capsule().fill(on ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(.ultraThinMaterial))
                                )
                                .overlay(Capsule().stroke(Theme.cardStroke))
                        }
                        .buttonStyle(.plain)
                        .id(item.0)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
            }
            .onChange(of: selection) { v in withAnimation { proxy.scrollTo(v, anchor: .center) } }
        }
    }
}

struct KVRow: View {
    let k: String
    let v: String
    var color: Color? = nil
    var body: some View {
        HStack(alignment: .top) {
            Text(k).font(.subheadline).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(v).font(.subheadline.weight(.medium)).multilineTextAlignment(.trailing)
                .foregroundStyle(color ?? Color.primary)
                .textSelection(.enabled)
        }
    }
}

/// 未知结构兜底展示（深层对象）
struct JSONTree: View {
    let json: JSON
    var depth = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch json {
            case .object(let o):
                ForEach(o.keys.sorted(), id: \.self) { k in
                    let v = o[k] ?? .null
                    if v.isObject || v.isArray {
                        DisclosureGroup {
                            AnyView(JSONTree(json: v, depth: depth + 1).padding(.leading, 6))
                        } label: {
                            Text(k).font(.caption.weight(.semibold)).foregroundStyle(Theme.cyan)
                        }
                    } else {
                        KVRow(k: k, v: v.str("—"))
                    }
                }
            case .array(let a):
                ForEach(Array(a.prefix(50).enumerated()), id: \.offset) { i, v in
                    if v.isObject || v.isArray {
                        DisclosureGroup {
                            AnyView(JSONTree(json: v, depth: depth + 1).padding(.leading, 6))
                        } label: { Text("#\(i + 1)").font(.caption.weight(.semibold)).foregroundStyle(Theme.violet) }
                    } else {
                        Text("• " + v.str("—")).font(.subheadline)
                    }
                }
            default:
                Text(json.str("—")).font(.subheadline)
            }
        }
        .tint(Theme.cyan)
    }
}

// MARK: - 输入弹窗

struct TextPromptModifier: ViewModifier {
    @Binding var isPresented: Bool
    let title: String
    var message: String = ""
    var placeholder: String = ""
    var secure = false
    let onSubmit: (String) -> Void
    @State private var text = ""

    func body(content: Content) -> some View {
        content.alert(title, isPresented: $isPresented) {
            if secure {
                SecureField(placeholder, text: $text)
            } else {
                TextField(placeholder, text: $text)
            }
            Button("取消", role: .cancel) { text = "" }
            Button("确定") {
                let t = text
                text = ""
                onSubmit(t)
            }
        } message: {
            Text(message)
        }
    }
}

extension View {
    func textPrompt(_ title: String, isPresented: Binding<Bool>, message: String = "", placeholder: String = "", secure: Bool = false, onSubmit: @escaping (String) -> Void) -> some View {
        modifier(TextPromptModifier(isPresented: isPresented, title: title, message: message, placeholder: placeholder, secure: secure, onSubmit: onSubmit))
    }
}

/// 执行异步操作并提示
@MainActor
func perform(_ success: String? = nil, _ op: @escaping () async throws -> Void, then: (() -> Void)? = nil) {
    Task {
        do {
            try await op()
            if let s = success { Haptics.success(); Toast.show(s) }
            then?()
        } catch {
            Toast.error(error)
        }
    }
}

struct LiveBanner: View {
    @EnvironmentObject var app: AppState
    var body: some View {
        VStack {
            if let b = app.banner {
                HStack(spacing: 10) {
                    StatusDot(color: b.color, pulse: true)
                    Text(b.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                .glass(padding: 12, radius: 16, tint: b.color)
                .padding(.horizontal)
                .transition(.move(edge: .top).combined(with: .opacity))
                .onTapGesture {
                    if b.type == "alert" { app.selectedTab = 2 }
                    withAnimation { app.banner = nil }
                }
                .task(id: b.id) {
                    try? await Task.sleep(nanoseconds: 4_500_000_000)
                    withAnimation { if app.banner?.id == b.id { app.banner = nil } }
                }
            }
            Spacer()
        }
        .animation(.spring(response: 0.4), value: app.banner?.id)
    }
}

/// 自动换行容器
struct Flow<Content: View>: View {
    var spacing: CGFloat = 6
    @ViewBuilder var content: Content
    var body: some View {
        let layout = FlowLayout(spacing: spacing)
        layout { content }
    }
}
