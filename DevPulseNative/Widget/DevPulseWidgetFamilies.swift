import Foundation
import SwiftUI
import WidgetKit

#if WIDGET_TEST
    @testable import DevPulse
#endif

struct SmallGlanceWidgetView: View {
    let entry: WidgetEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            WidgetChromeHeader(trailingText: nil, compactTitle: true)

            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.top, 8)
        .padding(.horizontal, 9)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var content: some View {
        switch entry.loadState {
        case .placeholder:
            placeholderContent
        case .noSnapshot:
            shortState(
                title: WidgetRefreshCopy.waitingFirstRefreshTitle,
                detail: WidgetRefreshCopy.waitingFirstRefreshDetail,
                icon: "arrow.triangle.2.circlepath"
            )
        case .loadFailed:
            shortState(
                title: entry.loadFailure?.title ?? String(localized: "Failed to read shared snapshot"),
                detail: entry.loadFailure?.detail,
                icon: entry.loadFailure?.icon ?? "exclamationmark.triangle.fill"
            )
        case .ready:
            guardedReadyContent
        }
    }

    @ViewBuilder
    private var guardedReadyContent: some View {
        switch entry.freshnessState {
        case .normal:
            readyContent
        case .refreshing(let reason):
            shortState(
                title: String(localized: "Refreshing"),
                detail: reason,
                icon: "arrow.triangle.2.circlepath"
            )
        case .stale(let reason):
            shortState(
                title: String(localized: "Data stale"),
                detail: reason + String(localized: " · Tap Rescan Now to refresh again"),
                icon: "clock.badge.exclamationmark"
            )
        case .degraded(let reason):
            shortState(
                title: String(localized: "Read degraded"),
                detail: reason + String(localized: " · Tap Rescan to confirm again"),
                icon: "clock.arrow.circlepath"
            )
        case .failed(let reason):
            shortState(
                title: String(localized: "Read failures"),
                detail: reason + String(localized: " · Check Settings and retry"),
                icon: "exclamationmark.triangle.fill"
            )
        }
    }

    @ViewBuilder
    private var readyContent: some View {
        switch WidgetPrimaryContentSelectionBuilder.build(
            feed: entry.feed,
            recentActivityEvents: entry.snapshot?.recentActivityEvents,
            family: .small
        ) {
        case .empty:
            shortState(
                title: String(localized: "No repositories found"),
                detail: String(localized: "Check the scan directories, then refresh"),
                icon: "folder"
            )
        case .repositories(let items):
            WidgetSmallRepositoryFocus(item: items[0])
        }
    }

    @ViewBuilder
    private var placeholderContent: some View {
        VStack(alignment: .leading, spacing: 7) {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.white.opacity(0.16))
                .frame(width: 84, height: 10)
            RoundedRectangle(cornerRadius: 8)
                .fill(WidgetPalette.accent.opacity(0.20))
                .frame(width: 104, height: 20)
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.white.opacity(0.12))
                .frame(width: 132, height: 14)
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.white.opacity(0.10))
                .frame(height: 10)
        }
        .redacted(reason: .placeholder)
    }

    @ViewBuilder
    private func shortState(title: String, detail: String?, icon: String) -> some View {
        WidgetStateBlock(title: title, detail: detail, icon: icon, prominent: true)
    }
}

struct MediumGlanceWidgetView: View {
    let entry: WidgetEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            WidgetChromeHeader(trailingText: headerTrailingText)

            content

            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.top, 7)
        .padding(.horizontal, 9)
        .padding(.bottom, 7)
    }

    private var headerTrailingText: String? {
        guard case .ready = entry.loadState else { return nil }
        return WidgetPrioritySummaryBuilder.build(
            feed: entry.feed,
            trustAssessment: entry.trustAssessment
        ).message
    }

    @ViewBuilder
    private var content: some View {
        switch entry.loadState {
        case .placeholder:
            placeholderRows
        case .noSnapshot:
            shortState(
                title: WidgetRefreshCopy.waitingFirstRefreshTitle,
                detail: WidgetRefreshCopy.waitingFirstRefreshDetail,
                icon: "arrow.triangle.2.circlepath"
            )
        case .loadFailed:
            shortState(
                title: entry.loadFailure?.title ?? String(localized: "Failed to read shared snapshot"),
                detail: entry.loadFailure?.detail,
                icon: entry.loadFailure?.icon ?? "exclamationmark.triangle.fill"
            )
        case .ready:
            guardedReadyContent
        }
    }

    @ViewBuilder
    private var guardedReadyContent: some View {
        switch entry.freshnessState {
        case .normal:
            readyContent
        case .refreshing(let reason):
            shortState(
                title: String(localized: "Refreshing"),
                detail: reason,
                icon: "arrow.triangle.2.circlepath"
            )
        case .stale(let reason):
            shortState(
                title: String(localized: "Data stale"),
                detail: reason + String(localized: " · Tap Rescan Now to refresh again"),
                icon: "clock.badge.exclamationmark"
            )
        case .degraded(let reason):
            shortState(
                title: String(localized: "Read degraded"),
                detail: reason + String(localized: " · Tap Rescan to confirm again"),
                icon: "clock.arrow.circlepath"
            )
        case .failed(let reason):
            shortState(
                title: String(localized: "Read failures"),
                detail: reason + String(localized: " · Check Settings and retry"),
                icon: "exclamationmark.triangle.fill"
            )
        }
    }

    @ViewBuilder
    private var readyContent: some View {
        switch WidgetPrimaryContentSelectionBuilder.build(
            feed: entry.feed,
            recentActivityEvents: entry.snapshot?.recentActivityEvents,
            family: .medium
        ) {
        case .empty:
            shortState(
                title: String(localized: "No repositories found"),
                detail: String(localized: "Check the scan directories, then refresh"),
                icon: "folder"
            )
        case .repositories(let items):
            VStack(alignment: .leading, spacing: 4) {
                if let summary = entry.snapshot?.scanSummary {
                    WidgetSummaryStrip(summary: summary, compact: true)
                }
                WidgetRepositoryBoard(items: items, limit: items.count, density: .panel)
            }
        }
    }

    @ViewBuilder
    private var placeholderRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 8)
                .fill(WidgetPalette.accent.opacity(0.20))
                .frame(width: 70, height: 20)
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.white.opacity(0.16))
                .frame(width: 140, height: 12)
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.white.opacity(0.12))
                .frame(width: 190, height: 10)
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.white.opacity(0.10))
                .frame(width: 88, height: 9)
        }
        .redacted(reason: .placeholder)
    }

    @ViewBuilder
    private func shortState(title: String, detail: String?, icon: String) -> some View {
        WidgetStateBlock(title: title, detail: detail, icon: icon, prominent: false)
    }

    @ViewBuilder
    private var footer: some View {
        WidgetFooterBar(text: entry.footerText, compact: true)
    }
}

struct LargeGlanceWidgetView: View {
    let entry: WidgetEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            WidgetChromeHeader(trailingText: headerTrailingText)

            content

            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.top, 10)
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    private var headerTrailingText: String? {
        guard case .ready = entry.loadState else { return nil }
        return WidgetPrioritySummaryBuilder.build(
            feed: entry.feed,
            trustAssessment: entry.trustAssessment
        ).message
    }

    @ViewBuilder
    private var content: some View {
        switch entry.loadState {
        case .placeholder:
            placeholderRows
        case .noSnapshot:
            shortState(
                title: WidgetRefreshCopy.waitingFirstRefreshTitle,
                detail: WidgetRefreshCopy.waitingFirstRefreshDetail,
                icon: "arrow.triangle.2.circlepath"
            )
        case .loadFailed:
            shortState(
                title: entry.loadFailure?.title ?? String(localized: "Failed to read shared snapshot"),
                detail: entry.loadFailure?.detail,
                icon: entry.loadFailure?.icon ?? "exclamationmark.triangle.fill"
            )
        case .ready:
            guardedReadyContent
        }
    }

    @ViewBuilder
    private var guardedReadyContent: some View {
        switch entry.freshnessState {
        case .normal:
            readyContent
        case .refreshing(let reason):
            shortState(
                title: String(localized: "Refreshing"),
                detail: reason,
                icon: "arrow.triangle.2.circlepath"
            )
        case .stale(let reason):
            shortState(
                title: String(localized: "Data stale"),
                detail: reason + String(localized: " · Tap Rescan Now to refresh again"),
                icon: "clock.badge.exclamationmark"
            )
        case .degraded(let reason):
            shortState(
                title: String(localized: "Read degraded"),
                detail: reason + String(localized: " · Tap Rescan to confirm again"),
                icon: "clock.arrow.circlepath"
            )
        case .failed(let reason):
            shortState(
                title: String(localized: "Read failures"),
                detail: reason + String(localized: " · Check Settings and retry"),
                icon: "exclamationmark.triangle.fill"
            )
        }
    }

    @ViewBuilder
    private var readyContent: some View {
        switch WidgetPrimaryContentSelectionBuilder.build(
            feed: entry.feed,
            recentActivityEvents: entry.snapshot?.recentActivityEvents,
            family: .large
        ) {
        case .empty:
            shortState(
                title: String(localized: "No repositories found"),
                detail: String(localized: "Check the scan directories, then refresh"),
                icon: "folder"
            )
        case .repositories(let items):
            VStack(alignment: .leading, spacing: 5) {
                if let summary = entry.snapshot?.scanSummary {
                    WidgetSummaryStrip(summary: summary, compact: true)
                }
                WidgetRepositoryBoard(items: items, limit: items.count, density: .compact)
            }
        }
    }

    @ViewBuilder
    private var placeholderRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(0..<4, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.white.opacity(0.16))
                        .frame(width: 170, height: 12)
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.white.opacity(0.10))
                        .frame(height: 10)
                }
            }
        }
        .redacted(reason: .placeholder)
    }

    @ViewBuilder
    private func shortState(title: String, detail: String?, icon: String) -> some View {
        WidgetStateBlock(title: title, detail: detail, icon: icon, prominent: true)
    }

    @ViewBuilder
    private var footer: some View {
        WidgetFooterBar(text: entry.footerText)
    }
}

/// Fallback rendering for any WidgetFamily that is not explicitly handled.
/// Uses the same 4-state decision tree as the dedicated views but with a
/// minimal layout that works in constrained space.
private struct FallbackWidgetView: View {
    let entry: WidgetEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            WidgetChromeHeader(trailingText: nil, compactTitle: true)

            Spacer(minLength: 0)

            fallbackContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(10)
    }

    @ViewBuilder
    private var fallbackContent: some View {
        switch entry.loadState {
        case .placeholder:
            WidgetStateBlock(
                title: String(localized: "Reading shared snapshot"),
                detail: nil,
                icon: "clock",
                prominent: false
            )
        case .noSnapshot:
            WidgetStateBlock(
                title: WidgetRefreshCopy.waitingFirstRefreshTitle,
                detail: WidgetRefreshCopy.waitingFirstRefreshDetail,
                icon: "arrow.triangle.2.circlepath",
                prominent: false
            )
        case .loadFailed:
            WidgetStateBlock(
                title: entry.loadFailure?.title ?? String(localized: "Failed to read shared snapshot"),
                detail: entry.loadFailure?.detail,
                icon: entry.loadFailure?.icon ?? "exclamationmark.triangle.fill",
                prominent: false
            )
        case .ready:
            guardedReadyFallback
        }
    }

    @ViewBuilder
    private var guardedReadyFallback: some View {
        switch entry.trustAssessment?.state {
        case .fresh:
            if let item = entry.feed.items.first {
                WidgetSmallRepositoryFocus(item: item)
            } else {
                WidgetStateBlock(
                    title: String(localized: "No repositories found"),
                    detail: String(localized: "Check the scan directories, then refresh"),
                    icon: "folder",
                    prominent: false
                )
            }
        case .stale, .expired, .degraded:
            WidgetStateBlock(
                title: WidgetRefreshCopy.waitingRefreshTitle,
                detail: WidgetRefreshCopy.waitingRefreshDetail(from: entry.trustAssessment),
                icon: "clock.badge.exclamationmark",
                prominent: false
            )
        case .unknown, .failed, .none:
            WidgetStateBlock(
                title: WidgetRefreshCopy.pendingConfirmationTitle,
                detail: WidgetRefreshCopy.pendingConfirmationDetail,
                icon: "questionmark.circle",
                prominent: false
            )
        }
    }
}
