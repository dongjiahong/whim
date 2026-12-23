import SwiftUI

/// Reusable horizontal `#tag` autocomplete suggestion bar shared across composers.
struct TagSuggestionBar: View {
    @Environment(\.colorScheme) private var scheme
    let suggestions: [String]
    let selectedIndex: Int
    let onSelect: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(suggestions.enumerated()), id: \.element) { idx, tag in
                    let active = idx == min(selectedIndex, suggestions.count - 1)
                    Button {
                        onSelect(tag)
                    } label: {
                        Text("#\(tag)")
                            .font(.system(size: 12, weight: active ? .medium : .regular))
                            .foregroundColor(active ? .white : FlomoPalette.tagText(scheme))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(active ? FlomoPalette.accent(scheme) : FlomoPalette.tagBg(scheme))
                            )
                            .whimClickable(cornerRadius: 5, hoverFill: false)
                    }
                    .buttonStyle(WhimTactileButtonStyle(cornerRadius: 5))
                }
            }
        }
    }
}

/// Reusable `@` note-mention suggestion list allowing keyboard navigation (`↑`/`↓`, `↩`/`Tab`, `Esc`)
/// and click insertion of `[summary](whim://note/<id>)` with auto-selected display label.
struct NoteMentionSuggestionBar: View {
    @Environment(\.colorScheme) private var scheme
    let query: String
    let suggestions: [WhimNote]
    let selectedIndex: Int
    let onSelect: (WhimNote) -> Void

    private static let dateFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    private func formatMs(_ ms: Int64) -> String {
        Self.dateFmt.string(from: Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "at")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(FlomoPalette.accent(scheme))
                Text(query.isEmpty ? "引用最近笔记" : "搜索笔记：\(query)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(FlomoPalette.textSecondary(scheme))
                Spacer()
                Text("↑↓ 选择 · ↩ 插入并改名 · Esc 关闭")
                    .font(.system(size: 10))
                    .foregroundColor(FlomoPalette.textMuted(scheme))
            }
            .padding(.horizontal, 6)
            .padding(.top, 2)

            if suggestions.isEmpty {
                Text("未找到匹配的笔记")
                    .font(.system(size: 12))
                    .foregroundColor(FlomoPalette.textMuted(scheme))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(suggestions.enumerated()), id: \.element.id) { idx, note in
                        let active = idx == min(max(0, selectedIndex), suggestions.count - 1)
                        let label = WhimStoreVM.noteLabel(for: note)
                        Button {
                            onSelect(note)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "link")
                                    .font(.system(size: 10.5))
                                    .foregroundColor(active ? .white.opacity(0.9) : FlomoPalette.accent(scheme))
                                Text(label)
                                    .font(.system(size: 12.5, weight: active ? .medium : .regular))
                                    .foregroundColor(active ? .white : FlomoPalette.textPrimary(scheme))
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                Text(formatMs(note.createdAt))
                                    .font(.system(size: 10.5).monospacedDigit())
                                    .foregroundColor(active ? .white.opacity(0.8) : FlomoPalette.textMuted(scheme))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(active ? FlomoPalette.accent(scheme) : Color.clear)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(WhimTactileButtonStyle(cornerRadius: 6, pressScale: 0.995))
                    }
                }
            }
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(FlomoPalette.card(scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(FlomoPalette.border(scheme), lineWidth: 0.9)
        )
    }
}

/// Reusable inline editor for editing an existing reply (追记) directly inside
/// `NoteThreadSheet`, `FlomoNoteCard`, or `DeckCardItemView`.
struct InlineReplyEditorView: View {
    @Environment(\.colorScheme) private var scheme
    let reply: WhimNote
    let allFlatTags: [String]
    let onSearchMention: (String, String?, @escaping ([WhimNote]) -> Void) -> Void
    let onSave: (String, [WhimAttachment], @escaping (Bool) -> Void) -> Void
    let onCancel: () -> Void

    @StateObject private var editor = InlineEditorController()
    @State private var markdown: String = ""
    @State private var attachments: [WhimAttachment] = []
    @State private var isFocused: Bool = false
    @State private var isSaving: Bool = false

    @State private var activeTagQuery: String? = nil
    @State private var selectedTagIndex: Int = 0
    @State private var activeMentionQuery: String? = nil
    @State private var mentionSuggestions: [WhimNote] = []
    @State private var selectedMentionIndex: Int = 0
    @State private var mentionDismissed: Bool = false

    private var canSave: Bool {
        !isSaving && (!markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    private var tagSuggestions: [String] {
        guard let q = activeTagQuery else { return [] }
        return allFlatTags.filter { q.isEmpty || $0.localizedCaseInsensitiveContains(q) }.prefix(6).map { $0 }
    }

    private var showMentionBar: Bool {
        activeMentionQuery != nil && !mentionDismissed
    }

    private func refreshAutocomplete() {
        let mQuery = editor.activeMentionQuery()
        if let mQuery {
            if mQuery != activeMentionQuery {
                mentionDismissed = false
                selectedMentionIndex = 0
            }
            activeMentionQuery = mQuery
            activeTagQuery = nil
            onSearchMention(mQuery, reply.id) { items in
                if self.activeMentionQuery == mQuery {
                    self.mentionSuggestions = items
                    self.selectedMentionIndex = 0
                }
            }
            return
        }
        activeMentionQuery = nil
        mentionSuggestions = []
        mentionDismissed = false

        let tQuery = editor.activeTagQuery()
        if tQuery != activeTagQuery {
            selectedTagIndex = 0
        }
        activeTagQuery = tQuery
    }

    private func acceptMention(_ note: WhimNote) {
        let label = WhimStoreVM.noteLabel(for: note)
        editor.replaceActiveMention(label: label, noteId: note.id)
        activeMentionQuery = nil
        mentionSuggestions = []
        selectedMentionIndex = 0
    }

    private func save() {
        let (md, atts) = editor.serialize()
        let trimmed = md.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!trimmed.isEmpty || !atts.isEmpty), !isSaving else { return }
        isSaving = true
        onSave(trimmed, atts) { ok in
            self.isSaving = false
            if ok {
                self.onCancel()
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            InlineRichEditor(
                controller: editor,
                initialMarkdown: reply.content,
                initialAttachments: reply.attachments,
                autoFocus: true,
                isDark: scheme == .dark,
                onTextChange: { md, atts in
                    markdown = md
                    attachments = atts
                    refreshAutocomplete()
                },
                onFocusChange: { focused in isFocused = focused },
                onSubmit: save,
                onEscape: {
                    if showMentionBar {
                        mentionDismissed = true
                    } else if activeTagQuery != nil {
                        activeTagQuery = nil
                    } else {
                        onCancel()
                    }
                },
                onNavigateSuggestion: { delta in
                    if showMentionBar, !mentionSuggestions.isEmpty {
                        selectedMentionIndex = (selectedMentionIndex + delta + mentionSuggestions.count) % mentionSuggestions.count
                        return true
                    }
                    let tags = tagSuggestions
                    if !tags.isEmpty {
                        selectedTagIndex = (selectedTagIndex + delta + tags.count) % tags.count
                        return true
                    }
                    return false
                },
                onAcceptSuggestion: {
                    if showMentionBar, !mentionSuggestions.isEmpty {
                        let safeIdx = min(max(0, selectedMentionIndex), mentionSuggestions.count - 1)
                        acceptMention(mentionSuggestions[safeIdx])
                        return true
                    }
                    let tags = tagSuggestions
                    if !tags.isEmpty {
                        let safeIdx = min(max(0, selectedTagIndex), tags.count - 1)
                        editor.replaceActiveTag(with: tags[safeIdx])
                        activeTagQuery = nil
                        selectedTagIndex = 0
                        return true
                    }
                    return false
                }
            )
            .frame(height: !attachments.isEmpty ? 180 : 112)
            .padding(6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(FlomoPalette.composer(scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(isFocused ? FlomoPalette.accent(scheme) : FlomoPalette.border(scheme), lineWidth: isFocused ? 1.2 : 0.9)
            )

            if showMentionBar, let q = activeMentionQuery {
                NoteMentionSuggestionBar(
                    query: q,
                    suggestions: mentionSuggestions,
                    selectedIndex: selectedMentionIndex,
                    onSelect: acceptMention
                )
            } else if !tagSuggestions.isEmpty {
                TagSuggestionBar(
                    suggestions: tagSuggestions,
                    selectedIndex: selectedTagIndex,
                    onSelect: { tag in
                        editor.replaceActiveTag(with: tag)
                        activeTagQuery = nil
                        selectedTagIndex = 0
                    }
                )
            }

            HStack(spacing: 6) {
                Button {
                    editor.insertSnippet(markdown.isEmpty || markdown.hasSuffix(" ") || markdown.hasSuffix("\n") ? "#" : " #")
                    editor.focus()
                } label: {
                    Image(systemName: "number")
                        .font(.system(size: 13))
                        .foregroundColor(FlomoPalette.textSecondary(scheme))
                        .frame(width: 26, height: 24)
                        .whimClickable(cornerRadius: 5, hoverFill: true)
                }
                .buttonStyle(WhimTactileButtonStyle(cornerRadius: 5))
                .help("插入标签 (#)")

                Button {
                    editor.triggerMention()
                } label: {
                    Image(systemName: "at")
                        .font(.system(size: 13))
                        .foregroundColor(FlomoPalette.textSecondary(scheme))
                        .frame(width: 26, height: 24)
                        .whimClickable(cornerRadius: 5, hoverFill: true)
                }
                .buttonStyle(WhimTactileButtonStyle(cornerRadius: 5))
                .help("引用其他笔记 (@)")

                Button {
                    editor.pickImageFromFinder()
                } label: {
                    Image(systemName: "photo")
                        .font(.system(size: 13))
                        .foregroundColor(FlomoPalette.textSecondary(scheme))
                        .frame(width: 26, height: 24)
                        .whimClickable(cornerRadius: 5, hoverFill: true)
                }
                .buttonStyle(WhimTactileButtonStyle(cornerRadius: 5))
                .help("从本地选择图片插入光标处（剪贴板图片直接 ⌘V）")

                Spacer()

                Button(action: onCancel) {
                    Text("取消")
                        .font(.system(size: 12))
                        .foregroundColor(FlomoPalette.textSecondary(scheme))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .whimClickable(cornerRadius: 6, hoverFill: true)
                }
                .buttonStyle(WhimTactileButtonStyle(cornerRadius: 6))

                WhimPrimaryButton(
                    title: isSaving ? "保存中..." : "保存",
                    compact: true,
                    action: save
                )
                .disabled(!canSave)
            }
        }
        .onAppear {
            markdown = reply.content
            attachments = reply.attachments ?? []
        }
    }
}
