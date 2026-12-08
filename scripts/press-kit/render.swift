// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Renders the press kit in press/ and the README pictures in photos/.
//
//     swift scripts/press-kit/render.swift              every picture, icon and logo
//     swift scripts/press-kit/render.swift <name>...    only these pictures of press/scenes.json
//
// The panel is the app's own, drawn by its Debug build from an isolated history; the icons come from
// Deck/Resources/deck.icon. Needs macOS 26 or later, Xcode with Icon Composer, Rust, a Retina main display,
// a network connection for link cards, and cwebp and cjpeg (brew install webp jpeg-turbo).

import AppKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - Files

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let press = root.appending(path: "press")
let sources = press.appending(path: "sources")
let derivedData = root.appending(path: "build/press-kit")
let bundleIdentifier = "com.yuzeguitar.Deck.presskit"
let work = FileManager.default.temporaryDirectory.appending(path: "deck-press-kit-\(ProcessInfo.processInfo.processIdentifier)")

/// Gmail takes 25 MB of attachments after encoding, which adds a third.
let sizeLimit = 18_000_000

struct Manifest: Decodable {
    struct Clip: Codable {
        var app: String
        var appName: String
        var age: Int
        var text: String?
        var files: [String]?
    }

    struct Turn: Codable {
        var question: String
        var search: String?
        var answer: String
    }

    struct Picture: Decodable {
        var name: String
        var width: Int
        var height: Int
        var appearance: String
        /// Left edge, top edge and width of the part of the painting behind the panel, as fractions.
        var painting: [Double]
        /// The icon, the name and the tagline above the panel.
        var title: Bool?
        var cards: Int?
        var search: String?
        var queued: Int?
        /// Also written for the README, with rounded corners.
        var readme: String?
        var clips: [String]
        /// The conversation of a picture of the chat window.
        var chat: [Turn]?
        /// The conversation of a picture of deckclip in a terminal.
        var terminal: [Turn]?
    }

    /// The Liquid Glass slider in System Settings > Appearance, from 0 (clear) to 1 (tinted).
    var glassTint: Double
    var clips: [String: Clip]
    var pictures: [Picture]
}

/// The scene file that Deck/App/Checks/PanelPicture.swift reads.
struct Scene: Encodable {
    var backdrop: String
    var width: Int
    var height: Int
    var dark: Bool
    var cards: Int?
    var search: String?
    var queued: Int?
    var clips: [Manifest.Clip]
    var chat: [Manifest.Turn]?
    var terminal: [Manifest.Turn]?
    var deckclip: String?
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("render.swift: \(message)\n".utf8))
    try? FileManager.default.removeItem(at: work)
    exit(1)
}

func run(_ tool: String, _ arguments: [String], environment: [String: String] = [:]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [tool] + arguments
    process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
    let log = work.appending(path: "log.txt")
    FileManager.default.createFile(atPath: log.path, contents: nil)
    let handle = try FileHandle(forWritingTo: log)
    process.standardOutput = handle
    process.standardError = handle
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        let lines = text.split(separator: "\n")
        let errors = lines.filter { $0.contains("error:") || $0.contains("MEMOPT_FAIL") }
        fail("\(tool) failed\n" + (errors.isEmpty ? lines.suffix(20) : errors.prefix(20)).joined(separator: "\n"))
    }
}

// MARK: - Images

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

/// Draws with the origin at the top left corner, in pixels.
func draw(width: Int, height: Int, opaque: Bool, _ body: (CGRect) -> Void) -> CGImage {
    let alpha: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB, bitmapInfo: alpha.rawValue
    )!
    context.interpolationQuality = .high
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: 1, y: -1)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    body(CGRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.current = nil
    return context.makeImage()!
}

func image(_ url: URL) -> NSImage {
    guard let data = try? Data(contentsOf: url), let image = NSImage(data: data) else { fail("cannot read \(url.lastPathComponent)") }
    return image
}

func place(_ image: NSImage, in rect: CGRect) {
    image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
}

/// Writes the pixels and the colour profile, without the EXIF block that ImageIO adds.
func writePNG(_ image: CGImage, to url: URL) throws {
    let encoded = NSMutableData()
    let destination = CGImageDestinationCreateWithData(encoded, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fail("cannot write \(url.lastPathComponent)") }
    let data = encoded as Data
    var offset = 8
    var result = data[..<offset]
    while offset < data.count {
        let end = offset + 12 + data[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
        if data[offset + 4..<offset + 8] != Data("eXIf".utf8) { result += data[offset..<end] }
        offset = end
    }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try result.write(to: url)
}

/// ImageIO halves the colour resolution of a JPEG, which blurs coloured text; cjpeg keeps all of it.
func writeJPEG(_ image: CGImage, to url: URL) throws {
    let pixmap = work.appending(path: "jpeg.ppm"), profile = work.appending(path: "sRGB.icc")
    let opaque = draw(width: image.width, height: image.height, opaque: true) {
        place(NSImage(cgImage: image, size: $0.size), in: $0)
    }
    let pixels = opaque.dataProvider!.data! as Data
    var ppm = Data("P6\n\(opaque.width) \(opaque.height)\n255\n".utf8)
    ppm.reserveCapacity(ppm.count + opaque.width * opaque.height * 3)
    pixels.withUnsafeBytes { bytes in
        for y in 0..<opaque.height {
            for x in 0..<opaque.width {
                let offset = y * opaque.bytesPerRow + x * 4
                ppm.append(contentsOf: bytes[offset..<offset + 3])
            }
        }
    }
    try ppm.write(to: pixmap)
    try (sRGB.copyICCData()! as Data).write(to: profile)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try run("cjpeg", [
        "-quality", "97", "-sample", "1x1", "-optimize", "-progressive", "-icc", profile.path, "-outfile", url.path, pixmap.path,
    ])
}

func writeWebP(_ image: CGImage, width: Int, to url: URL, cornerRadius: CGFloat = 0) throws {
    let height = image.height * width / image.width
    let scaled = draw(width: width, height: height, opaque: cornerRadius == 0) { bounds in
        NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).addClip()
        place(NSImage(cgImage: image, size: bounds.size), in: bounds)
    }
    let png = work.appending(path: "webp.png")
    try writePNG(scaled, to: png)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try run("cwebp", ["-quiet", "-q", "90", "-m", "6", "-sharp_yuv", "-metadata", "none", png.path, "-o", url.path])
}

// MARK: - Logo

/// An outline from press/sources in one colour.
func lettering(_ name: String, _ color: NSColor) -> NSImage {
    let outline = image(sources.appending(path: name))
    return NSImage(size: outline.size, flipped: false) { bounds in
        outline.draw(in: bounds)
        color.set()
        bounds.fill(using: .sourceAtop)
        return true
    }
}

/// The icon and the name side by side, centred on `center`.
func placeLogo(icon: NSImage, color: NSColor, height: CGFloat, center: CGPoint) {
    let name = lettering("wordmark.svg", color)
    let nameHeight = height * 0.6
    let nameWidth = nameHeight * name.size.width / name.size.height
    let gap = height * 0.34
    let left = center.x - (height + gap + nameWidth) / 2
    place(icon, in: CGRect(x: left, y: center.y - height / 2, width: height, height: height))
    place(name, in: CGRect(x: left + height + gap, y: center.y - nameHeight / 2, width: nameWidth, height: nameHeight))
}

func renderIcons() throws -> (light: NSImage, dark: NSImage) {
    let developer = URL(fileURLWithPath: try capture("xcode-select", ["-p"]))
    let tool = developer.deletingLastPathComponent().appending(path: "Applications/Icon Composer.app/Contents/Executables/ictool")
    func icon(_ rendition: String, _ name: String) throws -> NSImage {
        let exported = work.appending(path: "\(name).png")
        try run(tool.path, [
            root.appending(path: "Deck/Resources/deck.icon").path, "--export-image", "--output-file", exported.path,
            "--platform", "macOS", "--rendition", rendition, "--width", "1024", "--height", "1024", "--scale", "1",
            "--design-generation", "26",
        ])
        let source = image(exported)
        let result = draw(width: 1024, height: 1024, opaque: false) { place(source, in: $0) }
        try writePNG(result, to: press.appending(path: "icon/\(name).png"))
        return NSImage(cgImage: result, size: NSSize(width: 1024, height: 1024))
    }
    return (try icon("Default", "deck-icon-light"), try icon("Dark", "deck-icon-dark"))
}

func renderLogos(_ icons: (light: NSImage, dark: NSImage)) throws {
    let ink = NSColor(srgbRed: 0x15 / 255, green: 0x16 / 255, blue: 0x1A / 255, alpha: 1)
    for (name, icon, color) in [("on-light", icons.dark, ink), ("on-dark", icons.light, NSColor.white)] {
        let logo = draw(width: 2400, height: 800, opaque: false) { bounds in
            placeLogo(icon: icon, color: color, height: 560, center: CGPoint(x: bounds.midX, y: bounds.midY))
        }
        try writePNG(logo, to: press.appending(path: "logo/deck-logo-\(name).png"))
    }
    let outline = try String(contentsOf: sources.appending(path: "wordmark.svg"), encoding: .utf8)
    for (name, color) in [("on-light", "#15161A"), ("on-dark", "#FFFFFF")] {
        try outline.replacing("fill=\"#000000\"", with: "fill=\"\(color)\"")
            .write(to: press.appending(path: "logo/deck-wordmark-\(name).svg"), atomically: true, encoding: .utf8)
    }
}

func capture(_ tool: String, _ arguments: [String]) throws -> String {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [tool] + arguments
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

// MARK: - Pictures

func buildApp() throws -> URL {
    try run("xcodebuild", [
        "-project", root.appending(path: "Deck.xcodeproj").path, "-scheme", "Deck", "-configuration", "Debug",
        "-derivedDataPath", derivedData.path, "PRODUCT_BUNDLE_IDENTIFIER=\(bundleIdentifier)", "CODE_SIGNING_ALLOWED=NO", "build",
    ])
    return derivedData.appending(path: "Build/Products/Debug/Deck.app/Contents/MacOS/Deck")
}

func buildDeckclip() throws -> String {
    try run("cargo", ["build", "--quiet", "--locked", "--release", "--manifest-path", root.appending(path: "deckclip/Cargo.toml").path, "-p", "deckclip"])
    return root.appending(path: "deckclip/target/release/deckclip").path
}

func renderBackdrop(_ picture: Manifest.Picture, icon: NSImage) -> CGImage {
    let painting = image(sources.appending(path: "alaskan-coast-range.jpg"))
    let scale = CGFloat(2)
    return draw(width: picture.width * 2, height: picture.height * 2, opaque: true) { bounds in
        let width = bounds.width / picture.painting[2]
        let height = width * painting.size.height / painting.size.width
        place(painting, in: CGRect(x: -width * picture.painting[0], y: -height * picture.painting[1], width: width, height: height))
        guard picture.title == true else { return }
        placeLogo(icon: icon, color: .white, height: 136 * scale, center: CGPoint(x: bounds.midX, y: 236 * scale))
        let tagline = lettering("tagline.svg", .white)
        let taglineHeight = 112 * scale
        let taglineWidth = taglineHeight * tagline.size.width / tagline.size.height
        place(tagline, in: CGRect(x: bounds.midX - taglineWidth / 2, y: 376 * scale, width: taglineWidth, height: taglineHeight))
    }
}

func render(_ picture: Manifest.Picture, _ manifest: Manifest, app: URL, icon: NSImage) throws {
    let folder = work.appending(path: picture.name)
    // deckclip's socket is under the home folder, and its path may have 103 characters.
    let home = picture.terminal == nil ? folder.appending(path: "home") : URL(filePath: "/tmp/deck-press-kit-\(getpid())")
    defer { if picture.terminal != nil { try? FileManager.default.removeItem(at: home) } }
    let storage = folder.appending(path: "storage")
    let desk = home.appending(path: "Documents")
    for directory in [storage, desk] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }

    let backdrop = folder.appending(path: "backdrop.png"), result = folder.appending(path: "result.png")
    try writePNG(renderBackdrop(picture, icon: icon), to: backdrop)

    let clips = try picture.clips.map { name in
        guard var clip = manifest.clips[name] else { fail("\(picture.name): no clip named \(name)") }
        clip.files = try clip.files?.map { file in
            let copy = desk.appending(path: file)
            if !FileManager.default.fileExists(atPath: copy.path) {
                if copy.pathExtension == "jpg" {
                    try FileManager.default.copyItem(at: sources.appending(path: "alaskan-coast-range.jpg"), to: copy)
                } else {
                    try Data(file.utf8).write(to: copy)
                }
            }
            return copy.path
        }
        return clip
    }
    let scene = Scene(
        backdrop: backdrop.path, width: picture.width, height: picture.height, dark: picture.appearance == "dark",
        cards: picture.cards, search: picture.search, queued: picture.queued, clips: clips, chat: picture.chat, terminal: picture.terminal,
        deckclip: picture.terminal == nil ? nil : try buildDeckclip()
    )
    let sceneFile = folder.appending(path: "scene.json")
    try JSONEncoder().encode(scene).write(to: sceneFile)

    // Arguments override preferences for this process only, so every Mac renders the same picture.
    try run(app.path, [
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-NSGlassTintAmount", "\(manifest.glassTint)",
        "-contextAwareEnabled", "NO", "-showAmbientBar", "YES", "-enableLinkPreview", "YES",
    ], environment: [
        "CFFIXED_USER_HOME": home.path, "DECK_MEMOPT_STORAGE": storage.path, "DECK_MEMOPT_SCENARIO": "panel-picture",
        "DECK_MEMOPT_FIXTURE": sceneFile.path, "DECK_MEMOPT_OUTPUT": result.path,
    ])

    guard let source = CGImageSourceCreateWithURL(result as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        fail("\(picture.name): no picture")
    }
    try writeJPEG(image, to: press.appending(path: "screenshots/\(picture.name).jpg"))
    try writeWebP(image, width: 1600, to: press.appending(path: "previews/\(picture.name).webp"))
    if let readme = picture.readme {
        try writeWebP(image, width: 2048, to: root.appending(path: "photos/\(readme)"), cornerRadius: 48)
    }
}

// MARK: - Main

func main() throws {
    let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: press.appending(path: "scenes.json")))
    let names = CommandLine.arguments.dropFirst()
    if let unknown = names.first(where: { name in !manifest.pictures.contains { $0.name == name } }) { fail("no picture named \(unknown)") }
    if let session = CGSessionCopyCurrentDictionary() as? [String: Any], session["CGSSessionScreenIsLocked"] as? Bool == true {
        fail("macOS takes no pictures while the screen is locked")
    }
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: work)
        UserDefaults.standard.removePersistentDomain(forName: bundleIdentifier)
    }

    let icons = try renderIcons()
    if names.isEmpty { try renderLogos(icons) }
    let app = try buildApp()
    for picture in manifest.pictures where names.isEmpty || names.contains(picture.name) {
        try render(picture, manifest, app: app, icon: icons.light)
        print(picture.name)
    }

    var total = 0
    for folder in ["icon", "logo", "screenshots"] {
        for file in try FileManager.default.contentsOfDirectory(at: press.appending(path: folder), includingPropertiesForKeys: [.fileSizeKey]) {
            total += try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        }
    }
    print(String(format: "%.1f MB in icon, logo and screenshots", Double(total) / 1_000_000))
    guard total <= sizeLimit else { fail("the press kit no longer fits in an email (limit \(sizeLimit / 1_000_000) MB)") }
}

do { try main() } catch { fail("\(error)") }
