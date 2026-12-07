import AppKit
import SwiftUI

enum CommandPaletteAction: Identifiable {
    case switchTab(id: String, title: String, subtitle: String, icon: String, tab: SidebarTab)
    case openQuickCapture
    case syncNow
    case exportMarkdown
    case runBackup
    case openSettings
    case selectTag(String)
    case searchInFeed(String)
    case openNote(WhimNote)

    var id: String {
        switch self {
        case .switchTab(let id, _, _, _, _): return "tab:\(id)"
        case .openQuickCapture: return "act:quick_capture"
        case .syncNow: return "act:sync"
        case .exportMarkdown: return "act:export"
        case .runBackup: return "act:backup"
        case .openSettings: return "act:settings"
        case .selectTag(let path): return "tag:\(path)"
        case .searchInFeed(let q): return "search:\(q)"
        case .openNote(let n): return "note:\(n.id)"
        }
    }

    var title: String {
        switch self {
        case .switchTab(_, let title, _, _, _): return title
        case .openQuickCapture: return "新建闪念浮窗"
        case .syncNow: return "立即局域网同步"
        case .exportMarkdown: return "导出全部为 Markdown"
        case .runBackup: return "立即创建本地备份"
        case .openSettings: return "打开偏好设置"
        case .selectTag(let path): return "#\(path)"
        case .searchInFeed(let q): return "在笔记中全文搜索「\(q)」"
        case .openNote(let n):
            let firstLine = n.content
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first(where: { !$0.isEmpty }) ?? "无标题笔记"
            return String(firstLine.prefix(64))
        }
    }

    var subtitle: String {
        switch self {
        case .switchTab(_, _, let sub, _, _): return sub
        case .openQuickCapture: return "呼出全局悬浮速记 (\(GlobalHotKeyManager.shared.displayShortcut))"
        case .syncNow: return "与局域网内已配对设备双向增量同步"
        case .exportMarkdown: return "导出到下载目录（保留图片顺序）"
        case .runBackup: return "备份本地 SQLite 数据库"
        case .openSettings: return "外观、快捷键、局域网同步、复盘提醒 (⌘,)"
        case .selectTag: return "按标签筛选"
        case .searchInFeed: return "回车直接定位到主信息流搜索结果"
        case .openNote(let n):
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd HH:mm"
            return "回车定位并编辑 · \(f.string(from: Date(timeIntervalSince1970: TimeInterval(n.createdAt) / 1000.0)))"
        }
    }

    var icon: String {
        switch self {
        case .switchTab(_, _, _, let icon, _): return icon
        case .openQuickCapture: return "square.and.pencil"
        case .syncNow: return "arrow.triangle.2.circlepath"
        case .exportMarkdown: return "square.and.arrow.up"
        case .runBackup: return "externaldrive.badge.checkmark"
        case .openSettings: return "gearshape"
        case .selectTag: return "number"
        case .searchInFeed: return "magnifyingglass"
        case .openNote: return "doc.text"
        }
    }
}

struct CommandPaletteOverlay: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var vm: WhimStoreVM
    let onOpenQuickCapture: () -> Void
    let onOpenSettings: () -> Void
    let onSelectNote: (WhimNote) -> Void
    let onDismiss: () -> Void

    @State private var query: String = ""
    @State private var selectedIndex: Int = 0
    @State private var liveMatchedNotes: [WhimNote] = []
    @State private var searchWorkItem: DispatchWorkItem?
    @FocusState private var inputFocused: Bool

    private var baseItems: [CommandPaletteAction] {
        [
            .openQuickCapture,
            .switchTab(id: "all", title: "全部笔记", subtitle: "回到主时间线卡片流", icon: "square.grid.2x2.fill", tab: .all),
            .switchTab(id: "review", title: "每日回顾", subtitle: "按日期卡片式回顾当日闪念", icon: "sparkles", tab: .review),
            .switchTab(id: "random", title: "随机漫步", subtitle: "随机重温历史灵感", icon: "shuffle", tab: .random),
            .switchTab(id: "archived", title: "已归档", subtitle: "查看已归档的笔记", icon: "archivebox", tab: .archived),
            .switchTab(id: "trash", title: "最近删除", subtitle: "查看或恢复已删除的笔记", icon: "trash", tab: .trash),
            .syncNow,
            .exportMarkdown,
            .runBackup,
            .openSettings
        ]
    }

    private var filteredItems: [CommandPaletteAction] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            let topTags = vm.allFlatTags.prefix(4).map { CommandPaletteAction.selectTag($0) }
            return baseItems + topTags
        }

        var out: [CommandPaletteAction] = []
        let stripped = q.hasPrefix("#") ? String(q.dropFirst()) : q

        // 1. Tag matches
        let matchedTags = vm.allFlatTags
            .filter { $0.localizedCaseInsensitiveContains(stripped) }
            .prefix(5)
            .map { CommandPaletteAction.selectTag($0) }
        out.append(contentsOf: matchedTags)

        // 2. Command & tab matches
        let matchedCmds = baseItems.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.subtitle.localizedCaseInsensitiveContains(q)
        }
        out.append(contentsOf: matchedCmds)

        // 3. Direct FTS5 note matches
        out.append(contentsOf: liveMatchedNotes.prefix(5).map { CommandPaletteAction.openNote($0) })

        // 4. Fallback full-text search in main feed
        out.append(.searchInFeed(q))
        return out
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(scheme == .dark ? 0.45 : 0.22)
                .ignoresSafeArea()
                .onTapGesture { onDismiss() }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(FlomoPalette.accent(scheme))
                    TextField("搜索笔记、跳标签 #... 或执行命令...", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15))
                        .foregroundColor(FlomoPalette.textPrimary(scheme))
                        .focused($inputFocused)
                        .onSubmit { executeSelected() }
                    if !query.isEmpty {
                        Button {
                            query = ""
                            liveMatchedNotes = []
                            selectedIndex = 0
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundColor(FlomoPalette.textMuted(scheme))
                        }
                        .buttonStyle(.plain)
                    }
                    Text("ESC")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundColor(FlomoPalette.textMuted(scheme))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(RoundedRectangle(cornerRadius: 4).fill(FlomoPalette.canvas(scheme)))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)

                Divider().opacity(0.35)

                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(spacing: 2) {
                            let items = filteredItems
                            ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                                let active = idx == min(selectedIndex, max(0, items.count - 1))
                                Button {
                                    execute(item)
                                } label: {
                                    HStack(spacing: 11) {
                                        Image(systemName: item.icon)
                                            .font(.system(size: 13.5, weight: .medium))
                                            .foregroundColor(active ? .white : FlomoPalette.accent(scheme))
                                            .frame(width: 24, height: 24)
                                            .background(
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .fill(active ? Color.white.opacity(0.18) : FlomoPalette.accentSoft(scheme))
                                            )
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.title)
                                                .font(.system(size: 13.5, weight: .medium))
                                                .foregroundColor(active ? .white : FlomoPalette.textPrimary(scheme))
                                                .lineLimit(1)
                                            Text(item.subtitle)
                                                .font(.system(size: 11.5))
                                                .foregroundColor(active ? .white.opacity(0.82) : FlomoPalette.textMuted(scheme))
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        if active {
                                            Image(systemName: "return")
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundColor(.white.opacity(0.85))
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8.5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(active ? FlomoPalette.accent(scheme) : .clear)
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .id(idx)
                                .onHover { hovering in
                                    if hovering { selectedIndex = idx }
                                }
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: 340)
                    .onChange(of: selectedIndex) { _, newIdx in
                        proxy.scrollTo(newIdx, anchor: .center)
                    }
                }

                Divider().opacity(0.3)

                HStack(spacing: 14) {
                    Text("↑↓ 选择")
                    Text("↵ 执行")
                    Text("⌘F 页内搜索")
                    Spacer()
                    Text("Whim 命令面板")
                }
                .font(.system(size: 11))
                .foregroundColor(FlomoPalette.textMuted(scheme))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            .frame(width: 540)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(FlomoPalette.card(scheme))
                    .shadow(color: Color.black.opacity(scheme == .dark ? 0.55 : 0.18), radius: 28, y: 14)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(FlomoPalette.border(scheme), lineWidth: 1)
            )
            .padding(.top, 74)
            .background(
                Group {
                    Button("") { moveSelection(-1) }
                        .keyboardShortcut(.upArrow, modifiers: [])
                        .opacity(0)
                        .frame(width: 0, height: 0)
                    Button("") { moveSelection(1) }
                        .keyboardShortcut(.downArrow, modifiers: [])
                        .opacity(0)
                        .frame(width: 0, height: 0)
                    Button("") { onDismiss() }
                        .keyboardShortcut(.escape, modifiers: [])
                        .opacity(0)
                        .frame(width: 0, height: 0)
                }
            )
        }
        .onAppear {
            inputFocused = true
        }
        .onChange(of: query) { _, newVal in
            selectedIndex = 0
            scheduleLiveNoteSearch(newVal)
        }
    }

    private func scheduleLiveNoteSearch(_ q: String) {
        searchWorkItem?.cancel()
        let trimmed = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else {
            liveMatchedNotes = []
            return
        }
        let item = DispatchWorkItem {
            DispatchQueue.global(qos: .userInitiated).async {
                let page = try? CoreBridge.shared.listNotesPage(query: trimmed, limit: 6)
                DispatchQueue.main.async {
                    self.liveMatchedNotes = page?.notes ?? []
                }
            }
        }
        searchWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: item)
    }

    private func moveSelection(_ delta: Int) {
        let count = filteredItems.count
        guard count > 0 else { return }
        selectedIndex = (selectedIndex + delta + count) % count
    }

    private func executeSelected() {
        let items = filteredItems
        guard !items.isEmpty else { return }
        let idx = min(max(0, selectedIndex), items.count - 1)
        execute(items[idx])
    }

    private func execute(_ action: CommandPaletteAction) {
        onDismiss()
        switch action {
        case .switchTab(_, _, _, _, let tab):
            vm.activeTab = tab
            vm.applyFilter()
        case .openQuickCapture:
            onOpenQuickCapture()
        case .syncNow:
            vm.syncNow()
        case .exportMarkdown:
            vm.exportMarkdown()
        case .runBackup:
            vm.runBackup(force: true)
        case .openSettings:
            onOpenSettings()
        case .selectTag(let path):
            vm.activeTab = .tag(path)
            vm.applyFilter()
        case .searchInFeed(let q):
            vm.searchQuery = q
            vm.applyFilter()
        case .openNote(let note):
            onSelectNote(note)
        }
    }
}
