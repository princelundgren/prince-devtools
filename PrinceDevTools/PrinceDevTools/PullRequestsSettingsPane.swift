import PullRequests
import SwiftUI

/// Settings → Pull Requests: category toggles, menu bar attention toggles, polling interval, and
/// optional `gh` executable path override.
struct PullRequestsSettingsPane: View {
    let pullRequests: PullRequestsMonitor

    var body: some View {
        Form {
            Section("Categories") {
                Toggle(
                    "Authored by me",
                    isOn: Binding(
                        get: { pullRequests.settings.includeAuthored },
                        set: { pullRequests.setIncludeAuthored($0) }))

                Toggle(
                    "Review requested",
                    isOn: Binding(
                        get: { pullRequests.settings.includeReviewRequested },
                        set: { pullRequests.setIncludeReviewRequested($0) }))

                Toggle(
                    "Assigned to me",
                    isOn: Binding(
                        get: { pullRequests.settings.includeAssigned },
                        set: { pullRequests.setIncludeAssigned($0) }))

                SettingsNote(
                    "Tracks open pull requests on github.com using your existing GitHub CLI (gh auth login) session in one combined GraphQL query.")
            }

            Section("Menu Bar Attention") {
                Toggle(
                    "Highlight menu bar when CI fails on my PRs",
                    isOn: Binding(
                        get: { pullRequests.settings.alertOnFailingCI },
                        set: { pullRequests.setAlertOnFailingCI($0) }))

                Toggle(
                    "Highlight menu bar when review or changes are requested",
                    isOn: Binding(
                        get: { pullRequests.settings.alertOnReviewNeeded },
                        set: { pullRequests.setAlertOnReviewNeeded($0) }))

                SettingsNote(
                    "Draft pull requests and transient network errors never tint the menu bar icon.")
            }

            Section("Polling & GitHub CLI") {
                Stepper(
                    "Refresh interval: \(pullRequests.settings.clampedPollIntervalMinutes) min",
                    value: Binding(
                        get: { pullRequests.settings.clampedPollIntervalMinutes },
                        set: { pullRequests.setPollIntervalMinutes($0) }),
                    in: PullRequestsSettings.minPollIntervalMinutes...PullRequestsSettings.maxPollIntervalMinutes)

                CommitField(
                    "gh path override",
                    text: pullRequests.settings.ghPathOverride,
                    prompt: "Blank for auto-detection",
                    commit: pullRequests.setGHPathOverride)

                SettingsNote(
                    "Leave blank to auto-detect gh from /opt/homebrew/bin, /usr/local/bin, /usr/bin, or PATH. Polling pauses automatically during sleep or when all categories are disabled.")
            }
        }
        .formStyle(.grouped)
    }
}
