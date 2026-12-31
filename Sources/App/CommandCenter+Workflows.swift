import AppKit

extension CommandCenter {
    func prepareCommit(paths: [String], cwd: URL) {
        launch(title: "读取状态", actionArgs: SvnCommands.status(cwd.path), cwd: cwd, write: false, password: nil, username: nil, trust: false, promptsLeft: 2, quiet: true) { [weak self] result in
            guard let self, result.code == 0 else {
                Dialog.info("无法读取状态", result.combinedText)
                return
            }
            let wanted = Set(paths)
            let entries = SvnXML.parseStatus(result.stdoutText, cwd: cwd).filter { entry in
                guard ["added", "modified", "deleted", "missing", "replaced", "conflicted", "unversioned"].contains(entry.item) else { return false }
                return wanted.contains { target in
                    PathID.isInside(entry.path, root: target)
                        || PathID.isInside(target, root: entry.path)
                }
            }
            guard !entries.isEmpty else {
                Dialog.info("提交", "没有可提交或可纳入版本控制的改动。")
                return
            }
            let history = self.database?.loadSettings().commitMessageHistory ?? []
            let wcURL = self.database?.workingCopy(containing: cwd.path)?.url ?? ""
            let target = CommitTarget.resolve(
                paths: paths,
                wcRoot: cwd.path,
                wcURL: wcURL,
                entries: entries,
                isDirectory: { self.isDirectory($0) }
            )
            let window = CommitWindow(
                target: target,
                entries: entries,
                explicitPaths: Set(paths.map(PathID.normalize)),
                history: history,
                onDiff: { [weak self] entry in
                    self?.showBaseDiff(entry.path, cwd: cwd)
                },
                onShowLog: { [weak self] in
                    self?.showLog(target.targetPath, cwd: cwd)
                },
                onCommit: { [weak self] message, chosen, unversionedToAdd, missingToDelete, onStep, completion in
                    guard let self else {
                        completion(false, nil, nil)
                        return
                    }
                    let doCommit: ([String]) -> Void = { commitPaths in
                        onStep("正在提交 \(commitPaths.count) 项…")
                        self.launch(title: "提交", actionArgs: SvnCommands.commit(commitPaths, message: message), cwd: cwd, write: true, password: nil, username: nil, trust: false, promptsLeft: 2, quiet: true) { result in
                            self.monitor?.scan(root: cwd.path, force: true)
                            if result.cancelled {
                                self.main?.setStatus("提交已取消")
                                completion(false, nil, nil)
                                return
                            }
                            guard result.code == 0 else {
                                self.main?.setStatus("提交失败（退出码 \(result.code)）")
                                completion(false, "提交失败", result.combinedText.isEmpty ? "退出码 \(result.code)" : result.combinedText)
                                return
                            }
                            self.database?.rememberCommitMessage(message)
                            if let revision = CommitOutput.revision(from: result.combinedText) {
                                self.main?.setStatus("提交完成 r\(revision)")
                                completion(true, "提交成功", "已提交至版本库（r\(revision)），共 \(commitPaths.count) 项。")
                            } else {
                                self.main?.setStatus("提交完成")
                                completion(true, "提交成功", "已提交至版本库，共 \(commitPaths.count) 项。")
                            }
                        }
                    }
                    let markDeleted: ([String]) -> Void = { paths in
                        if missingToDelete.isEmpty {
                            doCommit(paths)
                            return
                        }
                        onStep("正在检查缺失文件…")
                        self.launch(title: "读取状态", actionArgs: SvnCommands.status(cwd.path), cwd: cwd, write: false, password: nil, username: nil, trust: false, promptsLeft: 1, quiet: true) { statusRes in
                            let all = statusRes.code == 0 ? SvnXML.parseStatus(statusRes.stdoutText, cwd: cwd) : []
                            let byPath = Dictionary(uniqueKeysWithValues: all.map { (PathID.normalize($0.path), $0) })
                            let toRevert = missingToDelete.filter { byPath[PathID.normalize($0)]?.isUncommittedMissing == true }
                            let toDelete = missingToDelete.filter { byPath[PathID.normalize($0)]?.isUncommittedMissing != true }
                            func finish() {
                                if toDelete.isEmpty {
                                    doCommit(paths)
                                    return
                                }
                                onStep("正在标记删除 \(toDelete.count) 项…")
                                self.launch(title: "标记删除", actionArgs: SvnCommands.delete(toDelete), cwd: cwd, write: true, password: nil, username: nil, trust: false, promptsLeft: 1, quiet: true) { delRes in
                                    guard delRes.code == 0 else {
                                        self.monitor?.scan(root: cwd.path, force: true)
                                        completion(false, "标记删除失败", delRes.combinedText)
                                        return
                                    }
                                    doCommit(paths.filter { p in !toRevert.contains(where: { r in PathID.normalize(r) == PathID.normalize(p) }) })
                                }
                            }
                            if toRevert.isEmpty {
                                finish()
                            } else {
                                onStep("正在撤销增加 \(toRevert.count) 项…")
                                self.launch(title: "撤销增加", actionArgs: SvnCommands.revert(toRevert, recursive: false), cwd: cwd, write: true, password: nil, username: nil, trust: false, promptsLeft: 1, quiet: true) { revRes in
                                    guard revRes.code == 0 else {
                                        self.monitor?.scan(root: cwd.path, force: true)
                                        completion(false, "撤销增加失败", revRes.combinedText)
                                        return
                                    }
                                    finish()
                                }
                            }
                        }
                    }
                    if unversionedToAdd.isEmpty {
                        markDeleted(chosen)
                    } else {
                        onStep("正在纳入版本控制 \(unversionedToAdd.count) 项…")
                        self.launch(title: "纳入版本控制", actionArgs: SvnCommands.add(unversionedToAdd, depth: "infinity"), cwd: cwd, write: true, password: nil, username: nil, trust: false, promptsLeft: 1, quiet: true) { addRes in
                            guard addRes.code == 0 else {
                                self.monitor?.scan(root: cwd.path, force: true)
                                completion(false, "添加未版本化文件失败", addRes.combinedText)
                                return
                            }
                            let commitPaths = CommitOutput.mergeAddedAncestors(
                                chosen: chosen,
                                addOutput: addRes.stdoutText,
                                cwd: cwd
                            )
                            markDeleted(commitPaths)
                        }
                    }
                }
            )
            self.show(window)
        }
    }

    func showChanges(_ root: URL) {
        func fetchStatus(_ done: @escaping ([StatusEntry]) -> Void) {
            launch(title: "检视修改", actionArgs: SvnCommands.status(root.path), cwd: root, write: false, password: nil, username: nil, trust: false, promptsLeft: 2, quiet: true) { result in
                guard result.code == 0 else {
                    Dialog.info("检视修改", result.combinedText)
                    done([])
                    return
                }
                done(SvnXML.parseStatus(result.stdoutText, cwd: root).filter { $0.badge != nil })
            }
        }
        fetchStatus { [weak self] entries in
            guard let self else { return }
            let handlers = ChangesWindow.Handlers(
                onDiff: { [weak self] entry in self?.showBaseDiff(entry.path, cwd: root) },
                onCommit: { [weak self] paths in self?.prepareCommit(paths: paths, cwd: root) },
                onAdd: { [weak self] paths in
                    self?.launch(title: "增加", actionArgs: SvnCommands.add(paths, depth: "infinity"), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 1) { _ in
                        self?.monitor?.scan(root: root.path)
                    }
                },
                onRevert: { [weak self] paths in
                    guard Dialog.confirm("恢复", "将撤销所选 \(paths.count) 项的本地已版本化修改，确定继续？", ok: "恢复") else { return }
                    let recursive = paths.contains { self?.isDirectory($0) == true }
                    self?.launch(title: "恢复", actionArgs: SvnCommands.revert(paths, recursive: recursive), cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 1) { _ in
                        self?.monitor?.scan(root: root.path)
                    }
                },
                onResolve: { [weak self] paths in
                    self?.resolveConflict(paths, accept: "working", root: root)
                },
                onShelve: { [weak self] paths in self?.shelveChanges(paths: paths, root: root) },
                onCreatePatch: { [weak self] paths in self?.createPatch(paths: paths, root: root) },
                onRefresh: { done in fetchStatus(done) }
            )
            self.show(ChangesWindow(rootPath: root.path, entries: entries, handlers: handlers))
        }
    }

    func showLog(_ path: String, cwd: URL) {
        launch(title: "日志", actionArgs: SvnCommands.log(path, limit: 50), cwd: cwd, write: false, password: nil, username: nil, trust: false, promptsLeft: 2, quiet: true) { [weak self] result in
            guard result.code == 0 else {
                Dialog.info("日志", result.combinedText)
                return
            }
            let entries = SvnXML.parseLog(result.stdoutText)
            let name = URL(fileURLWithPath: path).lastPathComponent
            let window = LogWindow(
                title: "日志 — \(name)",
                entries: entries,
                onDiff: { [weak self] entry in
                    self?.launch(title: "r\(entry.revision)", actionArgs: SvnCommands.diffRevision(path, revision: entry.revision), cwd: cwd, write: false, password: nil, username: nil, trust: false, promptsLeft: 1, quiet: true) { diff in
                        let text = diff.stdoutText.isEmpty ? diff.combinedText : diff.stdoutText
                        self?.show(UnifiedDiffWindow(title: "差异 r\(entry.revision) — \(name)", diffText: text, defaultPatchName: "r\(entry.revision).patch"))
                    }
                },
                onUpdateToRev: { [weak self] rev in
                    guard Dialog.confirm("更新至 r\(rev)", "确定将「\(name)」更新到修订版本 r\(rev)？", ok: "更新") else { return }
                    self?.runUpdate(paths: [path], revision: rev, cwd: cwd)
                },
                onLoadMore: { [weak self] startRev, done in
                    self?.launch(title: "加载更多日志", actionArgs: SvnCommands.log(path, limit: 50, startRevision: startRev), cwd: cwd, write: false, password: nil, username: nil, trust: false, promptsLeft: 1, quiet: true) { moreRes in
                        done(moreRes.code == 0 ? SvnXML.parseLog(moreRes.stdoutText) : [])
                    }
                }
            )
            self?.show(window)
        }
    }

    func showBaseDiff(_ path: String, cwd: URL) {
        let tool = database?.loadSettings().externalDiffTool ?? ""
        let name = URL(fileURLWithPath: path).lastPathComponent
        launch(title: "比较", actionArgs: SvnCommands.catBase(path), cwd: cwd, write: false, password: nil, username: nil, trust: false, promptsLeft: 2, quiet: true) { [weak self] base in
            guard let self else { return }
            if base.code != 0 {
                self.launch(title: "比较", actionArgs: SvnCommands.diff([path]), cwd: cwd, write: false, password: nil, username: nil, trust: false, promptsLeft: 1, quiet: true) { diff in
                    self.show(UnifiedDiffWindow(title: "比较 — \(name)", diffText: diff.combinedText, defaultPatchName: "\(name).patch"))
                }
                return
            }
            let local = (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data()
            if !tool.isEmpty {
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent("macsvn-base-\(UUID().uuidString)-\(name)")
                try? base.stdout.write(to: temp)
                let task = Process()
                task.executableURL = URL(fileURLWithPath: tool)
                task.arguments = [temp.path, path]
                try? task.run()
                return
            }
            if base.stdout.prefix(8000).contains(0) || local.prefix(8000).contains(0) {
                self.show(TextWindow(title: "比较 — \(name)", text: "二进制文件不同（BASE: \(base.stdout.count) 字节，工作副本: \(local.count) 字节）。"))
                return
            }
            let left = String(data: base.stdout, encoding: .utf8) ?? ""
            let right = String(data: local, encoding: .utf8) ?? ""
            self.show(DiffWindow(
                title: "比较 — \(name)",
                leftTitle: "BASE 版本",
                left: left,
                rightTitle: "工作副本",
                right: right,
                onExportPatch: { [weak self] in
                    self?.createPatch(paths: [path], root: cwd)
                }
            ))
        }
    }

    func showTwoDiff(_ old: String, _ new: String, cwd: URL) {
        let oldData = (try? Data(contentsOf: URL(fileURLWithPath: old))) ?? Data()
        let newData = (try? Data(contentsOf: URL(fileURLWithPath: new))) ?? Data()
        if !isDirectory(old), !isDirectory(new),
           !oldData.prefix(8000).contains(0), !newData.prefix(8000).contains(0),
           let left = String(data: oldData, encoding: .utf8),
           let right = String(data: newData, encoding: .utf8) {
            let lName = URL(fileURLWithPath: old).lastPathComponent
            let rName = URL(fileURLWithPath: new).lastPathComponent
            show(DiffWindow(title: "比较：\(lName) ↔ \(rName)", leftTitle: lName, left: left, rightTitle: rName, right: right))
            return
        }
        launch(title: "比较", actionArgs: SvnCommands.diffTwo(old: old, new: new), cwd: cwd, write: false, password: nil, username: nil, trust: false, promptsLeft: 2, quiet: true) { [weak self] result in
            self?.show(UnifiedDiffWindow(title: "比较两者", diffText: result.combinedText))
        }
    }

    func copyURL(_ paths: [String]) {
        guard let path = paths.first else { return }
        let cwd = isDirectory(path)
            ? URL(fileURLWithPath: path)
            : URL(fileURLWithPath: path).deletingLastPathComponent()
        launch(title: "复制 URL", actionArgs: SvnCommands.info([path]), cwd: cwd, write: false, password: nil, username: nil, trust: false, promptsLeft: 2, quiet: true) { [weak self] result in
            guard result.code == 0, let info = SvnXML.parseInfo(result.stdoutText), !info.url.isEmpty else {
                Dialog.info("复制 URL", result.combinedText)
                return
            }
            let readableURL = URLDisplay.decode(info.url)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(readableURL, forType: .string)
            self?.main?.setStatus("已复制 URL：\(readableURL)")
        }
    }

    func refresh(_ paths: [String]) {
        guard let database else { return }
        let roots = Set(paths.compactMap { database.workingCopy(containing: $0)?.path })
        if roots.isEmpty {
            database.loadWorkingCopies().forEach { monitor?.scan(root: $0.path, force: true) }
        } else {
            roots.forEach { monitor?.scan(root: $0, force: true) }
        }
    }

    func showCheckout(initialURL: String = "") {
        let window = CheckoutWindow(initialURL: initialURL) { [weak self] url, revision, depth, parent, name in
            guard RevisionInput.isValid(revision) || revision.isEmpty else {
                Dialog.info("修订版本无效", "只接受数字或 {日期}。")
                return
            }
            let target = URL(fileURLWithPath: parent).appendingPathComponent(name).path
            self?.launch(title: "检出", actionArgs: SvnCommands.checkout(url: url, target: target, revision: revision.isEmpty ? nil : revision, depth: depth), cwd: URL(fileURLWithPath: parent), write: true, password: nil, username: nil, trust: false, promptsLeft: 2) { result in
                guard result.code == 0 else { return }
                self?.register(paths: [target])
            }
        }
        show(window)
    }

    func withPaths(_ invocation: CommandInvocation, _ paths: [String], then: @escaping ([String]) -> Void) {
        guard let database else { return }
        let configured = database.loadSettings().asksForPaths(invocation.action)
        let ask = invocation.shift ? !configured : configured
        guard ask else {
            then(paths)
            return
        }
        let window = PathPickWindow(paths: paths) { chosen in
            if let chosen, !chosen.isEmpty { then(chosen) }
        }
        show(window)
    }


    func runUpdate(paths: [String], revision: String?, cwd: URL) {
        guard !paths.isEmpty else { return }
        let normalizedPaths = paths.map(PathID.normalize)
        let targetTitle: String
        let displayBasePath: String
        let targetSubtitle: String
        if normalizedPaths.count == 1 {
            let only = normalizedPaths[0]
            targetTitle = URL(fileURLWithPath: only).lastPathComponent
            displayBasePath = isDirectory(only) ? only : PathID.normalize(cwd.path)
            targetSubtitle = revision.map { "\(only) · 目标版本 \($0)" } ?? only
        } else {
            targetTitle = "\(cwd.lastPathComponent)（\(normalizedPaths.count) 项）"
            displayBasePath = PathID.normalize(cwd.path)
            targetSubtitle = revision.map { "\(cwd.path)（共 \(normalizedPaths.count) 项）· 目标版本 \($0)" }
                ?? "\(cwd.path)（共 \(normalizedPaths.count) 项）"
        }
        let title = revision.map { "更新至 \($0)" } ?? "更新"
        var updateWindow: UpdateWindow?
        launch(
            title: title,
            actionArgs: SvnCommands.update(normalizedPaths, revision: revision),
            cwd: cwd,
            write: true,
            password: nil,
            username: nil,
            trust: false,
            promptsLeft: 2,
            quiet: true,
            onStart: { [weak self] task, command in
                guard let self else { return }
                if let existing = updateWindow {
                    existing.beginAttempt(command: command, isRetry: true) { task.cancel() }
                } else {
                    let win = UpdateWindow(
                        targetTitle: targetTitle,
                        targetSubtitle: targetSubtitle,
                        displayBasePath: displayBasePath,
                        cwd: cwd,
                        command: command,
                        onStop: { task.cancel() }
                    )
                    updateWindow = win
                    self.show(win)
                }
            },
            onChunk: { chunk in
                updateWindow?.appendChunk(chunk)
            },
            finish: { [weak self] result in
                guard let self else { return }
                self.monitor?.scan(root: cwd.path)
                let summary = UpdateOutput.parse(result.combinedText, cwd: cwd)
                updateWindow?.finish(result: result, summary: summary)
                if result.cancelled {
                    self.main?.setStatus("更新已停止")
                } else if result.code != 0 {
                    self.main?.setStatus("更新失败（退出码 \(result.code)）")
                } else if summary.hasChanges {
                    var text = "已更新 \(summary.entries.count) 项"
                    if let rev = summary.revision { text += "，当前 r\(rev)" }
                    self.main?.setStatus(text)
                } else if let rev = summary.revision {
                    self.main?.setStatus("已是最新（r\(rev)）")
                } else {
                    self.main?.setStatus("已是最新")
                }
                updateWindow = nil
            }
        )
    }

    func paste(paths: [String], root: URL) {
        guard let database else { return }
        let clip = database.loadClipboard()
        guard !clip.paths.isEmpty else {
            Dialog.info("粘贴", "先用「复制/移动」里的「复制到剪贴板」或「剪切到剪贴板」。")
            return
        }
        guard let target = paths.first else { return }
        guard isDirectory(target) else {
            Dialog.info("粘贴", "请选中一个文件夹作为目标。")
            return
        }
        let sources = clip.paths.filter { PathID.normalize($0) != PathID.normalize(target) }
        guard !sources.isEmpty else {
            Dialog.info("来源和目标相同", "无法粘贴到同一目录。")
            return
        }
        let args = clip.isMove
            ? SvnCommands.move(sources, to: target)
            : SvnCommands.copy(sources, to: target)
        let title = clip.isMove ? "移动" : "复制"
        launch(title: title, actionArgs: args, cwd: root, write: true, password: nil, username: nil, trust: false, promptsLeft: 2) { [weak self] result in
            guard result.code == 0 else { return }
            var cleared = database.loadClipboard()
            cleared.paths = []
            database.saveClipboard(cleared)
            self?.monitor?.scan(root: root.path)
        }
    }

}
