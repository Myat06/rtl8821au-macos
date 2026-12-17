// Menu bar app for the TP-Link (RTL8821AU) USB Wi-Fi adapter.
// Scans with the bundled `scan`, connects with the bundled `alfa-netd` (run as root
// through the macOS admin prompt), shows the connection state in the menu bar.
// Built by scripts/build-app.sh. Passwords live in the login Keychain (service "alfa-netd").
import AppKit
import ServiceManagement

let svc = "alfa-netd"
let logPath = "/tmp/wifi-tplink.log"
let stopPath = "/tmp/wifi-tplink.stop"
let reconnectPath = "/tmp/wifi-tplink.reconnect"   // the daemon reconnects once this exists
let libDir = "/usr/local/libexec/tplink-wifi"
let helper = libDir + "/wifi-gui-run.sh"
let installFiles = ["alfa-netd", "libusb-1.0.0.dylib", "wifi-gui-run.sh"]

struct Network { let name: String; let signal: Int; let channels: String }
enum State { case idle, scanning, connecting(String), connected(String), stopping }

// MARK: - small helpers

@discardableResult
func run(_ path: String, _ args: [String], input: String? = nil) -> (Int32, String) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
    let out = Pipe(); p.standardOutput = out; p.standardError = out
    let inp = Pipe(); if input != nil { p.standardInput = inp }
    do { try p.run() } catch { return (-1, "\(error)") }
    if let s = input { inp.fileHandleForWriting.write(s.data(using: .utf8)!); try? inp.fileHandleForWriting.close() }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

func shq(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
func secq(_ s: String) -> String {   // quoting for `security -i`
    "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
}

/// Runs a shell command as root through the standard macOS admin prompt. Main thread only.
func runAsAdmin(_ cmd: String) -> Bool {
    let esc = cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    var err: NSDictionary?
    NSAppleScript(source: "do shell script \"\(esc)\" with administrator privileges")?.executeAndReturnError(&err)
    return err == nil
}

/// The daemon, or the root helper between reconnect attempts.
func daemonRunning() -> Bool {
    run("/usr/bin/pgrep", ["-x", "alfa-netd"]).0 == 0 || run("/usr/bin/pgrep", ["-f", "tplink-wifi/wifi-gui-run.sh"]).0 == 0
}

/// Keychain account for a network: names with a trailing space (iPhone hotspots) are
/// shown without it by the scan, so try both.
func keychainAccount(_ name: String) -> String? {
    for a in [name, name + " "] where run("/usr/bin/security", ["find-generic-password", "-s", svc, "-a", a]).0 == 0 { return a }
    return nil
}

func savePassword(_ name: String, _ pw: String) -> Bool {
    // via stdin, so the password is never on a command line
    run("/usr/bin/security", ["-i"], input: "add-generic-password -U -s \(svc) -a \(secq(name)) -w \(secq(pw))\n").0 == 0
        && keychainAccount(name) != nil
}

/// Parses `scan --no-color`: 2.4 GHz password-protected networks only (what the adapter can join).
func parseScan(_ text: String) -> [Network] {
    var go = false, nets: [Network] = []
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
        if line.hasPrefix("SSID ") { go = true; continue }
        let b = Array(line.utf8)
        guard go, b.count > 40 else { continue }
        let name = String(decoding: b[0..<32], as: UTF8.self).replacingOccurrences(of: " +$", with: "", options: .regularExpression)
        let f = String(decoding: b[33...], as: UTF8.self).split(separator: " ").map(String.init)
        guard f.count >= 4, !name.isEmpty, name != "<hidden>", f[3] == "WPA/WEP", let sig = Int(f[0]) else { continue }
        let has24 = f[1].split(separator: ",").contains { Int($0).map { (1...13).contains($0) } ?? false }
        if has24 { nets.append(Network(name: name, signal: sig, channels: f[1])) }
    }
    return nets
}

func requestReconnect() { FileManager.default.createFile(atPath: reconnectPath, contents: nil) }

// MARK: - app

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let res = Bundle.main.resourcePath!
    var state = State.idle
    var networks: [Network] = []
    var scanError: String?
    var since: Date?
    var stopAsked: Date?
    var connectStarted = Date()
    var lastNet = ""
    var internet: String?   // result of the check after connecting; nil = not checked yet

    func applicationDidFinishLaunching(_ n: Notification) {
        let menu = NSMenu(); menu.delegate = self; item.menu = menu
        if daemonRunning() { state = .connected(logValue("Found: \"", "\"") ?? "network"); since = Date() }
        updateIcon()
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        if case .idle = state { scan() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { self?.checkAfterWake() }
        }
    }

    /// After sleep the AP has usually dropped us without the daemon hearing it: if the
    /// gateway does not answer, ask for a reconnect (no password prompt needed).
    func checkAfterWake() {
        guard case .connected = state, let gw = logValue("GW ", " ") else { return }
        DispatchQueue.global().async {
            if run("/sbin/ping", ["-c", "3", "-t", "8", gw]).0 != 0 { requestReconnect() }
        }
    }

    func applicationWillTerminate(_ n: Notification) {
        if daemonRunning() { FileManager.default.createFile(atPath: stopPath, contents: nil) }
    }

    // MARK: state

    func updateIcon() {
        // An antenna, not the Wi-Fi fan, so it is not mistaken for the Mac's own Wi-Fi.
        let on = "antenna.radiowaves.left.and.right", off = on + ".slash"
        let (sym, busy, tip): (String, Bool, String)
        switch state {
        case .idle: (sym, busy, tip) = (off, false, "TP-Link Wi-Fi: not connected")
        case .scanning: (sym, busy, tip) = (on, true, "TP-Link Wi-Fi: scanning")
        case .connecting(let n): (sym, busy, tip) = (on, true, "TP-Link Wi-Fi: connecting to \(n)")
        case .connected(let n): (sym, busy, tip) = (on, false, "TP-Link Wi-Fi: \(n)")
        case .stopping: (sym, busy, tip) = (off, true, "TP-Link Wi-Fi: disconnecting")
        }
        item.button?.image = NSImage(systemSymbolName: sym, accessibilityDescription: tip)
        item.button?.title = " TP"
        item.button?.imagePosition = .imageLeading
        item.button?.alphaValue = busy ? 0.45 : 1
        item.button?.toolTip = tip
    }

    func set(_ s: State) { state = s; updateIcon() }

    func log() -> String { (try? String(contentsOfFile: logPath, encoding: .utf8)) ?? "" }

    func logValue(_ prefix: String, _ end: String) -> String? {
        guard let r = log().range(of: prefix, options: .backwards) else { return nil }
        let rest = log()[r.upperBound...]
        return rest.range(of: end).map { String(rest[..<$0.lowerBound]) }
    }

    /// "Bridge running" appears after the last "[app] connection dropped" line.
    func upAfterLastDrop(_ l: String) -> Bool {
        guard let up = l.range(of: "Bridge running", options: .backwards) else { return false }
        guard let drop = l.range(of: "[app] connection dropped", options: .backwards) else { return true }
        return up.lowerBound > drop.lowerBound
    }

    /// Turns the daemon's log into a message a person can act on.
    func explainFailure(_ n: String, _ l: String) {
        let has = { (k: String) in l.contains(k) }
        if has("a password is required") {
            alert("Setup needed", "Choose the network again; the app will ask for your Mac password once to finish setup.")
        } else if has("No device.") {
            alert("TP-Link adapter not found", "Plug the TP-Link adapter in (or re-plug it) and try again.")
        } else if has(" not found (2.4GHz") {
            alert("\"\(n)\" not found", "The network did not answer on 2.4 GHz. It may be out of range, 5 GHz only, or the name may be different (names are case-sensitive).")
        } else if has("[wpa] no msg3") {
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert(); a.messageText = "Wrong password for \"\(n)\"?"
            a.informativeText = "The network did not accept the saved password."
            a.addButton(withTitle: "Change Password…"); a.addButton(withTitle: "Cancel")
            if a.runModal() == .alertFirstButtonReturn, askPassword(n) { connect(n) }
        } else if has("[wpa] Auth failed") || has("[wpa] Assoc failed") {
            alert("\"\(n)\" refused the connection", "The router did not let this adapter join. It may need WPA3 or a login (Enterprise), block new devices, or be busy. Try again, or try another network.")
        } else if has("No DHCP") {
            alert("Joined \"\(n)\" but got no IP address", "The network did not give this Mac an address. Try again in a minute; if it keeps happening, the network may limit devices.")
        } else {
            let last = l.split(separator: "\n").filter { !$0.hasPrefix("[stat]") }.suffix(4).joined(separator: "\n")
            alert("Could not connect to \(n)", last.isEmpty ? "The connection did not start." : last)
        }
    }

    /// After connecting: is there real internet, or only a link (bad DNS, login page)?
    func checkInternet() {
        DispatchQueue.global().async {
            let (rc, out) = run("/usr/bin/curl", ["-s", "-m", "10", "http://captive.apple.com/hotspot-detect.html"])
            let r = rc == 0 && out.contains("Success") ? "Internet: OK"
                  : rc == 0 ? "Internet: the network wants a login page — open Safari"
                  : "Internet: not reachable (connected to Wi-Fi only)"
            DispatchQueue.main.async { self.internet = r }
        }
    }

    func tick() {
        switch state {
        case .connecting(let n):
            let l = log()
            if upAfterLastDrop(l) { since = Date(); set(.connected(n)); checkInternet() }
            else if !daemonRunning() && Date().timeIntervalSince(connectStarted) > 8 {
                set(.idle); explainFailure(n, l)
            }
        case .connected(let n):
            if !upAfterLastDrop(log()) && daemonRunning() { set(.connecting(n)); return }   // helper is reconnecting
            if !daemonRunning() {
                set(.idle)
                let l = log()
                alert("Disconnected from \(n)", l.contains("[app] connection dropped")
                      ? "The network kept dropping the connection and reconnecting did not work (5 tries). Move closer to the router, or try again later."
                      : "The connection ended (the network may have dropped it).")
            }
        case .stopping:
            if !daemonRunning() { set(.idle); try? FileManager.default.removeItem(atPath: stopPath) }
            else if let t = stopAsked, Date().timeIntervalSince(t) > 15 { stopAsked = nil; forceStop() }
        default: break
        }
    }

    // MARK: menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func info(_ s: String) { let i = NSMenuItem(title: s, action: nil, keyEquivalent: ""); i.isEnabled = false; menu.addItem(i) }
        func add(_ s: String, _ a: Selector, _ obj: Any? = nil) {
            let i = NSMenuItem(title: s, action: a, keyEquivalent: ""); i.target = self; i.representedObject = obj; menu.addItem(i)
        }
        switch state {
        case .idle: info("TP-Link Wi-Fi: not connected")
        case .scanning: info("Scanning for networks…")
        case .connecting(let n): info(log().contains("[app] connection dropped") ? "Reconnecting to \(n)…" : "Connecting to \(n)…")
            menu.addItem(.separator()); add("Cancel", #selector(disconnect))
        case .stopping: info("Disconnecting…")
        case .connected(let n):
            info("Connected: \(n)")
            if let ip = logValue("ACK: IP ", " ") { info("IP address: \(ip)") }
            if let t = since { info("Connected for \(Int(Date().timeIntervalSince(t)) / 60) min") }
            if let st = log().split(separator: "\n").last(where: { $0.hasPrefix("[stat]") }) {
                let v = { (k: String) in st.range(of: k + "=").map { String(st[$0.upperBound...].prefix { $0.isNumber }) } ?? "?" }
                info("Packets sent \(v("utun_out")) · received \(v("rx_ip"))")
            }
            info(internet ?? "Internet: checking…")
            menu.addItem(.separator())
            add("Reconnect", #selector(reconnectNow))
            add("Disconnect", #selector(disconnect))
        }
        if case .idle = state {
            menu.addItem(.separator())
            if let e = scanError { info(e) }
            else if networks.isEmpty { info("No networks found yet") }
            for n in networks {
                let saved = keychainAccount(n.name) != nil
                add("\(n.name)   \(n.signal) dBm\(saved ? "" : "  (needs password)")", #selector(connectItem(_:)), n.name)
            }
            add("Other Network…", #selector(otherNetwork))
            add("Scan Again", #selector(scanAgain))
            menu.addItem(.separator())
            add("Change Password…", #selector(changePassword))
        }
        menu.addItem(.separator())
        add("Show Log", #selector(showLog))
        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self; login.state = SMAppService.mainApp.status == .enabled ? .on : .off; menu.addItem(login)
        info("2.4 GHz WPA2 networks only")
        let q = NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"); menu.addItem(q)
    }

    // MARK: actions

    @objc func scanAgain() { scan() }

    @objc func showLog() { NSWorkspace.shared.open(URL(fileURLWithPath: logPath)) }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            alert("Could not change Open at Login", "\(error.localizedDescription)\nYou can add the app in System Settings > General > Login Items.")
        }
    }

    func scan() {
        set(.scanning); scanError = nil
        let scanBin = res + "/scan"
        DispatchQueue.global().async {
            let (_, out) = run(scanBin, ["--no-color"])
            let nets = parseScan(out)
            DispatchQueue.main.async {
                self.networks = nets
                if out.contains("No supported adapter") { self.scanError = "Adapter not found: plug in the TP-Link" }
                self.set(.idle)
            }
        }
    }

    @objc func connectItem(_ sender: NSMenuItem) { if let n = sender.representedObject as? String { connect(n) } }

    @objc func otherNetwork() {
        guard let n = askText("Network name", "Type the exact network name (2.4 GHz, WPA2 with a password).") else { return }
        connect(n)
    }

    @objc func changePassword() {
        guard let n = askText("Change password", "Network name:", networks.first?.name ?? "") else { return }
        _ = askPassword(n)
    }

    func connect(_ name: String) {
        var acct = keychainAccount(name)
        if acct == nil { guard askPassword(name) else { return }; acct = keychainAccount(name) }
        guard let a = acct else { return }
        let (rc, pw) = run("/usr/bin/security", ["find-generic-password", "-s", svc, "-a", a, "-w"])
        guard rc == 0 else { alert("Could not read the saved password", pw); return }
        let psk = String(pw.dropLast(pw.hasSuffix("\n") ? 1 : 0))
        guard ensureInstalled() else { return }

        try? FileManager.default.removeItem(atPath: stopPath)
        FileManager.default.createFile(atPath: logPath, contents: nil)
        guard let logFH = FileHandle(forWritingAtPath: logPath) else { alert("Could not open the log", logPath); return }
        // The passphrase goes through a pipe, never a file or a command line. Not waited for:
        // the helper runs for the whole session and outlives the app if it quits.
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        p.arguments = ["-n", helper, a]
        let inp = Pipe(); p.standardInput = inp; p.standardOutput = logFH; p.standardError = logFH
        do { try p.run() } catch { alert("Could not start the connection", "\(error)"); return }
        inp.fileHandleForWriting.write((psk + "\n").data(using: .utf8)!); try? inp.fileHandleForWriting.close()
        set(.connecting(name)); connectStarted = Date(); lastNet = name; internet = nil
    }

    /// The root helper is installed, matches this app's copy, and sudo runs it without a password.
    func helperReady() -> Bool {
        for f in installFiles where !FileManager.default.contentsEqual(atPath: res + "/" + f, andPath: libDir + "/" + f) { return false }
        return run("/usr/bin/sudo", ["-n", helper, "--check"]).0 == 0
    }

    /// One admin prompt: install the daemon root-owned in /usr/local/libexec/tplink-wifi (macOS
    /// keeps a root process from running files in the user's folders) and allow this user to
    /// run only its helper through sudo without a password. Asked again only after an update.
    func ensureInstalled() -> Bool {
        if helperReady() { return true }
        let user = NSUserName()
        guard user.range(of: "^[A-Za-z0-9_.-]+$", options: .regularExpression) != nil else { alert("Unsupported user name", user); return false }
        let stage = NSTemporaryDirectory() + "tplink-stage-" + UUID().uuidString
        do {
            try FileManager.default.createDirectory(atPath: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            for f in installFiles { try FileManager.default.copyItem(atPath: res + "/" + f, toPath: stage + "/" + f) }
        } catch { alert("Could not prepare the install", "\(error)"); return false }
        defer { try? FileManager.default.removeItem(atPath: stage) }
        let files = installFiles.map { shq(stage + "/" + $0) }.joined(separator: " ")
        let rule = "\(user) ALL=(root) NOPASSWD: \(helper)"
        let cmd = "install -d -o root -g wheel -m 755 \(libDir) && install -o root -g wheel -m 755 \(files) \(libDir)/ && "
            + "printf '%s\\n' \(shq(rule)) > /etc/sudoers.d/tplink-wifi.new && chmod 440 /etc/sudoers.d/tplink-wifi.new && "
            + "visudo -cf /etc/sudoers.d/tplink-wifi.new && mv /etc/sudoers.d/tplink-wifi.new /etc/sudoers.d/tplink-wifi"
        NSApp.activate(ignoringOtherApps: true)
        guard runAsAdmin(cmd) else { return false }   // cancelled or failed
        if helperReady() { return true }
        alert("Setup did not finish", "The helper was installed but sudo still asks for a password. Check /etc/sudoers.d/tplink-wifi.")
        return false
    }

    @objc func reconnectNow() { requestReconnect() }

    @objc func disconnect() {
        set(.stopping); stopAsked = Date()
        FileManager.default.createFile(atPath: stopPath, contents: nil)   // the daemon stops itself and restores routing
    }

    /// Last resort if the daemon did not stop on its own: stop it as root and undo what it set up.
    func forceStop() {
        DispatchQueue.global().async {
            let ok = run("/usr/bin/sudo", ["-n", helper, "--force-stop"]).0 == 0
            DispatchQueue.main.async {
                if !ok { self.set(.idle); self.alert("Could not stop the connection", "Run in Terminal: sudo pkill -9 -x alfa-netd; networksetup -setairportpower en0 on") }
            }
        }
    }

    // MARK: dialogs

    func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert(); a.messageText = title; a.informativeText = text; a.runModal()
    }

    func askText(_ title: String, _ text: String, _ initial: String = "") -> String? {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert(); a.messageText = title; a.informativeText = text
        a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24)); f.stringValue = initial; a.accessoryView = f
        a.window.initialFirstResponder = f
        guard a.runModal() == .alertFirstButtonReturn, !f.stringValue.isEmpty else { return nil }
        return f.stringValue
    }

    /// Password dialog with a "Show password" checkbox; saves to the Keychain. Returns true if saved.
    func askPassword(_ name: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert(); a.messageText = "Password for \"\(name)\""
        a.informativeText = "Saved in your Keychain on this Mac."
        a.addButton(withTitle: "Save"); a.addButton(withTitle: "Cancel")
        let hidden = NSSecureTextField(frame: NSRect(x: 0, y: 30, width: 260, height: 24))
        let shown = NSTextField(frame: hidden.frame); shown.isHidden = true
        let toggle = NSButton(checkboxWithTitle: "Show password", target: nil, action: nil); toggle.frame = NSRect(x: 0, y: 0, width: 260, height: 22)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 56)); [hidden, shown, toggle].forEach(box.addSubview)
        let flip = ToggleTarget(hidden: hidden, shown: shown); toggle.target = flip; toggle.action = #selector(ToggleTarget.flip(_:))
        a.accessoryView = box; a.window.initialFirstResponder = hidden
        let answer = withExtendedLifetime(flip) { a.runModal() }   // the checkbox target is weak
        guard answer == .alertFirstButtonReturn else { return false }
        let pw = toggle.state == .on ? shown.stringValue : hidden.stringValue
        guard pw.count >= 8 else { alert("Password too short", "WPA2 passwords have at least 8 characters."); return false }
        if !savePassword(name, pw) { alert("Could not save the password", ""); return false }
        return true
    }
}

final class ToggleTarget: NSObject {
    let hidden: NSSecureTextField, shown: NSTextField
    init(hidden: NSSecureTextField, shown: NSTextField) { self.hidden = hidden; self.shown = shown }
    @objc func flip(_ b: NSButton) {
        if b.state == .on { shown.stringValue = hidden.stringValue } else { hidden.stringValue = shown.stringValue }
        shown.isHidden = b.state != .on; hidden.isHidden = b.state == .on
    }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // menu bar only, no Dock icon
app.run()
