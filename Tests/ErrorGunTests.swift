import XCTest
import AVFoundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import ErrorGun

final class ErrorGunTests: XCTestCase {
    private func createSamplePhoto(width: Int = 800, height: Int = 800) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ErrorGunTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("cover.png")

        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let grad = CGGradient(
            colorsSpace: cs,
            colors: [
                CGColor(colorSpace: cs, components: [0.16, 0.14, 0.12, 1])!,
                CGColor(colorSpace: cs, components: [0.84, 0.80, 0.72, 1])!
            ] as CFArray,
            locations: [0, 1]
        )!
        ctx.drawLinearGradient(grad, start: .zero, end: CGPoint(x: width, y: height), options: [])
        ctx.setFillColor(CGColor(colorSpace: cs, components: [0.10, 0.08, 0.07, 1])!)
        ctx.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))

        let cg = ctx.makeImage()!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cg, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    func testTileFaultProducesValidUniqueMutations() throws {
        let src = try createSamplePhoto()
        let outDir = src.deletingLastPathComponent().appendingPathComponent("out")

        let r1 = try ErrorEngine.apply(sourceURL: src, kind: .tileFault, intensity: .fault, seed: 0x1001, outputDirectory: outDir, nameSuffix: "_a")
        let r2 = try ErrorEngine.apply(sourceURL: src, kind: .tileFault, intensity: .fault, seed: 0x2002, outputDirectory: outDir, nameSuffix: "_b")

        XCTAssertEqual(r1.outputWidth, 800)
        XCTAssertEqual(r1.outputHeight, 800)
        XCTAssertGreaterThan(r1.outputSizeBytes, 8_000)
        XCTAssertNotEqual(r1.outputURL, r2.outputURL)

        let data1 = try Data(contentsOf: r1.outputURL)
        let data2 = try Data(contentsOf: r2.outputURL)
        XCTAssertNotEqual(data1, data2, "Seeds diferentes devem produzir mutações distintas")
    }

    func testTileFaultIsDeterministicForSameSeed() throws {
        let src = try createSamplePhoto(width: 512, height: 512)
        let outDir = src.deletingLastPathComponent().appendingPathComponent("det")

        let r1 = try ErrorEngine.apply(sourceURL: src, kind: .tileFault, intensity: .collapse, seed: 0xBEEF, outputDirectory: outDir, nameSuffix: "_1")
        let r2 = try ErrorEngine.apply(sourceURL: src, kind: .tileFault, intensity: .collapse, seed: 0xBEEF, outputDirectory: outDir, nameSuffix: "_2")

        XCTAssertEqual(try Data(contentsOf: r1.outputURL), try Data(contentsOf: r2.outputURL))
    }

    func testDualMergeProducesValidUniqueCollisions() throws {
        let srcA = try createSamplePhoto(width: 800, height: 600)
        let srcB = try createSamplePhoto(width: 600, height: 900)
        let outDir = srcA.deletingLastPathComponent().appendingPathComponent("dual")

        let r1 = try ErrorEngine.applyDual(firstURL: srcA, secondURL: srcB, intensity: .fault, seed: 0x3333, outputDirectory: outDir, nameSuffix: "_d1")
        let r2 = try ErrorEngine.applyDual(firstURL: srcA, secondURL: srcB, intensity: .collapse, seed: 0x4444, outputDirectory: outDir, nameSuffix: "_d2")

        XCTAssertEqual(r1.kind, .dualMerge)
        XCTAssertEqual(r1.outputWidth, 800)
        XCTAssertEqual(r1.outputHeight, 600)
        XCTAssertGreaterThan(r1.outputSizeBytes, 8_000)
        XCTAssertNotEqual(try Data(contentsOf: r1.outputURL), try Data(contentsOf: r2.outputURL))
    }

    func testDualMergeIsDeterministicForSameSeed() throws {
        let srcA = try createSamplePhoto(width: 500, height: 500)
        let srcB = try createSamplePhoto(width: 640, height: 480)
        let outDir = srcA.deletingLastPathComponent().appendingPathComponent("dual_det")

        let r1 = try ErrorEngine.applyDual(firstURL: srcA, secondURL: srcB, intensity: .fault, seed: 0xCAFE, outputDirectory: outDir, nameSuffix: "_1")
        let r2 = try ErrorEngine.applyDual(firstURL: srcA, secondURL: srcB, intensity: .fault, seed: 0xCAFE, outputDirectory: outDir, nameSuffix: "_2")

        XCTAssertEqual(try Data(contentsOf: r1.outputURL), try Data(contentsOf: r2.outputURL))
    }

    func testErrorSoundSynthBuffersAreValid() {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let buffers = [
            ErrorSoundEngine.makeArmBuffer(format: format),
            ErrorSoundEngine.makeHolsterBuffer(format: format),
            ErrorSoundEngine.makePowerClickBuffer(intensity: .fault, format: format),
            ErrorSoundEngine.makeZapBuffer(intensity: .subtle, format: format),
            ErrorSoundEngine.makeZapBuffer(intensity: .fault, format: format),
            ErrorSoundEngine.makeZapBuffer(intensity: .collapse, format: format),
            ErrorSoundEngine.makeMissBuffer(format: format)
        ]
        for buf in buffers {
            XCTAssertGreaterThan(buf.frameLength, 1000)
            let samples = Array(UnsafeBufferPointer(start: buf.floatChannelData![0], count: Int(buf.frameLength)))
            let peak = samples.map { abs($0) }.max() ?? 0
            XCTAssertGreaterThan(peak, 0.05)
            XCTAssertLessThanOrEqual(peak, 1.0)
        }
    }
}
