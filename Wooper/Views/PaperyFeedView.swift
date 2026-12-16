import SwiftUI

@MainActor @Observable
final class PaperyFeedStore {
    var daily: [RecommendedItem] = []
    var dailyLoading = false
    var dailyLoaded = false
    var dailyError: String?

    var forYou: [RecommendedItem] = []
    var forYouLoading = false
    var forYouLoaded = false
    var forYouError: String?

    var firehose: [FirehoseItem] = []
    var firehoseLoading = false
    var firehoseLoaded = false
    var firehoseError: String?
    var firehoseHasMore = true
    var firehoseOffset = 0

    var firehoseKind: FirehoseKind = .all
    var firehoseSort: FirehoseSort = .recent

    var savedIds: Set<Int> = []
    var savingIds: Set<Int> = []
    var dismissedIds: Set<Int> = []
    var actionError: String?

    private var dailyCycledIds: Set<Int> = []
    private var forYouCycledIds: Set<Int> = []
    private var firehoseGeneration = 0
    private let firehosePageSize = 40

    var visibleDaily: [RecommendedItem] {
        daily.filter { !dismissedIds.contains($0.id) }
    }

    var visibleForYou: [RecommendedItem] {
        let dailyIds = Set(visibleDaily.map(\.id))
        let dailyUrls = Set(visibleDaily.map(\.canonicalUrl))
        return forYou.filter {
            !dismissedIds.contains($0.id) &&
            !dailyIds.contains($0.id) &&
            !dailyUrls.contains($0.canonicalUrl)
        }
    }

    var visibleFirehose: [FirehoseItem] {
        let shownIds = Set(visibleDaily.map(\.id)).union(visibleForYou.map(\.id))
        let shownUrls = Set(visibleDaily.map(\.canonicalUrl)).union(visibleForYou.map(\.canonicalUrl))
        return firehose.filter {
            !dismissedIds.contains($0.id) &&
            !shownIds.contains($0.id) &&
            !shownUrls.contains($0.canonicalUrl)
        }
    }

    func loadInitialIfNeeded() async {
        guard !dailyLoaded && !forYouLoaded && !firehoseLoaded else { return }
        await loadAll(refreshRecommendations: false)
    }

    func loadAll(refreshRecommendations: Bool) async {
        async let d: Void = loadDaily(forceRefresh: refreshRecommendations)
        async let f: Void = loadForYou(forceRefresh: refreshRecommendations)
        async let h: Void = loadFirehose(reset: true)
        _ = await (d, f, h)
    }

    func loadDaily(forceRefresh: Bool) async {
        guard !dailyLoading else { return }
        dailyLoading = true
        dailyError = nil
        if forceRefresh {
            for item in daily { dailyCycledIds.insert(item.id) }
            if dailyCycledIds.count > 25 { dailyCycledIds.removeAll() }
        }
        defer { dailyLoading = false }
        do {
            let results = try await PaperyService.recommendations(
                windowDays: 1,
                limit: 10,
                excludeIds: forceRefresh ? Array(dailyCycledIds) : [],
                refresh: forceRefresh
            )
            guard !Task.isCancelled else { return }
            var seenUrls: Set<String> = []
            daily = results.filter { seenUrls.insert($0.canonicalUrl).inserted }
            dailyLoaded = true
        } catch {
            if !Task.isCancelled { dailyError = error.localizedDescription }
        }
    }

    func loadForYou(forceRefresh: Bool) async {
        guard !forYouLoading else { return }
        forYouLoading = true
        forYouError = nil
        if forceRefresh {
            for item in forYou { forYouCycledIds.insert(item.id) }
            if forYouCycledIds.count > 25 { forYouCycledIds.removeAll() }
        }
        defer { forYouLoading = false }
        do {
            let results = try await PaperyService.recommendations(
                minAgeDays: 1,
                limit: 10,
                excludeIds: forceRefresh ? Array(forYouCycledIds) : [],
                refresh: forceRefresh
            )
            guard !Task.isCancelled else { return }
            var seenUrls: Set<String> = []
            forYou = results.filter { seenUrls.insert($0.canonicalUrl).inserted }
            forYouLoaded = true
        } catch {
            if !Task.isCancelled { forYouError = error.localizedDescription }
        }
    }

    func loadFirehose(reset: Bool) async {
        if !reset && (firehoseLoading || !firehoseHasMore) { return }
        firehoseGeneration += 1
        let generation = firehoseGeneration
        firehoseLoading = true
        firehoseError = nil
        let nextOffset = reset ? 0 : firehoseOffset
        let kind = firehoseKind
        let sort = firehoseSort
        defer {
            if generation == firehoseGeneration {
                firehoseLoading = false
            }
        }
        do {
            let batch = try await PaperyService.firehose(
                kind: kind,
                sort: sort,
                status: "new",
                limit: firehosePageSize,
                offset: nextOffset
            )
            guard !Task.isCancelled, generation == firehoseGeneration else { return }
            if reset {
                firehose = []
                firehoseOffset = 0
            }
            var knownIds = Set(firehose.map(\.id))
            var knownUrls = Set(firehose.map(\.canonicalUrl))
            let fresh = batch.filter {
                knownIds.insert($0.id).inserted && knownUrls.insert($0.canonicalUrl).inserted
            }
            firehose.append(contentsOf: fresh)
            firehoseOffset = nextOffset + batch.count
            firehoseHasMore = batch.count >= firehosePageSize
            firehoseLoaded = true
        } catch {
            if !Task.isCancelled, generation == firehoseGeneration {
                firehoseError = error.localizedDescription
            }
        }
    }

    func save(id: Int, url: String, title: String) async {
        guard !savedIds.contains(id), savingIds.insert(id).inserted else { return }
        actionError = nil
        defer { savingIds.remove(id) }
        do {
            try await PaperyService.save(url: url, title: title)
            savedIds.insert(id)
            Task { try? await PaperyService.setIngestedStatus(id: id, status: "saved") }
            NotificationCenter.default.post(name: .paperyServerChanged, object: nil)
            Task.detached { await PaperyCache.refresh() }
        } catch {
            actionError = error.localizedDescription
        }
    }

    func dismiss(id: Int) {
        withAnimation(.easeOut(duration: 0.2)) {
            _ = dismissedIds.insert(id)
        }
        Task { try? await PaperyService.setIngestedStatus(id: id, status: "dismissed") }
    }
}

struct PaperyFeedView: View {
    @Bindable var store: PaperyFeedStore
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            dailySection
            forYouSection
            firehoseSection
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.paperyBg.ignoresSafeArea())
        .navigationTitle("feed")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.paperyBg, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Firehose Kind", selection: $store.firehoseKind) {
                        ForEach(FirehoseKind.allCases) { kind in
                            Text(kind.label).tag(kind)
                        }
                    }
                    Picker("Firehose Sort", selection: $store.firehoseSort) {
                        ForEach(FirehoseSort.allCases) { sort in
                            Text(sort.label).tag(sort)
                        }
                    }
                } label: {
                    Label(
                        "Firehose Filter",
                        systemImage: (store.firehoseKind == .all && store.firehoseSort == .recent)
                            ? "line.3.horizontal.decrease.circle"
                            : "line.3.horizontal.decrease.circle.fill"
                    )
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let actionError = store.actionError {
                HStack {
                    Text(actionError)
                        .font(.system(.caption, design: .monospaced))
                    Spacer()
                    Button {
                        store.actionError = nil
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
        .refreshable {
            await store.loadAll(refreshRecommendations: true)
        }
        .onChange(of: store.firehoseKind) { _, _ in
            Task { await store.loadFirehose(reset: true) }
        }
        .onChange(of: store.firehoseSort) { _, _ in
            Task { await store.loadFirehose(reset: true) }
        }
        .task {
            await store.loadInitialIfNeeded()
        }
        .preferredColorScheme(.light)
        .tint(Color.paperyInk)
    }

    // MARK: - Sections

    private var dailySection: some View {
        Section {
            if store.dailyLoading && store.visibleDaily.isEmpty {
                loadingRow("curating today's picks…")
            } else if let error = store.dailyError, store.visibleDaily.isEmpty {
                errorRow(error) {
                    Task { await store.loadDaily(forceRefresh: false) }
                }
            } else if store.dailyLoaded && store.visibleDaily.isEmpty {
                emptyRow("nothing fresh in the past day.")
            } else {
                ForEach(store.visibleDaily) { item in
                    recommendedRow(item, accentRecent: true)
                }
            }
        } header: {
            sectionHeader(
                title: "daily",
                accentDot: true,
                loading: store.dailyLoading
            ) {
                Task { await store.loadDaily(forceRefresh: true) }
            }
        }
    }

    private var forYouSection: some View {
        Section {
            if store.forYouLoading && store.visibleForYou.isEmpty {
                loadingRow("curating recommendations…")
            } else if let error = store.forYouError, store.visibleForYou.isEmpty {
                errorRow(error) {
                    Task { await store.loadForYou(forceRefresh: false) }
                }
            } else if store.forYouLoaded && store.visibleForYou.isEmpty {
                emptyRow("bookmark a few pages first.")
            } else {
                ForEach(store.visibleForYou) { item in
                    recommendedRow(item, accentRecent: false)
                }
            }
        } header: {
            sectionHeader(
                title: "for you",
                accentDot: false,
                loading: store.forYouLoading
            ) {
                Task { await store.loadForYou(forceRefresh: true) }
            }
        }
    }

    private var firehoseSection: some View {
        Section {
            if store.firehoseLoading && store.visibleFirehose.isEmpty {
                loadingRow("loading firehose…")
            } else if let error = store.firehoseError, store.visibleFirehose.isEmpty {
                errorRow(error) {
                    Task { await store.loadFirehose(reset: true) }
                }
            } else if store.firehoseLoaded && store.visibleFirehose.isEmpty {
                emptyRow("nothing in the firehose.")
            } else {
                ForEach(store.visibleFirehose) { item in
                    firehoseRow(item)
                }

                if store.firehoseHasMore && store.firehoseError == nil {
                    HStack {
                        Spacer()
                        ProgressView()
                            .tint(Color.paperyMeta)
                        Spacer()
                    }
                    .padding(.vertical, 12)
                    .listRowBackground(Color.paperyBg)
                    .listRowSeparator(.hidden)
                    .task(id: store.firehoseOffset) {
                        await store.loadFirehose(reset: false)
                    }
                }
            }
        } header: {
            HStack(spacing: 6) {
                Text("firehose")
                    .font(.system(.caption, design: .monospaced))
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.paperyInk)
                if store.firehoseKind != .all || store.firehoseSort != .recent {
                    Text("· \(store.firehoseKind.label.lowercased()) · \(store.firehoseSort.label.lowercased())")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(Color.paperyMeta)
                }
                Spacer()
            }
            .padding(.vertical, 4)
            .textCase(nil)
        }
    }

    // MARK: - Rows

    private func sectionHeader(
        title: String,
        accentDot: Bool,
        loading: Bool,
        onRefresh: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 6) {
            if accentDot {
                Circle()
                    .fill(Color.paperyHeart)
                    .frame(width: 6, height: 6)
            }
            Text(title)
                .font(.system(.caption, design: .monospaced))
                .fontWeight(.semibold)
                .foregroundStyle(Color.paperyInk)
            Spacer()
            Button(action: onRefresh) {
                if loading {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Color.paperyMeta)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.paperyMeta)
                }
            }
            .buttonStyle(.plain)
            .disabled(loading)
            .accessibilityLabel("Refresh \(title)")
        }
        .padding(.vertical, 4)
        .textCase(nil)
    }

    private func recommendedRow(_ item: RecommendedItem, accentRecent: Bool) -> some View {
        let isSaved = store.savedIds.contains(item.id)
        let isSaving = store.savingIds.contains(item.id)

        return HStack(alignment: .top, spacing: 8) {
            Button {
                if let url = URL(string: item.url) { openURL(url) }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.displayTitle)
                        .font(.system(.subheadline, design: .monospaced))
                        .foregroundStyle(Color.paperyInk)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)

                    if let why = item.why, !why.isEmpty {
                        Text(why)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(Color.paperyInk.opacity(0.68))
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }

                    HStack(spacing: 5) {
                        if let topic = item.topic, !topic.isEmpty, !accentRecent {
                            Text(topic)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.paperyHlBg.opacity(0.28), in: Capsule())
                                .foregroundStyle(Color.paperyHlText)
                        }
                        Text(item.siteLabel)
                        if !item.sourceLabel.isEmpty && item.sourceLabel != item.siteLabel {
                            Text("·")
                            Text(item.sourceLabel)
                        }
                        if !item.relativeDateString.isEmpty {
                            Text("·")
                            Text(item.relativeDateString)
                        }
                    }
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(Color.paperyMeta)
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                itemContextMenu(
                    id: item.id,
                    url: item.url,
                    title: item.displayTitle,
                    sourceUrl: item.sourceUrl,
                    isSaved: isSaved,
                    isSaving: isSaving
                )
            } preview: {
                PaperThumb(url: item.url, width: 320, height: 240)
                    .accessibilityLabel(item.displayTitle)
            }

            saveButton(id: item.id, url: item.url, title: item.displayTitle, isSaved: isSaved, isSaving: isSaving)
        }
        .padding(.vertical, 4)
        .listRowBackground(Color.paperyBg)
        .listRowSeparatorTint(Color.paperyMeta.opacity(0.3))
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                Task { await store.save(id: item.id, url: item.url, title: item.displayTitle) }
            } label: {
                Label(isSaved ? "Saved" : "Save", systemImage: isSaved ? "checkmark" : "plus")
            }
            .tint(Color.paperyInk)
            .disabled(isSaved || isSaving)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                store.dismiss(id: item.id)
            } label: {
                Label("Dismiss", systemImage: "xmark")
            }
        }
    }

    private func firehoseRow(_ item: FirehoseItem) -> some View {
        let isSaved = store.savedIds.contains(item.id)
        let isSaving = store.savingIds.contains(item.id)

        return HStack(alignment: .top, spacing: 8) {
            Button {
                if let url = URL(string: item.url) { openURL(url) }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.displayTitle)
                        .font(.system(.subheadline, design: .monospaced))
                        .foregroundStyle(Color.paperyInk)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)

                    if let snippet = item.cleanSnippet {
                        Text(snippet)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(Color.paperyMeta)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }

                    HStack(spacing: 5) {
                        Text(item.siteLabel)
                        if !item.sourceLabel.isEmpty && item.sourceLabel != item.siteLabel {
                            Text("·")
                            Text(item.sourceLabel)
                        }
                        if !item.relativeDateString.isEmpty {
                            Text("·")
                            Text(item.relativeDateString)
                        }
                        if item.mentionCount > 1 {
                            Text("·")
                            Text("\(item.mentionCount)×")
                        }
                    }
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(Color.paperyMeta)
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                itemContextMenu(
                    id: item.id,
                    url: item.url,
                    title: item.displayTitle,
                    sourceUrl: nil,
                    isSaved: isSaved,
                    isSaving: isSaving
                )
            } preview: {
                PaperThumb(url: item.url, width: 320, height: 240)
                    .accessibilityLabel(item.displayTitle)
            }

            saveButton(id: item.id, url: item.url, title: item.displayTitle, isSaved: isSaved, isSaving: isSaving)
        }
        .padding(.vertical, 4)
        .listRowBackground(Color.paperyBg)
        .listRowSeparatorTint(Color.paperyMeta.opacity(0.3))
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                Task { await store.save(id: item.id, url: item.url, title: item.displayTitle) }
            } label: {
                Label(isSaved ? "Saved" : "Save", systemImage: isSaved ? "checkmark" : "plus")
            }
            .tint(Color.paperyInk)
            .disabled(isSaved || isSaving)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                store.dismiss(id: item.id)
            } label: {
                Label("Dismiss", systemImage: "xmark")
            }
        }
    }

    private func saveButton(
        id: Int,
        url: String,
        title: String,
        isSaved: Bool,
        isSaving: Bool
    ) -> some View {
        Button {
            Task { await store.save(id: id, url: url, title: title) }
        } label: {
            Group {
                if isSaving {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Color.paperyMeta)
                } else {
                    Image(systemName: isSaved ? "checkmark" : "plus")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(isSaved ? Color.paperyInk : Color.paperyMeta)
                }
            }
            .frame(width: 36, height: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(isSaved || isSaving)
        .accessibilityLabel(isSaved ? "Saved to Papery" : "Save to Papery")
    }

    @ViewBuilder
    private func itemContextMenu(
        id: Int,
        url rawUrl: String,
        title: String,
        sourceUrl: String?,
        isSaved: Bool,
        isSaving: Bool
    ) -> some View {
        if let url = URL(string: rawUrl) {
            ShareLink(item: url, subject: Text(title)) {
                Label("Share…", systemImage: "square.and.arrow.up")
            }
        } else {
            ShareLink(item: rawUrl) {
                Label("Share…", systemImage: "square.and.arrow.up")
            }
        }
        Button {
            UIPasteboard.general.string = rawUrl
        } label: {
            Label("Copy Link", systemImage: "doc.on.doc")
        }
        if title != rawUrl {
            Button {
                UIPasteboard.general.string = title
            } label: {
                Label("Copy Title", systemImage: "text.quote")
            }
        }
        if let url = URL(string: rawUrl) {
            Button {
                UIApplication.shared.open(url)
            } label: {
                Label("Open in Safari", systemImage: "safari")
            }
        }
        if let sourceUrl, let sUrl = URL(string: sourceUrl), sourceUrl != rawUrl {
            Button {
                openURL(sUrl)
            } label: {
                Label("Open Discussion", systemImage: "bubble.left.and.bubble.right")
            }
        }
        Divider()
        Button {
            Task { await store.save(id: id, url: rawUrl, title: title) }
        } label: {
            Label(isSaved ? "Saved to Papery" : "Save to Papery",
                  systemImage: isSaved ? "checkmark" : "plus")
        }
        .disabled(isSaved || isSaving)
        Button(role: .destructive) {
            store.dismiss(id: id)
        } label: {
            Label("Dismiss", systemImage: "xmark")
        }
    }

    private func loadingRow(_ text: String) -> some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
                .tint(Color.paperyMeta)
            Text(text)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(Color.paperyMeta)
        }
        .padding(.vertical, 8)
        .listRowBackground(Color.paperyBg)
        .listRowSeparator(.hidden)
    }

    private func emptyRow(_ text: String) -> some View {
        Text(text)
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(Color.paperyMeta)
            .padding(.vertical, 8)
            .listRowBackground(Color.paperyBg)
            .listRowSeparator(.hidden)
    }

    private func errorRow(_ message: String, retry: @escaping () -> Void) -> some View {
        HStack {
            Text(message)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(Color.paperyMeta)
                .lineLimit(2)
            Spacer()
            Button("Retry", action: retry)
                .font(.system(.caption, design: .monospaced))
        }
        .padding(.vertical, 8)
        .listRowBackground(Color.paperyBg)
        .listRowSeparator(.hidden)
    }
}
