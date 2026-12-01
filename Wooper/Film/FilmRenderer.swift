import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import UniformTypeIdentifiers

/// Owned by FilmEngine's serial actor. Preview and export use exactly the same
/// color graph; only the decode size and spatial effects' scale differ.
final class FilmRenderer {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CIContext(options: [.cacheIntermediates: false,
                                     .workingFormat: CIFormat.RGBAh])
    private var cubes: [FilmLook: Data] = [:]
    private let bundle: Bundle

    init(bundle: Bundle = .main) { self.bundle = bundle }

    func decode(_ url: URL, maxDimension: CGFloat? = nil) throws -> CIImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw FilmError.unreadable }
        let type = CGImageSourceGetType(source).map { $0 as String }.flatMap(UTType.init)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let w = properties[kCGImagePropertyPixelWidth] as? Double ?? 0
        let h = properties[kCGImagePropertyPixelHeight] as? Double ?? 0
        guard w > 0, h > 0 else { throw FilmError.unreadable }
        guard w * h <= 100_000_000 else { throw FilmError.tooLarge }

        let image: CIImage
        if type?.conforms(to: .rawImage) == true || url.pathExtension.lowercased() == "dng" {
            guard let raw = CIRAWFilter(imageURL: url) else { throw FilmError.unreadable }
            // Retain the camera white balance and highlight recovery. Reduce the
            // default local/global punch before applying our own film response.
            raw.boostAmount = 0.35
            if raw.isLocalToneMapSupported { raw.localToneMapAmount = 0 }
            raw.extendedDynamicRangeAmount = 0
            if let maxDimension { raw.scaleFactor = Float(min(1, maxDimension / max(w, h))) }
            guard let output = raw.outputImage else { throw FilmError.unreadable }
            image = output
        } else if let maxDimension {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(maxDimension),
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw FilmError.unreadable
            }
            image = CIImage(cgImage: cg)
        } else {
            guard let output = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else {
                throw FilmError.unreadable
            }
            image = output
        }
        guard !image.extent.isInfinite, !image.extent.isEmpty else { throw FilmError.unreadable }
        return image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }

    func develop(_ source: CIImage, recipe rawRecipe: FilmRecipe) throws -> CIImage {
        let recipe = rawRecipe.bounded
        let extent = source.extent
        var base = source.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: recipe.light])
        if recipe.warmth != 0 {
            base = base.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: 6500 + recipe.warmth * 1800, y: 0)
            ])
        }
        let cube = CIFilter.colorCubeWithColorSpace()
        cube.inputImage = base
        cube.colorSpace = colorSpace
        cube.cubeDimension = 33
        cube.cubeData = try colorCube(recipe.look)
        guard let colored = cube.outputImage else { throw FilmError.render }
        let dissolve = CIFilter.dissolveTransition()
        dissolve.inputImage = base
        dissolve.targetImage = colored
        dissolve.time = Float(recipe.amount)
        var output = dissolve.outputImage ?? colored

        if recipe.glow > 0 {
            let threshold = recipe.look == .night ? 0.62 : 0.72
            let scale = 1 / (1 - threshold)
            let luma = CIVector(x: 0.2126 * scale, y: 0.7152 * scale, z: 0.0722 * scale, w: 0)
            // A saturated red/blue stage light can be bright in one channel
            // while having low luminance. Include those lights in the night glow.
            let glowSource = recipe.look == .night ? base.applyingFilter("CIMaximumComponent") : base
            var highlights = glowSource.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": luma, "inputGVector": luma, "inputBVector": luma,
                "inputBiasVector": CIVector(x: -threshold * scale, y: -threshold * scale, z: -threshold * scale, w: 0)
            ]).applyingFilter("CIColorClamp")
            highlights = highlights.clampedToExtent().applyingGaussianBlur(sigma: max(extent.width, extent.height) * 0.004).cropped(to: extent)
            let amount = recipe.glow * 0.24
            highlights = highlights.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: amount, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: amount * 0.38, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: amount * 0.14, w: 0)
            ])
            // Screen leaves black mask areas untouched and preserves alpha.
            // Additive compositing would also add the masks' alpha channels.
            output = highlights.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: output])
        }
        if recipe.grain > 0 {
            let random = CIFilter.randomGenerator().outputImage!
            let scale = max(extent.width, extent.height) / 2200
            let amount = recipe.grain * 0.18
            let v = CIVector(x: amount / 3, y: amount / 3, z: amount / 3, w: 0)
            let noise = random.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .cropped(to: extent).applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": v, "inputGVector": v, "inputBVector": v,
                    "inputBiasVector": CIVector(x: 0.5 - amount / 2, y: 0.5 - amount / 2, z: 0.5 - amount / 2, w: 0)
                ])
            output = noise.applyingFilter("CIOverlayBlendMode", parameters: [kCIInputBackgroundImageKey: output])
        }
        return output.cropped(to: extent)
    }

    func image(_ image: CIImage) throws -> CGImage {
        guard let cg = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: colorSpace) else {
            throw FilmError.render
        }
        return cg
    }

    private func colorCube(_ look: FilmLook) throws -> Data {
        if let data = cubes[look] { return data }
        guard let url = bundle.url(forResource: look.rawValue, withExtension: "film-lut"),
              let data = try? Data(contentsOf: url), data.count == 33 * 33 * 33 * 4 * 4 else { throw FilmError.missingLook }
        cubes[look] = data
        return data
    }
}
