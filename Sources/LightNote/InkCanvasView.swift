import AppKit
import SwiftUI
import OSLog
import UniformTypeIdentifiers

struct CanvasHost: NSViewRepresentable {
    let state: NoteState
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = InkScrollView(state: state)
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .underPageBackgroundColor
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsetsZero
        scroll.documentView = InkCanvasView(state: state)
        return scroll
    }
    func updateNSView(_ nsView: NSScrollView, context: Context) {}
}

/// AppKit preserves the gesture anchor and transforms window coordinates to paper coordinates.
@MainActor
final class InkScrollView: NSScrollView {
    private weak var state: NoteState?
    private var updatingCanvasSize = false
    init(state: NoteState) {
        self.state = state
        super.init(frame: .zero)
        allowsMagnification = true
        minMagnification = 0.25
        maxMagnification = 4
        state.resetZoom = { [weak self] in
            guard let self else { return }
            self.state?.finishInput?()
            let visible = self.contentView.bounds
            self.setMagnification(1, centeredAt: CGPoint(x: visible.midX, y: visible.midY))
            self.state?.zoom = self.magnification
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override func layout() {
        super.layout()
        ensureCanvasCoverage()
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        // AppKit can route the first click before a pending layout pass.
        // Repair coverage before hit testing so that click reaches the canvas.
        ensureCanvasCoverage()
        return super.hitTest(point)
    }
    override var magnification: CGFloat {
        didSet {
            ensureCanvasCoverage()
            state?.zoom = magnification
            state?.refreshCursor?()
        }
    }
    override func setMagnification(_ magnification: CGFloat, centeredAt point: NSPoint) {
        // Grow before AppKit constrains the new scroll bounds to the document frame.
        ensureCanvasCoverage(scale: magnification)
        super.setMagnification(magnification, centeredAt: point)
        ensureCanvasCoverage()
        state?.zoom = self.magnification
        state?.refreshCursor?()
    }
    func ensureCanvasCoverage(scale: CGFloat? = nil) {
        guard !updatingCanvasSize, let canvas = documentView as? InkCanvasView else { return }
        updatingCanvasSize = true
        defer { updatingCanvasSize = false }
        let zoom = max(0.01, scale ?? magnification)
        let size = contentView.frame.size
        let visible = contentView.bounds
        let width = max(size.width / zoom, visible.maxX)
        let height = max(size.height / zoom, visible.maxY)
        if width > canvas.frame.width || height > canvas.frame.height {
            canvas.expandWorkspace(to: NSSize(width:width,height:height))
        }

    }
    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        ensureCanvasCoverage()
        (documentView as? InkCanvasView)?.updateVisiblePage()
    }
    override func magnify(with event: NSEvent) {
        // A transform must not join input samples from different coordinate mappings.
        state?.finishInput?()
        super.magnify(with: event)
        ensureCanvasCoverage()
        documentView?.needsDisplay = true
        state?.zoom = magnification
    }
}

/// Native input and incremental live path. No SwiftUI state changes in the drag loop.
@MainActor
final class InkCanvasView: NSView {
    private struct CachedStroke {
        let path: CGPath
        let points: [CGPoint]
    }
    let state: NoteState
    private struct LaserTrace {
        let path: CGPath
        let bounds: CGRect
        let color: InkColor
        let width: CGFloat
        var releasedAt: TimeInterval?
        var opacity: Double = 1
    }
    private var activeLaser: InkPathBuilder?
    private var activeLaserColor: InkColor = .black
    private var activeLaserWidth: CGFloat = 1.5
    private var activeLaserBounds = CGRect.null
    private var laserTraces: [LaserTrace] = []
    private var laserTimer: Timer?
    var laserIsFullyVisible: Bool {
        activeLaser != nil && laserTraces.allSatisfy { $0.opacity == 1 && $0.releasedAt == nil }
    }
    var visibleLaserTraceCount: Int { laserTraces.count + (activeLaser == nil ? 0 : 1) }
    private var strokeIndex: StrokeSpatialIndex
    private var pdfDocument: CGPDFDocument?
    private let pdfPages = NSCache<NSNumber, CGImage>()
    private var cache: [UUID: CachedStroke] = [:]
    private struct ShapeDraft {
        let kind: InkShapeKind
        let start: CGPoint
        var end: CGPoint
        var constrained = false
        var grid: GridSnap?
        let color: InkColor
        let width: Double
        let id = UUID()
        let time = ProcessInfo.processInfo.systemUptime
        var endpoints: (CGPoint, CGPoint) {
            guard let grid else { return (start, end) }
            if kind == .rectangle { return grid.rectangle(from: start, to: end, square: constrained) }
            return grid.line(from: start, to: end)
        }
        var stroke: InkStroke? {
            let (a, b) = endpoints
            return InkStroke.shape(kind, from: a, to: b, constrained: constrained,
                                   color: color, width: width, id: id, time: time)
        }
    }
    private struct ResizeDrag {
        let source: CGRect
        let anchor: CGPoint
        let corner: CGPoint
        var target: CGPoint
        var displayed: CGRect
        var transform: CGAffineTransform {
            let sx = corner.x == source.midX ? 1 : abs(target.x-anchor.x)/source.width
            let sy = corner.y == source.midY ? 1 : abs(target.y-anchor.y)/source.height
            return CGAffineTransform(a: sx, b: 0, c: 0, d: sy,
                                     tx: anchor.x*(1-sx), ty: anchor.y*(1-sy))
        }
    }
    private var shapeDraft: ShapeDraft?
    private struct RotationDrag {
        let bounds: CGRect
        let startAngle: CGFloat
        var transform = CGAffineTransform.identity

        var center: CGPoint { CGPoint(x:bounds.midX,y:bounds.midY) }
    }
    private var rotationDrag: RotationDrag?
    private var resizeDrag: ResizeDrag?
    static let inkPasteboardType = NSPasteboard.PasteboardType("com.lightnote.ink-selection")
    private var imageCache: [UUID: NSImage] = [:]
    private var lastPasteChangeCount: Int?
    private var pasteRepeatCount = 0
    private var selectedIDs = Set<UUID>()
    private var selectionContainsLocked: Bool {
        selectedIDs.contains(where: isLocked)
    }
    private func isLocked(_ id: UUID) -> Bool {
        guard let entry = strokeIndex[id] else { return false }
        return state.note.strokes[entry.offset].isLocked
    }
    private lazy var selectionLockButton: SelectionLockButton = {
        let button = SelectionLockButton(title:"",target:self,action:#selector(toggleSelectionLock))
        button.bezelStyle = .rounded
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.setAccessibilityLabel("선택 객체 잠금")
        return button
    }()
    @objc func toggleSelectionLock() {
        guard !selectedIDs.isEmpty else { return }
        finishStroke(reason:"selection-lock")
        let allLocked = selectedIDs.allSatisfy(isLocked)
        state.document?.setLocked(ids:selectedIDs,locked:!allLocked)
        needsDisplay = true
    }
    private func updateSelectionLockButton() {
        let button = selectionLockButton
        guard state.tool == .selection, marqueeStart == nil, let displayed = displayedSelectionBounds else {
            button.isHidden = true; return
        }
        if button.superview == nil { addSubview(button) }
        let scale = enclosingScrollView?.magnification ?? 1
        let box = NSRect(x:displayed.midX-18/scale,y:displayed.maxY+6/scale,width:36/scale,height:26/scale)
        if button.frame != box { button.frame = box }
        let allLocked = selectedIDs.allSatisfy(isLocked)
        button.isObjectLocked = allLocked
        button.toolTip = allLocked ? "잠금 해제" : "객체 잠금"
        button.setAccessibilityLabel(allLocked ? "선택 객체 잠금 해제" : "선택 객체 잠금")
        button.isHidden = false
    }
    private var marqueeStart: CGPoint?
    private var marqueeRect: CGRect?
    private struct SelectionMove {
        let start: CGPoint
        let source: CGRect
        let gridSource: CGRect
        let minimum: CGSize
        var pointer: CGPoint
        var delta = CGSize.zero
        var viewport = CGRect.null
        var alignment = MoveAlignment(targets: [])
    }
    private var moveDrag: SelectionMove?
    private var lineGuides: [MoveAlignment.Guide] = []
    private var rectangleHoverLocation: CGPoint?
    var alignmentGuides: [MoveAlignment.Guide] { moveDrag?.alignment.guides ?? lineGuides }
    private var active: InkStroke?
    private var commandPreviousTool: InkTool?
    private var penIsStraight = false
    private var penGrid: GridSnap?
    private var paperGrid: GridSnap? {
        GridSnap(paper: state.note.paperStyle, spacing: AppPreferences.shared.gridSpacing,
                 scale: enclosingScrollView?.magnification ?? 1)
    }
    var displayedStroke: InkStroke? {
        guard let active else { return nil }
        guard penIsStraight else { return active }
        var line = active.straightened()
        if let grid = penGrid, line.samples.count == 2 {
            let (a, b) = grid.line(from: line.samples[0].point, to: line.samples[1].point)
            line.samples[0].x = a.x; line.samples[0].y = a.y
            line.samples[1].x = b.x; line.samples[1].y = b.y
        }
        return line
    }
    private func constrainPen(_ flags: NSEvent.ModifierFlags) {
        let next = active?.tool == "pen" && flags.contains(.shift)
        let grid = next && !flags.contains(.option) ? paperGrid : nil
        guard next != penIsStraight || grid != penGrid else { return }
        let old = displayedStroke?.bounds ?? .null
        penIsStraight = next
        penGrid = grid
        let dirty = old.union(displayedStroke?.bounds ?? .null)
        if !dirty.isNull { setNeedsDisplay(dirty) }
        updateLineGuides()
    }
    private var erasingLast: CGPoint?
    private var erasedIDs = Set<UUID>()
    private var liveInk = InkPathBuilder()
    private var lastTimestamp: TimeInterval = 0
    private let log = Logger(subsystem: "com.lightnote.app", category: "Input")
    private var diagnosticEvents = 0
    private var diagnosticTabletEvents = 0
    private enum PenInput { case mouse, trackedTablet, pressureOnly }
    private var penInput = PenInput.mouse
    private var trackingOtherView = false
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(state: NoteState) {
        self.state = state
        strokeIndex = StrokeSpatialIndex(state.note.strokes)
        super.init(frame: CGRect(x: 0, y: 0, width: state.note.pageWidth, height: state.note.pageHeight))
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow,
            .mouseEnteredAndExited, .mouseMoved], owner: self))
        pdfPages.totalCostLimit = 144 * 1024 * 1024
        pdfDocument = state.note.pdf.flatMap { PDFBackground.document($0.data) }
        expandWorkspaceToStoredInk()
        state.stickerSelection = { [weak self] in try self?.selectionSticker() }
        state.insertSticker = { [weak self] data in self?.insertSticker(data) ?? false }
        state.copySelectionPNG = { [weak self] in self?.performPNGAction(export: false) }
        state.exportSelectionPNG = { [weak self] in self?.performPNGAction(export: true) }
        state.copyInk = { [weak self] in self?.copySelection() }
        state.pasteInk = { [weak self] in self?.pasteSelection() }
        state.duplicateInk = { [weak self] in self?.duplicateSelection() }
        state.toggleQuickTools = { [weak self] anchor in self?.toggleQuickTools(at: anchor) }
        state.refreshAppearance = { [weak self] in
            self?.refreshRectangleHover()
            self?.needsDisplay = true
        }
        state.refreshCursor = { [weak self] in
            guard let self else { return }
            if self.state.tool != .selection {
                self.commandPreviousTool = nil
                self.clearSelection()
            }
            self.refreshToolCursor()
        }
        state.finishInput = { [weak self] in self?.finishStroke(reason: "document-action") }
        state.invalidate = { [weak self] rect, delta in
            self?.updateStrokes(delta, dirty: rect)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(appResigned),
            name: NSApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appActivated),
            name: NSApplication.didBecomeActiveNotification, object: nil)
    }
    private func updateStrokes(_ delta: RecoveryDelta?, dirty: CGRect?) {
        if let delta {
            for id in delta.removed {
                cache[id] = nil
                imageCache[id] = nil
                selectedIDs.remove(id)
            }
            // New pen strokes already have a live path. Only replacements
            // can make an existing path under the same ID stale.
            for put in delta.puts where strokeIndex[put.stroke.id] != nil {
                cache[put.stroke.id] = nil
                imageCache[put.stroke.id] = nil
            }
            strokeIndex.apply(delta, strokes: state.note.strokes)
        } else {
            clearSelection()
            strokeIndex = StrokeSpatialIndex(state.note.strokes)
            pdfPages.removeAllObjects()
            pdfDocument = state.note.pdf.flatMap { PDFBackground.document($0.data) }
            cache.removeAll()
            imageCache.removeAll()
        }
        let hasSelection = !selectedIDs.isEmpty
        if state.hasSelection != hasSelection { state.hasSelection = hasSelection }
        expandWorkspaceToStoredInk()
        if let dirty, !hasSelection { setNeedsDisplay(dirty) }
        else { needsDisplay = true }
        if dirty == nil { (enclosingScrollView as? InkScrollView)?.ensureCanvasCoverage() }
    }

    private func toolCursor() -> NSCursor {
        if [.selection, .laser, .ellipse, .rectangle, .arrow, .freeArrow].contains(state.tool) { return .crosshair }
        guard state.tool == .eraser else { return .arrow }
        // Use the actual canvas-to-window transform, matching event coordinate conversion.
        let diameter = abs(convert(NSSize(width: NoteState.eraserRadius * 2, height: 0), to: nil).width)
        let size = NSSize(width: ceil(diameter + 8), height: ceil(diameter + 8))
        let circleRect = CGRect(x: (size.width - diameter) / 2,
                                y: (size.height - diameter) / 2,
                                width: diameter, height: diameter)
        let image = NSImage(size: size, flipped: false) { _ in
            // Draw both outlines inward: nothing visible extends beyond the hit radius.
            let haloWidth = min(3, diameter * 0.5)
            let halo = NSBezierPath(ovalIn: circleRect.insetBy(dx: haloWidth / 2, dy: haloWidth / 2))
            NSColor.white.setStroke()
            halo.lineWidth = haloWidth
            halo.stroke()
            let outlineWidth = min(1, diameter * 0.25)
            let ring = NSBezierPath(ovalIn: circleRect.insetBy(dx: outlineWidth / 2, dy: outlineWidth / 2))
            NSColor.black.setStroke()
            ring.lineWidth = outlineWidth
            ring.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: size.width / 2, y: size.height / 2))
    }
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(visibleRect, cursor: toolCursor())
    }
    private func refreshToolCursor() {
        window?.invalidateCursorRects(for: self)
        if let window, (window as? NoteEditorWindow)?.hasDrawingFocus ?? window.isKeyWindow,
           visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
            toolCursor().set()
            if state.tool == .rectangle, !inputInProgress {
                rectangleHoverLocation = window.mouseLocationOutsideOfEventStream
                refreshRectangleHover()
            }
        }
    }

    // Preview the same paper coordinate used at contact without requesting focus.
    private func refreshRectangleHover(flags: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        guard let location = rectangleHoverLocation, !inputInProgress else { return }
        let point = convert(location, from: nil)
        guard state.tool == .rectangle, visibleRect.contains(point), let grid = paperGrid,
              !flags.contains(.option) else { clearLineGuides(); return }
        let corner = grid.snap(point)
        showGridGuides(grid, at: (corner, corner))
    }

    override func mouseMoved(with event: NSEvent) {
        guard state.tool == .rectangle, !inputInProgress else { return }
        rectangleHoverLocation = event.locationInWindow
        refreshRectangleHover(flags: event.modifierFlags)
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) {
        guard rectangleHoverLocation != nil else { return }
        rectangleHoverLocation = nil
        clearLineGuides()
    }

    /// The viewport is always writable; enlarging the workspace never scales stored ink.
    func expandWorkspace(to minimum: NSSize) {
        let size = NSSize(width: max(frame.width, ceil(minimum.width)),
                          height: max(frame.height, ceil(max(1, minimum.height) / state.note.pageHeight) * state.note.pageHeight))
        if size != frame.size { setFrameSize(size); needsDisplay = true }
        updateVisiblePage()
    }
    func updateVisiblePage() {
        if rectangleHoverLocation != nil { refreshRectangleHover() }
        let count = max(1, Int(ceil(frame.height / state.note.pageHeight)))
        let current = min(count, max(1, Int(max(0, visibleRect.minY + 1) / state.note.pageHeight) + 1))
        if state.workspacePageCount != count { state.workspacePageCount = count }
        if state.visiblePage != current { state.visiblePage = current }
    }
    private func expandWorkspaceToStoredInk() {
        let extent = strokeIndex.extent
        let pageFloor = CGFloat(state.note.pdf?.sizes.count ?? 1) * state.note.pageHeight
        expandWorkspace(to: NSSize(width:max(state.note.pageWidth, extent.isNull ? 0 : extent.maxX+24),
                                  height:max(pageFloor, extent.isNull ? 0 : extent.maxY)))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    @objc private func appResigned() {
        trackingOtherView = false
        state.dismissQuickTools()
        focusRequest = nil
        finishStroke(reason: "app-inactive")
        updateCommandSelection(false)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        trackingOtherView = false
        focusRequest = nil
        if let window {
            if let editor = window as? NoteEditorWindow, editor.drawingCanvas === self {
                editor.drawingCanvas = nil
            }
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: window)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didEndSheetNotification, object: window)
        }
        finishStroke(reason: "window-change")
        super.viewWillMove(toWindow: newWindow)
        if let newWindow {
            NotificationCenter.default.addObserver(self, selector: #selector(windowResigned),
                name: NSWindow.didResignKeyNotification, object: newWindow)
            NotificationCenter.default.addObserver(self, selector: #selector(restoreDrawingResponder),
                name: NSWindow.didBecomeKeyNotification, object: newWindow)
            NotificationCenter.default.addObserver(self, selector: #selector(sheetEnded),
                name: NSWindow.didEndSheetNotification, object: newWindow)
        }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let editor = window as? NoteEditorWindow else { return }
        editor.drawingCanvas = self
        editor.acceptsMouseMovedEvents = true
        editor.initialFirstResponder = self
        restoreDrawingResponder()
    }
    @objc private func sheetEnded() {
        // SwiftUI restores its own responder as the sheet finishes detaching.
        DispatchQueue.main.async { [weak self] in self?.restoreDrawingResponder() }
    }
    @objc private func windowResigned() {
        trackingOtherView = false
        state.dismissQuickTools()
        focusRequest = nil
        finishStroke(reason: "window-inactive")
        updateCommandSelection(false)
    }
    func drawingPanelResigned() {
        focusRequest = nil
        updateCommandSelection(false)
    }
    private var inputInProgress: Bool {
        active != nil || shapeDraft != nil || activeLaser != nil || erasingLast != nil ||
        marqueeStart != nil || moveDrag != nil || resizeDrag != nil || rotationDrag != nil
    }
    private func toggleQuickTools(at anchor: UnitPoint?) {
        // SwiftUI can deliver one squeeze to all visible editors. Only the
        // document accepting drawing input may display the palette.
        guard NSApp.isActive, let editor = window as? NoteEditorWindow,
              editor.drawingCanvas === self, editor.hasDrawingFocus, canRestoreFocus(in: editor),
              !inputInProgress, !state.showShortcuts, !state.showStickers,
              let scroll = enclosingScrollView else { return }
        if state.quickToolsAnchor != nil {
            state.dismissQuickTools()
            return
        }
        updateCommandSelection(false)
        if let anchor, anchor.x.isFinite, anchor.y.isFinite {
            state.quickToolsAnchor = anchor
        } else {
            // Hover is optional. Both SwiftUI's anchor and the fallback are
            // relative to the viewport, independent of paper zoom and scroll.
            let point = scroll.convert(editor.mouseLocationOutsideOfEventStream, from: nil)
            let bounds = scroll.bounds
            guard bounds.contains(point) else { state.quickToolsAnchor = .center; return }
            let y = (point.y - bounds.minY) / bounds.height
            state.quickToolsAnchor = UnitPoint(x: (point.x - bounds.minX) / bounds.width,
                                              y: scroll.isFlipped ? y : 1 - y)
        }
    }
    func togglePencilEraser() {
        updateCommandSelection(false)
        state.togglePencilEraser()
    }
    private func updateCommandSelection(_ held: Bool, completed: Bool = false) {
        guard !inputInProgress else { return }
        if let previous = commandPreviousTool {
            guard !held || completed else { return }
            if state.tool == .selection && selectedIDs.isEmpty {
                commandPreviousTool = nil
                state.selectTool(previous, restoringAfterCommand: true)
            } else if !held {
                commandPreviousTool = nil
            }
            return
        }
        guard held, !completed, state.tool != .selection else { return }
        // These tools already use Command for constrained shapes.
        guard state.tool != .ellipse, state.tool != .rectangle, state.tool != .arrow else { return }
        commandPreviousTool = state.tool
        state.selectTool(.selection)
    }
    override func viewDidChangeBackingProperties() {
        finishStroke(reason: "display-change")
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    private var focusRequest: UUID?
    var awaitingDrawingFocus: Bool { focusRequest != nil }

    @objc private func appActivated() {
        // Activation can restore a different document even after the pen made
        // this one key. Complete the pending handoff here, not on later retries
        // when the user may already have switched to a different window.
        if focusRequest != nil, let editor = window as? NoteEditorWindow,
           editor.drawingCanvas === self, !editor.hasDrawingFocus, canRestoreFocus(in: editor),
           !(NSApp.keyWindow is NSPanel), NSApp.keyWindow?.attachedSheet == nil,
           NSApp.keyWindow?.sheetParent == nil {
            editor.makeKeyAndOrderFront(nil)
            if !editor.isMainWindow { editor.makeMain() }
        }
        restoreDrawingResponder()
    }

    // AppKit can restore the hosting view after mouseDown, in either activation order.
    // Finish the pending handoff before the next key, even for a very short stroke.
    @objc private func restoreDrawingResponder() {
        guard NSApp.isActive, let window = window as? NoteEditorWindow,
              window.drawingCanvas === self, window.isKeyWindow,
              window.firstResponder !== self, canRestoreFocus(in: window) else { return }
        window.makeFirstResponder(self)
    }

    private func canRestoreFocus(in window: NSWindow) -> Bool {
        window.isVisible && !window.isMiniaturized && !isHiddenOrHasHiddenAncestor
            && window.attachedSheet == nil && NSApp.modalWindow == nil
            && !(window.firstResponder is NSText) && !(window.firstResponder is NSTextField)
    }

    private func ownsKeyboard(in window: NSWindow) -> Bool {
        NSApp.isActive && ((window as? NoteEditorWindow)?.hasDrawingFocus ?? window.isKeyWindow)
            && window.firstResponder === self
    }

    private func focusForDrawing(starting: Bool = false) {
        guard let window, window.attachedSheet == nil, NSApp.modalWindow == nil else { return }
        // A stream of drag or tablet events must not replace the pending retries.
        if focusRequest != nil {
            if window.firstResponder !== self, canRestoreFocus(in: window) {
                window.makeFirstResponder(self)
            }
            return
        }
        // A document can be locally key while another process still has input.
        // Verify the process on contact and avoid a workspace query per drag.
        let front = starting ? NSWorkspace.shared.frontmostApplication?.processIdentifier : nil
        if starting, front == getpid(), window.isKeyWindow {
            (window as? NoteEditorWindow)?.recoverDrawingFocus()
        }
        if ownsKeyboard(in: window), !starting || front == getpid() { return }
        let request = UUID()
        focusRequest = request
        let sourcePID = front ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
        acquireDrawingFocus(in: window, front: sourcePID)

        let delays = [0.0, 0.05, 0.12, 0.25, 0.5, 0.8]
        for (index, delay) in delays.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak window] in
                guard let self, self.focusRequest == request else { return }
                guard let window, self.window === window, self.canRestoreFocus(in: window) else {
                    self.focusRequest = nil
                    return
                }
                // The workspace can briefly have no frontmost application mid-switch.
                // Wait for the next check without activating over another user choice.
                guard let front = NSWorkspace.shared.frontmostApplication?.processIdentifier else {
                    if index == delays.count - 1 { self.focusRequest = nil }
                    return
                }
                guard front == sourcePID || front == getpid(),
                      NSApp.keyWindow == nil || NSApp.keyWindow === window else {
                    self.focusRequest = nil
                    return
                }
                if front != getpid() || !self.ownsKeyboard(in: window) {
                    self.acquireDrawingFocus(in: window, front: front, retry: true)
                    if front != getpid(), delay == 0.05, window.occlusionState.contains(.visible) {
                        self.requestWorkspaceActivation(from: front)
                    } else if front == getpid(), !window.isKeyWindow {
                        (window as? NoteEditorWindow)?.recoverDrawingFocus()
                    }
                }
                if (front == getpid() && self.ownsKeyboard(in: window))
                    || index == delays.count - 1 {
                    self.focusRequest = nil
                }
            }
        }
    }

    // Sidecar can deliver a complete stroke without a system click. If normal
    // activation did not move the foreground, ask Launch Services once to
    // activate this running copy, never another build or a different document.
    private func requestWorkspaceActivation(from source: pid_t) {
        let current = NSRunningApplication.current
        guard let url = current.bundleURL, let id = current.bundleIdentifier,
              NSRunningApplication.runningApplications(withBundleIdentifier: id).count == 1,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == source else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.createsNewApplicationInstance = false
        config.allowsRunningApplicationSubstitution = false
        config.addsToRecentItems = false
        config.promptsUserIfNeeded = false
        NSWorkspace.shared.openApplication(at: url, configuration: config, completionHandler: nil)
    }

    private func acquireDrawingFocus(in window: NSWindow, front: pid_t?, retry: Bool = false) {
        if !NSApp.isActive || front != getpid() {
            if retry { NSRunningApplication.current.activate(options: []) }
            else { NSApp.activate() }
        }
        if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
        if !window.isMainWindow { window.makeMain() }
        if window.firstResponder !== self { window.makeFirstResponder(self) }
    }

    override func mouseDown(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        state.dismissQuickTools()
        // The system can report tip contact immediately before the matching mouse down.
        // Hand tracking back to AppKit without committing an extra dot.
        if penInput == .pressureOnly, let last = active?.samples.last,
           abs(event.timestamp - last.time) < 0.05 {
            let p = convert(last.point, to: nil)
            if hypot(p.x - event.locationInWindow.x, p.y - event.locationInWindow.y) <= 8 {
                penInput = .trackedTablet
                if p != event.locationInWindow { append(event) }
                return
            }
        }
        focusForDrawing(starting: true)
        finishStroke(reason: "new-down")
        updateCommandSelection(event.modifierFlags.contains(.command))
        if state.tool == .ellipse || state.tool == .rectangle || state.tool == .arrow {
            let point = convert(event.locationInWindow, from: nil)
            shapeDraft = ShapeDraft(kind: state.tool == .ellipse ? .ellipse : (state.tool == .arrow ? .arrow : .rectangle),
                start: point, end: point, color: state.color, width: state.width)
            updateShape(to: point, flags: event.modifierFlags)
            return
        }
        if state.tool == .laser {
            let now = ProcessInfo.processInfo.systemUptime
            // Restore only still-visible traces to full brightness on a new hold.
            laserTraces.removeAll { $0.opacity * LaserTiming.opacity(releasedAt: $0.releasedAt, now: now) <= 0 }
            for index in laserTraces.indices {
                laserTraces[index].opacity = 1
                laserTraces[index].releasedAt = nil
                setNeedsDisplay(laserDirtyRect(laserTraces[index].bounds, width: laserTraces[index].width))
            }
            activeLaserColor = state.color
            activeLaserWidth = state.width
            activeLaser = InkPathBuilder()
            activeLaserBounds = .null
            appendLaser(event)
            startLaserTimer()
            return
        }
        if state.tool == .selection {
            let point = convert(event.locationInWindow, from: nil)
            if !selectionContainsLocked, let rect = selectionBounds, rotationHandle(in:rect).contains(point) {
                rotationDrag = RotationDrag(bounds:rect,startAngle:atan2(point.y-rect.midY,point.x-rect.midX))
                return
            }
            if !selectionContainsLocked, let rect = selectionBounds, let corner = resizeHandles(rect).sorted(by: {
                hypot($0.x-point.x,$0.y-point.y) < hypot($1.x-point.x,$1.y-point.y)
            }).first(where: {
                abs($0.x-point.x) <= handleRadius && abs($0.y-point.y) <= handleRadius &&
                hypot($0.x-point.x, $0.y-point.y) < hypot(rect.midX-point.x, rect.midY-point.y)
            }) {
                let anchor = CGPoint(x: 2*rect.midX-corner.x, y: 2*rect.midY-corner.y)
                resizeDrag = ResizeDrag(source: rect, anchor: anchor, corner: corner, target: corner, displayed: rect)
            } else if let rect = selectionBounds, rect.contains(point) {
                guard !selectionContainsLocked else { return }
                let strokes = state.note.strokes
                var source = CGRect.null, gridSource = CGRect.null
                for id in selectedIDs {
                    guard let entry = strokeIndex[id] else { continue }
                    let stroke = strokes[entry.offset]
                    let padding = stroke.redrawPadding
                    let visible = entry.bounds.insetBy(dx: padding, dy: padding)
                    source = source.union(visible)
                    // Match the same centerline and arrow tip used when drawing on the grid.
                    if stroke.tool == "arrow", stroke.samples.count >= 2 {
                        let a = stroke.samples[0].point, b = stroke.samples[1].point
                        gridSource = gridSource.union(CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
                            width: abs(b.x-a.x), height: abs(b.y-a.y)))
                    } else {
                        let width = stroke.tool == "image" ? 0 : stroke.width
                        gridSource = gridSource.union(CGRect(x: visible.minX + width/2, y: visible.minY + width/2,
                            width: max(0, visible.width-width), height: max(0, visible.height-width)))
                    }
                }
                let ink = selectedInkBounds
                moveDrag = SelectionMove(start: point, source: source, gridSource: gridSource,
                    minimum: CGSize(width: -ink.minX, height: -ink.minY), pointer: point)
            } else {
                clearSelection()
                marqueeStart = point
                marqueeRect = CGRect(origin: point, size: .zero)
            }
            return
        }
        if state.tool == .eraser {
            erasingLast = convert(event.locationInWindow, from: nil)
            erase(with: event)
            return
        }
        beginPen(with: event)
    }

    private func beginPen(with event: NSEvent, input: PenInput = .mouse) {
        active = InkStroke(color: state.color, width: state.width, samples: [])
        if state.tool == .freeArrow { active?.tool = "freeArrow" }
        liveInk = InkPathBuilder()
        diagnosticEvents = 0; diagnosticTabletEvents = 0
        penInput = input
        append(event)
    }

    private func hitsPaper(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, let root = window.contentView else { return false }
        let point = root.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        return root.hitTest(point) === self && visibleRect.contains(convert(event.locationInWindow, from: nil))
    }

    // Only recover a missing down on the paper. A drag that began on a control
    // belongs to that control even after the tip crosses back over the paper.
    func routeUntrackedPen(_ event: NSEvent) -> Bool {
        if event.type == .leftMouseDown {
            trackingOtherView = !hitsPaper(event)
            if trackingOtherView {
                focusRequest = nil
                if inputInProgress {
                    finishStroke(reason: "control-down")
                    finishLaser()
                }
            }
            return false
        }
        guard event.type == .tabletPoint || event.type == .leftMouseDragged || event.type == .leftMouseUp else {
            return false
        }
        if trackingOtherView {
            if event.type == .leftMouseUp { trackingOtherView = false; return false }
            // A control can consume its own mouseUp. A fresh standalone contact
            // must still work after that, without requiring a click or resize.
            guard event.type == .tabletPoint, NSEvent.pressedMouseButtons & 1 == 0 else { return false }
            trackingOtherView = false
        }
        // A standalone lift can be the only release even with a normal mouse down.
        // Keep ordinary mouse drags independent from tablet hover events.
        let tablet = event.type == .tabletPoint || (event.type == .leftMouseDragged && event.subtype == .tabletPoint)
        if tablet, event.pressure == 0, penInput != .mouse,
           event.type == .tabletPoint || penInput == .pressureOnly {
            if event.timestamp >= lastTimestamp { finishStroke(reason: "pressure-lift") }
            return true
        }
        if penInput == .pressureOnly {
            guard event.timestamp >= lastTimestamp else { return true }
            if event.type == .leftMouseUp {
                mouseUp(with: event)
            } else {
                focusForDrawing()
                append(event)
            }
            return true
        }
        guard tablet, !inputInProgress, event.pressure > 0, state.tool == .pen || state.tool == .freeArrow,
              event.modifierFlags.intersection([.command, .control]).isEmpty,
              let window, canRestoreFocus(in: window), hitsPaper(event) else { return false }
        // A nonactivating panel in another app may own the keyboard while our
        // drawing panel still looks key. Reproduce the handoff of a real down.
        if let editor = window as? NoteEditorWindow, !editor.isKeyWindow, editor.hasDrawingFocus {
            editor.makeKey()
        }
        focusForDrawing(starting: true)
        state.dismissQuickTools()
        beginPen(with: event, input: .pressureOnly)
        log.debug("Pen contact recovered without mouse down")
        return true
    }

    @available(macOS 26.0, *)
    override func mouseCancelled(with event: NSEvent) {
        trackingOtherView = false
        focusRequest = nil
        finishStroke(reason: "mouse-cancelled")
        finishLaser()
        updateCommandSelection(false)
    }

    override func mouseDragged(with event: NSEvent) {
        if (penInput == .pressureOnly || !inputInProgress), routeUntrackedPen(event) { return }
        if inputInProgress { focusForDrawing() }
        if shapeDraft != nil { updateShape(with: event); return }
        if activeLaser != nil { appendLaser(event); return }
        if marqueeStart != nil || moveDrag != nil || resizeDrag != nil || rotationDrag != nil { updateSelection(with: event); return }
        if erasingLast != nil { erase(with: event); return }
        guard active != nil else { return } // Never bridge a disconnected input session.
        append(event)
    }
    override func mouseUp(with event: NSEvent) {
        if inputInProgress { focusForDrawing() }
        defer { updateCommandSelection(event.modifierFlags.contains(.command), completed: true) }
        if shapeDraft != nil {
            updateShape(with: event)
            finishStroke(reason: "shape-up")
            return
        }
        if activeLaser != nil {
            appendLaser(event)
            finishLaser()
            return
        }
        if marqueeStart != nil || moveDrag != nil || resizeDrag != nil || rotationDrag != nil {
            updateSelection(with: event)
            finishStroke(reason: "selection-up")
            return
        }
        if erasingLast != nil {
            erase(with: event)
            finishStroke(reason: "eraser-up")
            return
        }
        guard active != nil else { return }
        // A tablet release can carry a hover position after the tip left the glass.
        // End at the last contact sample; ordinary mouse releases keep their endpoint.
        if penInput == .mouse { append(event) }
        else { constrainPen(event.modifierFlags) }
        finishStroke(reason: "up")
    }
    override func tabletPoint(with event: NSEvent) {
        // AppKit may deliver independent tablet-point events between mouse events.
        if routeUntrackedPen(event) { return }
        if event.pressure == 0, !inputInProgress, state.tool == .rectangle {
            mouseMoved(with: event)
            return
        }
        if event.pressure > 0, inputInProgress || visibleRect.contains(convert(event.locationInWindow, from: nil)) {
            focusForDrawing(starting: !inputInProgress)
        }
        if active != nil, event.pressure == 0 { return }
        if shapeDraft != nil { updateShape(with: event); return }
        if activeLaser != nil { appendLaser(event); return }
        if marqueeStart != nil || moveDrag != nil || resizeDrag != nil || rotationDrag != nil { updateSelection(with: event); return }
        if erasingLast != nil { erase(with: event); return }
        guard active != nil else { return }
        append(event)
    }
    override func tabletProximity(with event: NSEvent) {
        if !event.isEnteringProximity { finishStroke(reason: "proximity-exit") }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        state.dismissQuickTools()
        let point = convert(event.locationInWindow,from:nil)
        guard state.tool == .selection, !selectedIDs.isEmpty,
              let rect = displayedSelectionBounds, rect.contains(point) else { return nil }
        focusForDrawing()
        finishStroke(reason:"selection-context-menu")
        let menu = NSMenu()
        menu.autoenablesItems = false
        let copy = NSMenuItem(title:"복사",action:nil,keyEquivalent:"")
        let copyMenu = NSMenu(); copyMenu.autoenablesItems = false
        let pngCopy = NSMenuItem(title:"PNG 클립보드 복사",action:#selector(contextCopyPNG(_:)),keyEquivalent:"")
        pngCopy.target = self; copyMenu.addItem(pngCopy)
        let pngSave = NSMenuItem(title:"PNG 파일 저장…",action:#selector(contextSavePNG(_:)),keyEquivalent:"")
        pngSave.target = self; copyMenu.addItem(pngSave)
        copy.submenu = copyMenu; menu.addItem(copy)
        let create = NSMenuItem(title:"생성",action:nil,keyEquivalent:"")
        let createMenu = NSMenu(); createMenu.autoenablesItems = false
        let sticker = NSMenuItem(title:"스티커 생성",action:#selector(contextCreateSticker(_:)),keyEquivalent:"")
        sticker.target = self; createMenu.addItem(sticker)
        create.submenu = createMenu; menu.addItem(create)
        let rotate = NSMenuItem(title:"회전",action:nil,keyEquivalent:"")
        let rotationMenu = NSMenu()
        rotationMenu.autoenablesItems = false
        for (title, direction) in [("오른쪽으로 90°", 1), ("왼쪽으로 90°", -1)] {
            let item = NSMenuItem(title:title,action:#selector(contextRotate(_:)),keyEquivalent:"")
            item.target = self
            item.tag = direction
            rotationMenu.addItem(item)
        }
        rotate.submenu = rotationMenu
        rotate.isEnabled = !selectionContainsLocked
        menu.addItem(rotate)
        return menu
    }
    @objc private func contextRotate(_ sender: NSMenuItem) {
        finishStroke(reason:"rotate-selection")
        state.document?.rotateStrokes(ids:selectedIDs,clockwise:sender.tag > 0)
        expandWorkspaceToStoredInk()
        updateSelectionLockButton()
        needsDisplay = true
    }
    @objc private func contextCopyPNG(_ sender: Any?) { performPNGAction(export:false) }
    @objc private func contextSavePNG(_ sender: Any?) { performPNGAction(export:true) }
    @objc private func contextCreateSticker(_ sender: Any?) {
        do {
            guard let sticker = try selectionSticker() else { return }
            try StickerLibrary.shared.addObjects(sticker)
            state.showStickers = true
        } catch { NSApp.presentError(error) }
    }

    func selectionSticker() throws -> ObjectSticker? {
        finishStroke(reason:"selection-sticker")
        let strokes = state.note.strokes.filter { selectedIDs.contains($0.id) }
        guard !strokes.isEmpty else { return nil }
        let objects = try NoteFile(strokes:strokes).encoded()
        return ObjectSticker(objects:objects,thumbnail:try? renderSelectionPNG(strokes,thumbnail:true))
    }

    /// Render selected objects only, in document order, without handles or laser.
    /// Paper/grid is included for a ready-to-share lesson image, independent of zoom.
    func selectionPNG() throws -> Data? {
        finishStroke(reason: "selection-png")
        let strokes = state.note.strokes.filter { selectedIDs.contains($0.id) }
        guard !strokes.isEmpty else { return nil }
        return try renderSelectionPNG(strokes,thumbnail:false)
    }

    private func renderSelectionPNG(_ strokes: [InkStroke], thumbnail: Bool) throws -> Data {
        let box = strokes.reduce(CGRect.null) { $0.union($1.bounds) }.insetBy(dx: -8, dy: -8).integral
        let scale: CGFloat = thumbnail ? min(2,200/max(box.width,box.height)) : 2
        let width = ceil(box.width * scale), height = ceil(box.height * scale)
        guard width.isFinite, height.isFinite, width > 0, height > 0,
              width <= 16384, height <= 16384, width * height <= 32_000_000,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(width),pixelsHigh:Int(height),
                bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0),
              let graphics = NSGraphicsContext(bitmapImageRep:bitmap) else {
            throw NSError(domain:"LightNote.PNG",code:1,userInfo:[NSLocalizedDescriptionKey:"선택 영역이 너무 큽니다. 작은 영역으로 나누어 내보내 주세요."])
        }
        let context = graphics.cgContext
        context.translateBy(x:0,y:height)
        context.scaleBy(x:scale,y:-scale)
        context.translateBy(x:-box.minX,y:-box.minY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext:context,flipped:true)
        defer { NSGraphicsContext.restoreGraphicsState() }
        if !thumbnail {
            context.setFillColor(state.note.paperStyle == .grid ? AppPreferences.shared.paperColor.cgColor : NSColor.white.cgColor)
            context.fill(box)
            if state.note.paperStyle == .grid { drawGrid(in:box,context:context) }
        }
        context.setAllowsAntialiasing(true); context.setShouldAntialias(true)
        for stroke in strokes {
            if stroke.tool == "image", let data = stroke.imagePNG, let image = NSImage(data:data) {
                context.saveGState()
                let rect = stroke.orientImage(in:context)
                image.draw(in:rect,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
                context.restoreGState()
            } else {
                render(stroke,path:InkPathBuilder.make(stroke:stroke).path,in:context)
            }
        }
        if !thumbnail { bitmap.size = box.size }
        guard let data = bitmap.representation(using:.png,properties:[:]) else {
            throw NSError(domain:"LightNote.PNG",code:2,userInfo:[NSLocalizedDescriptionKey:"PNG 이미지를 만들지 못했습니다."])
        }
        return data
    }
    @discardableResult
    func copyPNG(to board: NSPasteboard) throws -> Bool {
        guard let data = try selectionPNG() else { return false }
        board.clearContents()
        return board.setData(data,forType:.png)
    }
    func writeSelectionPNG(to url: URL) throws {
        guard let data = try selectionPNG() else { return }
        try data.write(to:url,options:.atomic)
    }
    private func performPNGAction(export: Bool) {
        do {
            if !export { _ = try copyPNG(to:.general); return }
            guard let window, let data = try selectionPNG() else { return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = "선택 영역.png"
            panel.title = "선택 영역 PNG 내보내기"
            panel.beginSheetModal(for:window) { response in
                guard response == .OK, let url = panel.url else { return }
                do { try data.write(to:url,options:.atomic) }
                catch { NSApp.presentError(error) }
            }
        } catch { NSApp.presentError(error) }
    }

    @discardableResult
    func copySelection(to pasteboard: NSPasteboard? = nil) -> Bool {
        finishStroke(reason: "copy")
        let strokes = state.note.strokes.filter { selectedIDs.contains($0.id) }
        guard !strokes.isEmpty, let data = try? NoteFile(strokes: strokes).encoded() else { return false }
        let board = pasteboard ?? .general
        board.clearContents()
        board.setData(data, forType: Self.inkPasteboardType)
        lastPasteChangeCount = nil; pasteRepeatCount = 0
        return true
    }
    @discardableResult
    func pasteSelection(from pasteboard: NSPasteboard? = nil) -> Bool {
        let board = pasteboard ?? .general
        if board.data(forType: Self.inkPasteboardType) == nil {
            let sourcePNG = board.data(forType:.png)
            guard let data = sourcePNG ?? NSImage(pasteboard:board)?.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data:data),
                  let png = sourcePNG ?? bitmap.representation(using:.png,properties:[:]),
                  png.count <= 50_000_000, bitmap.size.width > 0, bitmap.size.height > 0 else { return false }
            let viewport = visibleRect.isEmpty ? bounds : visibleRect
            let scale = min(1, viewport.width * 0.7 / bitmap.size.width, viewport.height * 0.7 / bitmap.size.height)
            let size = CGSize(width:max(1,bitmap.size.width*scale),height:max(1,bitmap.size.height*scale))
            var object = InkStroke(samples: [InkSample(x: viewport.midX-size.width/2, y: viewport.midY-size.height/2, time: 0),
                                              InkSample(x: viewport.midX+size.width/2, y: viewport.midY+size.height/2, time: 0)])
            object.tool = "image"; object.imagePNG = png
            return insertCopies([object], offsetIndex: 0, actionName: "이미지 붙여넣기")
        }
        guard let data = board.data(forType: Self.inkPasteboardType),
              let file = try? NoteFile.decode(data), !file.strokes.isEmpty else { return false }
        if lastPasteChangeCount == board.changeCount { pasteRepeatCount += 1 }
        else { lastPasteChangeCount = board.changeCount; pasteRepeatCount = 1 }
        return insertCopies(file.strokes, offsetIndex: pasteRepeatCount, actionName: "붙여넣기")
    }
    @discardableResult
    func insertSticker(_ data: Data) -> Bool {
        if let sticker = try? PropertyListDecoder().decode(ObjectSticker.self,from:data),
           let note = try? NoteFile.decode(sticker.objects) {
            return insertCopies(note.strokes,offsetIndex:0,actionName:"스티커 삽입",centerInViewport:true)
        }
        guard data.count <= 50_000_000, let bitmap = NSBitmapImageRep(data:data),
              bitmap.size.width > 0, bitmap.size.height > 0 else { return false }
        let viewport = visibleRect.isEmpty ? bounds : visibleRect
        let ratio = min(1, 220/bitmap.size.width, 220/bitmap.size.height,
                        viewport.width*0.6/bitmap.size.width, viewport.height*0.6/bitmap.size.height)
        let width = max(1,bitmap.size.width*ratio), height = max(1,bitmap.size.height*ratio)
        var object = InkStroke(samples:[
            InkSample(x:viewport.midX-width/2,y:viewport.midY-height/2,time:0),
            InkSample(x:viewport.midX+width/2,y:viewport.midY+height/2,time:0)])
        object.tool = "image"; object.imagePNG = data
        return insertCopies([object],offsetIndex:0,actionName:"스티커 삽입")
    }
    @discardableResult
    func duplicateSelection() -> Bool {
        finishStroke(reason: "duplicate")
        return insertCopies(state.note.strokes.filter { selectedIDs.contains($0.id) },
                            offsetIndex: 1, actionName: "복제")
    }
    private func insertCopies(_ originals: [InkStroke], offsetIndex: Int, actionName: String, centerInViewport: Bool = false) -> Bool {
        guard !originals.isEmpty, let document = state.document else { return false }
        finishStroke(reason: "paste")
        let box = originals.reduce(CGRect.null) { $0.union($1.bounds) }
        let offset = CGFloat(offsetIndex) * 20 / (enclosingScrollView?.magnification ?? 1)
        let viewport = visibleRect.isEmpty ? bounds : visibleRect
        var delta = CGSize(width: offset, height: offset)
        if centerInViewport {
            delta = CGSize(width:max(viewport.minX,viewport.midX-box.width/2)-box.minX,
                           height:max(viewport.minY,viewport.midY-box.height/2)-box.minY)
        } else if !viewport.contains(CGPoint(x: box.minX+offset, y: box.minY+offset)) {
            delta = CGSize(width: viewport.minX+offset-box.minX, height: viewport.minY+offset-box.minY)
        }
        let copies = originals.map { $0.copied(offset: delta) }
        guard (try? NoteFile(strokes: copies).validate()) != nil else { return false }
        clearSelection()
        state.selectTool(.selection)
        let area = copies.reduce(CGRect.null) { $0.union($1.bounds) }
        expandWorkspace(to: NSSize(width: area.maxX+24, height: area.maxY+24))
        document.appendStrokes(copies, actionName: actionName)
        selectedIDs = Set(copies.map(\.id))
        state.hasSelection = true
        setNeedsDisplay(area.insetBy(dx: -handleRadius*2, dy: -handleRadius*2))
        window?.makeFirstResponder(self)
        return true
    }

    private var handleRadius: CGFloat { 7 / (enclosingScrollView?.magnification ?? 1) }
    private func handleCorners(_ rect: CGRect) -> [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
         CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
    }
    private func resizeHandles(_ rect: CGRect) -> [CGPoint] {
        handleCorners(rect) + [CGPoint(x:rect.midX,y:rect.minY), CGPoint(x:rect.maxX,y:rect.midY),
                               CGPoint(x:rect.midX,y:rect.maxY), CGPoint(x:rect.minX,y:rect.midY)]
    }
    private func rotationHandle(in rect: CGRect) -> CGRect {
        let scale = enclosingScrollView?.magnification ?? 1
        let radius = 10 / scale
        let y = max(radius,rect.minY-24/scale)
        return CGRect(x:rect.midX-radius,y:y-radius,width:2*radius,height:2*radius)
    }

    private var selectionTransform: CGAffineTransform {
        let delta = moveDrag?.delta ?? .zero
        return rotationDrag?.transform ?? resizeDrag?.transform ?? CGAffineTransform(translationX: delta.width, y: delta.height)
    }
    private func updateShape(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard point.x.isFinite, point.y.isFinite else { return }
        updateShape(to: point, flags: event.modifierFlags)
    }
    private func updateShape(to point: CGPoint, flags: NSEvent.ModifierFlags) {
        let old = shapeDraft?.stroke?.bounds ?? .null
        shapeDraft?.end = point
        shapeDraft?.constrained = flags.contains(.command)
        if shapeDraft?.kind == .arrow || shapeDraft?.kind == .rectangle {
            shapeDraft?.grid = flags.contains(.option) ? nil : paperGrid
            updateLineGuides()
        }
        let rect = shapeDraft?.stroke?.bounds ?? .null
        if !rect.isNull {
            expandWorkspace(to: NSSize(width: rect.maxX+24, height: rect.maxY+24))
            setNeedsDisplay(old.union(rect))
        } else if !old.isNull { setNeedsDisplay(old) }
    }
    override func flagsChanged(with event: NSEvent) {
        updateCommandSelection(event.modifierFlags.contains(.command))
        if let pointer = moveDrag?.pointer {
            updateMove(to: pointer, bypass: event.modifierFlags.contains(.option))
            updateSelectionLockButton()
        }
        constrainPen(event.modifierFlags)
        if let point = shapeDraft?.end {
            updateShape(to: point, flags: event.modifierFlags)
        } else if rectangleHoverLocation != nil {
            refreshRectangleHover(flags: event.modifierFlags)
        }
        super.flagsChanged(with: event)
    }

    private func laserDirtyRect(_ bounds: CGRect, width: CGFloat) -> CGRect {
        let scale = enclosingScrollView?.magnification ?? 1
        let padding = width * 5 / 3 + 24 / scale
        return bounds.insetBy(dx: -padding, dy: -padding)
    }
    private func appendLaser(_ event: NSEvent) {
        guard let activeLaser else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard point.x.isFinite, point.y.isFinite else { return }
        let previous = activeLaser.path.currentPoint
        let last = activeLaser.lastPoint ?? point
        activeLaser.append(point)
        let segment = CGRect(x: min(previous.x, last.x, point.x), y: min(previous.y, last.y, point.y),
                             width: max(previous.x, last.x, point.x)-min(previous.x, last.x, point.x),
                             height: max(previous.y, last.y, point.y)-min(previous.y, last.y, point.y))
        activeLaserBounds = activeLaserBounds.union(CGRect(origin: point, size: .zero))
        setNeedsDisplay(laserDirtyRect(segment, width: activeLaserWidth))
    }
    private func finishLaser(releasedAt: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let activeLaser else { return }
        activeLaser.finish()
        for index in laserTraces.indices where laserTraces[index].releasedAt == nil {
            laserTraces[index].releasedAt = releasedAt
        }
        laserTraces.append(LaserTrace(path: activeLaser.path.copy()!, bounds: activeLaserBounds,
                                      color: activeLaserColor, width: activeLaserWidth, releasedAt: releasedAt))
        self.activeLaser = nil
        setNeedsDisplay(laserDirtyRect(activeLaserBounds, width: activeLaserWidth))
        startLaserTimer()
    }
    private func startLaserTimer() {
        if laserTimer == nil {
            let timer = Timer(timeInterval: 1.0/60, repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return }
                MainActor.assumeIsolated {
                    self.advanceLaser(now: ProcessInfo.processInfo.systemUptime)
                }
            }
            laserTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }
    func advanceLaser(now: TimeInterval, leftButtonDown: Bool? = nil) {
        // Recover a release outside the window without treating saves/zoom as mouseUp.
        if activeLaser != nil, !(leftButtonDown ?? (NSEvent.pressedMouseButtons & 1 != 0)) {
            finishLaser(releasedAt: now)
        }
        for trace in laserTraces {
            setNeedsDisplay(laserDirtyRect(trace.bounds, width: trace.width))
        }
        laserTraces.removeAll { $0.opacity * LaserTiming.opacity(releasedAt: $0.releasedAt, now: now) <= 0 }
        if laserTraces.isEmpty && activeLaser == nil { laserTimer?.invalidate(); laserTimer = nil }
    }
    private func drawLaser(in context: CGContext, dirtyRect: CGRect) {
        // All visible traces share the newest release time and fade as one layer.
        let opacity = activeLaser != nil ? 1 : laserTraces.last.map {
            $0.opacity * LaserTiming.opacity(releasedAt:$0.releasedAt,now:ProcessInfo.processInfo.systemUptime)
        } ?? 0
        guard opacity > 0 else { return }
        var paths = laserTraces.filter { laserDirtyRect($0.bounds,width:$0.width).intersects(dirtyRect) }
            .map { (path:$0.path,tail:nil as CGPoint?,color:$0.color,width:$0.width) }
        if let activeLaser, laserDirtyRect(activeLaserBounds,width:activeLaserWidth).intersects(dirtyRect) {
            paths.append((activeLaser.path,activeLaser.lastPoint,activeLaserColor,activeLaserWidth))
        }
        guard !paths.isEmpty else { return }
        let scale = enclosingScrollView?.magnification ?? 1

        func paint(_ path: CGPath, tail: CGPoint?, width: CGFloat, color: CGColor) {
            let point = path.currentPoint
            if path.boundingBoxOfPath.size == .zero && (tail == nil || tail == point) {
                let radius = width * 5 / 7
                context.setFillColor(color)
                context.fillEllipse(in:CGRect(x:point.x-radius,y:point.y-radius,width:radius*2,height:radius*2))
            } else {
                context.setStrokeColor(color)
                context.setLineWidth(width)
                context.addPath(path)
                if let tail { context.addLine(to:tail) }
                context.strokePath()
            }
        }

        context.saveGState()
        context.setAlpha(opacity)
        context.beginTransparencyLayer(auxiliaryInfo:nil)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        // Paint each layer across every path so no newer outline cuts across an older core.
        context.saveGState()
        for trace in paths {
            let color = trace.color
            let glow = CGColor(srgbRed:0.25 + color.red * 0.75,green:0.25 + color.green * 0.75,
                               blue:0.25 + color.blue * 0.75,alpha:color.alpha)
            context.setShadow(offset:.zero,blur:8/scale,color:glow.copy(alpha:color.alpha * 0.9))
            paint(trace.path,tail:trace.tail,width:trace.width * 7/3,color:glow)
        }
        context.restoreGState()
        for trace in paths {
            paint(trace.path,tail:trace.tail,width:trace.width * 7/3,color:trace.color.cgColor)
        }
        for trace in paths {
            let color = trace.color
            let core = CGColor(srgbRed:0.9 + color.red * 0.1,green:0.9 + color.green * 0.1,
                               blue:0.9 + color.blue * 0.1,alpha:color.alpha)
            paint(trace.path,tail:trace.tail,width:trace.width,color:core)
        }
        context.endTransparencyLayer()
        context.restoreGState()
    }

    private var selectedInkBounds: CGRect {
        selectedIDs.reduce(CGRect.null) { $0.union(strokeIndex[$1]?.bounds ?? .null) }
    }
    private var displayedSelectionBounds: CGRect? {
        resizeDrag?.displayed ?? selectionBounds?.applying(selectionTransform)
    }
    private var selectionBounds: CGRect? { selectionFrame(around: selectedInkBounds) }
    private func selectionFrame(around rect: CGRect) -> CGRect? {
        guard !rect.isNull else { return nil }
        let margin = 5 / (enclosingScrollView?.magnification ?? 1)
        return rect.insetBy(dx: -margin, dy: -margin)
    }
    private func clearSelection() {
        if let rect = selectionBounds {
            setNeedsDisplay(rect.union(resizeDrag?.displayed ?? rect.applying(selectionTransform))
                .insetBy(dx: -handleRadius*6, dy: -handleRadius*6))
        }
        if let rect = marqueeRect { setNeedsDisplay(rect.insetBy(dx: -3, dy: -3)) }
        selectedIDs.removeAll()
        state.hasSelection = false
        invalidateGuides(alignmentGuides)
        marqueeStart = nil; marqueeRect = nil; moveDrag = nil; resizeDrag = nil; rotationDrag = nil
    }

    private func updateMove(to point: CGPoint, bypass: Bool) {
        guard var move = moveDrag, let rect = selectionBounds else { return }
        if point == move.start && move.pointer == move.start { return }
        let old = rect.offsetBy(dx: move.delta.width, dy: move.delta.height)
        let viewport = visibleRect
        if !bypass && move.viewport != viewport {
            // Build only for this viewport, once per drag unless the document scrolls.
            // Locked objects are useful references but cannot themselves be dragged.
            let strokes = state.note.strokes
            let targets = strokeIndex.offsets(in: viewport).compactMap { offset -> CGRect? in
                let stroke = strokes[offset]
                guard !selectedIDs.contains(stroke.id), let entry = strokeIndex[stroke.id] else { return nil }
                let padding = stroke.redrawPadding
                return entry.bounds.insetBy(dx: padding, dy: padding)
            }
            move.viewport = viewport
            move.alignment = MoveAlignment(targets: targets)
        }
        move.pointer = point
        let proposed = CGSize(width: point.x - move.start.x, height: point.y - move.start.y)
        move.delta = move.alignment.offset(for: move.source, proposed: proposed, minimum: move.minimum,
            scale: enclosingScrollView?.magnification ?? 1, bypass: bypass, grid: paperGrid,
            gridSource: move.gridSource)
        if alignmentGuides != move.alignment.guides {
            invalidateGuides(alignmentGuides)
            invalidateGuides(move.alignment.guides)
        }
        moveDrag = move
        let updated = rect.offsetBy(dx: move.delta.width, dy: move.delta.height)
        guard old != updated else { return }
        let padding = handleRadius * 6
        expandWorkspace(to: NSSize(width: updated.maxX + 24, height: updated.maxY + 24))
        setNeedsDisplay(old.union(updated).insetBy(dx: -padding, dy: -padding))
    }
    private func updateSelection(with event: NSEvent) {
        defer { updateSelectionLockButton() }
        let point = convert(event.locationInWindow, from: nil)
        guard point.x.isFinite, point.y.isFinite else { return }
        let padding = handleRadius * 6
        if var rotation = rotationDrag {
            let dx = point.x-rotation.center.x
            let dy = point.y-rotation.center.y
            guard hypot(dx,dy) > 0.001 else { return }
            let old = rotation.bounds.applying(rotation.transform)
            let angle = atan2(dy,dx)-rotation.startAngle
            if abs(angle) < 0.000001 {
                rotation.transform = .identity
            } else {
                rotation.transform = NoteDocument.rotationTransform(angle:angle,center:rotation.center,bounds:rotation.bounds)
            }
            rotationDrag = rotation
            let updated = rotation.bounds.applying(rotation.transform)
            expandWorkspace(to:NSSize(width:updated.maxX+24,height:updated.maxY+24))
            setNeedsDisplay(old.union(updated).insetBy(dx:-padding,dy:-padding))
        } else if var resize = resizeDrag {
            let old = resize.displayed
            let minimum = 12 / (enclosingScrollView?.magnification ?? 1)
            resize.target = CGPoint(
                x: resize.corner.x < resize.anchor.x ? min(point.x, resize.anchor.x-minimum) : max(point.x, resize.anchor.x+minimum),
                y: resize.corner.y < resize.anchor.y ? min(point.y, resize.anchor.y-minimum) : max(point.y, resize.anchor.y+minimum))
            let changesX = resize.corner.x != resize.source.midX
            let changesY = resize.corner.y != resize.source.midY
            if changesX && changesY {
                // Corners scale uniformly about the opposite corner. Clamp the
                // scale, rather than each dimension, to preserve thin objects.
                let scale = max(minimum/min(resize.source.width,resize.source.height),
                                max(abs(resize.target.x-resize.anchor.x)/resize.source.width,
                                    abs(resize.target.y-resize.anchor.y)/resize.source.height))
                resize.target = CGPoint(x:resize.anchor.x + (resize.corner.x-resize.anchor.x)*scale,
                                        y:resize.anchor.y + (resize.corner.y-resize.anchor.y)*scale)
            } else {
                if !changesX { resize.target.x = resize.corner.x }
                if !changesY { resize.target.y = resize.corner.y }
            }
            let transform = resize.transform
            let strokes = state.note.strokes
            let bounds = selectedIDs.reduce(CGRect.null) { box, id in
                guard let entry = strokeIndex[id] else { return box }
                return box.union(strokes[entry.offset].resizedBounds(entry.bounds, using: transform))
            }
            guard let updated = selectionFrame(around: bounds) else { return }
            resize.displayed = updated
            resizeDrag = resize
            expandWorkspace(to: NSSize(width: updated.maxX+24, height: updated.maxY+24))
            setNeedsDisplay(old.union(updated).insetBy(dx: -padding, dy: -padding))
        } else if let start = marqueeStart {
            let old = marqueeRect ?? .null
            let rect = CGRect(x: min(start.x, point.x), y: min(start.y, point.y),
                              width: abs(point.x-start.x), height: abs(point.y-start.y))
            marqueeRect = rect
            setNeedsDisplay(old.union(rect).insetBy(dx: -padding, dy: -padding))
        } else if moveDrag != nil {
            updateMove(to: point, bypass: event.modifierFlags.contains(.option))
        }
    }
    private func finishSelection() {
        if let rotation = rotationDrag {
            rotationDrag = nil
            state.document?.rotateStrokes(ids:selectedIDs,using:rotation.transform)
            needsDisplay = true
        }
        if let resize = resizeDrag {
            resizeDrag = nil
            if resize.target != resize.corner {
                state.document?.transformStrokes(ids: selectedIDs, using: resize.transform)
            }
        }
        if let rect = marqueeRect, marqueeStart != nil {
            let strokes = state.note.strokes
            let candidates = strokeIndex.offsets(in: rect).map { strokes[$0] }.filter { stroke in
                if stroke.tool == "image" { return true }
                let points = cache[stroke.id]?.points ?? InkPathBuilder.make(stroke: stroke).points
                if points.contains(where: { rect.contains($0) }) { return true }
                let corners = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                               CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
                return (0..<4).contains { index in
                    stroke.intersectsEraser(from: corners[index], to: corners[(index+1)%4], radius: 0, polyline: points)
                }
            }
            let editable = candidates.filter { !$0.isLocked }
            selectedIDs = Set((editable.isEmpty ? candidates : editable).map(\.id))
            state.hasSelection = !selectedIDs.isEmpty
            marqueeStart = nil; marqueeRect = nil
            setNeedsDisplay(rect.insetBy(dx: -10, dy: -10))
            if let selectionBounds { setNeedsDisplay(selectionBounds.insetBy(dx: -handleRadius*6, dy: -handleRadius*6)) }
        }
        if let move = moveDrag {
            invalidateGuides(alignmentGuides)
            moveDrag = nil
            state.document?.moveStrokes(ids: selectedIDs, by: move.delta)
        }
    }

    private func append(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard point.x.isFinite, point.y.isFinite else { return }
        // Stale samples must not affect contact state or create a backward segment.
        if active?.samples.isEmpty == false, event.timestamp < lastTimestamp { return }
        let tablet = event.type == .tabletPoint || event.subtype == .tabletPoint
        let pressure = tablet ? Double(min(1, max(0, event.pressure))) : nil
        if let pressure {
            if pressure == 0 && penInput != .mouse { return }
            if pressure > 0 && penInput == .mouse { penInput = .trackedTablet }
        }
        let sample = InkSample(x: point.x, y: point.y, time: event.timestamp, pressure: pressure)
        lastTimestamp = event.timestamp
        diagnosticEvents += 1
        if tablet { diagnosticTabletEvents += 1 }
        let oldLine = penIsStraight ? (displayedStroke?.bounds ?? .null) : .null
        constrainPen(event.modifierFlags)
        let previousHead = active?.freeArrowHeadBounds ?? .null
        let previous = active?.samples.last?.point
        active?.samples.append(sample)
        if penGrid != nil { updateLineGuides() }
        if point.x >= bounds.maxX || point.y + (active?.width ?? 1)/2 >= bounds.maxY {
            expandWorkspace(to: NSSize(width: point.x + 128, height: point.y + 128))
        }
        let changedStart = liveInk.path.currentPoint
        liveInk.append(point)
        let radius = (active?.width ?? 1) / 2 + 2
        let start = previous ?? point
        let dirty = CGRect(x: min(start.x, point.x), y: min(start.y, point.y),
                           width: abs(point.x - start.x), height: abs(point.y - start.y))
            .insetBy(dx: -radius, dy: -radius)
        let curveDirty = CGRect(x: min(changedStart.x, start.x, point.x),
                                y: min(changedStart.y, start.y, point.y),
                                width: max(changedStart.x, start.x, point.x) - min(changedStart.x, start.x, point.x),
                                height: max(changedStart.y, start.y, point.y) - min(changedStart.y, start.y, point.y))
            .insetBy(dx: -radius, dy: -radius)
        let headDirty = previousHead.union(active?.freeArrowHeadBounds ?? .null).insetBy(dx: -radius, dy: -radius)
        let newLine = penIsStraight ? (displayedStroke?.bounds ?? .null) : .null
        setNeedsDisplay(dirty.union(curveDirty).union(headDirty).union(oldLine).union(newLine))
    }
    private func erase(with event: NSEvent) {
        guard let previous = erasingLast else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard point.x.isFinite, point.y.isFinite else { return }
        let sweep = CGRect(x: min(previous.x, point.x), y: min(previous.y, point.y),
                           width: abs(point.x - previous.x), height: abs(point.y - previous.y))
            .insetBy(dx: -NoteState.eraserRadius, dy: -NoteState.eraserRadius)
        let strokes = state.note.strokes
        for offset in strokeIndex.offsets(in: sweep) {
            let stroke = strokes[offset]
            guard !erasedIDs.contains(stroke.id), !stroke.isLocked else { continue }
            if stroke.intersectsEraser(from: previous, to: point, radius: NoteState.eraserRadius, polyline: cache[stroke.id]?.points) {
                erasedIDs.insert(stroke.id)
                setNeedsDisplay(stroke.bounds)
            }
        }
        erasingLast = point
    }
    func finishStroke(reason: String) {
        penInput = .mouse
        rectangleHoverLocation = nil
        clearLineGuides()
        // Only an actual mouse release (or replacement down event) starts laser fading.
        if reason == "new-down" { finishLaser() }
        if let draft = shapeDraft {
            shapeDraft = nil
            if let stroke = draft.stroke { state.document?.append(stroke) }
        }
        finishSelection()
        if erasingLast != nil {
            erasingLast = nil
            let ids = erasedIDs
            erasedIDs.removeAll()
            state.document?.eraseStrokes(ids: ids)
        }
        guard let stroke = displayedStroke, !stroke.samples.isEmpty else {
            penIsStraight = false; penGrid = nil
            return
        }
        let wasStraight = penIsStraight
        active = nil
        penIsStraight = false
        penGrid = nil
        liveInk.finish()
        if wasStraight || stroke.tool == "freeArrow" {
            let geometry = InkPathBuilder.make(stroke: stroke)
            cache[stroke.id] = CachedStroke(path: geometry.path.copy()!, points: geometry.points)
        } else {
            cache[stroke.id] = CachedStroke(path: liveInk.path.copy()!, points: liveInk.points)
        }
        state.document?.append(stroke)
        log.debug("Stroke samples=\(stroke.samples.count) events=\(self.diagnosticEvents) tablet=\(self.diagnosticTabletEvents) finish=\(reason, privacy: .public)")
        liveInk = InkPathBuilder()
    }
    override func keyDown(with event: NSEvent) {
        // Handle only canvas input, so text editors retain normal bracket typing.
        if event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            let action = AppPreferences.shared.shortcutAction(for: event)
            if action == .quickTools {
                if !event.isARepeat { toggleQuickTools(at: nil) }
                return
            }
            if state.quickToolsAnchor != nil {
                state.dismissQuickTools()
                if event.keyCode == 53 { return }
            }
            updateCommandSelection(false)
            if state.tool == .selection, event.keyCode == 51 || event.keyCode == 117 {
                guard !selectedIDs.isEmpty else { return }
                finishStroke(reason: "selection-delete")
                let ids = selectedIDs
                let deletesInk = state.note.strokes.contains { ids.contains($0.id) && !$0.isLocked }
                if !selectionContainsLocked { clearSelection() }
                state.document?.eraseStrokes(ids: ids)
                state.document?.undoManager?.setActionName("선택 삭제")
                if deletesInk { state.selectTool(.pen) }
                return
            }
            if let action {
                if let tool = action.tool { state.selectTool(tool) }
                else {
                    switch action {
                    case .help: state.showShortcuts = true
                    case .thinner: state.adjustPenWidth(increase:false)
                    case .thicker: state.adjustPenWidth(increase:true)
                    default:
                        if let index = AppPreferences.originalPresets.firstIndex(where:{ "color"+$0.key == action.rawValue }) {
                            state.color = AppPreferences.shared.palette[index]
                        }
                    }
                }
                return
            }
            if event.keyCode == 53 {
                if let rect = shapeDraft?.stroke?.bounds { setNeedsDisplay(rect) }
                shapeDraft = nil
                rectangleHoverLocation = nil
                clearLineGuides()
                clearSelection()
                return
            }

        }
        super.keyDown(with: event)
    }
    @objc func undo(_ sender: Any?) { state.document?.undoInk(sender) }
    @objc func redo(_ sender: Any?) { state.document?.redoInk(sender) }
    override var undoManager: UndoManager? { state.document?.undoManager }

    override func draw(_ dirtyRect: NSRect) {
        updateSelectionLockButton()
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let paperColor = state.note.paperStyle == .grid
            ? AppPreferences.shared.paperColor.cgColor
            : NSColor.white.cgColor
        context.setFillColor(paperColor)
        context.fill(dirtyRect)
        drawPDF(in: dirtyRect, context: context)
        if state.note.paperStyle == .grid {
            drawGrid(in: dirtyRect, context: context)
        }
        drawPageBoundaries(in:dirtyRect,context:context)
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        let strokes = state.note.strokes
        let preview = selectionTransform
        for offset in strokeIndex.offsets(in: dirtyRect, selected: selectedIDs, transform: preview,
                                          resizing: resizeDrag == nil ? nil : strokes) {
            var stroke = strokes[offset]
            guard !erasedIDs.contains(stroke.id) else { continue }
            var transform = selectedIDs.contains(stroke.id) ? preview : .identity
            if stroke.tool == "image" {
                let image: NSImage?
                if let cached = imageCache[stroke.id] { image = cached }
                else { image = stroke.imagePNG.flatMap(NSImage.init(data:)); imageCache[stroke.id] = image }
                if let image {
                    context.saveGState()
                    if !transform.isIdentity { context.concatenate(transform) }
                    let rect = stroke.orientImage(in:context)
                    image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                    context.restoreGState()
                }
                continue
            }
            let cached: CachedStroke
            if let existing = cache[stroke.id] { cached = existing }
            else {
                let geometry = InkPathBuilder.make(stroke: stroke)
                cached = CachedStroke(path: geometry.path.copy()!, points: geometry.points)
                cache[stroke.id] = cached
            }
            let path = transform.isIdentity ? cached.path : (cached.path.copy(using: &transform) ?? cached.path)
            if resizeDrag != nil, !transform.isIdentity {
                stroke.width = stroke.resizedWidth(using: transform)
            }
            render(stroke, path: path, in: context)
        }
        if let shape = shapeDraft?.stroke {
            let geometry = InkPathBuilder.make(stroke: shape)
            render(shape, path: geometry.path, in: context)
        }
        if let active = displayedStroke {
            if penIsStraight {
                let line = CGMutablePath()
                line.addLines(between: active.samples.map(\.point))
                render(active, path: line, in: context)
            } else { render(active, path: liveInk.path, tail: liveInk.lastPoint, in: context) }
            let head = active.freeArrowHead
            if !head.isEmpty {
                context.beginPath(); context.addLines(between: head)
                context.strokePath()
            }
        }
        drawAlignmentGuides(in: context)
        if state.tool == .selection,
           let rect = marqueeRect ?? displayedSelectionBounds {
            let scale = enclosingScrollView?.magnification ?? 1
            context.saveGState()
            context.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.07).cgColor)
            context.fill(rect)
            context.setStrokeColor(NSColor.controlAccentColor.cgColor)
            context.setLineWidth(1 / scale)
            context.setLineDash(phase: 0, lengths: [5 / scale, 3 / scale])
            context.stroke(rect)
            if marqueeRect == nil && !selectionContainsLocked {
                context.setLineDash(phase: 0, lengths: [])
                context.setFillColor(NSColor.white.cgColor)
                let handle = rotationHandle(in:rect)
                context.fillEllipse(in:handle)
                context.strokeEllipse(in:handle)
                context.setLineCap(.round)
                context.setLineJoin(.round)
                let center = CGPoint(x:handle.midX,y:handle.midY)
                context.beginPath()
                context.addArc(center:center,radius:4.3/scale,startAngle:0,endAngle:5.4,clockwise:false)
                context.strokePath()
                let tip = CGPoint(x:center.x+2.8/scale,y:center.y-3.3/scale)
                context.beginPath()
                context.move(to:CGPoint(x:tip.x-3.3/scale,y:tip.y+0.5/scale))
                context.addLine(to:tip)
                context.addLine(to:CGPoint(x:tip.x-0.5/scale,y:tip.y-3.3/scale))
                context.strokePath()
                for corner in resizeHandles(rect) {
                    let box = CGRect(x: corner.x-4/scale, y: corner.y-4/scale, width: 8/scale, height: 8/scale)
                    context.fill(box)
                    context.stroke(box)
                }
            }
            context.restoreGState()
        }
        drawLaser(in:context,dirtyRect:dirtyRect)
    }

    private func clearLineGuides() {
        guard !lineGuides.isEmpty else { return }
        invalidateGuides(lineGuides)
        lineGuides.removeAll(keepingCapacity: true)
    }

    private func updateLineGuides() {
        let grid: GridSnap
        let endpoints: (CGPoint, CGPoint)
        if let draft = shapeDraft, let snap = draft.grid {
            grid = snap
            endpoints = draft.endpoints
        } else if let snap = penGrid, let first = active?.samples.first, let last = active?.samples.last {
            grid = snap
            endpoints = snap.line(from: first.point, to: last.point)
        } else {
            clearLineGuides()
            return
        }
        showGridGuides(grid, at: endpoints)
    }

    /// Short marks on the aligned axes form a cross at a snapped intersection.
    /// Hover and drag indicators are never part of the saved stroke.
    private func showGridGuides(_ grid: GridSnap, at endpoints: (CGPoint, CGPoint)) {
        var guides: [MoveAlignment.Guide] = []
        let half = 2 / (enclosingScrollView?.magnification ?? 1)
        func mark(_ p: CGPoint) {
            if grid.coordinate(p.x) == p.x {
                guides.append(.init(start: CGPoint(x: p.x, y: p.y-half), end: CGPoint(x: p.x, y: p.y+half)))
            }
            if grid.coordinate(p.y) == p.y {
                guides.append(.init(start: CGPoint(x: p.x-half, y: p.y), end: CGPoint(x: p.x+half, y: p.y)))
            }
        }
        mark(endpoints.0)
        if endpoints.0 != endpoints.1 { mark(endpoints.1) }
        guard lineGuides != guides else { return }
        invalidateGuides(lineGuides)
        lineGuides = guides
        invalidateGuides(lineGuides)
    }

    private func invalidateGuides(_ guides: [MoveAlignment.Guide]) {
        let padding = 8 / (enclosingScrollView?.magnification ?? 1)
        for guide in guides {
            let line = CGRect(origin: guide.start, size: CGSize(width: guide.end.x - guide.start.x,
                                                               height: guide.end.y - guide.start.y))
            setNeedsDisplay(line.insetBy(dx: -padding, dy: -padding))
        }
    }

    private func drawAlignmentGuides(in context: CGContext) {
        guard !alignmentGuides.isEmpty else { return }
        let unit = 1 / (enclosingScrollView?.magnification ?? 1)
        let path = CGMutablePath()
        for guide in alignmentGuides {
            let vertical = guide.start.x == guide.end.x
            let x: CGFloat = vertical ? 0 : 5 * unit
            let y: CGFloat = vertical ? 5 * unit : 0
            path.move(to: CGPoint(x: guide.start.x - x, y: guide.start.y - y))
            path.addLine(to: CGPoint(x: guide.end.x + x, y: guide.end.y + y))
        }
        context.saveGState()
        context.setLineCap(.round)
        context.setLineWidth(3 * unit)
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.8))
        context.addPath(path)
        context.strokePath()
        context.setLineWidth(1.25 * unit)
        context.setStrokeColor(CGColor(srgbRed: 0.95, green: 0.08, blue: 0.48, alpha: 1))
        context.addPath(path)
        context.strokePath()
        context.restoreGState()
    }
    /// Page guides do not alter ink coordinates and are excluded from PNG exports.
    private func drawPageBoundaries(in dirtyRect: CGRect, context: CGContext) {
        let height = CGFloat(state.note.pageHeight)
        let scale = enclosingScrollView?.magnification ?? 1
        let first = max(1, Int(floor(max(0,dirtyRect.minY)/height)))
        let last = min(state.workspacePageCount-1, Int(ceil(dirtyRect.maxY/height)))
        guard first <= last else { return }
        context.saveGState()
        defer { context.restoreGState() }
        for page in first...last {
            let y = CGFloat(page)*height
            context.setFillColor(NSColor(srgbRed:0.75,green:0.81,blue:0.89,alpha:1).cgColor)
            context.fill(CGRect(x:dirtyRect.minX,y:y-1/scale,width:dirtyRect.width,height:2/scale))
            if page < (state.note.pdf?.sizes.count ?? 0) { continue }
            let label = "\(page+1) 페이지" as NSString
            // AppKit reuses scrolled pixels. Anchor the label to the page so each
            // newly exposed strip paints the same content as a full redraw.
            let origin = CGPoint(x: 12 / scale, y: y + 8 / scale)
            label.draw(at: origin, withAttributes: [
                .font:NSFont.systemFont(ofSize:11/scale,weight:.medium),
                .foregroundColor:NSColor(srgbRed:0.29,green:0.36,blue:0.47,alpha:1)])
        }
    }
    /// Rasterize visible sheets lazily. Subsequent pen events reuse the page;
    /// PDF export always draws directly from the original Quartz page.
    private func drawPDF(in dirtyRect: CGRect, context: CGContext) {
        guard let source = state.note.pdf, let pdfDocument else { return }
        let area = dirtyRect.intersection(context.boundingBoxOfClipPath).intersection(bounds)
        guard !area.isEmpty else { return }
        let first = max(0, Int(floor(area.minY / source.slot.height)))
        let last = min(source.sizes.count, Int(ceil(area.maxY / source.slot.height)))
        guard first < last else { return }
        let density = hypot(context.ctm.a, context.ctm.b)
        let scale = min(4, max(0.5, ceil(density * 2) / 2))
        for index in first..<last {
            let frame = source.frame(index)
            guard frame.intersects(area) else { continue }
            let key = NSNumber(value: index * 10 + Int(scale * 2))
            var image = pdfPages.object(forKey: key)
            if image == nil, let page = pdfDocument.page(at: index + 1) {
                let w = Int(ceil(frame.width * scale)), h = Int(ceil(frame.height * scale))
                if let buffer = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                    buffer.translateBy(x: 0, y: CGFloat(h))
                    buffer.scaleBy(x: CGFloat(w)/frame.width, y: -CGFloat(h)/frame.height)
                    PDFBackground.draw(page, in: CGRect(origin: .zero, size: frame.size), context: buffer)
                    image = buffer.makeImage()
                }
                guard let image else {
                    PDFBackground.draw(page, in: frame, context: context)
                    continue
                }
                pdfPages.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
            }
            if let image {
                context.saveGState()
                context.translateBy(x: frame.minX, y: frame.maxY)
                context.scaleBy(x: 1, y: -1)
                context.draw(image, in: CGRect(origin: .zero, size: frame.size))
                context.restoreGState()
            }
        }
    }

    private func drawGrid(in dirtyRect: CGRect, context: CGContext) {
        AppPreferences.shared.notePaper.drawGrid(in: dirtyRect.intersection(bounds), context: context)
    }

    private func render(_ stroke: InkStroke, path: CGPath, tail: CGPoint? = nil, in context: CGContext) {
        context.setStrokeColor(stroke.color.cgColor)
        context.setFillColor(stroke.color.cgColor)
        context.setLineWidth(stroke.width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        if let first = stroke.samples.first,
           stroke.samples.allSatisfy({ $0.x == first.x && $0.y == first.y }) {
            // CGPath with no length has no visible stroke; clicks must still leave a dot.
            let center = path.isEmpty ? first.point : path.currentPoint
            context.fillEllipse(in: CGRect(x: center.x - stroke.width / 2, y: center.y - stroke.width / 2,
                                          width: stroke.width, height: stroke.width))
        } else {
            context.addPath(path)
            if let tail { context.addLine(to: tail) }
            context.strokePath()
        }
    }
}


/// Explicit colors prevent a dark-mode white template icon disappearing on paper.
@MainActor
private final class SelectionLockButton: NSButton {
    var isObjectLocked = false { didSet { if oldValue != isObjectLocked { needsDisplay = true } } }
    private var hovering = false
    private var hoverArea: NSTrackingArea?
    override func updateTrackingAreas() {
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect:bounds,options:[.mouseEnteredAndExited,.activeInKeyWindow,.inVisibleRect],owner:self)
        addTrackingArea(area); hoverArea = area
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.scaleBy(x:bounds.width/44,y:bounds.height/32)
        if isFlipped { context.translateBy(x:0,y:32); context.scaleBy(x:1,y:-1) }
        let blue = NSColor(srgbRed:0.08,green:0.32,blue:0.78,alpha:1).cgColor
        let background = isHighlighted ? NSColor(srgbRed:0.75,green:0.85,blue:1,alpha:1) :
            (hovering ? NSColor(srgbRed:0.88,green:0.93,blue:1,alpha:1) : NSColor.white)
        let bezel = CGPath(roundedRect:CGRect(x:1,y:1,width:42,height:30),cornerWidth:7,cornerHeight:7,transform:nil)
        context.setFillColor(background.cgColor); context.addPath(bezel); context.fillPath()
        context.setStrokeColor(blue); context.setLineWidth(1.5)
        context.addPath(bezel); context.strokePath()
        context.setLineWidth(2); context.setLineCap(.round); context.setLineJoin(.round)
        let body = CGPath(roundedRect:CGRect(x:16,y:7,width:12,height:11),cornerWidth:2,cornerHeight:2,transform:nil)
        context.addPath(body); context.strokePath()
        context.beginPath()
        context.move(to:CGPoint(x:18,y:18)); context.addLine(to:CGPoint(x:18,y:21))
        context.addCurve(to:CGPoint(x:26,y:21),control1:CGPoint(x:18,y:27),control2:CGPoint(x:26,y:27))
        if isObjectLocked { context.addLine(to:CGPoint(x:26,y:18)) }
        context.strokePath()
        context.setFillColor(blue); context.fillEllipse(in:CGRect(x:21,y:11,width:2,height:3))
    }
}
