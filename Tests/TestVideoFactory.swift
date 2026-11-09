import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation

/// テスト用の短いMP4をAVAssetWriterで作る。外部のサンプル動画に依存しない。
enum TestVideoFactory {
    enum Error: Swift.Error {
        case cannotCreateWriter
        case cannotAddInput
        case cannotStartWriting
        case cannotCreateBuffer
        case cannotAppendFrame
        case writingFailed(String)
    }

    static func writeMP4(
        at url: URL,
        width: Int = 32,
        height: Int = 18,
        durationSeconds: Double = 1.0,
        transform: CGAffineTransform = .identity,
        color: CGColor = CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
    ) async throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? FileManager.default.removeItem(at: url)

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
            ]
        )
        input.expectsMediaDataInRealTime = false
        input.transform = transform

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )

        guard writer.canAdd(input) else { throw Error.cannotAddInput }
        writer.add(input)
        guard writer.startWriting() else {
            throw Error.writingFailed(writer.error?.localizedDescription ?? "startWriting")
        }
        writer.startSession(atSourceTime: .zero)

        let framesPerSecond: Int32 = 30
        let frameCount = max(1, Int((durationSeconds * Double(framesPerSecond)).rounded()))
        let halfWidth = CGFloat(width) / 2
        let halfHeight = CGFloat(height) / 2

        for frame in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(2))
            }

            guard let pool = adaptor.pixelBufferPool else {
                throw Error.cannotCreateBuffer
            }
            var pixelBuffer: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer) == kCVReturnSuccess,
                  let pixelBuffer else {
                throw Error.cannotCreateBuffer
            }

            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) {
                let context = CGContext(
                    data: baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
                        | CGImageAlphaInfo.premultipliedFirst.rawValue
                )
                context?.setFillColor(color)
                context?.fill(CGRect(x: 0, y: 0, width: width, height: height))
                context?.setFillColor(
                    CGColor(red: 0.9, green: 0.9, blue: 0.9, alpha: 1)
                )
                context?.fill(CGRect(
                    x: halfWidth - 2,
                    y: halfHeight - 2,
                    width: 4,
                    height: 4
                ))
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

            let presentationTime = CMTime(
                value: CMTimeValue(frame),
                timescale: framesPerSecond
            )
            guard adaptor.append(pixelBuffer, withPresentationTime: presentationTime) else {
                throw Error.cannotAppendFrame
            }
        }

        input.markAsFinished()
        await withCheckedContinuation { continuation in
            writer.finishWriting {
                continuation.resume()
            }
        }

        guard writer.status == .completed else {
            throw Error.writingFailed(writer.error?.localizedDescription ?? "finishWriting")
        }
    }
}
