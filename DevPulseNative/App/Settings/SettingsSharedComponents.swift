import SwiftUI

extension SettingsView {
    func settingsSectionHeader(title: String, subtitle: String, systemImage: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))

                Image(systemName: systemImage)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
            }
            .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    func severityColor(_ severity: DiagnosticsSeverity) -> Color {
        switch severity {
        case .normal:
            return .green
        case .warning:
            return .orange
        case .error:
            return .red
        }
    }

    func severityBackground(_ severity: DiagnosticsSeverity) -> Color {
        switch severity {
        case .normal:
            return Color.green.opacity(0.08)
        case .warning:
            return Color.orange.opacity(0.08)
        case .error:
            return Color.red.opacity(0.08)
        }
    }

    func severitySymbol(_ severity: DiagnosticsSeverity) -> String {
        switch severity {
        case .normal:
            return "checkmark.circle.fill"
        case .warning:
            return "exclamationmark.circle.fill"
        case .error:
            return "xmark.octagon.fill"
        }
    }

    func snapshotTimeLabel(_ date: Date?) -> String {
        guard let date else { return String(localized: "Unknown") }
        return formattedDate(date)
    }

    func snapshotTimeLabel(_ iso: String?) -> String {
        guard let iso, let date = DateFormatting.date(from: iso) else {
            return String(localized: "Unknown")
        }
        return formattedDate(date)
    }

    func formattedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

extension View {
    func settingsSectionSurface() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DevPulseVisualStyle.sectionCornerRadius, style: .continuous)
                    .fill(DevPulseVisualStyle.surface)
            )
    }

    func settingsInnerSurface(cornerRadius: CGFloat = 8) -> some View {
        background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(DevPulseVisualStyle.strongerSurface)
        )
    }
}

struct SettingsCompactButtonStyle: ButtonStyle {
    let tint: Color

    @Environment(\.isEnabled) private var isEnabled

    init(tint: Color = .accentColor) {
        self.tint = tint
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(configuration.isPressed ? 0.17 : 0.11))
            )
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(tint.opacity(0.16), lineWidth: 0.5)
            }
            .opacity(isEnabled ? 1 : 0.42)
    }
}

struct DefaultScanGroup: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String
    let layout: DefaultScanGroupLayout
    let paths: [String]
}

enum DefaultScanGroupLayout {
    case standard
    case compactDisclosure
}
