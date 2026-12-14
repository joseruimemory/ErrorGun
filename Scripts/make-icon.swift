#!/usr/bin/env swift
// Generates the minimalist public fallback icon for ErrorGun (Resources/PublicIcon/AppIcon.icon and docs/icon.png).
import AppKit
import CoreGraphics
import Foundation

func renderIcon(size: Int, dark: Bool) -> Data {
    let s = CGFloat(size)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    // Background tile (full-bleed for Icon Composer squircle masking)
    let bg = dark ? CGColor(srgbRed: 0.125, green: 0.128, blue: 0.138, alpha: 1)
                  : CGColor(srgbRed: 0.922, green: 0.916, blue: 0.900, alpha: 1)
    ctx.setFillColor(bg)
    ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))

    let ink = dark ? CGColor(srgbRed: 0.90, green: 0.90, blue: 0.88, alpha: 1)
                   : CGColor(srgbRed: 0.14, green: 0.14, blue: 0.14, alpha: 1)
    let soft = dark ? CGColor(srgbRed: 0.90, green: 0.90, blue: 0.88, alpha: 0.28)
                    : CGColor(srgbRed: 0.14, green: 0.14, blue: 0.14, alpha: 0.22)
    let vermilion = CGColor(srgbRed: 0.85, green: 0.27, blue: 0.22, alpha: 1)
    let amber = CGColor(srgbRed: 0.84, green: 0.63, blue: 0.23, alpha: 1)

    // Minimalist fractured sensor-tile grid (3×3 tiles with one shifted fault strip)
    let pad = s * 0.19
    let gap = s * 0.035
    let tile = (s - pad * 2 - gap * 2) / 3.0

    for row in 0..<3 {
        for col in 0..<3 {
            let xShift: CGFloat = (row == 1) ? s * 0.045 : 0
            let yShift: CGFloat = (row == 2 && col == 1) ? -s * 0.025 : 0
            let rect = CGRect(
                x: pad + CGFloat(col) * (tile + gap) + xShift,
                y: pad + CGFloat(row) * (tile + gap) + yShift,
                width: tile,
                height: tile
            )
            if row == 1 && col == 1 {
                ctx.setFillColor(vermilion)
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: s * 0.024, cornerHeight: s * 0.024, transform: nil))
                ctx.fillPath()
            } else if row == 2 && col == 0 {
                ctx.setFillColor(amber)
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: s * 0.024, cornerHeight: s * 0.024, transform: nil))
                ctx.fillPath()
            } else if row == 1 {
                ctx.setFillColor(ink)
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: s * 0.024, cornerHeight: s * 0.024, transform: nil))
                ctx.fillPath()
            } else {
                ctx.setStrokeColor(soft)
                ctx.setLineWidth(s * 0.02)
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: s * 0.024, cornerHeight: s * 0.024, transform: nil))
                ctx.strokePath()
            }
        }
    }

    let img = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: img)
    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let root = URL(fileURLWithPath: fm.currentDirectoryPath)
let iconDir = root.appendingPathComponent("Resources/PublicIcon/AppIcon.icon/Assets")
let docsDir = root.appendingPathComponent("docs")
try fm.createDirectory(at: iconDir, withIntermediateDirectories: true)
try fm.createDirectory(at: docsDir, withIntermediateDirectories: true)

let lightData = renderIcon(size: 1024, dark: false)
let darkData = renderIcon(size: 1024, dark: true)
try lightData.write(to: iconDir.appendingPathComponent("ErrorGun_Light.png"))
try darkData.write(to: iconDir.appendingPathComponent("ErrorGun_Dark.png"))

let previewData = renderIcon(size: 256, dark: false)
try previewData.write(to: docsDir.appendingPathComponent("icon.png"))

let iconJSON = """
{
  "fill" : {
    "automatic-gradient" : "srgb:0.922,0.916,0.900,1.000"
  },
  "groups" : [
    {
      "layers" : [
        {
          "image-name" : "ErrorGun_Light.png",
          "image-name-specializations" : [
            {
              "value" : "ErrorGun_Light.png"
            },
            {
              "appearance" : "dark",
              "value" : "ErrorGun_Dark.png"
            }
          ],
          "name" : "ErrorGun"
        }
      ],
      "shadow" : {
        "kind" : "neutral",
        "opacity" : 0.0
      }
    }
  ],
  "supported-platforms" : {
    "circles" : [
      "watchOS"
    ],
    "squares" : "shared"
  }
}
"""
try iconJSON.write(
    to: root.appendingPathComponent("Resources/PublicIcon/AppIcon.icon/icon.json"),
    atomically: true,
    encoding: .utf8
)
print("Generated Resources/PublicIcon/AppIcon.icon and docs/icon.png")
