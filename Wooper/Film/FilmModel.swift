import CoreTransferable
import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct FilmImport: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("film-import-\(UUID().uuidString)")
                .appendingPathExtension(received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: url)
            return Self(url: url)
        }
    }
}

@MainActor @Observable
final class FilmModel {
    var draft: FilmDraft?
    var original: UIImage?
    var preview: UIImage?
    var thumbnails: [FilmLook: UIImage] = [:]
    var recipe = FilmRecipe()
    var importing = false
    var rendering = false
    var saving = false
    var saved = false
    var error: String?
    var needsPhotoPermission = false
    @ObservationIgnored private let engine: FilmEngine
    @ObservationIgnored private var renderTask: Task<Void, Never>?
    @ObservationIgnored private var didLoad = false

    init(engine: FilmEngine = FilmEngine()) { self.engine = engine }
    var busy: Bool { importing || saving }

    func restore() async {
        guard !didLoad else { return }
        didLoad = true
        importing = true
        defer { importing = false }
        do { if let result = try await engine.restore() { accept(result) } }
        catch { self.error = error.localizedDescription }
    }

    func importItem(_ item: PhotosPickerItem) async {
        guard !busy else { return }
        beginImport()
        defer { importing = false }
        do {
            guard let file = try await item.loadTransferable(type: FilmImport.self) else { throw FilmError.unreadable }
            defer { try? FileManager.default.removeItem(at: file.url) }
            accept(try await engine.importPhoto(at: file.url))
        } catch { self.error = error.localizedDescription }
    }

    func importFile(_ url: URL) async {
        guard !busy else { return }
        beginImport()
        defer { importing = false }
        do { accept(try await engine.importPhoto(at: url)) }
        catch { self.error = error.localizedDescription }
    }

    func changed() {
        guard var current = draft, !importing else { return }
        saved = false
        error = nil
        current.recipe = recipe.bounded
        draft = current
        renderTask?.cancel()
        rendering = true
        renderTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(70))
                let image = try await engine.update(current)
                try Task.checkCancellation()
                guard draft?.id == current.id, recipe.bounded == current.recipe else { return }
                preview = UIImage(cgImage: image)
                rendering = false
            } catch is CancellationError { }
            catch { self.error = error.localizedDescription; rendering = false }
        }
    }

    func save() async {
        guard let draft, !busy else { return }
        saving = true
        error = nil
        needsPhotoPermission = false
        defer { saving = false }
        do {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                needsPhotoPermission = true
                throw FilmError.permission
            }
            // Snapshot the actual slider values, even if preview debounce is pending.
            var snapshot = draft
            snapshot.recipe = recipe.bounded
            let url = try await engine.export(snapshot)
            defer { try? FileManager.default.removeItem(at: url) }
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, fileURL: url, options: nil)
            }
            saved = true
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch { self.error = error.localizedDescription }
    }

    func flush() async {
        guard var draft, !importing else { return }
        draft.recipe = recipe.bounded
        do { try await engine.persist(draft) }
        catch { self.error = error.localizedDescription }
    }

    private func beginImport() {
        renderTask?.cancel()
        rendering = false
        importing = true
        error = nil
        saved = false
        needsPhotoPermission = false
    }

    private func accept(_ result: FilmPreview) {
        draft = result.draft
        recipe = result.draft.recipe
        original = UIImage(cgImage: result.original)
        preview = UIImage(cgImage: result.developed)
        thumbnails = result.thumbnails.mapValues { UIImage(cgImage: $0) }
    }
}
