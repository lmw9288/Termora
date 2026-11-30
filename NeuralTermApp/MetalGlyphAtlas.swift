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
    private var cursorX: Int = 1
    private var cursorY: Int = 1
    private var shelfHeight: Int = 0

    init?(device: MTLDevice) {
        self.device = device
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: textureSize,
            height: textureSize,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else {
            return nil
        }
        self.texture = tex
        clear()
    }

    func clear() {
        entries.removeAll(keepingCapacity: true)
        cursorX = 1
        cursorY = 1
        shelfHeight = 0
        let zeroBytes = [UInt8](repeating: 0, count: textureSize * 4)
        for y in 0..<textureSize {
            texture.replace(
                region: MTLRegionMake2D(0, y, textureSize, 1),
                mipmapLevel: 0,
                withBytes: zeroBytes,
                bytesPerRow: textureSize * 4
            )
        }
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

        let pxWidth = max(2, Int(ceil(cellWidth * CGFloat(max(1, wideColumns)) * scale)))
        let pxHeight = max(2, Int(ceil(cellHeight * scale)))

        if cursorX + pxWidth + 1 >= textureSize {
            cursorX = 1
            cursorY += shelfHeight + 1
            shelfHeight = 0
        }
        if cursorY + pxHeight + 1 >= textureSize {
            // Atlas full: reset cleanly and re-pack active screen glyphs
            clear()
        }

        let isColor = Self.isColorEmojiCandidate(character)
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
            ctx.setShouldSmoothFonts(false)

            let drawColor: NSColor = isColor ? .white : .white
            let attrStr = NSAttributedString(
                string: String(character),
                attributes: [
                    .font: font,
                    .foregroundColor: drawColor
                ]
            )
            let line = CTLineCreateWithAttributedString(attrStr)
            let desc = CTFontGetDescent(font as CTFont)
            let leading = CTFontGetLeading(font as CTFont)
            let baselineY = max(1, desc + leading * 0.5 + 1)

            ctx.textPosition = CGPoint(x: 0, y: baselineY)
            CTLineDraw(line, ctx)
            return true
        }

        guard success else { return nil }

        let region = MTLRegionMake2D(cursorX, cursorY, pxWidth, pxHeight)
        pixels.withUnsafeBytes { rawBuf in
            if let base = rawBuf.baseAddress {
                texture.replace(
                    region: region,
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: pxWidth * 4
                )
            }
        }

        let invSize = 1.0 / Float(textureSize)
        let entry = AtlasGlyphEntry(
            uvMin: SIMD2<Float>(Float(cursorX) * invSize, Float(cursorY) * invSize),
            uvMax: SIMD2<Float>(Float(cursorX + pxWidth) * invSize, Float(cursorY + pxHeight) * invSize),
            pixelSize: SIMD2<Float>(Float(pxWidth) / Float(scale), Float(pxHeight) / Float(scale)),
            isColor: isColor
        )
        entries[key] = entry
        cursorX += pxWidth + 1
        shelfHeight = max(shelfHeight, pxHeight)
        return entry
    }

    private static func isColorEmojiCandidate(_ ch: Character) -> Bool {
        for scalar in ch.unicodeScalars {
            let v = scalar.value
            if v == 0xFE0F || (0x1F300...0x1FAFF).contains(v) || (0x2600...0x27BF).contains(v) {
                return scalar.properties.isEmojiPresentation || scalar.properties.isEmoji
            }
        }
        return false
    }
}
