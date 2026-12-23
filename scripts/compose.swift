// Puts pictures side by side, each with round corners and a thin edge.
//
//     swift scripts/compose.swift out.png in.png [in.png ...]

import AppKit

let args = Array(CommandLine.arguments.dropFirst())
let images = args.dropFirst().map { path -> CGImage in
    guard let data = FileManager.default.contents(atPath: path),
          let image = NSBitmapImageRep(data: data)?.cgImage else { fatalError("cannot read \(path)") }
    return image
}
let gap = 28, radius: CGFloat = 24
let width = images.reduce(0) { $0 + $1.width } + gap * (images.count - 1)
let height = images.map(\.height).max() ?? 0
let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
var x = 0
for image in images {
    let frame = CGRect(x: x, y: height - image.height, width: image.width, height: image.height)
    context.saveGState()
    context.addPath(CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil))
    context.clip()
    context.draw(image, in: frame)
    context.restoreGState()
    context.addPath(CGPath(roundedRect: frame.insetBy(dx: 1, dy: 1), cornerWidth: radius, cornerHeight: radius, transform: nil))
    context.setStrokeColor(CGColor(gray: 0.5, alpha: 0.5))
    context.setLineWidth(2)
    context.strokePath()
    x += image.width + gap
}
let png = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
try png.write(to: URL(fileURLWithPath: args[0]))
