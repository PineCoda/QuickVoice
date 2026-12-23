import Cocoa

// Generate a neutral waveform icon from geometry. No asset download or input files.
guard CommandLine.arguments.count == 2 else { exit(2) }
let output = URL(fileURLWithPath: CommandLine.arguments[1])
func chunk(_ kind: String, _ body: Data) -> Data {
    var result = Data(kind.utf8)
    var length = UInt32(body.count + 8).bigEndian
    withUnsafeBytes(of: &length) { result.append(contentsOf: $0) }
    result.append(body)
    return result
}

var icons = Data()
// ICNS PNG entries paired by logical size at 1x and 2x.
for (points, names) in [
    (16, ["icp4", "ic11"]), (32, ["icp5", "ic12"]), (128, ["ic07", "ic13"]), (256, ["ic08", "ic14"]),
    (512, ["ic09", "ic10"]),
] {
    for scale in [1, 2] {
        let pixels = points * scale
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let c = CGContext(
                data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { exit(3) }
        c.scaleBy(x: CGFloat(pixels) / 100, y: CGFloat(pixels) / 100)
        c.addPath(
            CGPath(
                roundedRect: CGRect(x: 6, y: 6, width: 88, height: 88), cornerWidth: 21, cornerHeight: 21,
                transform: nil))
        c.setFillColor(red: 0.02, green: 0.29, blue: 0.31, alpha: 1)
        c.fillPath()
        c.setLineCap(.round)
        c.setLineWidth(6)
        for (i, h) in [6, 14, 23, 11, 7].enumerated() {
            c.setStrokeColor(red: i == 2 ? 0.52 : 1, green: 1, blue: i == 2 ? 0.76 : 1, alpha: 1)
            c.move(to: CGPoint(x: 26 + i * 12, y: 50 - h))
            c.addLine(to: CGPoint(x: 26 + i * 12, y: 50 + h))
            c.strokePath()
        }
        guard let image = c.makeImage(),
            let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { exit(4) }
        icons.append(chunk(names[scale - 1], png))
    }
}
try chunk("icns", icons).write(to: output)
