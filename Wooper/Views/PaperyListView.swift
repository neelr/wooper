import SwiftUI

enum PaperyFilter: String, CaseIterable, Identifiable {
    case unread, all, liked, recent
    var id: String { rawValue }
    var label: String {
        switch self {
        case .unread: return "Unread"
        case .all: return "All"
        case .liked: return "Liked"
        case .recent: return "Recent"
        }
    }
    /// The `read` query value this filter maps to.
    var readParam: String { self == .unread ? "unread" : "all" }
    var likedOnly: Bool { self == .liked }
}

@Observable
final class PaperyStore {
    var papers: [Paper] = []
    var query: String = ""
    var filter: PaperyFilter = .unread
    var isLoading = false
    var errorMessage: String?
    var loadedOnce = false
    var curiusURLs: Set<String> = []
    private var curiusRevision = 0
    private var loadGeneration = 0
    private var statusChanges: [String: PaperStatusChange] = {
        guard let data = UserDefaults.standard.data(forKey: "papery.statusChanges") else { return [:] }
        return (try? JSONDecoder().decode([String: PaperStatusChange].self, from: data)) ?? [:]
    }()

    func statusChange(for paper: Paper) -> PaperStatusChange? {
        paper.latestStatusChange(local: statusChanges[String(paper.id)])
    }

    func isReposted(_ paper: Paper) -> Bool {
        curiusURLs.contains(PaperyService.curiusURLKey(paper.url))
    }

    func rememberRepost(_ paper: Paper) {
        curiusRevision += 1
        curiusURLs.insert(PaperyService.curiusURLKey(paper.url))
    }

    @MainActor
    func refreshCurius() async {
        let revision = curiusRevision
        guard let urls = try? await PaperyService.curiusLibrary(), revision == curiusRevision else { return }
        curiusURLs = urls
    }

    private func remember(_ paper: Paper, kind: PaperStatusChange.Kind) {
        statusChanges[String(paper.id)] = .init(kind: kind, timestamp: Date().timeIntervalSince1970 * 1000)
        if let data = try? JSONEncoder().encode(statusChanges) {
            UserDefaults.standard.set(data, forKey: "papery.statusChanges")
        }
    }

    @MainActor
    func load() async {
        loadGeneration += 1
        let generation = loadGeneration
        let requestedFilter = filter
        isLoading = true
        errorMessage = nil
        do {
            let fetched = try await PaperyService.list(
                read: filter.readParam,
                liked: filter.likedOnly,
                query: query
            )
            guard generation == loadGeneration else { return }
            if requestedFilter == .recent {
                papers = fetched.filter { statusChange(for: $0) != nil }.sorted {
                    let a = statusChange(for: $0)!.timestamp, b = statusChange(for: $1)!.timestamp
                    return a == b ? $0.id > $1.id : a > b
                }
            } else { papers = fetched }
        } catch {
            guard generation == loadGeneration else { return }
            errorMessage = error.localizedDescription
        }
        isLoading = false
        loadedOnce = true
        await refreshCurius()
    }

    // Optimistic mutations, then reconcile with the server.

    /// Refresh the offline cache after a server mutation.
    private func nudgeReader() {
        Task.detached { await PaperyCache.refresh() }
    }

    @MainActor
    func toggleRead(_ paper: Paper) async {
        do {
            try await PaperyService.toggleRead(id: paper.id)
            remember(paper, kind: paper.isRead ? .unread : .read)
            await load()
            nudgeReader()
        } catch { errorMessage = error.localizedDescription }
    }

    @MainActor
    func toggleLike(_ paper: Paper) async {
        do {
            try await PaperyService.toggleLike(id: paper.id)
            remember(paper, kind: paper.isLiked ? .unliked : .liked)
            await load()
            nudgeReader()
        } catch { errorMessage = error.localizedDescription }
    }

    @MainActor
    func delete(_ paper: Paper) async {
        papers.removeAll { $0.id == paper.id }
        try? await PaperyService.delete(id: paper.id)
        nudgeReader()
    }

    /// Reorder locally, then persist the moved paper's new neighbours.
    @MainActor
    func move(from source: IndexSet, to destination: Int) {
        guard filter != .recent else { return }
        guard let first = source.first, papers.indices.contains(first) else { return }
        let movingId = papers[first].id
        papers.move(fromOffsets: source, toOffset: destination)
        guard let idx = papers.firstIndex(where: { $0.id == movingId }) else { return }
        let prev = idx > 0 ? papers[idx - 1].id : nil
        let next = idx < papers.count - 1 ? papers[idx + 1].id : nil
        Task { try? await PaperyService.move(id: movingId, prev: prev, next: next) }
    }
}

struct PaperyListView: View {
    var largePreviews = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var store = PaperyStore()
    @State private var feed = CuriusFeedStore()
    @State private var recommendationFeed = PaperyFeedStore()
    @State private var curiusPosting: Set<Int> = []
    @State private var curiusError: String?
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @Environment(\.openURL) private var openURL

    var body: some View {
        Group {
            if largePreviews && horizontalSizeClass == .regular {
                NavigationSplitView(columnVisibility: $columnVisibility) {
                    CuriusFeedView(store: feed)
                        .toolbar(removing: .sidebarToggle)
                        .navigationSplitViewColumnWidth(min: 240, ideal: 320, max: 380)
                } detail: {
                    readingList
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                readingList
            }
        }
    }

    private var readingList: some View {
        NavigationStack {
            Group {
                if let error = store.errorMessage, store.papers.isEmpty {
                    ContentUnavailableView {
                        Label("Couldn't load", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Retry") { Task { await store.load() } }
                    }
                } else if store.papers.isEmpty && store.loadedOnce {
                    ContentUnavailableView(
                        store.filter == .recent ? "No recent status changes" : (store.filter == .liked ? "No liked papers" : "Nothing here"),
                        systemImage: store.filter == .liked ? "heart" : "books.vertical"
                    )
                } else {
                    listContent
                }
            }
            .background(Color.paperyBg.ignoresSafeArea())
            .navigationTitle("papery")
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbarBackground(Color.paperyBg, for: .navigationBar)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    NavigationLink {
                        PaperyFeedView(store: recommendationFeed)
                    } label: {
                        Label("Feed", systemImage: "bell")
                    }

                    // Compact, standard filter affordance: an icon menu that
                    // fills in when a non-default filter is active.
                    Menu {
                        Picker("Filter", selection: $store.filter) {
                            ForEach(PaperyFilter.allCases) { f in
                                Text(f.label).tag(f)
                            }
                        }
                    } label: {
                        Label("Filter", systemImage: store.filter == .unread
                              ? "line.3.horizontal.decrease.circle"
                              : "line.3.horizontal.decrease.circle.fill")
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if let curiusError {
                        HStack {
                            Text(curiusError)
                                .font(.system(.caption, design: .monospaced))
                            Spacer()
                            Button {
                                self.curiusError = nil
                            } label: {
                                Image(systemName: "xmark")
                            }
                            .accessibilityLabel("Dismiss error")
                        }
                        .foregroundStyle(Color.paperyMeta)
                        .padding(12)
                        .background(Color.paperyBg)
                    }
                }
            }
            .searchable(text: $store.query, prompt: "search")
            .onChange(of: store.filter) { _, _ in Task { await store.load() } }
            .onSubmit(of: .search) { Task { await store.load() } }
            .onChange(of: store.query) { _, newValue in
                if newValue.isEmpty { Task { await store.load() } }
            }
            .onReceive(NotificationCenter.default.publisher(for: .paperyServerChanged).receive(on: DispatchQueue.main)) { _ in
                Task { await store.load() }
            }
        }
        .preferredColorScheme(.light)
        .tint(Color.paperyInk)
        .task {
            if !store.loadedOnce { await store.load() }
        }
    }

    private var listContent: some View {
        List {
            ForEach(store.papers) { paper in
                HStack(spacing: 8) {
                    Button {
                        if let url = URL(string: paper.url) { openURL(url) }
                    } label: {
                        PaperRow(paper: paper, roomyPreview: largePreviews && horizontalSizeClass == .regular,
                                 statusChange: store.filter == .recent ? store.statusChange(for: paper) : nil,
                                 isReposted: store.isReposted(paper))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if let url = URL(string: paper.url) {
                            ShareLink(item: url, subject: Text(paper.displayTitle)) {
                                Label("Share…", systemImage: "square.and.arrow.up")
                            }
                        } else {
                            ShareLink(item: paper.url) {
                                Label("Share…", systemImage: "square.and.arrow.up")
                            }
                        }
                        Button {
                            UIPasteboard.general.string = paper.url
                        } label: {
                            Label("Copy Link", systemImage: "doc.on.doc")
                        }
                        if paper.displayTitle != paper.url {
                            Button {
                                UIPasteboard.general.string = paper.displayTitle
                            } label: {
                                Label("Copy Title", systemImage: "text.quote")
                            }
                        }
                        if let url = URL(string: paper.url) {
                            Button {
                                UIApplication.shared.open(url)
                            } label: {
                                Label("Open in Safari", systemImage: "safari")
                            }
                        }
                        Divider()
                        Button {
                            Task { await store.toggleRead(paper) }
                        } label: {
                            Label(paper.isRead ? "Mark Unread" : "Mark Read",
                                  systemImage: paper.isRead ? "circle" : "checkmark.circle")
                        }
                        Button {
                            Task { await store.toggleLike(paper) }
                        } label: {
                            Label(paper.isLiked ? "Unlike" : "Like",
                                  systemImage: paper.isLiked ? "heart.slash" : "heart")
                        }
                        Button {
                            repostToCurius(paper)
                        } label: {
                            Label(store.isReposted(paper) ? "Reposted to Curius" : "Repost to Curius",
                                  systemImage: store.isReposted(paper) ? "checkmark" : "arrow.2.squarepath")
                        }
                        .disabled(curiusPosting.contains(paper.id) || store.isReposted(paper))
                        Divider()
                        Button(role: .destructive) {
                            Task { await store.delete(paper) }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    } preview: {
                        PaperThumb(url: paper.url, width: 320, height: 240)
                            .accessibilityLabel(paper.displayTitle)
                    }

                    if largePreviews && horizontalSizeClass == .regular {
                        Button {
                            Task { await store.toggleRead(paper) }
                        } label: {
                            Image(systemName: paper.isRead ? "checkmark.circle.fill" : "checkmark.circle")
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(paper.isRead ? "Mark unread" : "Mark read")
                        .help(paper.isRead ? "Mark unread" : "Mark read")
                    }
                }
                .modifier(ShortReadSwipe(enabled: largePreviews && horizontalSizeClass == .regular, isRead: paper.isRead) {
                    Task { await store.toggleRead(paper) }
                })
                .moveDisabled(store.filter == .recent)
                .listRowBackground(Color.paperyBg)
                .listRowSeparatorTint(Color.paperyMeta.opacity(0.3))
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    if !(largePreviews && horizontalSizeClass == .regular) {
                    Button {
                        Task { await store.toggleRead(paper) }
                    } label: {
                        Label(paper.isRead ? "Unread" : "Read",
                              systemImage: paper.isRead ? "circle" : "checkmark.circle")
                    }
                    .tint(.gray)
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        Task { await store.delete(paper) }
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    Button {
                        Task { await store.toggleLike(paper) }
                    } label: {
                        Label("Like", systemImage: paper.isLiked ? "heart.slash" : "heart")
                    }
                    .tint(.paperyHeart)
                    Button {
                        repostToCurius(paper)
                    } label: {
                        Label(store.isReposted(paper) ? "reposted" : "curius",
                              systemImage: store.isReposted(paper) ? "checkmark" : "arrow.2.squarepath")
                    }
                    .tint(.gray)
                    .disabled(curiusPosting.contains(paper.id) || store.isReposted(paper))
                }
            }
            .onMove { source, destination in
                store.move(from: source, to: destination)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.paperyBg.ignoresSafeArea())
        .refreshable {
            await store.load()
            Task.detached { await PaperyCache.refresh() }
        }
    }

    private func repostToCurius(_ paper: Paper) {
        guard curiusPosting.insert(paper.id).inserted else { return }
        curiusError = nil
        Task { @MainActor in
            defer { curiusPosting.remove(paper.id) }
            do {
                try await PaperyService.crossPostToCurius(url: paper.url, title: paper.displayTitle)
                store.rememberRepost(paper)
            } catch {
                curiusError = "Couldn't post to Curius. \(error.localizedDescription)"
            }
        }
    }
}

struct PaperRow: View {
    let paper: Paper
    var roomyPreview = false
    var statusChange: PaperStatusChange? = nil
    var isReposted = false

    var body: some View {
        HStack(alignment: .top, spacing: roomyPreview ? 12 : 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(paper.displayTitle)
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundStyle(paper.isRead ? Color.paperyMeta : Color.paperyInk)
                    .strikethrough(paper.isRead, color: .paperyMeta)
                    .lineLimit(2)

                HStack(spacing: 5) {
                    if let site = paper.site, !site.isEmpty {
                        Text(site)
                    }
                    Text("·")
                    if let statusChange {
                        Text(statusChange.kind.label)
                        Text("·")
                        Text(statusChange.date, format: .relative(presentation: .named))
                    } else {
                        Text(paper.addedDate, format: .relative(presentation: .named))
                    }
                    if paper.highlightCount > 0 {
                        Text("\(paper.highlightCount) hl")
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.paperyHlBg.opacity(0.28), in: Capsule())
                            .foregroundStyle(Color.paperyHlText)
                    }
                }
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(Color.paperyMeta)
                .lineLimit(1)
            }

            Spacer(minLength: 8)

            if paper.isLiked {
                Image(systemName: "heart.fill")
                    .font(.caption2)
                    .foregroundStyle(Color.paperyHeart)
            }

            if isReposted {
                Image(systemName: "arrow.2.squarepath")
                    .font(.caption2)
                    .foregroundStyle(Color.paperyMeta)
                    .accessibilityLabel("Reposted to Curius")
                    .help("Reposted to Curius")
            }

            PaperThumb(url: paper.url, width: roomyPreview ? 112 : 64, height: roomyPreview ? 84 : 48)
        }
        .padding(.vertical, roomyPreview ? 8 : 4)
        .contentShape(Rectangle())
    }
}


/// Expanded rows use a fixed travel distance rather than a fraction of their width.
private struct ShortReadSwipe: ViewModifier {
    let enabled: Bool
    let isRead: Bool
    let action: () -> Void
    @State private var distance: CGFloat = 0
    @State private var armed = false
    private let threshold: CGFloat = 112

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), enabled {
            content
                .offset(x: min(distance, 144))
                .background(alignment: .leading) {
                    if distance > 0 {
                        Image(systemName: isRead ? "circle" : "checkmark.circle.fill")
                            .font(.title2)
                            .foregroundStyle(armed ? Color.paperyInk : Color.paperyMeta)
                            .frame(width: 112)
                            .offset(x: -16 * (1 - min(distance / threshold, 1)))
                            .opacity(min(distance / 44, 1))
                            .frame(width: min(distance, 136), alignment: .leading)
                            .clipped()
                    }
                }
                .contentShape(Rectangle())
                .gesture(ReadPan { value, ended, cancelled in
                    distance = max(0, value)
                    let ready = distance >= threshold
                    if ready && !armed { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                    armed = ready
                    if ended || cancelled {
                        let commit = ready && !cancelled
                        withAnimation(.easeOut(duration: 0.15)) { distance = 0; armed = false }
                        if commit { action() }
                    }
                })
        } else {
            content
        }
    }
}

@available(iOS 18.0, *)
private struct ReadPan: UIGestureRecognizerRepresentable {
    let changed: (CGFloat, Bool, Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }
    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        changed(recognizer.translation(in: recognizer.view).x,
                recognizer.state == .ended,
                recognizer.state == .cancelled || recognizer.state == .failed)
    }
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            // Leave vertical scrolling and left-swipe Like/Delete to the List.
            return velocity.x > 0 && velocity.x > abs(velocity.y) * 1.5
        }
    }
}
