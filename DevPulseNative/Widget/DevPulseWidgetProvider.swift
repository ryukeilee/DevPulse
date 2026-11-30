import Foundation
import SwiftUI
import WidgetKit

#if WIDGET_TEST
    @testable import DevPulse
#endif

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> WidgetEntry {
        .placeholder
    }

    func getSnapshot(
        in context: Context,
        completion: @escaping (WidgetEntry) -> Void
    ) {
        if context.isPreview {
            completion(.placeholder)
        } else {
            completion(loadEntry())
        }
    }

    func getTimeline(
        in context: Context,
        completion: @escaping (Timeline<WidgetEntry>) -> Void
    ) {
        let entry = loadEntry()
        let nextRefreshInterval = Self.nextRefreshInterval(
            loadState: entry.loadState,
            isRefreshing: entry.snapshot?.isRefreshing == true,
            trustState: entry.trustAssessment?.state,
            lastSuccessfulRefreshAt: entry.snapshot?.lastSuccessfulRefreshAt
        )
        let nextRefresh = Date().addingTimeInterval(nextRefreshInterval)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }

    /// Bounded timeline refresh cadence for a loaded entry.
    ///
    /// On macOS, WidgetKit treats `.after(date)` policies and
    /// `WidgetCenter.reloadTimelines` requests as opportunistic — they can be
    /// deferred, especially while the containing app runs in the background.
    /// The timeline must therefore re-read the shared snapshot on its own
    /// bounded cadence:
    /// - No snapshot yet: every 60 s so a delayed first write is picked up.
    /// - Load failure: every 180 s to recover from transient I/O without
    ///   thrashing WidgetKit.
    /// - Snapshot refreshing: every 60 s so the completed write is picked up
    ///   as soon as possible.
    /// - Snapshot already stale/expired: every 60 s so the widget recovers on
    ///   its own right after the app's next background scan writes fresh data
    ///   (the app's scan cadence is capped at the 10-minute stale threshold).
    /// - Fresh snapshot: refresh just before the stale boundary (60…300 s) so
    ///   the widget re-reads the snapshot before its freshness decays and
    ///   never lingers on an entry that has silently gone stale.
    static func nextRefreshInterval(
        loadState: WidgetLoadState,
        isRefreshing: Bool,
        trustState: SnapshotTrustState?,
        lastSuccessfulRefreshAt: String?,
        now: Date = Date()
    ) -> TimeInterval {
        switch loadState {
        case .placeholder, .noSnapshot:
            return 60
        case .loadFailed:
            return 180
        case .ready:
            if isRefreshing {
                return 60
            }
            if trustState == .stale || trustState == .expired {
                return 60
            }
            let age: TimeInterval
            if let lastSuccessfulRefreshAt,
                let date = DateFormatting.date(from: lastSuccessfulRefreshAt)
            {
                age = max(0, now.timeIntervalSince(date))
            } else {
                age = 0
            }
            let secondsUntilStale = RefreshStatusFormatter.staleThreshold - age
            return min(300, max(60, secondsUntilStale))
        }
    }

    private func loadEntry() -> WidgetEntry {
        let result = WidgetSnapshotStore.load()
        switch result {
        case .success(let snapshot):
            return .content(
                snapshot: snapshot,
                feed: ActivityTimelineBuilder.build(from: snapshot)
            )
        case .failure(let error):
            switch error {
            case .snapshotMissing:
                return .noSnapshot()
            case .appGroupUnavailable, .readFailed, .decodeFailed, .schemaMismatch:
                return .loadFailed(error)
            }
        }
    }
}

struct WidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: AppGroupData?
    let feed: ActivityTimelineFeed
    let loadState: WidgetLoadState
    let loadFailure: WidgetLoadFailurePresentation?
    let trustAssessment: SnapshotTrustAssessment?

    static var placeholder: WidgetEntry {
        WidgetEntry(
            date: Date(),
            snapshot: nil,
            feed: ActivityTimelineFeed(state: .neverScanned, items: []),
            loadState: .placeholder,
            loadFailure: nil,
            trustAssessment: nil
        )
    }

    static func content(
        snapshot: AppGroupData,
        feed: ActivityTimelineFeed,
        now: Date = Date()
    ) -> WidgetEntry {
        let trustAssessment = RefreshStatusFormatter.snapshotAssessment(
            snapshot: snapshot,
            now: now
        )
        // Recovered or migrated snapshots ARE loadable — the data was
        // reconstructed from backup or migrated from an older schema.
        // The trust assessment (below) correctly captures the degraded
        // freshness, so the widget shows recovery context without
        // pretending no data was loaded.
        let adjustedLoadState: WidgetLoadState = .ready

        let isDegraded =
            snapshot.persistenceState == .recovered
            || snapshot.persistenceState == .migrated

        return WidgetEntry(
            date: Date(),
            snapshot: snapshot,
            feed: feed,
            loadState: adjustedLoadState,
            loadFailure: isDegraded
                ? WidgetLoadFailurePresentation(
                    title: snapshot.persistenceState == .recovered
                        ? "数据已恢复"
                        : "数据已迁移",
                    detail: snapshot.persistenceState == .recovered
                        ? "共享快照已从备份恢复，需要重新扫描确认最新状态。"
                        : "共享快照已从旧版迁移，需要重新扫描确认最新状态。",
                    icon: "clock.arrow.circlepath",
                    footerText: "正在等待刷新…"
                )
                : nil,
            trustAssessment: trustAssessment
        )
    }

    static func noSnapshot() -> WidgetEntry {
        WidgetEntry(
            date: Date(),
            snapshot: nil,
            feed: ActivityTimelineFeed(state: .neverScanned, items: []),
            loadState: .noSnapshot,
            loadFailure: nil,
            trustAssessment: nil
        )
    }

    static func loadFailed(_ error: WidgetSnapshotLoadError) -> WidgetEntry {
        WidgetEntry(
            date: Date(),
            snapshot: nil,
            feed: ActivityTimelineFeed(state: .neverScanned, items: []),
            loadState: .loadFailed,
            loadFailure: WidgetLoadFailurePresentation(
                title: error.widgetTitle,
                detail: error.widgetDetail,
                icon: error.widgetIcon,
                footerText: error.footerText
            ),
            trustAssessment: nil
        )
    }
}

extension WidgetEntry {
    /// Unified freshness state derived from the entry's load results.
    var freshnessState: DataFreshnessState {
        freshnessState(at: Date())
    }

    func freshnessState(at now: Date) -> DataFreshnessState {
        switch loadState {
        case .placeholder:
            return .refreshing(reason: "等待首次数据")
        case .noSnapshot:
            return .failed(reason: "没有共享快照")
        case .loadFailed:
            let reason = loadFailure?.detail ?? loadFailure?.title ?? "共享快照读取失败"
            return .failed(reason: reason)
        case .ready:
            break
        }

        // A refresh-start snapshot can survive an app crash. Only trust the
        // flag while its write timestamp is inside the normal refresh window;
        // otherwise let the snapshot's persisted data freshness decide.
        if snapshot?.isRefreshing == true,
            let writtenAt = snapshot?.writtenAt.flatMap(DateFormatting.date),
            now.timeIntervalSince(writtenAt) <= RefreshStatusFormatter.staleThreshold
        {
            return .refreshing(reason: "正在更新仓库状态")
        }

        guard let ta = trustAssessment else {
            return .normal(reason: "数据正常")
        }

        switch ta.state {
        case .fresh:
            return .normal(reason: ta.title)
        case .stale:
            return .stale(reason: ta.title)
        case .expired:
            return .stale(reason: ta.title)
        case .degraded:
            return .degraded(reason: ta.title)
        case .unknown:
            return .failed(reason: ta.title)
        case .failed:
            return .failed(reason: ta.title)
        }
    }
}

extension WidgetEntry {
    /// Footer text displayed at the bottom of widget views.
    var footerText: String {
        switch loadState {
        case .placeholder:
            return "等待数据"
        case .noSnapshot:
            return "打开 DevPulse 执行刷新"
        case .loadFailed:
            return loadFailure?.footerText ?? "打开 DevPulse 查看诊断"
        case .ready:
            switch freshnessState {
            case .normal(let reason):
                return reason
            case .refreshing:
                return "刷新中"
            case .stale:
                return "数据需要刷新"
            case .degraded:
                return "数据来自备份或迁移"
            case .failed(let reason):
                return reason
            }
        }
    }
}
