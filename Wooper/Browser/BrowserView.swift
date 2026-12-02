import PencilKit
import SwiftUI

struct BrowserDestination: Identifiable {
    let id = UUID()
    let url: URL
}

@MainActor @Observable
final class BrowserSession {
    enum Ink: String, CaseIterable { case pen, highlighter, eraser }
    enum PencilMode { case scroll, draw }
    let initialURL: URL
    var url: URL
    var title = ""
    var loading = true
    var canGoBack = false
    var canGoForward = false
    var canUndo = false
    var canRedo = false
    var message: String?
    var saveStatus = ""
    var ink: Ink = .pen
    var pencilMode: PencilMode = .scroll
    var redInk = false
    var drawsWithFinger = false
    @ObservationIgnored weak var controller: WebBrowserController?

    init(url: URL) { initialURL = url; self.url = url }
}

struct BrowserView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var session: BrowserSession
    @Namespace private var toolSelection
    private var allowsAnnotations: Bool { horizontalSizeClass == .regular && verticalSizeClass == .regular }

    init(url: URL) { _session = State(initialValue: BrowserSession(url: url)) }

    var body: some View {
        BrowserSurface(session: session, allowsAnnotations: allowsAnnotations)
        .ignoresSafeArea(.container, edges: .vertical)
        .background(Color.paperyBg)
        .overlay(alignment: .topLeading) {
            if allowsAnnotations {
                annotationTools
                    .padding(.leading, 16)
                    .padding(.top, 12)
                    .ignoresSafeArea(.container, edges: .top)
            }
        }
        .overlay(alignment: .bottomLeading) {
            Button {
                if session.controller?.saveNow() != false { dismiss() }
            } label: {
                Image(systemName: "chevron.left")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Back to Papery")
            .modifier(FloatingBrowserGlass(shape: Circle()))
            .padding(12)
        }
        .overlay(alignment: .bottom) {
            if session.loading { ProgressView().padding(10).background(.regularMaterial, in: Capsule()).padding(8) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let message = session.message {
                HStack {
                    Text(message).font(.system(.caption, design: .monospaced))
                    Spacer(minLength: 8)
                    Button("retry") { session.controller?.retry() }
                }
                .padding(12).background(Color.paperyBg)
            }
        }
        .buttonStyle(.plain)
        .tint(Color.paperyInk)
        .preferredColorScheme(.light)
        .onChange(of: session.ink) { _, _ in session.controller?.updateTool() }
        .onChange(of: session.pencilMode) { _, _ in session.controller?.updateTool() }
        .onChange(of: session.redInk) { _, _ in session.controller?.updateTool() }
        .onChange(of: session.drawsWithFinger) { _, _ in session.controller?.updateTool() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { session.controller?.saveNow() }
        }
        .onDisappear { session.controller?.saveNow() }
    }

    private var annotationTools: some View {
        HStack(spacing: 4) {
            Button { session.pencilMode = .scroll } label: {
                Image(systemName: "hand.draw")
                    .foregroundStyle(session.pencilMode == .scroll ? Color.paperyInk : Color.paperyMeta)
                    .font(.system(size: 20))
                    .frame(width: 44, height: 44)
                    .background { selectionCircle(session.pencilMode == .scroll) }
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Scroll with Pencil")
            .accessibilityAddTraits(session.pencilMode == .scroll ? .isSelected : [])
            inkButton(.pen, symbol: "pencil.tip")
            inkButton(.highlighter, symbol: "highlighter")
            inkButton(.eraser, symbol: "eraser")
        }
        .padding(6)
        .modifier(FloatingBrowserGlass(shape: Capsule()))
        .animation(.spring(response: 0.28, dampingFraction: 0.8), value: session.pencilMode)
        .animation(.spring(response: 0.28, dampingFraction: 0.8), value: session.ink)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Annotation tools")
        .accessibilityValue("Undo \(session.canUndo ? "available" : "unavailable"), redo \(session.canRedo ? "available" : "unavailable")")
        .accessibilityAction(named: "Undo annotation") { session.controller?.undoInk() }
        .accessibilityAction(named: "Redo annotation") { session.controller?.redoInk() }
    }

    private func inkButton(_ ink: BrowserSession.Ink, symbol: String) -> some View {
        Button { session.ink = ink; session.pencilMode = .draw } label: {
            Image(systemName: symbol)
                .foregroundStyle(session.pencilMode == .draw && session.ink == ink ? Color.paperyInk : Color.paperyMeta)
                .font(.system(size: 20))
                .frame(width: 44, height: 44)
                .background { selectionCircle(session.pencilMode == .draw && session.ink == ink) }
                .contentShape(Rectangle())
        }
        .accessibilityLabel(ink.rawValue.capitalized)
        .accessibilityAddTraits(session.pencilMode == .draw && session.ink == ink ? .isSelected : [])
    }

    @ViewBuilder private func selectionCircle(_ selected: Bool) -> some View {
        if selected {
            Circle().fill(Color.paperyHlBg.opacity(0.25))
                .matchedGeometryEffect(id: "selected-tool", in: toolSelection)
        }
    }
}

private struct FloatingBrowserGlass<S: Shape>: ViewModifier {
    let shape: S

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
        }
    }
}

private struct BrowserSurface: UIViewControllerRepresentable {
    var session: BrowserSession
    var allowsAnnotations: Bool
    func makeUIViewController(context: Context) -> WebBrowserController {
        WebBrowserController(session: session, allowsAnnotations: allowsAnnotations)
    }
    func updateUIViewController(_ controller: WebBrowserController, context: Context) {
        controller.setAnnotationsAvailable(allowsAnnotations)
        controller.updateTool()
    }
    static func dismantleUIViewController(_ controller: WebBrowserController, coordinator: ()) { controller.saveNow() }
}
