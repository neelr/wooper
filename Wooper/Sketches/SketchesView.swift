import SwiftUI

/// Sketches tab: a full-screen list of infinite dot-grid whiteboards.
/// Tapping one pushes it full screen with a back button.
struct SketchesView: View {
    @State private var store = SketchStore()
    @State private var path: [UUID] = []
    @State private var naming = false
    @State private var newName = ""
    @State private var renaming: SketchBoard?
    @State private var renameText = ""
    @State private var sharing: SharedFile?

    var body: some View {
        NavigationStack(path: $path) {
            boardList
                .navigationDestination(for: UUID.self) { id in
                    SketchBoardView(boardID: id, store: store, onRename: beginRename)
                }
        }
        .preferredColorScheme(.light)
        .tint(Color.paperyInk)
        .sheet(item: $sharing) { file in
            ShareSheet(items: [file.url])
                .presentationDetents([.medium, .large])
                .ignoresSafeArea()
        }
        .alert("New sketch", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                let board = store.create(title: newName)
                path = [board.id]
            }
        }
        .alert("Rename sketch", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Save") {
                if let board = renaming { store.rename(board.id, to: renameText) }
                renaming = nil
            }
        }
    }

    private var boardList: some View {
        Group {
            if store.boards.isEmpty {
                ContentUnavailableView {
                    Label("No sketches", systemImage: "scribble.variable")
                } description: {
                    Text("Infinite dot-grid boards for diagrams and notes.")
                } actions: {
                    Button("New sketch", action: startNew).buttonStyle(.borderedProminent)
                }
            } else {
                List {
                    ForEach(store.boards) { board in
                        NavigationLink(value: board.id) {
                            SketchRow(board: board, image: store.thumbnail(board.id),
                                      revision: store.thumbnailRevision[board.id] ?? 0,
                                      onShare: { share(board.id) })
                        }
                        .listRowBackground(Color.paperyBg)
                        .listRowSeparatorTint(Color.paperyMeta.opacity(0.3))
                        .contextMenu {
                            Button { beginRename(board) } label: { Label("Rename", systemImage: "pencil") }
                            Button { share(board.id) } label: { Label("Share PDF", systemImage: "square.and.arrow.up") }
                            Button { store.duplicate(board.id) } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                            Divider()
                            Button(role: .destructive) { delete(board.id) } label: { Label("Delete", systemImage: "trash") }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { delete(board.id) } label: { Label("Delete", systemImage: "trash") }
                            Button { beginRename(board) } label: { Label("Rename", systemImage: "pencil") }.tint(.gray)
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(Color.paperyBg.ignoresSafeArea())
        .navigationTitle("sketches")
        .toolbarTitleDisplayMode(.inlineLarge)
        .toolbarBackground(Color.paperyBg, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: startNew) { Label("New sketch", systemImage: "plus") }
            }
        }
    }

    private func share(_ id: UUID) {
        if let url = store.exportPDF(id) { sharing = SharedFile(url: url) }
    }

    private func startNew() {
        newName = ""
        naming = true
    }

    private func delete(_ id: UUID) {
        path.removeAll { $0 == id }
        store.delete(id)
    }

    private func beginRename(_ board: SketchBoard) {
        renameText = board.title
        renaming = board
    }
}

private struct SketchRow: View {
    let board: SketchBoard
    let image: UIImage?
    let revision: Int
    var onShare: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                DotGridBackground(spacing: 8)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .padding(4)
                }
            }
            .id(revision)
            .frame(width: 112, height: 80)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.paperyMeta.opacity(0.25), lineWidth: 0.5)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(board.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Color.paperyInk)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Color.paperyMeta)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button(action: onShare) {
                Image(systemName: "square.and.arrow.up")
                    .foregroundStyle(Color.paperyMeta)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Share \(board.title) as PDF")
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
    }

    private var subtitle: String {
        let when = board.modified.formatted(.relative(presentation: .named))
        guard board.strokeCount > 0 else { return "empty · \(when)" }
        return "\(board.strokeCount) stroke\(board.strokeCount == 1 ? "" : "s") · \(when)"
    }
}

/// SwiftUI dot grid for thumbnails.
struct DotGridBackground: View {
    var spacing: CGFloat = 24

    var body: some View {
        Canvas { ctx, size in
            let r: CGFloat = spacing < 12 ? 0.7 : 1.1
            var y = spacing / 2
            while y < size.height {
                var x = spacing / 2
                while x < size.width {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                             with: .color(Color.paperyMeta.opacity(0.45)))
                    x += spacing
                }
                y += spacing
            }
        }
        .background(Color.paperyBg)
    }
}

/// One open board, full screen, with a floating tool palette.
struct SketchBoardView: View {
    let boardID: UUID
    let store: SketchStore
    var onRename: (SketchBoard) -> Void
    @State private var session = SketchSession()
    @Environment(\.scenePhase) private var scenePhase
    @Namespace private var toolSelection
    @State private var sizePickerFor: SketchSession.Tool?

    private var board: SketchBoard? { store.board(boardID) }

    var body: some View {
        SketchCanvas(boardID: boardID, store: store, session: session)
            .ignoresSafeArea(.container, edges: [.bottom, .horizontal])
            .overlay(alignment: .bottom) {
                palette.padding(.bottom, 14)
            }
            .overlay(alignment: .top) {
                if session.zoomBadgeVisible {
                    zoomBadge
                        .padding(.top, 10)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .animation(.easeOut(duration: 0.2), value: session.zoomBadgeVisible)
            .toolbar(.hidden, for: .tabBar)
            .navigationTitle(board?.title ?? "sketch")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.paperyBg, for: .navigationBar)
            .toolbarTitleMenu {
                if let board {
                    Button { onRename(board) } label: { Label("Rename", systemImage: "pencil") }
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { session.controller?.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                        .disabled(!session.canUndo)
                    Button { session.controller?.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                        .disabled(!session.canRedo)
                    Button { session.controller?.recenter() } label: { Label("Fit to ink", systemImage: "scope") }
                }
            }
            .onChange(of: session.tool) { _, _ in session.controller?.updateTool() }
            .onChange(of: session.color) { _, _ in session.controller?.updateTool() }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { session.controller?.saveNow() }
            }
            .onDisappear { session.controller?.saveNow() }
    }

    /// Shows the zoom level while zooming; tap to go back to 100%.
    private var zoomBadge: some View {
        Button { session.controller?.resetZoom() } label: {
            Text("\(Int((session.zoom * 100).rounded()))%")
                .font(.system(.subheadline, design: .monospaced).weight(.medium))
                .monospacedDigit()
                .foregroundStyle(Color.paperyInk)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .modifier(SketchGlass())
        .accessibilityLabel("Zoom \(Int((session.zoom * 100).rounded())) percent. Reset to 100 percent")
    }

    private var palette: some View {
        HStack(spacing: 2) {
            toolButton(.hand, symbol: "hand.draw", label: "Grab")
            toolButton(.pen, symbol: "pencil.tip", label: "Pen")
            toolButton(.highlighter, symbol: "highlighter", label: "Highlighter")
            toolButton(.eraser, symbol: "eraser", label: "Eraser")

            Divider().frame(height: 24).padding(.horizontal, 4)

            ForEach(SketchSession.InkColor.allCases, id: \.self) { color in
                Button {
                    session.color = color
                    if session.tool == .hand || session.tool == .eraser { session.tool = .pen }
                } label: {
                    Circle()
                        .fill(Color(color.uiColor))
                        .frame(width: 18, height: 18)
                        .padding(3)
                        .overlay {
                            Circle().strokeBorder(Color.paperyInk.opacity(session.color == color ? 0.8 : 0), lineWidth: 1.5)
                        }
                        .frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("\(color.rawValue) ink")
                .accessibilityAddTraits(session.color == color ? .isSelected : [])
            }
        }
        .font(.system(size: 18))
        .foregroundStyle(Color.paperyInk)
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .modifier(SketchGlass())
        .animation(.spring(response: 0.28, dampingFraction: 0.8), value: session.tool)
    }

    /// Tap selects. Tapping the selected pen or highlighter again, or holding
    /// it, opens the nib size picker.
    private func toolButton(_ tool: SketchSession.Tool, symbol: String, label: String) -> some View {
        let selected = session.tool == tool
        let sized = tool == .pen || tool == .highlighter
        return Image(systemName: symbol)
            .foregroundStyle(selected ? Color.paperyInk : Color.paperyMeta)
            .frame(width: 44, height: 44)
            .background {
                if selected {
                    Circle().fill(Color.paperyHlBg.opacity(0.25))
                        .matchedGeometryEffect(id: "tool", in: toolSelection)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if selected && sized { sizePickerFor = tool } else { session.tool = tool }
            }
            .onLongPressGesture(minimumDuration: 0.35) {
                guard sized else { session.tool = tool; return }
                session.tool = tool
                sizePickerFor = tool
            }
            .popover(isPresented: Binding(get: { sizePickerFor == tool }, set: { if !$0 { sizePickerFor = nil } })) {
                sizePicker
                    .presentationCompactAdaptation(.popover)
            }
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { session.tool = tool }
            .accessibilityAction(named: "Nib size") { if sized { session.tool = tool; sizePickerFor = tool } }
    }

    private var sizePicker: some View {
        let width = (session.tool == .highlighter ? 20 : 3.4) * session.size
        return VStack(spacing: 12) {
            // Preview at the size it will draw at 100% zoom.
            Capsule()
                .fill(Color(session.tool == .highlighter
                            ? (session.color == .ink ? UIColor(Color.paperyHlBg) : session.color.uiColor).withAlphaComponent(0.45)
                            : session.color.uiColor))
                .frame(width: 180, height: max(1, width))
                .frame(height: 64)
            HStack(spacing: 10) {
                Circle().fill(Color.paperyMeta).frame(width: 4, height: 4)
                Slider(value: $session.size, in: SketchSession.sizeRange)
                    .tint(Color.paperyInk)
                    .accessibilityLabel("Nib size")
                Circle().fill(Color.paperyMeta).frame(width: 12, height: 12)
            }
            .frame(width: 220)
        }
        .padding(16)
    }
}

private struct SketchGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content.background(.regularMaterial, in: Capsule())
        }
    }
}

private struct SharedFile: Identifiable {
    let id = UUID()
    let url: URL
}

private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
