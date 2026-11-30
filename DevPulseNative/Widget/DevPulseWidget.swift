import Foundation
import SwiftUI
import WidgetKit

#if WIDGET_TEST
    @testable import DevPulse
#endif

struct DevPulseWidgetEntryView: View {
    @Environment(\.widgetFamily) private var widgetFamily
    let entry: WidgetEntry

    var body: some View {
        ZStack {
            // Embedded background as part of the view hierarchy.
            // On macOS 14, .containerBackground reliability varies;
            // a ZStack base guarantees the dark gradient fills the
            // entire widget area regardless of WidgetKit container
            // rendering behavior.
            WidgetPanelBackground()

            Group {
                switch WidgetFamilyKind(widgetFamily) {
                case .small:
                    SmallGlanceWidgetView(entry: entry)
                case .medium:
                    MediumGlanceWidgetView(entry: entry)
                case .large:
                    LargeGlanceWidgetView(entry: entry)
                }
            }
        }
        .containerBackground(for: .widget) {
            WidgetPanelBackground()
        }
    }
}

private enum WidgetFamilyKind: Equatable {
    case small
    case medium
    case large

    init(_ family: WidgetFamily) {
        switch family {
        case .systemSmall: self = .small
        case .systemMedium: self = .medium
        case .systemLarge: self = .large
        default: self = .small
        }
    }
}

@main
struct DevPulseWidget: Widget {
    let kind = WidgetIdentity.kind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: Provider()) { entry in
            DevPulseWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("DevPulse")
        .description("See your local Git repositories at a glance.")
        .containerBackgroundRemovable(false)
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
