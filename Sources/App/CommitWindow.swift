import AppKit

private final class CommitTableView: NSTableView {
    var onSpaceToggle: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " ", !selectedRowIndexes.isEmpty {
            onSpaceToggle?()
            return
        }
        super.keyDown(with: event)
    }
}

/// 增强版提交窗口：展示提交 URL、分类快捷勾选、文件图标/扩展名/中文状态、未版本化显隐开关、双击差异或打开、勾选未版本化文件自动 add 后提交。
final class CommitWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate, NSMenuDelegate {
    private let target: CommitTarget
    private let entries: [StatusEntry]
    private let isDirFlags: [Bool]
    private let extensions: [String]
    private var checks: [Bool]
    private var visibleIndices: [Int] = []
    private let history: [String]
    private let onDiff: ((StatusEntry) -> Void)?
    private let onShowLog: (() -> Void)?
    private let onCommit: (
        _ message: String,
        _ pathsToCommit: [String],
        _ unversionedToAdd: [String],
        _ missingToDelete: [String],
        _ onStep: @escaping (String) -> Void,
        _ completion: @escaping (_ succeeded: Bool, _ title: String?, _ detail: String?) -> Void
    ) -> Void

    private let table = CommitTableView()
    private let messageScroll = NSTextView.scrollableTextView()
    private let message: NSTextView
    private let showUnversionedCheck = NSButton(checkboxWithTitle: "显示未版本化文件", target: nil, action: nil)
    private let countLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")
    private let progressSpinner = NSProgressIndicator()
    private let progressLabel = NSTextField(labelWithString: "")
    private let button = NSButton(title: "提交", target: nil, action: nil)
    private let cancelBtn = NSButton(title: "取消", target: nil, action: nil)
    private let contextOpenItem = NSMenuItem(title: "对比差异", action: nil, keyEquivalent: "")
    private let contextRevealItem = NSMenuItem(title: "在访达中显示", action: nil, keyEquivalent: "")
    private var isSubmitting = false
    private var autoCloseWorkItem: DispatchWorkItem?

    private lazy var checkAllBtn = makeQuickButton("全选", #selector(selectAllItems))
    private lazy var checkNoneBtn = makeQuickButton("全不选", #selector(deselectAllItems))
    private lazy var checkUnversionedBtn = makeQuickButton("未版本化", #selector(toggleUnversionedCategory))
    private lazy var checkVersionedBtn = makeQuickButton("已版本化", #selector(toggleVersionedCategory))
    private lazy var checkAddedBtn = makeQuickButton("新增", #selector(toggleAddedCategory))
    private lazy var checkDeletedBtn = makeQuickButton("已删除/缺失", #selector(toggleDeletedCategory))
    private lazy var checkModifiedBtn = makeQuickButton("已修改", #selector(toggleModifiedCategory))
    private lazy var checkFilesBtn = makeQuickButton("文件", #selector(toggleFilesCategory))
    private lazy var checkDirsBtn = makeQuickButton("目录", #selector(toggleDirsCategory))

    init(
        target: CommitTarget,
        entries: [StatusEntry],
        explicitPaths: Set<String> = [],
        history: [String],
        onDiff: ((StatusEntry) -> Void)? = nil,
        onShowLog: (() -> Void)? = nil,
        onCommit: @escaping (
            _ message: String,
            _ pathsToCommit: [String],
            _ unversionedToAdd: [String],
            _ missingToDelete: [String],
            _ onStep: @escaping (String) -> Void,
            _ completion: @escaping (_ succeeded: Bool, _ title: String?, _ detail: String?) -> Void
        ) -> Void
    ) {
        self.target = target
        self.history = history
        self.onDiff = onDiff
        self.onShowLog = onShowLog
        self.onCommit = onCommit
        self.message = messageScroll.documentView as! NSTextView

        let sortedEntries = entries.sorted { lhs, rhs in
            let lhsUnv = lhs.item == "unversioned"
            let rhsUnv = rhs.item == "unversioned"
            if lhsUnv != rhsUnv { return !lhsUnv }
            let lhsRel = target.relativePath(for: lhs.path)
            let rhsRel = target.relativePath(for: rhs.path)
            return lhsRel.localizedStandardCompare(rhsRel) == .orderedAscending
        }
        self.entries = sortedEntries

        let fm = FileManager.default
        let dirs = sortedEntries.map { entry -> Bool in
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: entry.path, isDirectory: &isDir) && isDir.boolValue
        }
        self.isDirFlags = dirs
        self.extensions = sortedEntries.enumerated().map { idx, entry in
            guard !dirs[idx] else { return "" }
            let ext = URL(fileURLWithPath: entry.path).pathExtension
            return ext.isEmpty ? "" : ".\(ext)"
        }
        let normalizedExplicit = Set(explicitPaths.map(PathID.normalize))
        // 冲突项不可直接勾选；未版本化项仅在用户明确右击该路径时预勾选，其余默认不勾选
        self.checks = sortedEntries.map { entry in
            if entry.item == "conflicted" || entry.badge == .conflict {
                return false
            }
            if entry.item == "unversioned" {
                return normalizedExplicit.contains(PathID.normalize(entry.path))
            }
            return true
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        let titleName = URL(fileURLWithPath: target.targetPath).lastPathComponent
        window.title = "提交 — \(titleName)"
        window.minSize = NSSize(width: 660, height: 460)
        window.setFrameAutosaveName("CommitWindowFrame")
        super.init(window: window)

        var sectionViews: [NSView] = []
        if !target.commitToURL.isEmpty {
            let toTitle = NSTextField(labelWithString: "提交至：")
            toTitle.font = NSFont.systemFont(ofSize: 12)
            toTitle.textColor = .secondaryLabelColor
            toTitle.setContentHuggingPriority(.required, for: .horizontal)

            let toURL = NSTextField(labelWithString: target.commitToURL)
            toURL.font = NSFont.boldSystemFont(ofSize: 12.5)
            toURL.isSelectable = true
            toURL.lineBreakMode = .byTruncatingMiddle
            toURL.toolTip = target.targetPath
            toURL.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let toRow = NSStackView(views: [toTitle, toURL])
            toRow.orientation = .horizontal
            toRow.alignment = .centerY
            toRow.spacing = 4
            toRow.setContentHuggingPriority(.required, for: .vertical)
            sectionViews.append(toRow)
        }

        let msgHeader = NSTextField(labelWithString: "提交说明")
        msgHeader.font = NSFont.boldSystemFont(ofSize: 12)
        let popup = NSPopUpButton()
        popup.addItem(withTitle: "最近提交说明…")
        history.forEach { popup.addItem(withTitle: $0.replacingOccurrences(of: "\n", with: " ")) }
        popup.target = self
        popup.action = #selector(useHistory(_:))
        let spacer1 = NSView()
        spacer1.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let msgBar = NSStackView(views: [msgHeader, spacer1, popup])
        msgBar.orientation = .horizontal
        msgBar.alignment = .centerY
        msgBar.setContentHuggingPriority(.required, for: .vertical)
        sectionViews.append(msgBar)

        message.isEditable = true
        message.isSelectable = true
        message.font = NSFont.systemFont(ofSize: 13)
        message.delegate = self
        message.isRichText = false
        message.textContainerInset = NSSize(width: 6, height: 6)
        message.isHorizontallyResizable = false
        message.textContainer?.widthTracksTextView = true
        messageScroll.hasVerticalScroller = true
        messageScroll.hasHorizontalScroller = false
        messageScroll.borderType = .bezelBorder
        messageScroll.setContentHuggingPriority(.required, for: .vertical)
        messageScroll.heightAnchor.constraint(equalToConstant: 108).isActive = true
        sectionViews.append(messageScroll)

        let changesHeader = NSTextField(labelWithString: "改动列表（双击可对比差异或打开文件）：")
        changesHeader.font = NSFont.boldSystemFont(ofSize: 12)
        changesHeader.setContentHuggingPriority(.required, for: .vertical)
        sectionViews.append(changesHeader)

        let checkTitle = NSTextField(labelWithString: "选择：")
        checkTitle.font = NSFont.systemFont(ofSize: 12)
        checkTitle.textColor = .secondaryLabelColor
        let checkSpacer = NSView()
        checkSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let quickBar = NSStackView(views: [
            checkTitle,
            checkAllBtn, checkNoneBtn,
            checkUnversionedBtn, checkVersionedBtn,
            checkAddedBtn, checkDeletedBtn, checkModifiedBtn,
            checkFilesBtn, checkDirsBtn,
            checkSpacer
        ])
        quickBar.orientation = .horizontal
        quickBar.alignment = .centerY
        quickBar.spacing = 6
        quickBar.setContentHuggingPriority(.required, for: .vertical)
        sectionViews.append(quickBar)

        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.rowHeight = 24
        table.columnAutoresizingStyle = .sequentialColumnAutoresizingStyle
        table.doubleAction = #selector(openDoubleClickedRow)
        table.target = self
        table.onSpaceToggle = { [weak self] in self?.toggleSelectedRows() }

        let menu = NSMenu()
        menu.delegate = self
        contextOpenItem.target = self
        contextOpenItem.action = #selector(openClickedRowFromMenu)
        contextRevealItem.target = self
        contextRevealItem.action = #selector(revealClickedRow)
        menu.addItem(contextOpenItem)
        menu.addItem(contextRevealItem)
        table.menu = menu

        let checkCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("check"))
        checkCol.title = ""
        checkCol.width = 28
        checkCol.minWidth = 28
        checkCol.maxWidth = 28
        checkCol.resizingMask = []

        let pathCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("path"))
        pathCol.title = "路径"
        pathCol.width = 450
        pathCol.minWidth = 220
        pathCol.resizingMask = .autoresizingMask

        let extCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ext"))
        extCol.title = "扩展名"
        extCol.width = 76
        extCol.minWidth = 60
        extCol.resizingMask = .userResizingMask

        let itemCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item"))
        itemCol.title = "状态"
        itemCol.width = 92
        itemCol.minWidth = 72
        itemCol.resizingMask = .userResizingMask

        table.addTableColumn(checkCol)
        table.addTableColumn(pathCol)
        table.addTableColumn(extCol)
        table.addTableColumn(itemCol)
        table.autosaveName = "CommitWindowFileTable"
        table.autosaveTableColumns = true

        let tableScroll = NSScrollView()
        tableScroll.documentView = table
        tableScroll.hasVerticalScroller = true
        tableScroll.borderType = .bezelBorder
        tableScroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        tableScroll.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        tableScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
        sectionViews.append(tableScroll)

        showUnversionedCheck.target = self
        showUnversionedCheck.action = #selector(toggleShowUnversioned)
        showUnversionedCheck.state = .on
        countLabel.font = NSFont.systemFont(ofSize: 11.5)
        countLabel.textColor = .secondaryLabelColor
        countLabel.alignment = .right
        let optionsSpacer = NSView()
        optionsSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let optionsRow = NSStackView(views: [showUnversionedCheck, optionsSpacer, countLabel])
        optionsRow.orientation = .horizontal
        optionsRow.alignment = .centerY
        optionsRow.setContentHuggingPriority(.required, for: .vertical)
        sectionViews.append(optionsRow)

        hintLabel.font = NSFont.systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor

        progressSpinner.style = .spinning
        progressSpinner.controlSize = .small
        progressSpinner.isDisplayedWhenStopped = false
        progressSpinner.isHidden = true

        progressLabel.font = NSFont.systemFont(ofSize: 11.5)
        progressLabel.textColor = .labelColor
        progressLabel.isHidden = true

        var footerLeft: [NSView] = []
        if onShowLog != nil {
            let logBtn = NSButton(title: "显示日志…", target: self, action: #selector(showLogAction))
            logBtn.bezelStyle = .rounded
            footerLeft.append(logBtn)
        }
        footerLeft.append(hintLabel)
        footerLeft.append(progressSpinner)
        footerLeft.append(progressLabel)

        button.target = self
        button.action = #selector(commit)
        button.bezelStyle = .rounded
        button.keyEquivalent = "\r"
        button.keyEquivalentModifierMask = [.command]
        cancelBtn.target = self
        cancelBtn.action = #selector(cancel)
        cancelBtn.bezelStyle = .rounded
        let spacer3 = NSView()
        spacer3.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: footerLeft + [spacer3, cancelBtn, button])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 8
        footer.setContentHuggingPriority(.required, for: .vertical)
        sectionViews.append(footer)

        let stack = NSStackView(views: sectionViews)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        window.contentView = container
        container.addSubview(stack)
        var constraints: [NSLayoutConstraint] = [
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ]
        for view in sectionViews where view !== changesHeader {
            constraints.append(view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24))
        }
        NSLayoutConstraint.activate(constraints)

        rebuildVisibleIndices()
        window.center()
        window.initialFirstResponder = message
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func makeQuickButton(_ title: String, _ action: Selector) -> NSButton {
        let btn = NSButton(title: title, target: self, action: action)
        btn.bezelStyle = .recessed
        btn.showsBorderOnlyWhileMouseInside = true
        btn.controlSize = .small
        btn.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        return btn
    }

    func numberOfRows(in tableView: NSTableView) -> Int { visibleIndices.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard visibleIndices.indices.contains(row) else { return nil }
        let entryIndex = visibleIndices[row]
        let entry = entries[entryIndex]
        let cell = NSTableCellView()
        switch tableColumn?.identifier.rawValue {
        case "check":
            let box = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggle(_:)))
            box.tag = entryIndex
            box.state = checks[entryIndex] ? .on : .off
            box.isEnabled = entry.item != "conflicted"
            box.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(box)
            NSLayoutConstraint.activate([
                box.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
                box.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
            return cell
        case "ext":
            let field = NSTextField(labelWithString: extensions[entryIndex])
            field.font = NSFont.systemFont(ofSize: 12)
            field.textColor = .secondaryLabelColor
            field.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(field)
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
            return cell
        case "item":
            let field = NSTextField(labelWithString: entry.chineseLabel)
            field.textColor = StatusColor.color(for: entry.item)
            field.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            field.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(field)
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
            return cell
        default:
            let icon = NSWorkspace.shared.icon(forFile: entry.path)
            icon.size = NSSize(width: 16, height: 16)
            let iconView = NSImageView(image: icon)
            iconView.imageScaling = .scaleProportionallyDown
            iconView.translatesAutoresizingMaskIntoConstraints = false
            let field = NSTextField(labelWithString: target.relativePath(for: entry.path))
            field.lineBreakMode = .byTruncatingMiddle
            field.font = NSFont.systemFont(ofSize: 12)
            field.toolTip = entry.path
            field.translatesAutoresizingMaskIntoConstraints = false
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            cell.addSubview(iconView)
            cell.addSubview(field)
            NSLayoutConstraint.activate([
                iconView.widthAnchor.constraint(equalToConstant: 16),
                iconView.heightAnchor.constraint(equalToConstant: 16),
                iconView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                iconView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                field.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
            return cell
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let row = table.clickedRow
        guard visibleIndices.indices.contains(row) else {
            contextOpenItem.title = "对比差异"
            contextOpenItem.isEnabled = false
            contextRevealItem.isEnabled = false
            return
        }
        let entry = entries[visibleIndices[row]]
        if entry.item == "unversioned" {
            contextOpenItem.title = "打开文件"
        } else if entry.item == "missing" {
            contextOpenItem.title = "对比差异（文件已缺失，无法对比）"
        } else {
            contextOpenItem.title = "对比差异"
        }
        contextOpenItem.isEnabled = entry.item != "missing"
        contextRevealItem.isEnabled = true
    }

    func textDidChange(_ notification: Notification) { refreshState() }

    private func rebuildVisibleIndices() {
        let showUnv = showUnversionedCheck.state == .on
        visibleIndices = entries.indices.filter { idx in
            showUnv || entries[idx].item != "unversioned"
        }
        table.reloadData()
        refreshState()
    }

    private func isCheckable(_ index: Int) -> Bool {
        entries[index].item != "conflicted"
    }

    private func toggleCategory(_ matching: [Int]) {
        guard !matching.isEmpty else { return }
        let shouldCheck = matching.contains { !checks[$0] }
        for idx in matching {
            checks[idx] = shouldCheck
        }
        table.reloadData()
        refreshState()
    }

    private func toggleSelectedRows() {
        let selected = table.selectedRowIndexes
        let matching = selected.compactMap { row -> Int? in
            guard visibleIndices.indices.contains(row) else { return nil }
            let idx = visibleIndices[row]
            return isCheckable(idx) ? idx : nil
        }
        guard !matching.isEmpty else { return }
        let shouldCheck = matching.contains { !checks[$0] }
        for idx in matching {
            checks[idx] = shouldCheck
        }
        table.reloadData()
        table.selectRowIndexes(selected, byExtendingSelection: false)
        refreshState()
    }

    private func openEntry(at row: Int) {
        guard visibleIndices.indices.contains(row) else { return }
        let entry = entries[visibleIndices[row]]
        if entry.item == "unversioned" {
            NSWorkspace.shared.open(URL(fileURLWithPath: entry.path))
        } else if entry.item == "missing" {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.path).deletingLastPathComponent()])
        } else {
            onDiff?(entry)
        }
    }

    @objc private func toggle(_ sender: NSButton) {
        let idx = sender.tag
        guard idx >= 0, idx < checks.count, isCheckable(idx) else { return }
        checks[idx] = sender.state == .on
        refreshState()
    }

    @objc private func toggleShowUnversioned() {
        rebuildVisibleIndices()
    }

    @objc private func selectAllItems() {
        for idx in visibleIndices where isCheckable(idx) {
            checks[idx] = true
        }
        table.reloadData()
        refreshState()
    }

    @objc private func deselectAllItems() {
        for idx in visibleIndices {
            checks[idx] = false
        }
        table.reloadData()
        refreshState()
    }

    @objc private func toggleUnversionedCategory() {
        toggleCategory(visibleIndices.filter { entries[$0].item == "unversioned" })
    }

    @objc private func toggleVersionedCategory() {
        toggleCategory(visibleIndices.filter { entries[$0].item != "unversioned" && isCheckable($0) })
    }

    @objc private func toggleAddedCategory() {
        toggleCategory(visibleIndices.filter { entries[$0].item == "added" })
    }

    @objc private func toggleDeletedCategory() {
        toggleCategory(visibleIndices.filter { entries[$0].item == "deleted" || entries[$0].item == "missing" })
    }

    @objc private func toggleModifiedCategory() {
        toggleCategory(visibleIndices.filter { entries[$0].item == "modified" || entries[$0].item == "replaced" })
    }

    @objc private func toggleFilesCategory() {
        toggleCategory(visibleIndices.filter { !isDirFlags[$0] && isCheckable($0) })
    }

    @objc private func toggleDirsCategory() {
        toggleCategory(visibleIndices.filter { isDirFlags[$0] && isCheckable($0) })
    }

    @objc private func openDoubleClickedRow() {
        openEntry(at: table.clickedRow)
    }

    @objc private func openClickedRowFromMenu() {
        openEntry(at: table.clickedRow)
    }

    @objc private func revealClickedRow() {
        let row = table.clickedRow
        guard visibleIndices.indices.contains(row) else { return }
        let path = entries[visibleIndices[row]].path
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    @objc private func showLogAction() {
        onShowLog?()
    }

    @objc private func useHistory(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem - 1
        guard index >= 0, index < history.count else { return }
        message.string = history[index]
        refreshState()
    }

    @objc private func commit() {
        guard !isSubmitting else { return }
        let text = message.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = visibleIndices.compactMap { checks[$0] ? entries[$0] : nil }
        guard !text.isEmpty, !selected.isEmpty else { return }
        let toAdd = selected.filter { $0.item == "unversioned" }.map(\.path)
        let toDelete = selected.filter { $0.item == "missing" }.map(\.path)
        let allPaths = selected.map(\.path)
        setSubmitting(true, status: "正在提交…")
        onCommit(
            text,
            allPaths,
            toAdd,
            toDelete,
            { [weak self] stepText in
                guard let self, self.isSubmitting else { return }
                self.progressLabel.stringValue = stepText
            },
            { [weak self] succeeded, alertTitle, alertDetail in
                guard let self else { return }
                if succeeded {
                    self.progressSpinner.stopAnimation(nil)
                    self.progressSpinner.isHidden = true
                    self.progressLabel.textColor = .systemGreen
                    self.progressLabel.stringValue = alertDetail ?? (alertTitle ?? "✓ 提交成功")
                    self.button.title = "已完成"
                    self.button.isEnabled = false
                    self.cancelBtn.title = "关闭"
                    self.cancelBtn.isEnabled = true
                    self.isSubmitting = false
                    self.autoCloseWorkItem?.cancel()
                    let work = DispatchWorkItem { [weak self] in
                        self?.close()
                    }
                    self.autoCloseWorkItem = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
                } else {
                    self.setSubmitting(false, status: "")
                    if let alertTitle, let alertDetail {
                        Dialog.info(alertTitle, alertDetail)
                    }
                }
            }
        )
    }

    @objc private func cancel() {
        guard !isSubmitting else { return }
        autoCloseWorkItem?.cancel()
        autoCloseWorkItem = nil
        close()
    }

    private func setSubmitting(_ submitting: Bool, status: String) {
        isSubmitting = submitting
        if submitting {
            autoCloseWorkItem?.cancel()
            autoCloseWorkItem = nil
            hintLabel.isHidden = true
            progressSpinner.isHidden = false
            progressSpinner.startAnimation(nil)
            progressLabel.textColor = .labelColor
            progressLabel.stringValue = status
            progressLabel.isHidden = false
            button.title = "提交中…"
            button.isEnabled = false
            cancelBtn.title = "取消"
            cancelBtn.isEnabled = false
            message.isEditable = false
            table.isEnabled = false
            showUnversionedCheck.isEnabled = false
            checkAllBtn.isEnabled = false
            checkNoneBtn.isEnabled = false
            checkUnversionedBtn.isEnabled = false
            checkVersionedBtn.isEnabled = false
            checkAddedBtn.isEnabled = false
            checkDeletedBtn.isEnabled = false
            checkModifiedBtn.isEnabled = false
            checkFilesBtn.isEnabled = false
            checkDirsBtn.isEnabled = false
        } else {
            progressSpinner.stopAnimation(nil)
            progressSpinner.isHidden = true
            progressLabel.isHidden = true
            hintLabel.isHidden = false
            button.title = "提交"
            cancelBtn.isEnabled = true
            message.isEditable = true
            table.isEnabled = true
            showUnversionedCheck.isEnabled = true
            refreshState()
        }
    }

    private func refreshState() {
        if isSubmitting { return }
        let text = message.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedIndices = visibleIndices.filter { checks[$0] }
        let selectedCount = selectedIndices.count
        let selectedUnversioned = selectedIndices.filter { entries[$0].item == "unversioned" }.count
        let selectedMissing = selectedIndices.filter { entries[$0].item == "missing" && !entries[$0].isUncommittedMissing }.count
        let selectedUncommittedMissing = selectedIndices.filter { entries[$0].isUncommittedMissing }.count

        button.isEnabled = !text.isEmpty && selectedCount > 0
        hintLabel.stringValue = text.isEmpty ? "请填写提交说明（⌘+回车提交）" : "⌘+回车提交"
        var notes: [String] = []
        if selectedUnversioned > 0 { notes.append("含 \(selectedUnversioned) 项未版本化，将自动添加") }
        if selectedMissing > 0 { notes.append("含 \(selectedMissing) 项缺失，将标记为删除") }
        if selectedUncommittedMissing > 0 { notes.append("含 \(selectedUncommittedMissing) 项新增后已删除，将撤销增加") }
        if notes.isEmpty {
            countLabel.stringValue = "已选 \(selectedCount) 项，共 \(visibleIndices.count) 项"
        } else {
            countLabel.stringValue = "已选 \(selectedCount) 项（\(notes.joined(separator: "；"))），共 \(visibleIndices.count) 项"
        }

        checkAllBtn.isEnabled = visibleIndices.contains { isCheckable($0) }
        checkNoneBtn.isEnabled = !visibleIndices.isEmpty
        checkUnversionedBtn.isEnabled = visibleIndices.contains { entries[$0].item == "unversioned" }
        checkVersionedBtn.isEnabled = visibleIndices.contains { entries[$0].item != "unversioned" && isCheckable($0) }
        checkAddedBtn.isEnabled = visibleIndices.contains { entries[$0].item == "added" }
        checkDeletedBtn.isEnabled = visibleIndices.contains { entries[$0].item == "deleted" || entries[$0].item == "missing" }
        checkModifiedBtn.isEnabled = visibleIndices.contains { entries[$0].item == "modified" || entries[$0].item == "replaced" }
        checkFilesBtn.isEnabled = visibleIndices.contains { !isDirFlags[$0] && isCheckable($0) }
        checkDirsBtn.isEnabled = visibleIndices.contains { isDirFlags[$0] && isCheckable($0) }
    }
}

