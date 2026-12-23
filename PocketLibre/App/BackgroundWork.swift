import BackgroundTasks
import UIKit

/// Lets processing carry on after the app leaves the screen.
///
/// iOS gives two chances, and neither includes the GPU on an iPhone:
/// - Work that started on screen may continue for minutes, with its progress
///   in a Live Activity (`BGContinuedProcessingTask`).
/// - Work that came in while the app was away gets a turn when the iPhone is
///   idle and charging (`BGProcessingTask`).
@MainActor
final class BackgroundWork {
    static let shared = BackgroundWork()

    private nonisolated static let prefix = Bundle.main.bundleIdentifier ?? "PocketLibre"
    private nonisolated static let continueID = prefix + ".continue"
    private nonisolated static let chargingID = prefix + ".charging"

    /// The time iOS has given us, if any.
    private var task: BGTask?
    private var asked = false
    private var wanted = false

    /// Called when iOS offers a turn. Has to end in `finish()`.
    var onTurn: (() -> Void)?

    var onScreen: Bool { UIApplication.shared.applicationState != .background }
    /// Heavy work off screen without a turn from iOS would get the app closed.
    var mayWork: Bool { onScreen || task != nil }

    /// Has to run before the app finishes launching.
    func register() {
        let scheduler = BGTaskScheduler.shared
        scheduler.register(forTaskWithIdentifier: Self.continueID, using: .main) { task in
            MainActor.assumeIsolated { self.take(task) }
        }
        scheduler.register(forTaskWithIdentifier: Self.chargingID, using: .main) { task in
            MainActor.assumeIsolated {
                self.wanted = true
                // Each turn is a few minutes and asking works for one turn, so
                // ask for the next already. `finish()` takes it back.
                self.planForCharging()
                self.take(task)
                self.onTurn?()
            }
        }
    }

    /// Asks iOS to let the work that's starting now continue off screen.
    func begin(_ title: String) {
        wanted = true
        guard onScreen, task == nil, !asked else { return }
        asked = true
        Task.detached {
            let request = BGContinuedProcessingTaskRequest(identifier: Self.continueID, title: title,
                                                           subtitle: "Starting…")
            request.strategy = .fail
            do {
                try await BGTaskScheduler.shared.submitTaskRequest(request)
            } catch {
                await MainActor.run { self.asked = false }
            }
        }
    }

    /// Asks for a turn the next time the iPhone is idle and charging.
    func planForCharging() {
        Task.detached {
            let request = BGProcessingTaskRequest(identifier: Self.chargingID)
            request.requiresExternalPower = true        // also lifts the limit on CPU use
            request.requiresNetworkConnectivity = false
            try? await BGTaskScheduler.shared.submitTaskRequest(request)
        }
    }

    /// iOS ends work that doesn't seem to move, so keep it posted.
    func report(_ stage: String, fraction: Double) {
        guard let task = task as? BGContinuedProcessingTask else { return }
        task.progress.totalUnitCount = 1000
        task.progress.completedUnitCount = max(task.progress.completedUnitCount, Int64(min(fraction, 0.999) * 1000))
        task.updateTitle(task.title, subtitle: stage)
    }

    func finish() {
        wanted = false
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.chargingID)
        guard let task else { return }
        self.task = nil
        if let task = task as? BGContinuedProcessingTask {
            task.progress.totalUnitCount = 1000
            task.progress.completedUnitCount = 1000
        }
        task.setTaskCompleted(success: true)
    }

    func waitForTurn() async throws {
        while !mayWork { try await Task.sleep(for: .milliseconds(500)) }
    }

    private func take(_ task: BGTask) {
        asked = false
        // The work may have finished before iOS got round to this.
        guard wanted, self.task == nil else { return task.setTaskCompleted(success: true) }
        self.task = task
        task.expirationHandler = { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let self, self.task === task {
                        self.task = nil
                        if self.wanted, !self.onScreen { self.planForCharging() }
                    }
                    task.setTaskCompleted(success: false)
                }
            }
        }
    }
}
