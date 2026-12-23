import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Represents a parsed block of note content for interleaved text + inline images.
enum NoteContentBlock: Identifiable, Equatable {
    case text(id: String, value: String)
    case image(id: String, sha256: String, localPath: String)

    var id: String {
        switch self {
        case .text(let id, _): return id
        case .image(let id, _, _): return id
        }
    }
}

private final class CachedBlocksBox: NSObject {
    let blocks: [NoteContentBlock]
    init(_ blocks: [NoteContentBlock]) { self.blocks = blocks }
}

/// Parses markdown content containing `![...](whim://blob/<sha256>)` tokens into
/// interleaved text and inline image blocks so every pasted image stays in its exact position.
enum NoteContentParser {
    private static let regex = try! NSRegularExpression(
        pattern: #"!\[[^\]]*\]\(whim://blob/([a-fA-F0-9]{64})\)"#,
        options: []
    )

    private static let cache: NSCache<NSString, CachedBlocksBox> = {
        let c = NSCache<NSString, CachedBlocksBox>()
        c.countLimit = 400
        return c
    }()

    static func parseCached(cacheKey: String, content: String, attachments: [WhimAttachment]?, stripTags: [String] = []) -> [NoteContentBlock] {
        let key = cacheKey as NSString
        if let hit = cache.object(forKey: key) {
            return hit.blocks
        }
        let parsed = parse(content: content, attachments: attachments, stripTags: stripTags)
        cache.setObject(CachedBlocksBox(parsed), forKey: key)
        return parsed
    }

    static func parse(content: String, attachments: [WhimAttachment]?, stripTags: [String] = []) -> [NoteContentBlock] {
        var pathByHash: [String: String] = [:]
        for att in attachments ?? [] {
            if let p = att.localPath, !p.isEmpty {
                pathByHash[att.sha256] = p
            }
        }

        let displayContent = stripTags.isEmpty ? content : stripInlineTags(from: content, tags: stripTags)
        let ns = displayContent as NSString
        let matches = regex.matches(in: displayContent, options: [], range: NSRange(location: 0, length: ns.length))
        var blocks: [NoteContentBlock] = []
        var referenced = Set<String>()
        var cursor = 0
        var idx = 0

        for m in matches {
            if m.range.location > cursor {
                let slice = ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !slice.isEmpty {
                    blocks.append(.text(id: "t-\(idx)", value: slice))
                    idx += 1
                }
            }
            let hash = ns.substring(with: m.range(at: 1))
            referenced.insert(hash)
            if let path = pathByHash[hash] ?? resolveLocalBlobPath(sha256: hash) {
                blocks.append(.image(id: "i-\(idx)-\(hash.prefix(8))", sha256: hash, localPath: path))
                idx += 1
            }
            cursor = m.range.location + m.range.length
        }

        if cursor < ns.length {
            let tail = ns.substring(from: cursor).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty {
                blocks.append(.text(id: "t-\(idx)", value: tail))
                idx += 1
            }
        }

        // Legacy fallback: append any attachment not referenced inline in content
        for att in attachments ?? [] {
            if !referenced.contains(att.sha256), let path = att.localPath, !path.isEmpty {
                blocks.append(.image(id: "leg-\(att.sha256.prefix(8))", sha256: att.sha256, localPath: path))
            }
        }
        return blocks
    }

    private static let tagStripRegex = try! NSRegularExpression(
        pattern: #"(^|[\s(\[{（【「『，。、；：！？,.;:!?])#([^\s#,.;:!?，。、；：！？)\]}）】」』]+)"#,
        options: [.anchorsMatchLines]
    )

    /// Removes `#tag/subtag` tokens that are already shown as top tag pills on the card,
    /// collapsing any blank lines left behind without mutating the underlying stored content.
    static func stripInlineTags(from text: String, tags: [String]) -> String {
        let tagSet = Set(tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        guard !tagSet.isEmpty else { return text }

        let ns = text as NSString
        let matches = tagStripRegex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))

        let mutable = NSMutableString(string: text)
        for m in matches.reversed() {
            let rawTag = ns.substring(with: m.range(at: 2))
            let normalized = rawTag
                .split(separator: "/")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: "/")
            if tagSet.contains(normalized) {
                // Keep the leading boundary char (group 1), remove `#<rawTag>`
                let hashStart = m.range(at: 1).location + m.range(at: 1).length
                let removeRange = NSRange(location: hashStart, length: (m.range.location + m.range.length) - hashStart)
                mutable.replaceCharacters(in: removeRange, with: "")
            }
        }

        let cleanedLines = (mutable as String)
            .components(separatedBy: "\n")
            .map { line -> String in
                // Trim trailing whitespace only so nested list leading indentation is preserved!
                var s = line
                while s.last == " " || s.last == "\t" { s.removeLast() }
                return s.trimmingCharacters(in: .whitespaces).isEmpty ? "" : s
            }
        var compact: [String] = []
        for line in cleanedLines {
            if line.isEmpty {
                if !compact.isEmpty && !(compact.last?.isEmpty ?? true) {
                    compact.append("")
                }
            } else {
                compact.append(line)
            }
        }
        while compact.last?.isEmpty == true { compact.removeLast() }
        return compact.joined(separator: "\n")
    }

    static func resolveLocalBlobPath(sha256: String) -> String? {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let blobsDir = appSupport.appendingPathComponent("Whim/blobs", isDirectory: true)
        for ext in ["png", "jpg", "jpeg", "webp", "gif", "heic"] {
            let candidate = blobsDir.appendingPathComponent("\(sha256).\(ext)").path
            if FileManager.default.fileExists(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }
}

private final class ImageSizeBox: NSObject {
    let size: CGSize
    init(_ size: CGSize) { self.size = size }
}

/// Asynchronous, downsampled in-memory image cache using ImageIO so scrolling never blocks the main thread.
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 220
        c.totalCostLimit = 100 * 1024 * 1024 // ~100 MB cap
        return c
    }()
    private let sizeCache: NSCache<NSString, ImageSizeBox> = {
        let c = NSCache<NSString, ImageSizeBox>()
        c.countLimit = 500
        return c
    }()
    private let decodeQueue = DispatchQueue(label: "whim.thumbnail.decode", qos: .userInitiated, attributes: .concurrent)
    private let prefetchQueue = DispatchQueue(label: "whim.thumbnail.prefetch", qos: .utility, attributes: .concurrent)
    private let lock = NSLock()
    private var inFlight: [String: [(NSImage?) -> Void]] = [:]

    func cachedImage(forPath path: String) -> NSImage? {
        cache.object(forKey: path as NSString)
    }

    /// Reads only the image header (< 0.05ms, zero pixel decoding) to return the exact fitted
    /// display size so placeholder and loaded image share the exact same frame height (0px layout jump).
    func fittedDisplaySize(forPath path: String, maxWidth: CGFloat = 460, maxHeight: CGFloat = 280) -> CGSize {
        let raw = rawPixelSize(forPath: path)
        guard raw.width > 0, raw.height > 0 else {
            return CGSize(width: 240, height: 150)
        }
        let scale = min(maxWidth / raw.width, maxHeight / raw.height, 1.0)
        let w = max(60, floor(raw.width * scale))
        let h = max(60, floor(raw.height * scale))
        return CGSize(width: w, height: h)
    }

    private func rawPixelSize(forPath path: String) -> CGSize {
        let key = path as NSString
        if let hit = sizeCache.object(forKey: key) {
            return hit.size
        }
        if let img = cache.object(forKey: key), img.size.width > 0, img.size.height > 0 {
            sizeCache.setObject(ImageSizeBox(img.size), forKey: key)
            return img.size
        }
        let url = URL(fileURLWithPath: path)
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, opts as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let pw = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let ph = props[kCGImagePropertyPixelHeight] as? CGFloat,
              pw > 0, ph > 0 else {
            return .zero
        }
        let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        // EXIF orientations 5...8 represent 90°/270° rotations where width and height are swapped.
        let size = (5...8).contains(orientation) ? CGSize(width: ph, height: pw) : CGSize(width: pw, height: ph)
        sizeCache.setObject(ImageSizeBox(size), forKey: key)
        return size
    }

    /// Pre-warms image header dimensions and downsampled thumbnails in the background
    /// right after a page of notes is fetched, so scrolling onto image cards hits memory on frame 0.
    func prefetch(notes: [WhimNote], maxImages: Int = 36) {
        var paths: [String] = []
        var seen = Set<String>()
        for note in notes {
            for att in note.attachments ?? [] {
                if let p = att.localPath, !p.isEmpty, seen.insert(p).inserted {
                    paths.append(p)
                    if paths.count >= maxImages { break }
                }
            }
            if paths.count >= maxImages { break }
        }
        guard !paths.isEmpty else { return }
        for path in paths {
            prefetchPath(path)
        }
    }

    private func prefetchPath(_ path: String, maxPixelSize: CGFloat = 960) {
        if cachedImage(forPath: path) != nil { return }
        lock.lock()
        if inFlight[path] != nil {
            lock.unlock()
            return
        }
        inFlight[path] = []
        lock.unlock()

        prefetchQueue.async { [weak self] in
            guard let self else { return }
            _ = self.rawPixelSize(forPath: path)
            let decoded = Self.decodeDownsampled(path: path, maxPixelSize: maxPixelSize)
            if let decoded {
                let cost = Int(decoded.size.width * decoded.size.height * 4)
                self.cache.setObject(decoded, forKey: path as NSString, cost: max(cost, 1))
            }
            self.lock.lock()
            let callbacks = self.inFlight.removeValue(forKey: path) ?? []
            self.lock.unlock()
            if !callbacks.isEmpty {
                DispatchQueue.main.async {
                    for cb in callbacks {
                        cb(decoded)
                    }
                }
            }
        }
    }

    func loadImage(forPath path: String, maxPixelSize: CGFloat = 960, completion: @escaping (NSImage?) -> Void) {
        if let hit = cachedImage(forPath: path) {
            completion(hit)
            return
        }
        lock.lock()
        if inFlight[path] != nil {
            inFlight[path]?.append(completion)
            lock.unlock()
            return
        }
        inFlight[path] = [completion]
        lock.unlock()

        decodeQueue.async { [weak self] in
            guard let self else { return }
            let decoded = Self.decodeDownsampled(path: path, maxPixelSize: maxPixelSize)
            if let decoded {
                let cost = Int(decoded.size.width * decoded.size.height * 4)
                self.cache.setObject(decoded, forKey: path as NSString, cost: max(cost, 1))
            }
            self.lock.lock()
            let callbacks = self.inFlight.removeValue(forKey: path) ?? []
            self.lock.unlock()
            DispatchQueue.main.async {
                for cb in callbacks {
                    cb(decoded)
                }
            }
        }
    }

    func image(forPath path: String) -> NSImage? {
        if let hit = cachedImage(forPath: path) {
            return hit
        }
        guard let decoded = Self.decodeDownsampled(path: path, maxPixelSize: 960) else { return nil }
        let cost = Int(decoded.size.width * decoded.size.height * 4)
        cache.setObject(decoded, forKey: path as NSString, cost: max(cost, 1))
        return decoded
    }

    private static func decodeDownsampled(path: String, maxPixelSize: CGFloat) -> NSImage? {
        let url = URL(fileURLWithPath: path)
        let sourceOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, sourceOpts as CFDictionary) else {
            return NSImage(contentsOfFile: path)
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) {
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
        return NSImage(contentsOfFile: path)
    }
}

/// Custom NSTextAttachment carrying the blob SHA-256 so serialization turns it back into
/// `![image](whim://blob/<sha256>)` at the exact cursor position in the document.
final class WhimImageAttachment: NSTextAttachment {
    let sha256: String
    let mime: String
    let sizeBytes: Int64
    let localPath: String

    init(sha256: String, mime: String, sizeBytes: Int64, localPath: String, image: NSImage) {
        self.sha256 = sha256
        self.mime = mime
        self.sizeBytes = sizeBytes
        self.localPath = localPath
        super.init(data: nil, ofType: nil)

        // Scale thumbnail nicely for inline editing while keeping crisp aspect ratio
        let maxW: CGFloat = 240
        let maxH: CGFloat = 150
        let orig = image.size
        var drawW = max(40, orig.width)
        var drawH = max(40, orig.height)
        let ratio = min(maxW / drawW, maxH / drawH, 1.0)
        drawW *= ratio
        drawH *= ratio

        let thumb = NSImage(size: NSSize(width: drawW, height: drawH))
        thumb.lockFocus()
        let rect = NSRect(x: 0, y: 0, width: drawW, height: drawH)
        NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8).addClip()
        image.draw(in: rect, from: .zero, operation: .copy, fraction: 1.0)
        thumb.unlockFocus()

        self.image = thumb
        self.bounds = CGRect(x: 0, y: -4, width: drawW, height: drawH)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not used")
    }
}

/// Native NSTextView subclass that intercepts Cmd+V image paste and inserts the image
/// directly at the current caret position (inline inside the document, NOT pooled at bottom).
final class WhimNSTextView: NSTextView {
    var isDarkTheme: Bool = true
    var onCommandReturn: (() -> Void)?
    var onEscape: (() -> Void)?
    var onInsertBlob: ((WhimAttachment) -> Void)?
    var onContentChanged: (() -> Void)?
    var onFocusChanged: ((Bool) -> Void)?
    var onNavigateSuggestion: ((Int) -> Bool)?
    var onAcceptSuggestion: (() -> Bool)?

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChanged?(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFocusChanged?(false) }
        return ok
    }

    override func keyDown(with event: NSEvent) {
        // Cmd+Return submits note
        if event.modifierFlags.contains(.command) && (event.keyCode == 36 || event.keyCode == 76) {
            onCommandReturn?()
            return
        }
        // Escape closes floating window
        if event.keyCode == 53 {
            onEscape?()
            return
        }
        // Up / Down arrows navigate tag autocomplete suggestions when visible
        if !hasMarkedText() && (event.keyCode == 126 || event.keyCode == 125) {
            let delta = event.keyCode == 126 ? -1 : 1
            if onNavigateSuggestion?(delta) == true {
                return
            }
        }
        // Tab: accept tag suggestion first, else indent/outdent list
        if event.keyCode == 48 && !hasMarkedText() {
            let isShift = event.modifierFlags.contains(.shift)
            if !isShift, onAcceptSuggestion?() == true {
                return
            }
            if handleListIndent(outdent: isShift) {
                return
            }
        }
        // Plain Return: accept tag suggestion first, else smart Markdown list continuation
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods.isEmpty && (event.keyCode == 36 || event.keyCode == 76) && !hasMarkedText() {
            if onAcceptSuggestion?() == true {
                return
            }
            if handleSmartListReturn() {
                return
            }
        }
        super.keyDown(with: event)
    }

    private func handleListIndent(outdent: Bool) -> Bool {
        let sel = selectedRange()
        let ns = string as NSString
        let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let rawLine = ns.substring(with: lineRange)
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        let isList = trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") ||
            trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") ||
            (try? NSRegularExpression(pattern: #"^\d+\. "#).firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length))) != nil
        guard isList else { return false }

        if outdent {
            if rawLine.hasPrefix("  ") {
                textStorage?.replaceCharacters(in: NSRange(location: lineRange.location, length: 2), with: "")
                setSelectedRange(NSRange(location: max(lineRange.location, sel.location - 2), length: 0))
            } else if rawLine.hasPrefix("\t") || rawLine.hasPrefix(" ") {
                textStorage?.replaceCharacters(in: NSRange(location: lineRange.location, length: 1), with: "")
                setSelectedRange(NSRange(location: max(lineRange.location, sel.location - 1), length: 0))
            }
        } else {
            let indentAttr = NSAttributedString(string: "  ", attributes: defaultTypingAttrs())
            textStorage?.replaceCharacters(in: NSRange(location: lineRange.location, length: 0), with: indentAttr)
            setSelectedRange(NSRange(location: sel.location + 2, length: 0))
        }
        highlightTags()
        onContentChanged?()
        ensureCaretVisible()
        return true
    }

    private func handleSmartListReturn() -> Bool {
        let sel = selectedRange()
        guard sel.length == 0 else { return false }
        let ns = string as NSString
        let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let line = ns.substring(with: lineRange).trimmingCharacters(in: CharacterSet.newlines)
        let lineNS = line as NSString

        let patterns: [(String, (NSTextCheckingResult, NSString) -> (String, String))] = [
            (#"^(\s*)- \[[ xX]\] (.*)$"#, { m, s in (s.substring(with: m.range(at: 1)) + "- [ ] ", s.substring(with: m.range(at: 2))) }),
            (#"^(\s*)([-*]) (.*)$"#, { m, s in (s.substring(with: m.range(at: 1)) + s.substring(with: m.range(at: 2)) + " ", s.substring(with: m.range(at: 3))) }),
            (#"^(\s*)(\d+)\. (.*)$"#, { m, s in
                let indent = s.substring(with: m.range(at: 1))
                let num = (Int(s.substring(with: m.range(at: 2))) ?? 1) + 1
                return ("\(indent)\(num). ", s.substring(with: m.range(at: 3)))
            })
        ]

        for (pat, build) in patterns {
            guard let re = try? NSRegularExpression(pattern: pat),
                  let m = re.firstMatch(in: line, range: NSRange(location: 0, length: lineNS.length)) else { continue }
            let (nextPrefix, body) = build(m, lineNS)
            if body.trimmingCharacters(in: .whitespaces).isEmpty {
                let cleanRange = NSRange(location: lineRange.location, length: lineNS.length)
                textStorage?.replaceCharacters(in: cleanRange, with: "")
                setSelectedRange(NSRange(location: lineRange.location, length: 0))
                highlightTags()
                onContentChanged?()
                ensureCaretVisible()
                return true
            } else {
                insertPlainTextAtCursor("\n" + nextPrefix)
                highlightTags()
                ensureCaretVisible()
                return true
            }
        }
        return false
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Only intercept editing shortcuts when THIS text view is the active first responder.
        // AppKit walks the entire view tree for performKeyEquivalent; without this guard,
        // the top new-note composer steals Cmd+V/C/X/A/Z from inline edit composers and search fields.
        guard window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.type == .keyDown,
           flags == .command,
           let chars = event.charactersIgnoringModifiers?.lowercased() {
            switch chars {
            case "v":
                paste(nil)
                return true
            case "c":
                copy(nil)
                return true
            case "x":
                cut(nil)
                return true
            case "a":
                selectAll(nil)
                return true
            case "z":
                undoManager?.undo()
                return true
            case "b":
                toggleMarkdownWrap(prefix: "**", suffix: "**")
                return true
            case "i":
                toggleMarkdownWrap(prefix: "*", suffix: "*")
                return true
            case "e":
                toggleMarkdownWrap(prefix: "`", suffix: "`")
                return true
            case "l":
                insertMarkdownLink()
                return true
            default:
                break
            }
        }
        if event.type == .keyDown,
           flags == [.command, .shift],
           let chars = event.charactersIgnoringModifiers?.lowercased() {
            switch chars {
            case "z":
                undoManager?.redo()
                return true
            case "x":
                toggleMarkdownWrap(prefix: "~~", suffix: "~~")
                return true
            case "c":
                toggleMarkdownCodeBlock()
                return true
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    func applyUndoableReplacement(range: NSRange, with replacement: String, newSelection: NSRange) {
        guard let storage = textStorage else { return }
        guard shouldChangeText(in: range, replacementString: replacement) else { return }
        let attr = NSAttributedString(string: replacement, attributes: defaultTypingAttrs())
        storage.replaceCharacters(in: range, with: attr)
        didChangeText()
        let maxLen = storage.length
        let safeLoc = min(max(0, newSelection.location), maxLen)
        let safeLen = min(max(0, newSelection.length), maxLen - safeLoc)
        setSelectedRange(NSRange(location: safeLoc, length: safeLen))
        typingAttributes = defaultTypingAttrs()
        highlightTags()
        onContentChanged?()
        ensureCaretVisible()
    }

    func toggleMarkdownWrap(prefix: String, suffix: String) {
        let sel = selectedRange()
        let ns = string as NSString
        let pLen = (prefix as NSString).length
        let sLen = (suffix as NSString).length

        if sel.length == 0 {
            // If cursor is already right between prefix and suffix, unwrap
            if sel.location >= pLen && sel.location + sLen <= ns.length {
                let before = ns.substring(with: NSRange(location: sel.location - pLen, length: pLen))
                let after = ns.substring(with: NSRange(location: sel.location, length: sLen))
                if before == prefix && after == suffix {
                    let removeRange = NSRange(location: sel.location - pLen, length: pLen + sLen)
                    applyUndoableReplacement(range: removeRange, with: "", newSelection: NSRange(location: sel.location - pLen, length: 0))
                    return
                }
            }
            applyUndoableReplacement(
                range: sel,
                with: prefix + suffix,
                newSelection: NSRange(location: sel.location + pLen, length: 0)
            )
            return
        }

        let selected = ns.substring(with: sel)
        // Case 1: Selected text itself starts with prefix and ends with suffix
        if sel.length >= pLen + sLen, selected.hasPrefix(prefix), selected.hasSuffix(suffix) {
            let inner = (selected as NSString).substring(with: NSRange(location: pLen, length: sel.length - pLen - sLen))
            applyUndoableReplacement(
                range: sel,
                with: inner,
                newSelection: NSRange(location: sel.location, length: (inner as NSString).length)
            )
            return
        }

        // Case 2: Surrounding characters immediately wrap the selection
        if sel.location >= pLen && sel.location + sel.length + sLen <= ns.length {
            let before = ns.substring(with: NSRange(location: sel.location - pLen, length: pLen))
            let after = ns.substring(with: NSRange(location: sel.location + sel.length, length: sLen))
            if before == prefix && after == suffix {
                let outerRange = NSRange(location: sel.location - pLen, length: sel.length + pLen + sLen)
                applyUndoableReplacement(
                    range: outerRange,
                    with: selected,
                    newSelection: NSRange(location: sel.location - pLen, length: sel.length)
                )
                return
            }
        }

        // Case 3: Wrap selected text and keep the inner text selected
        let wrapped = prefix + selected + suffix
        applyUndoableReplacement(
            range: sel,
            with: wrapped,
            newSelection: NSRange(location: sel.location + pLen, length: sel.length)
        )
    }

    func toggleMarkdownCodeBlock() {
        let sel = selectedRange()
        let ns = string as NSString
        if sel.length == 0 {
            let snippet = "```\n\n```"
            applyUndoableReplacement(
                range: sel,
                with: snippet,
                newSelection: NSRange(location: sel.location + 4, length: 0)
            )
            return
        }
        let selected = ns.substring(with: sel)
        if selected.hasPrefix("```\n") && selected.hasSuffix("\n```") && sel.length >= 8 {
            let inner = (selected as NSString).substring(with: NSRange(location: 4, length: sel.length - 8))
            applyUndoableReplacement(
                range: sel,
                with: inner,
                newSelection: NSRange(location: sel.location, length: (inner as NSString).length)
            )
            return
        }
        let wrapped = "```\n" + selected + "\n```"
        applyUndoableReplacement(
            range: sel,
            with: wrapped,
            newSelection: NSRange(location: sel.location + 4, length: sel.length)
        )
    }

    func insertMarkdownLink() {
        let sel = selectedRange()
        let ns = string as NSString
        if sel.length == 0 {
            let snippet = "[](url)"
            applyUndoableReplacement(
                range: sel,
                with: snippet,
                newSelection: NSRange(location: sel.location + 1, length: 0)
            )
            return
        }
        let selected = ns.substring(with: sel)
        let trimmed = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") || trimmed.hasPrefix("whim://") {
            let snippet = "[](\(trimmed))"
            applyUndoableReplacement(
                range: sel,
                with: snippet,
                newSelection: NSRange(location: sel.location + 1, length: 0)
            )
        } else {
            let snippet = "[\(selected)](url)"
            let urlStart = sel.location + 1 + sel.length + 2
            applyUndoableReplacement(
                range: sel,
                with: snippet,
                newSelection: NSRange(location: urlStart, length: 3)
            )
        }
    }

    override func paste(_ sender: Any?) {
        if tryPasteClipboardImage() {
            return
        }
        super.pasteAsPlainText(sender)
        highlightTags()
        onContentChanged?()
        ensureCaretVisible()
    }

    private static let imageIOQueue = DispatchQueue(label: "whim.editor.image.io", qos: .userInitiated)

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if extractDraggedImageURLs(from: sender.draggingPasteboard).isEmpty {
            return super.draggingEntered(sender)
        }
        return .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = extractDraggedImageURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return super.performDragOperation(sender) }
        insertImageFilesAsync(urls)
        return true
    }

    private func extractDraggedImageURLs(from pb: NSPasteboard) -> [URL] {
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] else {
            return []
        }
        let allowed = Set(["png", "jpg", "jpeg", "webp", "gif", "heic"])
        return urls.filter { allowed.contains($0.pathExtension.lowercased()) }
    }

    func insertImageFilesAsync(_ urls: [URL]) {
        Self.imageIOQueue.async { [weak self] in
            for url in urls {
                guard let raw = try? Data(contentsOf: url),
                      let img = NSImage(data: raw) else { continue }
                let ext = url.pathExtension.lowercased()
                let mime: String
                let payload: Data
                if ext == "jpg" || ext == "jpeg" {
                    mime = "image/jpeg"
                    payload = raw
                } else if ext == "png" || ext == "webp" || ext == "gif" {
                    mime = ext == "png" ? "image/png" : (ext == "webp" ? "image/webp" : "image/gif")
                    payload = raw
                } else if let tiff = img.tiffRepresentation,
                          let rep = NSBitmapImageRep(data: tiff),
                          let png = rep.representation(using: .png, properties: [:]) {
                    mime = "image/png"
                    payload = png
                } else {
                    continue
                }
                guard let saved = try? CoreBridge.shared.saveBlob(data: payload, mime: mime) else { continue }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.insertInlineImage(
                        sha256: saved.sha256,
                        mime: saved.mime,
                        sizeBytes: saved.sizeBytes,
                        localPath: saved.localPath,
                        image: img
                    )
                    self.onInsertBlob?(WhimAttachment(
                        sha256: saved.sha256,
                        mime: saved.mime,
                        sizeBytes: saved.sizeBytes,
                        localPath: saved.localPath
                    ))
                    self.onContentChanged?()
                }
            }
        }
    }

    @discardableResult
    func tryPasteClipboardImage() -> Bool {
        let pb = NSPasteboard.general
        let pngDirect = pb.data(forType: .png)
        let tiffDirect = pngDirect == nil ? pb.data(forType: .tiff) : nil
        let fileURLs = (pngDirect == nil && tiffDirect == nil) ? extractDraggedImageURLs(from: pb) : []
        guard pngDirect != nil || tiffDirect != nil || !fileURLs.isEmpty else {
            return false
        }
        if !fileURLs.isEmpty {
            insertImageFilesAsync(fileURLs)
            return true
        }
        Self.imageIOQueue.async { [weak self] in
            var encoded: Data? = pngDirect
            if encoded == nil, let tiff = tiffDirect, let rep = NSBitmapImageRep(data: tiff) {
                encoded = rep.representation(using: .png, properties: [:])
            }
            guard let data = encoded, let img = NSImage(data: data),
                  let saved = try? CoreBridge.shared.saveBlob(data: data, mime: "image/png") else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.insertInlineImage(
                    sha256: saved.sha256,
                    mime: saved.mime,
                    sizeBytes: saved.sizeBytes,
                    localPath: saved.localPath,
                    image: img
                )
                self.onInsertBlob?(WhimAttachment(
                    sha256: saved.sha256,
                    mime: saved.mime,
                    sizeBytes: saved.sizeBytes,
                    localPath: saved.localPath
                ))
                self.onContentChanged?()
            }
        }
        return true
    }

    func insertInlineImage(sha256: String, mime: String, sizeBytes: Int64, localPath: String, image: NSImage) {
        let attachment = WhimImageAttachment(sha256: sha256, mime: mime, sizeBytes: sizeBytes, localPath: localPath, image: image)
        let attr = NSMutableAttributedString()
        let sel = selectedRange()
        let str = string as NSString
        if sel.location > 0 && str.character(at: sel.location - 1) != 10 {
            attr.append(NSAttributedString(string: "\n", attributes: defaultTypingAttrs()))
        }
        attr.append(NSAttributedString(attachment: attachment))
        attr.append(NSAttributedString(string: "\n", attributes: defaultTypingAttrs()))
        textStorage?.replaceCharacters(in: sel, with: attr)
        let newLoc = sel.location + attr.length
        setSelectedRange(NSRange(location: newLoc, length: 0))
        typingAttributes = defaultTypingAttrs()
        ensureCaretVisible()
    }

    func insertPlainTextAtCursor(_ snippet: String) {
        let sel = selectedRange()
        let attr = NSAttributedString(string: snippet, attributes: defaultTypingAttrs())
        textStorage?.replaceCharacters(in: sel, with: attr)
        setSelectedRange(NSRange(location: sel.location + attr.length, length: 0))
        typingAttributes = defaultTypingAttrs()
        onContentChanged?()
        ensureCaretVisible()
    }

    /// Serializes the rich attributed text (including inline image attachments) back to
    /// portable markdown with `![image](whim://blob/<sha256>)` in exact document order.
    func serializeMarkdown() -> (String, [WhimAttachment]) {
        guard let storage = textStorage else { return ("", []) }
        var out = ""
        var atts: [WhimAttachment] = []
        var seen = Set<String>()
        let full = NSRange(location: 0, length: storage.length)

        storage.enumerateAttributes(in: full, options: []) { attrs, range, _ in
            if let att = attrs[.attachment] as? WhimImageAttachment {
                out += "![image](whim://blob/\(att.sha256))"
                if !seen.contains(att.sha256) {
                    seen.insert(att.sha256)
                    atts.append(WhimAttachment(
                        sha256: att.sha256,
                        mime: att.mime,
                        sizeBytes: att.sizeBytes,
                        localPath: att.localPath
                    ))
                }
            } else {
                out += (storage.string as NSString).substring(with: range)
            }
        }
        return (out, atts)
    }

    /// Loads markdown containing `![image](whim://blob/<sha256>)` into inline editable form.
    func loadMarkdown(_ markdown: String, attachments: [WhimAttachment]? = nil) {
        let result = NSMutableAttributedString()
        let blocks = NoteContentParser.parse(content: markdown, attachments: attachments)
        for (idx, block) in blocks.enumerated() {
            if idx > 0 {
                result.append(NSAttributedString(string: "\n", attributes: defaultTypingAttrs()))
            }
            switch block {
            case .text(_, let val):
                result.append(NSAttributedString(string: val, attributes: defaultTypingAttrs()))
            case .image(_, let sha, let path):
                if let img = NSImage(contentsOfFile: path) {
                    let att = WhimImageAttachment(sha256: sha, mime: "image/png", sizeBytes: 0, localPath: path, image: img)
                    result.append(NSAttributedString(attachment: att))
                }
            }
        }
        textStorage?.setAttributedString(result)
        typingAttributes = defaultTypingAttrs()
        setSelectedRange(NSRange(location: result.length, length: 0))
    }

    private static let liveTagRegex = try! NSRegularExpression(
        pattern: #"(^|[\s(\[{（【「『，。、；：！？,.;:!?])(#[^\s#,.;:!?，。、；：！？)\]}）】」』]+)"#,
        options: [.anchorsMatchLines]
    )

    private static let liveNoteLinkRegex = try! NSRegularExpression(
        pattern: #"\[[^\]]+\]\(whim://note/[A-Za-z0-9_-]+\)"#,
        options: []
    )

    func applyTheme(isDark: Bool) {
        let changed = isDarkTheme != isDark
        isDarkTheme = isDark
        let baseColor = isDark
            ? NSColor(red: 0.90, green: 0.90, blue: 0.90, alpha: 1.0)
            : NSColor(red: 0.12, green: 0.12, blue: 0.12, alpha: 1.0)
        textColor = baseColor
        typingAttributes = defaultTypingAttrs()
        if changed, let storage = textStorage, storage.length > 0 {
            let fullRange = NSRange(location: 0, length: storage.length)
            storage.beginEditing()
            storage.addAttribute(.foregroundColor, value: baseColor, range: fullRange)
            storage.endEditing()
            highlightTags()
        }
    }

    /// Keeps the active caret scrolled into view after IME commits, Return/newline, or programmatic edits.
    func ensureCaretVisible() {
        let target = selectedRange()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let tc = self.textContainer, let lm = self.layoutManager {
                lm.ensureLayout(for: tc)
            }
            let len = (self.string as NSString).length
            let safeLoc = min(target.location, len)
            let safeLen = min(target.length, max(0, len - safeLoc))
            self.scrollRangeToVisible(NSRange(location: safeLoc, length: safeLen))
        }
    }

    /// Highlights `#tag/subtag` tokens and `[...](whim://note/...)` references using NSLayoutManager
    /// temporary attributes so textStorage is never dirtied across fullRange on IME commit / Return.
    func highlightTags() {
        guard !hasMarkedText(), let storage = textStorage, let lm = layoutManager else { return }
        let fullRange = NSRange(location: 0, length: storage.length)
        let tagFg = isDarkTheme
            ? NSColor(red: 0.357, green: 0.608, blue: 1.0, alpha: 1.0)
            : NSColor(red: 0.184, green: 0.435, blue: 0.894, alpha: 1.0)
        let tagBg = isDarkTheme
            ? NSColor(red: 0.118, green: 0.165, blue: 0.227, alpha: 1.0)
            : NSColor(red: 0.918, green: 0.949, blue: 1.0, alpha: 1.0)
        let linkFg = isDarkTheme
            ? NSColor(red: 0.353, green: 0.659, blue: 0.467, alpha: 1.0)
            : NSColor(red: 0.239, green: 0.486, blue: 0.333, alpha: 1.0)
        let linkBg = isDarkTheme
            ? NSColor(red: 0.353, green: 0.659, blue: 0.467, alpha: 0.15)
            : NSColor(red: 0.239, green: 0.486, blue: 0.333, alpha: 0.12)

        lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: fullRange)
        lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: fullRange)
        let str = storage.string
        let matches = Self.liveTagRegex.matches(in: str, options: [], range: fullRange)
        for m in matches {
            let tagRange = m.range(at: 2)
            lm.addTemporaryAttribute(.foregroundColor, value: tagFg, forCharacterRange: tagRange)
            lm.addTemporaryAttribute(.backgroundColor, value: tagBg, forCharacterRange: tagRange)
        }
        let linkMatches = Self.liveNoteLinkRegex.matches(in: str, options: [], range: fullRange)
        for m in linkMatches {
            lm.addTemporaryAttribute(.foregroundColor, value: linkFg, forCharacterRange: m.range)
            lm.addTemporaryAttribute(.backgroundColor, value: linkBg, forCharacterRange: m.range)
        }
        typingAttributes = defaultTypingAttrs()
    }

    func defaultTypingAttrs() -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4.5
        let color = isDarkTheme
            ? NSColor(red: 0.90, green: 0.90, blue: 0.90, alpha: 1.0)
            : NSColor(red: 0.12, green: 0.12, blue: 0.12, alpha: 1.0)
        return [
            .font: NSFont.systemFont(ofSize: 14.5),
            .foregroundColor: color,
            .paragraphStyle: style
        ]
    }
}

/// Controller allowing SwiftUI toolbar buttons to insert tags, paste images, or clear the NSTextView.
final class InlineEditorController: ObservableObject {
    weak var textView: WhimNSTextView?

    func pasteImage() { _ = textView?.tryPasteClipboardImage() }

    func pickImageFromFinder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.png, .jpeg, .webP, .gif, .heic]
        panel.prompt = "插入图片"
        guard panel.runModal() == .OK else { return }
        textView?.insertImageFilesAsync(panel.urls)
    }

    func insertSnippet(_ s: String) { textView?.insertPlainTextAtCursor(s) }
    func clear() {
        textView?.textStorage?.setAttributedString(NSAttributedString(string: ""))
        textView?.onContentChanged?()
    }
    func load(markdown: String, attachments: [WhimAttachment]?) {
        textView?.loadMarkdown(markdown, attachments: attachments)
        textView?.onContentChanged?()
    }
    func serialize() -> (String, [WhimAttachment]) {
        textView?.serializeMarkdown() ?? ("", [])
    }
    func focus() {
        textView?.window?.makeFirstResponder(textView)
    }

    private static let triggerBoundaryChars = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "([{\"\'（【「『，。、；：！？,.;:!?-"))

    /// Returns the active `#` tag query immediately preceding the caret, if valid.
    func activeTagQuery() -> String? {
        guard let tv = textView, let storage = tv.textStorage else { return nil }
        let sel = tv.selectedRange()
        guard sel.length == 0, sel.location <= storage.length else { return nil }
        let ns = storage.string as NSString
        let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let beforeCaret = ns.substring(with: NSRange(location: lineRange.location, length: sel.location - lineRange.location))
        guard let hashRange = beforeCaret.range(of: "#", options: .backwards) else { return nil }
        let tail = String(beforeCaret[beforeCaret.index(after: hashRange.lowerBound)...])
        if tail.contains(where: { $0.isWhitespace || $0.isNewline }) { return nil }
        if hashRange.lowerBound > beforeCaret.startIndex {
            let prev = beforeCaret[beforeCaret.index(before: hashRange.lowerBound)]
            guard prev.unicodeScalars.allSatisfy({ Self.triggerBoundaryChars.contains($0) }) else { return nil }
        }
        return tail
    }

    /// Returns the active `@` note-mention query immediately preceding the caret, ignoring email addresses.
    func activeMentionQuery() -> String? {
        guard let tv = textView, let storage = tv.textStorage else { return nil }
        let sel = tv.selectedRange()
        guard sel.length == 0, sel.location <= storage.length else { return nil }
        let ns = storage.string as NSString
        let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let beforeCaret = ns.substring(with: NSRange(location: lineRange.location, length: sel.location - lineRange.location))
        guard let atRange = beforeCaret.range(of: "@", options: .backwards) else { return nil }
        let tail = String(beforeCaret[beforeCaret.index(after: atRange.lowerBound)...])
        if tail.contains(where: { $0.isWhitespace || $0.isNewline }) { return nil }
        if atRange.lowerBound > beforeCaret.startIndex {
            let prev = beforeCaret[beforeCaret.index(before: atRange.lowerBound)]
            guard prev.unicodeScalars.allSatisfy({ Self.triggerBoundaryChars.contains($0) }) else { return nil }
        }
        return tail
    }

    func triggerMention() {
        guard let tv = textView, let storage = tv.textStorage else { return }
        let sel = tv.selectedRange()
        var needsSpace = false
        if sel.location > 0 && sel.location <= storage.length {
            let prevStr = (storage.string as NSString).substring(with: NSRange(location: sel.location - 1, length: 1))
            if let scalar = prevStr.unicodeScalars.first, !Self.triggerBoundaryChars.contains(scalar) {
                needsSpace = true
            }
        }
        tv.insertPlainTextAtCursor(needsSpace ? " @" : "@")
        focus()
    }

    /// Returns the screen-space rect of the active `@` trigger character (or current caret)
    /// so floating autocomplete panels can anchor right above or below `@`.
    func activeMentionScreenRect() -> NSRect? {
        guard let tv = textView, let storage = tv.textStorage, tv.window != nil else { return nil }
        if let tc = tv.textContainer, let lm = tv.layoutManager {
            lm.ensureLayout(for: tc)
        }
        let sel = tv.selectedRange()
        guard sel.location <= storage.length else { return nil }
        let ns = storage.string as NSString
        let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let beforeCaret = ns.substring(with: NSRange(location: lineRange.location, length: sel.location - lineRange.location))
        let targetRange: NSRange
        if let atRange = beforeCaret.range(of: "@", options: .backwards) {
            let offsetInLine = (String(beforeCaret[..<atRange.lowerBound]) as NSString).length
            let start = lineRange.location + offsetInLine
            targetRange = NSRange(location: start, length: min(1, max(0, storage.length - start)))
        } else {
            targetRange = NSRange(location: sel.location, length: 0)
        }
        var actual = NSRange(location: 0, length: 0)
        let rect = tv.firstRect(forCharacterRange: targetRange, actualRange: &actual)
        if rect.height > 0, rect.origin.x.isFinite, rect.origin.y.isFinite {
            return rect
        }
        return nil
    }

    func replaceActiveTag(with fullTag: String) {
        guard let tv = textView, let storage = tv.textStorage else { return }
        let sel = tv.selectedRange()
        guard sel.location <= storage.length else { return }
        let ns = storage.string as NSString
        let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let beforeCaret = ns.substring(with: NSRange(location: lineRange.location, length: sel.location - lineRange.location))
        if let hashRange = beforeCaret.range(of: "#", options: .backwards) {
            let offsetInLine = (String(beforeCaret[..<hashRange.lowerBound]) as NSString).length
            let startIdx = lineRange.location + offsetInLine
            let replaceRange = NSRange(location: startIdx, length: sel.location - startIdx)
            let replacement = "#\(fullTag) "
            tv.applyUndoableReplacement(
                range: replaceRange,
                with: replacement,
                newSelection: NSRange(location: startIdx + (replacement as NSString).length, length: 0)
            )
        }
    }

    /// Replaces `@<query>` with `[label](whim://note/<noteId>)` and selects `label` so the user can
    /// immediately type to rename the display text (or press → to keep the default summary).
    func replaceActiveMention(label: String, noteId: String) {
        guard let tv = textView, let storage = tv.textStorage else { return }
        let sel = tv.selectedRange()
        guard sel.location <= storage.length else { return }
        let ns = storage.string as NSString
        let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let beforeCaret = ns.substring(with: NSRange(location: lineRange.location, length: sel.location - lineRange.location))
        let cleanLabel = label
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let finalLabel = cleanLabel.isEmpty ? "笔记链接" : cleanLabel
        let replacement = "[\(finalLabel)](whim://note/\(noteId))"
        let labelLen = (finalLabel as NSString).length

        if let atRange = beforeCaret.range(of: "@", options: .backwards) {
            let offsetInLine = (String(beforeCaret[..<atRange.lowerBound]) as NSString).length
            let startIdx = lineRange.location + offsetInLine
            let replaceRange = NSRange(location: startIdx, length: sel.location - startIdx)
            tv.applyUndoableReplacement(
                range: replaceRange,
                with: replacement,
                newSelection: NSRange(location: startIdx + 1, length: labelLen)
            )
        } else {
            tv.applyUndoableReplacement(
                range: sel,
                with: replacement,
                newSelection: NSRange(location: sel.location + 1, length: labelLen)
            )
        }
        focus()
    }
}

/// SwiftUI wrapper around WhimNSTextView for true inline Cmd+V image editing.
struct InlineRichEditor: NSViewRepresentable {
    let controller: InlineEditorController
    var initialMarkdown: String = ""
    var initialAttachments: [WhimAttachment]? = nil
    var autoFocus: Bool = false
    var isDark: Bool = true
    var onTextChange: (String, [WhimAttachment]) -> Void
    var onFocusChange: (Bool) -> Void
    var onSubmit: () -> Void
    var onEscape: () -> Void
    var onNavigateSuggestion: ((Int) -> Bool)? = nil
    var onAcceptSuggestion: (() -> Bool)? = nil
    var onSelectionChange: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let tv = WhimNSTextView(frame: .zero)
        tv.isDarkTheme = isDark
        tv.drawsBackground = false
        tv.isRichText = true
        tv.importsGraphics = false
        tv.registerForDraggedTypes([.fileURL, .png, .tiff])
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.insertionPointColor = NSColor(red: 0.306, green: 0.490, blue: 0.369, alpha: 1.0)
        tv.textContainerInset = NSSize(width: 2, height: 4)
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = true
        tv.layoutManager?.allowsNonContiguousLayout = false
        tv.typingAttributes = tv.defaultTypingAttrs()
        tv.delegate = context.coordinator

        tv.onCommandReturn = onSubmit
        tv.onEscape = onEscape
        tv.onFocusChanged = onFocusChange
        tv.onNavigateSuggestion = onNavigateSuggestion
        tv.onAcceptSuggestion = onAcceptSuggestion
        tv.onContentChanged = { [weak tv] in
            guard let tv else { return }
            let (md, atts) = tv.serializeMarkdown()
            onTextChange(md, atts)
        }

        if !initialMarkdown.isEmpty {
            tv.loadMarkdown(initialMarkdown, attachments: initialAttachments)
            tv.highlightTags()
        }

        controller.textView = tv
        scroll.documentView = tv

        if autoFocus {
            DispatchQueue.main.async {
                tv.window?.makeFirstResponder(tv)
                tv.ensureCaretVisible()
            }
        }
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        if let tv = nsView.documentView as? WhimNSTextView {
            controller.textView = tv
            tv.applyTheme(isDark: isDark)
            tv.onCommandReturn = onSubmit
            tv.onEscape = onEscape
            tv.onNavigateSuggestion = onNavigateSuggestion
            tv.onAcceptSuggestion = onAcceptSuggestion
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: InlineRichEditor
        init(parent: InlineRichEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? WhimNSTextView else { return }
            tv.highlightTags()
            let (md, atts) = tv.serializeMarkdown()
            parent.onTextChange(md, atts)
            tv.ensureCaretVisible()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            parent.onSelectionChange?()
        }
    }
}
