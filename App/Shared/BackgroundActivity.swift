import Foundation
import Synchronization
#if os(iOS)
import UIKit
#endif

/// Keeps the app running briefly in the background so a save or transition can finish.
/// Always installs an expiration handler so iOS never terminates the app when the
/// short UIKit background assertion expires.
final class BackgroundActivity: Sendable {
    #if os(iOS)
    private let id: Mutex<UIBackgroundTaskIdentifier>

    private init(_ id: UIBackgroundTaskIdentifier) {
        self.id = Mutex(id)
    }

    @MainActor
    static func begin(_ name: String, onExpire: (@Sendable () -> Void)? = nil) -> BackgroundActivity {
        let holder = Mutex<BackgroundActivity?>(nil)
        let taskID = UIApplication.shared.beginBackgroundTask(withName: name) {
            onExpire?()
            // End promptly on expiration so iOS never kills the process.
            holder.withLock { $0 }?.end()
        }
        let activity = BackgroundActivity(taskID)
        holder.withLock { $0 = activity }
        return activity
    }

    func end() {
        let taskID = id.withLock { current -> UIBackgroundTaskIdentifier in
            let old = current
            current = .invalid
            return old
        }
        guard taskID != .invalid else { return }
        Task { @MainActor in
            UIApplication.shared.endBackgroundTask(taskID)
        }
    }
    #else
    @MainActor
    static func begin(_ name: String, onExpire: (@Sendable () -> Void)? = nil) -> BackgroundActivity { BackgroundActivity() }
    func end() {}
    #endif
}

/// Ref-counted screen-awake coordinator on iOS so long batch exports, bulk edits,
/// imports and remote-host sessions keep the phone from auto-locking mid-work
/// without clobbering each other's `isIdleTimerDisabled` state.
@MainActor
enum ScreenAwake {
    private static var count = 0

    final class Token {
        private var released = false
        fileprivate init() {}

        @MainActor
        func release() {
            guard !released else { return }
            released = true
            ScreenAwake.decrement()
        }
    }

    static func acquire() -> Token {
        #if os(iOS)
        count += 1
        UIApplication.shared.isIdleTimerDisabled = true
        #endif
        return Token()
    }

    private static func decrement() {
        #if os(iOS)
        count = max(0, count - 1)
        UIApplication.shared.isIdleTimerDisabled = count > 0
        #endif
    }
}
