// Run with "swift scripts/test-chat-focus.swift [path to LightNote.app]".
// Opt in only on an unlocked Mac. This types into two temporary test windows.
import AppKit

let app = NSApplication.shared
let original = NSWorkspace.shared.frontmostApplication
let bundle = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first(where: { !$0.hasPrefix("--") }) ?? "/Applications/LightNote.app")
let floating = CommandLine.arguments.contains("--panel")
let systemPointer = CommandLine.arguments.contains("--system-pointer")
let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let log = folder.appendingPathComponent("output")
let ready = folder.appendingPathComponent("ready")
let child = Process()

struct Failure: Error { let message: String }

@MainActor func runTest() async throws {
    guard CGPreflightPostEventAccess() else { throw Failure(message: "Cannot post test keys in this shell") }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    try Data().write(to: log)
    child.executableURL = bundle.appendingPathComponent("Contents/MacOS/LightNote")
    child.arguments = ["--self-test", "--focus-self-test"]
    if systemPointer { child.arguments?.append("--system-pointer") }
    if CommandLine.arguments.contains("--pressure-only") { child.arguments?.append("--pressure-only") }
    child.environment = ProcessInfo.processInfo.environment.merging(["LIGHTNOTE_CHAT_TEST_READY":ready.path]) { _, new in new }
    child.standardOutput = try FileHandle(forWritingTo: log)
    try child.run()
    defer {
        if child.isRunning { child.terminate() }
        print((try? String(contentsOf: log, encoding: .utf8)) ?? "")
        original?.activate(options: [])
    }
    func output(_ token: String) -> Bool {
        (try? String(contentsOf: log, encoding: .utf8).contains(token)) == true
    }
    func wait(_ phase: String, until condition: () -> Bool) async throws {
        for _ in 0..<1500 {
            if condition() { return }
            if !child.isRunning { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
        throw Failure(message: "\(phase) timed out, chat=\(getpid()), editor=\(child.processIdentifier), front=\(front), chatActive=\(app.isActive), key=\(app.keyWindow != nil)")
    }
    let screen = NSScreen.screens.first!.visibleFrame
    let rect = NSRect(x: screen.midX - 180, y: screen.maxY - 205, width: 360, height: 90)
    let window = floating
        ? NSPanel(contentRect: rect, styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        : NSWindow(contentRect: rect, styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.title = "LightNote 단축키 테스트용 입력란"
    window.hidesOnDeactivate = false
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let text = NSTextView(frame: NSRect(x: 12, y: 12, width: 336, height: 66))
    window.contentView!.addSubview(text)
    try await wait("Opening editor") { output("EDITOR_READY") }
    window.level = .floating
    window.makeKeyAndOrderFront(nil)
    window.orderFrontRegardless()
    window.makeFirstResponder(text)
    if !floating { NSRunningApplication.current.activate(options: []) }
    try await Task.sleep(for: .milliseconds(150))
    func press(in number: Int, at point: CGPoint, drag: Bool) async throws {
        let screenPoint = CGPoint(x: point.x, y: NSScreen.screens[0].frame.height - point.y)
        guard NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == number else {
            throw Failure(message: "Test window is covered")
        }
        let oldPoint = CGEvent(source: nil)?.location
        let types: [CGEventType] = drag ? [.leftMouseDown, .leftMouseDragged, .leftMouseUp] : [.leftMouseDown, .leftMouseUp]
        for (i, type) in types.enumerated() {
            let location = CGPoint(x: screenPoint.x + (drag ? CGFloat(i * 20) : 0), y: screenPoint.y)
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: location, mouseButton: .left)?.post(tap: .cgSessionEventTap)
            try await Task.sleep(for: .milliseconds(15))
        }
        if let oldPoint { CGWarpMouseCursorPosition(oldPoint) }
    }
    // Only post a key while one of the two test processes is in front.
    func typeKey(_ code: CGKeyCode) throws {
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard child.isRunning, pid == getpid() || pid == child.processIdentifier else {
            throw Failure(message: "Another app is in front")
        }
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
            event.flags = []
            event.post(tap: .cgSessionEventTap)
        }
    }
    for turn in 1...2 {
        if turn > 1 || !window.isKeyWindow {
            try await press(in: window.windowNumber, at: window.convertPoint(toScreen: NSPoint(x: 50, y: 35)), drag: false)
        }
        try await wait("Chat input") { window.isKeyWindow && window.firstResponder === text && (floating || app.isActive) }
        let previous = text.string
        // A digit commits immediately even when an input method is composing Hangul.
        try typeKey(29)
        try await wait("Typing in chat") { text.string != previous }
        let before = text.string
        try Data().write(to: URL(fileURLWithPath: ready.path + "\(turn)"))
        if systemPointer {
            let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
            let data = lines.first(where: { $0.hasPrefix("EDITOR_READY ") })?.split(separator:" ").dropFirst().compactMap { Double($0) }
            guard let data, data.count == 3 else { throw Failure(message: "Missing note position") }
            try await press(in: Int(data[0]), at: CGPoint(x: data[1], y: data[2]), drag: true)
        }
        try await wait("Drawing in note") { output("STROKE_FINISHED \(turn)") }
        try await Task.sleep(for: .milliseconds(100))
        for (code, tool): (CGKeyCode, String) in [(14, "ERASER"), (3, "PEN")] {
            try typeKey(code)
            try await wait("Keyboard delivery \(tool) \(turn)") { output("\(tool) \(turn)") || text.string != before }
            guard text.string == before else {
                throw Failure(message: "Shortcut \(tool) went into the chat on turn \(turn)")
            }
            guard !window.isKeyWindow || !child.isRunning else {
                throw Failure(message: "Chat retained its keyboard cursor after \(tool) on turn \(turn)")
            }
        }
    }
    try await wait("Note closed") { !child.isRunning }
    guard child.terminationStatus == 0, output("CHAT_TO_EDITOR_PASSED") else {
        throw Failure(message: "Editor test failed")
    }
}

app.setActivationPolicy(.regular)
Task { @MainActor in
    do { try await runTest(); exit(0) }
    catch { print("CHAT_FOCUS_FAILED", error); exit(1) }
}
app.run()
