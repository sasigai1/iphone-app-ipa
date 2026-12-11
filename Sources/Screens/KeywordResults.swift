import SwiftUI

func resultID(_ r: JSON) -> String { r["id"].str(r["_id"].str(r["url"].str())) }

func engagement(_ r: JSON) -> Double { r["likes"].num + r["comments"].num + r["shares"].num }

func resultTime(_ r: JSON) -> Date? {
    r["created_time"].date ?? r["_firstSeenAt"].date ?? r["searched_at"].date
}

struct ResultsSection: View {
    let slug: String
    let reloadKey: Int
    @State private var data: JSON?
    @State private var trends: JSON = .null
    @State private var error: String?
    @State private var date = ""
    @State private var byPublish = false
    @State private var platform = "全部"
    @State private var sentiment = "全部"
    @State private var priority = "全部"
    @State private var sort = "priority"
    @State private var query = ""
    @State private var limit = 40
    @State private var commentsFor: IdentJSON?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            filters
            if let d = data {
                let items = filtered(d["results"].array)
                HStack {
                    Text("共 \(d["results"].array.count) 条 · 筛选后 \(items.count) 条").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }
                if items.isEmpty {
                    EmptyState(icon: "doc.text.magnifyingglass", title: "没有结果", message: d["results"].array.isEmpty ? "该日期还没有采集数据，点右上角刷新开始采集" : "调整筛选条件试试")
                }
                ForEach(items.prefix(limit), id: \.self) { r in
                    ResultRow(r: r, slug: slug, trend: trends[resultID(r)], onComments: { commentsFor = IdentJSON(json: r) })
                }
                if items.count > limit {
                    Button { withAnimation { limit += 40 } } label: { Text("加载更多（剩余 \(items.count - limit) 条）").frame(maxWidth: .infinity) }
                        .buttonStyle(GhostButtonStyle())
                }
            } else if let e = error {
                ErrorState(message: e) { Task { await load() } }
            } else {
                SkeletonList()
            }
        }
        .task(id: "\(slug)-\(date)-\(byPublish)-\(reloadKey)") { await load() }
        .sheet(item: $commentsFor) { item in
            CommentsSheet(slug: slug, result: item.json)
        }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("在结果中搜索", text: $query).textInputAutocapitalization(.never)
                if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) } }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.subtle))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Menu {
                        Button("最新") { date = "" }
                        Button("全部日期") { date = "all" }
                        ForEach(data?["dates"].strings ?? [], id: \.self) { d in Button(d) { date = d } }
                    } label: { filterLabel("calendar", date.isEmpty ? (data?["date"].str("最新") ?? "最新") : (date == "all" ? "全部" : date)) }
                    Menu {
                        ForEach(["全部"] + platforms, id: \.self) { p in Button(p) { platform = p } }
                    } label: { filterLabel("square.stack.3d.up", platform) }
                    Menu {
                        ForEach(["全部", "正面", "中性", "负面"], id: \.self) { s in
                            Button(s) {
                                sentiment = s
                                if s == "负面" { signal(["type": "filter_negative"]) }
                            }
                        }
                    } label: { filterLabel("face.smiling", sentiment) }
                    Menu {
                        ForEach(["全部", "P0", "P1", "P2", "P3"], id: \.self) { p in Button(p) { priority = p } }
                    } label: { filterLabel("flag.fill", priority) }
                    Menu {
                        Picker("排序", selection: $sort) {
                            Text("优先级").tag("priority")
                            Text("最新").tag("time")
                            Text("互动量").tag("engagement")
                            Text("点赞").tag("likes")
                        }
                    } label: { filterLabel("arrow.up.arrow.down", sortName) }
                    Button { byPublish.toggle(); Haptics.select() } label: {
                        filterLabel(byPublish ? "checkmark.square.fill" : "square", "按发布日")
                    }
                    .buttonStyle(.plain)
                }
            }
            .onChange(of: sort) { v in signal(["type": "sort_change", "sortField": v]) }
        }
    }

    private var sortName: String {
        switch sort { case "time": return "最新"; case "engagement": return "互动"; case "likes": return "点赞"; default: return "优先级" }
    }

    private var platforms: [String] {
        let all = data?["results"].array.map { $0["platform"].str("未知") } ?? []
        var seen: [String: Int] = [:]
        for p in all { seen[p, default: 0] += 1 }
        return seen.sorted { $0.value > $1.value }.map { $0.key }
    }

    private func filterLabel(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.caption2)
            Text(text).font(.caption.weight(.semibold))
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Capsule().fill(.ultraThinMaterial))
        .overlay(Capsule().stroke(Theme.cardStroke))
        .foregroundStyle(Color.primary)
    }

    private func filtered(_ list: [JSON]) -> [JSON] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let f = list.filter { r in
            if platform != "全部" && r["platform"].str("未知") != platform { return false }
            if priority != "全部" && r["priority"].str("P2") != priority { return false }
            if sentiment != "全部" {
                let s = r["sentiment"].str("中性")
                if sentiment == "正面" && !s.contains("正") { return false }
                if sentiment == "负面" && !s.contains("负") { return false }
                if sentiment == "中性" && (s.contains("正") || s.contains("负")) { return false }
            }
            if !q.isEmpty {
                let text = r["title"].str() + r["content"].str() + r["author"].str()
                if !text.localizedCaseInsensitiveContains(q) { return false }
            }
            return true
        }
        return f.sorted { a, b in
            switch sort {
            case "time": return (resultTime(a) ?? .distantPast) > (resultTime(b) ?? .distantPast)
            case "engagement": return engagement(a) > engagement(b)
            case "likes": return a["likes"].num > b["likes"].num
            default:
                let pa = a["priority"].str("P2"), pb = b["priority"].str("P2")
                if pa != pb { return pa < pb }
                return a["priority_score"].num > b["priority_score"].num
            }
        }
    }

    private func signal(_ body: [String: Any]) {
        Task { _ = try? await API.shared.post("/api/keywords/\(slug)/user-signal", body) }
    }

    private func load() async {
        do {
            var q: [String: String] = [:]
            if !date.isEmpty { q["date"] = date }
            if byPublish { q["byPublish"] = "1" }
            let r = try await API.shared.get("/api/results/\(slug)", q)
            withAnimation { data = r; error = nil }
            limit = 40
            if let t = try? await API.shared.get("/api/keywords/\(slug)/result-trends") { trends = t["trends"] }
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct ResultRow: View {
    let r: JSON
    let slug: String
    var trend: JSON = .null
    var onComments: (() -> Void)? = nil
    @State private var sentimentOverride: String?
    @State private var marked: String?
    @State private var expanded = false

    var body: some View {
        let pri = r["priority"].str("P2")
        let sent = sentimentOverride ?? r["sentiment"].str("中性")
        let pc = Theme.priorityColor(pri)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: Theme.platformIcon(r["platform"].str())).foregroundStyle(Theme.cyan).font(.caption)
                Text(r["platform"].str("未知")).font(.caption.weight(.semibold))
                Pill(text: pri, color: pc, filled: pri == "P0")
                Menu {
                    Section("情感校准") {
                        ForEach(["正面", "中性", "负面"], id: \.self) { s in
                            Button { correct(to: s) } label: { Label(s, systemImage: s == sent ? "checkmark" : "circle") }
                        }
                    }
                } label: { Pill(text: sent, color: Theme.sentimentColor(sent), icon: "hand.tap") }
                if r["msg_type"].exists { Pill(text: r["msg_type"].str(), color: Theme.violet) }
                if trend["trend"].exists && trend["trend"].str() != "stable" {
                    Pill(text: trendText(trend["trend"].str()), color: Theme.statusColor(trend["trend"].str()), icon: "arrow.up.right")
                }
                if let m = marked ?? r["_userMarked"].string {
                    Pill(text: m == "important" ? "重要" : "已处理", color: m == "important" ? Theme.amber : Theme.green)
                }
                Spacer(minLength: 0)
            }
            if r["title"].exists {
                Text(r["title"].str()).font(.system(size: 15, weight: .semibold)).lineLimit(expanded ? nil : 2)
            }
            if r["content"].exists && r["content"].str() != r["title"].str() {
                Text(r["content"].str()).font(.footnote).foregroundStyle(.secondary).lineLimit(expanded ? nil : 3)
            }
            if expanded && !r["priority_reasons"].strings.isEmpty {
                Flow { ForEach(r["priority_reasons"].strings, id: \.self) { Pill(text: $0, color: .gray) } }
            }
            HStack(spacing: 12) {
                if r["author"].exists { Label(r["author"].str(), systemImage: "person.fill").lineLimit(1) }
                Label(Fmt.number(r["likes"]), systemImage: "heart")
                Label(Fmt.number(r["comments"]), systemImage: "bubble.right")
                Label(Fmt.number(r["shares"]), systemImage: "arrowshape.turn.up.right")
                Spacer()
                Text(Fmt.relative(resultTime(r)))
            }
            .font(.caption2).foregroundStyle(.secondary)
        }
        .glass(padding: 12, radius: 16, tint: pri == "P0" ? Theme.red : (sent.contains("负") ? Theme.red.opacity(0.5) : nil))
        .contentShape(Rectangle())
        .onTapGesture { open() }
        .contextMenu {
            Button { open() } label: { Label("打开原文", systemImage: "safari") }
            Button { withAnimation { expanded.toggle() } } label: { Label(expanded ? "收起" : "展开全文与判定理由", systemImage: "text.alignleft") }
            Menu {
                ForEach(["正面", "中性", "负面"], id: \.self) { s in Button(s) { correct(to: s) } }
            } label: { Label("情感校准", systemImage: "face.smiling") }
            Button { mark("mark_important", "important") } label: { Label("标记为重要", systemImage: "star.fill") }
            Button { mark("mark_handled", "handled") } label: { Label("标记已处理", systemImage: "checkmark.seal") }
            if let c = onComments {
                Button { c() } label: { Label("评论分析", systemImage: "text.bubble") }
            }
            Button { track() } label: { Label("加入内容追踪", systemImage: "scope") }
            Divider()
            Button { UIPasteboard.general.string = r["url"].str(); Toast.show("链接已复制") } label: { Label("复制链接", systemImage: "doc.on.doc") }
            Button { Presenter.share([r["title"].str(r["content"].str()) + "\n" + r["url"].str()]) } label: { Label("分享", systemImage: "square.and.arrow.up") }
        }
    }

    private func trendText(_ t: String) -> String {
        switch t { case "exploding": return "爆发"; case "rising": return "上升"; case "declining": return "回落"; default: return t }
    }

    private func open() {
        guard r["url"].exists else { Toast.show("该条没有原文链接"); return }
        Haptics.tap()
        Presenter.open(r["url"].str())
        Task { _ = try? await API.shared.post("/api/keywords/\(slug)/user-signal", ["type": "view_detail", "resultId": resultID(r), "platform": r["platform"].str()]) }
    }

    private func correct(to s: String) {
        let original = r["sentiment"].str("中性")
        withAnimation { sentimentOverride = s }
        perform("已校准为「\(s)」，系统将学习该判定", {
            try await API.shared.post("/api/learning/sentiment-correct", [
                "resultId": resultID(r), "slug": slug, "originalSentiment": original, "correctedSentiment": s,
                "title": r["title"].str(), "content": String(r["content"].str().prefix(200))
            ])
        })
    }

    private func mark(_ type: String, _ tag: String) {
        withAnimation { marked = tag }
        perform(tag == "important" ? "已标记为重要" : "已标记处理", {
            try await API.shared.post("/api/keywords/\(slug)/user-signal", ["type": type, "resultId": resultID(r)])
        })
    }

    private func track() {
        perform("已加入内容追踪", {
            try await API.shared.post("/api/tracking/content", [
                "url": r["url"].str(), "platform": r["platform"].str(), "postId": r["id"].str(),
                "title": r["title"].str(r["content"].str()), "author": r["author"].str(), "fromSlug": slug
            ])
        })
    }
}

struct CommentsSheet: View {
    @Environment(\.dismiss) var dismiss
    let slug: String
    let result: JSON
    @State private var data: JSON?
    @State private var error: String?
    @State private var fetching = false

    var rid: String { result["id"].str() }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(result["title"].str(result["content"].str())).font(.headline).lineLimit(3)
                    if rid.isEmpty || rid.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) == nil {
                        EmptyState(icon: "exclamationmark.bubble", title: "该条内容不支持评论采集", message: "缺少有效的帖子 ID")
                    } else if let d = data {
                        content(d)
                    } else if let e = error {
                        ErrorState(message: e) { Task { await load() } }
                    } else {
                        SkeletonList(count: 2)
                    }
                }
                .padding()
            }
            .background(RadarBackground())
            .navigationTitle("评论分析")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .task { await load() }
        }
    }

    @ViewBuilder
    private func content(_ d: JSON) -> some View {
        if !d["exists"].bool || fetching {
            VStack(spacing: 12) {
                if fetching {
                    ProgressView("正在采集评论（最长约 1 分钟）…")
                } else {
                    Text("尚未采集该内容的评论").font(.subheadline)
                    Button { Task { await fetch() } } label: { Label("开始采集评论", systemImage: "arrow.down.circle.fill") }
                        .buttonStyle(PrimaryButtonStyle())
                }
            }
            .glass()
        } else {
            let sm = d["summary"]
            if d["error"].exists {
                Label(d["error"].str(), systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Theme.amber).glass()
            }
            HStack(spacing: 12) {
                StatTile(title: "评论数", value: "\(sm["total"].int > 0 ? sm["total"].int : d["comments"].array.count)", icon: "text.bubble.fill")
                StatTile(title: "正面占比", value: "\(sm["sentimentPercent"]["positive"].int)%", icon: "face.smiling", color: Theme.green)
                StatTile(title: "负面占比", value: "\(sm["sentimentPercent"]["negative"].int)%", icon: "hand.thumbsdown.fill", color: Theme.red)
            }
            if !sm["keywords"].array.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SectionHeader(title: "评论关键词", icon: "number")
                    Flow {
                        ForEach(Array(sm["keywords"].array.prefix(30).enumerated()), id: \.offset) { _, k in
                            Pill(text: k.string ?? "\(k["word"].str(k["keyword"].str())) \(k["count"].int)", color: Theme.violet)
                        }
                    }
                }
                .glass()
            }
            let hot = sm["hotComments"].array.isEmpty ? Array(d["comments"].array.prefix(50)) : sm["hotComments"].array
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: sm["hotComments"].array.isEmpty ? "评论" : "热门评论", icon: "flame.fill", trailing: "采集于 \(Fmt.time(d["fetchedAt"]))")
                ForEach(Array(hot.enumerated()), id: \.offset) { _, c in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(c["author"].str("匿名")).font(.caption.weight(.semibold))
                            if c["sentiment"].exists { Pill(text: c["sentiment"].str(), color: Theme.sentimentColor(c["sentiment"].str())) }
                            Spacer()
                            Label(Fmt.number(c["likes"]), systemImage: "heart").font(.caption2).foregroundStyle(.secondary)
                        }
                        Text(c["content"].str()).font(.footnote)
                    }
                    Divider().opacity(0.3)
                }
                Button { Task { await fetch() } } label: { Label("重新采集", systemImage: "arrow.clockwise") }.buttonStyle(GhostButtonStyle())
            }
            .glass()
        }
    }

    private func load() async {
        guard !rid.isEmpty else { return }
        do {
            let d = try await API.shared.get("/api/keywords/\(slug)/comments/\(rid)")
            data = d
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func fetch() async {
        fetching = true
        defer { fetching = false }
        do {
            let before = data?["fetchedAt"].str() ?? ""
            try await API.shared.post("/api/keywords/\(slug)/comments/fetch", [
                "resultId": rid, "platform": result["platform"].str(), "postId": rid, "url": result["url"].str()
            ])
            for _ in 0..<25 {
                try await Task.sleep(nanoseconds: 3_000_000_000)
                let d = try await API.shared.get("/api/keywords/\(slug)/comments/\(rid)")
                if d["exists"].bool && d["fetchedAt"].str() != before {
                    data = d
                    Haptics.success()
                    return
                }
            }
            Toast.show("采集仍在进行，请稍后再看", error: true)
        } catch { Toast.error(error) }
    }
}
