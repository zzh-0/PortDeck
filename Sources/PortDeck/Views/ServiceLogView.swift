import AppKit
import SwiftUI

struct ServiceLogView: View {
    @Environment(AppStore.self) private var store
    let service: ManagedService

    @State private var selectedRunID: UUID?
    @State private var history: (id: UUID, text: String)?
    @State private var showingClearWarning = false
    @State private var wrapsLines = true
    @State private var followingOutput = true
    @State private var scrollToEndRequest = 0

    private var runs: [ServiceLogRun] {
        store.logRuns[service.id] ?? []
    }

    private var selectedRun: ServiceLogRun? {
        runs.first { $0.id == selectedRunID } ?? runs.first
    }

    private var content: String {
        guard let run = selectedRun else { return "" }
        if run.outcome == .running { return store.logs[service.id] ?? "" }
        return history?.id == run.id ? history?.text ?? "" : ""
    }

    var body: some View {
        let content = self.content
        let output = selectedRun?.outputBody(from: content) ?? ""

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("运行日志", systemImage: "terminal")
                    .font(.headline)
                    .labelStyle(.titleAndIcon)
                Spacer(minLength: 8)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(content, forType: .string)
                } label: {
                    Label("复制当前日志", systemImage: "doc.on.doc")
                }
                .disabled(content.isEmpty)
                .help("复制当前显示的日志")

                Button {
                    store.openLogFolder(for: service.id)
                } label: {
                    Label("在 Finder 中打开", systemImage: "folder")
                }
                .help("在 Finder 中打开日志目录")

                Button(role: .destructive) {
                    showingClearWarning = true
                } label: {
                    Label("清理历史", systemImage: "trash")
                }
                .disabled(runs.isEmpty)
                .help("清理历史日志…")
            }
            .labelStyle(.iconOnly)
            .controlSize(.small)

            if !runs.isEmpty {
                Picker("运行记录", selection: selectedRunBinding) {
                    ForEach(runs) { run in
                        Text(runTitle(run)).tag(run.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .controlSize(.small)
            }

            if let notice = store.serviceLogNotice(for: service.id) {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 0) {
                if let selectedRun {
                    VStack(alignment: .leading, spacing: 10) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) {
                                runStatus(selectedRun)
                                runTiming(selectedRun)
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                runStatus(selectedRun)
                                runTiming(selectedRun)
                            }
                        }
                        .font(.caption)

                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("$")
                                .foregroundStyle(Color(nsColor: LogTerminalPalette.prompt))
                                .accessibilityHidden(true)
                            Text(selectedRun.command)
                                .foregroundStyle(Color(nsColor: LogTerminalPalette.foreground))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("启动命令：\(selectedRun.command)")
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: LogTerminalPalette.chrome))
                    Divider()
                }

                TerminalLogOutput(
                    content: output.isEmpty ? emptyMessage : output,
                    runID: selectedRun?.id,
                    wrapsLines: wrapsLines,
                    scrollToEndRequest: scrollToEndRequest,
                    followingOutput: $followingOutput
                )
                .frame(minHeight: 210, idealHeight: 280, maxHeight: 340)

                Divider()
                HStack(spacing: 8) {
                    Label(outputPositionLabel,
                          systemImage: selectedRun == nil ? "terminal" : (followingOutput ? "arrow.down.to.line" : "pause"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help(canReceiveOutput ? "滚动到上方或选择文本时暂停跟随；回到底部后恢复" : "当前显示已保存的输出")
                    Spacer(minLength: 4)
                    Toggle(isOn: $wrapsLines) {
                        Label("自动换行", systemImage: "text.word.spacing")
                    }
                    .toggleStyle(.button)
                    .labelStyle(.iconOnly)
                    .help(wrapsLines ? "关闭自动换行，横向浏览长行" : "开启自动换行")
                    Button {
                        scrollToEndRequest += 1
                    } label: {
                        Label("回到底部", systemImage: "arrow.down.to.line")
                    }
                    .labelStyle(.iconOnly)
                    .help(canReceiveOutput ? "回到底部并跟随新增日志" : "回到底部")
                    .disabled(content.isEmpty)
                }
                .controlSize(.small)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(nsColor: LogTerminalPalette.chrome))
            }
            .background(Color(nsColor: LogTerminalPalette.background))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(.primary.opacity(0.12), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .onAppear { selectLatestRunIfNeeded() }
        .onChange(of: service.id) { _, _ in selectedRunID = runs.first?.id }
        .onChange(of: runs.map(\.id)) { previous, current in
            // Follow a new run only when the user was viewing the latest run.
            if selectedRunID == previous.first || !current.contains(where: { $0 == selectedRunID }) {
                selectedRunID = current.first
            }
        }
        .task(id: selectedRun) {
            history = nil
            guard let run = selectedRun, run.outcome != .running else { return }
            let text = await store.savedLogContent(for: run)
            if !Task.isCancelled { history = (run.id, text) }
        }
        .confirmationDialog(
            "清理 \(service.name) 的历史日志？",
            isPresented: $showingClearWarning,
            titleVisibility: .visible
        ) {
            Button("清理历史日志", role: .destructive) {
                store.clearLogHistory(for: service.id)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("正在运行的这一次会被保留，其余记录将从磁盘删除。")
        }
    }

    private var emptyMessage: String {
        if selectedRun == nil, store.serviceLogNotice(for: service.id) != nil {
            return "未采集此进程的输出。通过 PortDeck 启动的新运行会在这里记录日志。"
        }
        guard let run = selectedRun else { return "尚无运行日志。启动服务后会在这里保留历史记录。" }
        if run.outcome == .running { return "正在等待服务输出…" }
        return history?.id == run.id ? "这次运行暂无输出。" : "正在读取历史日志…"
    }

    private var canReceiveOutput: Bool {
        selectedRun?.outcome == .running && store.serviceLogNotice(for: service.id) == nil
    }

    private var outputPositionLabel: String {
        guard selectedRun != nil else {
            return store.serviceLogNotice(for: service.id) == nil ? "等待运行" : "未采集输出"
        }
        guard followingOutput else { return "浏览历史" }
        return canReceiveOutput ? "跟随输出" : "已到底部"
    }

    private func selectLatestRunIfNeeded() {
        if !runs.contains(where: { $0.id == selectedRunID }) {
            selectedRunID = runs.first?.id
        }
    }

    private var selectedRunBinding: Binding<UUID> {
        Binding(
            get: { selectedRun?.id ?? service.id },
            set: { selectedRunID = $0 }
        )
    }

    private func runStatus(_ run: ServiceLogRun) -> some View {
        Label(run.statusLabel, systemImage: statusIcon(run.outcome))
            .foregroundStyle(statusColor(run.outcome))
    }

    private func runTiming(_ run: ServiceLogRun) -> some View {
        Text(run.startedAt.formatted(date: .abbreviated, time: .standard)
             + (run.endedAt.map { " · 持续 \(duration(from: run.startedAt, to: $0))" } ?? ""))
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
    }

    private func runTitle(_ run: ServiceLogRun) -> String {
        let date = run.startedAt.formatted(.dateTime.month().day().hour().minute().second())
        return "\(date) · \(run.statusLabel)"
    }

    private func duration(from start: Date, to end: Date) -> String {
        let seconds = max(0, Int(end.timeIntervalSince(start)))
        if seconds < 60 { return "\(seconds) 秒" }
        let minutes = seconds / 60
        let remainder = seconds % 60
        if minutes < 60 { return "\(minutes) 分 \(remainder) 秒" }
        return "\(minutes / 60) 小时 \(minutes % 60) 分"
    }

    private func statusIcon(_ outcome: LogRunOutcome) -> String {
        switch outcome {
        case .running: "circle.fill"
        case .succeeded: "checkmark.circle.fill"
        case .stopped: "stop.circle.fill"
        case .failed: "xmark.circle.fill"
        case .interrupted: "exclamationmark.circle.fill"
        }
    }

    private func statusColor(_ outcome: LogRunOutcome) -> Color {
        switch outcome {
        case .running: Color(nsColor: LogTerminalPalette.prompt)
        case .succeeded, .stopped: .secondary
        case .failed: .red
        case .interrupted: .orange
        }
    }
}

private enum LogTerminalPalette {
    static let background = adaptive(light: 0xF7F8FA, dark: 0x191D24)
    static let chrome = adaptive(light: 0xEEF0F3, dark: 0x222730)
    static let foreground = adaptive(light: 0x29313D, dark: 0xD5DCE6)
    static let prompt = adaptive(light: 0x26734D, dark: 0x8ACBA8)

    private static func adaptive(light: Int, dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
    }
}

/// AppKit keeps native selection, copy shortcuts and scroll position during live updates.
private struct TerminalLogOutput: NSViewRepresentable {
    let content: String
    let runID: UUID?
    let wrapsLines: Bool
    let scrollToEndRequest: Int
    @Binding var followingOutput: Bool

    func makeNSView(context: Context) -> TerminalLogScrollView {
        TerminalLogScrollView()
    }

    func updateNSView(_ view: TerminalLogScrollView, context: Context) {
        view.onFollowingChange = { followingOutput = $0 }
        view.update(content: content, runID: runID, wrapsLines: wrapsLines, scrollRequest: scrollToEndRequest)
    }

    static func dismantleNSView(_ view: TerminalLogScrollView, coordinator: ()) {
        view.onFollowingChange = nil
    }
}

final class TerminalLogScrollView: NSScrollView {
    let output = NSTextView(frame: .zero)
    var onFollowingChange: ((Bool) -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var currentRunID: UUID?
    private var currentContent = ""
    private var currentScrollRequest = 0
    private var wrapsLines = true
    private var updating = false
    private var reportedFollowing: Bool?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        borderType = .noBorder
        hasVerticalScroller = true
        autohidesScrollers = true
        drawsBackground = true
        backgroundColor = LogTerminalPalette.background
        output.isEditable = false
        output.isSelectable = true
        output.isRichText = false
        output.isAutomaticLinkDetectionEnabled = false
        output.isAutomaticQuoteSubstitutionEnabled = false
        output.isVerticallyResizable = true
        output.isHorizontallyResizable = false
        output.minSize = .zero
        output.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        output.autoresizingMask = [.width]
        output.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        output.textContainer?.widthTracksTextView = true
        output.textContainerInset = NSSize(width: 12, height: 12)
        output.backgroundColor = LogTerminalPalette.background
        output.textColor = LogTerminalPalette.foreground
        output.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        output.setAccessibilityLabel("运行日志输出")
        documentView = output
        contentView.postsBoundsChangedNotifications = true
        observers.append(NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: contentView, queue: .main
        ) { [weak self] _ in self?.reportFollowing() })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSTextView.didChangeSelectionNotification, object: output, queue: .main
        ) { [weak self] _ in self?.reportFollowing() })
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    private var isAtBottom: Bool {
        output.bounds.maxY - contentView.documentVisibleRect.maxY <= 3
    }

    private var isFollowing: Bool {
        isAtBottom && output.selectedRange().length == 0
    }

    func update(content: String, runID: UUID?, wrapsLines: Bool, scrollRequest: Int) {
        let changedRun = currentRunID != runID
        let requestedEnd = currentScrollRequest != scrollRequest
        guard changedRun || requestedEnd || content != currentContent || self.wrapsLines != wrapsLines else { return }
        let follow = changedRun || requestedEnd || isFollowing
        let origin = contentView.bounds.origin
        let selection = output.selectedRanges
        updating = true

        if self.wrapsLines != wrapsLines {
            self.wrapsLines = wrapsLines
            hasHorizontalScroller = !wrapsLines
            output.isHorizontallyResizable = !wrapsLines
            output.autoresizingMask = wrapsLines ? [.width] : []
            output.textContainer?.widthTracksTextView = wrapsLines
            output.textContainer?.containerSize = NSSize(
                width: wrapsLines ? max(0, contentSize.width - 2 * output.textContainerInset.width) : CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            )
            if wrapsLines { output.setFrameSize(NSSize(width: contentSize.width, height: output.frame.height)) }
        }

        if content != currentContent || changedRun {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 3
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                .foregroundColor: LogTerminalPalette.foreground,
                .paragraphStyle: paragraph
            ]
            if !changedRun && content.hasPrefix(currentContent) {
                let suffix = String(content.dropFirst(currentContent.count))
                output.textStorage?.append(NSAttributedString(string: suffix, attributes: attributes))
            } else {
                output.textStorage?.setAttributedString(NSAttributedString(string: content, attributes: attributes))
            }
            currentContent = content
            currentRunID = runID
            if changedRun {
                output.setSelectedRange(NSRange(location: 0, length: 0))
            } else {
                let length = (content as NSString).length
                output.selectedRanges = selection.map { value in
                    let range = value.rangeValue
                    let location = min(range.location, length)
                    return NSValue(range: NSRange(location: location, length: min(range.length, length - location)))
                }
            }
        }

        currentScrollRequest = scrollRequest
        output.layoutManager?.ensureLayout(for: output.textContainer!)
        output.sizeToFit()
        if follow {
            if requestedEnd { output.setSelectedRange(NSRange(location: output.string.utf16.count, length: 0)) }
            // Scroll the clip view directly so following never steals first responder or horizontal position.
            let x = wrapsLines || changedRun ? 0 : origin.x
            contentView.scroll(to: NSPoint(x: x, y: max(0, output.bounds.maxY - contentView.bounds.height)))
        } else {
            contentView.scroll(to: origin)
        }
        reflectScrolledClipView(contentView)
        updating = false
        reportFollowing()
    }

    private func reportFollowing() {
        guard !updating else { return }
        let following = isFollowing
        guard reportedFollowing != following else { return }
        reportedFollowing = following
        // A SwiftUI binding must not be mutated from inside updateNSView.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.reportedFollowing == following else { return }
            self.onFollowingChange?(following)
        }
    }
}
