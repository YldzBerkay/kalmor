import AppKit
import SwiftUI

/// Sleek floating searchable Clipboard History popup (Spotlight / Raycast–style).
/// Uses native Liquid Glass on macOS 26/27 Tahoe and `.regularMaterial` on macOS 14–15.
final class ClipboardPopupController {
    static let shared = ClipboardPopupController()

    private var panel: NSPanel?
    private var previousApp: NSRunningApplication?
    private var outsideMonitor: Any?

    func toggle() {
        if let p = panel, p.isVisible {
            close(restorePrevious: true)
        } else {
            show()
        }
    }

    func show() {
        previousApp = NSWorkspace.shared.frontmostApplication
        let size = NSSize(width: 460, height: 400)

        if panel == nil {
            let p = KeyablePanel(contentRect: NSRect(origin: .zero, size: size),
                                 styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.level = .floating
            p.hasShadow = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            panel = p
        }
        guard let panel else { return }

        let host = NSHostingView(rootView: ClipboardPopupView(
            manager: ClipboardManager.shared,
            onSelect: { [weak self] item in
                self?.close(restorePrevious: true)
                ClipboardManager.shared.copy(item, andPaste: true)
            },
            onCancel: { [weak self] in
                self?.close(restorePrevious: true)
            }
        ).tint(UIStyle.accent))
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
        if let screen {
            let vf = screen.visibleFrame
            let x = vf.midX - size.width / 2
            let y = vf.midY - size.height / 2 + 40
            panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        }

        NotificationCenter.default.post(name: .kalmorWillShowOwnUI, object: "ClipboardPopup")
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)

        removeOutsideMonitor()
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.close(restorePrevious: false)
        }
    }

    func close(restorePrevious: Bool) {
        removeOutsideMonitor()
        panel?.orderOut(nil)
        if restorePrevious, let prev = previousApp, !prev.isTerminated, prev.processIdentifier != getpid() {
            prev.activate(options: [.activateIgnoringOtherApps])
        }
    }

    private func removeOutsideMonitor() {
        if let m = outsideMonitor {
            NSEvent.removeMonitor(m)
            outsideMonitor = nil
        }
    }
}

private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private struct ClipboardPopupView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var manager: ClipboardManager
    let onSelect: (ClipboardItem) -> Void
    let onCancel: () -> Void

    @State private var query = ""
    @State private var selectedIndex = 0
    @State private var hoveredIndex: Int?
    @FocusState private var searchFocused: Bool

    private var filtered: [ClipboardItem] {
        let all = manager.sortedItems
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return all }
        return all.filter {
            $0.text.localizedCaseInsensitiveContains(q) || ($0.sourceApp?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Spotlight-style search header
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField(L10n.t("Pano geçmişinde ara…", en: "Search clipboard history…"), text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($searchFocused)
                    .onSubmit {
                        if filtered.indices.contains(selectedIndex) {
                            onSelect(filtered[selectedIndex])
                        }
                    }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                KeycapBadges(tokens: ["⎋"], fontSize: 10)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)

            Divider().opacity(0.4)

            if filtered.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 26))
                        .foregroundStyle(.secondary.opacity(0.6))
                    Text(query.isEmpty
                         ? L10n.t("Pano geçmişi boş", en: "Clipboard history is empty")
                         : L10n.t("Eşleşen kayıt bulunamadı", en: "No matching items"))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, item in
                                let isSel = (idx == selectedIndex)
                                let isHov = (idx == hoveredIndex)
                                HStack(spacing: 9) {
                                    if item.kind == .image, let thumb = manager.thumbnail(for: item) {
                                        Image(nsImage: thumb)
                                            .resizable()
                                            .aspectRatio(contentMode: .fill)
                                            .frame(width: 30, height: 22)
                                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(Color.primary.opacity(0.15), lineWidth: 0.5))
                                    } else {
                                        Image(systemName: item.isPinned ? "pin.fill" : "doc.text")
                                            .font(.system(size: 11.5, weight: .medium))
                                            .foregroundStyle(item.isPinned ? Color.orange : Color.secondary)
                                            .frame(width: 16)
                                    }
                                    Text(item.singleLinePreview)
                                        .font(.system(size: 12.5, weight: isSel ? .medium : .regular))
                                        .lineLimit(1)
                                    Spacer(minLength: 6)
                                    if let app = item.sourceApp {
                                        Text(app)
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    if item.isPinned || isSel || isHov {
                                        Button {
                                            manager.togglePin(item)
                                        } label: {
                                            Image(systemName: item.isPinned ? "pin.slash" : "pin")
                                                .font(.system(size: 11))
                                                .foregroundStyle(item.isPinned ? Color.orange : Color.secondary)
                                                .frame(width: 22, height: 22)
                                        }
                                        .buttonStyle(HoverPillButtonStyle(cornerRadius: 6))
                                        .help(item.isPinned ? L10n.t("Sabitlemeyi kaldır", en: "Unpin") : L10n.t("Sabitle", en: "Pin"))
                                    }
                                    if isSel {
                                        KeycapBadges(tokens: ["↵"], fontSize: 10)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(rowBackground(selected: isSel, hovered: isHov))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(isSel ? UIStyle.accent.opacity(0.38) : Color.clear, lineWidth: 0.6)
                                )
                                .contentShape(Rectangle())
                                .id(idx)
                                .onHover { hoveredIndex = $0 ? idx : (hoveredIndex == idx ? nil : hoveredIndex) }
                                .onTapGesture { onSelect(item) }
                            }
                        }
                        .padding(7)
                    }
                    .onChange(of: selectedIndex) { _, newIdx in
                        proxy.scrollTo(newIdx, anchor: .center)
                    }
                }
            }

            Divider().opacity(0.4)

            HStack(spacing: 10) {
                Text(L10n.t("\(filtered.count) kayıt", en: "\(filtered.count) items"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    KeycapBadges(tokens: ["↵"], fontSize: 9.5)
                    Text(L10n.t("Yapıştır", en: "Paste")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                HStack(spacing: 4) {
                    KeycapBadges(tokens: ["⎋"], fontSize: 9.5)
                    Text(L10n.t("Kapat", en: "Close")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                if !manager.items.isEmpty {
                    Button(L10n.t("Temizle", en: "Clear")) { manager.clearUnpinned() }
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .buttonStyle(HoverPillButtonStyle(cornerRadius: 6))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(width: 460, height: 400)
        .floatingGlassPanel(cornerRadius: UIStyle.panelRadius)
        .onAppear {
            selectedIndex = 0
            searchFocused = true
        }
        .onChange(of: query) { _, _ in selectedIndex = 0 }
        .onKeyPress(.upArrow) {
            selectedIndex = max(0, selectedIndex - 1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            selectedIndex = min(max(0, filtered.count - 1), selectedIndex + 1)
            return .handled
        }
        .onKeyPress(.escape) {
            onCancel()
            return .handled
        }
    }

    private func rowBackground(selected: Bool, hovered: Bool) -> some View {
        let color: Color = {
            if selected { return UIStyle.accent.opacity(scheme == .dark ? 0.28 : 0.18) }
            if hovered  { return scheme == .dark ? .white.opacity(0.08) : .black.opacity(0.055) }
            return .clear
        }()
        return RoundedRectangle(cornerRadius: 8, style: .continuous).fill(color)
    }
}
