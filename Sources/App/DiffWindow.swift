import AppKit

final class TextWindow: NSWindowController {
    private let textView = NSTextView()
    private var contentText = ""

    convenience init(title: String, text: String) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 480),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = title
        self.init(window: window)
        self.contentText = text

        let copyBtn = NSButton(title: "复制全部", target: self, action: #selector(copyAll))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [spacer, copyBtn])
        bar.orientation = .horizontal

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        textView.isEditable = false
        textView.isSelectable = true
        textView.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.string = text
        scroll.documentView = textView

        let root = NSStackView(views: [bar, scroll])
        root.orientation = .vertical
        root.spacing = 8
        root.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 12, right: 12)
        root.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = root
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor),
            root.topAnchor.constraint(equalTo: window.contentView!.topAnchor),
            root.bottomAnchor.constraint(equalTo: window.contentView!.bottomAnchor),
            bar.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -24),
            scroll.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -24)
        ])
        window.center()
    }

    @objc private func copyAll() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(contentText, forType: .string)
    }
}

/// 语法高亮的 Unified Diff 查看器，支持一键复制与保存为 .patch。
final class UnifiedDiffWindow: NSWindowController {
    private let diffText: String
    private let defaultPatchName: String

    init(title: String, diffText: String, defaultPatchName: String = "changes.patch") {
        self.diffText = diffText
        self.defaultPatchName = defaultPatchName
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 560),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = title
        super.init(window: window)

        let (added, deleted) = Self.countStats(diffText)
        let statLabel = NSTextField(labelWithString: "+\(added) 行 · -\(deleted) 行")
        statLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        statLabel.textColor = .secondaryLabelColor

        let copyBtn = NSButton(title: "复制差异", target: self, action: #selector(copyDiff))
        let saveBtn = NSButton(title: "保存为 .patch…", target: self, action: #selector(savePatch))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [statLabel, spacer, copyBtn, saveBtn])
        bar.orientation = .horizontal
        bar.spacing = 8

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder

        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.textStorage?.setAttributedString(Self.highlight(diffText))
        scroll.documentView = textView

        let root = NSStackView(views: [bar, scroll])
        root.orientation = .vertical
        root.spacing = 8
        root.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 12, right: 12)
        root.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = root
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor),
            root.topAnchor.constraint(equalTo: window.contentView!.topAnchor),
            root.bottomAnchor.constraint(equalTo: window.contentView!.bottomAnchor),
            bar.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -24),
            scroll.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -24)
        ])
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private static func countStats(_ text: String) -> (Int, Int) {
        var added = 0, deleted = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("+") && !line.hasPrefix("+++") { added += 1 }
            else if line.hasPrefix("-") && !line.hasPrefix("---") { deleted += 1 }
        }
        return (added, deleted)
    }

    private static func highlight(_ text: String) -> NSAttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let boldFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .bold)
        let result = NSMutableAttributedString()
        let lines = text.components(separatedBy: "\n")
        for (idx, line) in lines.enumerated() {
            let chunk = idx < lines.count - 1 ? line + "\n" : line
            var attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.labelColor
            ]
            if line.hasPrefix("Index: ") || line.hasPrefix("====") || line.hasPrefix("---") || line.hasPrefix("+++") {
                attrs[.font] = boldFont
                attrs[.backgroundColor] = NSColor.controlBackgroundColor
            } else if line.hasPrefix("@@") {
                attrs[.foregroundColor] = NSColor.systemBlue
                attrs[.backgroundColor] = NSColor.systemBlue.withAlphaComponent(0.10)
            } else if line.hasPrefix("+") {
                attrs[.backgroundColor] = NSColor.systemGreen.withAlphaComponent(0.16)
            } else if line.hasPrefix("-") {
                attrs[.backgroundColor] = NSColor.systemRed.withAlphaComponent(0.16)
            }
            result.append(NSAttributedString(string: chunk, attributes: attrs))
        }
        return result
    }

    @objc private func copyDiff() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(diffText, forType: .string)
    }

    @objc private func savePatch() {
        Dialog.savePatch(defaultName: defaultPatchName, content: diffText)
    }
}

/// 同步滚动、带行号与行级高亮的并排比较窗口。
final class DiffWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let diffResult: DiffResult
    private var visibleRows: [DiffRow] = []
    private let table = NSTableView()
    private let onlyChangesBox = NSButton(checkboxWithTitle: "仅显示改动行", target: nil, action: nil)
    private let onExportPatch: (() -> Void)?

    init(
        title: String,
        leftTitle: String,
        left: String,
        rightTitle: String,
        right: String,
        onExportPatch: (() -> Void)? = nil
    ) {
        self.diffResult = DiffEngine.compute(left: left, right: right)
        self.visibleRows = diffResult.rows
        self.onExportPatch = onExportPatch

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1020, height: 620),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.minSize = NSSize(width: 720, height: 380)
        super.init(window: window)

        let statsText: String
        if diffResult.hasChanges {
            statsText = "+\(diffResult.addedCount) 新增 · -\(diffResult.deletedCount) 删除 · ~\(diffResult.modifiedCount) 修改"
        } else {
            statsText = "文件内容完全一致"
        }
        let statsLabel = NSTextField(labelWithString: statsText)
        statsLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        statsLabel.textColor = diffResult.hasChanges ? .labelColor : .systemGreen

        onlyChangesBox.target = self
        onlyChangesBox.action = #selector(toggleFilter)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        var barViews: [NSView] = [statsLabel, spacer, onlyChangesBox]
        if onExportPatch != nil {
            barViews.append(NSButton(title: "保存为 .patch…", target: self, action: #selector(exportPatch)))
        }
        let bar = NSStackView(views: barViews)
        bar.orientation = .horizontal
        bar.spacing = 10

        table.dataSource = self
        table.delegate = self
        table.rowHeight = 20
        table.intercellSpacing = NSSize(width: 4, height: 0)
        table.gridStyleMask = [.solidVerticalGridLineMask]

        let cols: [(String, String, CGFloat)] = [
            ("lnum", "#", 46),
            ("ltext", leftTitle, 440),
            ("rnum", "#", 46),
            ("rtext", rightTitle, 440)
        ]
        for (id, heading, width) in cols {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.title = heading
            col.width = width
            col.resizingMask = id.hasSuffix("text") ? .userResizingMask : []
            table.addTableColumn(col)
        }

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder

        let root = NSStackView(views: [bar, scroll])
        root.orientation = .vertical
        root.spacing = 8
        root.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 12, right: 12)
        root.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = root
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor),
            root.topAnchor.constraint(equalTo: window.contentView!.topAnchor),
            root.bottomAnchor.constraint(equalTo: window.contentView!.bottomAnchor),
            bar.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -24),
            scroll.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -24)
        ])
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func numberOfRows(in tableView: NSTableView) -> Int { visibleRows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard visibleRows.indices.contains(row) else { return nil }
        let item = visibleRows[row]
        let id = tableColumn?.identifier.rawValue ?? ""

        let text: String
        var bgColor: NSColor?
        var textColor: NSColor = .labelColor

        switch id {
        case "lnum":
            text = item.leftNumber.map(String.init) ?? ""
            textColor = .secondaryLabelColor
        case "rnum":
            text = item.rightNumber.map(String.init) ?? ""
            textColor = .secondaryLabelColor
        case "ltext":
            text = item.leftText
            if item.kind == .deleted { bgColor = NSColor.systemRed.withAlphaComponent(0.18) }
            else if item.kind == .modified { bgColor = NSColor.systemOrange.withAlphaComponent(0.18) }
        default:
            text = item.rightText
            if item.kind == .added { bgColor = NSColor.systemGreen.withAlphaComponent(0.18) }
            else if item.kind == .modified { bgColor = NSColor.systemOrange.withAlphaComponent(0.18) }
        }

        let field = NSTextField(labelWithString: text)
        field.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        field.textColor = textColor
        field.lineBreakMode = .byTruncatingTail
        if id.hasSuffix("num") { field.alignment = .right }
        if let bgColor {
            field.drawsBackground = true
            field.backgroundColor = bgColor
        }
        return field
    }

    @objc private func toggleFilter() {
        if onlyChangesBox.state == .on {
            visibleRows = diffResult.rows.filter { $0.kind != .equal }
        } else {
            visibleRows = diffResult.rows
        }
        table.reloadData()
    }

    @objc private func exportPatch() {
        onExportPatch?()
    }
}

/// 增强版日志窗口：支持实时搜索、分栏查看提交详情与改动路径列表、加载更多、查看差异与更新到此版本。
