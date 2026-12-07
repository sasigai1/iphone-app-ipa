import Foundation

@MainActor
final class Downloader: ObservableObject {
    static let shared = Downloader()
    @Published var tasks: [String: (done: Int, total: Int)] = [:]
    private var running: [String: Task<Void, Never>] = [:]

    func isRunning(_ id: String) -> Bool { running[id] != nil }

    func cancel(_ id: String) {
        running[id]?.cancel()
        running[id] = nil
        tasks[id] = nil
    }

    func download(_ book: Book, from: Int, count: Int?) {
        guard running[book.id] == nil, !book.isLocal else { return }
        let src = Store.shared.source(for: book.origin)
        running[book.id] = Task { [weak self] in
            do {
                let (_, chapters) = try await BookLoader.loadToc(book, source: src)
                let end = count.map { min(chapters.count, from + $0) } ?? chapters.count
                let todo = (max(0, from)..<end).filter { !BookCache.hasContent(book.id, $0) }
                self?.tasks[book.id] = (0, todo.count)
                var done = 0
                await withTaskGroup(of: Void.self) { group in
                    var idx = 0
                    while idx < min(4, todo.count) {
                        let i = todo[idx]
                        group.addTask { _ = try? await BookLoader.content(book, chapters: chapters, index: i, source: src) }
                        idx += 1
                    }
                    while await group.next() != nil {
                        if Task.isCancelled { group.cancelAll(); break }
                        done += 1
                        self?.tasks[book.id] = (done, todo.count)
                        if idx < todo.count {
                            let i = todo[idx]
                            group.addTask { _ = try? await BookLoader.content(book, chapters: chapters, index: i, source: src) }
                            idx += 1
                        }
                    }
                }
            } catch {}
            self?.running[book.id] = nil
            self?.tasks[book.id] = nil
        }
    }
}
