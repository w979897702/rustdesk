import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
    var launched = false;
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
      dummy_method_to_enforce_bundling()
    // https://github.com/leanflutter/window_manager/issues/214
    return false
  }
    
    override func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        if (launched) {
            handle_applicationShouldOpenUntitledFile();
        }
        return true
    }
    
    override func applicationDidFinishLaunching(_ aNotification: Notification) {
        if PrivacyCurtain.requested {
            NSApp.windows.forEach { $0.orderOut(nil) }
            PrivacyCurtain.shared.show()
            return
        }
        let item = NSMenuItem(title: "设置隐私密码…",
            action: #selector(PrivacyCurtain.configurePassword), keyEquivalent: "")
        item.target = PrivacyCurtain.shared
        NSApp.mainMenu?.items.first?.submenu?.insertItem(item, at: 1)
        launched = true;
        NSApplication.shared.activate(ignoringOtherApps: true);
    }
}
