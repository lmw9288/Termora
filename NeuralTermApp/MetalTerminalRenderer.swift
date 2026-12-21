import AppKit
import Metal
import MetalKit
import NeuralTermCore
import simd

struct TerminalQuadInstance {
    var origin: SIMD2<Float>
    var size: SIMD2<Float>
    var uvMin: SIMD2<Float>
    var uvMax: SIMD2<Float>
    var color: SIMD4<Float>
    /// 0 = solid rect, 1 = monochrome tinted glyph, 2 = full-color emoji glyph
    var mode: UInt32
    var padding: SIMD3<UInt32> = .zero
}

struct TerminalUniforms {
    var viewportSize: SIMD2<Float>
}

/// High-frame-rate GPU renderer using Metal instanced quads + CoreText Glyph Atlas.
@MainActor
final class MetalTerminalRenderer {
    private struct ColorPalette {
        let theme: TerminalTheme
        let foreground: SIMD4<Float>
        let background: SIMD4<Float>
        private let ansi256: [SIMD4<Float>]

        init(theme: TerminalTheme) {
            self.theme = theme
            foreground = Self.metalColor(theme.foreground)
            background = Self.metalColor(theme.background)
            ansi256 = (0...255).map { index in
                let rgba = TerminalColor.ansi256(UInt8(index)).resolveRGBA(isForeground: true, theme: theme)
                return Self.metalColor(rgba)
            }
        }

        func color(for terminalColor: TerminalColor) -> SIMD4<Float> {
            switch terminalColor {
            case .defaultForeground:
                return foreground
            case .defaultBackground:
                return background
            case .ansi16(let index):
                return ansi256[Int(index) & 0x0F]
            case .ansi256(let index):
                return ansi256[Int(index)]
            case .rgb(let red, let green, let blue):
                return SIMD4<Float>(
                    Float(red) / 255,
                    Float(green) / 255,
                    Float(blue) / 255,
                    1
                )
            }
        }

        private static func metalColor(_ rgba: TerminalColor.RGBA) -> SIMD4<Float> {
            SIMD4<Float>(Float(rgba.r), Float(rgba.g), Float(rgba.b), 1)
        }
    }

    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let pipelineState: MTLRenderPipelineState
    let atlas: MetalGlyphAtlas

    private var instances: [TerminalQuadInstance] = []
    private var instanceBuffer: MTLBuffer?
    private var instanceBufferCapacity: Int = 0
    private var colorPalette: ColorPalette?

    init?(device: MTLDevice) {
        guard let queue = device.makeCommandQueue(),
              let atlas = MetalGlyphAtlas(device: device) else {
            return nil
        }

        let mslSource = """
        #include <metal_stdlib>
        using namespace metal;

        struct QuadInstance {
            float2 origin;
            float2 size;
            float2 uvMin;
            float2 uvMax;
            float4 color;
            uint mode;
            uint3 _pad;
        };

        struct Uniforms {
            float2 viewportSize;
        };

        struct VertexOut {
            float4 position [[position]];
            float2 uv;
            float4 color;
            uint mode;
        };

        vertex VertexOut terminal_vertex(
            uint vertexID [[vertex_id]],
            uint instanceID [[instance_id]],
            constant QuadInstance *instances [[buffer(0)]],
            constant Uniforms &uniforms [[buffer(1)]]
        ) {
            constexpr float2 corners[6] = {
                float2(0.0, 0.0),
                float2(1.0, 0.0),
                float2(0.0, 1.0),
                float2(1.0, 0.0),
                float2(1.0, 1.0),
                float2(0.0, 1.0)
            };

            QuadInstance inst = instances[instanceID];
            float2 corner = corners[vertexID];
            float2 pixelPos = inst.origin + corner * inst.size;

            float2 ndc;
            ndc.x = (pixelPos.x / uniforms.viewportSize.x) * 2.0 - 1.0;
            ndc.y = 1.0 - (pixelPos.y / uniforms.viewportSize.y) * 2.0;

            VertexOut out;
            out.position = float4(ndc, 0.0, 1.0);
            out.uv = mix(inst.uvMin, inst.uvMax, corner);
            out.color = inst.color;
            out.mode = inst.mode;
            return out;
        }

        fragment float4 terminal_fragment(
            VertexOut in [[stage_in]],
            texture2d<float> atlasTex [[texture(0)]]
        ) {
            if (in.mode == 0) {
                return in.color;
            }
            constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
            float4 sample = atlasTex.sample(s, in.uv);
            if (in.mode == 2) {
                return sample * in.color.a;
            }
            return float4(in.color.rgb, in.color.a * sample.a);
        }
        """

        do {
            let library = try device.makeLibrary(source: mslSource, options: nil)
            guard let vertFn = library.makeFunction(name: "terminal_vertex"),
                  let fragFn = library.makeFunction(name: "terminal_fragment") else {
                return nil
            }
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vertFn
            desc.fragmentFunction = fragFn
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            desc.colorAttachments[0].isBlendingEnabled = true
            desc.colorAttachments[0].rgbBlendOperation = .add
            desc.colorAttachments[0].alphaBlendOperation = .add
            desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
            desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            desc.colorAttachments[0].sourceAlphaBlendFactor = .one
            desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

            self.device = device
            self.commandQueue = queue
            self.atlas = atlas
            self.pipelineState = try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            return nil
        }
    }

    func render(
        into view: MTKView,
        snapshot snap: TerminalSnapshot,
        theme: TerminalTheme,
        windowOpacity: Double,
        cellWidth: CGFloat,
        cellHeight: CGFloat,
        paddingX: CGFloat,
        paddingY: CGFloat,
        baseFont: NSFont,
        boldFont: NSFont,
        italicFont: NSFont,
        isFocused: Bool,
        markedText: String,
        searchHighlights: TerminalSearchHighlightIndex,
        selection: TerminalSelectionIndex,
    ) {
        guard let drawable = view.currentDrawable,
              let rpd = view.currentRenderPassDescriptor else {
            return
        }

        let palette: ColorPalette
        if let cachedPalette = colorPalette, cachedPalette.theme == theme {
            palette = cachedPalette
        } else {
            let updatedPalette = ColorPalette(theme: theme)
            colorPalette = updatedPalette
            palette = updatedPalette
        }

        let bg = theme.background
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].clearColor = MTLClearColor(
            red: bg.r * windowOpacity,
            green: bg.g * windowOpacity,
            blue: bg.b * windowOpacity,
            alpha: windowOpacity
        )

        let scale = view.window?.backingScaleFactor ?? 2.0
        let viewportW = Float(max(1, view.bounds.width))
        let viewportH = Float(max(1, view.bounds.height))

        // Paint the terminal surface itself with the opaque theme background so
        // transparent clear color and explicit cell backgrounds blend the same way.
        instances.append(TerminalQuadInstance(
            origin: .zero,
            size: SIMD2(viewportW, viewportH),
            uvMin: .zero,
            uvMax: .zero,
            color: SIMD4(Float(bg.r), Float(bg.g), Float(bg.b), 1.0),
            mode: 0
        ))

        instances.removeAll(keepingCapacity: true)

        let visibleStartTotalRow = snap.isAlternateScreen
            ? 0
            : max(0, (snap.scrollbackCount + snap.rows) - snap.rows - snap.scrollOffset)

        // Pass 1: Backgrounds, selection & search highlights
        for (r, rowCells) in snap.visibleRows.enumerated() {
            let y = Float(paddingY + CGFloat(r) * cellHeight)
            let absoluteRow = visibleStartTotalRow + r
            let rowMatchRange = searchHighlights.matchRange(for: absoluteRow)
            let selectedColumns = selection.columns(for: absoluteRow, columnCount: rowCells.count)
            for (c, cell) in rowCells.enumerated() {
                if cell.width == 0 { continue }
                let spanCols = Float(max(1, Int(cell.width)))
                let x = Float(paddingX + CGFloat(c) * cellWidth)
                let w = spanCols * Float(cellWidth)
                let h = Float(cellHeight)

                if selectedColumns?.contains(c) == true {
                    let sel = theme.selection
                    instances.append(TerminalQuadInstance(
                        origin: SIMD2(x, y),
                        size: SIMD2(w, h),
                        uvMin: .zero,
                        uvMax: .zero,
                        color: SIMD4(Float(sel.r), Float(sel.g), Float(sel.b), Float(sel.a)),
                        mode: 0
                    ))
                } else if let rowMatchRange,
                          let matchIndex = searchHighlights.matchIndex(at: c, in: rowMatchRange) {
                    let hl = searchHighlights.metalColor(forMatchIndex: matchIndex)
                    instances.append(TerminalQuadInstance(
                        origin: SIMD2(x, y),
                        size: SIMD2(w, h),
                        uvMin: .zero,
                        uvMax: .zero,
                        color: hl,
                        mode: 0
                    ))
                } else {
                    let isInverse = cell.attributes.contains(.inverse)
                    let effectiveBG = isInverse ? cell.fg : cell.bg
                    if effectiveBG != .defaultBackground || isInverse {
                        instances.append(TerminalQuadInstance(
                            origin: SIMD2(x, y),
                            size: SIMD2(w, h),
                            uvMin: .zero,
                            uvMax: .zero,
                            color: palette.color(for: effectiveBG),
                            mode: 0
                        ))
                    }
                }
            }
        }

        // Cursor quad
        if snap.scrollOffset == 0 && snap.cursorVisible {
            let cx = Float(paddingX + CGFloat(snap.cursor.col) * cellWidth)
            let cy = Float(paddingY + CGFloat(snap.cursor.row) * cellHeight)
            let cw = Float(cellWidth)
            let ch = Float(cellHeight)
            let cur = theme.cursor
            let col = SIMD4<Float>(Float(cur.r), Float(cur.g), Float(cur.b), isFocused ? 0.82 : 0.30)

            switch snap.cursorStyle {
            case .block:
                instances.append(TerminalQuadInstance(origin: SIMD2(cx, cy), size: SIMD2(cw, ch), uvMin: .zero, uvMax: .zero, color: col, mode: 0))
            case .underline:
                instances.append(TerminalQuadInstance(origin: SIMD2(cx, cy + ch - 2.5), size: SIMD2(cw, 2.5), uvMin: .zero, uvMax: .zero, color: col, mode: 0))
            case .bar:
                instances.append(TerminalQuadInstance(origin: SIMD2(cx, cy + 1), size: SIMD2(2.0, ch - 2), uvMin: .zero, uvMax: .zero, color: col, mode: 0))
            }
        }

        // Pass 2: Glyphs & Underline/Strikethrough
        for (r, rowCells) in snap.visibleRows.enumerated() {
            let y = Float(paddingY + CGFloat(r) * cellHeight)
            for (c, cell) in rowCells.enumerated() {
                if cell.width == 0 { continue }
                let hasDecor = cell.attributes.contains(.underline) || cell.attributes.contains(.strikethrough)
                if cell.character == " " && !hasDecor { continue }

                let isInverse = cell.attributes.contains(.inverse)
                let effectiveFG = isInverse ? cell.bg : cell.fg
                let color = palette.color(for: effectiveFG)
                let alpha: Float = cell.attributes.contains(.dim) ? 0.55 : 1.0
                let fgColor = SIMD4<Float>(color.x, color.y, color.z, alpha)

                let x = Float(paddingX + CGFloat(c) * cellWidth)
                let wideCols = max(1, Int(cell.width))

                if cell.character != " " {
                    let isBold = cell.attributes.contains(.bold)
                    let isItalic = cell.attributes.contains(.italic)
                    let font = isBold ? boldFont : (isItalic ? italicFont : baseFont)

                    if let entry = atlas.entry(
                        for: cell.character,
                        font: font,
                        bold: isBold,
                        italic: isItalic,
                        cellWidth: cellWidth,
                        cellHeight: cellHeight,
                        wideColumns: wideCols,
                        scale: scale
                    ) {
                        instances.append(TerminalQuadInstance(
                            origin: SIMD2(x, y),
                            size: entry.pixelSize,
                            uvMin: entry.uvMin,
                            uvMax: entry.uvMax,
                            color: fgColor,
                            mode: entry.isColor ? 2 : 1
                        ))
                    }
                }

                if cell.attributes.contains(.underline) {
                    instances.append(TerminalQuadInstance(
                        origin: SIMD2(x, y + Float(cellHeight) - 2),
                        size: SIMD2(Float(wideCols) * Float(cellWidth), 1.2),
                        uvMin: .zero,
                        uvMax: .zero,
                        color: fgColor,
                        mode: 0
                    ))
                }
                if cell.attributes.contains(.strikethrough) {
                    instances.append(TerminalQuadInstance(
                        origin: SIMD2(x, y + Float(cellHeight) * 0.5),
                        size: SIMD2(Float(wideCols) * Float(cellWidth), 1.2),
                        uvMin: .zero,
                        uvMax: .zero,
                        color: fgColor,
                        mode: 0
                    ))
                }
            }
        }

        // Optional IME marked text overlay quads
        if !markedText.isEmpty {
            let cx = Float(paddingX + CGFloat(snap.cursor.col) * cellWidth)
            let cy = Float(paddingY + CGFloat(snap.cursor.row) * cellHeight)
            var offsetCols = 0
            for ch in markedText {
                let wCols = max(1, TerminalEmulator.displayWidth(of: ch))
                let x = cx + Float(offsetCols) * Float(cellWidth)
                let boxW = Float(wCols) * Float(cellWidth)
                instances.append(TerminalQuadInstance(
                    origin: SIMD2(x, cy),
                    size: SIMD2(boxW, Float(cellHeight)),
                    uvMin: .zero,
                    uvMax: .zero,
                    color: SIMD4(0.16, 0.22, 0.34, 0.95),
                    mode: 0
                ))
                if let entry = atlas.entry(
                    for: ch,
                    font: baseFont,
                    bold: false,
                    italic: false,
                    cellWidth: cellWidth,
                    cellHeight: cellHeight,
                    wideColumns: wCols,
                    scale: scale
                ) {
                    instances.append(TerminalQuadInstance(
                        origin: SIMD2(x, cy),
                        size: entry.pixelSize,
                        uvMin: entry.uvMin,
                        uvMax: entry.uvMax,
                        color: SIMD4(1, 1, 1, 1),
                        mode: entry.isColor ? 2 : 1
                    ))
                }
                instances.append(TerminalQuadInstance(
                    origin: SIMD2(x, cy + Float(cellHeight) - 1.5),
                    size: SIMD2(boxW, 1.5),
                    uvMin: .zero,
                    uvMax: .zero,
                    color: SIMD4(0.45, 0.75, 1.0, 1.0),
                    mode: 0
                ))
                offsetCols += wCols
            }
        }

        // Scrollback thumb indicator on right edge when scrollback buffer has lines
        if !snap.isAlternateScreen && snap.scrollbackCount > 0 {
            let totalRows = Float(snap.scrollbackCount + snap.rows)
            let thumbH = max(24.0, viewportH * (Float(snap.rows) / totalRows))
            let maxScroll = max(1, snap.scrollbackCount)
            let fraction = 1.0 - Float(snap.scrollOffset) / Float(maxScroll)
            let thumbY = fraction * max(0, viewportH - thumbH)
            let thumbColor: SIMD4<Float> = snap.scrollOffset > 0
                ? SIMD4(0.35, 0.65, 1.0, 0.72)
                : SIMD4(theme.isDark ? 1.0 : 0.0, theme.isDark ? 1.0 : 0.0, theme.isDark ? 1.0 : 0.0, 0.22)
            instances.append(TerminalQuadInstance(
                origin: SIMD2(max(0, viewportW - 6), thumbY),
                size: SIMD2(3.5, thumbH),
                uvMin: .zero,
                uvMax: .zero,
                color: thumbColor,
                mode: 0
            ))
        }

        guard let cmdBuffer = commandQueue.makeCommandBuffer(),
              let encoder = cmdBuffer.makeRenderCommandEncoder(descriptor: rpd) else {
            return
        }

        if !instances.isEmpty {
            ensureInstanceBuffer(count: instances.count)
            if let buf = instanceBuffer {
                instances.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        memcpy(buf.contents(), base, raw.count)
                    }
                }
                var uniforms = TerminalUniforms(viewportSize: SIMD2(viewportW, viewportH))
                encoder.setRenderPipelineState(pipelineState)
                encoder.setVertexBuffer(buf, offset: 0, index: 0)
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<TerminalUniforms>.stride, index: 1)
                encoder.setFragmentTexture(atlas.texture, index: 0)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: instances.count)
            }
        }

        encoder.endEncoding()
        cmdBuffer.present(drawable)
        cmdBuffer.commit()
    }

    private func ensureInstanceBuffer(count: Int) {
        let requiredBytes = count * MemoryLayout<TerminalQuadInstance>.stride
        if instanceBuffer == nil || instanceBufferCapacity < requiredBytes {
            let newCap = max(requiredBytes, 4096 * MemoryLayout<TerminalQuadInstance>.stride)
            // Instance data is streamed from the CPU to the GPU and never read back by the CPU.
            instanceBuffer = device.makeBuffer(
                length: newCap,
                options: [.storageModeShared, .cpuCacheModeWriteCombined]
            )
            instanceBufferCapacity = newCap
        }
    }
}
