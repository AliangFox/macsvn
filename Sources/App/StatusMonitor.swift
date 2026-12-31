import Foundation
import CoreServices

final class StatusMonitor {
    private let database: AppDatabase
    private let queue = DispatchQueue(label: "local.macsvn.status")
    private var streams: [String: FSEventStreamRef] = [:]
    private var boxes: [String: WatchBox] = [:]
    private var tasks: [String: [SvnTask]] = [:]
    private var generations: [String: Int] = [:]
    private var pending: [String: DispatchWorkItem] = [:]
    private var suppressUntil: [String: Date] = [:]
    private var lastSignatures: [String: StatusSignature] = [:]
    var onStatus: ((String) -> Void)?

    private struct StatusSignature: Equatable {
        let badges: [String: String]
        let needsLock: [String]
        let changeCount: Int
        let unversionedPaths: [String]
    }

    init(database: AppDatabase) {
        self.database = database
    }

    func start() {
        rewatch()
        for copy in database.loadWorkingCopies() {
            scan(root: copy.path)
        }
    }

    func rewatch() {
        let roots = Set(database.loadWorkingCopies().map { PathID.normalize($0.path) })
        for root in streams.keys where !roots.contains(root) {
            stop(root)
        }
        for root in roots where streams[root] == nil {
            watch(root)
        }
    }

    func schedule(root: String, onlyWcDb: Bool = false) {
        let root = PathID.normalize(root)
        if onlyWcDb, let until = suppressUntil[root], Date() < until {
            return
        }
        pending[root]?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.scan(root: root)
        }
        pending[root] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    func scan(root: String, force: Bool = false) {
        let root = PathID.normalize(root)
        tasks[root]?.forEach { $0.cancel() }
        let generation = (generations[root] ?? 0) + 1
        generations[root] = generation
        let statusTask = SvnTask()
        let lockTask = SvnTask()
        tasks[root] = [statusTask, lockTask]
        let exe = database.loadSettings().svnPath
        let cwd = URL(fileURLWithPath: root)
        let args = SvnCommands.globals(interactive: false, username: nil, trust: false) + SvnCommands.status(root)
        let lockArgs = SvnCommands.globals(interactive: false, username: nil, trust: false) + SvnCommands.needsLock(root)

        let group = DispatchGroup()
        let resultLock = NSLock()
        var lockResult: SvnResult?
        var statusResult: SvnResult?

        // needs-lock 决定「加锁」菜单是否可用，与 status 并行扫描以缩短大目录耗时。
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let res = lockTask.run(exe: exe, args: lockArgs, cwd: cwd) { _ in }
            resultLock.lock()
            lockResult = res
            resultLock.unlock()
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let res = statusTask.run(exe: exe, args: args, cwd: cwd) { _ in }
            resultLock.lock()
            statusResult = res
            resultLock.unlock()
            group.leave()
        }

        group.notify(queue: .main) {
            guard self.generations[root] == generation else { return }
            self.tasks[root] = nil
            // 抑制扫描本身对 .svn/wc.db 造成的紧随事件，避免死循环。
            self.suppressUntil[root] = Date().addingTimeInterval(1.0)
            guard let result = statusResult, !result.cancelled else { return }
            guard result.code == 0 else {
                self.onStatus?("状态扫描失败：\(cwd.lastPathComponent)")
                AppLog.write("\(result.display) -> \(result.code)")
                return
            }
            let needsLock = (lockResult?.code == 0)
                ? SvnXML.parseNeedsLock(lockResult?.stdoutText ?? "", cwd: cwd).sorted()
                : []
            let entries = SvnXML.parseStatus(result.stdoutText, cwd: cwd)
            let badges = BadgeMap.make(entries: entries, root: root)
            let realChangeCount = entries.filter { $0.badge != nil }.count
            let unversionedPaths = entries.filter { $0.badge == .unversioned }.map(\.path).sorted()
            let signature = StatusSignature(
                badges: badges,
                needsLock: needsLock,
                changeCount: realChangeCount,
                unversionedPaths: unversionedPaths
            )
            if force || self.lastSignatures[root] != signature {
                self.lastSignatures[root] = signature
                self.database.replaceStatus(
                    root: root,
                    badges: badges,
                    scanned: true,
                    needsLock: needsLock,
                    changeCount: realChangeCount,
                    unversionedPaths: unversionedPaths
                )
            }
            self.onStatus?("已刷新 \(cwd.lastPathComponent)")
        }
    }

    private func watch(_ root: String) {
        let box = WatchBox(monitor: self, root: root)
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(box).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents)
        guard let stream = FSEventStreamCreate(
            nil,
            statusEventCallback,
            &context,
            [root] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.4,
            flags
        ) else { return }
        boxes[root] = box
        FSEventStreamSetDispatchQueue(stream, queue)
        if FSEventStreamStart(stream) {
            streams[root] = stream
        }
    }

    private func stop(_ root: String) {
        if let stream = streams[root] {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        streams[root] = nil
        boxes[root] = nil
        tasks[root]?.forEach { $0.cancel() }
        tasks[root] = nil
        suppressUntil[root] = nil
        lastSignatures[root] = nil
    }
}

private final class WatchBox {
    weak var monitor: StatusMonitor?
    let root: String
    init(monitor: StatusMonitor, root: String) {
        self.monitor = monitor
        self.root = root
    }
}

private func statusEventCallback(
    _ stream: ConstFSEventStreamRef,
    _ info: UnsafeMutableRawPointer?,
    _ numEvents: Int,
    _ eventPaths: UnsafeMutableRawPointer,
    _ eventFlags: UnsafePointer<FSEventStreamEventFlags>,
    _ eventIds: UnsafePointer<FSEventStreamEventId>
) {
    guard let info else { return }
    let box = Unmanaged<WatchBox>.fromOpaque(info).takeUnretainedValue()
    let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] ?? []
    guard StatusEventFilter.shouldScheduleScan(paths: paths) else {
        return
    }
    let onlyWcDb = !paths.isEmpty && paths.allSatisfy { $0.contains("/.svn/") }
    DispatchQueue.main.async {
        box.monitor?.schedule(root: box.root, onlyWcDb: onlyWcDb)
    }
}
