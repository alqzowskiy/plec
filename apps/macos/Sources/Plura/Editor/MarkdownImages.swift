import AppKit
import ImageIO
import UniformTypeIdentifiers

nonisolated struct ImageImport: Sendable {
    let data: Data
    let suggestedFileName: String
    let contentType: UTType
}

nonisolated enum MarkdownImagePath {
    static func localURL(for reference: MarkdownImageReference, base: URL?) -> URL? {
        guard !reference.isRemote else { return nil }
        let raw = reference.source
        if raw.lowercased().hasPrefix("file:") {
            guard let url = URL(string: raw), url.isFileURL else { return nil }
            return url.standardizedFileURL
        }
        let path = reference.isEmbed ? raw : (raw.removingPercentEncoding ?? raw)
        if path.hasPrefix("/") {
            return URL(fileURLWithPath: path).standardizedFileURL
        }
        if path.hasPrefix("~/") {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        }
        guard let base else { return nil }
        var relative = path
        while relative.hasPrefix("./") { relative.removeFirst(2) }
        guard !relative.isEmpty else { return nil }
        return base.appending(path: relative).standardizedFileURL
    }

    static func fileName(of reference: MarkdownImageReference) -> String {
        let path = reference.isEmbed ? reference.source : (reference.source.removingPercentEncoding ?? reference.source)
        return path.split(separator: "/").last.map(String.init) ?? path
    }

    static func allowsNameSearch(_ reference: MarkdownImageReference) -> Bool {
        let path = reference.source
        return !reference.isRemote && !path.hasPrefix("/") && !path.hasPrefix("~") && !path.lowercased().hasPrefix("file:")
    }

    static func resolve(_ reference: MarkdownImageReference, base: URL?) async -> URL? {
        if let direct = localURL(for: reference, base: base), FileManager.default.fileExists(atPath: direct.path(percentEncoded: false)) {
            return direct
        }
        guard let base, allowsNameSearch(reference) else { return nil }
        return await MarkdownImageFileIndex.shared.lookup(name: fileName(of: reference), base: base)
    }

    static func markup(forPath path: String) -> String {
        var encoded = ""
        for character in path {
            switch character {
            case " ": encoded += "%20"
            case "(": encoded += "%28"
            case ")": encoded += "%29"
            default: encoded.append(character)
            }
        }
        return "![](" + encoded + ")"
    }
}

actor MarkdownImageFileIndex {
    static let shared = MarkdownImageFileIndex()

    private struct Entry {
        let built: Date
        let files: [String: [URL]]
    }

    private var entries: [URL: Entry] = [:]
    nonisolated static let maximumEntries = 40_000
    nonisolated static let maximumDepth = 12
    nonisolated static let refreshInterval: TimeInterval = 4

    func lookup(name: String, base: URL) -> URL? {
        let key = name.lowercased()
        let root = base.standardizedFileURL
        if let entry = entries[root] {
            if let found = entry.files[key]?.first(where: { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }) {
                return found
            }
            if Date().timeIntervalSince(entry.built) < Self.refreshInterval { return nil }
        }
        let files = Self.scan(root)
        entries[root] = Entry(built: Date(), files: files)
        return files[key]?.first
    }

    func invalidate() {
        entries.removeAll()
    }

    nonisolated static func scan(_ root: URL) -> [String: [URL]] {
        guard
            let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            )
        else { return [:] }
        var result: [String: [URL]] = [:]
        var visited = 0
        while let next = enumerator.nextObject() as? URL {
            visited += 1
            if visited > maximumEntries { break }
            if enumerator.level > maximumDepth {
                enumerator.skipDescendants()
                continue
            }
            let name = next.lastPathComponent
            if name == "node_modules" {
                enumerator.skipDescendants()
                continue
            }
            guard MarkdownImageReference.isImagePath(name) else { continue }
            result[name.lowercased(), default: []].append(next.standardizedFileURL)
        }
        for key in result.keys {
            result[key]?.sort { $0.pathComponents.count < $1.pathComponents.count }
        }
        return result
    }
}

nonisolated struct MarkdownLoadedImage: @unchecked Sendable {
    let image: CGImage
    let naturalSize: CGSize
    let isFullResolution: Bool
}

nonisolated enum MarkdownImageLoader {
    static let backingScale: CGFloat = 2

    static func naturalSize(pixelWidth: CGFloat, pixelHeight: CGFloat, dpi: CGFloat?) -> CGSize {
        let scale = (dpi ?? 72) > 72 ? (dpi ?? 72) / 72 : 1
        return CGSize(width: max(1, pixelWidth / scale), height: max(1, pixelHeight / scale))
    }

    static func displaySize(natural: CGSize, widthHint: CGFloat?, maxWidth: CGFloat) -> CGSize {
        let width = max(1, min(widthHint ?? natural.width, maxWidth))
        return CGSize(width: width.rounded(), height: max(1, (width * natural.height / max(natural.width, 1)).rounded()))
    }

    static func load(url: URL, widthHint: CGFloat?, maxWidth: CGFloat) -> MarkdownLoadedImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
            CGImageSourceGetCount(source) > 0,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return nil }
        var pixelWidth = CGFloat((properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0)
        var pixelHeight = CGFloat((properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0)
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if (5...8).contains(orientation) { swap(&pixelWidth, &pixelHeight) }
        let dpi = (properties[kCGImagePropertyDPIWidth] as? NSNumber).map { CGFloat($0.doubleValue) }
        let natural = naturalSize(pixelWidth: pixelWidth, pixelHeight: pixelHeight, dpi: dpi)
        let display = displaySize(natural: natural, widthHint: widthHint, maxWidth: maxWidth)
        let maxPixel = ceil(max(display.width, display.height) * backingScale)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return MarkdownLoadedImage(
            image: thumbnail,
            naturalSize: natural,
            isFullResolution: maxPixel >= max(pixelWidth, pixelHeight)
        )
    }
}

enum MarkdownImageState {
    case ready(NSImage)
    case loading
    case missing
}

final class MarkdownImageStore {
    private final class Entry {
        let loaded: MarkdownLoadedImage
        init(_ loaded: MarkdownLoadedImage) { self.loaded = loaded }
    }

    private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.totalCostLimit = 256 * 1024 * 1024
        return cache
    }()

    var baseURL: URL? {
        didSet {
            guard oldValue != baseURL else { return }
            failures.removeAll()
            rendered.removeAll()
        }
    }
    var onUpdate: (() -> Void)?

    private var inFlight: [String: CGFloat] = [:]
    private var failures: [String: Date] = [:]
    private var rendered: [String: NSImage] = [:]
    private var updateScheduled = false
    private let retryInterval: TimeInterval = 3
    let cornerRadius: CGFloat = 6

    var hasPendingLoads: Bool { !inFlight.isEmpty }

    private func key(for reference: MarkdownImageReference) -> String {
        (baseURL?.path(percentEncoded: false) ?? "") + "|" + (reference.isEmbed ? "e:" : "m:") + reference.source
    }

    func state(for reference: MarkdownImageReference, maxWidth: CGFloat) -> MarkdownImageState {
        let width = max(16, floor(maxWidth))
        let key = key(for: reference)
        if let entry = Self.cache.object(forKey: key as NSString) {
            let loaded = entry.loaded
            let display = MarkdownImageLoader.displaySize(natural: loaded.naturalSize, widthHint: reference.width, maxWidth: width)
            if !loaded.isFullResolution, CGFloat(loaded.image.width) + 1 < display.width * MarkdownImageLoader.backingScale,
                CGFloat(loaded.image.height) + 1 < display.height * MarkdownImageLoader.backingScale
            {
                start(reference, key: key, maxWidth: width)
            }
            return .ready(image(for: loaded, key: key, size: display))
        }
        if let failed = failures[key], Date().timeIntervalSince(failed) < retryInterval {
            return .missing
        }
        start(reference, key: key, maxWidth: width)
        return failures[key] == nil ? .loading : .missing
    }

    private func image(for loaded: MarkdownLoadedImage, key: String, size: CGSize) -> NSImage {
        let renderKey = "\(key)@\(Int(size.width))x\(Int(size.height))#\(ObjectIdentifier(loaded.image).hashValue)"
        if let cached = rendered[renderKey] { return cached }
        let radius = cornerRadius
        let image = NSImage(size: size, flipped: false) { @Sendable rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.clip()
            context.interpolationQuality = .high
            context.draw(loaded.image, in: rect)
            context.restoreGState()
            return true
        }
        if rendered.count > 300 { rendered.removeAll(keepingCapacity: true) }
        rendered[renderKey] = image
        return image
    }

    private func start(_ reference: MarkdownImageReference, key: String, maxWidth: CGFloat) {
        if let pending = inFlight[key], pending >= maxWidth { return }
        inFlight[key] = maxWidth
        let base = baseURL
        Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) { () -> MarkdownLoadedImage? in
                guard let url = await MarkdownImagePath.resolve(reference, base: base) else { return nil }
                return MarkdownImageLoader.load(url: url, widthHint: reference.width, maxWidth: maxWidth)
            }.value
            guard let self else { return }
            self.finish(key: key, loaded: loaded)
        }
    }

    private func finish(key: String, loaded: MarkdownLoadedImage?) {
        inFlight[key] = nil
        if let loaded {
            failures[key] = nil
            Self.cache.setObject(Entry(loaded), forKey: key as NSString, cost: loaded.image.bytesPerRow * loaded.image.height)
        } else {
            failures[key] = Date()
        }
        scheduleUpdate()
    }

    private func scheduleUpdate() {
        guard !updateScheduled else { return }
        updateScheduled = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.updateScheduled = false
                self.onUpdate?()
            }
        }
    }

    func waitForPendingLoads(timeout: Duration = .seconds(5)) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while hasPendingLoads || updateScheduled, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    static func clearCache() {
        cache.removeAllObjects()
    }
}

enum MarkdownImagePlaceholder {
    enum Style: String {
        case loading
        case missing
        case remote
    }

    private static var cache: [String: NSImage] = [:]
    static let height: CGFloat = 26

    static func image(label: String, style: Style, appearance: NSAppearance) -> NSImage {
        let appearanceName = appearance.bestMatch(from: [.darkAqua, .aqua])?.rawValue ?? "aqua"
        let text = truncated(label)
        let key = "\(style.rawValue)|\(appearanceName)|\(text)"
        if let cached = cache[key] { return cached }
        let fontSize: CGFloat = 12.5
        let textWidth = ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize)]).width)
        let iconSide: CGFloat = 14
        let size = NSSize(width: 9 + iconSide + 6 + textWidth + 10, height: height)
        let styleName = style.rawValue
        let image = NSImage(size: size, flipped: false) { @Sendable rect in
            let textColor: NSColor
            let symbolName: String
            switch styleName {
            case "missing":
                textColor = .secondaryLabelColor
                symbolName = "photo.badge.exclamationmark"
            case "remote":
                textColor = .controlAccentColor
                symbolName = "photo"
            default:
                textColor = .tertiaryLabelColor
                symbolName = "photo"
            }
            let font = NSFont.systemFont(ofSize: fontSize)
            let pill = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
            MarkdownPalette.inlineCodeBackground.setFill()
            pill.fill()
            let configuration = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [textColor]))
            let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
                ?? NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
            if let symbol = symbol?.withSymbolConfiguration(configuration) {
                let symbolSize = symbol.size
                let scale = min(iconSide / max(symbolSize.width, 1), iconSide / max(symbolSize.height, 1), 1)
                let drawn = CGSize(width: symbolSize.width * scale, height: symbolSize.height * scale)
                symbol.draw(
                    in: CGRect(x: 9 + (iconSide - drawn.width) / 2, y: (rect.height - drawn.height) / 2, width: drawn.width, height: drawn.height)
                )
            }
            let textHeight = font.ascender - font.descender
            (text as NSString).draw(
                at: CGPoint(x: 9 + iconSide + 6, y: (rect.height - textHeight) / 2),
                withAttributes: [.font: font, .foregroundColor: textColor]
            )
            return true
        }
        image.accessibilityDescription = label
        if cache.count > 200 { cache.removeAll(keepingCapacity: true) }
        cache[key] = image
        return image
    }

    static func truncated(_ label: String) -> String {
        let limit = 48
        guard label.count > limit else { return label }
        let head = label.prefix(limit / 2 - 1)
        let tail = label.suffix(limit / 2 - 1)
        return head + "\u{2026}" + tail
    }
}

nonisolated enum MarkdownImagePasteboard {
    enum Source: Sendable {
        case file(URL)
        case data(Data, UTType)
    }

    static let dataTypes: [(NSPasteboard.PasteboardType, UTType)] = [
        (.png, .png),
        (NSPasteboard.PasteboardType(UTType.jpeg.identifier), .jpeg),
        (NSPasteboard.PasteboardType(UTType.heic.identifier), .heic),
        (NSPasteboard.PasteboardType(UTType.gif.identifier), .gif),
        (.tiff, .tiff),
    ]

    static let textTypes: Set<NSPasteboard.PasteboardType> = [.string, .rtf, .rtfd, .html, NSPasteboard.PasteboardType("public.text")]

    static var draggedTypes: [NSPasteboard.PasteboardType] {
        dataTypes.map(\.0) + [.fileURL]
    }

    @MainActor
    static func hasImages(in pasteboard: NSPasteboard) -> Bool {
        let types = pasteboard.types ?? []
        let imageTypes = Set(dataTypes.map(\.0))
        for type in types {
            if textTypes.contains(type) { return false }
            if type == .fileURL { return !imageFileURLs(in: pasteboard).isEmpty }
            if imageTypes.contains(type) { return true }
        }
        return false
    }

    @MainActor
    private static func imageFileURLs(in pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]) ?? []
        return urls.filter { url in
            guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
            return type.conforms(to: .image) && MarkdownImageReference.isImagePath(url.lastPathComponent)
        }
    }

    @MainActor
    static func sources(in pasteboard: NSPasteboard) -> [Source] {
        let types = pasteboard.types ?? []
        let imageTypes = Set(dataTypes.map(\.0))
        for type in types {
            if textTypes.contains(type) { return [] }
            if type == .fileURL {
                return imageFileURLs(in: pasteboard).map(Source.file)
            }
            if imageTypes.contains(type) {
                for (candidate, uniformType) in dataTypes where types.contains(candidate) {
                    if let data = pasteboard.data(forType: candidate) {
                        return [.data(data, uniformType)]
                    }
                }
                return []
            }
        }
        return []
    }

    static func makeImport(_ source: Source, stamp: String, pastedName: String) -> ImageImport? {
        switch source {
        case .file(let url):
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            let type = UTType(filenameExtension: url.pathExtension) ?? .image
            return ImageImport(data: data, suggestedFileName: url.lastPathComponent, contentType: type)
        case .data(let data, let type):
            if type == .tiff {
                guard let png = convert(data, to: .png) else { return nil }
                return ImageImport(data: png, suggestedFileName: "\(pastedName) \(stamp).png", contentType: .png)
            }
            let fileExtension = type.preferredFilenameExtension ?? "png"
            return ImageImport(data: data, suggestedFileName: "\(pastedName) \(stamp).\(fileExtension)", contentType: type)
        }
    }

    static func convert(_ data: Data, to type: UTType) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, type.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    static func stamp(for date: Date) -> String {
        let components = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let values = [components.year ?? 0, components.month ?? 0, components.day ?? 0, components.hour ?? 0, components.minute ?? 0, components.second ?? 0]
        return values.enumerated().map { index, value in
            index == 0 ? String(format: "%04d", value) : String(format: "%02d", value)
        }.joined()
    }
}
