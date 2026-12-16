import PencilKit
import SwiftUI
import UIKit

/// Shared between the SwiftUI tool palette and the UIKit canvas.
@MainActor @Observable
final class SketchSession {
    enum Tool: String, CaseIterable { case hand, pen, highlighter, eraser }
    enum InkColor: String, CaseIterable {
        case ink, red, blue
        var uiColor: UIColor {
            switch self {
            case .ink: return UIColor(Color.paperyInk)
            case .red: return UIColor(red: 0.85, green: 0.18, blue: 0.2, alpha: 1)
            case .blue: return UIColor(red: 0.16, green: 0.4, blue: 0.85, alpha: 1)
            }
        }
    }
    /// Starts in grab, like the browser. A still hold flips between grab and
    /// the last ink tool, and the new mode sticks for later strokes.
    var tool: Tool = .hand {
        didSet {
            guard tool != oldValue else { return }
            previousTool = oldValue
            if tool == .pen || tool == .highlighter || tool == .eraser { lastInk = tool }
        }
    }
    private(set) var previousTool: Tool = .pen
    private(set) var lastInk: Tool = .pen
    var color: InkColor { didSet { UserDefaults.standard.set(color.rawValue, forKey: "sketch.color") } }
    /// Nib size for pen and highlighter, picked from the tool icon.
    /// Multiplier on the default nib, 0.3x to 3x.
    var size: CGFloat { didSet { UserDefaults.standard.set(Double(size), forKey: "sketch.nib") } }
    static let sizeRange: ClosedRange<CGFloat> = 0.3...3
    /// With no Pencil around, one finger draws and two fingers navigate. The
    /// first Pencil contact hands drawing to the Pencil for this board.
    var fingerDraws = true
    var canUndo = false
    var canRedo = false
    var zoom: CGFloat = 1
    var zoomBadgeVisible = false
    @ObservationIgnored weak var controller: SketchCanvasController?

    init() {
        let d = UserDefaults.standard
        color = d.string(forKey: "sketch.color").flatMap(InkColor.init(rawValue:)) ?? .ink
        size = d.object(forKey: "sketch.nib") == nil ? 1 : min(3, max(0.3, CGFloat(d.double(forKey: "sketch.nib"))))
    }
}

/// A PencilKit canvas on a huge scroll surface with a grid behind it.
/// The world origin sits in the middle, so boards can grow in every direction.
final class SketchCanvasController: UIViewController, PKCanvasViewDelegate, UIGestureRecognizerDelegate, UIPencilInteractionDelegate {
    static let worldSize: CGFloat = 100_000
    static var worldCenter: CGPoint { CGPoint(x: worldSize / 2, y: worldSize / 2) }

    let boardID: UUID
    private let store: SketchStore
    private let session: SketchSession
    private let grid = BoardBackgroundView()
    private let canvas = WebInkCanvas()
    private lazy var pencil = PencilScrollGesture(target: self, action: #selector(pencilMoved(_:)))
    private lazy var undoTap = UITapGestureRecognizer(target: self, action: #selector(historyTapped(_:)))
    private lazy var redoTap = UITapGestureRecognizer(target: self, action: #selector(historyTapped(_:)))
    private var restoredViewport = false
    private var drawingDirty = false
    private var saveWork: DispatchWorkItem?

    // Live stroke state.
    private var strokeBeforeEdit: PKDrawing?
    private var strokeStartOffset = CGPoint.zero
    private var strokeZoom: CGFloat = 1
    private var eraseSampleCount = 0
    private var restoring = false
    private var pencilIsScrolling = false
    private var scrollOrigin = CGPoint.zero
    private var scrollGrabPoint = CGPoint.zero

    // Hold-at-end shape snapping.
    private weak var activeGesture: PencilScrollGesture?
    private var snapTimer: Timer?
    private var snapAnchor = CGPoint.zero
    private var snapped = false

    private var badgeWork: DispatchWorkItem?

    init(boardID: UUID, store: SketchStore, session: SketchSession) {
        self.boardID = boardID
        self.store = store
        self.session = session
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(Color.paperyBg)
        overrideUserInterfaceStyle = .light

        grid.frame = view.bounds
        grid.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(grid)

        canvas.frame = view.bounds
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        // Load before attaching the delegate so opening a board isn't an edit.
        canvas.drawing = store.loadDrawing(boardID)
        canvas.delegate = self
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.showsVerticalScrollIndicator = false
        canvas.showsHorizontalScrollIndicator = false
        canvas.minimumZoomScale = 0.05
        canvas.maximumZoomScale = 6
        canvas.bouncesZoom = true
        canvas.contentSize = CGSize(width: Self.worldSize, height: Self.worldSize)
        canvas.drawingGestureRecognizer.isEnabled = false
        view.addSubview(canvas)

        let detector = PencilDetector { [weak self] in self?.pencilTouched() }
        detector.delegate = self
        view.addGestureRecognizer(detector)

        // Ink is drawn by the same hold-to-switch gesture the browser uses;
        // PencilKit's own drawing recognizer stays off.
        pencil.delegate = self
        view.addGestureRecognizer(pencil)
        pencil.onModeChange = { [weak self] mode in self?.switchPencilMode(to: mode) }

        // Two-finger tap undoes, three-finger tap redoes.
        for (tap, touches) in [(undoTap, 2), (redoTap, 3)] {
            tap.numberOfTouchesRequired = touches
            tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            tap.delegate = self
            view.addGestureRecognizer(tap)
        }

        let pencilInteraction = UIPencilInteraction()
        pencilInteraction.delegate = self
        view.addInteraction(pencilInteraction)

        session.controller = self
        updateTool()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !restoredViewport, view.bounds.width > 0 else { return }
        restoredViewport = true
        let board = store.board(boardID)
        let target = board?.center ?? defaultCenter()
        center(on: target, zoom: board?.zoom ?? 1, animated: false)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        refreshUndoState()
    }

    // MARK: Tools

    func updateTool() {
        guard isViewLoaded else { return }
        pencil.startingMode = session.tool == .hand ? .scroll : .ink
        pencil.allowedTouchTypes = session.fingerDraws
            ? [NSNumber(value: UITouch.TouchType.pencil.rawValue), NSNumber(value: UITouch.TouchType.direct.rawValue)]
            : [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        // With finger drawing, one finger belongs to the pen; two navigate.
        canvas.panGestureRecognizer.minimumNumberOfTouches = session.fingerDraws ? 2 : 1
        updateScrolling()
    }

    func undo() { canvas.undoManager?.undo(); refreshUndoState() }
    func redo() { canvas.undoManager?.redo(); refreshUndoState() }

    /// Zoom to fit everything drawn, or back to the origin on an empty board.
    func recenter() {
        let bounds = canvas.drawing.bounds
        guard !canvas.drawing.strokes.isEmpty, !bounds.isNull else {
            center(on: Self.worldCenter, zoom: 1, animated: true)
            return
        }
        let padded = bounds.insetBy(dx: -60, dy: -60)
        let fit = min(canvas.bounds.width / padded.width, canvas.bounds.height / padded.height)
        let zoom = min(max(fit, canvas.minimumZoomScale), 1.5)
        center(on: CGPoint(x: padded.midX, y: padded.midY), zoom: zoom, animated: true)
    }

    /// Back to 100% around the middle of the screen.
    func resetZoom() {
        let zoom = canvas.zoomScale
        let mid = CGPoint(x: (canvas.contentOffset.x + canvas.bounds.width / 2) / zoom,
                          y: (canvas.contentOffset.y + canvas.bounds.height / 2) / zoom)
        center(on: mid, zoom: 1, animated: true)
    }

    private func defaultCenter() -> CGPoint {
        let bounds = canvas.drawing.bounds
        if canvas.drawing.strokes.isEmpty || bounds.isNull { return Self.worldCenter }
        return CGPoint(x: bounds.midX, y: bounds.midY)
    }

    private func center(on point: CGPoint, zoom: CGFloat, animated: Bool) {
        let apply = {
            self.canvas.zoomScale = zoom
            self.syncContentSize()
            let offset = CGPoint(x: point.x * zoom - self.canvas.bounds.width / 2,
                                 y: point.y * zoom - self.canvas.bounds.height / 2)
            self.canvas.contentOffset = self.clamped(offset)
            self.updateGrid()
        }
        if animated {
            UIView.animate(withDuration: 0.35, delay: 0, options: [.curveEaseInOut, .allowUserInteraction], animations: apply) { _ in
                self.updateGrid()
                self.scheduleSave(delay: 0.5)
            }
        } else { apply() }
    }

    private func clamped(_ offset: CGPoint) -> CGPoint {
        CGPoint(x: min(max(0, offset.x), max(0, canvas.contentSize.width - canvas.bounds.width)),
                y: min(max(0, offset.y), max(0, canvas.contentSize.height - canvas.bounds.height)))
    }

    private func syncContentSize() {
        let side = Self.worldSize * canvas.zoomScale
        if abs(canvas.contentSize.width - side) > 1 {
            canvas.contentSize = CGSize(width: side, height: side)
        }
    }

    private func updateScrolling() {
        let enabled = strokeBeforeEdit == nil && !pencilIsScrolling
        if !enabled && canvas.isScrollEnabled {
            canvas.setContentOffset(canvas.contentOffset, animated: false)
        }
        canvas.isScrollEnabled = enabled
    }

    // MARK: Gestures

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gestureRecognizer is PencilDetector || other is PencilDetector
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === undoTap || gestureRecognizer === redoTap { return strokeBeforeEdit == nil }
        return true
    }

    @objc private func historyTapped(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        gesture === undoTap ? undo() : redo()
    }

    private func pencilTouched() {
        guard session.fingerDraws else { return }
        session.fingerDraws = false
        updateTool()
    }

    // Pencil double-tap (and squeeze on newer Pencils) follow the system setting.
    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        handlePencilAction(UIPencilInteraction.preferredTapAction)
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        handlePencilAction(UIPencilInteraction.preferredTapAction)
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended else { return }
        handlePencilAction(UIPencilInteraction.preferredSqueezeAction)
    }

    private func handlePencilAction(_ action: UIPencilPreferredAction) {
        switch action {
        case .ignore: return
        case .switchPrevious:
            session.tool = session.previousTool
        default:
            session.tool = session.tool == .eraser ? (session.previousTool == .eraser ? .pen : session.previousTool) : .eraser
        }
        updateTool()
        UISelectionFeedbackGenerator().selectionChanged()
    }

    // MARK: Drawing

    @objc private func pencilMoved(_ gesture: PencilScrollGesture) {
        guard !gesture.awaitingMovementAfterToggle else {
            pencilIsScrolling = false
            return
        }
        if !gesture.isScrolling {
            pencilIsScrolling = false
            draw(gesture)
            return
        }
        if !pencilIsScrolling {
            // A hold turned a provisional mark into a grab: drop that mark.
            if let original = strokeBeforeEdit {
                restoring = true
                canvas.drawing = original
                restoring = false
                strokeBeforeEdit = nil
                endSnapTracking()
            }
            pencilIsScrolling = true
            scrollOrigin = canvas.contentOffset
            scrollGrabPoint = gesture.origin
            updateScrolling()
        }
        switch gesture.state {
        case .began, .changed, .ended:
            canvas.contentOffset = clamped(CGPoint(x: scrollOrigin.x + scrollGrabPoint.x - gesture.position.x,
                                                   y: scrollOrigin.y + scrollGrabPoint.y - gesture.position.y))
            if gesture.state == .ended { endPencilScroll() }
        case .cancelled: endPencilScroll()
        default: break
        }
    }

    private func endPencilScroll() {
        pencilIsScrolling = false
        updateScrolling()
        scheduleSave(delay: 0.5)
    }

    private func switchPencilMode(to mode: PencilScrollIntent.Mode) {
        if let original = strokeBeforeEdit {
            restoring = true
            canvas.drawing = original
            restoring = false
            strokeBeforeEdit = nil
        }
        endSnapTracking()
        pencilIsScrolling = false
        session.tool = mode == .scroll ? .hand : session.lastInk
        updateTool()
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func worldPoint(_ sample: WebPencilSample) -> CGPoint {
        CGPoint(x: (sample.location.x + strokeStartOffset.x) / strokeZoom,
                y: (sample.location.y + strokeStartOffset.y) / strokeZoom)
    }

    /// Pen width in world units. Dividing by zoom keeps the nib the same size
    /// on screen, so zooming in lets you write smaller.
    /// Pen width in world units. It doesn't depend on zoom, so writing while
    /// zoomed out stays as fine as writing at 100%.
    private func penWidth(_ sample: WebPencilSample) -> CGFloat {
        let base = session.tool == .highlighter
            ? 20 : WebPenStyle.width(force: sample.force, maximumForce: sample.maximumForce)
        return base * session.size
    }

    private var strokeColor: UIColor {
        session.tool == .highlighter
            ? (session.color == .ink ? UIColor(Color.paperyHlBg) : session.color.uiColor).withAlphaComponent(0.45)
            : session.color.uiColor
    }

    private func draw(_ gesture: PencilScrollGesture) {
        guard !gesture.samples.isEmpty else { return }
        if strokeBeforeEdit == nil {
            strokeBeforeEdit = canvas.drawing
            strokeStartOffset = canvas.contentOffset
            strokeZoom = max(0.01, canvas.zoomScale)
            eraseSampleCount = 0
            snapped = false
            activeGesture = gesture
            snapAnchor = gesture.position
            updateScrolling()
        }
        guard let original = strokeBeforeEdit else { return }
        if gesture.state == .cancelled {
            restoring = true
            canvas.drawing = original
            restoring = false
            strokeBeforeEdit = nil
            endSnapTracking()
            updateScrolling()
            return
        }
        if !snapped {
            restoring = true
            switch session.tool {
            case .eraser:
                let points = gesture.samples.dropFirst(max(0, eraseSampleCount - 1)).map(worldPoint)
                eraseSampleCount = gesture.samples.count
                let radius: CGFloat = 12 / strokeZoom
                canvas.drawing = PKDrawing(strokes: canvas.drawing.strokes.filter { stroke in
                    !points.contains { point in
                        guard stroke.renderBounds.insetBy(dx: -radius, dy: -radius).contains(point) else { return false }
                        return stroke.path.interpolatedPoints(by: .distance(3)).contains { sample in
                            let p = sample.location.applying(stroke.transform)
                            return hypot(p.x - point.x, p.y - point.y) <= radius + sample.size.width / 2
                        }
                    }
                })
            default:
                let firstTime = gesture.samples[0].timestamp
                let points = gesture.samples.map { sample -> PKStrokePoint in
                    let width = penWidth(sample)
                    return PKStrokePoint(location: worldPoint(sample), timeOffset: max(0, sample.timestamp - firstTime),
                                         size: CGSize(width: width, height: width), opacity: 1,
                                         force: sample.force, azimuth: sample.azimuth, altitude: sample.altitude)
                }
                let stroke = PKStroke(ink: PKInk(session.tool == .highlighter ? .marker : .pen, color: strokeColor),
                                      path: PKStrokePath(controlPoints: points, creationDate: Date()))
                canvas.drawing = PKDrawing(strokes: original.strokes + [stroke])
                trackSnapHold(gesture)
            }
            restoring = false
        }
        if gesture.state == .ended {
            strokeBeforeEdit = nil
            endSnapTracking()
            updateScrolling()
            if canvas.drawing != original {
                canvas.undoManager?.registerUndo(withTarget: self) { target in target.replaceDrawing(original) }
                canvasViewDrawingDidChange(canvas)
            }
        }
    }

    // MARK: Snap to shape

    /// Pausing at the end of a stroke (like Notes and Freeform) turns it into
    /// a clean line, polyline, triangle, rectangle or ellipse.
    private func trackSnapHold(_ gesture: PencilScrollGesture) {
        guard gesture.state == .began || gesture.state == .changed else { return }
        let pos = gesture.position
        guard snapTimer == nil || hypot(pos.x - snapAnchor.x, pos.y - snapAnchor.y) > 3 else { return }
        snapAnchor = pos
        snapTimer?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.snapCurrentStroke() }
        }
        snapTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func snapCurrentStroke() {
        snapTimer = nil
        guard let gesture = activeGesture, let original = strokeBeforeEdit, !snapped,
              session.tool == .pen || session.tool == .highlighter,
              gesture.state == .began || gesture.state == .changed else { return }
        let screen = gesture.samples.map(\.location)
        guard let first = screen.first,
              screen.contains(where: { hypot($0.x - first.x, $0.y - first.y) > 30 }) else { return }
        let world = gesture.samples.map(worldPoint)
        guard let shape = ShapeSnapper.snap(world) else { return }
        let widths = gesture.samples.map(penWidth)
        let width = widths.reduce(0, +) / CGFloat(widths.count)
        let points = ShapeSnapper.densify(shape, spacing: max(0.5, 2 / strokeZoom)).enumerated().map { i, p in
            PKStrokePoint(location: p, timeOffset: TimeInterval(i) * 0.001, size: CGSize(width: width, height: width),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        let stroke = PKStroke(ink: PKInk(session.tool == .highlighter ? .marker : .pen, color: strokeColor),
                              path: PKStrokePath(controlPoints: points, creationDate: Date()))
        restoring = true
        canvas.drawing = PKDrawing(strokes: original.strokes + [stroke])
        restoring = false
        snapped = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func endSnapTracking() {
        snapTimer?.invalidate()
        snapTimer = nil
        snapped = false
        activeGesture = nil
    }

    private func replaceDrawing(_ drawing: PKDrawing) {
        let previous = canvas.drawing
        canvas.undoManager?.registerUndo(withTarget: self) { target in target.replaceDrawing(previous) }
        restoring = true
        canvas.drawing = drawing
        restoring = false
        canvasViewDrawingDidChange(canvas)
    }

    // MARK: Delegate

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !restoring, strokeBeforeEdit == nil else { return }
        drawingDirty = true
        refreshUndoState()
        scheduleSave(delay: 0.8)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { updateGrid() }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        syncContentSize()
        updateGrid()
        showZoomBadge()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { scheduleSave(delay: 0.5) }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { scheduleSave(delay: 0.5) }
    }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        scheduleSave(delay: 0.5)
    }

    private func updateGrid() {
        grid.offset = canvas.contentOffset
        grid.zoom = canvas.zoomScale
    }

    private func showZoomBadge() {
        let zoom = canvas.zoomScale
        if abs(session.zoom - zoom) > 0.004 { session.zoom = zoom }
        if !session.zoomBadgeVisible { session.zoomBadgeVisible = true }
        badgeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.session.zoomBadgeVisible = false }
        badgeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }

    private func refreshUndoState() {
        session.canUndo = canvas.undoManager?.canUndo ?? false
        session.canRedo = canvas.undoManager?.canRedo ?? false
    }

    // MARK: Saving

    private func scheduleSave(delay: TimeInterval) {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func saveNow() {
        saveWork?.cancel()
        guard restoredViewport else { return }
        let zoom = canvas.zoomScale
        let center = CGPoint(x: (canvas.contentOffset.x + canvas.bounds.width / 2) / zoom,
                             y: (canvas.contentOffset.y + canvas.bounds.height / 2) / zoom)
        store.save(boardID, drawing: drawingDirty ? canvas.drawing : nil, center: center, zoom: zoom)
        drawingDirty = false
    }
}

/// Watches touches without claiming them, to notice the first Pencil contact.
private final class PencilDetector: UIGestureRecognizer {
    private let onPencil: () -> Void

    init(onPencil: @escaping () -> Void) {
        self.onPencil = onPencil
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if touches.contains(where: { $0.type == .pencil }) { onPencil() }
        state = .failed
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

/// Recognises rough shapes in a stroke's points (world coordinates).
enum ShapeSnapper {
    static func snap(_ pts: [CGPoint]) -> [CGPoint]? {
        guard pts.count >= 6, let first = pts.first, let last = pts.last else { return nil }
        let xs = pts.map(\.x), ys = pts.map(\.y)
        let box = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        let diag = hypot(box.width, box.height)
        guard diag > 1 else { return nil }

        // Straight line: everything hugs the chord.
        let chord = hypot(last.x - first.x, last.y - first.y)
        if chord > diag * 0.8, pts.allSatisfy({ distance($0, toSegment: first, last) < max(chord * 0.07, 2) }) {
            return [first, last]
        }

        let closed = chord < max(diag * 0.25, 8)
        if closed {
            var ring = rdp(pts + [first], epsilon: diag * 0.07)
            ring.removeLast()
            ring = removeFlatCorners(ring)
            let polygonError = ring.count >= 3 ? meanDistance(pts, toPolygon: ring + [ring[0]]) / diag : .infinity
            let ellipseError = self.ellipseError(pts, box: box) / diag
            if ring.count == 3 || ring.count == 4, polygonError < 0.035, polygonError <= ellipseError {
                if ring.count == 4, isAxisAligned(ring) {
                    return [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
                            CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY),
                            CGPoint(x: box.minX, y: box.minY)]
                }
                return ring + [ring[0]]
            }
            if ellipseError < 0.045 {
                return (0...96).map { i in
                    let t = CGFloat(i) / 96 * 2 * .pi
                    return CGPoint(x: box.midX + cos(t) * box.width / 2, y: box.midY + sin(t) * box.height / 2)
                }
            }
            return nil
        }

        // Open polyline (connectors, elbows, arrowheads drawn in one go).
        let poly = rdp(pts, epsilon: diag * 0.06)
        if (3...5).contains(poly.count), meanDistance(pts, toPolygon: poly) / diag < 0.03 { return poly }
        return nil
    }

    /// Evenly spaced points so PencilKit's spline keeps corners crisp.
    static func densify(_ shape: [CGPoint], spacing: CGFloat) -> [CGPoint] {
        guard shape.count > 1 else { return shape }
        var out: [CGPoint] = []
        for (a, b) in zip(shape, shape.dropFirst()) {
            let n = min(2000, max(1, Int(hypot(b.x - a.x, b.y - a.y) / spacing)))
            for i in 0..<n {
                let t = CGFloat(i) / CGFloat(n)
                out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        out.append(shape[shape.count - 1])
        return out
    }

    static func distance(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    private static func meanDistance(_ pts: [CGPoint], toPolygon poly: [CGPoint]) -> CGFloat {
        let segments = Array(zip(poly, poly.dropFirst()))
        guard !segments.isEmpty else { return .infinity }
        let total = pts.reduce(CGFloat(0)) { sum, p in
            sum + segments.map { distance(p, toSegment: $0.0, $0.1) }.min()!
        }
        return total / CGFloat(pts.count)
    }

    private static func ellipseError(_ pts: [CGPoint], box: CGRect) -> CGFloat {
        let rx = box.width / 2, ry = box.height / 2
        guard rx > 0, ry > 0 else { return .infinity }
        let total = pts.reduce(CGFloat(0)) { sum, p in
            let r = hypot((p.x - box.midX) / rx, (p.y - box.midY) / ry)
            return sum + abs(r - 1) * (rx + ry) / 2
        }
        return total / CGFloat(pts.count)
    }

    private static func rdp(_ pts: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        guard pts.count > 2, let a = pts.first, let b = pts.last else { return pts }
        var maxD: CGFloat = 0, index = 0
        for i in 1..<(pts.count - 1) {
            let d = distance(pts[i], toSegment: a, b)
            if d > maxD { maxD = d; index = i }
        }
        guard maxD > epsilon else { return [a, b] }
        let left = rdp(Array(pts[...index]), epsilon: epsilon)
        let right = rdp(Array(pts[index...]), epsilon: epsilon)
        return left.dropLast() + right
    }

    /// Drops ring vertices that sit on a nearly straight run (e.g. where the
    /// stroke started mid-edge).
    private static func removeFlatCorners(_ ring: [CGPoint]) -> [CGPoint] {
        var ring = ring
        var changed = true
        while changed && ring.count > 3 {
            changed = false
            for i in ring.indices {
                let p = ring[(i + ring.count - 1) % ring.count], c = ring[i], n = ring[(i + 1) % ring.count]
                let a1 = atan2(c.y - p.y, c.x - p.x), a2 = atan2(n.y - c.y, n.x - c.x)
                var turn = abs(a2 - a1)
                if turn > .pi { turn = 2 * .pi - turn }
                if turn < .pi / 7 { ring.remove(at: i); changed = true; break }
            }
        }
        return ring
    }

    private static func isAxisAligned(_ ring: [CGPoint]) -> Bool {
        for (a, b) in zip(ring, ring.dropFirst() + [ring[0]]) {
            var angle = abs(atan2(b.y - a.y, b.x - a.x)).truncatingRemainder(dividingBy: .pi / 2)
            angle = min(angle, .pi / 2 - angle)
            if angle > .pi / 12 { return false }
        }
        return true
    }
}

/// Screen-space dot grid that follows the canvas pan and zoom.
///
/// Gives a sense of scale: dot levels are 5x apart, and each level fades in
/// or out continuously with its on-screen spacing. Fine dots melt away as you
/// zoom out while the coarser, slightly bolder ones stay, instead of the grid
/// snapping back to looking identical at every zoom.
final class BoardBackgroundView: UIView {
    var offset: CGPoint = .zero { didSet { if offset != oldValue { setNeedsDisplay() } } }
    var zoom: CGFloat = 1 { didSet { if zoom != oldValue { setNeedsDisplay() } } }
    static let baseSpacing: CGFloat = 24

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(Color.paperyBg)
        contentMode = .redraw
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 0 when a level is too dense to read, 1 once it's comfortably spaced.
    static func visibility(_ screenSpacing: CGFloat) -> CGFloat {
        min(1, max(0, (screenSpacing - 7) / 22))
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let ink = UIColor(Color.paperyMeta)
        // Finest level that is at all visible; coarser levels are 5x apart.
        var level = 0
        while Self.baseSpacing * pow(5, CGFloat(level)) * zoom < 7 { level += 1 }
        let step = Self.baseSpacing * pow(5, CGFloat(level)) * zoom

        func levelOf(_ index: Int) -> Int {
            var k = 0, i = index
            while k < 3, i != 0, i % 5 == 0 { i /= 5; k += 1 }
            return i == 0 ? 3 : k
        }

        let firstX = Int((offset.x / step).rounded(.down)), firstY = Int((offset.y / step).rounded(.down))
        let countX = Int(bounds.width / step) + 2, countY = Int(bounds.height / step) + 2
        for j in firstY..<(firstY + countY) {
            let y = CGFloat(j) * step - offset.y
            let ky = levelOf(j)
            for i in firstX..<(firstX + countX) {
                let k = min(ky, levelOf(i))
                let a = Self.visibility(step * pow(5, CGFloat(k)))
                guard a > 0.01 else { continue }
                let x = CGFloat(i) * step - offset.x
                let r = 0.9 + 0.35 * CGFloat(k)
                ctx.setFillColor(ink.withAlphaComponent((0.42 + 0.12 * CGFloat(k)) * a).cgColor)
                ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
            }
        }
    }
}

struct SketchCanvas: UIViewControllerRepresentable {
    let boardID: UUID
    let store: SketchStore
    let session: SketchSession

    func makeUIViewController(context: Context) -> SketchCanvasController {
        SketchCanvasController(boardID: boardID, store: store, session: session)
    }

    func updateUIViewController(_ controller: SketchCanvasController, context: Context) {
        controller.updateTool()
    }

    static func dismantleUIViewController(_ controller: SketchCanvasController, coordinator: ()) {
        controller.saveNow()
    }
}
