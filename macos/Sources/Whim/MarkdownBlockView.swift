import AppKit
import SwiftUI

private final class MarkdownBlockBox: NSObject {
    let chunks: [MarkdownChunk]
    init(_ chunks: [MarkdownChunk]) { self.chunks = chunks }
}

enum MarkdownChunk: Identifiable, Equatable {
    case richText(id: Int, attributed: AttributedString)
    case taskItem(id: Int, indentLevel: Int, taskIndex: Int, done: Bool, attributed: AttributedString)
    case codeBlock(id: Int, lang: String, code: String)

    var id: Int {
        switch self {
        case .richText(let id, _): return id
        case .taskItem(let id, _, _, _, _): return id
        case .codeBlock(let id, _, _): return id
        }
    }
}

private enum MarkdownRenderCache {
    private static let chunkCache: NSCache<NSString, MarkdownBlockBox> = {
        let c = NSCache<NSString, MarkdownBlockBox>()
        c.countLimit = 600
        return c
    }()

    private static let parseOpts = AttributedString.MarkdownParsingOptions(
        interpretedSyntax: .inlineOnlyPreservingWhitespace
    )

    private static let inlineTagRegex = try! NSRegularExpression(
        pattern: #"(^|[\s(\[{（【「『，。、；：！？,.;:!?])(#([^\s#,.;:!?，。、；：！？)\]}）】」』]+))"#,
        options: [.anchorsMatchLines]
    )

    private static let inlineURLRegex = try! NSRegularExpression(
        pattern: #"https?://[^\s<>\"'\)\]）】」』，。、；：！？]+"#,
        options: [.caseInsensitive]
    )

    private static let inlineWhimURLRegex = try! NSRegularExpression(
        pattern: #"whim://note/[A-Za-z0-9_-]+"#,
        options: [.caseInsensitive]
    )

    static func chunks(for text: String, scheme: ColorScheme, highlightQuery: String, taskOffset: Int) -> [MarkdownChunk] {
        let isDark = scheme == .dark
        let trimmedQ = highlightQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = "\(isDark ? "d" : "l")|\(taskOffset)|\(trimmedQ)|\(text)" as NSString
        if let hit = chunkCache.object(forKey: key) {
            return hit.chunks
        }
        let parsed = buildChunks(text: text, scheme: scheme, highlightQuery: trimmedQ, taskOffset: taskOffset)
        chunkCache.setObject(MarkdownBlockBox(parsed), forKey: key)
        return parsed
    }

    private static func indentLevel(of line: String) -> Int {
        var spaces = 0
        for ch in line {
            if ch == " " {
                spaces += 1
            } else if ch == "\t" {
                spaces += 2
            } else {
                break
            }
        }
        return min(spaces / 2, 6)
    }

    private static func bulletSymbol(for level: Int) -> String {
        switch level % 3 {
        case 0: return "•"
        case 1: return "◦"
        default: return "▪"
        }
    }

    private static func parseOrderedList(_ s: String) -> (String, String)? {
        guard let dot = s.firstIndex(of: ".") else { return nil }
        let prefix = s[..<dot]
        guard !prefix.isEmpty, prefix.allSatisfy({ $0.isNumber }) else { return nil }
        let afterDot = s.index(after: dot)
        guard afterDot < s.endIndex, s[afterDot] == " " else { return nil }
        let body = String(s[s.index(after: afterDot)...])
        return (String(prefix), body)
    }

    private static func applyInlineTags(to attr: inout AttributedString, scheme: ColorScheme) {
        let plain = String(attr.characters)
        guard plain.contains("#") else { return }
        let ns = plain as NSString
        let matches = inlineTagRegex.matches(in: plain, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return }

        let tagFg = FlomoPalette.tagText(scheme)
        let tagBg = FlomoPalette.tagBg(scheme)

        for m in matches {
            let tokenNSRange = m.range(at: 2)
            let rawTag = ns.substring(with: m.range(at: 3))
            let normalized = rawTag
                .split(separator: "/")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: "/")
            guard !normalized.isEmpty,
                  let swiftRange = Range(tokenNSRange, in: plain),
                  let attrRange = Range(swiftRange, in: attr) else { continue }
            attr[attrRange].foregroundColor = tagFg
            attr[attrRange].backgroundColor = tagBg
            if let encoded = normalized.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
               let url = URL(string: "whim-tag://tag/\(encoded)") {
                attr[attrRange].link = url
            }
        }
    }

    private static func applySearchHighlight(to attr: inout AttributedString, query: String, scheme: ColorScheme) {
        guard !query.isEmpty else { return }
        let plain = String(attr.characters)
        var searchStart = plain.startIndex
        let bg = scheme == .dark ? Color(hex: 0xF59E0B).opacity(0.36) : Color(hex: 0xF59E0B).opacity(0.30)
        while searchStart < plain.endIndex,
              let range = plain.range(of: query, options: .caseInsensitive, range: searchStart..<plain.endIndex) {
            if let attrRange = Range(range, in: attr) {
                attr[attrRange].backgroundColor = bg
            }
            searchStart = range.upperBound
        }
    }

    private static func applyMarkdownLinkStyles(to attr: inout AttributedString, scheme: ColorScheme) {
        let whimFg = FlomoPalette.accent(scheme)
        let whimBg = FlomoPalette.accentSoft(scheme)
        let webFg = FlomoPalette.tagText(scheme)
        let linkRuns: [(Range<AttributedString.Index>, URL)] = attr.runs.compactMap { run in
            guard let url = run.link else { return nil }
            return (run.range, url)
        }
        for (range, url) in linkRuns {
            if url.scheme?.lowercased() == "whim" {
                attr[range].foregroundColor = whimFg
                attr[range].backgroundColor = whimBg
                attr[range].underlineStyle = .single
            } else {
                attr[range].foregroundColor = webFg
                attr[range].underlineStyle = .single
            }
        }
    }

    private static func inlineAttributed(
        _ raw: String,
        size: CGFloat = 14.5,
        weight: Font.Weight = .regular,
        color: Color,
        scheme: ColorScheme,
        highlightQuery: String,
        strikethrough: Bool = false
    ) -> AttributedString {
        var attr: AttributedString
        if (raw.contains("*") || raw.contains("_") || raw.contains("`") || raw.contains("~") || raw.contains("[")),
           let parsed = try? AttributedString(markdown: raw, options: parseOpts) {
            attr = parsed
        } else {
            attr = AttributedString(raw)
        }
        attr.font = .system(size: size, weight: weight)
        attr.foregroundColor = color
        if strikethrough {
            attr.strikethroughStyle = .single
        }
        applyMarkdownLinkStyles(to: &attr, scheme: scheme)
        applyInlineTags(to: &attr, scheme: scheme)
        applyInlineURLs(to: &attr, scheme: scheme)
        applySearchHighlight(to: &attr, query: highlightQuery, scheme: scheme)
        return attr
    }

    private static func applyInlineURLs(to attr: inout AttributedString, scheme: ColorScheme) {
        let plain = String(attr.characters)
        let hasWeb = plain.contains("http://") || plain.contains("https://")
        let hasWhim = plain.contains("whim://")
        guard hasWeb || hasWhim else { return }
        let ns = plain as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        if hasWeb {
            let matches = inlineURLRegex.matches(in: plain, options: [], range: fullRange)
            let linkColor = FlomoPalette.tagText(scheme)
            for m in matches {
                let raw = ns.substring(with: m.range)
                guard let url = URL(string: raw),
                      let swiftRange = Range(m.range, in: plain),
                      let attrRange = Range(swiftRange, in: attr) else { continue }
                if attr[attrRange].link == nil {
                    attr[attrRange].link = url
                    attr[attrRange].foregroundColor = linkColor
                    attr[attrRange].underlineStyle = .single
                }
            }
        }

        if hasWhim {
            let matches = inlineWhimURLRegex.matches(in: plain, options: [], range: fullRange)
            let whimFg = FlomoPalette.accent(scheme)
            let whimBg = FlomoPalette.accentSoft(scheme)
            for m in matches {
                let raw = ns.substring(with: m.range)
                guard let url = URL(string: raw),
                      let swiftRange = Range(m.range, in: plain),
                      let attrRange = Range(swiftRange, in: attr) else { continue }
                if attr[attrRange].link == nil {
                    attr[attrRange].link = url
                    attr[attrRange].foregroundColor = whimFg
                    attr[attrRange].backgroundColor = whimBg
                    attr[attrRange].underlineStyle = .single
                }
            }
        }
    }

    private static func buildChunks(text: String, scheme: ColorScheme, highlightQuery: String, taskOffset: Int) -> [MarkdownChunk] {
        let rawLines = text.components(separatedBy: "\n")
        var out: [MarkdownChunk] = []
        var chunkId = 0
        var taskIdx = taskOffset

        let primary = FlomoPalette.textPrimary(scheme)
        let secondary = FlomoPalette.textSecondary(scheme)
        let muted = FlomoPalette.textMuted(scheme)
        let accent = FlomoPalette.accent(scheme)

        var textBuffer = AttributedString()
        var hasTextInBuffer = false

        func flushTextBuffer() {
            if hasTextInBuffer {
                out.append(.richText(id: chunkId, attributed: textBuffer))
                chunkId += 1
                textBuffer = AttributedString()
                hasTextInBuffer = false
            }
        }

        func appendLine(_ lineAttr: AttributedString) {
            if hasTextInBuffer {
                textBuffer.append(AttributedString("\n"))
            }
            textBuffer.append(lineAttr)
            hasTextInBuffer = true
        }

        var inCode = false
        var codeLang = ""
        var codeBuf: [String] = []

        for line in rawLines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if !inCode {
                    flushTextBuffer()
                    inCode = true
                    codeLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    codeBuf = []
                } else {
                    out.append(.codeBlock(id: chunkId, lang: codeLang, code: codeBuf.joined(separator: "\n")))
                    chunkId += 1
                    inCode = false
                    codeLang = ""
                    codeBuf = []
                }
                continue
            }
            if inCode {
                codeBuf.append(line)
                continue
            }

            let level = indentLevel(of: line)
            let indentStr = level > 0 ? String(repeating: "    ", count: level) : ""

            if trimmed.isEmpty {
                appendLine(AttributedString(""))
            } else if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                var rule = AttributedString("────────────────────────")
                rule.font = .system(size: 12)
                rule.foregroundColor = muted.opacity(0.45)
                appendLine(rule)
            } else if trimmed.hasPrefix("#### ") {
                appendLine(inlineAttributed(String(trimmed.dropFirst(5)), size: 14.5, weight: .semibold, color: primary, scheme: scheme, highlightQuery: highlightQuery))
            } else if trimmed.hasPrefix("### ") {
                appendLine(inlineAttributed(String(trimmed.dropFirst(4)), size: 15, weight: .semibold, color: primary, scheme: scheme, highlightQuery: highlightQuery))
            } else if trimmed.hasPrefix("## ") {
                appendLine(inlineAttributed(String(trimmed.dropFirst(3)), size: 16.5, weight: .bold, color: primary, scheme: scheme, highlightQuery: highlightQuery))
            } else if trimmed.hasPrefix("# ") {
                appendLine(inlineAttributed(String(trimmed.dropFirst(2)), size: 18, weight: .bold, color: primary, scheme: scheme, highlightQuery: highlightQuery))
            } else if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") {
                flushTextBuffer()
                let done = !trimmed.hasPrefix("- [ ] ")
                let currentTaskIdx = taskIdx
                taskIdx += 1
                let bodyAttr = inlineAttributed(
                    String(trimmed.dropFirst(6)),
                    color: done ? secondary : primary,
                    scheme: scheme,
                    highlightQuery: highlightQuery,
                    strikethrough: done
                )
                out.append(.taskItem(id: chunkId, indentLevel: level, taskIndex: currentTaskIdx, done: done, attributed: bodyAttr))
                chunkId += 1
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                var row = AttributedString("\(indentStr)\(bulletSymbol(for: level)) ")
                row.font = .system(size: 14, weight: .bold)
                row.foregroundColor = secondary
                row.append(inlineAttributed(String(trimmed.dropFirst(2)), color: primary, scheme: scheme, highlightQuery: highlightQuery))
                appendLine(row)
            } else if let (num, bodyText) = parseOrderedList(trimmed) {
                var row = AttributedString("\(indentStr)\(num). ")
                row.font = .system(size: 13.5).monospacedDigit()
                row.foregroundColor = secondary
                row.append(inlineAttributed(bodyText, color: primary, scheme: scheme, highlightQuery: highlightQuery))
                appendLine(row)
            } else if trimmed.hasPrefix("> ") {
                var row = AttributedString("\(indentStr)▎ ")
                row.font = .system(size: 14, weight: .semibold)
                row.foregroundColor = accent.opacity(0.8)
                row.append(inlineAttributed(String(trimmed.dropFirst(2)), color: secondary, scheme: scheme, highlightQuery: highlightQuery))
                appendLine(row)
            } else {
                var row = indentStr.isEmpty ? AttributedString() : AttributedString(indentStr)
                row.append(inlineAttributed(trimmed, color: primary, scheme: scheme, highlightQuery: highlightQuery))
                appendLine(row)
            }
        }

        if inCode && !codeBuf.isEmpty {
            out.append(.codeBlock(id: chunkId, lang: codeLang, code: codeBuf.joined(separator: "\n")))
        } else {
            flushTextBuffer()
        }
        return out
    }
}

/// Counts how many markdown task items (`- [ ] ` / `- [x] `) exist in a text block.
func countMarkdownTasks(in text: String) -> Int {
    var count = 0
    var inCode = false
    for line in text.components(separatedBy: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("```") {
            inCode.toggle()
            continue
        }
        if !inCode && (trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ")) {
            count += 1
        }
    }
    return count
}

/// Toggles the N-th markdown task checkbox in full note content and returns the updated markdown.
func toggleMarkdownTask(in content: String, index targetIndex: Int) -> String? {
    var lines = content.components(separatedBy: "\n")
    var idx = 0
    var inCode = false
    for i in lines.indices {
        let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("```") {
            inCode.toggle()
            continue
        }
        if inCode { continue }
        if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") {
            if idx == targetIndex {
                if let range = lines[i].range(of: "- [ ] ") {
                    lines[i].replaceSubrange(range, with: "- [x] ")
                } else if let range = lines[i].range(of: "- [x] ") {
                    lines[i].replaceSubrange(range, with: "- [ ] ")
                } else if let range = lines[i].range(of: "- [X] ") {
                    lines[i].replaceSubrange(range, with: "- [ ] ")
                }
                return lines.joined(separator: "\n")
            }
            idx += 1
        }
    }
    return nil
}

/// High-performance Markdown renderer: keeps `#tag/subtag` inline with click-to-filter,
/// supports interactive task checkboxes and search keyword highlighting.
struct MarkdownBlockView: View, Equatable {
    @Environment(\.colorScheme) private var scheme
    let text: String
    var highlightQuery: String = ""
    var taskOffset: Int = 0
    var onTapTag: ((String) -> Void)? = nil
    var onToggleTask: ((Int) -> Void)? = nil
    var onOpenNoteLink: ((URL) -> Void)? = nil

    static func == (lhs: MarkdownBlockView, rhs: MarkdownBlockView) -> Bool {
        lhs.text == rhs.text &&
        lhs.highlightQuery == rhs.highlightQuery &&
        lhs.taskOffset == rhs.taskOffset
    }

    var body: some View {
        let chunks = MarkdownRenderCache.chunks(for: text, scheme: scheme, highlightQuery: highlightQuery, taskOffset: taskOffset)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(chunks) { chunk in
                switch chunk {
                case .richText(_, let attr):
                    Text(attr)
                        .lineSpacing(6)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .environment(\.openURL, OpenURLAction { url in
                            if url.scheme == "whim-tag" {
                                let rawPath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                                let decoded = rawPath.removingPercentEncoding ?? rawPath
                                if !decoded.isEmpty {
                                    onTapTag?(decoded)
                                }
                                return .handled
                            }
                            if url.scheme?.lowercased() == "whim", let onOpenNoteLink {
                                onOpenNoteLink(url)
                                return .handled
                            }
                            return .systemAction
                        })
                case .taskItem(_, let indentLevel, let taskIndex, let done, let attr):
                    MarkdownTaskRow(
                        indentLevel: indentLevel,
                        done: done,
                        attributed: attr,
                        interactive: onToggleTask != nil,
                        onToggle: { onToggleTask?(taskIndex) },
                        onTapTag: onTapTag,
                        onOpenNoteLink: onOpenNoteLink
                    )
                case .codeBlock(_, let lang, let code):
                    MarkdownCodeBlockCard(lang: lang, code: code)
                }
            }
        }
    }
}

private struct MarkdownTaskRow: View {
    @Environment(\.colorScheme) private var scheme
    let indentLevel: Int
    let done: Bool
    let attributed: AttributedString
    let interactive: Bool
    let onToggle: () -> Void
    let onTapTag: ((String) -> Void)?
    let onOpenNoteLink: ((URL) -> Void)?

    @State private var isHovered: Bool = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button {
                guard interactive else { return }
                withAnimation(.spring(response: 0.22, dampingFraction: 0.72)) {
                    onToggle()
                }
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                        .fill(
                            done
                                ? FlomoPalette.accent(scheme)
                                : (isHovered && interactive ? FlomoPalette.accentSoft(scheme) : Color.clear)
                        )
                        .frame(width: 16, height: 16)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                .stroke(
                                    done || (isHovered && interactive)
                                        ? FlomoPalette.accent(scheme)
                                        : FlomoPalette.textMuted(scheme).opacity(0.65),
                                    lineWidth: done ? 0 : 1.4
                                )
                        )
                    if done {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(.white)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!interactive)
            .offset(y: 2)
            .onHover { hovering in
                isHovered = hovering
                if interactive {
                    if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                }
            }
            .onDisappear {
                if isHovered && interactive {
                    isHovered = false
                    NSCursor.pop()
                }
            }

            Text(attributed)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
                .opacity(done ? 0.62 : 1.0)
                .textSelection(.enabled)
                .environment(\.openURL, OpenURLAction { url in
                    if url.scheme == "whim-tag" {
                        let rawPath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        let decoded = rawPath.removingPercentEncoding ?? rawPath
                        if !decoded.isEmpty {
                            onTapTag?(decoded)
                        }
                        return .handled
                    }
                    if url.scheme?.lowercased() == "whim", let onOpenNoteLink {
                        onOpenNoteLink(url)
                        return .handled
                    }
                    return .systemAction
                })
        }
        .padding(.leading, CGFloat(indentLevel * 18))
    }
}

private struct MarkdownCodeBlockCard: View {
    @Environment(\.colorScheme) private var scheme
    let lang: String
    let code: String
    @State private var copied: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(lang.isEmpty ? "code" : lang)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundColor(FlomoPalette.textMuted(scheme))
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        copied = false
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10, weight: .medium))
                        Text(copied ? "已复制" : "复制")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundColor(copied ? FlomoPalette.accent(scheme) : FlomoPalette.textMuted(scheme))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(copied ? FlomoPalette.accentSoft(scheme) : FlomoPalette.card(scheme).opacity(0.7))
                    )
                }
                .buttonStyle(.plain)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundColor(FlomoPalette.textPrimary(scheme))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(FlomoPalette.canvas(scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(FlomoPalette.border(scheme), lineWidth: 0.8)
        )
    }
}
