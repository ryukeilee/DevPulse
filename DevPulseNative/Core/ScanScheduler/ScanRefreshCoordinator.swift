import AppKit
import Foundation
import SwiftUI
import IOKit.ps

#if canImport(WidgetKit)
    import WidgetKit
#endif

struct ScanRefreshCoordinator {
    struct Request: Equatable {
        let signature: String
        let forceRepositoryDiscovery: Bool
        let source: ScanRefreshSource

        init(
            signature: String,
            forceRepositoryDiscovery: Bool,
            source: ScanRefreshSource = .manual
        ) {
            self.signature = signature
            self.forceRepositoryDiscovery = forceRepositoryDiscovery
            self.source = source
        }

        var taskPriority: TaskPriority { source.taskPriority }
        var isAutomatic: Bool { source.isAutomatic }

        var preservesSuccessorForMatchingRun: Bool {
            forceRepositoryDiscovery || source.preservesSuccessorForMatchingRun
        }
    }

    private var scheduled: Request?
    private var running: Request?
    private var runningWasCancelled = false

    var nextRequest: Request? { scheduled }
    var runningRequest: Request? { running }
    var hasWork: Bool { scheduled != nil || running != nil }
    var isRunningCancelled: Bool { running != nil && runningWasCancelled }

    @discardableResult
    mutating func request(
        signature: String,
        forceRepositoryDiscovery: Bool,
        source: ScanRefreshSource = .manual
    ) -> Bool {
        let incoming = Request(
            signature: signature,
            forceRepositoryDiscovery: forceRepositoryDiscovery,
            source: source
        )

        if let running, signature == running.signature {
            if runningWasCancelled {
                return mergeScheduled(incoming)
            }

            if let scheduled {
                if scheduled.signature == signature,
                    scheduled.preservesSuccessorForMatchingRun
                {
                    // A normal duplicate must not erase a forced or lifecycle
                    // recovery successor that was already retained.
                    return false
                }

                // The active run is still valid and scope returned to it before
                // cancellation. Drop the now-obsolete different-scope successor.
                self.scheduled = nil
                return false
            }

            if incoming.preservesSuccessorForMatchingRun {
                return mergeScheduled(incoming)
            }

            // The active run is still valid, so an ordinary same-signature
            // duplicate is redundant.
            return false
        }

        if let scheduled {
            let replacement = Request(
                signature: signature,
                forceRepositoryDiscovery: scheduled.forceRepositoryDiscovery || forceRepositoryDiscovery,
                source: dominantSource(scheduled.source, incoming.source)
            )
            guard replacement != scheduled else { return false }
            self.scheduled = replacement
            return true
        }

        guard let running else {
            scheduled = incoming
            return true
        }

        guard signature != running.signature || runningWasCancelled else { return false }
        scheduled = incoming
        return true
    }

    @discardableResult
    mutating func requestForced(
        signature: String,
        source: ScanRefreshSource = .manual
    ) -> Bool {
        request(
            signature: signature,
            forceRepositoryDiscovery: true,
            source: source
        )
    }

    mutating func markRunningCancelled() {
        guard running != nil else { return }
        runningWasCancelled = true
    }

    mutating func retainOnlyRecovery(
        signature: String,
        forceRepositoryDiscovery: Bool = false
    ) {
        scheduled = Request(
            signature: signature,
            forceRepositoryDiscovery: forceRepositoryDiscovery,
            source: .lifecycleRecovery
        )
        markRunningCancelled()
    }

    mutating func discardScheduledAutomaticRequests() {
        if scheduled?.isAutomatic == true {
            scheduled = nil
        }
    }

    mutating func cancelAll() {
        scheduled = nil
        running = nil
        runningWasCancelled = false
    }

    mutating func beginNext() -> Request? {
        guard running == nil, let scheduled else { return nil }
        self.scheduled = nil
        running = scheduled
        runningWasCancelled = false
        return scheduled
    }

    mutating func completeCurrent() -> Request? {
        running = nil
        runningWasCancelled = false
        return scheduled
    }

    private mutating func mergeScheduled(_ incoming: Request) -> Bool {
        guard let scheduled else {
            self.scheduled = incoming
            return true
        }

        let replacement: Request
        if scheduled.signature == incoming.signature {
            replacement = Request(
                signature: incoming.signature,
                forceRepositoryDiscovery: scheduled.forceRepositoryDiscovery
                    || incoming.forceRepositoryDiscovery,
                source: dominantSource(scheduled.source, incoming.source)
            )
        } else {
            replacement = incoming
        }
        guard replacement != scheduled else { return false }
        self.scheduled = replacement
        return true
    }

    private func dominantSource(
        _ lhs: ScanRefreshSource,
        _ rhs: ScanRefreshSource
    ) -> ScanRefreshSource {
        lhs.rawValue >= rhs.rawValue ? lhs : rhs
    }
}
