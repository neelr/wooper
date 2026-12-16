import Foundation
import PencilKit
import UIKit

/// One infinite whiteboard. The drawing itself lives in its own file so the
/// index stays tiny and the list can load without decoding every board.
struct SketchBoard: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    var created = Date()
    var modified = Date()
    var strokeCount = 0
    /// Where the viewport was left, in canvas content coordinates.
    var center: CGPoint?
    var zoom: CGFloat = 1
}

@MainActor @Observable
final class SketchStore {
    private(set) var boards: [SketchBoard] = []
    /// Bumped whenever a thumbnail is rewritten so rows reload their image.
    private(set) var thumbnailRevision: [UUID: Int] = [:]

    let directory: URL
    @ObservationIgnored private var thumbnails: [UUID: UIImage] = [:]

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sketches", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? JSONDecoder().decode([SketchBoard].self, from: data) {
            boards = decoded.sorted { $0.modified > $1.modified }
        }
    }

    private var indexURL: URL { directory.appendingPathComponent("index.json") }
    private func drawingURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).drawing") }
    private func thumbnailURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).png") }

    func board(_ id: UUID) -> SketchBoard? { boards.first { $0.id == id } }

    @discardableResult
    func create(title: String = "") -> SketchBoard {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let board = SketchBoard(title: trimmed.isEmpty ? nextUntitledName() : trimmed)
        boards.insert(board, at: 0)
        persistIndex()
        return board
    }

    func rename(_ id: UUID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = boards.firstIndex(where: { $0.id == id }) else { return }
        boards[i].title = trimmed
        persistIndex()
    }

    func duplicate(_ id: UUID) {
        guard let source = board(id) else { return }
        var copy = source
        copy.id = UUID()
        copy.title = "\(source.title) copy"
        copy.created = Date()
        copy.modified = Date()
        try? FileManager.default.copyItem(at: drawingURL(source.id), to: drawingURL(copy.id))
        try? FileManager.default.copyItem(at: thumbnailURL(source.id), to: thumbnailURL(copy.id))
        boards.insert(copy, at: 0)
        persistIndex()
    }

    func delete(_ id: UUID) {
        boards.removeAll { $0.id == id }
        thumbnails[id] = nil
        try? FileManager.default.removeItem(at: drawingURL(id))
        try? FileManager.default.removeItem(at: thumbnailURL(id))
        persistIndex()
    }

    func loadDrawing(_ id: UUID) -> PKDrawing {
        guard let data = try? Data(contentsOf: drawingURL(id)),
              let drawing = try? PKDrawing(data: data) else { return PKDrawing() }
        return drawing
    }

    /// Persist the drawing and viewport. `touch` is false for viewport-only
    /// saves so panning around doesn't reorder the list.
    func save(_ id: UUID, drawing: PKDrawing?, center: CGPoint, zoom: CGFloat) {
        guard let i = boards.firstIndex(where: { $0.id == id }) else { return }
        boards[i].center = center
        boards[i].zoom = zoom
        if let drawing {
            try? drawing.dataRepresentation().write(to: drawingURL(id), options: .atomic)
            boards[i].strokeCount = drawing.strokes.count
            boards[i].modified = Date()
            writeThumbnail(for: id, drawing: drawing)
            let board = boards.remove(at: i)
            boards.insert(board, at: 0)
        }
        persistIndex()
    }

    /// Renders a board to a one-page PDF (paper, dots, then the ink) in the
    /// temporary directory, named after the board.
    func exportPDF(_ id: UUID) -> URL? {
        guard let board = board(id) else { return nil }
        let drawing = loadDrawing(id)
        let margin: CGFloat = 48
        let ink = drawing.strokes.isEmpty ? CGRect(x: 0, y: 0, width: 612, height: 792) : drawing.bounds
        let content = ink.insetBy(dx: -margin, dy: -margin)
        let page = CGRect(origin: .zero, size: content.size)
        let safeName = board.title.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safeName.isEmpty ? "sketch" : safeName).pdf")
        // Raster the ink at up to 3x, capped so huge boards stay reasonable.
        let scale = min(3, 9000 / max(content.width, content.height))
        var image: UIImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = drawing.image(from: content, scale: scale)
        }
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: board.title]
        let renderer = UIGraphicsPDFRenderer(bounds: page, format: format)
        do {
            try renderer.writePDF(to: url) { context in
                context.beginPage()
                let cg = context.cgContext
                cg.setFillColor(UIColor(red: 0.992, green: 0.992, blue: 0.988, alpha: 1).cgColor)
                cg.fill(page)
                // Dots on the same 24pt world grid as the canvas.
                cg.setFillColor(UIColor(white: 0.6, alpha: 0.45).cgColor)
                let step: CGFloat = 24
                var y = (content.minY / step).rounded(.up) * step
                while y < content.maxY {
                    var x = (content.minX / step).rounded(.up) * step
                    while x < content.maxX {
                        cg.fillEllipse(in: CGRect(x: x - content.minX - 1, y: y - content.minY - 1, width: 2, height: 2))
                        x += step
                    }
                    y += step
                }
                image?.draw(in: page)
            }
            return url
        } catch {
            return nil
        }
    }

    func thumbnail(_ id: UUID) -> UIImage? {
        if let cached = thumbnails[id] { return cached }
        guard let image = UIImage(contentsOfFile: thumbnailURL(id).path) else { return nil }
        thumbnails[id] = image
        return image
    }

    private func writeThumbnail(for id: UUID, drawing: PKDrawing) {
        guard !drawing.strokes.isEmpty else {
            thumbnails[id] = nil
            try? FileManager.default.removeItem(at: thumbnailURL(id))
            thumbnailRevision[id, default: 0] += 1
            return
        }
        // Square-ish crop around the ink with a little margin, rendered in
        // light mode so ink colours stay as drawn.
        var rect = drawing.bounds.insetBy(dx: -24, dy: -24)
        let side = max(rect.width, rect.height * 1.4)
        rect = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2.8, width: side, height: side / 1.4)
        let scale = min(2, 360 / max(side, 1))
        var image: UIImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = drawing.image(from: rect, scale: scale)
        }
        guard let image, let png = image.pngData() else { return }
        try? png.write(to: thumbnailURL(id), options: .atomic)
        thumbnails[id] = image
        thumbnailRevision[id, default: 0] += 1
    }

    private func nextUntitledName() -> String {
        let names = Set(boards.map(\.title))
        if !names.contains("untitled") { return "untitled" }
        var n = 2
        while names.contains("untitled \(n)") { n += 1 }
        return "untitled \(n)"
    }

    private func persistIndex() {
        guard let data = try? JSONEncoder().encode(boards) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }
}
