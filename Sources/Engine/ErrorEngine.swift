import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import AppKit

struct ErrorRenderResult: Sendable {
    let outputURL: URL
    let outputWidth: Int
    let outputHeight: Int
    let outputSizeBytes: Int64
    let seed: UInt64
    let kind: ErrorKind
    let intensity: ErrorIntensity

    var seedHex: String {
        String(format: "#%04X", UInt16(truncatingIfNeeded: seed))
    }
}

enum ErrorGunFailure: LocalizedError {
    case unreadableImage(String)
    case renderFailed(String)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .unreadableImage(let name): "Não foi possível ler «\(name)»."
        case .renderFailed(let name):    "Falhou o processamento de erro em «\(name)»."
        case .writeFailed(let name):     "Não foi possível gravar o ficheiro de saída para «\(name)»."
        }
    }
}

/// Motor nativo de corrupção artística fotográfica.
/// Erro 01 (`Tile Fault` v2): corrupção verdadeiramente imprevisível de pipeline ISP/HEIF:
/// - 100% na paleta e matéria fotográfica real da própria imagem (zero cores neon, zero ondas sintéticas).
/// - Nunca poupa sempre o centro: sorteia entre 4 arquiteturas distintas de falha (faixa periférica,
///   corte central / díptico partido, constelação de ilhas + saltos de memória DMA, ou pilar assimétrico).
/// - Mistura *smears* horizontais, verticais ou cruzados, desfoque fotográfico real e tiles acetinados
///   alinhados a uma grelha variável de hardware (8, 12, 16 ou 24 colunas).
enum ErrorEngine {
    static let maxWorkingSide = 2200

    static func inspectImage(at url: URL) -> (width: Int, height: Int, bytes: Int64, preview: NSImage?) {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return (0, 0, bytes, nil)
        }
        var width = 0, height = 0
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            let rw = (props[kCGImagePropertyPixelWidth] as? Int) ?? 0
            let rh = (props[kCGImagePropertyPixelHeight] as? Int) ?? 0
            let orient = (props[kCGImagePropertyOrientation] as? Int) ?? 1
            (width, height) = (5...8).contains(orient) ? (rh, rw) : (rw, rh)
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 640,
            kCGImageSourceShouldCacheImmediately: true
        ]
        let preview: NSImage?
        if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
            preview = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        } else {
            preview = nil
        }
        return (width, height, bytes, preview)
    }

    static func apply(
        sourceURL: URL,
        kind: ErrorKind,
        intensity: ErrorIntensity,
        seed: UInt64,
        outputDirectory: URL,
        nameSuffix: String? = nil
    ) throws -> ErrorRenderResult {
        guard let src = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
            throw ErrorGunFailure.unreadableImage(sourceURL.lastPathComponent)
        }
        let info = inspectImage(at: sourceURL)
        let longest = max(info.width, info.height)
        let decodeMax = longest > 0 ? min(longest, maxWorkingSide) : maxWorkingSide

        let decodeOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: decodeMax,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(src, 0, decodeOpts as CFDictionary) else {
            throw ErrorGunFailure.unreadableImage(sourceURL.lastPathComponent)
        }

        let mutated: CGImage
        switch kind {
        case .tileFault:
            mutated = try renderTileFault(source: decoded, intensity: intensity, seed: seed)
        case .dualMerge:
            mutated = try renderTileFault(source: decoded, intensity: intensity, seed: seed)
        }

        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let suffix = nameSuffix ?? "_err"
        let baseName = sourceURL.deletingPathExtension().lastPathComponent + suffix
        let destURL = uniqueJPEGURL(baseName: baseName, in: outputDirectory)

        guard let dest = CGImageDestinationCreateWithURL(destURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ErrorGunFailure.writeFailed(sourceURL.lastPathComponent)
        }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.92]
        CGImageDestinationAddImage(dest, mutated, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw ErrorGunFailure.writeFailed(sourceURL.lastPathComponent)
        }

        let outBytes = (try? destURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        return ErrorRenderResult(
            outputURL: destURL,
            outputWidth: mutated.width,
            outputHeight: mutated.height,
            outputSizeBytes: outBytes,
            seed: seed,
            kind: kind,
            intensity: intensity
        )
    }

    // MARK: - Erro 01: Tile Fault Aleatório (4 Arquiteturas + Smears Multidirecionais + Saltos de Memória)

    private enum FaultLayout: Int, CaseIterable {
        case peripheralBand   // Sobrevive uma faixa aleatória (esquerda, direita, topo ou base — centro corroído!)
        case splitCenter      // O próprio centro é partido ao meio por uma falha; sobrevivem 2–3 faixas separadas
        case scatteredIslands // Sem bloco dominante: 5–10 ilhas e tiras intactas + saltos de ponteiro DMA
        case asymmetricPillar // Pilar assimétrico em qualquer zona horizontal/vertical (não centrado)
    }

    static func renderTileFault(source: CGImage, intensity: ErrorIntensity, seed: UInt64) throws -> CGImage {
        let w = source.width
        let h = source.height
        guard w >= 32, h >= 32 else { throw ErrorGunFailure.renderFailed("imagem demasiado pequena") }

        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var srcPixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let srcCtx = CGContext(
            data: &srcPixels,
            width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ErrorGunFailure.renderFailed("buffer")
        }
        srcCtx.setFillColor(CGColor(colorSpace: cs, components: [1, 1, 1, 1])!)
        srcCtx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        srcCtx.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))

        var rng = SeededRNG(seed: seed)

        // Grelha de hardware variável por seed (8, 12, 16 ou 24 divisões — dá escala monumental ou micro-cirúrgica)
        let gridChoices = [8, 12, 16, 20, 24]
        let gridDiv = gridChoices[rng.int(0...(gridChoices.count - 1))]
        let gridX = max(12, w / gridDiv)
        let gridY = max(12, h / gridDiv)
        func snapX(_ v: Int) -> Int { max(0, min(w, ((v + gridX / 2) / gridX) * gridX)) }
        func snapY(_ v: Int) -> Int { max(0, min(h, ((v + gridY / 2) / gridY) * gridY)) }

        func sampleAverage(x0: Int, y0: Int, x1: Int, y1: Int) -> (r: Double, g: Double, b: Double) {
            let ax = max(0, min(w - 1, x0)), bx = max(ax + 1, min(w, x1))
            let ay = max(0, min(h - 1, y0)), by = max(ay + 1, min(h, y1))
            let stepX = max(1, (bx - ax) / 14)
            let stepY = max(1, (by - ay) / 14)
            var sr = 0.0, sg = 0.0, sb = 0.0, cnt = 0.0
            var y = ay
            while y < by {
                var x = ax
                while x < bx {
                    let i = (y * w + x) * 4
                    sr += Double(srcPixels[i]); sg += Double(srcPixels[i + 1]); sb += Double(srcPixels[i + 2])
                    cnt += 1.0
                    x += stepX
                }
                y += stepY
            }
            return cnt > 0 ? (sr / cnt, sg / cnt, sb / cnt) : (210, 208, 198)
        }

        let globalTone = extractPhotoTones(pixels: srcPixels, width: w, height: h)
        let rowProfile = buildSmoothedRowProfile(pixels: srcPixels, width: w, height: h, radius: max(6, h / rng.int(34...62)))
        let colProfile = buildSmoothedColProfile(pixels: srcPixels, width: w, height: h, radius: max(6, w / rng.int(34...62)))
        let blurredPixels = makeBlurredPixels(
            from: source, width: w, height: h,
            radius: Double(min(w, h)) * rng.range(0.024, 0.052),
            colorSpace: cs
        )

        var out = [UInt8](repeating: 255, count: w * h * 4)

        // ------------------------------------------------------------------
        // CAMADA 1: Campo base aleatório (smear horizontal, smear vertical, ou cruzado em quadrantes!)
        // ------------------------------------------------------------------
        let smearMode = rng.int(0...2) // 0 = horizontal, 1 = vertical, 2 = cruzado por costura aleatória
        let splitLineX = snapX(Int(Double(w) * rng.range(0.22, 0.78)))
        let splitLineY = snapY(Int(Double(h) * rng.range(0.22, 0.78)))
        let seamRowA = buildSeamRowProfile(pixels: srcPixels, width: w, height: h, seamX: snapX(Int(Double(w) * rng.range(0.10, 0.90))), radius: max(5, h / 50))
        let seamColA = buildSeamColProfile(pixels: srcPixels, width: w, height: h, seamY: snapY(Int(Double(h) * rng.range(0.10, 0.90))), radius: max(5, w / 50))
        let bgLift = rng.range(0.14, 0.34)

        for y in 0..<h {
            let hCol = blendRGB(blendRGB(seamRowA[y], rowProfile[y], t: 0.45), globalTone.light, t: bgLift)
            for x in 0..<w {
                let vCol = blendRGB(blendRGB(seamColA[x], colProfile[x], t: 0.45), globalTone.light, t: bgLift)
                let c: (r: Double, g: Double, b: Double)
                switch smearMode {
                case 0: c = hCol
                case 1: c = vCol
                default:
                    c = ((x < splitLineX) != (y < splitLineY)) ? hCol : vCol
                }
                let i = (y * w + x) * 4
                out[i]     = clampByte(c.r)
                out[i + 1] = clampByte(c.g)
                out[i + 2] = clampByte(c.b)
                out[i + 3] = 255
            }
        }

        // ------------------------------------------------------------------
        // CAMADA 2: Zonas de matéria fotográfica real fortemente desfocada (1 a 3 regiões aleatórias)
        // ------------------------------------------------------------------
        if let blurredPixels {
            let blurZones = rng.int(1...3)
            for _ in 0..<blurZones {
                let bx = snapX(Int(Double(w) * rng.range(0.0, 0.65)))
                let by = snapY(Int(Double(h) * rng.range(0.0, 0.65)))
                let bw = max(gridX * 3, snapX(Int(Double(w) * rng.range(0.24, 0.65))))
                let bh = max(gridY * 3, snapY(Int(Double(h) * rng.range(0.24, 0.75))))
                let mixAmt = rng.range(0.50, 0.86)
                let lift = rng.range(0.06, 0.22)
                for y in by..<min(h, by + bh) {
                    for x in bx..<min(w, bx + bw) {
                        let i = (y * w + x) * 4
                        let br = Double(blurredPixels[i])     * (1.0 - lift) + globalTone.light.r * lift
                        let bg = Double(blurredPixels[i + 1]) * (1.0 - lift) + globalTone.light.g * lift
                        let bb = Double(blurredPixels[i + 2]) * (1.0 - lift) + globalTone.light.b * lift
                        out[i]     = clampByte(Double(out[i])     * (1.0 - mixAmt) + br * mixAmt)
                        out[i + 1] = clampByte(Double(out[i + 1]) * (1.0 - mixAmt) + bg * mixAmt)
                        out[i + 2] = clampByte(Double(out[i + 2]) * (1.0 - mixAmt) + bb * mixAmt)
                    }
                }
            }
        }

        // ------------------------------------------------------------------
        // CAMADA 3: Faixas secundárias de *smear* 1D (horizontais e verticais misturadas)
        // ------------------------------------------------------------------
        let extraSmears = intensity == .subtle ? rng.int(2...3) : (intensity == .fault ? rng.int(3...5) : rng.int(4...7))
        for _ in 0..<extraSmears {
            let vertical = rng.chance(0.5)
            let sx = snapX(Int(Double(w) * rng.range(0.0, 0.78)))
            let sy = snapY(Int(Double(h) * rng.range(0.0, 0.78)))
            let sw = max(gridX, snapX(Int(Double(w) * (vertical ? rng.range(0.06, 0.22) : rng.range(0.28, 0.80)))))
            let sh = max(gridY, snapY(Int(Double(h) * (vertical ? rng.range(0.30, 0.85) : rng.range(0.06, 0.22)))))
            let anchorX = max(0, min(w - 1, sx + rng.int(0...max(0, min(sw, w - sx) - 1))))
            let anchorY = max(0, min(h - 1, sy + rng.int(0...max(0, min(sh, h - sy) - 1))))

            for y in sy..<min(h, sy + sh) {
                for x in sx..<min(w, sx + sw) {
                    let refI = vertical ? (anchorY * w + x) * 4 : (y * w + anchorX) * 4
                    let sr = Double(srcPixels[refI]), sg = Double(srcPixels[refI + 1]), sb = Double(srcPixels[refI + 2])
                    let c = blendRGB((sr, sg, sb), globalTone.light, t: 0.24)
                    let i = (y * w + x) * 4
                    out[i]     = clampByte(Double(out[i])     * 0.22 + c.r * 0.78)
                    out[i + 1] = clampByte(Double(out[i + 1]) * 0.22 + c.g * 0.78)
                    out[i + 2] = clampByte(Double(out[i + 2]) * 0.22 + c.b * 0.78)
                }
            }
        }

        // ------------------------------------------------------------------
        // CAMADA 4: Arquitetura Aleatória de Sobrevivência da Foto Original
        // (já NÃO poupa sempre o centro!)
        // ------------------------------------------------------------------
        let layout = FaultLayout(rawValue: rng.int(0...(FaultLayout.allCases.count - 1))) ?? .scatteredIslands
        let surviveScale: Double = switch intensity {
        case .subtle:   1.30
        case .fault:    1.00
        case .collapse: 0.68
        }

        switch layout {
        case .peripheralBand:
            // Uma grande faixa encostada a uma das 4 margens aleatórias (esquerda, direita, topo ou base)
            let edge = rng.int(0...3)
            switch edge {
            case 0: // Margem esquerda
                let bw = min(w, max(gridX * 3, snapX(Int(Double(w) * rng.range(0.24, 0.44) * surviveScale))))
                let by = snapY(Int(Double(h) * rng.range(0.0, 0.22)))
                let bh = min(h - by, snapY(Int(Double(h) * rng.range(0.58, 0.92))))
                copyRect(from: srcPixels, to: &out, width: w, height: h, srcX: 0, srcY: by, dstX: 0, dstY: by, rw: bw, rh: bh)
            case 1: // Margem direita
                let bw = min(w, max(gridX * 3, snapX(Int(Double(w) * rng.range(0.24, 0.44) * surviveScale))))
                let bx = max(0, w - bw)
                let by = snapY(Int(Double(h) * rng.range(0.0, 0.25)))
                let bh = min(h - by, snapY(Int(Double(h) * rng.range(0.55, 0.92))))
                copyRect(from: srcPixels, to: &out, width: w, height: h, srcX: bx, srcY: by, dstX: bx, dstY: by, rw: bw, rh: bh)
            case 2: // Faixa superior horizontal (centro e base completamente dissolvidos!)
                let bh = min(h, max(gridY * 3, snapY(Int(Double(h) * rng.range(0.24, 0.42) * surviveScale))))
                let bx = snapX(Int(Double(w) * rng.range(0.0, 0.20)))
                let bw = min(w - bx, snapX(Int(Double(w) * rng.range(0.62, 0.96))))
                copyRect(from: srcPixels, to: &out, width: w, height: h, srcX: bx, srcY: 0, dstX: bx, dstY: 0, rw: bw, rh: bh)
            default: // Faixa inferior horizontal
                let bh = min(h, max(gridY * 3, snapY(Int(Double(h) * rng.range(0.24, 0.42) * surviveScale))))
                let by = max(0, h - bh)
                let bx = snapX(Int(Double(w) * rng.range(0.0, 0.22)))
                let bw = min(w - bx, snapX(Int(Double(w) * rng.range(0.58, 0.95))))
                copyRect(from: srcPixels, to: &out, width: w, height: h, srcX: bx, srcY: by, dstX: bx, dstY: by, rw: bw, rh: bh)
            }

        case .splitCenter:
            // O centro é rasgado por uma lacuna de falha; sobrevivem 2 ou 3 faixas separadas (verticais ou horizontais!)
            let verticalStrips = rng.chance(0.55)
            let stripCount = rng.int(2...3)
            for s in 0..<stripCount {
                if verticalStrips {
                    let sw = max(gridX * 2, snapX(Int(Double(w) * rng.range(0.11, 0.22) * surviveScale)))
                    let zoneStart = Double(s) / Double(stripCount)
                    let zoneEnd = Double(s + 1) / Double(stripCount)
                    let sx = max(0, min(w - sw, snapX(Int(Double(w) * rng.range(zoneStart, max(zoneStart, zoneEnd - 0.16))))))
                    let sy = snapY(Int(Double(h) * rng.range(0.04, 0.30)))
                    let sh = min(h - sy, snapY(Int(Double(h) * rng.range(0.45, 0.82))))
                    copyRect(from: srcPixels, to: &out, width: w, height: h, srcX: sx, srcY: sy, dstX: sx, dstY: sy, rw: sw, rh: sh)
                } else {
                    let sh = max(gridY * 2, snapY(Int(Double(h) * rng.range(0.11, 0.22) * surviveScale)))
                    let zoneStart = Double(s) / Double(stripCount)
                    let zoneEnd = Double(s + 1) / Double(stripCount)
                    let sy = max(0, min(h - sh, snapY(Int(Double(h) * rng.range(zoneStart, max(zoneStart, zoneEnd - 0.16))))))
                    let sx = snapX(Int(Double(w) * rng.range(0.04, 0.28)))
                    let sw = min(w - sx, snapX(Int(Double(w) * rng.range(0.48, 0.85))))
                    copyRect(from: srcPixels, to: &out, width: w, height: h, srcX: sx, srcY: sy, dstX: sx, dstY: sy, rw: sw, rh: sh)
                }
            }

        case .scatteredIslands:
            // Constelação imprevisível de 5 a 9 retalhos espalhados por todo o quadro (zero privilégio ao centro!)
            let count = intensity == .subtle ? rng.int(6...9) : (intensity == .fault ? rng.int(5...8) : rng.int(4...6))
            for _ in 0..<count {
                let rw = max(gridX * 2, snapX(Int(Double(w) * rng.range(0.08, 0.30) * surviveScale)))
                let rh = max(gridY * 2, snapY(Int(Double(h) * rng.range(0.08, 0.34) * surviveScale)))
                let rx = max(0, min(w - rw, snapX(Int(Double(w - rw) * rng.nextDouble()))))
                let ry = max(0, min(h - rh, snapY(Int(Double(h - rh) * rng.nextDouble()))))
                copyRect(from: srcPixels, to: &out, width: w, height: h, srcX: rx, srcY: ry, dstX: rx, dstY: ry, rw: rw, rh: rh)
            }

        case .asymmetricPillar:
            // Pilar vertical ou horizontal posicionado livremente em qualquer sítio do ecrã (0% a 100%)
            let horizontal = rng.chance(0.40)
            if horizontal {
                let rw = min(w, max(gridX * 4, snapX(Int(Double(w) * rng.range(0.55, 0.85)))))
                let rh = min(h, max(gridY * 3, snapY(Int(Double(h) * rng.range(0.24, 0.42) * surviveScale))))
                let rx = max(0, min(w - rw, snapX(Int(Double(w - rw) * rng.nextDouble()))))
                let ry = max(0, min(h - rh, snapY(Int(Double(h - rh) * rng.nextDouble()))))
                copyRect(from: srcPixels, to: &out, width: w, height: h, srcX: rx, srcY: ry, dstX: rx, dstY: ry, rw: rw, rh: rh)
            } else {
                let rw = min(w, max(gridX * 3, snapX(Int(Double(w) * rng.range(0.24, 0.44) * surviveScale))))
                let rh = min(h, max(gridY * 5, snapY(Int(Double(h) * rng.range(0.58, 0.86)))))
                let rx = max(0, min(w - rw, snapX(Int(Double(w - rw) * rng.nextDouble()))))
                let ry = max(0, min(h - rh, snapY(Int(Double(h - rh) * rng.nextDouble()))))
                copyRect(from: srcPixels, to: &out, width: w, height: h, srcX: rx, srcY: ry, dstX: rx, dstY: ry, rw: rw, rh: rh)
            }
        }

        // ------------------------------------------------------------------
        // CAMADA 5: Ilhas Soltas, Tiras Finas e Saltos de Ponteiro de Memória (DMA Displaced Tiles!)
        // ------------------------------------------------------------------
        // Tira fina cortada (vertical ou horizontal, em qualquer ponto)
        if rng.chance(0.85) {
            let vertical = rng.chance(0.65)
            if vertical {
                let sw = max(8, Int(Double(w) * rng.range(0.015, 0.04)))
                let sx = max(0, min(w - sw, snapX(Int(Double(w - sw) * rng.nextDouble()))))
                let sy = snapY(Int(Double(h) * rng.range(0.0, 0.30)))
                let sh = min(h - sy, snapY(Int(Double(h) * rng.range(0.45, 0.88))))
                copyRect(from: srcPixels, to: &out, width: w, height: h, srcX: sx, srcY: sy, dstX: sx, dstY: sy, rw: sw, rh: sh)
            } else {
                let sh = max(8, Int(Double(h) * rng.range(0.015, 0.04)))
                let sy = max(0, min(h - sh, snapY(Int(Double(h - sh) * rng.nextDouble()))))
                let sx = snapX(Int(Double(w) * rng.range(0.0, 0.30)))
                let sw = min(w - sx, snapX(Int(Double(w) * rng.range(0.45, 0.88))))
                copyRect(from: srcPixels, to: &out, width: w, height: h, srcX: sx, srcY: sy, dstX: sx, dstY: sy, rw: sw, rh: sh)
            }
        }

        // 1 a 3 blocos de salto de memória (pedaço nítido copiado para uma posição deslocada na grelha!)
        let dmaCount = intensity == .subtle ? rng.int(1...2) : (intensity == .fault ? rng.int(2...3) : rng.int(2...5))
        for _ in 0..<dmaCount {
            let rw = max(gridX, snapX(Int(Double(w) * rng.range(0.05, 0.16))))
            let rh = max(gridY, snapY(Int(Double(h) * rng.range(0.05, 0.18))))
            let sx = max(0, min(w - rw, snapX(Int(Double(w - rw) * rng.nextDouble()))))
            let sy = max(0, min(h - rh, snapY(Int(Double(h - rh) * rng.nextDouble()))))
            let dx = max(0, min(w - rw, snapX(sx + rng.int(-3...3) * gridX)))
            let dy = max(0, min(h - rh, snapY(sy + rng.int(-3...3) * gridY)))
            copyRect(from: srcPixels, to: &out, width: w, height: h, srcX: sx, srcY: sy, dstX: dx, dstY: dy, rw: rw, rh: rh)
        }

        // ------------------------------------------------------------------
        // CAMADA 6: Blocos Retangulares de Memória Acetinados (cortam livremente qualquer parte, incluindo o centro!)
        // ------------------------------------------------------------------
        let tileCount = intensity == .subtle ? rng.int(4...7) : (intensity == .fault ? rng.int(8...13) : rng.int(13...20))
        for idx in 0..<tileCount {
            let bw: Int
            let bh: Int
            let bx: Int
            let by: Int

            if idx < 3 && rng.chance(0.70) {
                // Tiles colados a uma borda aleatória (topo, base, esquerda ou direita)
                let borderEdge = rng.int(0...3)
                bw = max(gridX * 2, snapX(Int(Double(w) * rng.range(0.10, 0.24))))
                bh = max(gridY * 2, snapY(Int(Double(h) * rng.range(0.08, 0.22))))
                switch borderEdge {
                case 0: bx = snapX(Int(Double(max(0, w - bw)) * rng.nextDouble())); by = 0
                case 1: bx = snapX(Int(Double(max(0, w - bw)) * rng.nextDouble())); by = max(0, h - bh)
                case 2: bx = 0; by = snapY(Int(Double(max(0, h - bh)) * rng.nextDouble()))
                default: bx = max(0, w - bw); by = snapY(Int(Double(max(0, h - bh)) * rng.nextDouble()))
                }
            } else {
                // Posição completamente livre por todo o quadro (pode morder o centro sem cerimónia!)
                bw = max(gridX, snapX(Int(Double(w) * rng.range(0.05, 0.24))))
                bh = max(gridY, snapY(Int(Double(h) * rng.range(0.03, 0.28))))
                bx = max(0, min(w - bw, snapX(Int(Double(w - bw) * rng.nextDouble()))))
                by = max(0, min(h - bh, snapY(Int(Double(h - bh) * rng.nextDouble()))))
            }

            let cA = blendRGB(sampleAverage(x0: bx, y0: by, x1: bx + bw / 2, y1: by + bh / 2), globalTone.light, t: rng.range(0.18, 0.50))
            let cB = blendRGB(sampleAverage(x0: bx + bw / 2, y0: by + bh / 2, x1: bx + bw, y1: by + bh), globalTone.mid, t: rng.range(0.16, 0.46))
            let mode = rng.int(0...2)
            fillSmoothGradientTile(
                in: &out, width: w, height: h,
                x0: bx, y0: by, tw: bw, th: bh,
                cA: cA, cB: cB, mode: mode
            )
        }

        guard let outCtx = CGContext(
            data: &out,
            width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let resultImage = outCtx.makeImage() else {
            throw ErrorGunFailure.renderFailed("output context")
        }
        return resultImage
    }

    // MARK: - Erro 02: Dual Merge (Colisão Aleatória de Buffers de 2 Imagens)

    private enum DualCollisionArchetype: Int, CaseIterable {
        case interleavedBands    // Tiras alternadas de memória (horizontais ou verticais) com deslocamentos DMA e smears
        case tileMosaicCollision // Blocos retangulares em combate na grelha de hardware + zonas desfocadas + saltos DMA
        case tornHorizon         // Rasgão assimétrico em escada de grelha + ilhas e corredores infiltrados da 2.ª foto
        case lumaChannelBleed    // Contaminação YCbCr (luminância de A com cor de B e vice-versa) + blocos nítidos de ambas
    }

    static func applyDual(
        firstURL: URL,
        secondURL: URL,
        intensity: ErrorIntensity,
        seed: UInt64,
        outputDirectory: URL,
        nameSuffix: String? = nil
    ) throws -> ErrorRenderResult {
        func decodeImage(_ url: URL) throws -> CGImage {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                throw ErrorGunFailure.unreadableImage(url.lastPathComponent)
            }
            let info = inspectImage(at: url)
            let longest = max(info.width, info.height)
            let decodeMax = longest > 0 ? min(longest, maxWorkingSide) : maxWorkingSide
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: decodeMax,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
                throw ErrorGunFailure.unreadableImage(url.lastPathComponent)
            }
            return cg
        }

        let imgA = try decodeImage(firstURL)
        let imgB = try decodeImage(secondURL)
        let mutated = try renderDualMerge(first: imgA, second: imgB, intensity: intensity, seed: seed)

        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let nameA = String(firstURL.deletingPathExtension().lastPathComponent.prefix(24))
        let nameB = String(secondURL.deletingPathExtension().lastPathComponent.prefix(24))
        let suffix = nameSuffix ?? "_merge"
        let baseName = "\(nameA)_x_\(nameB)\(suffix)"
        let destURL = uniqueJPEGURL(baseName: baseName, in: outputDirectory)

        guard let dest = CGImageDestinationCreateWithURL(destURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ErrorGunFailure.writeFailed(baseName)
        }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.92]
        CGImageDestinationAddImage(dest, mutated, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw ErrorGunFailure.writeFailed(baseName)
        }

        let outBytes = (try? destURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        return ErrorRenderResult(
            outputURL: destURL,
            outputWidth: mutated.width,
            outputHeight: mutated.height,
            outputSizeBytes: outBytes,
            seed: seed,
            kind: .dualMerge,
            intensity: intensity
        )
    }

    static func renderDualMerge(first: CGImage, second: CGImage, intensity: ErrorIntensity, seed: UInt64) throws -> CGImage {
        let w = first.width
        let h = first.height
        guard w >= 32, h >= 32, second.width >= 32, second.height >= 32 else {
            throw ErrorGunFailure.renderFailed("imagem demasiado pequena")
        }

        var rng = SeededRNG(seed: seed)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        // Renderiza Foto A no canvas w×h
        var pixA = [UInt8](repeating: 255, count: w * h * 4)
        guard let ctxA = CGContext(
            data: &pixA, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: w * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw ErrorGunFailure.renderFailed("buffer A") }
        ctxA.setFillColor(CGColor(colorSpace: cs, components: [1, 1, 1, 1])!)
        ctxA.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctxA.draw(first, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Renderiza Foto B em aspect-fill (sem distorção, com ligeiro deslocamento aleatório no excesso de crop)
        var pixB = [UInt8](repeating: 255, count: w * h * 4)
        guard let ctxB = CGContext(
            data: &pixB, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: w * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw ErrorGunFailure.renderFailed("buffer B") }
        ctxB.setFillColor(CGColor(colorSpace: cs, components: [1, 1, 1, 1])!)
        ctxB.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let scaleB = max(Double(w) / Double(second.width), Double(h) / Double(second.height))
        let drawW = Double(second.width) * scaleB
        let drawH = Double(second.height) * scaleB
        let extraX = max(0.0, drawW - Double(w))
        let extraY = max(0.0, drawH - Double(h))
        let offX = -extraX * rng.range(0.15, 0.85)
        let offY = -extraY * rng.range(0.15, 0.85)
        ctxB.draw(second, in: CGRect(x: offX, y: offY, width: drawW, height: drawH))
        let normalizedB = ctxB.makeImage() ?? second

        // Grelha de hardware variável (8, 12, 16, 20 ou 24)
        let gridChoices = [8, 12, 16, 20, 24]
        let gridDiv = gridChoices[rng.int(0...(gridChoices.count - 1))]
        let gridX = max(12, w / gridDiv)
        let gridY = max(12, h / gridDiv)
        func snapX(_ v: Int) -> Int { max(0, min(w, ((v + gridX / 2) / gridX) * gridX)) }
        func snapY(_ v: Int) -> Int { max(0, min(h, ((v + gridY / 2) / gridY) * gridY)) }

        // Opcionalmente inverte qual buffer domina como base para verdadeira imprevisibilidade
        let swapBase = rng.chance(0.45)
        let primary = swapBase ? pixB : pixA
        let secondary = swapBase ? pixA : pixB
        let primaryTone = extractPhotoTones(pixels: primary, width: w, height: h)
        let secondaryTone = extractPhotoTones(pixels: secondary, width: w, height: h)

        var out = primary

        // Arquétipo de colisão aleatório
        let archetype = DualCollisionArchetype(rawValue: rng.int(0...(DualCollisionArchetype.allCases.count - 1))) ?? .tileMosaicCollision

        switch archetype {
        case .interleavedBands:
            let horizontal = rng.chance(0.55)
            let bandCount = intensity == .subtle ? rng.int(4...7) : (intensity == .fault ? rng.int(6...12) : rng.int(10...18))
            var cursor = 0
            let limit = horizontal ? h : w
            let minStep = max(horizontal ? gridY : gridX, limit / max(4, bandCount + 3))
            var useSecond = rng.chance(0.5)
            while cursor < limit {
                let rawLen = rng.int(minStep...max(minStep, Int(Double(limit) * rng.range(0.06, 0.24))))
                let len = min(limit - cursor, horizontal ? max(gridY, snapY(rawLen)) : max(gridX, snapX(rawLen)))
                let actualLen = max(1, len)
                if useSecond {
                    let shift = (intensity == .subtle ? 0 : rng.int(-2...2)) * (horizontal ? gridX : gridY)
                    if horizontal {
                        copyRectWrapped(from: secondary, to: &out, width: w, height: h, srcX: shift, srcY: cursor, dstX: 0, dstY: cursor, rw: w, rh: actualLen)
                    } else {
                        copyRectWrapped(from: secondary, to: &out, width: w, height: h, srcX: cursor, srcY: shift, dstX: cursor, dstY: 0, rw: actualLen, rh: h)
                    }
                }
                cursor += actualLen
                useSecond = rng.chance(intensity == .subtle ? 0.42 : 0.62) ? !useSecond : useSecond
            }

        case .tileMosaicCollision:
            // Colisão por blocos retangulares agrupados da 2.ª imagem sobre a 1.ª
            let blocks = intensity == .subtle ? rng.int(5...9) : (intensity == .fault ? rng.int(10...17) : rng.int(16...28))
            for _ in 0..<blocks {
                let rw = max(gridX, snapX(Int(Double(w) * rng.range(0.08, 0.36))))
                let rh = max(gridY, snapY(Int(Double(h) * rng.range(0.08, 0.38))))
                let dx = max(0, min(w - rw, snapX(Int(Double(w - rw) * rng.nextDouble()))))
                let dy = max(0, min(h - rh, snapY(Int(Double(h - rh) * rng.nextDouble()))))
                let displaced = rng.chance(intensity == .subtle ? 0.25 : 0.55)
                let sx = displaced ? max(0, min(w - rw, snapX(dx + rng.int(-3...3) * gridX))) : dx
                let sy = displaced ? max(0, min(h - rh, snapY(dy + rng.int(-3...3) * gridY))) : dy
                copyRect(from: secondary, to: &out, width: w, height: h, srcX: sx, srcY: sy, dstX: dx, dstY: dy, rw: rw, rh: rh)
            }

        case .tornHorizon:
            // Rasgão assimétrico em escada alinhada à grelha + ilhas infiltradas
            let verticalTorn = rng.chance(0.55)
            let steps = rng.int(5...11)
            let baseRatio = rng.range(0.32, 0.68)
            if verticalTorn {
                let stepH = max(gridY, h / steps)
                var y = 0
                while y < h {
                    let bh = min(h - y, stepH)
                    let cutX = snapX(Int(Double(w) * max(0.12, min(0.88, baseRatio + rng.range(-0.22, 0.22)))))
                    if rng.chance(0.5) {
                        copyRect(from: secondary, to: &out, width: w, height: h, srcX: cutX, srcY: y, dstX: cutX, dstY: y, rw: w - cutX, rh: bh)
                    } else {
                        copyRect(from: secondary, to: &out, width: w, height: h, srcX: 0, srcY: y, dstX: 0, dstY: y, rw: cutX, rh: bh)
                    }
                    y += bh
                }
            } else {
                let stepW = max(gridX, w / steps)
                var x = 0
                while x < w {
                    let bw = min(w - x, stepW)
                    let cutY = snapY(Int(Double(h) * max(0.12, min(0.88, baseRatio + rng.range(-0.22, 0.22)))))
                    if rng.chance(0.5) {
                        copyRect(from: secondary, to: &out, width: w, height: h, srcX: x, srcY: cutY, dstX: x, dstY: cutY, rw: bw, rh: h - cutY)
                    } else {
                        copyRect(from: secondary, to: &out, width: w, height: h, srcX: x, srcY: 0, dstX: x, dstY: 0, rw: bw, rh: cutY)
                    }
                    x += bw
                }
            }
            // Ilhas da foto oposta que atravessam a fronteira
            let islands = intensity == .subtle ? 3 : (intensity == .fault ? 6 : 10)
            for _ in 0..<islands {
                let rw = max(gridX, snapX(Int(Double(w) * rng.range(0.06, 0.22))))
                let rh = max(gridY, snapY(Int(Double(h) * rng.range(0.06, 0.24))))
                let rx = max(0, min(w - rw, snapX(Int(Double(w - rw) * rng.nextDouble()))))
                let ry = max(0, min(h - rh, snapY(Int(Double(h - rh) * rng.nextDouble()))))
                let src = rng.chance(0.5) ? primary : secondary
                copyRect(from: src, to: &out, width: w, height: h, srcX: rx, srcY: ry, dstX: rx, dstY: ry, rw: rw, rh: rh)
            }

        case .lumaChannelBleed:
            // Mistura real de planos YCbCr (luminância de uma foto + cor da outra) em blocos de memória
            let chromaZones = intensity == .subtle ? rng.int(3...5) : (intensity == .fault ? rng.int(5...9) : rng.int(8...14))
            for _ in 0..<chromaZones {
                let rw = max(gridX * 2, snapX(Int(Double(w) * rng.range(0.16, 0.56))))
                let rh = max(gridY * 2, snapY(Int(Double(h) * rng.range(0.14, 0.56))))
                let rx = max(0, min(w - rw, snapX(Int(Double(w - rw) * rng.nextDouble()))))
                let ry = max(0, min(h - rh, snapY(Int(Double(h - rh) * rng.nextDouble()))))
                let lumaFromPrimary = rng.chance(0.5)
                applyYCbCrCrossBleed(
                    lumaSrc: lumaFromPrimary ? primary : secondary,
                    chromaSrc: lumaFromPrimary ? secondary : primary,
                    into: &out,
                    width: w, height: h,
                    x0: rx, y0: ry, rw: rw, rh: rh,
                    strength: rng.range(0.72, 1.0)
                )
            }
            // Blocos nítidos de cada foto por cima para criar contraste cirúrgico
            let sharpCount = intensity == .subtle ? 4 : (intensity == .fault ? 7 : 11)
            for _ in 0..<sharpCount {
                let rw = max(gridX, snapX(Int(Double(w) * rng.range(0.07, 0.26))))
                let rh = max(gridY, snapY(Int(Double(h) * rng.range(0.07, 0.28))))
                let rx = max(0, min(w - rw, snapX(Int(Double(w - rw) * rng.nextDouble()))))
                let ry = max(0, min(h - rh, snapY(Int(Double(h - rh) * rng.nextDouble()))))
                let src = rng.chance(0.55) ? secondary : primary
                copyRect(from: src, to: &out, width: w, height: h, srcX: rx, srcY: ry, dstX: rx, dstY: ry, rw: rw, rh: rh)
            }
        }

        // ------------------------------------------------------------------
        // CAMADA DE CONTAMINAÇÃO PARTILHADA: YCbCr puntual + Blur + Smears + DMA + Tiles acetinados
        // ------------------------------------------------------------------
        // 1 a 3 manchas de contaminação YCbCr mesmo fora do arquétipo principal (intensidade Falha/Colapso)
        if archetype != .lumaChannelBleed && intensity != .subtle {
            let extraChroma = intensity == .fault ? rng.int(1...2) : rng.int(2...4)
            for _ in 0..<extraChroma {
                let rw = max(gridX * 2, snapX(Int(Double(w) * rng.range(0.12, 0.40))))
                let rh = max(gridY * 2, snapY(Int(Double(h) * rng.range(0.10, 0.36))))
                let rx = max(0, min(w - rw, snapX(Int(Double(w - rw) * rng.nextDouble()))))
                let ry = max(0, min(h - rh, snapY(Int(Double(h - rh) * rng.nextDouble()))))
                let lumaPrimary = rng.chance(0.5)
                applyYCbCrCrossBleed(
                    lumaSrc: lumaPrimary ? primary : secondary,
                    chromaSrc: lumaPrimary ? secondary : primary,
                    into: &out,
                    width: w, height: h,
                    x0: rx, y0: ry, rw: rw, rh: rh,
                    strength: rng.range(0.60, 0.92)
                )
            }
        }

        // 1 a 2 zonas desfocadas reais da outra imagem (efeito de buffer sobrescrito a meio)
        let blurSource = swapBase ? first : normalizedB
        if let blurPix = makeBlurredPixels(
            from: blurSource, width: w, height: h,
            radius: Double(min(w, h)) * rng.range(0.020, 0.044),
            colorSpace: cs
        ) {
            let blurZones = intensity == .subtle ? 1 : rng.int(1...2)
            for _ in 0..<blurZones {
                let rw = max(gridX * 2, snapX(Int(Double(w) * rng.range(0.14, 0.42))))
                let rh = max(gridY * 2, snapY(Int(Double(h) * rng.range(0.14, 0.44))))
                let rx = max(0, min(w - rw, snapX(Int(Double(w - rw) * rng.nextDouble()))))
                let ry = max(0, min(h - rh, snapY(Int(Double(h - rh) * rng.nextDouble()))))
                let mixAmt = rng.range(0.45, 0.78)
                for y in ry..<min(h, ry + rh) {
                    for x in rx..<min(w, rx + rw) {
                        let i = (y * w + x) * 4
                        out[i]     = clampByte(Double(out[i])     * (1.0 - mixAmt) + Double(blurPix[i])     * mixAmt)
                        out[i + 1] = clampByte(Double(out[i + 1]) * (1.0 - mixAmt) + Double(blurPix[i + 1]) * mixAmt)
                        out[i + 2] = clampByte(Double(out[i + 2]) * (1.0 - mixAmt) + Double(blurPix[i + 2]) * mixAmt)
                    }
                }
            }
        }

        // Arrastamentos 1D (smears) amostrados aleatoriamente de A ou B
        let smearCount = intensity == .subtle ? rng.int(1...2) : (intensity == .fault ? rng.int(2...4) : rng.int(4...7))
        for _ in 0..<smearCount {
            let vertical = rng.chance(0.5)
            let src = rng.chance(0.5) ? primary : secondary
            let tone = rng.chance(0.5) ? primaryTone.light : secondaryTone.light
            let sx = snapX(Int(Double(w) * rng.range(0.0, 0.78)))
            let sy = snapY(Int(Double(h) * rng.range(0.0, 0.78)))
            let sw = max(gridX, snapX(Int(Double(w) * (vertical ? rng.range(0.04, 0.16) : rng.range(0.24, 0.76)))))
            let sh = max(gridY, snapY(Int(Double(h) * (vertical ? rng.range(0.26, 0.80) : rng.range(0.04, 0.16)))))
            let anchorX = max(0, min(w - 1, sx + rng.int(0...max(0, min(sw, w - sx) - 1))))
            let anchorY = max(0, min(h - 1, sy + rng.int(0...max(0, min(sh, h - sy) - 1))))

            for y in sy..<min(h, sy + sh) {
                for x in sx..<min(w, sx + sw) {
                    let refI = vertical ? (anchorY * w + x) * 4 : (y * w + anchorX) * 4
                    let c = blendRGB((Double(src[refI]), Double(src[refI + 1]), Double(src[refI + 2])), tone, t: 0.18)
                    let i = (y * w + x) * 4
                    out[i]     = clampByte(Double(out[i])     * 0.18 + c.r * 0.82)
                    out[i + 1] = clampByte(Double(out[i + 1]) * 0.18 + c.g * 0.82)
                    out[i + 2] = clampByte(Double(out[i + 2]) * 0.18 + c.b * 0.82)
                }
            }
        }

        // Saltos de ponteiro DMA cruzados (pedaços nítidos de A ou B deslocados na grelha)
        let dmaJumps = intensity == .subtle ? rng.int(1...2) : (intensity == .fault ? rng.int(2...4) : rng.int(4...7))
        for _ in 0..<dmaJumps {
            let src = rng.chance(0.5) ? primary : secondary
            let rw = max(gridX, snapX(Int(Double(w) * rng.range(0.05, 0.18))))
            let rh = max(gridY, snapY(Int(Double(h) * rng.range(0.04, 0.18))))
            let sx = max(0, min(w - rw, snapX(Int(Double(w - rw) * rng.nextDouble()))))
            let sy = max(0, min(h - rh, snapY(Int(Double(h - rh) * rng.nextDouble()))))
            let dx = max(0, min(w - rw, snapX(sx + rng.int(-3...3) * gridX)))
            let dy = max(0, min(h - rh, snapY(sy + rng.int(-3...3) * gridY)))
            copyRect(from: src, to: &out, width: w, height: h, srcX: sx, srcY: sy, dstX: dx, dstY: dy, rw: rw, rh: rh)
        }

        // 2 a 6 blocos acetinados amostrados das paletas de A e B
        let frostedCount = intensity == .subtle ? rng.int(1...2) : (intensity == .fault ? rng.int(2...4) : rng.int(4...7))
        for _ in 0..<frostedCount {
            let bw = max(gridX, snapX(Int(Double(w) * rng.range(0.05, 0.20))))
            let bh = max(gridY, snapY(Int(Double(h) * rng.range(0.03, 0.20))))
            let bx = max(0, min(w - bw, snapX(Int(Double(w - bw) * rng.nextDouble()))))
            let by = max(0, min(h - bh, snapY(Int(Double(h - bh) * rng.nextDouble()))))
            let cA = blendRGB(primaryTone.light, secondaryTone.mid, t: rng.range(0.20, 0.65))
            let cB = blendRGB(secondaryTone.light, primaryTone.mid, t: rng.range(0.20, 0.65))
            fillSmoothGradientTile(in: &out, width: w, height: h, x0: bx, y0: by, tw: bw, th: bh, cA: cA, cB: cB, mode: rng.int(0...2))
        }

        guard let outCtx = CGContext(
            data: &out, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: w * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let resultImage = outCtx.makeImage() else {
            throw ErrorGunFailure.renderFailed("dual merge output")
        }
        return resultImage
    }

    private static func copyRectWrapped(
        from src: [UInt8], to dst: inout [UInt8],
        width w: Int, height h: Int,
        srcX: Int, srcY: Int, dstX: Int, dstY: Int,
        rw: Int, rh: Int
    ) {
        let maxY = min(rh, h - dstY)
        let maxX = min(rw, w - dstX)
        guard maxX > 0, maxY > 0 else { return }
        for dy in 0..<maxY {
            let sy = ((srcY + dy) % h + h) % h
            let ty = dstY + dy
            for dx in 0..<maxX {
                let sx = ((srcX + dx) % w + w) % w
                let tx = dstX + dx
                let si = (sy * w + sx) * 4
                let ti = (ty * w + tx) * 4
                dst[ti] = src[si]; dst[ti + 1] = src[si + 1]; dst[ti + 2] = src[si + 2]; dst[ti + 3] = 255
            }
        }
    }

    /// Transfere a luminância (Y) de uma imagem para os canais cromáticos (Cb/Cr) da outra — corrupção real de planos YCbCr.
    private static func applyYCbCrCrossBleed(
        lumaSrc: [UInt8], chromaSrc: [UInt8],
        into dst: inout [UInt8],
        width w: Int, height h: Int,
        x0: Int, y0: Int, rw: Int, rh: Int,
        strength: Double
    ) {
        let ax = max(0, x0), bx = min(w, x0 + rw)
        let ay = max(0, y0), by = min(h, y0 + rh)
        guard bx > ax, by > ay else { return }
        for y in ay..<by {
            for x in ax..<bx {
                let i = (y * w + x) * 4
                let lr = Double(lumaSrc[i]), lg = Double(lumaSrc[i + 1]), lb = Double(lumaSrc[i + 2])
                let cr = Double(chromaSrc[i]), cg = Double(chromaSrc[i + 1]), cb = Double(chromaSrc[i + 2])

                let lum = 0.299 * lr + 0.587 * lg + 0.114 * lb
                let cB = -0.168736 * cr - 0.331264 * cg + 0.5 * cb
                let cR = 0.5 * cr - 0.418688 * cg - 0.081312 * cb

                let nr = lum + 1.402 * cR
                let ng = lum - 0.344136 * cB - 0.714136 * cR
                let nb = lum + 1.772 * cB

                dst[i]     = clampByte(Double(dst[i])     * (1.0 - strength) + nr * strength)
                dst[i + 1] = clampByte(Double(dst[i + 1]) * (1.0 - strength) + ng * strength)
                dst[i + 2] = clampByte(Double(dst[i + 2]) * (1.0 - strength) + nb * strength)
                dst[i + 3] = 255
            }
        }
    }

    // MARK: - Helpers

    private static func blendRGB(_ a: (r: Double, g: Double, b: Double), _ b: (r: Double, g: Double, b: Double), t: Double) -> (r: Double, g: Double, b: Double) {
        (a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t)
    }

    private static func extractPhotoTones(pixels: [UInt8], width w: Int, height h: Int) -> (dark: (r: Double, g: Double, b: Double), mid: (r: Double, g: Double, b: Double), light: (r: Double, g: Double, b: Double)) {
        var samples: [(lum: Double, r: Double, g: Double, b: Double)] = []
        let stepX = max(1, w / 36), stepY = max(1, h / 36)
        var y = 0
        while y < h {
            var x = 0
            while x < w {
                let i = (y * w + x) * 4
                let r = Double(pixels[i]), g = Double(pixels[i + 1]), b = Double(pixels[i + 2])
                samples.append((0.299 * r + 0.587 * g + 0.114 * b, r, g, b))
                x += stepX
            }
            y += stepY
        }
        samples.sort { $0.lum < $1.lum }
        guard !samples.isEmpty else { return ((38, 36, 34), (145, 143, 136), (226, 224, 214)) }
        func pick(_ frac: Double) -> (r: Double, g: Double, b: Double) {
            let s = samples[max(0, min(samples.count - 1, Int(Double(samples.count - 1) * frac)))]
            return (s.r, s.g, s.b)
        }
        let rawLight = pick(0.90)
        let light = (
            min(242.0, rawLight.r * 0.85 + 235.0 * 0.15),
            min(242.0, rawLight.g * 0.85 + 233.0 * 0.15),
            min(240.0, rawLight.b * 0.85 + 225.0 * 0.15)
        )
        return (pick(0.14), pick(0.56), light)
    }

    private static func makeBlurredPixels(from source: CGImage, width w: Int, height h: Int, radius: Double, colorSpace cs: CGColorSpace) -> [UInt8]? {
        let ci = CIImage(cgImage: source).clampedToExtent()
        guard let blur = CIFilter(name: "CIGaussianBlur") else { return nil }
        blur.setValue(ci, forKey: kCIInputImageKey)
        blur.setValue(max(12.0, min(65.0, radius)), forKey: kCIInputRadiusKey)
        let extent = CGRect(x: 0, y: 0, width: w, height: h)
        let ciCtx = CIContext(options: [.workingColorSpace: cs, .outputColorSpace: cs])
        guard let outCI = blur.outputImage?.cropped(to: extent),
              let blurredCG = ciCtx.createCGImage(outCI, from: extent) else { return nil }

        var buf = [UInt8](repeating: 255, count: w * h * 4)
        guard let ctx = CGContext(
            data: &buf, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: w * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(blurredCG, in: extent)
        return buf
    }

    private static func buildSeamRowProfile(pixels: [UInt8], width w: Int, height h: Int, seamX: Int, radius: Int) -> [(r: Double, g: Double, b: Double)] {
        let loX = max(0, seamX - 4), hiX = min(w - 1, seamX + 4)
        var raw = [(r: Double, g: Double, b: Double)](repeating: (0, 0, 0), count: h)
        for y in 0..<h {
            var sr = 0.0, sg = 0.0, sb = 0.0, cnt = 0.0
            for x in loX...hiX {
                let i = (y * w + x) * 4
                sr += Double(pixels[i]); sg += Double(pixels[i + 1]); sb += Double(pixels[i + 2]); cnt += 1.0
            }
            raw[y] = (sr / max(1, cnt), sg / max(1, cnt), sb / max(1, cnt))
        }
        return boxSmooth1D(raw, radius: radius)
    }

    private static func buildSeamColProfile(pixels: [UInt8], width w: Int, height h: Int, seamY: Int, radius: Int) -> [(r: Double, g: Double, b: Double)] {
        let loY = max(0, seamY - 4), hiY = min(h - 1, seamY + 4)
        var raw = [(r: Double, g: Double, b: Double)](repeating: (0, 0, 0), count: w)
        for x in 0..<w {
            var sr = 0.0, sg = 0.0, sb = 0.0, cnt = 0.0
            for y in loY...hiY {
                let i = (y * w + x) * 4
                sr += Double(pixels[i]); sg += Double(pixels[i + 1]); sb += Double(pixels[i + 2]); cnt += 1.0
            }
            raw[x] = (sr / max(1, cnt), sg / max(1, cnt), sb / max(1, cnt))
        }
        return boxSmooth1D(raw, radius: radius)
    }

    private static func buildSmoothedRowProfile(pixels: [UInt8], width w: Int, height h: Int, radius: Int) -> [(r: Double, g: Double, b: Double)] {
        let stepX = max(1, w / 48)
        var raw = [(r: Double, g: Double, b: Double)](repeating: (0, 0, 0), count: h)
        for y in 0..<h {
            var sr = 0.0, sg = 0.0, sb = 0.0, cnt = 0.0
            var x = 0
            while x < w {
                let i = (y * w + x) * 4
                sr += Double(pixels[i]); sg += Double(pixels[i + 1]); sb += Double(pixels[i + 2]); cnt += 1.0
                x += stepX
            }
            raw[y] = (sr / max(1, cnt), sg / max(1, cnt), sb / max(1, cnt))
        }
        return boxSmooth1D(raw, radius: radius)
    }

    private static func buildSmoothedColProfile(pixels: [UInt8], width w: Int, height h: Int, radius: Int) -> [(r: Double, g: Double, b: Double)] {
        let stepY = max(1, h / 48)
        var raw = [(r: Double, g: Double, b: Double)](repeating: (0, 0, 0), count: w)
        for x in 0..<w {
            var sr = 0.0, sg = 0.0, sb = 0.0, cnt = 0.0
            var y = 0
            while y < h {
                let i = (y * w + x) * 4
                sr += Double(pixels[i]); sg += Double(pixels[i + 1]); sb += Double(pixels[i + 2]); cnt += 1.0
                y += stepY
            }
            raw[x] = (sr / max(1, cnt), sg / max(1, cnt), sb / max(1, cnt))
        }
        return boxSmooth1D(raw, radius: radius)
    }

    private static func boxSmooth1D(_ input: [(r: Double, g: Double, b: Double)], radius: Int) -> [(r: Double, g: Double, b: Double)] {
        let n = input.count
        guard n > 2, radius > 0 else { return input }
        var cur = input
        for _ in 0..<2 {
            var next = cur
            var pr = [Double](repeating: 0, count: n + 1)
            var pg = [Double](repeating: 0, count: n + 1)
            var pb = [Double](repeating: 0, count: n + 1)
            for i in 0..<n {
                pr[i + 1] = pr[i] + cur[i].r; pg[i + 1] = pg[i] + cur[i].g; pb[i + 1] = pb[i] + cur[i].b
            }
            for i in 0..<n {
                let lo = max(0, i - radius), hi = min(n, i + radius + 1)
                let c = Double(hi - lo)
                next[i] = ((pr[hi] - pr[lo]) / c, (pg[hi] - pg[lo]) / c, (pb[hi] - pb[lo]) / c)
            }
            cur = next
        }
        return cur
    }

    private static func copyRect(
        from src: [UInt8], to dst: inout [UInt8],
        width w: Int, height h: Int,
        srcX: Int, srcY: Int, dstX: Int, dstY: Int,
        rw: Int, rh: Int
    ) {
        let maxY = min(rh, min(h - srcY, h - dstY))
        let maxX = min(rw, min(w - srcX, w - dstX))
        guard maxX > 0, maxY > 0 else { return }
        for dy in 0..<maxY {
            let sy = srcY + dy, ty = dstY + dy
            for dx in 0..<maxX {
                let si = (sy * w + (srcX + dx)) * 4
                let ti = (ty * w + (dstX + dx)) * 4
                dst[ti] = src[si]; dst[ti + 1] = src[si + 1]; dst[ti + 2] = src[si + 2]; dst[ti + 3] = 255
            }
        }
    }

    private static func fillSmoothGradientTile(
        in dst: inout [UInt8], width w: Int, height h: Int,
        x0: Int, y0: Int, tw: Int, th: Int,
        cA: (r: Double, g: Double, b: Double),
        cB: (r: Double, g: Double, b: Double),
        mode: Int
    ) {
        let ax = max(0, x0), bx = min(w, x0 + tw)
        let ay = max(0, y0), by = min(h, y0 + th)
        guard bx > ax, by > ay else { return }
        let fw = Double(max(1, bx - ax - 1)), fh = Double(max(1, by - ay - 1))
        for y in ay..<by {
            let ny = Double(y - ay) / fh
            for x in ax..<bx {
                let nx = Double(x - ax) / fw
                let rawT: Double = (mode == 0) ? nx : (mode == 1 ? ny : 0.5 * nx + 0.5 * ny)
                let t = rawT * rawT * (3.0 - 2.0 * rawT)
                let i = (y * w + x) * 4
                dst[i]     = clampByte(cA.r + (cB.r - cA.r) * t)
                dst[i + 1] = clampByte(cA.g + (cB.g - cA.g) * t)
                dst[i + 2] = clampByte(cA.b + (cB.b - cA.b) * t)
                dst[i + 3] = 255
            }
        }
    }

    @inline(__always)
    private static func clampByte(_ v: Double) -> UInt8 {
        UInt8(max(0.0, min(255.0, v.rounded())))
    }

    private static func uniqueJPEGURL(baseName: String, in directory: URL) -> URL {
        let fm = FileManager.default
        var candidate = directory.appendingPathComponent("\(baseName).jpg")
        var idx = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(baseName)-\(idx).jpg")
            idx += 1
        }
        return candidate
    }
}
