import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct EditorView: View {
    @ObservedObject var state: NoteState
    @Environment(\.preferredPencilSqueezeAction) private var squeezeAction
    @ObservedObject private var preferences = AppPreferences.shared
    @ObservedObject private var updateAvailability = UpdateAvailability.shared
    var body: some View {
        VStack(spacing: 0) {
            if let message = state.recoveryMessage {
                HStack {
                    Image(systemName: "exclamationmark.triangle")
                    Text(message).lineLimit(2)
                    Spacer()
                    Button("폴더 열기") { NSWorkspace.shared.open(RecoveryLocations.parent) }
                    Button { state.recoveryMessage = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                }.font(.caption).padding(8).background(Color.yellow.opacity(0.15))
            }
            HStack(spacing: 0) {
                FittingToolbarLayout {
                    Button { NoteLibraryWindowController.shared.present() } label: { Label("보관함",systemImage:"square.grid.2x2") }
                        .topTooltip("노트 보관함").accessibilityLabel("노트 보관함").buttonStyle(ToolbarActionButtonStyle())
                    Button { state.finishInput?(); state.document?.save(nil) } label: { FloppyDiskIcon() }
                        .topTooltip("저장 · ⌘S").accessibilityLabel("저장").buttonStyle(ToolbarActionButtonStyle())
                    Button { state.showShortcuts = true } label: {
                        Image(systemName: "questionmark.circle")
                    }.topTooltip("단축키 도움말 · " + preferences.shortcutLabel(.help)).accessibilityLabel("단축키 도움말").buttonStyle(ToolbarActionButtonStyle())
                    Divider().frame(width: 1, height: 22)
                    Button { state.document?.undoInk(nil) } label: { Image(systemName: "arrow.uturn.backward") }
                        .disabled(!state.canUndo).topTooltip("실행 취소 · ⌘Z").accessibilityLabel("실행 취소").buttonStyle(ToolbarActionButtonStyle())
                    Button { state.document?.redoInk(nil) } label: { Image(systemName: "arrow.uturn.forward") }
                        .disabled(!state.canRedo).topTooltip("다시 실행 · ⌘⇧Z").accessibilityLabel("다시 실행").buttonStyle(ToolbarActionButtonStyle())
                    Divider().frame(width: 1, height: 22)
                    DrawingToolStrip(state: state)
                    Button { state.showStickers = true } label: {
                        Label("스티커",systemImage:"face.smiling").padding(.horizontal,12).frame(height:44).contentShape(Rectangle())
                    }
                        .buttonStyle(DrawingToolButtonStyle(tint:.accentColor,springPress:true))
                        .topTooltip("등록한 스티커 사용").accessibilityLabel("스티커함")
                    ColorPresetStrip(state: state)
                    ColorPicker("색상", selection: Binding(get: { Color(cgColor: state.color.cgColor) }, set: {
                        guard let c = NSColor($0).usingColorSpace(.sRGB) else { return }
                        state.color = InkColor(c.redComponent, c.greenComponent, c.blueComponent)
                    }), supportsOpacity: false).labelsHidden().topTooltip("사용자 지정 색상")
                    Picker("두께", selection: $state.width) {
                        ForEach(NoteState.penWidths, id: \.self) { width in
                            Text(String(format: "%.1f pt", width)).tag(width)
                        }
                    }.frame(width: 82).labelsHidden().topTooltip("펜 두께 · " + preferences.shortcutLabel(.thinner) + " 얇게 / " + preferences.shortcutLabel(.thicker) + " 두껍게")
                    Divider().frame(width: 1, height: 22)
                    Picker("용지", selection: Binding(
                        get: { state.note.paperStyle },
                        set: { state.document?.setPaperStyle($0) }
                    )) {
                        Text("무지").tag(PaperStyle.blank)
                        Text("모눈").tag(PaperStyle.grid)
                    }.frame(width: 90).topTooltip("용지 유형 · 무지 / 모눈")
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
            if let version = updateAvailability.version {
                Button {
                    NSApp.sendAction(#selector(AppDelegate.checkForUpdates(_:)), to: NSApp.delegate, from: nil)
                } label: {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 22)).foregroundStyle(Color.blue)
                }
                .buttonStyle(.plain)
                .topTooltip("LightNote " + version + " 다운로드 및 업데이트")
                .accessibilityLabel("새 버전 다운로드")
                .padding(.horizontal, 16)
            }
            }
            .background(.bar)
            Divider()
            CanvasHost(state: state)
                .onPencilSqueeze { phase in
                    guard case let .ended(value) = phase, squeezeAction == .showContextualPalette else { return }
                    state.toggleQuickTools?(value.hoverPose?.anchor)
                }
                .overlay {
                    if let anchor = state.quickToolsAnchor {
                        GeometryReader { viewport in
                            QuickToolsPalette(state: state)
                                .position(QuickToolsPalette.position(at: anchor, in: viewport.size))
                        }
                    }
                }
            Divider()
            HStack {
                Label(state.tool.title, systemImage: state.tool.symbol)
                Text("·").foregroundStyle(.tertiary)
                Text(state.tool.hint)
                Spacer()
                Button { state.resetZoom?() } label: {
                    Text("\(Int((state.zoom * 100).rounded()))%")
                        .monospacedDigit()
                }.buttonStyle(.borderless).topTooltip("클릭하여 100%로 복원 · 두 손가락 핀치로 확대/축소")
                Text("·").foregroundStyle(.tertiary)
                Text("\(state.strokeCount)개 획")
                Text("·").foregroundStyle(.tertiary)
                Text("\(state.visiblePage) / \(state.workspacePageCount) 페이지" +
                     (state.note.pdf == nil ? (state.note.paperStyle == .grid ? " · 모눈" : " · 무지") : ""))
                Divider().frame(height: 13)
                if state.exportingPDF {
                    ProgressView().controlSize(.small)
                    Text("PDF 내보내는 중")
                } else {
                    Menu {
                        Button("PDF 가져오기…") { NoteLibrary.shared.presentPDFImport() }
                        Button("PDF로 내보내기…") { state.document?.presentPDFExport() }
                    } label: {
                        Label("PDF", systemImage: "doc.richtext")
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    .help("PDF 가져오기 · 필기한 노트 내보내기")
                }
            }.font(.system(size: 11)).foregroundStyle(.secondary)
                .padding(.horizontal, 18).frame(height: 30).background(.bar)
        }
        .frame(minWidth: 740, minHeight: 440)
        .sheet(isPresented: $state.showShortcuts) { ShortcutHelpView() }
        .sheet(isPresented: $state.showStickers) { StickerLibraryView(state:state) }
    }
}

/// Fit the available width without a horizontal scroll area. Keep native hit targets
/// intact and place whole controls on a second row when a window is narrow.
struct FittingToolbarLayout: Layout {
    private let spacing: CGFloat = 8
    private func positions(width: CGFloat, subviews: Subviews) -> (points: [CGPoint], height: CGFloat) {
        var points: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 58
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0; y += rowHeight; rowHeight = 58
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (points, y + rowHeight)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.reduce(CGFloat(0)) { $0 + $1.sizeThatFits(.unspecified).width + spacing }
        return CGSize(width: width, height: positions(width: width, subviews: subviews).height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = positions(width: bounds.width, subviews: subviews)
        for (view, point) in zip(subviews, layout.points) {
            let size = view.sizeThatFits(.unspecified)
            view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y + (58-size.height)/2),
                       anchor: .topLeading, proposal: ProposedViewSize(size))
        }
    }
}

/// Classic floppy disk, drawn as a vector for crisp light/dark appearance.
private struct FloppyDiskIcon: View {
    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: 1.5, y: 1.5))
            path.addLine(to: CGPoint(x: 13.5, y: 1.5))
            path.addLine(to: CGPoint(x: 16.5, y: 4.5))
            path.addLine(to: CGPoint(x: 16.5, y: 16.5))
            path.addLine(to: CGPoint(x: 1.5, y: 16.5))
            path.closeSubpath()
            path.move(to: CGPoint(x: 4.5, y: 1.5))
            path.addLine(to: CGPoint(x: 4.5, y: 6.5))
            path.addLine(to: CGPoint(x: 12.5, y: 6.5))
            path.addLine(to: CGPoint(x: 12.5, y: 1.5))
            path.move(to: CGPoint(x: 4.5, y: 16.5))
            path.addLine(to: CGPoint(x: 4.5, y: 10))
            path.addLine(to: CGPoint(x: 13.5, y: 10))
            path.addLine(to: CGPoint(x: 13.5, y: 16.5))
            path.move(to: CGPoint(x: 10, y: 3.2))
            path.addLine(to: CGPoint(x: 10, y: 4.8))
        }
        .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
}

/// Keep the palette in the editor, so it never takes keyboard focus from the canvas.
struct QuickToolsPalette: View {
    @ObservedObject var state: NoteState
    @ObservedObject private var preferences = AppPreferences.shared
    static let size = CGSize(width: 376, height: 164)

    static func position(at anchor: UnitPoint, in viewport: CGSize) -> CGPoint {
        let margin: CGFloat = 8
        let halfWidth = size.width / 2, halfHeight = size.height / 2
        let x = anchor.x * viewport.width, y = anchor.y * viewport.height
        // Prefer the space above the Pencil tip and flip below near the top.
        let offset = halfHeight + 18
        let targetY = y >= size.height + 18 + margin ? y - offset : y + offset
        return CGPoint(x: min(max(x, halfWidth + margin), viewport.width - halfWidth - margin),
                       y: min(max(targetY, halfHeight + margin), viewport.height - halfHeight - margin))
    }

    private struct ItemStyle: ButtonStyle {
        let selected: Bool
        @State private var hovered = false
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .frame(maxWidth: .infinity).frame(height: 42)
                .foregroundStyle(selected ? Color.accentColor : .primary)
                .background {
                    Capsule().fill(selected ? Color.accentColor.opacity(0.18) :
                        Color.primary.opacity(hovered || configuration.isPressed ? 0.09 : 0))
                        .padding(2)
                }
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
                .scaleEffect(configuration.isPressed ? 0.92 : 1)
                .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 25, style: .continuous)
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                ForEach(DrawingToolStrip.tools, id: \.self) { tool in
                    Button { state.selectTool(tool) } label: {
                        Image(systemName: tool.symbol).font(.system(size: 18, weight: .medium))
                    }
                    .buttonStyle(ItemStyle(selected: state.tool == tool))
                    .accessibilityLabel(tool.title).help(tool.title)
                }
            }
            HStack(spacing: 0) {
                ForEach(preferences.colorPresets, id: \.key) { preset in
                    let selected = state.color == preset.color
                    Button {
                        state.color = preset.color
                        state.dismissQuickTools()
                    } label: {
                        Circle().fill(Color(cgColor: preset.color.cgColor))
                            .overlay(Circle().strokeBorder(.primary.opacity(0.16)))
                            .frame(width: 22, height: 22)
                            .padding(4)
                            .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: selected ? 2 : 0))
                    }
                    .buttonStyle(ItemStyle(selected: false))
                    .accessibilityLabel(preset.name).help(preset.name)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            HStack(spacing: 0) {
                ForEach(NoteState.penWidths, id: \.self) { width in
                    let selected = state.width == width
                    Button {
                        state.width = width
                        state.dismissQuickTools()
                    } label: {
                        VStack(spacing: 3) {
                            Capsule().frame(width: 30, height: width * 1.6).frame(height: 7)
                            Text(String(format: "%.1f", width)).font(.caption.monospacedDigit())
                        }
                    }
                    .buttonStyle(ItemStyle(selected: selected))
                    .accessibilityLabel(String(format: "펜 두께 %.1f pt", width))
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(width: Self.size.width, height: Self.size.height)
        .background {
            shape.fill(.regularMaterial)
                .shadow(color: .black.opacity(0.18), radius: 12, y: 5)
        }
        .overlay(shape.strokeBorder(.primary.opacity(0.12)).allowsHitTesting(false))
        .contentShape(shape)
        .onTapGesture { state.dismissQuickTools() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("빠른 도구")
    }
}

/// Native tab-role segmented bars own the connected glass track and moving lens.
struct DrawingToolStrip: View {
    @ObservedObject var state: NoteState
    static let tools: [InkTool] = [.pen,.eraser,.selection,.laser,.ellipse,.rectangle,.freeArrow,.arrow]
    @ObservedObject private var preferences = AppPreferences.shared
    private let actions: [DrawingShortcut] = [.pen,.eraser,.selection,.laser,.ellipse,.rectangle,.freeArrow,.arrow]
    var body: some View {
        let tools = Self.tools
        NativeToolbarPicker(items:tools.indices.map { index in
            let tool = tools[index]
            return NativeToolbarItem(id:tool.symbol,image:NSImage(systemSymbolName:tool.symbol,accessibilityDescription:tool.title)!,help:actions[index].title + " · " + preferences.shortcutLabel(actions[index]) + (index == 0 ? " / " + preferences.shortcutLabel(.penAlternate) : ""))
        },selected:tools.firstIndex { $0 == state.tool } ?? 0,label:"그리기 도구",readSelection:{ tools.firstIndex { $0 == state.tool } ?? 0 }) { index in
            state.selectTool(tools[index])
        }.background(ToolbarBarBackground())
    }
}

struct ColorPresetStrip: View {
    @ObservedObject var state: NoteState
    @ObservedObject private var preferences = AppPreferences.shared
    var body: some View {
        NativeToolbarPicker(items:preferences.colorPresets.map { preset in
            let color = NSColor(cgColor:preset.color.cgColor)!
            let image = NSImage(size:NSSize(width:24,height:24),flipped:false) { rect in
                color.setFill()
                NSBezierPath(ovalIn:rect.insetBy(dx:2.5,dy:2.5)).fill()
                return true
            }
            image.accessibilityDescription = preset.name + " 펜"
            let key = preset.key + ":" + [preset.color.red,preset.color.green,preset.color.blue,preset.color.alpha].map { String($0) }.joined(separator:",")
            return NativeToolbarItem(id:key,image:image,help:preset.name + " · " + preset.key)
        },selected:preferences.colorPresets.firstIndex { $0.color == state.color } ?? -1,label:"펜 색상",readSelection:{ preferences.colorPresets.firstIndex { $0.color == state.color } ?? -1 }) { index in
            state.color = preferences.colorPresets[index].color
            state.dismissQuickTools()
        }.background(ToolbarBarBackground())
    }
}

/// A distinct backplate separates each glass rail from the surrounding toolbar.
private struct ToolbarBarBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var dark: Bool { colorScheme == .dark }
    var body: some View {
        Capsule()
            .fill(LinearGradient(colors:reduceTransparency
                ? [Color(nsColor:.controlBackgroundColor),Color(nsColor:.controlBackgroundColor)]
                : (dark ? [Color.white.opacity(0.14),Color.white.opacity(0.06)]
                        : [Color.white.opacity(0.95),Color.black.opacity(0.04)]),
                startPoint:.top,endPoint:.bottom))
            .overlay(Capsule().strokeBorder(LinearGradient(
                colors:[Color.accentColor.opacity(dark ? 0.3 : 0.2),Color.white.opacity(dark ? 0.12 : 0.7),Color.black.opacity(0.12)],
                startPoint:.topLeading,endPoint:.bottomTrailing),lineWidth:1))
            .frame(height:36)
            .padding(.horizontal,-3)
            .shadow(color:.black.opacity(dark ? 0.18 : 0.07),radius:4,y:2)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct NativeToolbarItem {
    let id: String
    let image: NSImage
    let help: String
}

private struct NativeToolbarPicker: NSViewRepresentable {
    let items: [NativeToolbarItem]
    let selected: Int
    let label: String
    let readSelection: () -> Int
    let onSelect: (Int) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onSelect:onSelect) }
    func makeNSView(context:Context) -> ToolbarContainer {
        let control = ToolbarSegments()
        if #available(macOS 27.0, *) { control.role = .tabs }
        control.frame = NSRect(x:0,y:7,width:CGFloat(items.count)*44,height:44)
        control.trackingMode = .selectOne
        control.segmentStyle = .automatic
        control.segmentDistribution = .fillEqually
        control.target = context.coordinator; control.action = #selector(Coordinator.changed(_:))
        if #available(macOS 26.0, *) {
            control.prefersCompactControlSizeMetrics = false
            control.controlSize = .extraLarge; control.borderShape = .capsule
        } else { control.controlSize = .large }
        return ToolbarContainer(control:control)
    }
    func updateNSView(_ container:ToolbarContainer,context:Context) {
        let control = container.control
        control.readSelection = readSelection
        context.coordinator.onSelect = onSelect
        control.configure(items)
        control.applySelection(selected,animated:!context.environment.accessibilityReduceMotion)
        control.isEnabled = context.environment.isEnabled
        control.setAccessibilityLabel(label)
    }
    func sizeThatFits(_ proposal:ProposedViewSize,nsView:ToolbarContainer,context:Context) -> CGSize? {
        NSSize(width:CGFloat(items.count)*44,height:58)
    }
    @MainActor final class Coordinator:NSObject {
        var onSelect: (Int) -> Void
        init(onSelect:@escaping (Int) -> Void) { self.onSelect = onSelect }
        @objc func changed(_ sender:NSSegmentedControl) {
            guard (0..<sender.segmentCount).contains(sender.selectedSegment) else { return }
            onSelect(sender.selectedSegment)
        }
    }
    // A mouseDown override on NSSegmentedControl forces AppKit's blocking
    // tracking loop on macOS 27. Track presses on a plain view instead, keeping
    // the native control for the glass, keyboard and accessibility actions.
    final class ToolbarContainer: NSView, NSGestureRecognizerDelegate {
        let control: ToolbarSegments
        private var mouseTracking = false
        init(control: ToolbarSegments) {
            self.control = control
            super.init(frame: .zero)
            addSubview(control)
            if #available(macOS 27.0, *) {
                exclusiveGestureBehavior = .notExclusive
                let tap = NSClickGestureRecognizer(target: self, action: #selector(touch(_:)))
                let pan = NSPanGestureRecognizer(target: self, action: #selector(touch(_:)))
                for gesture in [tap, pan] as [NSGestureRecognizer] {
                    gesture.allowedTouchTypes = .direct
                    gesture.delegate = self
                    addGestureRecognizer(gesture)
                }
            }
            needsLayout = true
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }
        override func layout() {
            super.layout()
            control.frame = NSRect(x: 0, y: (bounds.height - 44) / 2, width: bounds.width, height: 44)
        }
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard !isHidden, control.isEnabled, bounds.contains(convert(point, from: superview)) else { return nil }
            return self
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        // This delegate method filters mouse sequences only. Direct touches
        // arrive through the recognizers, never through NSWindow.sendEvent.
        func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                               shouldAttemptToRecognizeWith event: NSEvent) -> Bool { false }
        @objc private func touch(_ gesture: NSGestureRecognizer) {
            switch gesture.state {
            case .began, .changed: preview(gesture.location(in: self))
            case .ended: commit(gesture.location(in: self))
            case .cancelled, .failed: restore()
            default: break
            }
        }
        override func mouseDown(with event: NSEvent) {
            mouseTracking = true
            preview(convert(event.locationInWindow, from: nil))
        }
        override func mouseDragged(with event: NSEvent) {
            guard mouseTracking else { return }
            preview(convert(event.locationInWindow, from: nil))
        }
        override func mouseUp(with event: NSEvent) {
            guard mouseTracking else { return }
            mouseTracking = false
            commit(convert(event.locationInWindow, from: nil))
        }
        @available(macOS 26.0, *)
        override func mouseCancelled(with event: NSEvent) {
            mouseTracking = false
            restore()
        }

        private func segment(at point: CGPoint) -> Int? {
            guard control.isEnabled, bounds.contains(point), control.segmentCount > 0 else { return nil }
            return min(control.segmentCount - 1, Int(point.x / bounds.width * CGFloat(control.segmentCount)))
        }
        private func restore() {
            if let current = control.readSelection?() { control.applySelection(current, animated: false) }
        }
        private func preview(_ point: CGPoint) {
            guard let index = segment(at: point) else { restore(); return }
            control.applySelection(index, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        }
        private func commit(_ point: CGPoint) {
            guard let index = segment(at: point) else { restore(); return }
            control.applySelection(index, animated: false)
            if let action = control.action { control.sendAction(action, to: control.target) }
        }
    }
    @available(macOS 26.0, *)
    final class KeyboardSelectionGlass:NSGlassEffectView {
        override func hitTest(_ point:NSPoint) -> NSView? { nil }
    }
    final class KeyboardSelectionMaterial:NSVisualEffectView {
        override func hitTest(_ point:NSPoint) -> NSView? { nil }
    }
    final class ToolbarSegments: NSSegmentedControl {
        override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

        private var keys: [String] = []
        private var tips: [TooltipAnchorView] = []
        var readSelection: (() -> Int)?
        private var selectionTarget: Int?
        private var slidingSelection: NSView?
        private var selectionGeneration = UUID()

        func applySelection(_ index:Int,animated:Bool) {
            if animated, selectionTarget == index, slidingSelection != nil { return }
            if selectedSegment == index, slidingSelection == nil { selectionTarget = index; return }
            let previous = selectionTarget ?? selectedSegment
            let start = slidingSelection.map { $0.layer?.presentation()?.frame ?? $0.frame }
                ?? selectionFrame(previous).map { convert($0,to:superview) }
            finishSelectionSlide()
            selectionTarget = index
            guard animated, previous >= 0, index >= 0, index < segmentCount,
                  window?.isVisible == true, let parent = superview, let start else {
                selectedSegment = index
                return
            }
            selectedSegment = -1
            let lens: NSView
            if #available(macOS 26.0, *) {
                let glass = KeyboardSelectionGlass(frame:start)
                glass.style = .regular; glass.cornerRadius = start.height/2
                lens = glass
            } else {
                let material = KeyboardSelectionMaterial(frame:start)
                material.material = .selection; material.blendingMode = .withinWindow; material.state = .active
                lens = material
            }
            lens.identifier = NSUserInterfaceItemIdentifier("keyboard-selection-slide")
            lens.setAccessibilityHidden(true)
            lens.wantsLayer = true
            lens.layer?.cornerRadius = start.height/2
            slidingSelection = lens
            parent.addSubview(lens)
            let token = UUID(); selectionGeneration = token
            NSAnimationContext.runAnimationGroup { animation in
                animation.duration = 0.26
                animation.timingFunction = CAMediaTimingFunction(controlPoints:0.22,0.75,0.25,1)
                lens.animator().frame = convert(selectionFrame(index)!,to:parent)
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.selectionGeneration == token else { return }
                    self.finishSelectionSlide()
                }
            }
        }
        private func selectionFrame(_ index:Int) -> NSRect? {
            guard (0..<segmentCount).contains(index) else { return nil }
            let width = bounds.width/CGFloat(segmentCount)
            let height = max(14,min(bounds.height,cell?.cellSize.height ?? 24)-4)
            return NSRect(x:CGFloat(index)*width+2,y:(bounds.height-height)/2,width:width-4,height:height)
        }
        private func finishSelectionSlide() {
            selectionGeneration = UUID()
            slidingSelection?.layer?.removeAllAnimations()
            slidingSelection?.removeFromSuperview(); slidingSelection = nil
            if let selectionTarget { selectedSegment = selectionTarget }
        }
        override func viewWillMove(toWindow newWindow:NSWindow?) {
            if newWindow == nil { finishSelectionSlide() }
            super.viewWillMove(toWindow:newWindow)
        }
        func configure(_ items:[NativeToolbarItem]) {
            if tips.count == items.count {
                for (tip,item) in zip(tips,items) { tip.text = item.help }
            }
            guard keys != items.map(\.id) else { return }
            finishSelectionSlide(); selectionTarget = nil
            keys = items.map(\.id)
            tips.forEach { $0.hideTooltip(); $0.removeFromSuperview() }; tips.removeAll()
            segmentCount = items.count
            for (index,item) in items.enumerated() {
                setImage(item.image,forSegment:index)
                setImageScaling(.scaleProportionallyDown,forSegment:index)
                setWidth(0,forSegment:index)
                let tip = TooltipAnchorView(text:item.help)
                addSubview(tip); tips.append(tip)
            }
            needsLayout = true
        }
        override func layout() {
            super.layout()
            let width = bounds.width/CGFloat(max(segmentCount,1))
            for (index,tip) in tips.enumerated() {
                tip.frame = NSRect(x:CGFloat(index)*width,y:0,width:width,height:bounds.height)
            }
        }
    }
}

/// File/help/history actions share a spacious hover target without changing their actions.
private struct ToolbarActionButtonStyle: ButtonStyle {
    func makeBody(configuration:Configuration) -> some View { ActionLabel(configuration:configuration) }
    private struct ActionLabel: View {
        let configuration: ButtonStyle.Configuration
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        var body: some View {
            configuration.label
                .foregroundStyle(.secondary)
                .padding(.horizontal,10)
                .frame(minWidth:40,minHeight:44)
                .background(RoundedRectangle(cornerRadius:10)
                    .fill(Color.primary.opacity(enabled ? (configuration.isPressed ? 0.15 : (hovering ? 0.08 : 0)) : 0)))
                .contentShape(Rectangle())
                .opacity(enabled ? 1 : 0.38)
                .onHover { hovering = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration:0.12),value:hovering)
                .animation(reduceMotion ? nil : .easeOut(duration:0.08),value:configuration.isPressed)
        }
    }
}

/// Glass is inset visually; the complete label remains a 44-point hit target.
private struct DrawingToolButtonStyle: ButtonStyle {
    let tint: Color
    var selected = false
    var springPress = false
    func makeBody(configuration: Configuration) -> some View {
        HoverLabel(configuration:configuration,tint:tint,selected:selected,springPress:springPress)
    }
    private struct HoverLabel: View {
        let configuration: ButtonStyle.Configuration
        let tint: Color
        let selected: Bool
        let springPress: Bool
        @State private var hovering = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
        var body: some View {
            glassLabel
                .scaleEffect(x:springPress && !reduceMotion ? (configuration.isPressed ? 1.08 : (hovering ? 1.02 : 1)) : 1,
                             y:springPress && !reduceMotion ? (configuration.isPressed ? 1.12 : (hovering ? 1.02 : 1)) : 1)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration:0.16),value:hovering)
                .animation(reduceMotion ? nil : .easeOut(duration:0.12),value:configuration.isPressed)
                .animation(reduceMotion ? nil : .easeOut(duration:0.2),value:selected)
        }
        @ViewBuilder private var glassLabel: some View {
            if #available(macOS 26.0, *), !reduceTransparency {
                configuration.label.padding(-3)
                    .glassEffect((selected ? Glass.regular.tint(tint.opacity(0.2)) : Glass.regular).interactive(),
                                 in:RoundedRectangle(cornerRadius:12))
                    .overlay {
                        RoundedRectangle(cornerRadius:12)
                            .strokeBorder(tint.opacity(selected ? 0.55 : 0),lineWidth:1)
                    }.padding(3)
            } else {
                configuration.label.background {
                    RoundedRectangle(cornerRadius:12)
                        .fill(Color(nsColor:.controlBackgroundColor))
                        .overlay(RoundedRectangle(cornerRadius:12)
                            .fill(tint.opacity(configuration.isPressed ? 0.24 : (selected ? 0.18 : (hovering ? 0.1 : 0)))))
                        .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(tint.opacity(selected ? 0.55 : 0.12),lineWidth:1))
                        .padding(3)
                }
            }
        }
    }
}

/// A child panel keeps the tip above its control, outside the horizontal scroll clip.
private struct TopTooltip: NSViewRepresentable {
    let text: String
    func makeNSView(context: Context) -> TooltipAnchorView { TooltipAnchorView(text: text) }
    func updateNSView(_ view: TooltipAnchorView, context: Context) { view.text = text }
    static func dismantleNSView(_ view: TooltipAnchorView, coordinator: ()) { view.hideTooltip() }
}
private extension View {
    func topTooltip(_ text: String) -> some View { background(TopTooltip(text: text)) }
}

@MainActor
final class TooltipAnchorView: NSView {
    var text: String { didSet { if oldValue != text { hideTooltip() } } }
    private(set) var tooltipWindow: NSPanel?
    private var area: NSTrackingArea?
    private var trackedRegion = CGRect.null
    init(text: String) { self.text = text; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func updateTrackingAreas() {
        let region = convert(visibleRect,to:nil)
        if region != trackedRegion { hideTooltip(); trackedRegion = region }
        if let area { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area); self.area = area
        super.updateTrackingAreas()
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        hideTooltip()
        NotificationCenter.default.removeObserver(self)
        if let newWindow {
            for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(hideTooltip), name: name, object: newWindow)
            }
        }
        super.viewWillMove(toWindow: newWindow)
    }
    override func mouseEntered(with event: NSEvent) { showTooltip() }
    override func mouseExited(with event: NSEvent) { hideTooltip() }
    func showTooltip() {
        guard tooltipWindow == nil, let window, window.isKeyWindow, !text.isEmpty,
              !visibleRect.isEmpty else { return }
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .labelColor
        label.sizeToFit()
        let size = NSSize(width: label.frame.width + 20, height: label.frame.height + 12)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false; panel.backgroundColor = .clear
        panel.hasShadow = true; panel.ignoresMouseEvents = true
        panel.level = .popUpMenu
        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        background.material = .popover; background.blendingMode = .behindWindow
        background.state = .active; background.wantsLayer = true
        background.layer?.cornerRadius = 6; background.layer?.masksToBounds = true
        label.setFrameOrigin(NSPoint(x: 10, y: 6)); background.addSubview(label)
        panel.contentView = background
        let anchor = window.convertToScreen(convert(bounds, to: nil))
        let screen = window.screen?.frame ?? anchor.insetBy(dx: -1000, dy: -1000)
        let x = max(screen.minX + 4, min(anchor.midX - size.width/2, screen.maxX - size.width - 4))
        panel.setFrameOrigin(NSPoint(x: x, y: anchor.maxY + 6))
        tooltipWindow = panel
        window.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
    }
    @objc func hideTooltip() {
        guard let panel = tooltipWindow else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil); panel.close(); tooltipWindow = nil
    }
}

private struct StickerActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label(configuration:configuration)
    }
    private struct Label: View {
        let configuration: ButtonStyle.Configuration
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label.font(.system(size:13,weight:.medium))
                .foregroundStyle(enabled ? Color.primary : Color.secondary)
                .padding(.horizontal,12).padding(.vertical,8)
                .background(configuration.isPressed ? Color.accentColor.opacity(0.25) : Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:7))
                .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(Color.primary.opacity(0.15)))
                .opacity(enabled ? 1 : 0.45)
        }
    }
}

struct StickerLibraryView: View {
    @ObservedObject var state: NoteState
    @ObservedObject var library = StickerLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @State private var errorMessage: String?
    @State private var renamingSticker: StickerLibrary.Sticker?
    @State private var stickerName = ""
    private func attempt(_ operation: () throws -> Void) {
        do { try operation() } catch { errorMessage = error.localizedDescription }
    }
    private func importImages() {
        let panel = NSOpenPanel()
        panel.title = "스티커 이미지 등록"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK else { return }
            for url in panel.urls { attempt { try library.importImage(at:url) } }
        }
    }
    var body: some View {
        VStack(spacing:0) {
            HStack {
                Label("스티커",systemImage:"face.smiling").font(.title2.bold())
                Text("\(library.stickers.count)개").foregroundStyle(.secondary)
                Spacer()
                Button { dismiss() } label: { Image(systemName:"xmark") }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("스티커함 닫기")
            }.padding(20)
            HStack {
                Button("이미지 등록…",action:importImages)
                Button("클립보드 등록") {
                    attempt {
                        guard let data = NSPasteboard.general.data(forType:.png) ?? NSPasteboard.general.data(forType:.tiff) ?? NSImage(pasteboard:.general)?.tiffRepresentation else {
                            throw NSError(domain:"LightNote.Stickers",code:6,userInfo:[NSLocalizedDescriptionKey:"클립보드에 이미지가 없습니다."])
                        }
                        try library.add(data:data,name:"클립보드")
                    }
                }
                Button("선택 영역 등록") {
                    attempt {
                        guard let sticker = try state.stickerSelection?() else { return }
                        try library.addObjects(sticker)
                    }
                }.disabled(!state.hasSelection)
                Spacer()
            }.buttonStyle(StickerActionButtonStyle()).padding(.horizontal,20).padding(.bottom,16)
            Divider()
            if library.stickers.isEmpty {
                ContentUnavailableView("등록한 스티커가 없습니다",systemImage:"photo.on.rectangle",
                    description:Text("이미지나 클립보드를 등록해 사용하세요."))
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:110),spacing:12)],spacing:12) {
                        ForEach(library.stickers) { sticker in
                            Button {
                                attempt {
                                    let data = try library.data(for:sticker)
                                    guard state.insertSticker?(data) == true else {
                                        throw NSError(domain:"LightNote.Stickers",code:7,userInfo:[NSLocalizedDescriptionKey:"스티커를 노트에 넣지 못했습니다."])
                                    }
                                    dismiss()
                                }
                            } label: {
                                VStack(spacing:8) {
                                    Image(nsImage:sticker.thumbnail).resizable().scaledToFit().frame(width:84,height:84)
                                    Text(sticker.name).font(.caption).lineLimit(1).foregroundStyle(.primary)
                                }
                                .frame(maxWidth:.infinity).padding(10)
                                .background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:10))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .topTooltip(sticker.name + " · 클릭하여 삽입")
                            .accessibilityLabel(sticker.name + " 스티커 삽입")
                            .contextMenu {
                                Button("이름 변경…") {
                                    stickerName = sticker.name
                                    renamingSticker = sticker
                                }
                                Button("스티커 삭제",role:.destructive) { attempt { try library.remove(sticker) } }
                            }
                        }
                    }.padding(20)
                }
            }
            Divider()
            Text("클릭하여 노트에 넣기 · 우클릭하여 이름 변경 또는 삭제")
                .font(.caption).foregroundStyle(.secondary).padding(12)
        }
        .frame(width:640,height:480)
        .background(Color(nsColor:.windowBackgroundColor))
        .onAppear { library.reload(); errorMessage = library.loadError }
        .alert("스티커 이름 변경",isPresented:Binding(get:{ renamingSticker != nil },set:{ if !$0 { renamingSticker = nil } }),presenting:renamingSticker) { sticker in
            TextField("이름",text:$stickerName)
            Button("취소",role:.cancel) {}
            Button("저장") {
                attempt { try library.rename(sticker,to:stickerName) }
            }.disabled(stickerName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
        }
        .alert("스티커 오류",isPresented:Binding(get:{errorMessage != nil},set:{if !$0 {errorMessage = nil}})) {
            Button("확인") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }
}

private struct ShortcutHelpView: View {
    @ObservedObject private var preferences = AppPreferences.shared
    @Environment(\.dismiss) private var dismiss
    private func row(_ keys: String, _ title: String) -> some View {
        HStack(spacing: 18) {
            Text(keys).font(.system(.body, design: .monospaced)).foregroundStyle(.primary)
                .frame(width: 100, alignment: .leading)
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }.font(.system(size: 13)).padding(.vertical, 3)
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "keyboard").foregroundStyle(.tint)
                Text("단축키 도움말").font(.title3.weight(.semibold))
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).keyboardShortcut(.cancelAction)
                    .topTooltip("닫기 · Esc").accessibilityLabel("도움말 닫기")
            }.padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text("그리기 도구").font(.headline).padding(.bottom, 6)
                    row(preferences.shortcutLabel(.pen) + " / " + preferences.shortcutLabel(.penAlternate), "펜")
                    row("⇧ + 펜 드래그", "직선 · 모눈에 양 끝점 정렬 · ⇧ 떼면 자유 필기")
                    row(preferences.shortcutLabel(.eraser), "획 지우개")
                    row("펜슬 두 번 탭", "Apple Pencil 측면 · 지우개 ↔ 이전 도구")
                    row(preferences.shortcutLabel(.quickTools) + " / 스퀴즈", "빠른 도구 · Apple Pencil Pro를 쥐었다 놓기")
                    row(preferences.shortcutLabel(.selection), "사각형 선택 · 내부 드래그로 이동")
                    row("⌥ + 드래그", "객체 이동·직선·화살표·사각형의 자석 정렬 잠시 끄기")
                    row(preferences.shortcutLabel(.laser), "레이저 · 다시 누르면 복원, 떼면 1.3초간 사라짐")
                    row(preferences.shortcutLabel(.ellipse), "원 · 타원")
                    row(preferences.shortcutLabel(.rectangle), "사각형 · 모눈에 모서리 정렬")
                    row(preferences.shortcutLabel(.freeArrow), "펜처럼 그리는 자유 화살표")
                    row(preferences.shortcutLabel(.arrow), "직선 화살표 · 모눈에 양 끝점 정렬")
                    row("⌘ + 드래그", "원·사각형을 정원·정사각형으로 제한")
                    row(preferences.shortcutLabel(.thinner) + " / " + preferences.shortcutLabel(.thicker), "펜 두께 감소 / 증가")
                    Divider().padding(.vertical, 12)
                    Text("편집과 문서").font(.headline).padding(.bottom, 6)
                    row("⌘ Z", "실행 취소")
                    row("⌘ ⇧ Z", "다시 실행")
                    row("⌘ C / ⌘ V", "선택한 획 복사 / 붙여넣기")
                    row("⌘ D", "선택한 획 복제")
                    row("⌫ / Delete", "선택한 획 삭제")
                    row("Esc", "선택 해제 · 도형 취소 · 도움말 닫기")
                    row("⌃ ⌘ C / ⌘ ⇧ E", "선택 영역 PNG 복사 / 내보내기")
                    row("⌘ 누르기", "객체 선택 · 빈 선택은 이전 도구로")
                    row("⌘ ,", "환경설정")
                    row("⌘ N", "새 노트")
                    row("⌘ O", "노트 열기")
                    row("⌘ S", "저장 · 평소에는 자동 저장")
                    row("⌘ ⇧ S", "다른 이름으로 저장")
                    row("⌃ ⌘ F", "전체 화면")
                    row(preferences.shortcutLabel(.help), "단축키 도움말 열기")
                    Divider().padding(.vertical, 12)
                    Text("펜 색상").font(.headline).padding(.bottom, 6)
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 12) {
                        ForEach(preferences.colorPresets, id: \.key) { preset in
                            HStack(spacing: 12) {
                                Text(preset.key).font(.system(.body, design: .monospaced))
                                Circle().fill(Color(cgColor: preset.color.cgColor)).frame(width: 12, height: 12)
                                Text(preset.name).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Divider().padding(.vertical, 12)
                    Text("두 손가락 스크롤로 이동 · 핀치로 확대/축소\n모서리는 비율 유지 · 중앙 핸들은 가로·세로 조절\n도구 단축키는 텍스트 입력 중에는 작동하지 않습니다.")
                        .font(.footnote).foregroundStyle(.secondary).lineSpacing(5)
                }.padding(24)
            }
        }.frame(width: 520, height: 560)
    }
}
