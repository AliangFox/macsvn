import AppKit

final class LogWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private var allEntries: [LogEntry]
    private var filteredEntries: [LogEntry]
    private let onDiff: (LogEntry) -> Void
    private let onUpdateToRev: ((String) -> Void)?
    private let onLoadMore: ((String, @escaping ([LogEntry]) -> Void) -> Void)?

    private let searchField = NSSearchField()
    private let countLabel = NSTextField(labelWithString: "")
    private let loadMoreBtn = NSButton(title: "加载更多", target: nil, action: nil)
    private let diffBtn = NSButton(title: "查看此次差异", target: nil, action: nil)
    private let updateToBtn = NSButton(title: "更新到此版本", target: nil, action: nil)

    private let table = NSTableView()
    private let messageView = NSTextView()
    private let pathsTable = NSTableView()
    private var selectedPaths: [String] = []

    init(
        title: String = "日志",
        entries: [LogEntry],
        onDiff: @escaping (LogEntry) -> Void,
        onUpdateToRev: ((String) -> Void)? = nil,
        onLoadMore: ((String, @escaping ([LogEntry]) -> Void) -> Void)? = nil
    ) {
        self.allEntries = entries
        self.filteredEntries = entries
        self.onDiff = onDiff
        self.onUpdateToRev = onUpdateToRev
        self.onLoadMore = onLoadMore

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 600),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.minSize = NSSize(width: 680, height: 420)
        super.init(window: window)

        searchField.placeholderString = "按版本号、作者、提交说明或路径过滤…"
        searchField.delegate = self
        searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true

        countLabel.font = NSFont.systemFont(ofSize: 11)
        countLabel.textColor = .secondaryLabelColor

        loadMoreBtn.target = self
        loadMoreBtn.action = #selector(loadMore)
        loadMoreBtn.isHidden = onLoadMore == nil

        diffBtn.target = self
        diffBtn.action = #selector(openSelectedDiff)
        diffBtn.isEnabled = false

        updateToBtn.target = self
        updateToBtn.action = #selector(updateToSelected)
        updateToBtn.isEnabled = false
        updateToBtn.isHidden = onUpdateToRev == nil

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let topBar = NSStackView(views: [searchField, countLabel, spacer, diffBtn, updateToBtn, loadMoreBtn])
        topBar.orientation = .horizontal
        topBar.spacing = 8

        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 24
        table.doubleAction = #selector(openSelectedDiff)
        table.target = self
        for (id, heading, width) in [("rev", "版本", 72), ("author", "作者", 110), ("date", "日期", 155), ("msg", "提交说明", 480)] {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.title = heading
            col.width = CGFloat(width)
            table.addTableColumn(col)
        }
        let tableScroll = NSScrollView()
        tableScroll.documentView = table
        tableScroll.hasVerticalScroller = true
        tableScroll.borderType = .bezelBorder

        messageView.isEditable = false
        messageView.isSelectable = true
        messageView.font = NSFont.systemFont(ofSize: 12)
        messageView.textContainerInset = NSSize(width: 6, height: 6)
        let msgScroll = NSScrollView()
        msgScroll.documentView = messageView
        msgScroll.hasVerticalScroller = true
        msgScroll.borderType = .bezelBorder
        msgScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 70).isActive = true

        pathsTable.dataSource = self
        pathsTable.delegate = self
        pathsTable.rowHeight = 22
        pathsTable.doubleAction = #selector(openSelectedDiff)
        pathsTable.target = self
        let actCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("p_act"))
        actCol.title = "动作"
        actCol.width = 48
        let pathCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("p_path"))
        pathCol.title = "变更路径"
        pathCol.width = 760
        pathsTable.addTableColumn(actCol)
        pathsTable.addTableColumn(pathCol)
        let pathsScroll = NSScrollView()
        pathsScroll.documentView = pathsTable
        pathsScroll.hasVerticalScroller = true
        pathsScroll.borderType = .bezelBorder

        let detailSplit = NSSplitView()
        detailSplit.isVertical = false
        detailSplit.dividerStyle = .thin
        detailSplit.addArrangedSubview(msgScroll)
        detailSplit.addArrangedSubview(pathsScroll)

        let mainSplit = NSSplitView()
        mainSplit.isVertical = false
        mainSplit.dividerStyle = .thin
        mainSplit.addArrangedSubview(tableScroll)
        mainSplit.addArrangedSubview(detailSplit)

        let root = NSStackView(views: [topBar, mainSplit])
        root.orientation = .vertical
        root.spacing = 8
        root.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        root.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = root
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor),
            root.topAnchor.constraint(equalTo: window.contentView!.topAnchor),
            root.bottomAnchor.constraint(equalTo: window.contentView!.bottomAnchor),
            topBar.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -24),
            mainSplit.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -24),
            tableScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 240)
        ])

        updateCountLabel()
        if !filteredEntries.isEmpty {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            updateDetailPane()
        }
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === table ? filteredEntries.count : selectedPaths.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === table {
            let entry = filteredEntries[row]
            let id = tableColumn?.identifier.rawValue ?? ""
            let value: String
            switch id {
            case "rev": value = "r\(entry.revision)"
            case "author": value = entry.author
            case "date": value = Self.formatDate(entry.date)
            default: value = entry.message.replacingOccurrences(of: "\n", with: " ")
            }
            let field = NSTextField(labelWithString: value)
            field.lineBreakMode = .byTruncatingTail
            field.font = id == "rev" ? NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium) : NSFont.systemFont(ofSize: 12)
            return field
        } else {
            let raw = selectedPaths[row]
            let parts = raw.split(separator: " ", maxSplits: 1).map(String.init)
            let act = parts.first ?? ""
            let path = parts.count > 1 ? parts[1] : raw
            let isAct = tableColumn?.identifier.rawValue == "p_act"
            let field = NSTextField(labelWithString: isAct ? act : path)
            field.font = NSFont.monospacedSystemFont(ofSize: 12, weight: isAct ? .bold : .regular)
            field.textColor = isAct ? StatusColor.color(for: act) : .labelColor
            field.lineBreakMode = .byTruncatingMiddle
            return field
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if (notification.object as? NSTableView) === table {
            updateDetailPane()
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        applyFilter()
    }

    private func applyFilter() {
        let q = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty {
            filteredEntries = allEntries
        } else {
            filteredEntries = allEntries.filter { entry in
                entry.revision.lowercased().contains(q)
                    || entry.author.lowercased().contains(q)
                    || entry.message.lowercased().contains(q)
                    || entry.paths.contains { $0.lowercased().contains(q) }
            }
        }
        table.reloadData()
        updateCountLabel()
        updateDetailPane()
    }

    private func updateCountLabel() {
        countLabel.stringValue = "共 \(filteredEntries.count) 条"
    }

    private func updateDetailPane() {
        let row = table.selectedRow
        guard row >= 0, row < filteredEntries.count else {
            messageView.string = ""
            selectedPaths = []
            pathsTable.reloadData()
            diffBtn.isEnabled = false
            updateToBtn.isEnabled = false
            return
        }
        let entry = filteredEntries[row]
        messageView.string = "r\(entry.revision)  ·  \(entry.author)  ·  \(Self.formatDate(entry.date))\n\n\(entry.message)"
        selectedPaths = entry.paths
        pathsTable.reloadData()
        diffBtn.isEnabled = true
        updateToBtn.isEnabled = true
    }

    private static func formatDate(_ iso: String) -> String {
        if iso.count >= 19 {
            return String(iso.prefix(19)).replacingOccurrences(of: "T", with: " ")
        }
        return iso
    }

    @objc private func openSelectedDiff() {
        let row = table.selectedRow >= 0 ? table.selectedRow : table.clickedRow
        guard row >= 0, row < filteredEntries.count else { return }
        onDiff(filteredEntries[row])
    }

    @objc private func updateToSelected() {
        let row = table.selectedRow
        guard row >= 0, row < filteredEntries.count else { return }
        onUpdateToRev?(filteredEntries[row].revision)
    }

    @objc private func loadMore() {
        guard let lastRev = allEntries.last?.revision, let revNum = Int(lastRev), revNum > 1 else {
            loadMoreBtn.isEnabled = false
            return
        }
        loadMoreBtn.isEnabled = false
        onLoadMore?("\(revNum - 1)") { [weak self] more in
            guard let self else { return }
            self.loadMoreBtn.isEnabled = !more.isEmpty
            let existing = Set(self.allEntries.map(\.revision))
            let fresh = more.filter { !existing.contains($0.revision) }
            self.allEntries.append(contentsOf: fresh)
            self.applyFilter()
        }
    }
}

/// 可直接操作的「检视修改 / 工作副本状态浏览器」。
