// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Draws Linden's app icon: a linden leaf on a green macOS-style rounded
// square. Run `swift packaging/icon/make-icon.swift <out.png>` to make the
// 1024×1024 master; scripts/make-icon.sh turns it into Linden.icns.

import AppKit

let size: CGFloat = 1024
guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <out.png>\n".utf8))
    exit(64)
}

let space = CGColorSpace(name: CGColorSpace.displayP3)!
let context = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255,
                                           CGFloat(hex & 0xFF) / 255, alpha])!
}

// macOS icon grid: an 824-point body centred in 1024, continuous corners.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = NSBezierPath(roundedRect: body, xRadius: 186, yRadius: 186).cgPath

// Soft shadow under the body.
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.28))
context.addPath(squircle)
context.setFillColor(color(0x1F6B45))
context.fillPath()
context.restoreGState()

// Body: deep green to fresh green, top lighter.
context.saveGState()
context.addPath(squircle)
context.clip()
let background = CGGradient(colorsSpace: space, colors: [color(0x5BC27A), color(0x2E8B57), color(0x17583A)] as CFArray,
                            locations: [0, 0.55, 1])!
context.drawLinearGradient(background, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
// A gentle highlight across the top.
let shine = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, 0.18), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
context.drawLinearGradient(shine, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 600), options: [])
context.restoreGState()

// The leaf: heart-shaped base, pointed tip, tilted a little.
context.saveGState()
context.translateBy(x: 518, y: 512)
context.rotate(by: -0.38)
context.scaleBy(x: 0.84, y: 0.84)

let leaf = CGMutablePath()
let tip = CGPoint(x: 0, y: 360)
let notch = CGPoint(x: 0, y: -235)
leaf.move(to: tip)
// Right half: tip → widest point → round lobe → notch at the stalk.
leaf.addCurve(to: CGPoint(x: 265, y: -40), control1: CGPoint(x: 55, y: 255), control2: CGPoint(x: 305, y: 175))
leaf.addCurve(to: notch, control1: CGPoint(x: 250, y: -230), control2: CGPoint(x: 60, y: -300))
// Left half, slightly smaller lobe (linden leaves are lopsided).
leaf.addCurve(to: CGPoint(x: -250, y: -20), control1: CGPoint(x: -70, y: -290), control2: CGPoint(x: -245, y: -215))
leaf.addCurve(to: tip, control1: CGPoint(x: -270, y: 170), control2: CGPoint(x: -55, y: 255))
leaf.closeSubpath()

context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x0B3321, 0.35))
context.addPath(leaf)
context.setFillColor(color(0xF4FBEF))
context.fillPath()
context.restoreGState()

// Shade the leaf faintly so it isn't flat.
context.saveGState()
context.addPath(leaf)
context.clip()
let leafShade = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, 0), color(0xB9DDB0, 0.55)] as CFArray,
                           locations: [0, 1])!
context.drawLinearGradient(leafShade, start: CGPoint(x: -200, y: 300), end: CGPoint(x: 200, y: -260), options: [])

// Veins: the midrib, then pairs of side veins.
context.setStrokeColor(color(0x2E8B57, 0.85))
context.setLineCap(.round)
context.setLineWidth(16)
let midrib = CGMutablePath()
midrib.move(to: CGPoint(x: 0, y: -300))
midrib.addQuadCurve(to: CGPoint(x: 0, y: 300), control: CGPoint(x: 18, y: 0))
context.addPath(midrib)
context.strokePath()

context.setLineWidth(10)
let veins: [(start: CGFloat, end: CGPoint, bend: CGPoint)] = [
    (-150, CGPoint(x: 215, y: -95), CGPoint(x: 110, y: -150)),
    (-60, CGPoint(x: 225, y: 45), CGPoint(x: 120, y: -30)),
    (40, CGPoint(x: 185, y: 170), CGPoint(x: 100, y: 80)),
    (140, CGPoint(x: 110, y: 260), CGPoint(x: 60, y: 180)),
]
for vein in veins {
    for side: CGFloat in [1, -1] {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 6, y: vein.start))
        path.addQuadCurve(to: CGPoint(x: vein.end.x * side * 0.95, y: vein.end.y - (side < 0 ? 10 : 0)),
                          control: CGPoint(x: vein.bend.x * side, y: vein.bend.y))
        context.addPath(path)
    }
}
context.strokePath()
context.restoreGState()

// The stalk.
context.setStrokeColor(color(0xF4FBEF))
context.setLineWidth(22)
context.setLineCap(.round)
let stalk = CGMutablePath()
stalk.move(to: CGPoint(x: 0, y: -235))
stalk.addQuadCurve(to: CGPoint(x: -40, y: -355), control: CGPoint(x: 0, y: -310))
context.addPath(stalk)
context.strokePath()
context.restoreGState()

let image = context.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
