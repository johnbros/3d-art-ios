import AVFoundation
import UIKit

/// A short video of a piece turning around once, for anyone whose phone or computer can't
/// open the model itself.
extension Sending {
    nonisolated static let videoSide = 1080
    nonisolated private static let framesPerSecond = 30
    nonisolated private static let seconds = 6

    /// - Parameter picture: draws the piece as it looks that far through the video, from 0 to 1.
    @MainActor static func video(title: String, picture: (Float) -> CGImage?) async throws -> URL {
        let out = try place(title, "mp4"), side = videoSide
        let writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: side,
            AVVideoHeightKey: side,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: side,
            kCVPixelBufferHeightKey as String: side,
        ])
        writer.add(input)
        func check(_ worked: Bool) throws {
            guard worked else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        }
        try check(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let count = seconds * framesPerSecond
        for i in 0..<count {
            while !input.isReadyForMoreMediaData {
                try check(writer.status == .writing)
                try await Task.sleep(for: .milliseconds(4))
            }
            // What it takes to draw one frame is let go before the next, or memory runs out.
            let frame = autoreleasepool {
                adaptor.pixelBufferPool.flatMap { pool in
                    picture(Float(i) / Float(count)).flatMap { copy($0, from: pool) }
                }
            }
            guard let frame else {
                writer.cancelWriting()
                throw CocoaError(.fileWriteUnknown)
            }
            try check(adaptor.append(frame, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(framesPerSecond))))
            // Lets the screen keep up in between.
            await Task.yield()
        }
        input.markAsFinished()
        await writer.finishWriting()
        try check(writer.status == .completed)
        return out
    }

    private static func copy(_ image: CGImage, from pool: CVPixelBufferPool) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let buffer = made else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return buffer
    }
}
