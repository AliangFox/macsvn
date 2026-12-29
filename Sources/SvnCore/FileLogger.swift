import Foundation

/// 统一文件日志器：复用 ISO8601DateFormatter，支持按文件大小轮转（保留 `.1` 备份）。
public final class FileLogger {
    public let url: URL
    public let maxBytes: Int
    public let label: String?
    private let lock = NSLock()
    private let formatter = ISO8601DateFormatter()

    public init(url: URL, maxBytes: Int = 2 * 1024 * 1024, label: String? = nil) {
        self.url = url
        self.maxBytes = max(1, maxBytes)
        self.label = label
    }

    public func write(_ line: String) {
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let stamp = formatter.string(from: Date())
        let text: String
        if let label, !label.isEmpty {
            text = "\(stamp) [\(label)] \(line)\n"
        } else {
            text = "\(stamp) \(line)\n"
        }
        let data = Data(text.utf8)

        rotateIfNeeded(incomingBytes: data.count, fileManager: fm)

        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func rotateIfNeeded(incomingBytes: Int, fileManager fm: FileManager) {
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.intValue,
              size + incomingBytes > maxBytes else {
            return
        }
        let backupURL = URL(fileURLWithPath: url.path + ".1")
        try? fm.removeItem(at: backupURL)
        try? fm.moveItem(at: url, to: backupURL)
    }
}

/// 访达菜单 tag → 命令的定长 FIFO 缓存：超出上限时淘汰最旧条目，避免整表清空导致新菜单失效。
public final class BoundedTagStore<Value> {
    public let capacity: Int
    private var map: [Int: Value] = [:]
    private var order: [Int] = []
    private var nextTag = 1
    private let lock = NSLock()

    public init(capacity: Int = 800) {
        self.capacity = max(1, capacity)
    }

    public func put(_ value: Value) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let tag = nextTag
        nextTag += 1
        map[tag] = value
        order.append(tag)
        while order.count > capacity {
            let oldest = order.removeFirst()
            map.removeValue(forKey: oldest)
        }
        return tag
    }

    public func get(_ tag: Int) -> Value? {
        lock.lock()
        defer { lock.unlock() }
        return map[tag]
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return map.count
    }
}

/// FSEvents 路径过滤：忽略 `.svn/` 下的临时/缓存文件，仅放行工作副本数据库变更以响应外部 CLI 操作。
public enum StatusEventFilter {
    public static func shouldScheduleScan(paths: [String]) -> Bool {
        guard !paths.isEmpty else { return true }
        return paths.contains { isRelevantPath($0) }
    }

    public static func isRelevantPath(_ path: String) -> Bool {
        guard let range = path.range(of: "/.svn/") else {
            return !path.hasSuffix("/.svn")
        }
        let relative = String(path[range.upperBound...])
        return relative == "wc.db" || relative == "wc.db-wal"
    }
}
