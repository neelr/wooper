import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main struct FilmTests {
    static func require(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else { fatalError(message) }
    }

    static func pixels(_ image: CGImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(data: &bytes, width: image.width, height: image.height,
                                bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return bytes
    }

    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let bundle = Bundle(path: root.appendingPathComponent("Looks.bundle").path)!
        let renderer = FilmRenderer(bundle: bundle)
        let rect = CGRect(x: 0, y: 0, width: 640, height: 400)
        var chart = CIImage(color: CIColor(red: 0.45, green: 0.45, blue: 0.45)).cropped(to: rect)
        for (index, color) in [CIColor(red: 0.9, green: 0.15, blue: 0.1),
                               CIColor(red: 0.1, green: 0.7, blue: 0.25),
                               CIColor(red: 0.12, green: 0.2, blue: 0.95),
                               CIColor(red: 0.97, green: 0.97, blue: 0.97)].enumerated() {
            let patch = CIImage(color: color).cropped(to: CGRect(x: index * 160, y: 200, width: 160, height: 200))
            chart = patch.composited(over: chart)
        }
        let original = try renderer.image(chart)
        let before = pixels(original)
        var identity = FilmRecipe()
        identity.amount = 0; identity.grain = 0; identity.glow = 0
        let unchanged = pixels(try renderer.image(renderer.develop(chart, recipe: identity)))
        require(zip(before, unchanged).allSatisfy { abs(Int($0) - Int($1)) <= 2 }, "Zero-strength rendering must preserve the photo")
        for look in FilmLook.allCases {
            var recipe = FilmRecipe.starting(look)
            recipe.grain = 0; recipe.glow = 0
            let clean = pixels(try renderer.image(renderer.develop(chart, recipe: recipe)))
            require(clean != before, "Each look must apply a real color transform")
            recipe.glow = 1
            let glow = pixels(try renderer.image(renderer.develop(chart, recipe: recipe)))
            for i in stride(from: 0, to: glow.count, by: 4) {
                require(glow[i + 3] == 255, "Glow must preserve opaque alpha")
                require(Int(glow[i]) + 2 >= Int(clean[i]), "Glow must not darken the image")
            }
            recipe = .starting(look)
            recipe.grain = 0.22
            recipe.glow = 0.18
            let developed = pixels(try renderer.image(renderer.develop(chart, recipe: recipe)))
            let delta = zip(clean, developed).map { abs(Int($0) - Int($1)) }.reduce(0, +) / developed.count
            require(delta < 12, "Default texture must be subtle, not destructive")
        }
        print("PASS: neutral rendering, three color profiles, subtle grain and alpha-safe glow")

        // A camera-rotated photo must remain correctly oriented at full export.
        let source = root.appendingPathComponent("camera.jpg")
        let destination = CGImageDestinationCreateWithURL(source as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, original, [kCGImagePropertyOrientation: 6,
                                                         kCGImageDestinationLossyCompressionQuality: 1] as CFDictionary)
        require(CGImageDestinationFinalize(destination), "Create test fixture")
        let sourceBytes = try Data(contentsOf: source)
        let store = root.appendingPathComponent("draft")
        let engine = FilmEngine(root: store, bundle: bundle)
        let imported = try await engine.importPhoto(at: source)
        require(imported.original.width == 400 && imported.original.height == 640, "Import respects EXIF orientation")
        var draft = imported.draft
        draft.recipe = .starting(.night)
        draft.recipe.light = 0.4
        _ = try await engine.update(draft)
        let reopened = try await FilmEngine(root: store, bundle: bundle).restore()!
        require(reopened.draft.recipe == draft.recipe, "Reopening must retain the edited recipe")
        let invalid = root.appendingPathComponent("invalid.jpg")
        try Data("not a photo".utf8).write(to: invalid)
        do { _ = try await engine.importPhoto(at: invalid); fatalError("Invalid import must fail") }
        catch { }
        let retained = try await FilmEngine(root: store, bundle: bundle).restore()!
        require(retained.draft.id == draft.id, "Failed import must preserve the working draft")
        let output = try await engine.export(draft)
        defer { try? FileManager.default.removeItem(at: output) }
        let outputSource = CGImageSourceCreateWithURL(output as CFURL, nil)!
        let exported = CGImageSourceCreateImageAtIndex(outputSource, 0, nil)!
        require(exported.width == 400 && exported.height == 640, "Export must retain full oriented resolution")
        let preserved = try Data(contentsOf: source)
        require(preserved == sourceBytes, "Original bytes must remain untouched")
        print("PASS: import, EXIF rotation, draft restore, failed-import recovery and full-resolution export")
    }
}
