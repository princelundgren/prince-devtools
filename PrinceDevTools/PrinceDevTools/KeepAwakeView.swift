import KeepAwake
import PanelKit
import SwiftUI

/// The Keep Awake second view: large On/Off disc, live status/countdown line, and duration buttons.
struct KeepAwakeView: View {
    let keepAwake: KeepAwakeMonitor
    @State private var isDiscHovered = false
    @State private var showUntilPicker = false
    @State private var untilDate = Calendar.autoupdatingCurrent.date(byAdding: .hour, value: 1, to: Date()) ?? Date()

    var body: some View {
        let controller = keepAwake.controller
        let statusText = KeepAwakeText.statusLine(
            controller: controller,
            changeFailed: keepAwake.changeFailed,
            now: keepAwake.now,
            calendar: .autoupdatingCurrent,
            locale: .current)
        let needsRegistration = !keepAwake.changeFailed
            && controller.isOn && !controller.isProtected && controller.helper == .notRegistered
        let needsApproval = !keepAwake.changeFailed
            && (controller.helper == .requiresApproval || (controller.isOn && !controller.isProtected && !needsRegistration))

        VStack(spacing: 12) {
            ListHeader(title: KeepAwakeCard.title, back: keepAwake.hideView)

            Button(action: keepAwake.toggle) {
                ZStack {
                    Circle()
                        .fill(discFill)
                        .frame(width: 72, height: 72)
                        .shadow(color: keepAwake.isOn ? discColor.opacity(0.35) : .clear, radius: 10)
                    Image(systemName: keepAwake.isOn ? "cup.and.saucer.fill" : "cup.and.saucer")
                        .font(.system(size: 30, weight: .medium))
                        .foregroundStyle(keepAwake.isOn ? .white : .primary)
                        .symbolEffect(.bounce, value: keepAwake.isOn)
                }
                .scaleEffect(isDiscHovered ? 1.04 : 1.0)
                .animation(.easeInOut(duration: 0.15), value: isDiscHovered)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .onHover { isDiscHovered = $0 }
            .accessibilityLabel(keepAwake.isOn ? "Keep Awake is On" : "Keep Awake is Off")
            .accessibilityHint(keepAwake.isOn ? "Turns Keep Awake off" : "Turns Keep Awake on")

            if needsRegistration {
                Button(action: keepAwake.registerHelper) {
                    Text(statusText)
                        .font(.subheadline)
                        .foregroundStyle(PanelColor.link)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .frame(height: 20)
                .accessibilityHint("Registers the Keep Awake helper")
            } else if needsApproval {
                Button(action: keepAwake.openLoginItems) {
                    Text(statusText)
                        .font(.subheadline)
                        .foregroundStyle(PanelColor.link)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .frame(height: 20)
                .accessibilityHint("Opens Login Items in System Settings")
            } else {
                Text(statusText)
                    .font(.subheadline)
                    .foregroundStyle(keepAwake.changeFailed ? PanelTone.red.color : .secondary)
                    .lineLimit(1)
                    .frame(height: 20)
            }

            HStack(spacing: 6) {
                durationButton("∞", duration: .indefinitely, accessibilityLabel: "Until turned off")
                durationButton("30m", duration: .minutes(30), accessibilityLabel: "30 minutes")
                durationButton("1h", duration: .minutes(60), accessibilityLabel: "1 hour")
                durationButton("2h", duration: .minutes(120), accessibilityLabel: "2 hours")
                durationButton("4h", duration: .minutes(240), accessibilityLabel: "4 hours")
                Button {
                    showUntilPicker.toggle()
                } label: {
                    Image(systemName: "alarm")
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Keep awake until a specific time")
                .accessibilityLabel("Until a specific time")
            }

            if showUntilPicker {
                HStack(spacing: 8) {
                    DatePicker("Until", selection: $untilDate, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .datePickerStyle(.compact)
                    Button("Set") {
                        let components = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute], from: untilDate)
                        let time = TimeOfDay(hour: components.hour ?? 0, minute: components.minute ?? 0)
                        keepAwake.pick(.until(time))
                        showUntilPicker = false
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
        .padding(.bottom, 4)
    }

    private var discColor: Color {
        if keepAwake.changeFailed { return PanelTone.red.color }
        if keepAwake.isOn && !keepAwake.isProtected { return PanelTone.yellow.color }
        return PanelTone.green.color
    }

    private var discFill: AnyShapeStyle {
        keepAwake.isOn ? AnyShapeStyle(discColor) : AnyShapeStyle(.quinary)
    }

    private func durationButton(_ label: String, duration: KeepAwakeDuration, accessibilityLabel: String) -> some View {
        Button {
            showUntilPicker = false
            keepAwake.pick(duration)
        } label: {
            Text(label)
                .font(.caption.weight(.medium))
                .frame(maxWidth: .infinity)
                .frame(height: 24)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityLabel("Keep awake \(accessibilityLabel)")
    }
}
