#!/usr/bin/env swift
// Fits Assets/AppIcon.png to the shape macOS expects and writes AppIcon.icns.
//
//     swift scripts/make-icon.swift Assets/AppIcon.png Assets/AppIcon.icns
//
// Recent versions of macOS put any icon with another outline inside a grey
// frame, so the artwork is enlarged to cover Apple's 824-point rounded square
// on the 1024-point canvas.
import AppKit
import SwiftUI

let source = NSBitmapImageRep(
    data: try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))!.cgImage!
/// The opaque part of the artwork, from the bottom left.
let art = CGRect(x: 30, y: 28, width: 962, height: 964)
let square = CGRect(x: 100, y: 100, width: 824, height: 824)
let shape = RoundedRectangle(cornerRadius: 185.4, style: .continuous).path(in: square).cgPath

let iconset = FileManager.default.temporaryDirectory
    .appendingPathComponent("\(UUID().uuidString).iconset")
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: iconset) }

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let context = CGContext(
            data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .high
        context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        context.addPath(shape)
        context.clip()
        // The artwork's corners are rounder than Apple's. Larger copies
        // underneath fill the difference with its own background.
        for zoom in stride(from: 1.36, through: 1.0, by: -0.02) {
            let s = square.width / art.width * zoom
            context.draw(source, in: CGRect(
                x: square.midX - art.midX * s, y: square.midY - art.midY * s,
                width: 1024 * s, height: 1024 * s))
        }
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try! NSBitmapImageRep(cgImage: context.makeImage()!)
            .representation(using: .png, properties: [:])!
            .write(to: iconset.appendingPathComponent(name))
    }
}

let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", iconset.path, "-o", CommandLine.arguments[2]]
try! tool.run()
tool.waitUntilExit()
exit(tool.terminationStatus)
