import AppKit

final class CommandCenter: NSObject, NSWindowDelegate {
    static let shared = CommandCenter()

    var database: AppDatabase?
    private(set) var monitor: StatusMonitor?
    weak var main: MainWindowController?
    private weak var menuBar: MenuBarController?
    var windows: [NSWindowController] = []
    var busy: Set<String> = []
    private var activeTasks: [(id: UUID, label: String)] = []
    private var ready = false
    private var pending: [CommandInvocation] = []

    func configure(database: AppDatabase, monitor: StatusMonitor, main: MainWindowController, menuBar: MenuBarController? = nil) {
        self.database = database
        self.monitor = monitor
        self.main = main
        self.menuBar = menuBar
        ready = true
        let queued = pending
        pending.removeAll()
        queued.forEach(perform)
    }

    private func beginMenuActivity(_ label: String) -> UUID {
        let id = UUID()
        activeTasks.append((id: id, label: label))
        menuBar?.setActivity(activeTasks.map(\.label))
        return id
    }

    private func endMenuActivity(_ id: UUID) {
        activeTasks.removeAll { $0.id == id }
        menuBar?.setActivity(activeTasks.map(\.label))
    }

    func accept(url: URL) {
        guard let invocation = CommandURLCodec.decode(url) else { return }
        if ready {
            perform(invocation)
        } else {
            pending.append(invocation)
        }
    }

    func perform(_ invocation: CommandInvocation) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { self.perform(invocation) }
            return
        }
        switch invocation.action {
        case .open:
            main?.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
        case .register:
            register(paths: invocation.paths)
        case .checkout:
            showCheckout()
        case .createRepo:
            showCreateRepo(initialPath: invocation.paths.first ?? "")
        case .importDir:
            showImport(localPath: invocation.paths.first)
        case .repoBrowser:
            if let path = invocation.paths.first, let copy = database?.workingCopy(containing: path) {
                showRepoBrowser(initialURL: URLDisplay.decode(copy.url), cwd: URL(fileURLWithPath: copy.path))
            } else if let url = Dialog.ask("浏览版本库", "输入远程或本地版本库 URL：", value: "", placeholder: "https://svn.example.com/repo") {
                if !url.isEmpty {
                    showRepoBrowser(initialURL: URLDisplay.decode(url), cwd: FileManager.default.homeDirectoryForCurrentUser)
                }
            }
        case .refresh:
            refresh(invocation.paths)
        case .copyURL:
            copyURL(invocation.paths)
        default:
            guard let path = invocation.paths.first, let database else { return }
            guard let copy = database.workingCopy(containing: path) else {
                Dialog.info("未登记", "这个路径不在已登记的工作副本里。")
                return
            }
            deliver(invocation, root: URL(fileURLWithPath: copy.path), copy: copy)
        }
    }

    func register(paths: [String]) {
        let chosen: String?
        if let first = paths.first {
            chosen = first
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.prompt = "登记"
            chosen = panel.runModal() == .OK ? panel.url?.path : nil
        }
        guard let chosen else { return }
        if PathID.isCloudMirror(chosen) {
            Dialog.info("云盘目录", "访达扩展可能不会在这个目录显示菜单。主窗口里仍然可以操作。")
        }
        let cwd = URL(fileURLWithPath: chosen)
        launch(title: "登记", actionArgs: SvnCommands.info([chosen]), cwd: cwd, write: false, password: nil, username: nil, trust: false, promptsLeft: 2, quiet: true) { [weak self] result in
            guard let self, let database = self.database else { return }
            guard result.code == 0, let info = SvnXML.parseInfo(result.stdoutText) else {
                Dialog.info("不是工作副本", result.combinedText.isEmpty ? "svn info 失败。" : result.combinedText)
                return
            }
            let root = info.wcRoot.isEmpty ? chosen : info.wcRoot
            database.upsert(WorkingCopy(path: root, url: info.url, revision: info.revision, repositoryRoot: info.repositoryRoot))
            self.monitor?.rewatch()
            self.monitor?.scan(root: root)
            self.main?.reload()
            self.main?.refreshEnvironmentBanner()
            self.main?.setStatus("已登记 \(root)")
        }
    }

    private func deliver(_ invocation: CommandInvocation, root: URL, copy: WorkingCopy) {
        let paths = invocation.paths.map(PathID.normalize)
        switch invocation.action {
        case .update:
            withPaths(invocation, paths) { [weak self] chosen in
                self?.runUpdate(paths: chosen, revision: nil, cwd: root)
            }
        case .updateToRevision:
            guard let revision = Dialog.ask("更新至指定版本", "填写修订版本号，或 {日期}（留空或 HEAD 表示最新）。", value: "HEAD") else { return }
            guard revision.isEmpty || revision == "HEAD" || RevisionInput.isValid(revision) else {
                Dialog.info("修订版本无效", "只接受数字或 {日期}。")
                return
            }
            let value = (revision.isEmpty || revision == "HEAD") ? nil : revision
            runUpdate(paths: paths, revision: value, cwd: root)
        case .commit:
            prepareCommit(paths: paths, cwd: root)
        case .add:
            withPaths(invocation, paths) { [weak self] chosen in
                self?.launch(title: "增加", actionArgs: SvnCommands.add(chosen, depth: "infinity"), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 2) { _ in
                    self?.monitor?.scan(root: root.path)
                }
            }
        case .undoAdd, .revert:
            withPaths(invocation, paths) { [weak self] chosen in
                let recursive = chosen.contains { self?.isDirectory($0) == true }
                self?.launch(title: "恢复", actionArgs: SvnCommands.revert(chosen, recursive: recursive), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 2) { _ in
                    self?.monitor?.scan(root: root.path)
                }
            }
        case .deleteVersioned:
            withPaths(invocation, paths) { [weak self] chosen in
                self?.launch(title: "删除", actionArgs: SvnCommands.delete(chosen), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 2) { _ in
                    self?.monitor?.scan(root: root.path)
                }
            }
        case .rename:
            renameItem(paths[0], root: root)
        case .mkdir:
            createDirectory(in: paths[0], root: root)
        case .copy, .move:
            guard let database else { return }
            var clip = database.loadClipboard()
            clip.paths = paths
            clip.isMove = invocation.action == .move
            database.saveClipboard(clip)
            let verb = invocation.action == .move ? "剪切" : "复制"
            main?.setStatus("已\(verb) \(paths.count) 项，选中目标文件夹后执行「粘贴」")
        case .paste:
            paste(paths: paths, root: root)
        case .lock:
            withPaths(invocation, paths) { [weak self] chosen in
                guard !chosen.isEmpty else { return }
                let msg = Dialog.ask("加锁", "可选：填写加锁说明（留空直接加锁）。", value: "")
                guard msg != nil else { return }
                self?.launch(title: "加锁", actionArgs: SvnCommands.lock(chosen, message: msg), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 2) { _ in
                    self?.monitor?.scan(root: root.path)
                }
            }
        case .unlock:
            launch(title: "解锁", actionArgs: SvnCommands.unlock(paths), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 2) { [weak self] _ in
                self?.monitor?.scan(root: root.path)
            }
        case .resolveWorking:
            resolveConflict(paths, accept: "working", root: root)
        case .resolveMine:
            resolveConflict(paths, accept: "mine-full", root: root)
        case .resolveTheirs:
            resolveConflict(paths, accept: "theirs-full", root: root)
        case .resolveBase:
            resolveConflict(paths, accept: "base", root: root)
        case .ignoreName:
            addIgnore(paths: paths, byExtension: false, root: root)
        case .ignoreExt:
            addIgnore(paths: paths, byExtension: true, root: root)
        case .editIgnore:
            let dir = isDirectory(paths[0]) ? paths[0] : URL(fileURLWithPath: paths[0]).deletingLastPathComponent().path
            showProperties(path: dir, root: root)
        case .properties:
            showProperties(path: paths[0], root: root)
        case .switchURL:
            showSwitch(path: paths[0], root: root, fallbackURL: copy.url)
        case .branch:
            showBranch(path: paths[0], root: root, copy: copy)
        case .merge:
            showMerge(targetPath: paths[0], root: root, defaultURL: copy.url)
        case .mergeinfo:
            showMergeInfo(targetPath: paths[0], root: root, defaultURL: copy.url)
        case .relocate:
            showRelocate(root: root, copy: copy)
        case .exportWC:
            exportSource(paths[0], revision: nil, cwd: root)
        case .shelve:
            shelveChanges(paths: paths, root: root)
        case .manageShelves:
            showShelves(root: root)
        case .createPatch:
            createPatch(paths: paths, root: root)
        case .applyPatch:
            let targetDir = isDirectory(paths[0]) ? paths[0] : root.path
            applyPatch(targetDir: targetDir, root: root)
        case .blame:
            showBlame(path: paths[0], cwd: root)
        case .upgradeWC:
            if Dialog.confirm("升级工作副本", "将对「\(root.lastPathComponent)」执行 svn upgrade，升级后旧版 svn 客户端将无法读写该工作副本。确定继续？", ok: "升级") {
                launch(title: "升级工作副本", actionArgs: SvnCommands.upgrade(root.path), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 1) { [weak self] _ in
                    self?.monitor?.scan(root: root.path)
                }
            }
        case .compareLater:
            guard let database, let path = paths.first else { return }
            var clip = database.loadClipboard()
            clip.compareBase = PathID.normalize(path)
            database.saveClipboard(clip)
            main?.setStatus("已记下「\(URL(fileURLWithPath: path).lastPathComponent)」，再选另一个文件即可比较")
        case .compareWith:
            guard let database,
                  let base = database.loadClipboard().compareBase,
                  let path = paths.first else {
                Dialog.info("比较", "先用「稍后比较」记下一个文件。")
                return
            }
            showTwoDiff(base, path, cwd: root)
        case .trashUnversioned:
            for path in paths {
                try? FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
            }
            monitor?.scan(root: root.path)
        case .diffBase:
            showBaseDiff(paths[0], cwd: root)
        case .diffTwo:
            guard paths.count >= 2 else { return }
            showTwoDiff(paths[0], paths[1], cwd: root)
        case .info:
            launch(title: "信息", actionArgs: SvnCommands.info([paths[0]]), cwd: root, write: false, password: nil, username: nil, trust: false, promptsLeft: 2, quiet: true) { [weak self] result in
                guard result.code == 0, let info = SvnXML.parseInfo(result.stdoutText) else {
                    Dialog.info("信息", result.combinedText)
                    return
                }
                let text = [
                    "路径: \(paths[0])",
                    "URL: \(URLDisplay.decode(info.url))",
                    "相对 URL: \(URLDisplay.decode(info.relativeURL))",
                    "版本库根: \(URLDisplay.decode(info.repositoryRoot))",
                    "修订版本: r\(info.revision)",
                    "调度: \(info.schedule)",
                    "深度: \(info.depth)",
                    "工作副本根: \(info.wcRoot)"
                ].joined(separator: "\n")
                self?.show(TextWindow(title: "信息 — \(URL(fileURLWithPath: paths[0]).lastPathComponent)", text: text))
            }
        case .changes:
            showChanges(root)
        case .log:
            showLog(paths[0], cwd: root)
        case .cleanup:
            guard let options = Dialog.cleanupOptions() else { return }
            if options.unversioned || options.ignored {
                guard Dialog.confirm("确认删除文件", "你勾选了删除未版本化或被忽略文件，此操作不可撤销。确定继续清理？", ok: "继续清理") else { return }
            }
            launch(title: "清理", actionArgs: SvnCommands.cleanup(root.path, unversioned: options.unversioned, ignored: options.ignored), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 2) { [weak self] _ in
                self?.monitor?.scan(root: root.path)
            }
        default:
            break
        }
    }

    // MARK: - 文件操作 / 冲突 / 忽略 / 属性


    func launch(
        title: String,
        actionArgs: [String],
        cwd: URL,
        write: Bool,
        password: String?,
        username: String?,
        trust: Bool,
        promptsLeft: Int,
        quiet: Bool = false,
        onStart: ((SvnTask, String) -> Void)? = nil,
        onChunk: ((String) -> Void)? = nil,
        finish: @escaping (SvnResult) -> Void
    ) {
        guard let database else { return }
        let exe = database.loadSettings().svnPath
        guard FileManager.default.isExecutableFile(atPath: exe) else {
            Dialog.info("找不到 svn", exe)
            return
        }
        let root = PathID.normalize(cwd.path)
        if write {
            if busy.contains(root) {
                Dialog.info("工作副本正忙", "请等当前写入命令结束。")
                return
            }
            busy.insert(root)
        }
        let account = database.workingCopy(containing: cwd.path)?.repositoryRoot ?? ""
        let name = username ?? database.workingCopy(containing: cwd.path)?.username
        let args = SvnCommands.globals(interactive: password != nil, username: name, trust: trust) + actionArgs
        let displayCommand = SvnTask.display(exe: exe, args: args)
        let deferWindow = !quiet && database.loadSettings().hideProgressOnSuccess
        let progress = ProgressWindow()
        var presented = false
        if !quiet, !deferWindow {
            keep(progress)
            progress.present(title: title, command: displayCommand)
            presented = true
        }
        let task = SvnTask()
        progress.onStop = { task.cancel() }
        let activityID = write ? beginMenuActivity(title) : nil
        onStart?(task, displayCommand)
        DispatchQueue.global(qos: .userInitiated).async {
            let result: SvnResult
            if let password {
                result = task.runPty(exe: exe, args: args, cwd: cwd, username: name ?? "", password: password) { chunk in
                    if presented { progress.append(chunk) }
                    onChunk?(chunk)
                }
            } else {
                result = task.run(exe: exe, args: args, cwd: cwd) { chunk in
                    if presented { progress.append(chunk) }
                    onChunk?(chunk)
                }
            }
            DispatchQueue.main.async {
                if write { self.busy.remove(root) }
                if let activityID { self.endMenuActivity(activityID) }
                if !quiet {
                    if presented {
                        progress.finish(result)
                    } else if result.code != 0 {
                        self.keep(progress)
                        progress.present(title: title, command: displayCommand)
                        progress.append(result.combinedText)
                        progress.finish(result)
                    }
                }
                AppLog.write("\(result.display) -> \(result.code)")
                if result.code != 0, promptsLeft > 0, SvnFailure.isCertificate(result), !trust,
                   Dialog.confirm("证书不受信任", "是否只对下一次尝试临时信任服务器证书？", ok: "临时信任") {
                    self.launch(title: title, actionArgs: actionArgs, cwd: cwd, write: write, password: password, username: name, trust: true, promptsLeft: promptsLeft - 1, quiet: quiet, onStart: onStart, onChunk: onChunk, finish: finish)
                    return
                }
                if result.code != 0, promptsLeft > 0, SvnFailure.isAuth(result) {
                    if password == nil, let saved = KeychainPassword.load(account: account), !saved.isEmpty {
                        self.launch(title: title, actionArgs: actionArgs, cwd: cwd, write: write, password: saved, username: name, trust: trust, promptsLeft: promptsLeft - 1, quiet: quiet, onStart: onStart, onChunk: onChunk, finish: finish)
                        return
                    }
                    if let entered = Dialog.credentials(host: account.isEmpty ? cwd.path : account, username: name ?? "") {
                        if entered.save { KeychainPassword.save(account: account.isEmpty ? cwd.path : account, password: entered.password) }
                        if var copy = database.workingCopy(containing: cwd.path) {
                            copy.username = entered.user
                            database.upsert(copy)
                        }
                        self.launch(title: title, actionArgs: actionArgs, cwd: cwd, write: write, password: entered.password, username: entered.user, trust: trust, promptsLeft: promptsLeft - 1, quiet: quiet, onStart: onStart, onChunk: onChunk, finish: finish)
                        return
                    }
                }
                if result.code == 0 { self.main?.setStatus("\(title) 完成") }
                finish(result)
            }
        }
    }


    func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    func show(_ controller: NSWindowController) {
        (NSApp.delegate as? AppDelegate)?.ensureDockVisible()
        keep(controller)
        controller.showWindow(nil)
        controller.window?.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
    }

    func keep(_ controller: NSWindowController) {
        windows.append(controller)
        controller.window?.delegate = self
        controller.window?.isReleasedWhenClosed = false
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        windows.removeAll { $0.window == window }
    }
}
