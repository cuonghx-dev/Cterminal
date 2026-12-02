import SwiftUI

struct NotificationsPage: View {
    @EnvironmentObject var notificationStore: TerminalNotificationStore
    @EnvironmentObject var tabManager: TabManager
    @Binding var selection: SidebarSelection
    @FocusState private var focusedNotificationId: UUID?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            if notificationStore.notifications.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(notificationStore.notifications) { notification in
                            NotificationRow(
                                notification: notification,
                                tabTitle: tabTitle(for: notification.tabId),
                                onOpen: {
                                    tabManager.focusTabFromNotification(notification.tabId, surfaceId: notification.surfaceId)
                                    markReadIfFocused(notification)
                                    selection = .tabs
                                },
                                onClear: {
                                    notificationStore.remove(id: notification.id)
                                },
                                focusedNotificationId: $focusedNotificationId
                            )
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear(perform: setInitialFocus)
        .onChange(of: notificationStore.notifications.first?.id) { _ in
            setInitialFocus()
        }
    }

    private func setInitialFocus() {
        // Only set focus when the notifications page is visible
        // to avoid stealing focus from the terminal when notifications arrive
        guard selection == .notifications else { return }
        guard let firstId = notificationStore.notifications.first?.id else {
            focusedNotificationId = nil
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            focusedNotificationId = firstId
        }
    }

    private var header: some View {
        HStack {
            Text("Notifications")
                .font(.title2)
                .fontWeight(.semibold)

            Spacer()

            if !notificationStore.notifications.isEmpty {
                Button("Clear All") {
                    notificationStore.clearAll()
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "bell.slash")
                .font(.system(size: 32))
                .foregroundColor(.secondary)
            Text("No notifications yet")
                .font(.headline)
            Text("Desktop notifications will appear here for quick review.")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func tabTitle(for tabId: UUID) -> String? {
        tabManager.tabs.first(where: { $0.id == tabId })?.title
    }

    private func markReadIfFocused(_ notification: TerminalNotification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            guard tabManager.selectedTabId == notification.tabId else { return }
            if let surfaceId = notification.surfaceId {
                guard tabManager.focusedSurfaceId(for: notification.tabId) == surfaceId else { return }
            }
            notificationStore.markRead(id: notification.id)
        }
    }
}

/// Notification list row shared by the sidebar Notifications page and the titlebar popover.
struct NotificationRow: View {
    let notification: TerminalNotification
    let tabTitle: String?
    let onOpen: () -> Void
    let onClear: () -> Void
    let focusedNotificationId: FocusState<UUID?>.Binding
    /// Tighter spacing for the titlebar popover.
    var compact: Bool = false

    @State private var isHovering = false
    @State private var isHoveringClear = false

    var body: some View {
        HStack(alignment: .top, spacing: compact ? 10 : 12) {
            Button(action: onOpen) {
                HStack(alignment: .top, spacing: compact ? 10 : 12) {
                    Circle()
                        .fill(notification.isRead ? Color.clear : Color.accentColor)
                        .frame(width: 8, height: 8)
                        .overlay(
                            Circle()
                                .stroke(Color.accentColor.opacity(notification.isRead ? 0.2 : 1), lineWidth: 1)
                        )
                        .padding(.top, 6)

                    VStack(alignment: .leading, spacing: compact ? 4 : 6) {
                        HStack {
                            Text(notification.title)
                                .font(.headline)
                                .foregroundColor(.primary)
                            Spacer()
                            Text(timestampText)
                                .font(.caption.monospacedDigit())
                                .foregroundColor(.secondary)
                                .help(notification.createdAt.formatted(date: .complete, time: .standard))
                        }

                        if !notification.subtitle.isEmpty {
                            Text(notification.subtitle)
                                .font(.subheadline.weight(.medium))
                                .foregroundColor(.primary.opacity(0.8))
                                .lineLimit(1)
                        }

                        if !notification.body.isEmpty {
                            Text(notification.body)
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .lineLimit(3)
                        }

                        if let tabTitle {
                            Label(tabTitle, systemImage: "terminal")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 0)
                }
                .padding(.trailing, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityTitle)
            .accessibilityHint("Opens the tab that sent this notification")
            .focusable()
            .focused(focusedNotificationId, equals: notification.id)
            .modifier(DefaultActionModifier(isActive: focusedNotificationId.wrappedValue == notification.id))

            Button(action: onClear) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundColor(isHoveringClear ? .primary : .secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHoveringClear = $0 }
            .help("Dismiss Notification")
            .accessibilityLabel("Dismiss Notification")
            .opacity(isHovering || !notification.isRead ? 1 : 0.6)
        }
        .padding(compact ? 10 : 12)
        .background(
            RoundedRectangle(cornerRadius: compact ? 8 : 10)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: compact ? 8 : 10)
                .strokeBorder(Color.primary.opacity(isHovering ? 0.12 : 0.05), lineWidth: 1)
        )
        .onHover { isHovering = $0 }
    }

    /// Time only for today, otherwise include the day so older entries are unambiguous.
    private var timestampText: String {
        let date = notification.createdAt
        if Calendar.current.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if Calendar.current.isDateInYesterday(date) {
            return "Yesterday " + date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    private var accessibilityTitle: String {
        var parts: [String] = []
        if !notification.isRead { parts.append("Unread") }
        parts.append(notification.title)
        if !notification.subtitle.isEmpty { parts.append(notification.subtitle) }
        if !notification.body.isEmpty { parts.append(notification.body) }
        if let tabTitle { parts.append("from \(tabTitle)") }
        return parts.joined(separator: ", ")
    }
}

struct DefaultActionModifier: ViewModifier {
    let isActive: Bool

    func body(content: Content) -> some View {
        if isActive {
            content.keyboardShortcut(.defaultAction)
        } else {
            content
        }
    }
}
