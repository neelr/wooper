import CoreImage
import ImageIO
import UniformTypeIdentifiers

struct FilmPreview {
    let draft: FilmDraft
    let original: CGImage
    let developed: CGImage
    let thumbnails: [FilmLook: CGImage]
}

/// Keeps the untouched source and a tiny recipe. Nothing is flattened until
/// export, and a failed import cannot replace the previous working draft.
actor FilmEngine {
    private let root: URL
    private let renderer: FilmRenderer
    private var cachedID: UUID?
    private var cachedImage: CIImage?
    private let manager = FileManager.default

    init(root: URL? = nil, bundle: Bundle = .main) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Film", isDirectory: true)
        renderer = FilmRenderer(bundle: bundle)
    }

    func restore() throws -> FilmPreview? {
        let url = root.appendingPathComponent("draft.json")
        guard manager.fileExists(atPath: url.path) else { return nil }
        let draft = try JSONDecoder().decode(FilmDraft.self, from: Data(contentsOf: url))
        return try prepare(draft)
    }

    func importPhoto(at source: URL) throws -> FilmPreview {
        let accessing = source.startAccessingSecurityScopedResource()
        defer { if accessing { source.stopAccessingSecurityScopedResource() } }
        let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 else { throw FilmError.unreadable }
        guard size <= 300_000_000 else { throw FilmError.tooLarge }
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let id = UUID()
        let draft = FilmDraft(id: id, filename: id.uuidString + "." + source.pathExtension, recipe: FilmRecipe())
        let destination = try sourceURL(draft)
        try manager.copyItem(at: source, to: destination)
        do {
            let preview = try prepare(draft)
            try Task.checkCancellation()
            try persist(draft)
            // Only files that this engine created are removed after committing.
            for old in try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            where old.lastPathComponent != draft.filename && UUID(uuidString: old.deletingPathExtension().lastPathComponent) != nil {
                try? manager.removeItem(at: old)
            }
            return preview
        } catch {
            try? manager.removeItem(at: destination)
            throw error
        }
    }

    func update(_ draft: FilmDraft) throws -> CGImage {
        try Task.checkCancellation()
        try persist(draft)
        let input = try previewImage(draft)
        let image = try renderer.image(renderer.develop(input, recipe: draft.recipe))
        try Task.checkCancellation()
        return image
    }

    func persist(_ draft: FilmDraft) throws {
        _ = try sourceURL(draft)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(draft).write(to: root.appendingPathComponent("draft.json"), options: .atomic)
    }

    func export(_ draft: FilmDraft) throws -> URL {
        try Task.checkCancellation()
        let source = try sourceURL(draft)
        let input = try renderer.decode(source)
        let output = try renderer.image(renderer.develop(input, recipe: draft.recipe))
        let file = manager.temporaryDirectory.appendingPathComponent("papery-film-\(UUID().uuidString).jpg")
        guard let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw FilmError.export
        }
        var metadata: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.96,
                                       kCGImagePropertyOrientation: 1]
        // Carry capture date/camera exposure through, but never retain stale
        // orientation, dimensions, embedded thumbnails or RAW maker notes.
        if let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
           let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            let keys = [kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifDateTimeDigitized,
                        kCGImagePropertyExifExposureTime, kCGImagePropertyExifFNumber,
                        kCGImagePropertyExifISOSpeedRatings, kCGImagePropertyExifFocalLength]
            metadata[kCGImagePropertyExifDictionary] = exif.filter { keys.contains($0.key) }
        }
        CGImageDestinationAddImage(destination, output, metadata as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? manager.removeItem(at: file)
            throw FilmError.export
        }
        return file
    }

    private func prepare(_ draft: FilmDraft) throws -> FilmPreview {
        let input = try previewImage(draft)
        let original = try renderer.image(input)
        let developed = try renderer.image(renderer.develop(input, recipe: draft.recipe))
        let scale = min(1, 240 / max(input.extent.width, input.extent.height))
        let small = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        var thumbnails: [FilmLook: CGImage] = [:]
        for look in FilmLook.allCases {
            try Task.checkCancellation()
            let recipe = FilmRecipe.starting(look)
            thumbnails[look] = try renderer.image(renderer.develop(small, recipe: recipe))
        }
        return FilmPreview(draft: draft, original: original, developed: developed, thumbnails: thumbnails)
    }

    private func previewImage(_ draft: FilmDraft) throws -> CIImage {
        if cachedID == draft.id, let image = cachedImage { return image }
        let decoded = try renderer.decode(sourceURL(draft), maxDimension: 2000)
        // Materialize once: moving a slider must not re-decode the RAW file.
        guard let buffer = renderer.context.createCGImage(decoded, from: decoded.extent, format: .RGBAh,
                colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!) else { throw FilmError.render }
        let image = CIImage(cgImage: buffer)
        cachedID = draft.id
        cachedImage = image
        return image
    }

    private func sourceURL(_ draft: FilmDraft) throws -> URL {
        guard draft.filename == (draft.filename as NSString).lastPathComponent,
              draft.filename.hasPrefix(draft.id.uuidString + ".") else { throw FilmError.unreadable }
        return root.appendingPathComponent(draft.filename)
    }
}
