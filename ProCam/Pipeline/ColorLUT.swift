import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// A 3D colour lookup table in Core Image's colour-cube layout: RGBA float32 entries with red
/// changing fastest, then green, then blue. That is also the order of a .cube file.
struct ColorLUT: Sendable, Equatable {
    let id: String
    let name: String
    let dimension: Int
    let data: Data

    /// Applies the look in sRGB, the space .cube files are authored in.
    func apply(to image: CIImage) -> CIImage {
        let filter = CIFilter.colorCubeWithColorSpace()
        filter.inputImage = image
        filter.cubeDimension = Float(dimension)
        filter.cubeData = data
        if let space = CGColorSpace(name: CGColorSpace.sRGB) {
            filter.colorSpace = space
        }
        return filter.outputImage ?? image
    }

    // MARK: - .cube parsing

    enum ParseError: LocalizedError, Equatable {
        case missingSize
        case badSize
        case oneDimensional
        case wrongCount(expected: Int, found: Int)
        case badLine(Int)

        var errorDescription: String? {
            switch self {
            case .missingSize: return "The file has no LUT_3D_SIZE line."
            case .badSize: return "The LUT size isn't supported (2 to 65 points per axis)."
            case .oneDimensional: return "1D LUTs aren't supported. Export a 3D .cube."
            case let .wrongCount(expected, found): return "Expected \(expected) colour entries, found \(found)."
            case .badLine(let line): return "Line \(line) can't be read."
            }
        }
    }

    /// Parses an Adobe/Resolve .cube file. DOMAIN lines are accepted and ignored: input is
    /// assumed to be 0…1, as it is in almost every look file.
    static func parseCube(_ text: String, id: String, name: String) throws -> ColorLUT {
        var size = 0
        var values: [Float] = []
        var entries = 0
        var lineNumber = 0
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            lineNumber += 1
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let first = parts.first else { continue }
            let keyword = first.uppercased()
            if keyword == "LUT_3D_SIZE" {
                guard parts.count >= 2, let parsed = Int(parts[1]), (2...65).contains(parsed) else { throw ParseError.badSize }
                size = parsed
                values.reserveCapacity(parsed * parsed * parsed * 4)
                continue
            }
            if keyword == "LUT_1D_SIZE" { throw ParseError.oneDimensional }
            guard let r = Float(first) else { continue }   // TITLE, DOMAIN_MIN and other keywords
            guard parts.count >= 3, let g = Float(parts[1]), let b = Float(parts[2]) else {
                throw ParseError.badLine(lineNumber)
            }
            values.append(contentsOf: [r, g, b, 1])
            entries += 1
        }
        guard size > 0 else { throw ParseError.missingSize }
        let expected = size * size * size
        guard entries == expected else { throw ParseError.wrongCount(expected: expected, found: entries) }
        let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
        return ColorLUT(id: id, name: name, dimension: size, data: data)
    }

    // MARK: - Generated looks

    /// Builds a LUT from a colour transform on 0…1 sRGB values.
    static func generated(id: String, name: String, dimension: Int = 25,
                          _ transform: (Float, Float, Float) -> (Float, Float, Float)) -> ColorLUT {
        var values: [Float] = []
        values.reserveCapacity(dimension * dimension * dimension * 4)
        let maxIndex = Float(dimension - 1)
        for b in 0..<dimension {
            for g in 0..<dimension {
                for r in 0..<dimension {
                    let out = transform(Float(r) / maxIndex, Float(g) / maxIndex, Float(b) / maxIndex)
                    values.append(contentsOf: [clamp01(out.0), clamp01(out.1), clamp01(out.2), 1])
                }
            }
        }
        let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
        return ColorLUT(id: id, name: name, dimension: dimension, data: data)
    }

    static func clamp01(_ value: Float) -> Float { min(1, max(0, value)) }

    /// Gentle S-curve around middle gray.
    static func sCurve(_ value: Float, strength: Float) -> Float {
        let x = clamp01(value)
        let curved = x * x * (3 - 2 * x)
        return x + (curved - x) * strength
    }
}

/// The looks offered in the app: three built in, plus any .cube files the user imported.
enum LUTLibrary {
    static let builtInPrefix = "builtin:"
    static let filePrefix = "file:"

    static let builtInLooks: [(id: String, name: String)] = [
        ("builtin:warm", "Warm Film"),
        ("builtin:fade", "Cool Fade"),
        ("builtin:mono", "Mono")
    ]

    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("LUTs", isDirectory: true)
    }

    /// Imported looks, sorted by name.
    static func importedLooks() -> [(id: String, name: String)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension.lowercased() == "cube" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .map { (filePrefix + $0, $0) }
    }

    static func allLooks() -> [(id: String, name: String)] {
        builtInLooks + importedLooks()
    }

    static func displayName(_ id: String) -> String {
        if let builtIn = builtInLooks.first(where: { $0.id == id }) { return builtIn.name }
        if id.hasPrefix(filePrefix) { return String(id.dropFirst(filePrefix.count)) }
        return id
    }

    /// Validates and copies a picked .cube file into the library. Returns the new look's id.
    static func importCube(from url: URL) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let text = try String(contentsOf: url, encoding: .utf8)
        let name = url.deletingPathExtension().lastPathComponent
        let id = filePrefix + name
        _ = try ColorLUT.parseCube(text, id: id, name: name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(name).appendingPathExtension("cube")
        try? FileManager.default.removeItem(at: destination)
        try text.write(to: destination, atomically: true, encoding: .utf8)
        LUTCache.shared.remove(id)
        return id
    }

    static func delete(_ id: String) {
        guard id.hasPrefix(filePrefix) else { return }
        let name = String(id.dropFirst(filePrefix.count))
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(name).appendingPathExtension("cube"))
        LUTCache.shared.remove(id)
    }

    static func load(_ id: String) -> ColorLUT? {
        if let cached = LUTCache.shared.get(id) { return cached }
        let lut: ColorLUT?
        switch id {
        case "builtin:warm":
            lut = ColorLUT.generated(id: id, name: "Warm Film") { r, g, b in
                let lift: Float = 0.03
                return (ColorLUT.sCurve(r * 1.03 + lift, strength: 0.35),
                        ColorLUT.sCurve(g + lift * 0.8, strength: 0.3),
                        ColorLUT.sCurve(b * 0.9 + lift, strength: 0.25))
            }
        case "builtin:fade":
            lut = ColorLUT.generated(id: id, name: "Cool Fade") { r, g, b in
                let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                let mix: Float = 0.2
                func fade(_ v: Float) -> Float { 0.07 + 0.88 * (v + (luma - v) * mix) }
                return (fade(r) * 0.97, fade(g), fade(b) * 1.04 + 0.01)
            }
        case "builtin:mono":
            lut = ColorLUT.generated(id: id, name: "Mono") { r, g, b in
                let luma = ColorLUT.sCurve(0.25 * r + 0.65 * g + 0.10 * b, strength: 0.45)
                return (luma, luma, luma)
            }
        default:
            guard id.hasPrefix(filePrefix) else { return nil }
            let name = String(id.dropFirst(filePrefix.count))
            let url = directory.appendingPathComponent(name).appendingPathExtension("cube")
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            do {
                lut = try ColorLUT.parseCube(text, id: id, name: name)
            } catch {
                Log.app.error("LUT \(name) can't be loaded: \(error.localizedDescription)")
                lut = nil
            }
        }
        if let lut { LUTCache.shared.set(lut) }
        return lut
    }
}

/// Parsed LUTs, shared by the preview and the capture pipeline.
final class LUTCache: @unchecked Sendable {
    static let shared = LUTCache()

    private let lock = NSLock()
    private var luts: [String: ColorLUT] = [:]

    func get(_ id: String) -> ColorLUT? {
        lock.lock()
        defer { lock.unlock() }
        return luts[id]
    }

    func set(_ lut: ColorLUT) {
        lock.lock()
        luts[lut.id] = lut
        lock.unlock()
    }

    func remove(_ id: String) {
        lock.lock()
        luts[id] = nil
        lock.unlock()
    }
}
