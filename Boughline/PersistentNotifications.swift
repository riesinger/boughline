import SwiftUI

/// A notification from Home Assistant's `persistent_notification` integration, as the frontend's notification drawer shows it.
struct PersistentNotification: Decodable, Sendable, Identifiable, Equatable {
    let id: String
    let title: String?
    /// Markdown.
    let message: String
    let createdAt: Date?

    private enum CodingKeys: String, CodingKey {
        case id = "notification_id", title, message, createdAt = "created_at"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title).flatMap { $0.isEmpty ? nil : $0 }
        message = try container.decodeIfPresent(String.self, forKey: .message) ?? ""
        // Python's `isoformat()`, with or without microseconds.
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt).flatMap { text in
            (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
                ?? (try? Date.ISO8601FormatStyle().parse(text))
        }
    }
}

/// An event of `persistent_notification/subscribe`.
struct PersistentNotificationUpdate: Decodable, Sendable {
    let type: String
    let notifications: [String: PersistentNotification]
}

extension HomeModel {
    /// Newest first, as in the frontend's drawer.
    var sortedNotifications: [PersistentNotification] {
        notifications.values.sorted { ($0.createdAt ?? .distantPast, $0.id) > ($1.createdAt ?? .distantPast, $1.id) }
    }
}

struct NotificationsView: View {
    let model: HomeModel
    /// Opens a Home Assistant path, such as `/config/integrations`, that a notification links to.
    let open: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            Group {
                let notifications = model.sortedNotifications
                if notifications.isEmpty {
                    ContentUnavailableView("No notifications", systemImage: "bell.slash",
                                           description: Text("Notifications from Home Assistant appear here."))
                } else {
                    List(notifications) { notification in
                        NotificationRow(notification: notification) {
                            Task { await model.dismissNotification(notification.id) }
                        }
                        .swipeActions {
                            Button("Dismiss", systemImage: "xmark", role: .destructive) {
                                Task { await model.dismissNotification(notification.id) }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Notifications")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
                if model.notifications.count > 1 {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Dismiss all") { Task { await model.dismissAllNotifications() } }
                            .accessibilityIdentifier("dismiss-all-notifications")
                    }
                }
            }
            .environment(\.openURL, OpenURLAction { url in
                // Integrations link to frontend pages, such as `/config/repairs`.
                if url.scheme == nil, url.host == nil, url.path.hasPrefix("/") {
                    dismiss()
                    open(url.absoluteString)
                    return .handled
                }
                return ["http", "https"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded
            })
        }
    }
}

private struct NotificationRow: View {
    let notification: PersistentNotification
    let dismiss: () -> Void

    private var message: AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        return (try? AttributedString(markdown: notification.message, options: options))
            ?? AttributedString(notification.message)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title = notification.title {
                Text(verbatim: title)
                    .font(.headline)
            }
            Text(message)
                .font(.subheadline)
                .textSelection(.enabled)
            HStack(alignment: .firstTextBaseline) {
                if let date = notification.createdAt {
                    Text(date, format: .relative(presentation: .named))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Dismiss", action: dismiss)
                    .buttonStyle(.borderless)
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("dismiss-\(notification.id)")
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notification-\(notification.id)")
    }
}
