import AppKit
import Foundation

guard CommandLine.arguments.count == 3 else {
    fatalError("Usage: make-icon.swift SOURCE.png OUTPUT.icns")
}
guard let source = NSImage(contentsOfFile: CommandLine.arguments[1]) else {
    fatalError("Could not load icon source image")
}
let output = URL(fileURLWithPath: CommandLine.arguments[2])

func pngData(pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    source.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels), from: .zero, operation: .copy, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

func appendUInt32(_ value: UInt32, to data: inout Data) {
    data.append(UInt8((value >> 24) & 0xff))
    data.append(UInt8((value >> 16) & 0xff))
    data.append(UInt8((value >> 8) & 0xff))
    data.append(UInt8(value & 0xff))
}

let variants: [(Int, String)] = [
    (16, "icp4"), (32, "icp5"), (64, "icp6"), (128, "ic07"),
    (256, "ic08"), (512, "ic09"), (1024, "ic10")
]
var chunks = Data()
for (pixels, type) in variants {
    let png = pngData(pixels: pixels)
    chunks.append(contentsOf: type.utf8)
    appendUInt32(UInt32(png.count + 8), to: &chunks)
    chunks.append(png)
}
var icon = Data("icns".utf8)
appendUInt32(UInt32(chunks.count + 8), to: &icon)
icon.append(chunks)
try icon.write(to: output)
