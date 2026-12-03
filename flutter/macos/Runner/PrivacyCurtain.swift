import Cocoa
import LocalAuthentication

private final class CurtainWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

final class PrivacyCurtain: NSObject {
    static let shared = PrivacyCurtain()
    static let requested = CommandLine.arguments.contains("--privacy-curtain")
    private var windows: [NSWindow] = []
    private let passwordButton = NSButton()
    private var context: LAContext?
    private var contextStartedAt = Date.distantPast
    private var passwordMode = false
    private var retryAfter = Date.distantPast
    private var passwordRetryAfter = Date.distantPast
    private var checkingPassword = false
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private let field = NSSecureTextField()
    private let status = NSTextField(labelWithString: "")

    func show() {
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = nil
        rebuild()
        FileHandle.standardOutput.write(Data([1]))
        NotificationCenter.default.addObserver(self, selector: #selector(rebuild),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            workspace.addObserver(self, selector: #selector(didWake), name: name, object: nil)
        }
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { self.handleInteraction($0) }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { event in
            self.handleInteraction(event)
            return event
        }
        requestFingerprint()
    }

    private func bringCurtainForward() {
        NSApp.activate(ignoringOtherApps: true)
        windows.first?.makeKeyAndOrderFront(nil)
        if passwordMode { windows.first?.makeFirstResponder(field) }
    }

    private func handleInteraction(_ event: NSEvent) {
        guard !passwordMode, Date() >= retryAfter else { return }
        if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type),
            let window = passwordButton.window, event.window === window,
            passwordButton.bounds.contains(passwordButton.convert(event.locationInWindow, from: nil)) {
            return
        }
        if event.type == .mouseMoved,
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .mouseMoved) >= 0.3 {
            return
        }
        if context != nil {
            guard Date().timeIntervalSince(contextStartedAt) >= 60 else { return }
            cancelFingerprint()
        }
        bringCurtainForward()
        requestFingerprint()
    }

    private func cancelFingerprint() {
        context?.invalidate()
        context = nil
    }

    @objc private func didWake() {
        cancelFingerprint()
        retryAfter = .distantPast
        bringCurtainForward()
        if !passwordMode { requestFingerprint() }
    }

    @objc private func rebuild() {
        let oldWindows = windows
        for view in [field, status, passwordButton] as [NSView] { view.removeFromSuperview() }
        windows = NSScreen.screens.enumerated().map { index, screen in
            let w = CurtainWindow(contentRect: screen.frame, styleMask: .borderless,
                backing: .buffered, defer: false)
            w.setFrame(screen.frame, display: false)
            w.backgroundColor = .black
            w.level = .screenSaver
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            w.acceptsMouseMovedEvents = true
            w.canHide = false
            let title = NSTextField(labelWithString: "RustDesk 隐私模式")
            title.font = .systemFont(ofSize: 28, weight: .semibold)
            title.textColor = .white
            let stack = NSStackView(views: [title])
            stack.orientation = .vertical
            stack.spacing = 14
            if index == 0 {
                status.textColor = .lightGray
                stack.addArrangedSubview(status)
                field.placeholderString = "输入 RustDesk 连接密码后按回车"
                field.target = self
                field.action = #selector(submitPassword)
                stack.addArrangedSubview(field)
                if field.constraints.isEmpty { field.widthAnchor.constraint(equalToConstant: 240).isActive = true }
                passwordButton.title = passwordMode ? "返回 Touch ID" : "使用连接密码"
                passwordButton.target = self
                passwordButton.action = #selector(switchMethod)
                stack.addArrangedSubview(passwordButton)
                field.isHidden = !passwordMode
            }
            let view = w.contentView!
            view.addSubview(stack)
            stack.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                stack.centerYAnchor.constraint(equalTo: view.centerYAnchor)])
            w.displayIfNeeded()
            w.orderFrontRegardless()
            return w
        }
        oldWindows.forEach { $0.orderOut(nil) }
        bringCurtainForward()
    }

    private func requestFingerprint() {
        guard context == nil, !passwordMode else { return }
        let auth = LAContext()
        guard auth.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else {
            retryAfter = Date().addingTimeInterval(1)
            status.stringValue = "Touch ID 暂不可用，可用连接密码或从远程会话解开。"
            return
        }
        auth.localizedFallbackTitle = "使用连接密码"
        context = auth
        contextStartedAt = Date()
        status.stringValue = "轻触 Touch ID 即可解开"
        auth.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "退出 RustDesk 隐私模式") { ok, error in
            DispatchQueue.main.async {
                guard self.context === auth else { return }
                self.context = nil
                if ok { NSApp.terminate(nil); return }
                self.retryAfter = Date().addingTimeInterval(1)
                if (error as? LAError)?.code == .userFallback { self.usePassword(); return }
                self.status.stringValue = "移动鼠标或按键可再次使用 Touch ID，也可以输入连接密码。"
            }
        }
    }

    @objc private func switchMethod() {
        guard passwordMode else { usePassword(); return }
        passwordMode = false
        field.stringValue = ""
        field.isHidden = true
        passwordButton.title = "使用连接密码"
        requestFingerprint()
    }

    @objc private func usePassword() {
        passwordButton.title = "返回 Touch ID"
        passwordMode = true
        cancelFingerprint()
        field.isHidden = false
        bringCurtainForward()
        status.stringValue = "输入这台 Mac 的 RustDesk 连接密码"
    }

    @objc private func submitPassword() {
        guard passwordMode, !checkingPassword, Date() >= passwordRetryAfter else { return }
        checkingPassword = true
        let password = field.stringValue
        field.stringValue = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let valid = Self.checkConnectionPassword(password)
            DispatchQueue.main.async {
                self.checkingPassword = false
                if valid == true { NSApp.terminate(nil); return }
                self.passwordRetryAfter = Date().addingTimeInterval(2)
                guard self.passwordMode else { return }
                self.status.stringValue = valid == nil
                    ? "无法校验连接密码，可从已授权的远程会话解开。"
                    : "连接密码错误，请稍后重试。"
            }
        }
    }

    private static func checkConnectionPassword(_ password: String) -> Bool? {
        // 只向父进程的管道写密码，父进程退出后仍须保持遮罩。
        for fd in [STDIN_FILENO, STDOUT_FILENO] {
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFIFO else { return nil }
        }
        guard fcntl(STDOUT_FILENO, F_SETNOSIGPIPE, 1) == 0 else { return nil }
        let line = Data(password.utf8).base64EncodedString() + "\n"
        guard fputs(line, stdout) >= 0, fflush(stdout) == 0 else { return nil }
        switch readLine(strippingNewline: false) {
        case "1\n": return true
        case "0\n": return false
        default: return nil
        }
    }
}
