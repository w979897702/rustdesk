import Cocoa
import CommonCrypto
import LocalAuthentication

private final class CurtainWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

final class PrivacyCurtain: NSObject {
    static let shared = PrivacyCurtain()
    static let requested = CommandLine.arguments.contains("--privacy-curtain")
    private let credentialKey = "RustDeskPrivacyPasswordVerifier"
    private var windows: [NSWindow] = []
    private let passwordButton = NSButton()
    private var context: LAContext?
    private var passwordMode = false
    private var retryAfter = Date.distantPast
    private var passwordRetryAfter = Date.distantPast
    private var mouseMonitor: Any?
    private let field = NSSecureTextField()
    private let status = NSTextField(labelWithString: "")

    private func verifier(_ password: String, salt: Data) -> Data? {
        let input = Array(password.utf8)
        var result = [UInt8](repeating: 0, count: 32)
        let rc = input.withUnsafeBytes { bytes in
            salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                    bytes.bindMemory(to: Int8.self).baseAddress, bytes.count,
                    saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &result, 32)
            }
        }
        return rc == kCCSuccess ? Data(result) : nil
    }

    @objc func configurePassword() {
        let auth = LAContext()
        auth.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "设置 RustDesk 本机隐私密码") { ok, _ in
            DispatchQueue.main.async {
                guard ok else { return }
                let alert = NSAlert()
                alert.messageText = "设置隐私密码"
                alert.informativeText = "在此 Mac 上输入这个密码即可退出 RustDesk 隐私画面。请至少输入 8 个字符。"
                let first = NSSecureTextField(), second = NSSecureTextField()
                first.placeholderString = "新密码"
                second.placeholderString = "再次输入"
                let stack = NSStackView(views: [first, second])
                stack.orientation = .vertical
                stack.frame.size = NSSize(width: 280, height: 60)
                for item in [first, second] { item.widthAnchor.constraint(equalToConstant: 275).isActive = true }
                alert.accessoryView = stack
                alert.window.initialFirstResponder = first
                alert.addButton(withTitle: "保存")
                alert.addButton(withTitle: "取消")
                while alert.runModal() == .alertFirstButtonReturn {
                    let password = first.stringValue
                    guard password.count >= 8, password == second.stringValue else {
                        alert.informativeText = "两次输入须相同，且至少 8 个字符。"
                        continue
                    }
                    var salt = [UInt8](repeating: 0, count: 16)
                    guard SecRandomCopyBytes(kSecRandomDefault, 16, &salt) == errSecSuccess,
                        let digest = self.verifier(password, salt: Data(salt)) else {
                        alert.informativeText = "生成密码校验值失败，请重试。"
                        continue
                    }
                    UserDefaults.standard.set(Data(salt) + digest, forKey: self.credentialKey)
                    break
                }
            }
        }
    }

    func show() {
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = nil
        rebuild()
        FileHandle.standardOutput.write(Data([1]))
        NotificationCenter.default.addObserver(self, selector: #selector(rebuild),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { event in
            if !self.passwordMode && self.context == nil && Date() >= self.retryAfter,
                CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .mouseMoved) < 0.3 {
                self.requestFingerprint()
            }
            return event
        }
        NSApp.activate(ignoringOtherApps: true)
        requestFingerprint()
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
                field.placeholderString = "输入隐私密码后按回车"
                field.target = self
                field.action = #selector(submitPassword)
                stack.addArrangedSubview(field)
                if field.constraints.isEmpty { field.widthAnchor.constraint(equalToConstant: 240).isActive = true }
                passwordButton.title = passwordMode ? "返回 Touch ID" : "使用隐私密码"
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
        windows.first?.makeKey()
        oldWindows.forEach { $0.orderOut(nil) }
    }

    private func requestFingerprint() {
        guard context == nil, !passwordMode else { return }
        let auth = LAContext()
        guard auth.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else {
            status.stringValue = "Touch ID 暂不可用，可用隐私密码或从远程会话解开。"
            return
        }
        auth.localizedFallbackTitle = "使用隐私密码"
        context = auth
        status.stringValue = "轻触 Touch ID 即可解开"
        auth.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "退出 RustDesk 隐私模式") { ok, error in
            DispatchQueue.main.async {
                guard self.context === auth else { return }
                self.context = nil
                if ok { NSApp.terminate(nil); return }
                self.retryAfter = Date().addingTimeInterval(1)
                if (error as? LAError)?.code == .userFallback { self.usePassword(); return }
                self.status.stringValue = "移动鼠标可再次使用 Touch ID，也可以输入隐私密码。"
            }
        }
    }

    @objc private func switchMethod() {
        guard passwordMode else { usePassword(); return }
        passwordMode = false
        field.stringValue = ""
        field.isHidden = true
        passwordButton.title = "使用隐私密码"
        requestFingerprint()
    }

    @objc private func usePassword() {
        passwordButton.title = "返回 Touch ID"
        passwordMode = true
        let pending = context
        context = nil
        pending?.invalidate()
        field.isHidden = false
        windows.first?.makeKeyAndOrderFront(nil)
        windows.first?.makeFirstResponder(field)
        status.stringValue = UserDefaults.standard.data(forKey: credentialKey) == nil
            ? "尚未设置隐私密码，可从已授权的远程会话解开。" : "输入这台 Mac 的 RustDesk 隐私密码"
    }

    @objc private func submitPassword() {
        guard Date() >= passwordRetryAfter else { return }
        let password = field.stringValue
        field.stringValue = ""
        guard let record = UserDefaults.standard.data(forKey: credentialKey), record.count == 48,
            let digest = verifier(password, salt: Data(record.prefix(16))),
            digest == record.suffix(32) else {
            passwordRetryAfter = Date().addingTimeInterval(2)
            status.stringValue = "未能解开，请稍后重试或从远程会话解开。"
            return
        }
        NSApp.terminate(nil)
    }
}
