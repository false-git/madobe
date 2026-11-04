import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum TestImageFactory {
    enum Error: Swift.Error {
        case cannotCreateContext
        case cannotCreateImage
        case cannotCreateDestination
        case cannotFinalize
    }

    static func writePNG(
        at url: URL,
        width: Int = 8,
        height: Int = 8,
        red: CGFloat = 0.5,
        green: CGFloat = 0.5,
        blue: CGFloat = 0.5
    ) throws {
        try write(
            at: url,
            type: .png,
            width: width,
            height: height,
            red: red,
            green: green,
            blue: blue,
            orientation: nil
        )
    }

    static func writeJPEG(
        at url: URL,
        width: Int = 8,
        height: Int = 8,
        orientation: Int
    ) throws {
        try write(
            at: url,
            type: .jpeg,
            width: width,
            height: height,
            red: 0.4,
            green: 0.6,
            blue: 0.8,
            orientation: orientation
        )
    }

    private static func write(
        at url: URL,
        type: UTType,
        width: Int,
        height: Int,
        red: CGFloat,
        green: CGFloat,
        blue: CGFloat,
        orientation: Int?
    ) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw Error.cannotCreateContext
        }

        context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        guard let image = context.makeImage() else {
            throw Error.cannotCreateImage
        }
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            type.identifier as CFString,
            1,
            nil
        ) else {
            throw Error.cannotCreateDestination
        }

        var properties: [CFString: Any] = [:]
        if let orientation {
            properties[kCGImagePropertyOrientation] = orientation
        }

        CGImageDestinationAddImage(
            destination,
            image,
            properties.isEmpty ? nil : properties as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else {
            throw Error.cannotFinalize
        }
    }
}
