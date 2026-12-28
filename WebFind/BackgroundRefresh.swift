import Foundation
import BackgroundTasks

/// Registers and schedules the BGProcessingTask that tops up a small batch of
/// seeds when iOS decides to run it (for example while the phone charges).
enum BackgroundRefresh {
    static let taskIdentifier = "com.frankcontreras.webfind.refresh"

    static func register(model: AppModel) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: .main) { task in
            guard let processing = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in
                model.performBackgroundTopUp(task: processing)
            }
        }
    }

    /// Asks iOS for one top-up in about an hour. iOS may run it later or not at all.
    static func scheduleNext() {
        let request = BGProcessingTaskRequest(identifier: taskIdentifier)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // The system can refuse the request (for example in the Simulator).
            // WebFind tries again the next time the app goes to the background.
        }
    }
}
