import AppKit
import UniformTypeIdentifiers

final class ShelvesWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    struct Handlers {
        var onDiff: (String) -> Void
        var onUnshelve: (String, @escaping ([ShelfItem]) -> Void) -> Void
        var onDrop: (String, @escaping ([ShelfItem]) -> Void) -> Void
        var onRefresh: (@escaping ([ShelfItem]) -> Void) -> Void
    }

    private var items: [ShelfItem]
    private let handlers: Handlers
    private let table = NSTableView()
    private var opButtons: [NSButton] = []

    init(rootPath: String, items: [ShelfItem], handlers: Handlers) {
        self.items = items
        self.handlers = handlers

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 380),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "搁置项管理 — \(URL(fileURLWithPath: rootPath).lastPathComponent)"
        super.init(window: window)

        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 24
        table.doubleAction = #selector(diffAction)
        table.target = self
        let nameCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        nameCol.title = "搁置名称"
        nameCol.width = 180
        let descCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("summary"))
        descCol.title = "详情"
        descCol.width = 410
        table.addTableColumn(nameCol)
        table.addTableColumn(descCol)

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        let diffBtn = NSButton(title: "查看差异", target: self, action: #selector(diffAction))
        let unshelveBtn = NSButton(title: "恢复到工作副本", target: self, action: #selector(unshelveAction))
        let dropBtn = NSButton(title: "丢弃搁置", target: self, action: #selector(dropAction))
        let refreshBtn = NSButton(title: "刷新", target: self, action: #selector(refreshAction))
        opButtons = [diffBtn, unshelveBtn, dropBtn]
        opButtons.forEach { $0.isEnabled = false }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [diffBtn, unshelveBtn, dropBtn, spacer, refreshBtn])
        bar.orientation = .horizontal
        bar.spacing = 8

        let root = NSStackView(views: [scroll, bar])
        root.orientation = .vertical
        root.spacing = 10
        root.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        root.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = root
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor),
            root.topAnchor.constraint(equalTo: window.contentView!.topAnchor),
            root.bottomAnchor.constraint(equalTo: window.contentView!.bottomAnchor),
            scroll.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -24),
            bar.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -24)
        ])
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = items[row]
        let text = tableColumn?.identifier.rawValue == "name" ? item.name : item.summary
        let field = NSTextField(labelWithString: text)
        field.lineBreakMode = .byTruncatingTail
        return field
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let enabled = table.selectedRow >= 0 && table.selectedRow < items.count
        opButtons.forEach { $0.isEnabled = enabled }
    }

    private func selectedName() -> String? {
        let row = table.selectedRow >= 0 ? table.selectedRow : table.clickedRow
        guard row >= 0, row < items.count else { return nil }
        return items[row].name
    }

    @objc private func diffAction() {
        guard let name = selectedName() else { return }
        handlers.onDiff(name)
    }

    @objc private func unshelveAction() {
        guard let name = selectedName() else { return }
        handlers.onUnshelve(name) { [weak self] updated in
            self?.items = updated
            self?.table.reloadData()
        }
    }

    @objc private func dropAction() {
        guard let name = selectedName() else { return }
        guard Dialog.confirm("丢弃搁置项", "确定永久删除搁置项「\(name)」？此操作不可撤销。", ok: "删除") else { return }
        handlers.onDrop(name) { [weak self] updated in
            self?.items = updated
            self?.table.reloadData()
        }
    }

    @objc private func refreshAction() {
        handlers.onRefresh { [weak self] updated in
            self?.items = updated
            self?.table.reloadData()
        }
    }
}

/// 逐行追溯（Blame / Annotate）窗口。
final class BlameWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let lines: [BlameLine]
    private let table = NSTableView()

    init(filePath: String, lines: [BlameLine]) {
        self.lines = lines
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 580),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "追溯 — \(URL(fileURLWithPath: filePath).lastPathComponent)"
        super.init(window: window)

        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 20
        table.gridStyleMask = [.solidVerticalGridLineMask]

        let cols: [(String, String, CGFloat)] = [
            ("line", "行", 48),
            ("rev", "版本", 66),
            ("author", "作者", 100),
            ("date", "日期", 100),
            ("code", "代码内容", 610)
        ]
        for (id, heading, width) in cols {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.title = heading
            col.width = width
            table.addTableColumn(col)
        }

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = scroll
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: window.contentView!.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: window.contentView!.bottomAnchor)
        ])
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func numberOfRows(in tableView: NSTableView) -> Int { lines.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = lines[row]
        let id = tableColumn?.identifier.rawValue ?? ""
        let text: String
        var color: NSColor = .labelColor
        switch id {
        case "line":
            text = "\(item.lineNumber)"
            color = .secondaryLabelColor
        case "rev":
            text = item.revision.isEmpty ? "—" : "r\(item.revision)"
            color = .systemBlue
        case "author":
            text = item.author
            color = .secondaryLabelColor
        case "date":
            text = String(item.date.prefix(10))
            color = .secondaryLabelColor
        default:
            text = item.content
        }
        let field = NSTextField(labelWithString: text)
        field.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        if id == "line" { field.alignment = .right }
        return field
    }
}

/// 创建本地版本库对话框（对应文档「创建本地版本库」）。
final class CreateRepoWindow: NSWindowController {
    private let pathField = NSTextField()
    private let layoutBox = NSButton(checkboxWithTitle: "创建标准目录布局（/trunk、/branches、/tags）", target: nil, action: nil)
    private let msgField = NSTextField()
    private let onCreate: (_ path: String, _ createLayout: Bool, _ layoutMessage: String) -> Void

    init(initialPath: String = "", onCreate: @escaping (_ path: String, _ createLayout: Bool, _ layoutMessage: String) -> Void) {
        self.onCreate = onCreate
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 215),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "创建本地版本库"
        super.init(window: window)

        pathField.stringValue = initialPath.isEmpty
            ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("svn-repo").path
            : initialPath
        layoutBox.state = .on
        msgField.stringValue = "Initial repository layout"

        let browse = NSButton(title: "选择…", target: self, action: #selector(browse))
        let pathRow = NSStackView(views: [pathField, browse])
        pathRow.orientation = .horizontal
        pathRow.spacing = 6

        let ok = NSButton(title: "创建", target: self, action: #selector(confirm))
        ok.keyEquivalent = "\r"
        let cancel = NSButton(title: "取消", target: self, action: #selector(cancelAction))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [spacer, cancel, ok])
        footer.orientation = .horizontal
        footer.spacing = 8

        let stack = NSStackView(views: [
            labeled("目标文件夹", pathRow),
            layoutBox,
            labeled("布局说明", msgField),
            footer
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = stack
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor),
            stack.topAnchor.constraint(equalTo: window.contentView!.topAnchor),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32)
        ])
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func labeled(_ title: String, _ view: NSView) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.alignment = .right
        label.widthAnchor.constraint(equalToConstant: 78).isActive = true
        let row = NSStackView(views: [label, view])
        row.orientation = .horizontal
        row.spacing = 8
        view.widthAnchor.constraint(greaterThanOrEqualToConstant: 420).isActive = true
        return row
    }

    @objc private func browse() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            pathField.stringValue = url.path
        }
    }

    @objc private func confirm() {
        let path = pathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }
        let msg = msgField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        onCreate(path, layoutBox.state == .on, msg.isEmpty ? "Initial layout" : msg)
        close()
    }

    @objc private func cancelAction() { close() }
}
