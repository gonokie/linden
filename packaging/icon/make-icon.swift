// Linden — open-source file organizer for macOS
// Copyright (C) 2026 Linden contributors
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Draws Linden's app icon: an abstract leaf, split into two tones, with a
// small tree inside, on a dark tile. Run
// `swift packaging/icon/make-icon.swift <out.png>` for the 1024×1024 master;
// scripts/make-icon.sh turns it into Linden.icns.
//
// Palette: background #111512, surface #1D2921, accent #69D99A,
// foreground #DCE8DF.

import AppKit

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <out.png>\n".utf8))
    exit(64)
}

let size = 1024
let space = CGColorSpace(name: CGColorSpace.displayP3)!
let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255,
                                           CGFloat(hex & 0xFF) / 255, alpha])!
}

let background: UInt32 = 0x111512
let surface: UInt32 = 0x1D2921
let accent: UInt32 = 0x69D99A
let foreground: UInt32 = 0xDCE8DF

// The tile: macOS icon grid, an 824-point body centred in 1024.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let tile = NSBezierPath(roundedRect: body, xRadius: 186, yRadius: 186).cgPath

context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.35))
context.addPath(tile)
context.setFillColor(color(background))
context.fillPath()
context.restoreGState()

context.saveGState()
context.addPath(tile)
context.clip()
let tileShade = CGGradient(colorsSpace: space, colors: [color(surface), color(background)] as CFArray, locations: [0, 1])!
context.drawLinearGradient(tileShade, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
// A faint green glow behind the leaf.
let glow = CGGradient(colorsSpace: space, colors: [color(accent, 0.16), color(accent, 0)] as CFArray, locations: [0, 1])!
context.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 540), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 540), endRadius: 420, options: [])
context.restoreGState()

// The leaf: a symmetrical drop, pointed at the top, round at the bottom.
context.translateBy(x: 512, y: 500)
let top = CGPoint(x: 0, y: 330)
let centre = CGPoint(x: 0, y: -95)
let radius: CGFloat = 235
let leaf = CGMutablePath()
leaf.move(to: top)
leaf.addCurve(to: CGPoint(x: radius, y: centre.y), control1: CGPoint(x: 70, y: 270),
              control2: CGPoint(x: radius, y: centre.y + 170))
leaf.addArc(center: centre, radius: radius, startAngle: 0, endAngle: .pi, clockwise: true)
leaf.addCurve(to: top, control1: CGPoint(x: -radius, y: centre.y + 170), control2: CGPoint(x: -70, y: 270))
leaf.closeSubpath()

context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -10), blur: 30, color: color(0x000000, 0.4))
context.addPath(leaf)
context.setFillColor(color(accent))
context.fillPath()
context.restoreGState()

// Two tones: the right half lighter, mixed towards the foreground.
context.saveGState()
context.addPath(leaf)
context.clip()
context.setFillColor(color(foreground, 0.32))
context.fill(CGRect(x: 0, y: -400, width: 400, height: 800))
let leafShade = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, 0.10), color(0xFFFFFF, 0)] as CFArray,
                           locations: [0, 1])!
context.drawLinearGradient(leafShade, start: CGPoint(x: 0, y: 330), end: CGPoint(x: 0, y: -330), options: [])
context.restoreGState()

// The tree: a trunk down the middle and three pairs of branches.
context.saveGState()
context.addPath(leaf)
context.clip()
context.setStrokeColor(color(surface))
context.setLineCap(.round)
context.setLineJoin(.round)
context.setLineWidth(34)
let tree = CGMutablePath()
tree.move(to: CGPoint(x: 0, y: 150))
tree.addLine(to: CGPoint(x: 0, y: -400))
for y: CGFloat in [95, 0, -95] {
    tree.move(to: CGPoint(x: -88, y: y - 62))
    tree.addLine(to: CGPoint(x: 0, y: y))
    tree.addLine(to: CGPoint(x: 88, y: y - 62))
}
context.addPath(tree)
context.strokePath()
context.restoreGState()

let image = context.makeImage()!
try! NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
