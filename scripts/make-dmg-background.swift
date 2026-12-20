#!/usr/bin/env swift
//
// Zeichnet den Hintergrund des Disk-Images.
// Aufruf: swift scripts/make-dmg-background.swift <icon.svg> <ziel.png>
//
// Das Bild trägt die Anleitung: links liegt die App, rechts der Ordner Programme, dazwischen
// ein Pfeil, darunter der Hinweis zum ersten Öffnen. Das Icon oben links kommt aus derselben
// SVG-Vorlage wie das Icon der App.
//
// Masse und Positionen gehören zu scripts/dmg-settings.py: das Bild ist so gross wie der
// Inhalt des Fensters, der Pfeil liegt zwischen den beiden Icon-Positionen.

import AppKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let arguments = CommandLine.arguments
guard arguments.count == 3 else { fail("usage: make-dmg-background.swift <icon.svg> <output.png>") }
guard let icon = NSImage(contentsOfFile: arguments[1]) else { fail("cannot read \(arguments[1])") }

let width = 640
let height = 400
// Höhe der Icon-Mitten, von oben gemessen wie in dmg-settings.py.
let iconRow = 190.0

// Ein Pixel je Punkt und ohne Alphakanal: Finder zeigt ein Hintergrundbild nur, wenn es
// deckend ist und genau die Grösse des Fensterinhalts hat.
guard let space = CGColorSpace(name: CGColorSpace.sRGB), let canvas = CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
) else { fail("cannot create the bitmap") }
let context = NSGraphicsContext(cgContext: canvas, flipped: false)

func color(_ hex: UInt32) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: 1
    )
}

func draw(_ text: String, x: Double, top: Double, size: Double, weight: NSFont.Weight, _ hex: UInt32, centered: Bool) {
    let string = NSAttributedString(string: text, attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color(hex),
    ])
    let bounds = string.size()
    string.draw(at: NSPoint(x: centered ? x - bounds.width / 2 : x, y: Double(height) - top - bounds.height))
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
context.imageInterpolation = .high

// Ruhige helle Fläche, die Farben des Icons nur im Pfeil und in der Kopfzeile.
color(0xF3F5F8).setFill()
NSRect(x: 0, y: 0, width: width, height: height).fill()

icon.draw(in: NSRect(x: 24, y: Double(height) - 24 - 40, width: 40, height: 40), from: .zero, operation: .sourceOver, fraction: 1)
draw("LatchFold", x: 74, top: 24, size: 17, weight: .semibold, 0x1F2A37, centered: false)
draw("Drag LatchFold onto the Applications folder", x: 74, top: 46, size: 12, weight: .regular, 0x5B6775, centered: false)

// Pfeil von der App zum Ordner Programme.
let arrowY = Double(height) - iconRow
let arrow = NSBezierPath()
arrow.move(to: NSPoint(x: 268, y: arrowY - 5))
arrow.line(to: NSPoint(x: 346, y: arrowY - 5))
arrow.line(to: NSPoint(x: 346, y: arrowY - 16))
arrow.line(to: NSPoint(x: 372, y: arrowY))
arrow.line(to: NSPoint(x: 346, y: arrowY + 16))
arrow.line(to: NSPoint(x: 346, y: arrowY + 5))
arrow.line(to: NSPoint(x: 268, y: arrowY + 5))
arrow.close()
color(0xF2A93B).setFill()
arrow.fill()

// Der erste Start: der Build ist nicht notarisiert, macOS fragt einmal nach.
draw("First launch: macOS blocks the app once, because it is not notarized.", x: Double(width) / 2, top: 318,
     size: 12, weight: .medium, 0x1F2A37, centered: true)
draw("Open System Settings > Privacy & Security, scroll down, click \"Open Anyway\".", x: Double(width) / 2, top: 338,
     size: 12, weight: .regular, 0x5B6775, centered: true)
draw("Later updates install themselves from inside the app.", x: Double(width) / 2, top: 358,
     size: 12, weight: .regular, 0x5B6775, centered: true)

NSGraphicsContext.restoreGraphicsState()

guard let image = canvas.makeImage(),
      let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
else { fail("cannot encode the image") }
do {
    try png.write(to: URL(fileURLWithPath: arguments[2]))
} catch {
    fail("cannot write \(arguments[2]): \(error.localizedDescription)")
}
print("wrote \(arguments[2]) (\(width)x\(height))")
