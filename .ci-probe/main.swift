import AppKit
// Sandboxed probe: drives the real HyperFocusManager.
let app = NSApplication.shared
app.setActivationPolicy(.regular)
func log(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }
@MainActor func dump(_ label: String) {
    log("== \(label) front=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
    let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
    for w in l where (w["kCGWindowLayer"] as? Int ?? 99) < 25 {
        let b = w["kCGWindowBounds"] as! [String: Any]
        log("  L\(w["kCGWindowLayer"]!) #\(w["kCGWindowNumber"]!) \(w["kCGWindowOwnerName"] ?? "?") \(b["X"]!),\(b["Y"]!) \(b["Width"]!)x\(b["Height"]!)")
    }
}
@MainActor func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
@MainActor func open(_ id: String) async {
    let c = NSWorkspace.OpenConfiguration(); c.activates = true
    _ = try? await NSWorkspace.shared.openApplication(at: NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)!, configuration: c)
}
Task { @MainActor in
    log("sandbox home=\(NSHomeDirectory())")
    let w = NSWindow(contentRect: NSRect(x: 40, y: 80, width: 200, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
    w.title = "PROBE TIMER"; w.level = .floating; w.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
    await wait(1); dump("before")
    UserDefaults.standard.set(true, forKey: HyperFocusManager.enabledKey)
    UserDefaults.standard.set(HyperFocusManager.encodeApps([
        .init(bundleID: "com.apple.TextEdit", name: "TextEdit"),
        .init(bundleID: "com.apple.calculator", name: "Calculator")]), forKey: HyperFocusManager.appsKey)
    let m = HyperFocusManager.shared
    m.begin(); await wait(6); dump("1 begin (TextEdit+Calculator)"); await wait(4)
    await open("com.apple.ScriptEditor2"); await wait(3); dump("2 switched to unchosen Script Editor"); await wait(3)
    await open("com.apple.calculator"); await wait(4); dump("3 back to Calculator"); await wait(4)
    m.toggleDimming(); await wait(1); dump("4 paused dimming=\(m.isDimming)")
    m.toggleDimming(); await wait(4); dump("5 resumed"); await wait(8)
    dump("6 after dim click")
    NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").first?.hide()
    NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.calculator").first?.hide()
    await wait(3); dump("7 chosen apps hidden")
    m.end(); await wait(1); dump("8 end")
    exit(0)
}
app.run()
