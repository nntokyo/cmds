import AppKit
import WebKit
import CmdsCore

// Point at Element (docs/guide/workspaces-and-panes.md "Point at an element"; scripts and the prompt in CmdsCore,
// ElementPoint.swift): the toolbar's scope button or View › Developer › Point at Element (⇧⌘C) outlines the element
// under the pointer; a click picks it (the page never gets that click) and the composer at the bottom of the pane asks
// what is wrong. Return sends the comment, the element's facts, where its code is and a screenshot with it outlined to
// the coding agent in the terminal (`AppController.deliverElementPoint`). Esc, the button again or another page gives up.

/// A report for the agent: what the user wrote about the element.
struct ElementPointReport {
    var element: PointedElement
    var comment: String
    /// PNG of the page with the element outlined (nil: the snapshot failed).
    var screenshot: Data?
    var url: String?
    var title: String?
}

/// Where a report went.
enum ElementPointDelivery {
    /// Typed into the terminal named so.
    case sent(to: String)
    /// No terminal could take it: the prompt is on the clipboard; `reason` says why.
    case copied(reason: String)
}

extension BrowserPane {
    static let pointTitle = String(localized: "Point at Element",
                                   comment: "Browser toolbar and View › Developer: pick an element of the page and tell the agent what is wrong with it")

    var isPointing: Bool { pointToken != nil }

    @objc func pointButtonClicked(_ sender: NSButton) { togglePointing() }

    func togglePointing() {
        if isPointing { endPointing() } else { startPointing() }
    }

    /// Lets the user pick an element (nothing for a page that is not a web page). With the responsive view on, in
    /// whichever of its frames the user clicks.
    /// `takeKeyboard`: the page gets the keyboard (Esc gives up); not when an agent asked (it never moves the keyboard).
    func startPointing(takeKeyboard: Bool = true) {
        guard loadFailure == nil, pendingURL == nil, Self.isWebPage(webView.url) else {
            return NSSound.beep()
        }
        let token = UUID().uuidString
        pointToken = token
        pointURL = webView.url
        updatePointButton()
        if takeKeyboard {
            onFocus?()
            window?.makeFirstResponder(webView)  // Esc in the page gives up
        }
        let frames = responsiveView?.webViews ?? [webView]
        Task { @MainActor [weak self] in
            guard let self else { return }
            let picked = await self.pick(in: frames, token: token)
            guard self.pointToken == token else { return }  // given up or started again meanwhile
            guard let (frame, value) = picked, var element = try? value.decode(PointedElement.self) else {
                return self.endPointing()
            }
            if let info = try? await self.runPageScript(ElementPoint.sourceScript, ["token": token],
                                                        until: Date(timeIntervalSinceNow: 3), in: .page, on: frame) {
                element.merge(sourceInfo: info)
            }
            if let target = self.responsiveView?.target(of: frame) {
                element.device = [target.preset?.name, target.size.description].compactMap { $0 }.joined(separator: " ")
            }
            self.pointedFrame = frame
            guard self.pointToken == token else { return }
            if let reply = self.pointAgentReply {
                self.pointAgentReply = nil
                self.endPointing()
                reply(element)
            } else {
                self.showPointComposer(for: element)
            }
        }
    }

    /// Runs the pick in every frame (one, or the responsive view's) and answers with the first frame clicked; the others
    /// give up. Esc in any frame gives up everywhere (nil). A frame whose script fails (a page still loading) is left out.
    private func pick(in frames: [WKWebView], token: String) async -> (WKWebView, JSONValue)? {
        await withTaskGroup(of: (Int, JSONValue?).self) { group in
            for (index, frame) in frames.enumerated() {
                group.addTask { @MainActor [weak self] in
                    let value = try? await self?.runPageScript(ElementPoint.pickScript, ["token": token],
                                                               until: Date(timeIntervalSinceNow: ElementPoint.pickTimeout),
                                                               on: frame)
                    return (index, value)
                }
            }
            var winner: (WKWebView, JSONValue)?
            var settled = false
            for await (index, value) in group {
                guard !settled else { continue }
                guard let value else { continue }  // the script failed in that frame
                settled = true
                if value != .null { winner = (frames[index], value) }
                for (other, frame) in frames.enumerated() where other != index {
                    _ = try? await runPageScript(ElementPoint.cancelScript, [:], until: Date(timeIntervalSinceNow: 2), on: frame)
                }
            }
            return winner
        }
    }

    /// `browser.point`: lets the user pick an element for the agent, with `prompt` (what the agent asks for) in the
    /// notice. Throws a 409 error when the user gives up (Esc, Cancel, another page) and 408 after `timeout` seconds.
    func pointForAgent(prompt: String?, timeout: TimeInterval) async throws -> PointedElement {
        endPointing()  // a pick of the user's own, or another agent's, gives way
        guard loadFailure == nil, Self.isWebPage(webView.url) else {
            throw RPCError.invalidParams("the pane shows no web page to point at")
        }
        return try await withCheckedThrowingContinuation { continuation in
            let once = AgentPickAnswer(continuation)
            let answer = once.resume
            pointAgentReply = { [weak self] element in
                self?.showNotice(nil)
                if let element {
                    answer(.success(element))
                } else {
                    answer(.failure(RPCError(code: ElementPoint.cancelledCode, message: "the user did not point at an element")))
                }
            }
            startPointing(takeKeyboard: false)
            guard isPointing else {
                pointAgentReply = nil
                return answer(.failure(RPCError.invalidParams("the page cannot be pointed at")))
            }
            showNotice(.agentPointing(prompt: prompt), onCancel: { [weak self] in self?.endPointing() })
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                MainActor.assumeIsolated {
                    guard !once.answered else { return }
                    self?.pointAgentReply = nil
                    self?.endPointing()
                    self?.showNotice(nil)
                    answer(.failure(RPCError(code: 408, message: "timed out after \(Int(timeout)) s: no element was pointed at")))
                }
            }
        }
    }

    /// Gives up: removes the outline and the composer (the page keeps the keyboard if the composer had it).
    func endPointing() {
        if let reply = pointAgentReply {  // the agent is told it was given up
            pointAgentReply = nil
            reply(nil)
        }
        guard pointToken != nil else { return }
        pointToken = nil
        pointURL = nil
        pointedElement = nil
        pointedFrame = nil
        if let composer = pointComposer {
            let hadKeyboard = (window?.firstResponder as? NSView)?.isDescendant(of: composer) == true
            composer.removeFromSuperview()
            pointComposer = nil
            if hadKeyboard { window?.makeFirstResponder(webView) }
        }
        updatePointButton()
        for frame in responsiveView?.webViews ?? [webView] {
            Task { [weak self] in
                _ = try? await self?.runPageScript(ElementPoint.clearScript, [:], until: Date(timeIntervalSinceNow: 2), on: frame)
            }
        }
    }

    func updatePointButton() {
        pointButton.contentTintColor = isPointing ? ChromeColors.horizon : nil
    }

    private func showPointComposer(for element: PointedElement) {
        pointedElement = element
        pointComposer?.removeFromSuperview()
        let composer = ElementComposerBar(element: element.summary, target: pointTargetName?())
        composer.onSend = { [weak self] text in self?.sendPoint(text) }
        composer.onCancel = { [weak self] in self?.endPointing() }
        composer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(composer)  // above the page: never in its screenshot
        let inset = Self.noticeInset
        NSLayoutConstraint.activate([
            composer.leadingAnchor.constraint(equalTo: viewportHost.leadingAnchor, constant: inset),
            composer.trailingAnchor.constraint(equalTo: viewportHost.trailingAnchor, constant: -inset),
            composer.bottomAnchor.constraint(equalTo: viewportHost.bottomAnchor, constant: -inset),
        ])
        pointComposer = composer
        window?.makeFirstResponder(composer.field)
    }

    /// Takes the screenshot (the outline is in the page, the composer is not), then hands the report to the owner.
    func sendPoint(_ text: String) {
        let comment = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let element = pointedElement, let token = pointToken else { return }
        guard !comment.isEmpty else { return NSSound.beep() }
        pointComposer?.isEnabled = false
        Task { @MainActor [weak self] in
            guard let self else { return }
            let png = try? await self.pointScreenshot()
            guard self.pointToken == token else { return }
            let report = ElementPointReport(element: element, comment: comment, screenshot: png,
                                            url: self.currentURL?.absoluteString, title: self.pageTitle)
            let delivery = self.onPointAtElement?(report) ?? .copied(reason: String(localized: "no terminal"))
            self.endPointing()
            switch delivery {
            case .sent(let target): self.showNotice(.pointSent(target: target))
            case .copied(let reason): self.showNotice(.pointCopied(reason: reason))
            }
        }
    }
}

extension BrowserPane {
    /// The page the element was picked in, with its outline: a responsive frame at its device size, else the pane's.
    func pointScreenshot() async throws -> Data {
        guard let responsiveView, let frame = pointedFrame, let target = responsiveView.target(of: frame) else {
            return try await snapshot()
        }
        return try await OffscreenRenderHost.rendering(responsiveView) {
            let configuration = WKSnapshotConfiguration()
            configuration.snapshotWidth = NSNumber(value: target.size.width)
            return try await Self.png(of: frame, configuration: configuration)
        }
    }
}

/// Resumes `browser.point`'s continuation once: the pick, the user giving up or the timeout, whichever comes first.
@MainActor
private final class AgentPickAnswer {
    private var continuation: CheckedContinuation<PointedElement, Error>?
    var answered: Bool { continuation == nil }

    init(_ continuation: CheckedContinuation<PointedElement, Error>) { self.continuation = continuation }

    func resume(_ result: Result<PointedElement, Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}

/// The composer at the bottom of a browser pane: which element was picked and a field for what is wrong with it.
/// Return sends, Esc or × gives up.
@MainActor
final class ElementComposerBar: NSVisualEffectView, NSTextFieldDelegate {
    let field = NSTextField()
    var onSend: ((String) -> Void)?
    var onCancel: (() -> Void)?
    private let sendButton: NSButton

    var isEnabled = true {
        didSet {
            field.isEnabled = isEnabled
            sendButton.isEnabled = isEnabled
        }
    }

    init(element: String, target: String?) {
        sendButton = NSButton(title: String(localized: "Send", comment: "Point at Element composer: send to the agent"),
                              target: nil, action: nil)
        super.init(frame: .zero)
        material = .popover
        blendingMode = .withinWindow
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        LayerColors.set(self, border: ChromeColors.failed.dynamicAlpha(0.6))
        setAccessibilityIdentifier("cmds.browserPointComposer")

        let icon = NSImageView(image: NSImage(systemSymbolName: "scope", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        icon.contentTintColor = ChromeColors.failed
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let label = NSTextField(labelWithString: element)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
        label.toolTip = element

        field.placeholderString = target.map {
            String(localized: "What is wrong? Return sends it to \($0)",
                   comment: "Point at Element composer placeholder; the argument is the terminal's name")
        } ?? String(localized: "What is wrong? Return copies it (no agent in this workspace)",
                    comment: "Point at Element composer placeholder without an agent terminal")
        field.font = .systemFont(ofSize: 12)
        field.bezelStyle = .roundedBezel
        field.controlSize = .small
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.delegate = self
        field.setAccessibilityIdentifier("cmds.browserPointField")
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        sendButton.target = self
        sendButton.action = #selector(sendClicked)
        sendButton.bezelStyle = .rounded
        sendButton.controlSize = .small
        sendButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        sendButton.bezelColor = .controlAccentColor
        sendButton.setContentHuggingPriority(.required, for: .horizontal)
        let close = BrowserPane.toolbarButton("xmark", label: String(localized: "Cancel"))
        close.target = self
        close.action = #selector(cancelClicked)

        let stack = NSStackView(views: [icon, label, field, sendButton, close])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func sendClicked() { onSend?(field.stringValue) }
    @objc private func cancelClicked() { onCancel?() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            onSend?(field.stringValue)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel?()
            return true
        default:
            return false
        }
    }
}

#if DEBUG
extension BrowserPane {
    /// `debug.point` (tests only): `action` `start` / `cancel` / `send` (with `text`), then the state: pointing, the
    /// picked element, the composer's placeholder and the notice shown.
    func debugPoint(action: String?, text: String?) -> JSONValue {
        switch action {
        case "start": startPointing()
        case "cancel": endPointing()
        case "send": sendPoint(text ?? "")
        default: break
        }
        var state: [String: JSONValue] = ["pointing": .bool(isPointing),
                                          "composer": pointComposer.map { .string($0.field.placeholderString ?? "") } ?? .null,
                                          "notice": noticeText.map(JSONValue.string) ?? .null]
        if let element = pointedElement, let data = try? JSONEncoder().encode(element),
           let value = try? JSONDecoder().decode(JSONValue.self, from: data) {
            state["element"] = value
        }
        return .object(state)
    }
}
#endif
