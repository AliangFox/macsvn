import AppKit
import UniformTypeIdentifiers

extension CommandCenter {
    func renameItem(_ path: String, root: URL) {
        let url = URL(fileURLWithPath: path)
        let oldName = url.lastPathComponent
        guard let newName = Dialog.ask("改名", "输入「\(oldName)」的新名称：", value: oldName),
              !newName.isEmpty, newName != oldName else { return }
        guard !newName.contains("/") else {
            Dialog.info("名称无效", "文件名不能包含斜杠「/」。")
            return
        }
        let target = url.deletingLastPathComponent().appendingPathComponent(newName).path
        launch(title: "改名", actionArgs: SvnCommands.move([path], to: target), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 2) { [weak self] _ in
            self?.monitor?.scan(root: root.path)
        }
    }

    func createDirectory(in path: String, root: URL) {
        let baseDir = isDirectory(path) ? path : URL(fileURLWithPath: path).deletingLastPathComponent().path
        guard let name = Dialog.ask("创建版本化目录", "将在 \(URL(fileURLWithPath: baseDir).lastPathComponent) 下创建目录并纳入 SVN：", value: "", placeholder: "新目录名"),
              !name.isEmpty else { return }
        let target = URL(fileURLWithPath: baseDir).appendingPathComponent(name).path
        launch(title: "创建目录", actionArgs: SvnCommands.mkdir(target), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 2) { [weak self] _ in
            self?.monitor?.scan(root: root.path)
        }
    }

    func resolveConflict(_ paths: [String], accept: String, root: URL) {
        launch(title: "解决冲突", actionArgs: SvnCommands.resolve(paths, accept: accept), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 1) { [weak self] _ in
            self?.monitor?.scan(root: root.path)
        }
    }

    func addIgnore(paths: [String], byExtension: Bool, root: URL) {
        guard let first = paths.first else { return }
        let parentDir = URL(fileURLWithPath: first).deletingLastPathComponent().path
        var patterns: [String] = []
        for p in paths {
            let url = URL(fileURLWithPath: p)
            if byExtension {
                let ext = url.pathExtension
                if !ext.isEmpty { patterns.append("*.\(ext)") }
            } else {
                patterns.append(url.lastPathComponent)
            }
        }
        guard !patterns.isEmpty else {
            Dialog.info("忽略", "所选文件没有扩展名，无法按扩展名忽略。")
            return
        }
        launch(title: "读取忽略规则", actionArgs: SvnCommands.propget("svn:ignore", path: parentDir), cwd: root, write: false, password: nil, username: nil, trust: false, promptsLeft: 1, quiet: true) { [weak self] res in
            guard let self else { return }
            var existing = res.stdoutText
                .split(whereSeparator: \.isNewline)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            for pat in patterns where !existing.contains(pat) {
                existing.append(pat)
            }
            let newValue = existing.joined(separator: "\n") + "\n"
            self.launch(title: "更新忽略规则", actionArgs: SvnCommands.propset("svn:ignore", value: newValue, path: parentDir), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 1) { _ in
                self.monitor?.scan(root: root.path)
                self.main?.setStatus("已将 \(patterns.joined(separator: ", ")) 加入忽略列表")
            }
        }
    }

    func showProperties(path: String, root: URL) {
        func fetchProps(_ done: @escaping ([SvnPropertyEntry]) -> Void) {
            launch(title: "读取属性", actionArgs: SvnCommands.proplist(path), cwd: root, write: false, password: nil, username: nil, trust: false, promptsLeft: 1, quiet: true) { res in
                done(res.code == 0 ? SvnXML.parseProperties(res.stdoutText) : [])
            }
        }
        fetchProps { [weak self] entries in
            guard let self else { return }
            let handlers = PropertiesWindow.Handlers(
                onSet: { [weak self] name, value, recursive, done in
                    self?.launch(title: "设置属性", actionArgs: SvnCommands.propset(name, value: value, path: path, recursive: recursive), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 1) { _ in
                        self?.monitor?.scan(root: root.path)
                        fetchProps(done)
                    }
                },
                onDelete: { [weak self] name, recursive, done in
                    self?.launch(title: "删除属性", actionArgs: SvnCommands.propdel(name, path: path, recursive: recursive), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 1) { _ in
                        self?.monitor?.scan(root: root.path)
                        fetchProps(done)
                    }
                },
                onRefresh: { done in fetchProps(done) }
            )
            self.show(PropertiesWindow(targetPath: path, entries: entries, handlers: handlers))
        }
    }

    // MARK: - 分支 / 切换 / 合并 / 重定位

    func showBranch(path: String, root: URL, copy: WorkingCopy) {
        launch(title: "读取信息", actionArgs: SvnCommands.info([path]), cwd: root, write: false, password: nil, username: nil, trust: false, promptsLeft: 2, quiet: true) { [weak self] res in
            guard let self else { return }
            let sourceURL = URLDisplay.decode(SvnXML.parseInfo(res.stdoutText)?.url ?? copy.url)
            let repoRoot = URLDisplay.decode(SvnXML.parseInfo(res.stdoutText)?.repositoryRoot ?? copy.repositoryRoot)
            let win = BranchTagWindow(sourceURL: sourceURL, repoRoot: repoRoot) { [weak self] targetURL, message, switchAfter in
                guard let self else { return }
                self.launch(title: "创建分支", actionArgs: SvnCommands.copyURL(from: sourceURL, to: targetURL, message: message), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 2) { res in
                    guard res.code == 0 else { return }
                    self.main?.setStatus("已创建分支：\(targetURL)")
                    if switchAfter {
                        self.launch(title: "切换分支", actionArgs: SvnCommands.switchURL(targetURL, path: path), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 2) { swRes in
                            if swRes.code == 0 {
                                self.refreshWorkingCopyInfo(root: root)
                            }
                        }
                    }
                }
            }
            self.show(win)
        }
    }

    func showSwitch(path: String, root: URL, fallbackURL: String) {
        launch(title: "读取信息", actionArgs: SvnCommands.info([path]), cwd: root, write: false, password: nil, username: nil, trust: false, promptsLeft: 2, quiet: true) { [weak self] res in
            guard let self else { return }
            let currentURL = URLDisplay.decode(SvnXML.parseInfo(res.stdoutText)?.url ?? fallbackURL)
            let win = SwitchWindow(currentURL: currentURL) { [weak self] targetURL, revision in
                guard let self else { return }
                self.launch(title: "切换", actionArgs: SvnCommands.switchURL(targetURL, path: path, revision: revision.isEmpty ? nil : revision), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 2) { swRes in
                    if swRes.code == 0 {
                        self.refreshWorkingCopyInfo(root: root)
                    }
                }
            }
            self.show(win)
        }
    }

    func showMerge(targetPath: String, root: URL, defaultURL: String) {
        let win = MergeWindow(defaultURL: URLDisplay.decode(defaultURL)) { [weak self] sourceURL, range, dryRun in
            guard let self else { return }
            self.launch(title: dryRun ? "预演合并" : "合并", actionArgs: SvnCommands.merge(sourceURL: sourceURL, targetPath: targetPath, revisionRange: range, dryRun: dryRun), cwd: root, write: !dryRun, password: nil, username: nil, trust: false, promptsLeft: 2, quiet: dryRun) { res in
                if dryRun {
                    let output = res.combinedText.isEmpty ? "没有可合并的改动。" : res.combinedText
                    self.show(TextWindow(title: "预演合并结果（未修改工作副本）", text: output))
                } else {
                    self.monitor?.scan(root: root.path)
                }
            }
        }
        show(win)
    }

    func showMergeInfo(targetPath: String, root: URL, defaultURL: String) {
        guard let sourceURL = Dialog.ask("合并信息", "输入要对比的源分支 URL：", value: URLDisplay.decode(defaultURL)), !sourceURL.isEmpty else { return }
        launch(title: "待合并修订", actionArgs: SvnCommands.mergeinfo(sourceURL: sourceURL, targetPath: targetPath, showRevs: "eligible"), cwd: root, write: false, password: nil, username: nil, trust: false, promptsLeft: 2, quiet: true) { [weak self] eligible in
            guard let self else { return }
            self.launch(title: "已合并修订", actionArgs: SvnCommands.mergeinfo(sourceURL: sourceURL, targetPath: targetPath, showRevs: "merged"), cwd: root, write: false, password: nil, username: nil, trust: false, promptsLeft: 1, quiet: true) { merged in
                let text = """
                源分支：\(sourceURL)
                目标路径：\(targetPath)

                === 待合并（Eligible）===
                \(eligible.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "（无）" : eligible.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines))

                === 已合并（Merged）===
                \(merged.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "（无）" : merged.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines))
                """
                self.show(TextWindow(title: "合并信息", text: text))
            }
        }
    }

    func showRelocate(root: URL, copy: WorkingCopy) {
        let oldRoot = URLDisplay.decode(copy.repositoryRoot.isEmpty ? copy.url : copy.repositoryRoot)
        let win = RelocateWindow(oldRootURL: oldRoot) { [weak self] newRoot in
            guard let self else { return }
            self.launch(title: "重定位", actionArgs: SvnCommands.relocate(from: oldRoot, to: newRoot, path: root.path), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 2) { res in
                if res.code == 0 {
                    self.refreshWorkingCopyInfo(root: root)
                }
            }
        }
        show(win)
    }

    func refreshWorkingCopyInfo(root: URL) {
        launch(title: "同步工作副本信息", actionArgs: SvnCommands.info([root.path]), cwd: root, write: false, password: nil, username: nil, trust: false, promptsLeft: 1, quiet: true) { [weak self] res in
            guard let self, res.code == 0, let info = SvnXML.parseInfo(res.stdoutText) else { return }
            if var wc = self.database?.workingCopy(containing: root.path) {
                wc.url = info.url
                wc.revision = info.revision
                wc.repositoryRoot = info.repositoryRoot
                self.database?.upsert(wc)
            }
            self.monitor?.scan(root: root.path)
            self.main?.reload()
        }
    }

    // MARK: - 版本库浏览器 / 导出 / 导入 / 本地建库

    func showRepoBrowser(initialURL: String, cwd: URL) {
        let handlers = RepoBrowserWindow.Handlers(
            onList: { [weak self] url, rev, done in
                self?.launch(title: "浏览版本库", actionArgs: SvnCommands.list(url, revision: rev), cwd: cwd, write: false, password: nil, username: nil, trust: false, promptsLeft: 2, quiet: true) { res in
                    if res.code == 0 {
                        done(SvnXML.parseList(res.stdoutText))
                    } else {
                        Dialog.info("无法列出目录", res.combinedText)
                        done([])
                    }
                }
            },
            onCat: { [weak self] url, rev in
                self?.launch(title: "查看文件", actionArgs: SvnCommands.cat(url, revision: rev), cwd: cwd, write: false, password: nil, username: nil, trust: false, promptsLeft: 2, quiet: true) { res in
                    guard res.code == 0 else { Dialog.info("读取失败", res.combinedText); return }
                    if res.stdout.prefix(8000).contains(0) {
                        Dialog.info("二进制文件", "该文件为二进制内容，建议使用「导出…」下载到本地查看。")
                        return
                    }
                    let name = URL(string: url)?.lastPathComponent ?? url
                    self?.show(TextWindow(title: name, text: res.stdoutText))
                }
            },
            onCheckout: { [weak self] url in
                self?.showCheckout(initialURL: url)
            },
            onExport: { [weak self] url, rev in
                self?.exportSource(url, revision: rev.isEmpty ? nil : rev, cwd: cwd)
            },
            onMkdir: { [weak self] parentURL, done in
                guard let name = Dialog.ask("在版本库新建目录", "输入新目录名：", value: ""), !name.isEmpty else { return }
                guard let msg = Dialog.ask("提交说明", "输入创建目录的提交说明：", value: "Create directory \(name)"), !msg.isEmpty else { return }
                let target = "\(parentURL)/\(name)"
                self?.launch(title: "新建远程目录", actionArgs: SvnCommands.mkdirURL([target], message: msg), cwd: cwd, write: false, password: nil, username: nil, trust: false, promptsLeft: 2) { res in
                    if res.code == 0 { done() }
                }
            },
            onRename: { [weak self] itemURL, done in
                let oldName = URL(string: itemURL)?.lastPathComponent ?? ""
                guard let newName = Dialog.ask("远程改名", "输入「\(oldName)」的新名称：", value: oldName), !newName.isEmpty, newName != oldName else { return }
                guard let msg = Dialog.ask("提交说明", "输入改名的提交说明：", value: "Rename \(oldName) to \(newName)"), !msg.isEmpty else { return }
                guard let parent = URL(string: itemURL)?.deletingLastPathComponent().absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) else { return }
                self?.launch(title: "远程改名", actionArgs: SvnCommands.moveURL(from: itemURL, to: "\(parent)/\(newName)", message: msg), cwd: cwd, write: false, password: nil, username: nil, trust: false, promptsLeft: 2) { res in
                    if res.code == 0 { done() }
                }
            },
            onDelete: { [weak self] itemURL, done in
                guard Dialog.confirm("从版本库删除", "确定直接从远程版本库删除以下项目？\n\(itemURL)", ok: "删除") else { return }
                guard let msg = Dialog.ask("提交说明", "输入删除的提交说明：", value: "Delete item"), !msg.isEmpty else { return }
                self?.launch(title: "远程删除", actionArgs: SvnCommands.deleteURL(itemURL, message: msg), cwd: cwd, write: false, password: nil, username: nil, trust: false, promptsLeft: 2) { res in
                    if res.code == 0 { done() }
                }
            }
        )
        show(RepoBrowserWindow(initialURL: initialURL, handlers: handlers))
    }

    func exportSource(_ source: String, revision: String?, cwd: URL) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "导出到此处"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let destDir = panel.url else { return }
        let name = URL(fileURLWithPath: source).lastPathComponent
        let dest = destDir.appendingPathComponent(name.isEmpty ? "export" : name).path
        launch(title: "导出", actionArgs: SvnCommands.export(source: source, destination: dest, revision: revision), cwd: cwd, write: false, password: nil, username: nil, trust: false, promptsLeft: 2) { [weak self] res in
            if res.code == 0 {
                self?.main?.setStatus("已导出到 \(dest)")
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: dest)])
            }
        }
    }

    func showImport(localPath: String?) {
        let chosen: String?
        if let localPath {
            chosen = localPath
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.prompt = "选择要导入的目录"
            NSApp.activate(ignoringOtherApps: true)
            chosen = panel.runModal() == .OK ? panel.url?.path : nil
        }
        guard let dir = chosen else { return }
        guard let repoURL = Dialog.ask("导入到版本库", "输入目标版本库 URL：", value: "", placeholder: "https://svn.example.com/repo/trunk"), !repoURL.isEmpty else { return }
        guard let msg = Dialog.ask("导入说明", "输入本次导入的提交说明：", value: "Initial import"), !msg.isEmpty else { return }
        launch(title: "导入", actionArgs: SvnCommands.importDir(localPath: dir, repoURL: repoURL, message: msg), cwd: URL(fileURLWithPath: dir), write: false, password: nil, username: nil, trust: false, promptsLeft: 2) { [weak self] res in
            if res.code == 0 {
                self?.main?.setStatus("导入完成：\(repoURL)")
            }
        }
    }

    func showCreateRepo(initialPath: String) {
        let win = CreateRepoWindow(initialPath: initialPath) { [weak self] path, createLayout, layoutMsg in
            guard let self, let database = self.database else { return }
            let svnPath = database.loadSettings().svnPath
            let svnadmin = SvnCommands.svnadminPath(from: svnPath)
            guard FileManager.default.isExecutableFile(atPath: svnadmin) else {
                Dialog.info("找不到 svnadmin", "未找到可执行文件：\(svnadmin)")
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
                let task = SvnTask()
                let res = task.run(exe: svnadmin, args: ["create", path], cwd: URL(fileURLWithPath: path)) { _ in }
                DispatchQueue.main.async {
                    guard res.code == 0 else {
                        Dialog.info("创建本地版本库失败", res.combinedText)
                        return
                    }
                    let repoURL = URL(fileURLWithPath: path).absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    let finishUI = {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(repoURL, forType: .string)
                        if Dialog.confirm("本地版本库已创建", "地址已复制到剪贴板：\n\(repoURL)\n\n是否立即检出该版本库？", ok: "立即检出") {
                            self.showCheckout(initialURL: createLayout ? "\(repoURL)/trunk" : repoURL)
                        }
                    }
                    if createLayout {
                        let dirs = ["\(repoURL)/trunk", "\(repoURL)/branches", "\(repoURL)/tags"]
                        self.launch(title: "创建标准布局", actionArgs: SvnCommands.mkdirURL(dirs, message: layoutMsg), cwd: URL(fileURLWithPath: path), write: false, password: nil, username: nil, trust: false, promptsLeft: 1, quiet: true) { _ in
                            finishUI()
                        }
                    } else {
                        finishUI()
                    }
                }
            }
        }
        show(win)
    }

    // MARK: - 搁置项 / 补丁 / 追溯

    func shelveChanges(paths: [String], root: URL) {
        guard let name = Dialog.ask("搁置修改", "为本次暂存的修改起一个名字（如 wip-login）：", value: "wip"), !name.isEmpty else { return }
        launch(title: "搁置修改", actionArgs: SvnCommands.shelve(name: name, paths: paths, message: nil), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 1) { [weak self] res in
            if res.code == 0 {
                self?.monitor?.scan(root: root.path)
                self?.main?.setStatus("已搁置修改：\(name)")
            }
        }
    }

    func showShelves(root: URL) {
        func fetchList(_ done: @escaping ([ShelfItem]) -> Void) {
            launch(title: "读取搁置项", actionArgs: SvnCommands.shelfList(), cwd: root, write: false, password: nil, username: nil, trust: false, promptsLeft: 1, quiet: true) { res in
                done(res.code == 0 ? SvnXML.parseShelves(res.stdoutText) : [])
            }
        }
        fetchList { [weak self] items in
            guard let self else { return }
            let handlers = ShelvesWindow.Handlers(
                onDiff: { [weak self] name in
                    self?.launch(title: "搁置差异", actionArgs: SvnCommands.shelfDiff(name: name), cwd: root, write: false, password: nil, username: nil, trust: false, promptsLeft: 1, quiet: true) { res in
                        self?.show(UnifiedDiffWindow(title: "搁置差异 — \(name)", diffText: res.stdoutText.isEmpty ? res.combinedText : res.stdoutText, defaultPatchName: "\(name).patch"))
                    }
                },
                onUnshelve: { [weak self] name, done in
                    self?.launch(title: "恢复搁置项", actionArgs: SvnCommands.unshelve(name: name), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 1) { _ in
                        self?.monitor?.scan(root: root.path)
                        fetchList(done)
                    }
                },
                onDrop: { [weak self] name, done in
                    self?.launch(title: "丢弃搁置项", actionArgs: SvnCommands.shelfDrop(name: name), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 1) { _ in
                        fetchList(done)
                    }
                },
                onRefresh: { done in fetchList(done) }
            )
            self.show(ShelvesWindow(rootPath: root.path, items: items, handlers: handlers))
        }
    }

    func createPatch(paths: [String], root: URL) {
        launch(title: "生成补丁", actionArgs: SvnCommands.diff(paths), cwd: root, write: false, password: nil, username: nil, trust: false, promptsLeft: 1, quiet: true) { res in
            guard res.code == 0 else { Dialog.info("创建补丁失败", res.combinedText); return }
            let content = res.stdoutText
            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                Dialog.info("创建补丁", "当前没有可生成补丁的改动。")
                return
            }
            let baseName = URL(fileURLWithPath: paths.first ?? root.path).lastPathComponent
            Dialog.savePatch(defaultName: "\(baseName).patch", content: content)
        }
    }

    func applyPatch(targetDir: String, root: URL) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.prompt = "选择补丁文件"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let patchURL = panel.url else { return }
        launch(title: "预演补丁", actionArgs: SvnCommands.applyPatch(patchFile: patchURL.path, targetPath: targetDir, dryRun: true), cwd: root, write: false, password: nil, username: nil, trust: false, promptsLeft: 1, quiet: true) { [weak self] preview in
            guard let self else { return }
            let summary = preview.combinedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard Dialog.confirm("应用补丁", "预演结果：\n\(summary.isEmpty ? "（无输出）" : summary)\n\n确定应用补丁「\(patchURL.lastPathComponent)」？", ok: "应用补丁") else { return }
            self.launch(title: "应用补丁", actionArgs: SvnCommands.applyPatch(patchFile: patchURL.path, targetPath: targetDir, dryRun: false), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 1) { _ in
                self.monitor?.scan(root: root.path)
            }
        }
    }

    func showBlame(path: String, cwd: URL) {
        guard !isDirectory(path) else {
            Dialog.info("追溯", "「追溯 (Blame)」仅支持单个文件。")
            return
        }
        launch(title: "追溯", actionArgs: SvnCommands.blame(path), cwd: cwd, write: false, password: nil, username: nil, trust: false, promptsLeft: 2, quiet: true) { [weak self] res in
            guard res.code == 0 else {
                Dialog.info("追溯失败", res.combinedText)
                return
            }
            let localContent = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
            let lines = SvnXML.parseBlame(res.stdoutText, content: localContent)
            self?.show(BlameWindow(filePath: path, lines: lines))
        }
    }

    // MARK: - 提交 / 检视修改 / 日志 / 比较

}
