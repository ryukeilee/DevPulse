import Foundation

// MARK: - Refresh status

enum RefreshPhase: Equatable {
    case idle
    case refreshing
    case success
    case degraded
    case failure
}

enum SnapshotFreshness: Equatable {
    case fresh
    case stale
    case expired
    case unknown
}

enum SnapshotTrustState: Equatable {
    case fresh
    case stale
    case expired
    case degraded
    case unknown
    case failed
}

struct SnapshotTrustAssessment: Equatable {
    let state: SnapshotTrustState
    let title: String
    let detail: String
    let basis: String

    var isError: Bool {
        state != .fresh
    }
}

enum WidgetRefreshCopy {
    static let waitingFirstRefreshTitle = "等待首次刷新"
    static let waitingRefreshTitle = "等待刷新"
    static let pendingConfirmationTitle = "状态待确认"

    static let waitingFirstRefreshDetail = "打开 DevPulse 执行 Refresh Data 或 Rescan Now"
    static let pendingConfirmationDetail = "打开 DevPulse 查看 Diagnostics，并执行 Refresh Data 重写共享快照"
    static let waitingRefreshSummary = "先刷新后再判断是否适合提交"
    static let pendingConfirmationSummary = "打开 DevPulse 查看 Diagnostics"

    static func waitingRefreshDetail(from trustAssessment: SnapshotTrustAssessment?) -> String {
        if let trustAssessment {
            return "\(trustAssessment.detail)。打开 DevPulse 执行 Refresh Data"
        }
        return "打开 DevPulse 执行 Refresh Data，再判断当前状态"
    }

    static func diagnosticsLabel(for trustAssessment: SnapshotTrustAssessment) -> String {
        switch trustAssessment.state {
        case .fresh:
            return trustAssessment.title
        case .stale, .expired, .degraded:
            return waitingRefreshTitle
        case .unknown, .failed:
            return pendingConfirmationTitle
        }
    }
}

enum RefreshStatusFormatter {
    static let staleThreshold: TimeInterval = 10 * 60
    static let expiredThreshold: TimeInterval = 30 * 60

    static func freshness(for lastUpdatedAt: Date?, now: Date = Date()) -> SnapshotFreshness {
        guard let lastUpdatedAt else {
            return .unknown
        }

        let rawAge = now.timeIntervalSince(lastUpdatedAt)
        guard rawAge >= -60 else { return .unknown }
        let age = max(0, rawAge)

        if age > expiredThreshold {
            return .expired
        }

        if age >= staleThreshold {
            return .stale
        }

        return .fresh
    }

    static func refreshAssessment(
        lastUpdatedAt: Date?,
        now: Date = Date(),
        failureMessage: String? = nil
    ) -> SnapshotTrustAssessment {
        if let failureMessage, !failureMessage.isEmpty {
            let basis: String
            if let lastUpdatedAt {
                basis = "最近一次刷新失败：\(failureMessage)。当前仍显示 \(updateLabel(for: lastUpdatedAt, now: now)) 的成功结果。"
            } else {
                basis = "还没有成功刷新记录，最近一次刷新失败：\(failureMessage)。"
            }

            return SnapshotTrustAssessment(
                state: .failed,
                title: "刷新失败",
                detail: lastUpdatedAt.map { "上次成功刷新：\(updateLabel(for: $0, now: now))" } ?? "尚无成功刷新记录",
                basis: basis
            )
        }

        return datedAssessment(
            freshness: freshness(for: lastUpdatedAt, now: now),
            referenceDate: lastUpdatedAt,
            now: now,
            sourceLabel: "lastScanAt",
            missingReason: "还没有成功刷新记录。"
        )
    }

    static func snapshotAssessment(
        generatedAt: String?,
        writtenAt: String?,
        now: Date = Date(),
        readError: String? = nil,
        missingReason: String = "共享快照缺少可用时间。"
    ) -> SnapshotTrustAssessment {
        if let readError, !readError.isEmpty {
            return SnapshotTrustAssessment(
                state: .unknown,
                title: "状态未知",
                detail: "无法确认共享快照是否最新",
                basis: "共享快照读取失败：\(readError)"
            )
        }

        let generatedDate = generatedAt.flatMap(DateFormatting.date(from:))
        let reference = generatedDate.map { (label: "generatedAt", date: $0) }
        let resolvedMissingReason: String
        if generatedDate == nil, writtenAt.flatMap(DateFormatting.date(from:)) != nil {
            resolvedMissingReason = "writtenAt 只证明共享快照已写入，不能证明仓库数据已刷新。"
        } else {
            resolvedMissingReason = missingReason
        }

        return datedAssessment(
            freshness: freshness(for: reference?.date, now: now),
            referenceDate: reference?.date,
            now: now,
            sourceLabel: reference?.label ?? "snapshotTime",
            missingReason: resolvedMissingReason
        )
    }

    static func snapshotAssessment(
        snapshot: AppGroupData,
        now: Date = Date(),
        readError: String? = nil,
        missingReason: String = "共享快照缺少 generatedAt / writtenAt，无法确认 Widget 数据是否最新。"
    ) -> SnapshotTrustAssessment {
        if let readError, !readError.isEmpty {
            return snapshotAssessment(
                generatedAt: snapshot.generatedAt,
                writtenAt: snapshot.writtenAt,
                now: now,
                readError: readError,
                missingReason: missingReason
            )
        }

        if snapshot.discoveryWasIncomplete == true {
            return SnapshotTrustAssessment(
                state: .degraded,
                title: "部分仓库待确认",
                detail: "仓库发现不完整，已显示可确认的数据",
                basis: "本次扫描未能完整发现所有仓库。"
            )
        }

        if snapshot.persistenceState != .committed {
            let successfulRefreshDate = snapshot.lastSuccessfulRefreshAt
                .flatMap(DateFormatting.date(from:))
            let detail =
                successfulRefreshDate.map {
                    "上次完整成功：\(updateLabel(for: $0, now: now)) · 等待再次刷新确认"
                } ?? "等待再次成功刷新确认"
            switch snapshot.persistenceState {
            case .committed:
                break
            case .migrated:
                return SnapshotTrustAssessment(
                    state: .failed,
                    title: "旧版快照待确认",
                    detail: detail,
                    basis: "共享快照已完成兼容迁移，但迁移本身不证明仓库数据仍是当前状态。"
                )
            case .recovered:
                let recoveredDetail =
                    successfulRefreshDate.map {
                        "恢复快照待重新扫描确认 · 上次完整成功：\(updateLabel(for: $0, now: now))"
                    } ?? "恢复快照待重新扫描确认"
                return SnapshotTrustAssessment(
                    state: .failed,
                    title: "显示恢复数据",
                    detail: recoveredDetail,
                    basis: "共享快照处于恢复状态；恢复数据本身不证明当前仓库状态。"
                )
            }
        }

        let unavailableRepositories = snapshot.repositories.filter {
            $0.resolvedDataSource != .current || $0.status == .error
        }
        // 与 App 端 isDegraded 语义保持一致：一次扫描只要因仓库读取错误
        // (scanSummary.errorRepositories) 或探索不可达路径
        // (repositoryUnavailableSinceByPath) 被判定为降级，Widget 就不应
        // 用被冻结的旧 lastSuccessfulRefreshAt 渲染成"数据过期"——那会让
        // 用户反复点 Rescan Now 也无法恢复。此时应呈现"部分仓库待确认"。
        let hasUnresolvedPaths = snapshot.repositoryUnavailableSinceByPath?.isEmpty == false
        let hasScanReportedErrors = snapshot.scanSummary.errorRepositories > 0
        let successfulRefreshDate = snapshot.lastSuccessfulRefreshAt
            .flatMap(DateFormatting.date(from:))

        if !unavailableRepositories.isEmpty || hasUnresolvedPaths || hasScanReportedErrors {
            // 扫描降级但列表内仓库全部可用（例如个别根目录暂不可读）时，
            // 明确给出 degraded 状态而不是退化为按旧 lastSuccessfulAt 判过期。
            if unavailableRepositories.isEmpty {
                let successfulSuffix =
                    successfulRefreshDate.map {
                        " · 上次完整成功：\(updateLabel(for: $0, now: now))"
                    } ?? " · 尚无完整成功记录"
                let detail =
                    hasUnresolvedPaths
                    ? "部分扫描路径暂无法确认，其余仓库数据可用\(successfulSuffix)"
                    : "部分仓库扫描未能确认，其余仓库数据可用\(successfulSuffix)"
                return SnapshotTrustAssessment(
                    state: .degraded,
                    title: "部分仓库待确认",
                    detail: detail,
                    basis: "共享快照含有未能确认的扫描路径/仓库；writtenAt 仅表示快照已写入，不代表扫描完整成功。"
                )
            }

            let lastSuccessfulCount = snapshot.repositories.filter {
                $0.resolvedDataSource == .lastSuccessful
            }.count
            let unknownCount = snapshot.repositories.filter {
                $0.resolvedDataSource == .unknown
            }.count
            let latestSuccessfulDate = snapshot.repositories
                .compactMap(\.resolvedLastSuccessfulScanAt)
                .compactMap { DateFormatting.date(from: $0) }
                .max()

            let currentCount = snapshot.repositories.count - unavailableRepositories.count
            let title: String
            let detail: String
            let state: SnapshotTrustState
            if currentCount > 0 {
                state = .degraded
                title = "部分仓库待确认"
                let successfulSuffix =
                    successfulRefreshDate.map {
                        " · 上次完整成功：\(updateLabel(for: $0, now: now))"
                    } ?? " · 尚无完整成功记录"
                detail = "\(unavailableRepositories.count) 个读取失败，\(currentCount) 个已更新\(successfulSuffix)"
            } else if unknownCount == 0 {
                state = .failed
                title = "显示上次成功数据"
                detail =
                    latestSuccessfulDate.map {
                        "所有仓库状态待确认 · 上次成功刷新：\(updateLabel(for: $0, now: now))"
                    } ?? "所有仓库状态待确认 · 上次成功时间未知"
            } else if lastSuccessfulCount == 0 {
                state = .failed
                title = "仓库数据未知"
                detail = "没有可用的成功仓库数据"
            } else {
                state = .failed
                title = "仓库数据待确认"
                detail = "\(lastSuccessfulCount) 个上次成功 · \(unknownCount) 个未知"
            }

            return SnapshotTrustAssessment(
                state: state,
                title: title,
                detail: detail,
                basis: "\(unavailableRepositories.count) 个仓库没有 current 数据；writtenAt 仅表示快照已写入，不代表仓库扫描成功。"
            )
        }

        return datedAssessment(
            freshness: freshness(for: successfulRefreshDate, now: now),
            referenceDate: successfulRefreshDate,
            now: now,
            sourceLabel: "lastSuccessfulRefreshAt",
            missingReason: "共享快照缺少可证明的完整成功刷新时间。"
        )
    }

    static func updateLabel(for lastUpdatedAt: Date, now: Date = Date()) -> String {
        let rawAge = now.timeIntervalSince(lastUpdatedAt)
        guard rawAge >= -60 else { return "更新时间未知" }
        let age = max(0, rawAge)

        if age < 60 {
            return "刚刚更新"
        }

        if age < 3600 {
            return "\(Int(age / 60)) 分钟前更新"
        }

        if age < 86400 {
            return "\(Int(age / 3600)) 小时前更新"
        }

        return "\(Int(age / 86400)) 天前更新"
    }

    private static func datedAssessment(
        freshness: SnapshotFreshness,
        referenceDate: Date?,
        now: Date,
        sourceLabel: String,
        missingReason: String
    ) -> SnapshotTrustAssessment {
        switch freshness {
        case .fresh:
            guard let referenceDate else {
                return SnapshotTrustAssessment(
                    state: .unknown,
                    title: "状态未知",
                    detail: "无法确认数据是否最新",
                    basis: missingReason
                )
            }

            return SnapshotTrustAssessment(
                state: .fresh,
                title: updateLabel(for: referenceDate, now: now),
                detail: "数据仍在可信时间窗内",
                basis: "基于 \(sourceLabel) 判断，最新时间是 \(formattedDate(referenceDate))。"
            )
        case .stale:
            guard let referenceDate else {
                return SnapshotTrustAssessment(
                    state: .unknown,
                    title: "状态未知",
                    detail: "无法确认数据是否最新",
                    basis: missingReason
                )
            }

            return SnapshotTrustAssessment(
                state: .stale,
                title: "数据需要刷新",
                detail: "最近一次更新在 \(updateLabel(for: referenceDate, now: now))",
                basis: "基于 \(sourceLabel) 判断，距离最近一次更新已超过 10 分钟。"
            )
        case .expired:
            guard let referenceDate else {
                return SnapshotTrustAssessment(
                    state: .unknown,
                    title: "状态未知",
                    detail: "无法确认数据是否最新",
                    basis: missingReason
                )
            }

            return SnapshotTrustAssessment(
                state: .expired,
                title: "数据已过期",
                detail: "最近一次更新在 \(updateLabel(for: referenceDate, now: now))",
                basis: "基于 \(sourceLabel) 判断，距离最近一次更新已超过 30 分钟。"
            )
        case .unknown:
            return SnapshotTrustAssessment(
                state: .unknown,
                title: "状态未知",
                detail: "无法确认数据是否最新",
                basis: missingReason
            )
        }
    }

    private static func formattedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }
}
