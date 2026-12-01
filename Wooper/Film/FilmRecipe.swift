import Foundation

enum FilmLook: String, CaseIterable, Codable, Identifiable, Sendable {
    case everyday, nature, night
    var id: String { rawValue }
    var title: String {
        switch self {
        case .everyday: return "astia 100f"
        case .nature: return "velvia 50"
        case .night: return "superia 800"
        }
    }
    var caption: String {
        switch self {
        case .everyday: return "everyday · soft color & skin"
        case .nature: return "nature · vivid greens & skies"
        case .night: return "night · contrast & cool color"
        }
    }
}

struct FilmRecipe: Codable, Equatable, Sendable {
    var look: FilmLook = .everyday
    var amount: Double = 1
    var light: Double = 0
    var warmth: Double = 0
    var grain: Double = 0
    var glow: Double = 0

    static func starting(_ look: FilmLook) -> Self {
        var recipe = Self()
        recipe.look = look
        return recipe
    }

    var bounded: Self {
        var copy = self
        func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double {
            value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : 0
        }
        copy.amount = clamp(amount, 0...1)
        copy.light = clamp(light, -2...2)
        copy.warmth = clamp(warmth, -1...1)
        copy.grain = clamp(grain, 0...1)
        copy.glow = clamp(glow, 0...1)
        return copy
    }
}

struct FilmDraft: Codable, Sendable {
    var id: UUID
    var filename: String
    var recipe: FilmRecipe
}

enum FilmError: LocalizedError {
    case unreadable, tooLarge, render, missingLook, export, permission
    var errorDescription: String? {
        switch self {
        case .unreadable: return "This photo couldn’t be opened. Try a JPEG, HEIC, PNG, TIFF, or a supported RAW file."
        case .tooLarge: return "This photo is too large to edit on the phone. Try one under 100 megapixels and 300 MB."
        case .render: return "The photo couldn’t be developed. Your original is safe; try opening it again."
        case .missingLook: return "The film profiles are missing. Please reinstall this version of Papery."
        case .export: return "The photo couldn’t be saved. Please try again."
        case .permission: return "Allow Papery to add photos in Settings to save a copy."
        }
    }
}
