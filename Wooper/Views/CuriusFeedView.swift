import SwiftUI

@MainActor @Observable
final class CuriusFeedStore {
    var items: [CuriusFeedItem] = []
    var loading = false
    var loaded = false
    var error: String?
    var next: Int? = 0
    var saving: Set<String> = []
    private var emptyPages = 0

    func load(refresh: Bool = false) async {
        guard !loading, refresh || next != nil else { return }
        loading = true
        error = nil
        defer { loading = false }
        let page = refresh ? 0 : next ?? 0
        do {
            let result = try await PaperyService.curiusFeed(from: page)
            guard !Task.isCancelled else { return }
            if refresh { items = []; emptyPages = 0 }
            var known = Set(items.map(\.url))
            let fresh = result.items.filter { known.insert($0.url).inserted }
            items.append(contentsOf: fresh)
            emptyPages = fresh.isEmpty ? emptyPages + 1 : 0
            next = emptyPages >= 2 || result.next == page ? nil : result.next
            loaded = true
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    func save(_ item: CuriusFeedItem) async {
        guard !item.saved, saving.insert(item.id).inserted else { return }
        defer { saving.remove(item.id) }
        do {
            try await PaperyService.save(url: item.url, title: item.title)
            if let index = items.firstIndex(where: { $0.id == item.id }) { items[index].saved = true }
            NotificationCenter.default.post(name: .paperyServerChanged, object: nil)
            Task { await PaperyCache.refresh() }
        } catch { self.error = error.localizedDescription }
    }
}

struct CuriusFeedView: View {
    @Bindable var store: CuriusFeedStore
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if let error = store.error {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(error).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        Button("Retry") { Task { await store.load(refresh: store.items.isEmpty) } }
                    }
                }
                if store.loaded && store.items.isEmpty && store.error == nil {
                    Text("Nothing new in your feed.").font(.system(.subheadline, design: .monospaced)).foregroundStyle(.secondary)
                }
                ForEach(Array(store.items.enumerated()), id: \.element.id) { index, item in
                    VStack(alignment: .leading, spacing: 5) {
                        if index == 0 || store.items[index - 1].day != item.day {
                            Text(item.day)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.tertiary).padding(.top, index == 0 ? 0 : 12)
                        }
                        HStack(alignment: .top, spacing: 4) {
                            Button {
                                if let url = URL(string: item.url) { openURL(url) }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.title.isEmpty ? item.url : item.title)
                                        .font(.system(.caption, design: .monospaced)).lineLimit(3)
                                        .foregroundStyle(.secondary)
                                    Text(item.metadata).font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                if let url = URL(string: item.url) {
                                    ShareLink(item: url, subject: Text(item.title.isEmpty ? item.url : item.title)) {
                                        Label("Share…", systemImage: "square.and.arrow.up")
                                    }
                                } else {
                                    ShareLink(item: item.url) {
                                        Label("Share…", systemImage: "square.and.arrow.up")
                                    }
                                }
                                Button {
                                    UIPasteboard.general.string = item.url
                                } label: {
                                    Label("Copy Link", systemImage: "doc.on.doc")
                                }
                                if !item.title.isEmpty && item.title != item.url {
                                    Button {
                                        UIPasteboard.general.string = item.title
                                    } label: {
                                        Label("Copy Title", systemImage: "text.quote")
                                    }
                                }
                                if let url = URL(string: item.url) {
                                    Button {
                                        openURL(url)
                                    } label: {
                                        Label("Open Article", systemImage: "doc.text")
                                    }
                                    Button {
                                        UIApplication.shared.open(url)
                                    } label: {
                                        Label("Open in Safari", systemImage: "safari")
                                    }
                                }
                                Divider()
                                Button {
                                    Task { await store.save(item) }
                                } label: {
                                    Label(item.saved ? "Already in Papery" : "Save to Papery",
                                          systemImage: item.saved ? "checkmark" : "plus")
                                }
                                .disabled(item.saved || store.saving.contains(item.id))
                            } preview: {
                                PaperThumb(url: item.url, width: 320, height: 240)
                                    .accessibilityLabel(item.title.isEmpty ? item.url : item.title)
                            }
                            .accessibilityHint("Touch and hold to preview the article")
                            Button {
                                Task { await store.save(item) }
                            } label: {
                                Image(systemName: item.saved ? "checkmark" : "plus")
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 44, height: 44)
                            }
                            .buttonStyle(.borderless)
                            .disabled(item.saved || store.saving.contains(item.id))
                            .accessibilityLabel(item.saved ? "Already in Papery" : "Save to Papery")
                        }
                    }
                }
                if store.loaded, let next = store.next, store.error == nil {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .task(id: next) { await store.load() }
                } else if store.loading {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color.paperyBg)
        .navigationTitle("curius")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await store.load(refresh: true) }
        .task { if !store.loaded { await store.load() } }
    }
}
