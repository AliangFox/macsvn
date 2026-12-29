import AppKit

final class ChangesWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    struct Handlers {
        var onDiff: (StatusEntry) -> Void
        var onCommit: ([String]) -> Void
        var onAdd: ([String]) -> Void
        var onRevert: ([String]) -> Void
        var onResolve: ([String]) -> Void
        var onShelve: ([String]) -> Void
        var onCreatePatch: ([String]) -> Void
        var onRefresh: (@escaping ([StatusEntry]) -> Void) -> Void
    }

    private let rootPath: String
    private var allEntries: [StatusEntry]
    private var visibleEntries: [StatusEntry] = []
    private let handlers: Handlers

    private let filterSegment = NSSegmentedControl(labels: ["全部", "已修改", "未跟踪", "有冲突"], trackingMode: .selectOne, target: nil, action: nil)
    private let countLabel = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private var selectionButtons: [NSButton] = []

    init(rootPath: String, entries: [StatusEntry], handlers: Handlers) {
        self.rootPath = PathID.normalize(rootPath)
        self.allEntries = entries
        self.handlers = handlers

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 500),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "检视修改 — \(URL(fileURLWithPath: rootPath).lastPathComponent)"
        window.minSize = NSSize(width: 680, height: 360)
        super.init(window: window)

        filterSegment.selectedSegment = 0
        filterSegment.target = self
        filterSegment.action = #selector(filterChanged)

        countLabel.font = NSFont.systemFont(ofSize: 12)
        countLabel.textColor = .secondaryLabelColor

        let refreshBtn = NSButton(title: "刷新", target: self, action: #selector(refreshAction))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let topBar = NSStackView(views: [filterSegment, countLabel, spacer, refreshBtn])
        topBar.orientation = .horizontal
        topBar.spacing = 10

        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.rowHeight = 24
        table.doubleAction = #selector(diffAction)
        table.target = self

        let statusCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item"))
        statusCol.title = "状态"
        statusCol.width = 90
        let pathCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("path"))
        pathCol.title = "相对路径"
        pathCol.width = 680
        table.addTableColumn(statusCol)
        table.addTableColumn(pathCol)

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        let ops: [(String, Selector)] = [
            ("比较", #selector(diffAction)),
            ("提交…", #selector(commitAction)),
            ("增加", #selector(addAction)),
            ("恢复…", #selector(revertAction)),
            ("解决冲突…", #selector(resolveAction)),
            ("搁置…", #selector(shelveAction)),
            ("创建补丁…", #selector(patchAction)),
            ("在访达中显示", #selector(revealAction))
        ]
        let buttons = ops.map { title, action -> NSButton in
            let btn = NSButton(title: title, target: self, action: action)
            selectionButtons.append(btn)
            return btn
        }
        let bottomBar = NSStackView(views: buttons)
        bottomBar.orientation = .horizontal
        bottomBar.spacing = 6

        let root = NSStackView(views: [topBar, scroll, bottomBar])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        root.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = root
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor),
            root.topAnchor.constraint(equalTo: window.contentView!.topAnchor),
            root.bottomAnchor.constraint(equalTo: window.contentView!.bottomAnchor),
            topBar.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -24),
            scroll.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -24)
        ])

        applyFilter()
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func numberOfRows(in tableView: NSTableView) -> Int { visibleEntries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = visibleEntries[row]
        if tableColumn?.identifier.rawValue == "item" {
            let field = NSTextField(labelWithString: entry.chineseLabel)
            field.textColor = StatusColor.color(for: entry.item)
            field.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            return field
        }
        let rel = Self.relative(entry.path, to: rootPath)
        let field = NSTextField(labelWithString: rel)
        field.lineBreakMode = .byTruncatingMiddle
        field.font = NSFont.systemFont(ofSize: 12)
        return field
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateButtons()
    }

    private func applyFilter() {
        switch filterSegment.selectedSegment {
        case 1:
            visibleEntries = allEntries.filter { ["modified", "added", "deleted", "replaced", "missing"].contains($0.item) }
        case 2:
            visibleEntries = allEntries.filter { $0.item == "unversioned" }
        case 3:
            visibleEntries = allEntries.filter { $0.item == "conflicted" || $0.badge == .conflict }
        default:
            visibleEntries = allEntries
        }
        countLabel.stringValue = visibleEntries.isEmpty ? "工作副本干净，没有改动" : "共 \(visibleEntries.count) 项"
        table.reloadData()
        updateButtons()
    }

    private func selectedEntries() -> [StatusEntry] {
        var rows = table.selectedRowIndexes
        if rows.isEmpty, table.clickedRow >= 0 {
            rows = IndexSet(integer: table.clickedRow)
        }
        return rows.compactMap { visibleEntries.indices.contains($0) ? visibleEntries[$0] : nil }
    }

    private func updateButtons() {
        let hasSel = !table.selectedRowIndexes.isEmpty
        selectionButtons.forEach { $0.isEnabled = hasSel }
    }

    private static func relative(_ path: String, to root: String) -> String {
        if path == root { return "." }
        let prefix = root + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }

    @objc private func filterChanged() { applyFilter() }
    @objc private func diffAction() {
        guard let first = selectedEntries().first else { return }
        handlers.onDiff(first)
    }
    @objc private func commitAction() {
        let paths = selectedEntries().map(\.path)
        guard !paths.isEmpty else { return }
        handlers.onCommit(paths)
    }
    @objc private func addAction() {
        let paths = selectedEntries().filter { $0.item == "unversioned" }.map(\.path)
        guard !paths.isEmpty else { Dialog.info("增加", "请先选择未跟踪的文件。"); return }
        handlers.onAdd(paths)
    }
    @objc private func revertAction() {
        let paths = selectedEntries().map(\.path)
        guard !paths.isEmpty else { return }
        handlers.onRevert(paths)
    }
    @objc private func resolveAction() {
        let paths = selectedEntries().map(\.path)
        guard !paths.isEmpty else { return }
        handlers.onResolve(paths)
    }
    @objc private func shelveAction() {
        let paths = selectedEntries().map(\.path)
        guard !paths.isEmpty else { return }
        handlers.onShelve(paths)
    }
    @objc private func patchAction() {
        let paths = selectedEntries().map(\.path)
        guard !paths.isEmpty else { return }
        handlers.onCreatePatch(paths)
    }
    @objc private func revealAction() {
        let urls = selectedEntries().map { URL(fileURLWithPath: $0.path) }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }
    @objc private func refreshAction() {
        handlers.onRefresh { [weak self] updated in
            self?.allEntries = updated
            self?.applyFilter()
        }
    }
}

/// 统一的更新进度与结果窗口：点击「更新」立即弹出，实时流式显示变更条目，结束时明确展示更新清单、已是最新、已停止或失败详情。
