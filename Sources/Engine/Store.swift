import Foundation

/// 本地 JSON 文件存储，目录结构镜像服务端 data/：
/// keywords.json · results/<slug>/<yyyy-MM-dd>.json · results/<slug>/timeline.json · alerts/pending.json
/// tracking/content/*.json · tracking/creators/*.json · platform-health.json · disabled-channels.json ...
final class Store {
    static let shared = Store()
    let root: URL
    private let lock = NSRecursiveLock()
    private var cache: [String: JSON] = [:]
    private var cacheOrder: [String] = []
    private let fm = FileManager.default

    init() {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        root = base.appendingPathComponent("yuqing-data", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        var u = root
        var rv = URLResourceValues(); rv.isExcludedFromBackup = false
        try? u.setResourceValues(rv)
    }

    func url(_ rel: String) -> URL { root.appendingPathComponent(rel) }

    func read(_ rel: String) -> JSON {
        lock.lock(); defer { lock.unlock() }
        if let c = cache[rel] { return c }
        guard let d = try? Data(contentsOf: url(rel)) else { return .null }
        let j = JSON.parse(d)
        put(rel, j)
        return j
    }

    func write(_ rel: String, _ j: JSON) {
        lock.lock(); defer { lock.unlock() }
        let u = url(rel)
        try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? j.data().write(to: u, options: .atomic)
        put(rel, j)
    }

    /// 原子读改写
    @discardableResult
    func update(_ rel: String, _ fn: (inout JSON) -> Void) -> JSON {
        lock.lock(); defer { lock.unlock() }
        var j = read(rel)
        fn(&j)
        write(rel, j)
        return j
    }

    private func put(_ rel: String, _ j: JSON) {
        if cache[rel] == nil { cacheOrder.append(rel) }
        cache[rel] = j
        if cacheOrder.count > 160 {
            let drop = cacheOrder.removeFirst()
            cache.removeValue(forKey: drop)
        }
    }

    func exists(_ rel: String) -> Bool { fm.fileExists(atPath: url(rel).path) }

    func list(_ relDir: String) -> [String] {
        (try? fm.contentsOfDirectory(atPath: url(relDir).path)) ?? []
    }

    func remove(_ rel: String) {
        lock.lock(); defer { lock.unlock() }
        try? fm.removeItem(at: url(rel))
        let prefix = rel.hasSuffix("/") ? rel : rel + "/"
        for k in cache.keys where k == rel || k.hasPrefix(prefix) { cache.removeValue(forKey: k) }
        cacheOrder.removeAll { $0 == rel || $0.hasPrefix(prefix) }
    }

    func mkdir(_ rel: String) { try? fm.createDirectory(at: url(rel), withIntermediateDirectories: true) }

    func clearCache() { lock.lock(); cache.removeAll(); cacheOrder.removeAll(); lock.unlock() }

    /// 目录总大小与文件数
    func stats() -> (bytes: Int64, files: Int) {
        var total: Int64 = 0, n = 0
        if let e = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let f as URL in e {
                if let s = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize { total += Int64(s); n += 1 }
            }
        }
        return (total, n)
    }

    // MARK: - 领域便捷

    static let dateFileRe = "^\\d{4}-\\d{2}-\\d{2}\\.json$"

    /// 日期文件（降序）
    func resultDates(_ slug: String) -> [String] {
        list("results/\(slug)").filter { Rx.test(Store.dateFileRe, $0) }.sorted(by: >).map { String($0.dropLast(5)) }
    }
    func dayResults(_ slug: String, _ date: String) -> [JSON] { read("results/\(slug)/\(date).json")["results"].array }
    func writeDay(_ slug: String, _ date: String, _ results: [JSON]) {
        write("results/\(slug)/\(date).json", ["date": JSON(date), "results": JSON(results)])
    }
    func timeline(_ slug: String) -> [JSON] { read("results/\(slug)/timeline.json").array }

    /// 导出整个数据目录为一个 JSON 包（备份）
    func exportBundle() -> JSON {
        var files: [String: JSON] = [:]
        if let e = fm.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let f as URL in e where f.pathExtension == "json" {
                let rel = String(f.path.dropFirst(root.path.count + 1))
                if let d = try? Data(contentsOf: f) { files[rel] = JSON.parse(d) }
            }
        }
        return ["app": "舆情哨兵", "format": "yuqing-local-backup", "version": 2, "exportedAt": JSON(Tm.iso()), "files": JSON(files)]
    }

    func importBundle(_ j: JSON, replace: Bool) throws -> Int {
        guard j["format"].s == "yuqing-local-backup", j["files"].isObject else {
            throw APIError(status: 400, message: "不是有效的舆情哨兵备份文件")
        }
        lock.lock(); defer { lock.unlock() }
        if replace {
            for name in list("") { try? fm.removeItem(at: url(name)) }
        }
        clearCache()
        var n = 0
        for (rel, v) in j["files"].object {
            if rel.contains("..") || rel.hasPrefix("/") { continue }
            write(rel, v); n += 1
        }
        return n
    }
}
