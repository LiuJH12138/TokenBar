#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Darwin
import Foundation

struct IconError: Error, CustomStringConvertible {
    let description: String
}

func renderIcon(pixelSize: Int) throws -> Data {
    let s = CGFloat(pixelSize)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw IconError(description: "Failed to create a \(pixelSize)px drawing context")
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    func gradient(_ colors: [CGColor], locations: [CGFloat]? = nil) throws -> CGGradient {
        guard let result = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: locations) else {
            throw IconError(description: "Failed to create a gradient for the \(pixelSize)px image")
        }
        return result
    }

    // macOS HIG standard inset (~9.8% each side)
    let inset = s * 0.098
    let bodyRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = bodyRect.width * 0.228
    let squirclePath = CGPath(roundedRect: bodyRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Soft outer drop shadow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.018),
        blur: s * 0.045,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35)
    )
    ctx.addPath(squirclePath)
    ctx.setFillColor(CGColor(red: 0.08, green: 0.09, blue: 0.13, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle body
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()

    // Deep obsidian-graphite Apple gradient background
    let bgColors = [
        CGColor(red: 0.15, green: 0.17, blue: 0.23, alpha: 1.0),
        CGColor(red: 0.08, green: 0.09, blue: 0.13, alpha: 1.0),
        CGColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1.0),
    ]
    ctx.drawLinearGradient(
        try gradient(bgColors, locations: [0.0, 0.55, 1.0]),
        start: CGPoint(x: s * 0.5, y: bodyRect.maxY),
        end: CGPoint(x: s * 0.5, y: bodyRect.minY),
        options: []
    )

    // Subtle radial ambient glow (top-left emerald, bottom-right azure)
    let topGlowColors = [
        CGColor(red: 0.20, green: 0.85, blue: 0.58, alpha: 0.20),
        CGColor(red: 0.20, green: 0.85, blue: 0.58, alpha: 0.0),
    ]
    let topCenter = CGPoint(x: bodyRect.minX + bodyRect.width * 0.28, y: bodyRect.maxY - bodyRect.height * 0.25)
    ctx.drawRadialGradient(
        try gradient(topGlowColors),
        startCenter: topCenter,
        startRadius: 0,
        endCenter: topCenter,
        endRadius: bodyRect.width * 0.68,
        options: []
    )

    let bottomGlowColors = [
        CGColor(red: 0.28, green: 0.58, blue: 1.0, alpha: 0.22),
        CGColor(red: 0.28, green: 0.58, blue: 1.0, alpha: 0.0),
    ]
    let bottomCenter = CGPoint(x: bodyRect.maxX - bodyRect.width * 0.24, y: bodyRect.minY + bodyRect.height * 0.26)
    ctx.drawRadialGradient(
        try gradient(bottomGlowColors),
        startCenter: bottomCenter,
        startRadius: 0,
        endCenter: bottomCenter,
        endRadius: bodyRect.width * 0.65,
        options: []
    )

    // Frosted glass inner card plate
    let plateInset = bodyRect.width * 0.135
    let plateRect = bodyRect.insetBy(dx: plateInset, dy: plateInset * 1.15)
    let plateRadius = plateRect.width * 0.20
    let platePath = CGPath(roundedRect: plateRect, cornerWidth: plateRadius, cornerHeight: plateRadius, transform: nil)

    ctx.addPath(platePath)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.065))
    ctx.fillPath()

    ctx.addPath(platePath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.16))
    ctx.setLineWidth(max(1, s * 0.004))
    ctx.strokePath()

    // Draw two luminous quota bars inside plate
    let barWidth = plateRect.width * 0.74
    let barHeight = plateRect.height * 0.165
    let barX = plateRect.midX - barWidth * 0.5
    let topBarY = plateRect.midY + plateRect.height * 0.075
    let bottomBarY = plateRect.midY - plateRect.height * 0.075 - barHeight

    func drawQuotaBar(
        y: CGFloat,
        fillFraction: CGFloat,
        markerFraction: CGFloat,
        startColor: CGColor,
        endColor: CGColor
    ) throws {
        let trackRect = CGRect(x: barX, y: y, width: barWidth, height: barHeight)
        let trackRadius = barHeight * 0.5
        let trackPath = CGPath(roundedRect: trackRect, cornerWidth: trackRadius, cornerHeight: trackRadius, transform: nil)

        // Track background
        ctx.addPath(trackPath)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.13))
        ctx.fillPath()

        // Fill capsule
        let fillW = max(barHeight, barWidth * fillFraction)
        let fillRect = CGRect(x: barX, y: y, width: fillW, height: barHeight)
        let fillPath = CGPath(roundedRect: fillRect, cornerWidth: trackRadius, cornerHeight: trackRadius, transform: nil)

        ctx.saveGState()
        ctx.addPath(fillPath)
        ctx.clip()
        ctx.drawLinearGradient(
            try gradient([startColor, endColor]),
            start: CGPoint(x: fillRect.minX, y: fillRect.midY),
            end: CGPoint(x: fillRect.maxX, y: fillRect.midY),
            options: []
        )
        // Soft top highlight on capsule
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.22))
        ctx.fill(CGRect(x: fillRect.minX, y: fillRect.midY + barHeight * 0.12, width: fillRect.width, height: barHeight * 0.35))
        ctx.restoreGState()

        // Pace vertical tick mark (signature TokenBar motif)
        let tickW = max(1.5, s * 0.015)
        let tickH = barHeight * 1.42
        let tickX = barX + barWidth * markerFraction - tickW * 0.5
        let tickY = y - (tickH - barHeight) * 0.5
        let tickRect = CGRect(x: tickX, y: tickY, width: tickW, height: tickH)
        let tickPath = CGPath(roundedRect: tickRect, cornerWidth: tickW * 0.5, cornerHeight: tickW * 0.5, transform: nil)

        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: s * 0.014, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.55))
        ctx.addPath(tickPath)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.96))
        ctx.fillPath()
        ctx.restoreGState()
    }

    // Top bar: ChatGPT emerald/mint (74% left, marker at 50%)
    try drawQuotaBar(
        y: topBarY,
        fillFraction: 0.74,
        markerFraction: 0.50,
        startColor: CGColor(red: 0.15, green: 0.78, blue: 0.52, alpha: 1.0),
        endColor: CGColor(red: 0.34, green: 0.94, blue: 0.68, alpha: 1.0)
    )

    // Bottom bar: Gemini sapphire/cyan (58% left, marker at 32%)
    try drawQuotaBar(
        y: bottomBarY,
        fillFraction: 0.58,
        markerFraction: 0.32,
        startColor: CGColor(red: 0.24, green: 0.52, blue: 1.0, alpha: 1.0),
        endColor: CGColor(red: 0.48, green: 0.78, blue: 1.0, alpha: 1.0)
    )

    // Top specular glass rim highlight on squircle
    let rimRect = bodyRect.insetBy(dx: max(1, s * 0.004), dy: max(1, s * 0.004))
    let rimPath = CGPath(roundedRect: rimRect, cornerWidth: cornerRadius - s * 0.004, cornerHeight: cornerRadius - s * 0.004, transform: nil)
    ctx.addPath(rimPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.19))
    ctx.setLineWidth(max(1, s * 0.006))
    ctx.strokePath()

    ctx.restoreGState()

    guard let image = ctx.makeImage() else {
        throw IconError(description: "Failed to render the \(pixelSize)px image")
    }
    let bitmap = NSBitmapImageRep(cgImage: image)
    guard let pngData = bitmap.representation(using: .png, properties: [:]) else {
        throw IconError(description: "Failed to encode the \(pixelSize)px PNG")
    }
    return pngData
}

func removeTemporaryItem(_ url: URL) {
    do {
        try FileManager.default.removeItem(at: url)
    } catch {
        fputs("Warning: Failed to clean up \(url.path): \(error)\n", stderr)
    }
}

func generateIcon(at output: URL) throws {
    let files = FileManager.default
    let iconset = files.temporaryDirectory.appendingPathComponent("TokenBarIcon-\(UUID()).iconset")
    try files.createDirectory(at: iconset, withIntermediateDirectories: false)
    defer { removeTemporaryItem(iconset) }

    for size in [16, 32, 128, 256, 512] {
        let name = "icon_\(size)x\(size)"
        try renderIcon(pixelSize: size).write(to: iconset.appendingPathComponent("\(name).png"))
        try renderIcon(pixelSize: size * 2).write(to: iconset.appendingPathComponent("\(name)@2x.png"))
    }

    let parent = output.deletingLastPathComponent()
    try files.createDirectory(at: parent, withIntermediateDirectories: true)
    let temporary = parent.appendingPathComponent(".TokenBarIcon-\(UUID()).icns")
    defer {
        if files.fileExists(atPath: temporary.path) { removeTemporaryItem(temporary) }
    }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    process.arguments = ["-c", "icns", iconset.path, "-o", temporary.path]
    try process.run()
    process.waitUntilExit()
    guard process.terminationReason == .exit, process.terminationStatus == 0 else {
        throw IconError(description: "iconutil failed with status \(process.terminationStatus)")
    }
    guard try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 > 0 else {
        throw IconError(description: "iconutil produced an empty icon")
    }
    // A same-directory rename replaces an existing icon without unlinking it first.
    guard Darwin.rename(temporary.path, output.path) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: output.path])
    }
}

do {
    guard CommandLine.arguments.count == 2, !CommandLine.arguments[1].isEmpty else {
        throw IconError(description: "Usage: generate_icon.swift <output-icns-path>")
    }
    let output = URL(fileURLWithPath: CommandLine.arguments[1])
    try generateIcon(at: output)
    print("Generated icon at \(output.path)")
} catch {
    fputs("Error: \(error)\n", stderr)
    exit(1)
}
