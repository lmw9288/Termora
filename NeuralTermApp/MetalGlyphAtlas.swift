import AppKit
import CoreText
import Foundation
import Metal
import NeuralTermCore
import simd

struct AtlasGlyphEntry {
    let uvMin: SIMD2<Float>
    let uvMax: SIMD2<Float>
    let pixelSize: SIMD2<Float>
    let isColor: Bool
}

private struct RasterizedGlyph: Sendable {
    let pixels: [UInt8]
    let width: Int
    let height: Int
    let isColor: Bool
}

/// CPU-to-GPU CoreText glyph rasterizer and shelf-packed `rgba8Unorm` texture atlas
/// supporting crisp Retina monospace text, font fallback (CJK/Nerd Font), and color Emoji.
@MainActor
final class MetalGlyphAtlas {
    struct Key: Hashable {
        let character: Character
        let bold: Bool
        let italic: Bool
        let fontSizeTenths: Int
        let scaleTenths: Int
    }

    let device: MTLDevice
    let texture: MTLTexture
    let textureSize: Int = 2048

    private var entries: [Key: AtlasGlyphEntry] = [:]
    private var pendingKeys = Set<Key>()
    private var cursorX: Int = 1
    private var cursorY: Int = 1
    private var shelfHeight: Int = 0
    private var generation: UInt64 = 0
    private let rasterQueue = DispatchQueue(label: "com.neuralterm.glyph-raster", qos: .userInitiated, attributes: .concurrent)
    var onGlyphReady: (() -> Void)?

    init?(device: MTLDevice) {
        self.device = device
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: textureSize,
            height: textureSize,
            mipmapped: false
        )
        // Glyph bitmaps are written by the CPU and sampled by the GPU; the CPU never reads this texture.
        desc.cpuCacheMode = .writeCombined
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else {
            return nil
        }
        self.texture = tex
    }

    func clear() {
        generation &+= 1
        entries.removeAll(keepingCapacity: true)
        pendingKeys.removeAll(keepingCapacity: true)
        cursorX = 1
        cursorY = 1
        shelfHeight = 0
    }

    func entry(
        for character: Character,
        font: NSFont,
        bold: Bool,
        italic: Bool,
        cellWidth: CGFloat,
        cellHeight: CGFloat,
        wideColumns: Int,
        scale: CGFloat
    ) -> AtlasGlyphEntry? {
        let key = Key(
            character: character,
            bold: bold,
            italic: italic,
            fontSizeTenths: Int(round(font.pointSize * 10)),
            scaleTenths: Int(round(scale * 10))
        )
        if let existing = entries[key] {
            return existing
        }
        guard pendingKeys.insert(key).inserted else { return nil }

        let requestGeneration = generation
        let renderedCharacter = TerminalFontSupport.renderableCharacter(for: character, font: font)
        let characterString = String(renderedCharacter)
        let fontName = font.fontName
        let fontSize = font.pointSize
        let columns = max(1, wideColumns)

        rasterQueue.async { [weak self] in
            let raster = Self.rasterize(
                character: characterString,
                fontName: fontName,
                fontSize: fontSize,
                cellWidth: cellWidth,
                cellHeight: cellHeight,
                wideColumns: columns,
                scale: scale
            )

            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == requestGeneration else { return }
                self.pendingKeys.remove(key)
                guard let raster else { return }
                self.insert(
                    raster,
                    for: key,
                    cellWidth: cellWidth,
                    cellHeight: cellHeight,
                    wideColumns: columns,
                    scale: scale
                )
                self.onGlyphReady?()
            }
        }
        return nil
    }

    private func insert(
        _ raster: RasterizedGlyph,
        for key: Key,
        cellWidth: CGFloat,
        cellHeight: CGFloat,
        wideColumns: Int,
        scale: CGFloat
    ) {
        let pxWidth = raster.width
        let pxHeight = raster.height
        if cursorX + pxWidth + 1 >= textureSize {
            cursorX = 1
            cursorY += shelfHeight + 1
            shelfHeight = 0
        }
        if cursorY + pxHeight + 1 >= textureSize {
            clear()
        }

        let originX = cursorX
        let originY = cursorY
        raster.pixels.withUnsafeBytes { rawBuf in
            if let base = rawBuf.baseAddress {
                texture.replace(
                    region: MTLRegionMake2D(originX, originY, pxWidth, pxHeight),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: pxWidth * 4
                )
            }
        }

        let invSize = 1.0 / Float(textureSize)
        entries[key] = AtlasGlyphEntry(
            uvMin: SIMD2<Float>(Float(originX) * invSize, Float(originY) * invSize),
            uvMax: SIMD2<Float>(Float(originX + pxWidth) * invSize, Float(originY + pxHeight) * invSize),
            pixelSize: SIMD2<Float>(Float(cellWidth * CGFloat(max(1, wideColumns))), Float(cellHeight)),
            isColor: raster.isColor
        )
        cursorX += pxWidth + 1
        shelfHeight = max(shelfHeight, pxHeight)
    }

    nonisolated private static func rasterize(
        character: String,
        fontName: String,
        fontSize: CGFloat,
        cellWidth: CGFloat,
        cellHeight: CGFloat,
        wideColumns: Int,
        scale: CGFloat
    ) -> RasterizedGlyph? {
        let font = CTFontCreateWithName(fontName as CFString, fontSize, nil)
        let isColor = isColorEmojiCandidate(Character(character))
        let pxWidth = max(2, Int(ceil(cellWidth * CGFloat(max(1, wideColumns)) * scale)))
        let pxHeight = max(2, Int(ceil(cellHeight * scale)))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: pxWidth * pxHeight * 4)

        let success = pixels.withUnsafeMutableBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: pxWidth,
                    height: pxHeight,
                    bitsPerComponent: 8,
                    bytesPerRow: pxWidth * 4,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return false
            }

            ctx.clear(CGRect(x: 0, y: 0, width: pxWidth, height: pxHeight))
            ctx.scaleBy(x: scale, y: scale)
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.setAllowsFontSmoothing(true)
            ctx.setShouldSmoothFonts(true)
            ctx.setAllowsFontSubpixelPositioning(true)
            ctx.setShouldSubpixelPositionFonts(true)
            ctx.setAllowsFontSubpixelQuantization(false)
            ctx.setShouldSubpixelQuantizeFonts(false)

            guard let white = CGColor(colorSpace: colorSpace, components: [1, 1, 1, 1]) else { return false }
            let attrStr = NSAttributedString(
                string: character,
                attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): white
                ]
            )
            let line = CTLineCreateWithAttributedString(attrStr)
            let desc = CTFontGetDescent(font)
            let leading = CTFontGetLeading(font)
            let baselineY = max(1, desc + leading * 0.5 + 1)

            ctx.textPosition = CGPoint(x: 0, y: baselineY)
            CTLineDraw(line, ctx)
            return true
        }

        guard success else { return nil }
        return RasterizedGlyph(pixels: pixels, width: pxWidth, height: pxHeight, isColor: isColor)
    }

    nonisolated private static func isColorEmojiCandidate(_ ch: Character) -> Bool {
        for scalar in ch.unicodeScalars {
            let v = scalar.value
            if v == 0xFE0F || (0x1F300...0x1FAFF).contains(v) || (0x2600...0x27BF).contains(v) {
                return scalar.properties.isEmojiPresentation || scalar.properties.isEmoji
            }
        }
        return false
    }
}


struct TerminalFontOption: Identifiable, Hashable {
    let familyName: String
    let postScriptName: String

    var id: String { postScriptName }
}

enum TerminalFontSupport {
    static let options: [TerminalFontOption] = {
        let faceNames = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        var facesByFamily: [String: [String]] = [:]
        for faceName in faceNames {
            guard let font = NSFont(name: faceName, size: 13) else { continue }
            let familyName = font.familyName ?? faceName
            facesByFamily[familyName, default: []].append(faceName)
        }

        return facesByFamily.compactMap { familyName, faces in
            guard let face = faces.min(by: { faceRank($0) < faceRank($1) }) else { return nil }
            return TerminalFontOption(familyName: familyName, postScriptName: face)
        }.sorted { lhs, rhs in
            let lhsNerd = lhs.familyName.localizedCaseInsensitiveContains("nerd font")
            let rhsNerd = rhs.familyName.localizedCaseInsensitiveContains("nerd font")
            if lhsNerd != rhsNerd { return lhsNerd }
            return lhs.familyName.localizedStandardCompare(rhs.familyName) == .orderedAscending
        }
    }()

    static let defaultFontName: String = {
        options.first(where: { $0.familyName.localizedCaseInsensitiveContains("nerd font") })?.postScriptName
            ?? options.first(where: { $0.familyName.localizedCaseInsensitiveContains("sf mono") })?.postScriptName
            ?? options.first(where: { $0.familyName.localizedCaseInsensitiveContains("menlo") })?.postScriptName
            ?? "SFMono-Regular"
    }()

    static func renderableCharacter(for character: Character, font: NSFont) -> Character {
        let scalars = Array(character.unicodeScalars)
        guard scalars.count == 1,
              let fallback = powerlineFallbacks[scalars[0].value] else {
            return character
        }

        var codeUnit = UniChar(scalars[0].value)
        var glyph: CGGlyph = 0
        if CTFontGetGlyphsForCharacters(font as CTFont, &codeUnit, &glyph, 1), glyph != 0 {
            return character
        }
        return fallback
    }

    private static let powerlineFallbacks: [UInt32: Character] = [
        0xE0A0: "⎇",
        0xE0A1: "⎇",
        0xE0A2: "◆",
        0xE0A3: "◇",
        0xE0B0: "▶",
        0xE0B1: "│",
        0xE0B2: "◀",
        0xE0B3: "│",
    ]

    private static func faceRank(_ name: String) -> Int {
        let lowercased = name.lowercased()
        if lowercased.contains("regular") { return 0 }
        if lowercased.contains("book") { return 1 }
        if lowercased.contains("medium") { return 2 }
        if ["bold", "italic", "light", "thin", "black", "semibold", "extrabold"].contains(where: lowercased.contains) {
            return 8
        }
        return 4
    }
}
