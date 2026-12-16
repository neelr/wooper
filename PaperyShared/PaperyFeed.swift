import Foundation

/// Source/content kind filter for the Papery firehose (`/api/ingest`).
enum FirehoseKind: String, CaseIterable, Identifiable {
    case all
    case article
    case arxiv
    case github
    case twitter

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "All"
        case .article: return "Articles"
        case .arxiv: return "arXiv"
        case .github: return "GitHub"
        case .twitter: return "Twitter"
        }
    }

    var queryValue: String? {
        self == .all ? nil : rawValue
    }
}

enum FirehoseSort: String, CaseIterable, Identifiable {
    case recent
    case score
    case mentions

    var id: String { rawValue }

    var label: String {
        switch self {
        case .recent: return "Recent"
        case .score: return "Top Score"
        case .mentions: return "Most Mentioned"
        }
    }
}

/// Curated item returned by `GET /api/recommendations`.
struct RecommendedItem: Identifiable, Codable, Hashable {
    let rank: Int
    let id: Int
    let url: String
    let canonicalUrl: String
    let kind: String
    let site: String?
    let title: String
    let author: String?
    let snippet: String?
    let source: String
    let sourceUrl: String?
    let publishedAt: Double?
    let firstSeenAt: Double
    let mentionCount: Int
    let topic: String?
    let why: String?
    let inspiredBy: String?
    let score: Double?

    enum CodingKeys: String, CodingKey {
        case rank, id, url, kind, site, title, author, snippet, source, topic, why, score
        case canonicalUrl = "canonical_url"
        case sourceUrl = "source_url"
        case publishedAt = "published_at"
        case firstSeenAt = "first_seen_at"
        case mentionCount = "mention_count"
        case inspiredBy = "inspired_by"
    }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? url : trimmed
    }

    var sourceLabel: String {
        PaperyFeedFormatting.provenanceLabel(source)
    }

    var siteLabel: String {
        if let site, !site.isEmpty { return site }
        return kind
    }

    var relativeDateString: String {
        PaperyFeedFormatting.relativeAgo(publishedAt: publishedAt, fallbackMs: firstSeenAt)
    }
}

/// Raw firehose item returned by `GET /api/ingest`.
struct FirehoseItem: Identifiable, Codable, Hashable {
    let id: Int
    let canonicalUrl: String
    let url: String
    let kind: String
    let site: String?
    let title: String?
    let author: String?
    let text: String?
    let source: String
    let publishedAt: Double?
    let firstSeenAt: Double
    let lastSeenAt: Double
    let mentionCount: Int
    let status: String
    let score: Double?

    enum CodingKeys: String, CodingKey {
        case id, url, kind, site, title, author, text, source, status, score
        case canonicalUrl = "canonical_url"
        case publishedAt = "published_at"
        case firstSeenAt = "first_seen_at"
        case lastSeenAt = "last_seen_at"
        case mentionCount = "mention_count"
    }

    var displayTitle: String {
        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return url
    }

    var sourceLabel: String {
        PaperyFeedFormatting.provenanceLabel(source)
    }

    var siteLabel: String {
        if let site, !site.isEmpty { return site }
        return kind
    }

    var cleanSnippet: String? {
        guard let text else { return nil }
        let collapsed = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        if collapsed.count <= 220 { return collapsed }
        return String(collapsed.prefix(219)) + "…"
    }

    var relativeDateString: String {
        PaperyFeedFormatting.relativeAgo(publishedAt: publishedAt, fallbackMs: lastSeenAt)
    }
}

enum PaperyFeedFormatting {
    static func provenanceLabel(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.contains("eleuther") { return "eleuther" }
        if lower == "blogs" { return "blog" }
        return lower
    }

    static func relativeAgo(publishedAt: Double?, fallbackMs: Double, now: Date = Date()) -> String {
        let ms = publishedAt ?? fallbackMs
        guard ms > 0 else { return "" }

        // Match papery web UI: date-only midnight-UTC timestamps display as "today" / "Nd ago".
        if let publishedAt, publishedAt.truncatingRemainder(dividingBy: 86_400_000) == 0 {
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
            let pubDate = Date(timeIntervalSince1970: publishedAt / 1000)
            let pubDay = utc.startOfDay(for: pubDate)
            let localComps = Calendar.current.dateComponents([.year, .month, .day], from: now)
            if let localAsUTC = utc.date(from: localComps) {
                let diffDays = max(0, Int(round(localAsUTC.timeIntervalSince(pubDay) / 86_400)))
                return diffDays == 0 ? "today" : "\(diffDays)d ago"
            }
        }

        let seconds = max(0, Int(now.timeIntervalSince1970 - (ms / 1000)))
        if seconds < 60 { return "just now" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h ago" }
        let days = hours / 24
        if days < 30 { return "\(days)d ago" }
        let months = days / 30
        if months < 12 { return "\(months)mo ago" }
        return "\(months / 12)y ago"
    }
}
