import PanelKit
import PullRequests
import SwiftUI

/// The Pull Requests second view: lists open GitHub.com pull requests sorted by urgency with
/// one-click open in browser and context-menu copy actions.
struct PullRequestsView: View {
    let pullRequests: PullRequestsMonitor
    let openPullRequestsSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            if let bannerText = inlineBannerText {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(PanelTone.yellow.color)
                        .font(.caption)
                    Text(bannerText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(PanelTone.yellow.color.opacity(0.10)))
            }

            content
        }
    }

    private var inlineBannerText: String? {
        guard let scan = pullRequests.scan else { return nil }
        if let error = pullRequests.error {
            return "Showing last snapshot — \(error.shortDescription)"
        }
        return scan.partialWarning
    }

    private var header: some View {
        ZStack {
            ListHeader(title: PullRequestsCard.title, back: pullRequests.hideView)
            HStack(spacing: 8) {
                Spacer()
                if pullRequests.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                } else if pullRequests.settings.hasEnabledCategory {
                    Button(action: pullRequests.refreshNow) {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Refresh pull requests")
                    .accessibilityLabel("Refresh pull requests")
                }
            }
            .padding(.bottom, 4)
        }
    }

    @ViewBuilder
    private var content: some View {
        if !pullRequests.settings.hasEnabledCategory {
            setupState(
                title: "All categories disabled",
                detail: "Enable Authored, Review requested, or Assigned pull requests in Settings to track open PRs.",
                actionTitle: "Open Settings…",
                action: openPullRequestsSettings)
        } else if pullRequests.error == .notInstalled {
            setupState(
                title: "GitHub CLI (gh) not found",
                detail: "Install the GitHub CLI (for example with brew install gh) or set a custom gh executable path in Settings.",
                actionTitle: "Open Settings…",
                action: openPullRequestsSettings)
        } else if pullRequests.error == .authRequired {
            setupState(
                title: "Sign in to GitHub CLI",
                detail: "Run gh auth login in a terminal to sign in to github.com, then refresh.",
                actionTitle: "Refresh",
                isActionDisabled: pullRequests.isRefreshing,
                action: pullRequests.refreshNow)
        } else if let scan = pullRequests.scan {
            if scan.pullRequests.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No open pull requests.")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(scan.pullRequests) { item in
                            pullRequestRow(item)
                        }
                    }
                }
                .frame(maxHeight: 340)

                if scan.isTruncated {
                    Text("Showing up to 50 pull requests per category")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } else if let error = pullRequests.error {
            setupState(
                title: "Couldn't load pull requests",
                detail: error.shortDescription,
                actionTitle: "Refresh",
                isActionDisabled: pullRequests.isRefreshing,
                action: pullRequests.refreshNow)
        } else {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Loading pull requests…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func setupState(
        title: String,
        detail: String,
        actionTitle: String,
        isActionDisabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.medium))
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(actionTitle, action: action)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isActionDisabled)
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func pullRequestRow(_ item: PullRequestItem) -> some View {
        let pills = statusPills(for: item)
        let dotColor = statusDotColor(for: item)
        let isValidURL = PullRequestsURLValidator.validatedGitHubURL(item.url) != nil

        return Button {
            pullRequests.openInBrowser(item)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)

                    Text(item.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 4)

                    if pullRequests.copiedItemID == item.id {
                        Text("Copied")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(PullRequestsText.relativeUpdatedString(from: item.updatedAt))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .layoutPriority(1)
                    }
                }

                HStack(spacing: 6) {
                    Text("\(item.repository) #\(item.number)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if !item.roles.contains(.authored), let author = item.author, !author.isEmpty {
                        Text("@\(author)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.leading, 13)

                if !pills.isEmpty {
                    PRPillFlowLayout(horizontalSpacing: 5, verticalSpacing: 4) {
                        ForEach(pills) { pill in
                            Text(pill.text)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(pill.color)
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(pill.color.opacity(0.14)))
                        }
                    }
                    .padding(.leading, 13)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.quaternary.opacity(0.45)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isValidURL)
        .pointerStyle(isValidURL ? .link : nil)
        .accessibilityHint("Opens pull request in browser")
        .contextMenu {
            Button("Open in Browser") {
                pullRequests.openInBrowser(item)
            }
            .disabled(!isValidURL)

            Button("Copy PR Link") {
                pullRequests.copyLink(item)
            }

            Button("Copy Reference") {
                pullRequests.copyReference(item)
            }
        }
    }

    private struct StatusPill: Identifiable {
        let id: String
        let text: String
        let color: Color
    }

    private func statusDotColor(for item: PullRequestItem) -> Color {
        if item.isDraft { return .secondary }
        if item.roles.contains(.authored) && item.ciState == .failure {
            return PanelTone.red.color
        }
        if item.roles.contains(.reviewRequested)
            || item.reviewDecision == .changesRequested
            || item.ciState == .failure
            || item.ciState == .pending
            || item.mergeable == .conflicting
        {
            return PanelTone.yellow.color
        }
        if item.ciState == .success || item.reviewDecision == .approved {
            return PanelTone.green.color
        }
        return .secondary
    }

    private func statusPills(for item: PullRequestItem) -> [StatusPill] {
        var pills: [StatusPill] = []
        if item.isDraft {
            pills.append(StatusPill(id: "draft", text: "Draft", color: .secondary))
        }
        switch item.ciState {
        case .failure:
            pills.append(StatusPill(id: "ci-fail", text: "CI failing", color: PanelTone.red.color))
        case .pending:
            pills.append(StatusPill(id: "ci-pending", text: "CI pending", color: PanelTone.yellow.color))
        case .success:
            pills.append(StatusPill(id: "ci-pass", text: "CI passing", color: PanelTone.green.color))
        case .none:
            break
        }
        if item.roles.contains(.reviewRequested) {
            pills.append(StatusPill(id: "review-req", text: "Review requested", color: PanelTone.yellow.color))
        }
        switch item.reviewDecision {
        case .changesRequested:
            pills.append(StatusPill(id: "changes", text: "Changes requested", color: PanelTone.yellow.color))
        case .approved:
            pills.append(StatusPill(id: "approved", text: "Approved", color: PanelTone.green.color))
        case .reviewRequired, .none:
            break
        }
        if item.mergeable == .conflicting {
            pills.append(StatusPill(id: "conflicts", text: "Conflicts", color: PanelTone.red.color))
        }
        if item.roles.contains(.assigned) {
            pills.append(StatusPill(id: "assigned", text: "Assigned", color: .secondary))
        }
        return pills
    }
}

/// Simple left-aligned wrapping flow layout for status pills inside the 520 pt panel.
private struct PRPillFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 5
    var verticalSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, currentX + size.width)
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }

        return CGSize(width: usedWidth, height: currentY + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > bounds.width {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: bounds.minX + currentX, y: bounds.minY + currentY),
                proposal: ProposedViewSize(size))
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
