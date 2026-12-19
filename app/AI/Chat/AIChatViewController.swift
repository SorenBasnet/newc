import AppKit

/// One chat message in memory (never written to disk).
final class ChatMessage {
    let role: AIChatTurn.Role
    var text: String
    var error: AIError?
    var isStreaming = false
    init(role: AIChatTurn.Role, text: String) { self.role = role; self.text = text }
}

/// The native view of an AI tab. A container: the conversation column and input today; a sidebar or
/// sections can be added next to `conversationHost` later without touching the chat logic.
final class AIChatViewController: NSViewController {
    static let tabIcon: NSImage? = {
        let i = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        i?.isTemplate = true
        return i
    }()

    /// The tab title: the first question (truncated) or "AI".
    var tabTitle: String {
        guard let first = messages.first(where: { $0.role == .user })?.text else { return "AI" }
        let line = first.split(whereSeparator: \.isNewline).first.map(String.init) ?? first
        return line.count > 28 ? String(line.prefix(27)) + "…" : line
    }
    var onTitleChange: (() -> Void)?
    var onOpenLink: ((URL) -> Void)?
    var onOpenSettings: (() -> Void)?

    private var messages: [ChatMessage] = []
    private var rows: [NSView] = []
    private var task: Task<Void, Never>?
    private var renderScheduled = false

    private let root = ChatRootView(frame: .zero)
    private let scroll = NSScrollView()
    private let column = NSStackView()
    private let greeting = NSTextField(labelWithString: "What can I help with?")
    private let input = ChatInputView()
    private let connectBox = NSStackView()
    private var emptyConstraint: NSLayoutConstraint!
    private var dockedConstraint: NSLayoutConstraint!

    override func loadView() {
        root.fill = Theme.chrome
        view = root
        root.setAccessibilityLabel("AI chat")
        buildLayout()
        input.onSend = { [weak self] in self?.send($0) }
        input.onStop = { [weak self] in self?.stop() }
        NotificationCenter.default.addObserver(self, selector: #selector(providersChanged),
                                               name: .aiProvidersDidChange, object: nil)
        syncState()
    }

    deinit {
        task?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    /// Stops generating and drops the conversation (tab closed, or turned into a web tab).
    func teardown() {
        task?.cancel()
        task = nil
        messages.removeAll()
    }

    func focusInput() {
        if provider != nil { input.focus() } else { view.window?.makeFirstResponder(root) }   // keep focus out of the hidden previous page
    }

    // MARK: Layout

    private func buildLayout() {
        greeting.font = .systemFont(ofSize: 28, weight: .semibold)
        greeting.textColor = Theme.text
        greeting.alignment = .center
        greeting.translatesAutoresizingMaskIntoConstraints = false

        // Conversation: flipped document with a centred column.
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        column.orientation = .vertical
        column.alignment = .width
        column.spacing = 24
        column.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(column)
        scroll.documentView = doc
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.isHidden = true
        // Below .windowSizeStayPut (500): a "preferred" width must never size the window itself,
        // or the window locks to 720 + 48 pt and refuses to resize.
        let fillWidth = column.widthAnchor.constraint(equalTo: doc.widthAnchor, constant: -48)
        fillWidth.priority = NSLayoutConstraint.Priority(490)

        // "Connect a model" state.
        let icon = NSImageView(image: NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 30, weight: .regular)
        icon.contentTintColor = Theme.muted
        let message = NSTextField(labelWithString: "Connect an AI model to start")
        message.font = .systemFont(ofSize: 20, weight: .semibold)
        message.textColor = Theme.text
        let detail = NSTextField(wrappingLabelWithString: "AI mode only talks to a model you connect. Nothing is sent until you do.")
        detail.font = .systemFont(ofSize: 13)
        detail.textColor = Theme.muted
        detail.alignment = .center
        let button = NSButton(title: "Open AI Settings", target: self, action: #selector(openSettings))
        button.bezelStyle = .rounded
        connectBox.setViews([icon, message, detail, button], in: .center)
        connectBox.orientation = .vertical
        connectBox.alignment = .centerX
        connectBox.spacing = 10
        connectBox.translatesAutoresizingMaskIntoConstraints = false
        connectBox.isHidden = true

        root.addSubview(scroll); root.addSubview(greeting); root.addSubview(input); root.addSubview(connectBox)

        let inputWidth = input.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -48)
        inputWidth.priority = NSLayoutConstraint.Priority(490)   // see fillWidth
        emptyConstraint = input.centerYAnchor.constraint(equalTo: root.centerYAnchor, constant: 10)
        dockedConstraint = input.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20)
        NSLayoutConstraint.activate([
            input.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            input.widthAnchor.constraint(lessThanOrEqualToConstant: 720),
            input.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -48),
            inputWidth,
            emptyConstraint,
            greeting.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            greeting.bottomAnchor.constraint(equalTo: input.topAnchor, constant: -26),
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: input.topAnchor, constant: -12),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            column.topAnchor.constraint(equalTo: doc.topAnchor, constant: 24),
            column.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -24),
            column.centerXAnchor.constraint(equalTo: doc.centerXAnchor),
            column.widthAnchor.constraint(lessThanOrEqualToConstant: 720),
            column.widthAnchor.constraint(lessThanOrEqualTo: doc.widthAnchor, constant: -48),
            fillWidth,
            connectBox.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            connectBox.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            connectBox.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
        ])
    }

    // MARK: State

    private var provider: AIProviderConfig? {
        guard let p = AIProviderStore.shared.activeProvider, !p.model.isEmpty else { return nil }
        return p
    }

    @objc private func providersChanged() { syncState() }
    @objc private func openSettings() { onOpenSettings?() }

    /// Connect state, docked/empty layout and model name.
    private func syncState() {
        let connected = provider != nil
        let started = !messages.isEmpty
        connectBox.isHidden = connected || started
        input.isHidden = !connected && !started
        input.isEnabled = connected
        input.placeholderText = connected ? "Ask anything" : "Connect an AI model to chat"
        input.modelName = provider.map { $0.model } ?? ""
        greeting.isHidden = started || !connected
        scroll.isHidden = !started
        emptyConstraint.isActive = !started
        dockedConstraint.isActive = started
    }

    // MARK: Sending

    private func send(_ text: String) {
        guard provider != nil, task == nil else { return }
        let previous = messages.count - 1
        let user = ChatMessage(role: .user, text: text), answer = ChatMessage(role: .assistant, text: "")
        messages.append(user)
        messages.append(answer)
        syncState()
        appendRow(for: user)
        appendRow(for: answer)
        renderRow(previous)   // the previous answer no longer offers Retry
        onTitleChange?()
        startAnswer()
    }

    private func startAnswer() {
        guard let p = provider, let answer = messages.last, answer.role == .assistant else { return }
        answer.text = ""
        answer.error = nil
        answer.isStreaming = true
        let history = messages.dropLast().map { AIChatTurn(role: $0.role, text: $0.text) }
        input.isGenerating = true
        renderLast(scroll: true)
        task = Task { @MainActor [weak self] in
            do {
                let stream = try await AIService.shared.chat(turns: Array(history), using: p)
                for try await chunk in stream {
                    guard let self else { return }
                    answer.text += chunk
                    self.scheduleRender()
                }
            } catch let e as AIError where e == .cancelled {
                // Stopped by the user: keep the partial answer.
            } catch is CancellationError {
            } catch let e as AIError {
                answer.error = e
            } catch {
                answer.error = .network(error.localizedDescription)
            }
            answer.isStreaming = false
            guard let self else { return }
            self.task = nil
            self.input.isGenerating = false
            self.renderLast(scroll: true)
        }
    }

    private func stop() {
        task?.cancel()
    }

    private func retryLast() {
        guard task == nil, let last = messages.last, last.role == .assistant else { return }
        startAnswer()
    }

    // MARK: Rendering

    private func scheduleRender() {
        guard !renderScheduled else { return }
        renderScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            guard let self else { return }
            self.renderScheduled = false
            self.renderLast(scroll: true)
        }
    }

    private func appendRow(for m: ChatMessage) {
        let v: NSView
        if m.role == .user {
            v = UserMessageView(text: m.text)
        } else {
            let a = AssistantMessageView()
            a.textView.onLink = { [weak self] in self?.onOpenLink?($0) }
            a.onCopy = { [weak m] in
                guard let m else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(m.text, forType: .string)
            }
            a.onRetry = { [weak self] in self?.retryLast() }
            v = a
        }
        column.addArrangedSubview(v)
        rows.append(v)
    }

    private var isNearBottom: Bool {
        let visible = scroll.contentView.bounds
        let height = scroll.documentView?.frame.height ?? 0
        return visible.maxY >= height - 60
    }

    private func renderLast(scroll doScroll: Bool) {
        renderRow(messages.count - 1, scroll: doScroll)
    }

    private func renderRow(_ i: Int, scroll doScroll: Bool = false) {
        guard messages.indices.contains(i), rows.indices.contains(i),
              messages[i].role == .assistant, let v = rows[i] as? AssistantMessageView else { return }
        let m = messages[i]
        let pinned = isNearBottom || messages.count <= 2
        let status: String?
        var isError = false
        if m.isStreaming && m.text.isEmpty { status = "Thinking\u{2026}" }
        else if let e = m.error { status = e.userMessage; isError = e != .truncated }
        else { status = nil }
        let finished = !m.isStreaming
        v.update(text: m.text, status: status, isError: isError,
                 showActions: finished && (!m.text.isEmpty || m.error != nil),
                 canRetry: finished && i == messages.count - 1, hasText: !m.text.isEmpty)
        if doScroll && pinned {
            DispatchQueue.main.async { [weak self] in self?.scrollToBottom() }
        }
    }

    private func scrollToBottom() {
        guard let doc = scroll.documentView else { return }
        doc.layoutSubtreeIfNeeded()
        let y = max(0, doc.frame.height - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}

/// Takes focus when the input is disabled (no model), so keys do not reach a hidden page or the address bar.
private final class ChatRootView: ThemedView {
    override var acceptsFirstResponder: Bool { true }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
