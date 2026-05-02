import Foundation
import AVFoundation
import CoreGraphics
import CoreImage
import AppKit

/// Extracts frames from a recorded screen-capture video for feeding to a
/// vision-capable LLM. Two strategies:
///
/// - `.fixedInterval(seconds:)` — one frame every N seconds. Predictable cost.
/// - `.slideChange(probeEveryNSeconds:)` — probes every N seconds, emits the
///   frame only when its perceptual hash diverges from the last emitted frame
///   past `hammingThreshold`. Typical slide decks produce ~1 frame per slide
///   regardless of meeting length.
///
/// Output frames are JPEG-encoded, resized so the long edge is at most
/// `maxLongEdge`px. This keeps uploads small and matches vision model limits.
enum VideoSampler {
    enum Strategy {
        case fixedInterval(seconds: Double)
        case slideChange(probeEveryNSeconds: Double, hammingThreshold: Int)
    }

    struct SampledFrame {
        let jpegData: Data
        let timestampSeconds: Double
    }

    static func sample(
        videoURL: URL,
        strategy: Strategy,
        maxLongEdge: CGFloat = 1024,
        jpegQuality: CGFloat = 0.75,
        maxFrames: Int = 500
    ) async -> [SampledFrame] {
        let asset = AVURLAsset(url: videoURL)
        guard let duration = try? await asset.load(.duration) else {
            AppLogger.shared.warn("Could not load duration for \(videoURL.lastPathComponent) — returning 0 frames", tag: "VideoSampler")
            return []
        }
        let totalSeconds = CMTimeGetSeconds(duration)
        guard totalSeconds.isFinite, totalSeconds > 0 else {
            AppLogger.shared.warn("Invalid duration (\(totalSeconds)s) for \(videoURL.lastPathComponent)", tag: "VideoSampler")
            return []
        }

        let strategyDescription: String = {
            switch strategy {
            case .fixedInterval(let s):              return "fixedInterval(every \(Int(s))s)"
            case .slideChange(let p, let t):         return "slideChange(probeEvery=\(Int(p))s threshold=\(t))"
            }
        }()
        AppLogger.shared.info("Sampling \(videoURL.lastPathComponent) — duration=\(Int(totalSeconds))s mode=\(strategyDescription) maxFrames=\(maxFrames)", tag: "VideoSampler")
        let started = Date()

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)

        let frames: [SampledFrame]
        switch strategy {
        case .fixedInterval(let step):
            frames = await sampleFixed(
                generator: generator,
                totalSeconds: totalSeconds,
                step: max(1, step),
                maxLongEdge: maxLongEdge,
                jpegQuality: jpegQuality,
                maxFrames: maxFrames
            )
        case .slideChange(let probeStep, let threshold):
            frames = await sampleSlideChange(
                generator: generator,
                totalSeconds: totalSeconds,
                probeStep: max(1, probeStep),
                hammingThreshold: threshold,
                maxLongEdge: maxLongEdge,
                jpegQuality: jpegQuality,
                maxFrames: maxFrames
            )
        }

        let totalBytes = frames.reduce(0) { $0 + $1.jpegData.count }
        let durStr = String(format: "%.2fs", Date().timeIntervalSince(started))
        let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(totalBytes), countStyle: .file)
        let cap = frames.count >= maxFrames ? " (CAPPED at maxFrames)" : ""
        AppLogger.shared.info("Sampled \(frames.count) frame(s) totalSize=\(sizeStr) in \(durStr)\(cap)", tag: "VideoSampler")
        return frames
    }

    // MARK: - Fixed interval

    private static func sampleFixed(
        generator: AVAssetImageGenerator,
        totalSeconds: Double,
        step: Double,
        maxLongEdge: CGFloat,
        jpegQuality: CGFloat,
        maxFrames: Int
    ) async -> [SampledFrame] {
        var out: [SampledFrame] = []
        var t: Double = 0
        while t < totalSeconds, out.count < maxFrames {
            let time = CMTime(seconds: t, preferredTimescale: 600)
            if let cg = try? await image(from: generator, at: time),
               let data = encodeJPEG(cg: cg, maxLongEdge: maxLongEdge, quality: jpegQuality) {
                out.append(SampledFrame(jpegData: data, timestampSeconds: t))
            }
            t += step
        }
        return out
    }

    // MARK: - Slide-change detection

    private static func sampleSlideChange(
        generator: AVAssetImageGenerator,
        totalSeconds: Double,
        probeStep: Double,
        hammingThreshold: Int,
        maxLongEdge: CGFloat,
        jpegQuality: CGFloat,
        maxFrames: Int
    ) async -> [SampledFrame] {
        var out: [SampledFrame] = []
        var lastHash: UInt64?
        var t: Double = 0
        while t < totalSeconds, out.count < maxFrames {
            let time = CMTime(seconds: t, preferredTimescale: 600)
            defer { t += probeStep }
            guard let cg = try? await image(from: generator, at: time) else { continue }
            let hash = averageHash(cg: cg)
            let changed: Bool
            if let last = lastHash {
                changed = hammingDistance(last, hash) >= hammingThreshold
            } else {
                changed = true   // always keep the first frame
            }
            if changed, let data = encodeJPEG(cg: cg, maxLongEdge: maxLongEdge, quality: jpegQuality) {
                out.append(SampledFrame(jpegData: data, timestampSeconds: t))
                lastHash = hash
            }
        }
        return out
    }

    // MARK: - Image extraction

    private static func image(from generator: AVAssetImageGenerator, at time: CMTime) async throws -> CGImage {
        try await withCheckedThrowingContinuation { cont in
            generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: time)]) { _, cgImage, _, result, error in
                switch result {
                case .succeeded:
                    if let cgImage {
                        cont.resume(returning: cgImage)
                    } else {
                        cont.resume(throwing: error ?? NSError(domain: "VideoSampler", code: -1))
                    }
                case .failed, .cancelled:
                    cont.resume(throwing: error ?? NSError(domain: "VideoSampler", code: -2))
                @unknown default:
                    cont.resume(throwing: NSError(domain: "VideoSampler", code: -3))
                }
            }
        }
    }

    // MARK: - Perceptual hash (average hash)

    /// 8x8 grayscale average hash. Fast, good enough to detect slide transitions.
    /// Returns 64-bit hash where each bit is 1 if that cell is above the mean.
    private static func averageHash(cg: CGImage) -> UInt64 {
        let size = 8
        let colorSpace = CGColorSpaceCreateDeviceGray()
        var pixels = [UInt8](repeating: 0, count: size * size)
        guard let ctx = CGContext(
            data: &pixels,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return 0 }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: size, height: size))

        let total = pixels.reduce(0) { $0 + Int($1) }
        let mean = total / pixels.count
        var hash: UInt64 = 0
        for (i, p) in pixels.enumerated() where Int(p) >= mean {
            hash |= (1 << UInt64(i))
        }
        return hash
    }

    private static func hammingDistance(_ a: UInt64, _ b: UInt64) -> Int {
        (a ^ b).nonzeroBitCount
    }

    // MARK: - Encoding

    private static func encodeJPEG(cg: CGImage, maxLongEdge: CGFloat, quality: CGFloat) -> Data? {
        let w = CGFloat(cg.width)
        let h = CGFloat(cg.height)
        let scale = min(1.0, maxLongEdge / max(w, h))
        let targetW = Int(w * scale)
        let targetH = Int(h * scale)

        guard targetW > 0, targetH > 0 else { return nil }

        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: targetW,
            pixelsHigh: targetH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let rep else { return nil }
        rep.size = NSSize(width: targetW, height: targetH)

        NSGraphicsContext.saveGraphicsState()
        guard let gctx = NSGraphicsContext(bitmapImageRep: rep) else {
            NSGraphicsContext.restoreGraphicsState()
            return nil
        }
        NSGraphicsContext.current = gctx
        gctx.cgContext.interpolationQuality = .medium
        gctx.cgContext.draw(cg, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        NSGraphicsContext.restoreGraphicsState()

        return rep.representation(
            using: .jpeg,
            properties: [.compressionFactor: quality]
        )
    }
}
