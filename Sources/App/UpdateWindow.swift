import AppKit

final class UpdateWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let targetTitle: String
    private let displayBasePath: String
    private var streamParser: UpdateStreamParser
    private var command: String
    private var onStop: (() -> Void)?
    private var entries: [UpdateEntry] = []
    private var isFinished = false
    private var isRawVisible = false

    private let spinner = NSProgressIndicator()
    private let statusIconView = NSImageView()
    private let statusTitleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private let tableScroll = NSScrollView()
    private let emptyBox = NSBox()
    private let emptySpinner = NSProgressIndicator()
    private let emptyIconView = NSImageView()
    private let emptyTitleLabel = NSTextField(labelWithString: "")
    private let emptyDetailLabel = NSTextField(wrappingLabelWithString: "")
    private let rawScroll = NSTextView.scrollableTextView()
    private let rawTextView: NSTextView
    private let notesLabel = NSTextField(wrappingLabelWithString: "")
    private let copyCmdButton = NSButton(title: "复制命令", target: nil, action: nil)
    private let toggleRawButton = NSButton(title: "查看原始输出", target: nil, action: nil)
    private let stopButton = NSButton(title: "停止", target: nil, action: nil)
    private let okButton = NSButton(title: "确定", target: nil, action: nil)

    init(
        targetTitle: String,
        targetSubtitle: String,
        displayBasePath: String,
        cwd: URL,
        command: String,
        onStop: @escaping () -> Void
    ) {
        self.targetTitle = targetTitle
        self.displayBasePath = PathID.normalize(displayBasePath)
        self.streamParser = UpdateStreamParser(cwd: cwd)
        self.command = command
        self.onStop = onStop
        self.rawTextView = rawScroll.documentView as! NSTextView

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 460),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.minSize = NSSize(width: 580, height: 360)
        window.title = "更新 — \(targetTitle)（正在更新…）"
        super.init(window: window)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false

        statusIconView.imageScaling = .scaleProportionallyUpOrDown
        statusIconView.translatesAutoresizingMaskIntoConstraints = false
        statusIconView.isHidden = true

        let indicatorSlot = NSView()
        indicatorSlot.translatesAutoresizingMaskIntoConstraints = false
        indicatorSlot.addSubview(spinner)
        indicatorSlot.addSubview(statusIconView)
        NSLayoutConstraint.activate([
            indicatorSlot.widthAnchor.constraint(equalToConstant: 20),
            indicatorSlot.heightAnchor.constraint(equalToConstant: 20),
            spinner.centerXAnchor.constraint(equalTo: indicatorSlot.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: indicatorSlot.centerYAnchor),
            statusIconView.centerXAnchor.constraint(equalTo: indicatorSlot.centerXAnchor),
            statusIconView.centerYAnchor.constraint(equalTo: indicatorSlot.centerYAnchor),
            statusIconView.widthAnchor.constraint(equalToConstant: 18),
            statusIconView.heightAnchor.constraint(equalToConstant: 18)
        ])

        statusTitleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        statusTitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.font = NSFont.systemFont(ofSize: 11)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingMiddle
        subtitleLabel.stringValue = targetSubtitle
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleStack = NSStackView(views: [statusTitleLabel, subtitleLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 2
        titleStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let headerRow = NSStackView(views: [indicatorSlot, titleStack])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 10
        headerRow.setContentHuggingPriority(.required, for: .vertical)

        // 空状态卡片（独立于 tableScroll 之外，避免被 NSScrollView.tile() 压到表头上）
        emptyBox.boxType = .custom
        emptyBox.cornerRadius = 6
        emptyBox.borderWidth = 1
        emptyBox.borderColor = .separatorColor
        emptyBox.fillColor = .controlBackgroundColor
        emptyBox.contentViewMargins = .zero
        emptyBox.translatesAutoresizingMaskIntoConstraints = false

        emptySpinner.style = .spinning
        emptySpinner.controlSize = .regular
        emptySpinner.isDisplayedWhenStopped = false
        emptySpinner.translatesAutoresizingMaskIntoConstraints = false

        emptyIconView.imageScaling = .scaleProportionallyUpOrDown
        emptyIconView.translatesAutoresizingMaskIntoConstraints = false
        emptyIconView.isHidden = true

        let emptyIndicatorSlot = NSView()
        emptyIndicatorSlot.translatesAutoresizingMaskIntoConstraints = false
        emptyIndicatorSlot.addSubview(emptySpinner)
        emptyIndicatorSlot.addSubview(emptyIconView)
        NSLayoutConstraint.activate([
            emptyIndicatorSlot.widthAnchor.constraint(equalToConstant: 32),
            emptyIndicatorSlot.heightAnchor.constraint(equalToConstant: 32),
            emptySpinner.centerXAnchor.constraint(equalTo: emptyIndicatorSlot.centerXAnchor),
            emptySpinner.centerYAnchor.constraint(equalTo: emptyIndicatorSlot.centerYAnchor),
            emptyIconView.centerXAnchor.constraint(equalTo: emptyIndicatorSlot.centerXAnchor),
            emptyIconView.centerYAnchor.constraint(equalTo: emptyIndicatorSlot.centerYAnchor),
            emptyIconView.widthAnchor.constraint(equalToConstant: 28),
            emptyIconView.heightAnchor.constraint(equalToConstant: 28)
        ])

        emptyTitleLabel.font = NSFont.systemFont(ofSize: 14, weight: .medium)
        emptyTitleLabel.textColor = .labelColor
        emptyTitleLabel.alignment = .center

        emptyDetailLabel.font = NSFont.systemFont(ofSize: 12)
        emptyDetailLabel.textColor = .secondaryLabelColor
        emptyDetailLabel.alignment = .center

        let emptyStack = NSStackView(views: [emptyIndicatorSlot, emptyTitleLabel, emptyDetailLabel])
        emptyStack.orientation = .vertical
        emptyStack.alignment = .centerX
        emptyStack.spacing = 8
        emptyStack.translatesAutoresizingMaskIntoConstraints = false

        let emptyContainer = NSView()
        emptyContainer.addSubview(emptyStack)
        emptyBox.contentView = emptyContainer
        NSLayoutConstraint.activate([
            emptyStack.centerXAnchor.constraint(equalTo: emptyContainer.centerXAnchor),
            emptyStack.centerYAnchor.constraint(equalTo: emptyContainer.centerYAnchor),
            emptyStack.leadingAnchor.constraint(greaterThanOrEqualTo: emptyContainer.leadingAnchor, constant: 24),
            emptyStack.trailingAnchor.constraint(lessThanOrEqualTo: emptyContainer.trailingAnchor, constant: -24),
            emptyStack.topAnchor.constraint(greaterThanOrEqualTo: emptyContainer.topAnchor, constant: 16),
            emptyStack.bottomAnchor.constraint(lessThanOrEqualTo: emptyContainer.bottomAnchor, constant: -16)
        ])

        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 24
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.doubleAction = #selector(revealEntry)
        table.target = self

        let actionCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("action"))
        actionCol.title = "动作"
        actionCol.width = 90
        actionCol.minWidth = 68
        actionCol.resizingMask = .userResizingMask
        let pathCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("path"))
        pathCol.title = "路径"
        pathCol.width = 620
        pathCol.minWidth = 240
        pathCol.resizingMask = .autoresizingMask
        table.addTableColumn(actionCol)
        table.addTableColumn(pathCol)

        tableScroll.documentView = table
        tableScroll.hasVerticalScroller = true
        tableScroll.borderType = .bezelBorder
        tableScroll.translatesAutoresizingMaskIntoConstraints = false
        tableScroll.isHidden = true

        rawTextView.isEditable = false
        rawTextView.isSelectable = true
        rawTextView.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        rawTextView.textContainerInset = NSSize(width: 8, height: 8)
        rawTextView.isHorizontallyResizable = false
        rawTextView.textContainer?.widthTracksTextView = true
        rawScroll.hasVerticalScroller = true
        rawScroll.hasHorizontalScroller = false
        rawScroll.borderType = .bezelBorder
        rawScroll.translatesAutoresizingMaskIntoConstraints = false
        rawScroll.isHidden = true

        let contentBox = NSView()
        contentBox.translatesAutoresizingMaskIntoConstraints = false
        contentBox.setContentHuggingPriority(.defaultLow, for: .vertical)
        contentBox.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        contentBox.addSubview(emptyBox)
        contentBox.addSubview(tableScroll)
        contentBox.addSubview(rawScroll)
        NSLayoutConstraint.activate([
            emptyBox.leadingAnchor.constraint(equalTo: contentBox.leadingAnchor),
            emptyBox.trailingAnchor.constraint(equalTo: contentBox.trailingAnchor),
            emptyBox.topAnchor.constraint(equalTo: contentBox.topAnchor),
            emptyBox.bottomAnchor.constraint(equalTo: contentBox.bottomAnchor),
            tableScroll.leadingAnchor.constraint(equalTo: contentBox.leadingAnchor),
            tableScroll.trailingAnchor.constraint(equalTo: contentBox.trailingAnchor),
            tableScroll.topAnchor.constraint(equalTo: contentBox.topAnchor),
            tableScroll.bottomAnchor.constraint(equalTo: contentBox.bottomAnchor),
            rawScroll.leadingAnchor.constraint(equalTo: contentBox.leadingAnchor),
            rawScroll.trailingAnchor.constraint(equalTo: contentBox.trailingAnchor),
            rawScroll.topAnchor.constraint(equalTo: contentBox.topAnchor),
            rawScroll.bottomAnchor.constraint(equalTo: contentBox.bottomAnchor),
            contentBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 200)
        ])

        notesLabel.font = NSFont.systemFont(ofSize: 11.5)
        notesLabel.textColor = .secondaryLabelColor
        notesLabel.setContentHuggingPriority(.required, for: .vertical)
        notesLabel.isHidden = true

        copyCmdButton.target = self
        copyCmdButton.action = #selector(copyCommand)
        copyCmdButton.bezelStyle = .rounded

        toggleRawButton.target = self
        toggleRawButton.action = #selector(toggleRawOutput)
        toggleRawButton.bezelStyle = .rounded

        stopButton.target = self
        stopButton.action = #selector(stopAction)
        stopButton.bezelStyle = .rounded

        okButton.target = self
        okButton.action = #selector(closeAction)
        okButton.bezelStyle = .rounded

        let footerSpacer = NSView()
        footerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footerRow = NSStackView(views: [copyCmdButton, toggleRawButton, footerSpacer, stopButton, okButton])
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        footerRow.spacing = 8
        footerRow.setContentHuggingPriority(.required, for: .vertical)

        let root = NSStackView(views: [headerRow, contentBox, notesLabel, footerRow])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 12, right: 14)
        root.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        window.contentView = container
        container.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            root.topAnchor.constraint(equalTo: container.topAnchor),
            root.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            headerRow.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -28),
            subtitleLabel.widthAnchor.constraint(lessThanOrEqualTo: headerRow.widthAnchor, constant: -32),
            contentBox.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -28),
            notesLabel.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -28),
            footerRow.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -28)
        ])

        beginAttempt(command: command, isRetry: false, onStop: onStop)
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func cancelOperation(_ sender: Any?) {
        if isFinished {
            close()
        }
    }

    func beginAttempt(command: String, isRetry: Bool, onStop: @escaping () -> Void) {
        self.command = command
        self.onStop = onStop
        streamParser.reset()
        entries = []
        isFinished = false
        rawTextView.string = ""
        notesLabel.stringValue = ""
        notesLabel.isHidden = true

        window?.title = "更新 — \(targetTitle)（正在更新…）"
        statusTitleLabel.stringValue = isRetry ? "正在重试更新「\(targetTitle)」…" : "正在更新「\(targetTitle)」…"
        statusIconView.isHidden = true
        spinner.isHidden = false
        spinner.startAnimation(nil)

        setEmptyState(
            spinning: true,
            symbol: nil,
            color: nil,
            title: isRetry ? "正在重试连接版本库…" : "正在连接版本库并检查更新…",
            detail: "请稍候，收到更新记录后会自动显示在这里"
        )
        showRawOutput(false)
        table.reloadData()

        stopButton.isHidden = false
        stopButton.isEnabled = true
        okButton.isEnabled = false
        okButton.keyEquivalent = ""
    }

    func appendChunk(_ chunk: String) {
        rawTextView.string += chunk
        rawTextView.scrollToEndOfDocument(nil)
        let incoming = streamParser.append(chunk)
        guard !incoming.isEmpty else { return }
        entries.append(contentsOf: incoming)
        updateContentVisibility()
        table.reloadData()
        table.scrollRowToVisible(entries.count - 1)
        statusTitleLabel.stringValue = "正在更新「\(targetTitle)」… 已收到 \(entries.count) 项"
    }

    func finish(result: SvnResult, summary: UpdateSummary) {
        spinner.stopAnimation(nil)
        spinner.isHidden = true
        isFinished = true
        stopButton.isHidden = true
        stopButton.isEnabled = false
        okButton.isEnabled = true
        okButton.keyEquivalent = "\r"

        entries = summary.entries
        table.reloadData()
        rawTextView.string = result.combinedText.isEmpty ? "（无输出）" : result.combinedText

        if !summary.notes.isEmpty {
            notesLabel.stringValue = summary.notes.joined(separator: "\n")
            notesLabel.isHidden = false
        } else {
            notesLabel.isHidden = true
        }

        if result.cancelled {
            window?.title = "更新已停止 — \(targetTitle)"
            setStatusIcon("exclamationmark.triangle.fill", color: .systemOrange)
            statusTitleLabel.stringValue = entries.isEmpty
                ? "更新已停止"
                : "更新已停止 · 已处理 \(entries.count) 项"
            setEmptyState(
                spinning: false,
                symbol: "exclamationmark.triangle.fill",
                color: .systemOrange,
                title: "更新已手动停止",
                detail: ""
            )
            updateContentVisibility()
        } else if result.code != 0 {
            window?.title = "更新失败 — \(targetTitle)（退出码 \(result.code)）"
            setStatusIcon("xmark.circle.fill", color: .systemRed)
            statusTitleLabel.stringValue = "更新失败（退出码 \(result.code)）"
            setEmptyState(
                spinning: false,
                symbol: "xmark.circle.fill",
                color: .systemRed,
                title: "更新失败（退出码 \(result.code)）",
                detail: "请点击左下角「查看原始输出」查看错误详情"
            )
            showRawOutput(true)
        } else if summary.hasChanges {
            let revSuffix = summary.revision.map { " · r\($0)" } ?? ""
            window?.title = "更新完成 — \(targetTitle)\(revSuffix)"
            setStatusIcon("checkmark.circle.fill", color: .systemGreen)
            let counts = Dictionary(grouping: summary.entries, by: \.label)
                .map { "\($0.key) \($0.value.count)" }
                .sorted()
                .joined(separator: "、")
            let tail = summary.revision.map { "，当前 r\($0)" } ?? ""
            statusTitleLabel.stringValue = "更新完成：共 \(summary.entries.count) 项（\(counts)）\(tail)"
            updateContentVisibility()
        } else {
            let revSuffix = summary.revision.map { " · r\($0)" } ?? ""
            window?.title = "更新完成 — \(targetTitle)\(revSuffix)"
            setStatusIcon("checkmark.circle.fill", color: .systemGreen)
            if let revision = summary.revision {
                statusTitleLabel.stringValue = "已是最新版本（r\(revision)），没有文件需要更新"
                setEmptyState(
                    spinning: false,
                    symbol: "checkmark.circle.fill",
                    color: .systemGreen,
                    title: "已是最新版本（r\(revision)）",
                    detail: "当前目录没有需要更新的文件"
                )
            } else {
                statusTitleLabel.stringValue = "已是最新版本，没有文件需要更新"
                setEmptyState(
                    spinning: false,
                    symbol: "checkmark.circle.fill",
                    color: .systemGreen,
                    title: "已是最新版本",
                    detail: "当前目录没有需要更新的文件"
                )
            }
            updateContentVisibility()
        }
    }

    private func setStatusIcon(_ symbolName: String, color: NSColor) {
        if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
            let config = NSImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
            statusIconView.image = symbol.withSymbolConfiguration(config) ?? symbol
            statusIconView.contentTintColor = color
            statusIconView.isHidden = false
        }
    }

    private func setEmptyState(
        spinning: Bool,
        symbol: String?,
        color: NSColor?,
        title: String,
        detail: String
    ) {
        if spinning {
            emptyIconView.isHidden = true
            emptySpinner.isHidden = false
            emptySpinner.startAnimation(nil)
        } else {
            emptySpinner.stopAnimation(nil)
            emptySpinner.isHidden = true
            if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
                let config = NSImage.SymbolConfiguration(pointSize: 26, weight: .medium)
                emptyIconView.image = image.withSymbolConfiguration(config) ?? image
                emptyIconView.contentTintColor = color
                emptyIconView.isHidden = false
            } else {
                emptyIconView.isHidden = true
            }
        }
        emptyTitleLabel.stringValue = title
        emptyDetailLabel.stringValue = detail
        emptyDetailLabel.isHidden = detail.isEmpty
    }

    private func updateContentVisibility() {
        if isRawVisible {
            rawScroll.isHidden = false
            tableScroll.isHidden = true
            emptyBox.isHidden = true
        } else if entries.isEmpty {
            rawScroll.isHidden = true
            tableScroll.isHidden = true
            emptyBox.isHidden = false
        } else {
            rawScroll.isHidden = true
            tableScroll.isHidden = false
            emptyBox.isHidden = true
        }
    }

    private func showRawOutput(_ showRaw: Bool) {
        isRawVisible = showRaw
        updateContentVisibility()
        toggleRawButton.title = showRaw ? "查看变更列表" : "查看原始输出"
    }

    private func displayPath(for fullPath: String) -> String {
        let normalized = PathID.normalize(fullPath)
        if normalized == displayBasePath { return "." }
        let prefix = displayBasePath + "/"
        if normalized.hasPrefix(prefix) {
            return String(normalized.dropFirst(prefix.count))
        }
        return normalized
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard entries.indices.contains(row) else { return nil }
        let entry = entries[row]
        let cell = NSTableCellView()
        if tableColumn?.identifier.rawValue == "action" {
            let field = NSTextField(labelWithString: entry.label)
            field.textColor = StatusColor.color(for: entry.action)
            field.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            field.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(field)
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                field.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
            return cell
        }
        let icon = NSWorkspace.shared.icon(forFile: entry.path)
        icon.size = NSSize(width: 16, height: 16)
        let iconView = NSImageView(image: icon)
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        let field = NSTextField(labelWithString: displayPath(for: entry.path))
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

    @objc private func revealEntry() {
        let row = table.clickedRow
        guard entries.indices.contains(row) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entries[row].path)])
    }

    @objc private func copyCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
    }

    @objc private func toggleRawOutput() {
        showRawOutput(!isRawVisible)
    }

    @objc private func stopAction() {
        stopButton.isEnabled = false
        statusTitleLabel.stringValue = "正在停止更新…"
        onStop?()
    }

    @objc private func closeAction() {
        if isFinished { close() }
    }
}
