import SwiftUI

/// One problem or warning in the message area; `id` names its cause.
public struct PanelMessage: Identifiable, Equatable, Sendable {
    /// The cause the message is about; stable while the message stays.
    public let id: String
    /// Severity tone: `.yellow` for a warning, `.red` for an error or expired state.
    public let tone: PanelTone
    public let text: String
    /// A second line under `text`, such as the process behind the problem.
    public let detail: String?
    /// Whether the message offers the Open Activity Monitor button.
    public let opensActivityMonitor: Bool

    public init(
        id: String,
        tone: PanelTone = .red,
        text: String,
        detail: String?,
        opensActivityMonitor: Bool
    ) {
        self.id = id
        self.tone = tone
        self.text = text
        self.detail = detail
        self.opensActivityMonitor = opensActivityMonitor
    }
}

/// One trailing action button shown below the messages in ``MessageArea``.
public struct PanelMessageAction: Identifiable {
    public let id: String
    public let title: String
    public let perform: () -> Void

    public init(id: String, title: String, perform: @escaping () -> Void) {
        self.id = id
        self.title = title
        self.perform = perform
    }
}

/// The problems and warnings at the top of the panel, in the order given; nothing while there are none.
public struct MessageArea: View {
    private let messages: [PanelMessage]
    private let actions: [PanelMessageAction]

    internal var resolvedActionIDs: [String] { actions.map(\.id) }

    public init(
        messages: [PanelMessage],
        openActivityMonitor: @escaping () -> Void,
        extraActions: [PanelMessageAction] = []
    ) {
        self.messages = messages
        var resolved: [PanelMessageAction] = []
        if messages.contains(where: \.opensActivityMonitor) {
            resolved.append(
                PanelMessageAction(
                    id: "open-activity-monitor", title: "Open Activity Monitor", perform: openActivityMonitor))
        }
        resolved.append(contentsOf: extraActions)
        self.actions = resolved
    }

    public init(messages: [PanelMessage], actions: [PanelMessageAction]) {
        self.messages = messages
        self.actions = actions
    }

    public var body: some View {
        if !messages.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(messages) { message in
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(message.text)
                            if let detail = message.detail {
                                Text(detail)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: message.tone.symbolName)
                            .foregroundStyle(message.tone.color)
                    }
                    .accessibilityElement(children: .combine)
                }
                if !actions.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            actionButtons
                        }
                        VStack(alignment: .trailing, spacing: 6) {
                            actionButtons
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                Divider()
            }
            .font(.callout)
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        ForEach(actions) { action in
            Button(action.title, action: action.perform)
                .buttonStyle(.bordered)
                .fixedSize(horizontal: true, vertical: false)
        }
    }
}
