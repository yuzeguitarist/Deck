// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit

extension AIChatWindowCheck {
    /// Adds up what the main thread does in each turn of its run loop.
    final class MainThreadMeter {
        private var observer: CFRunLoopObserver?
        private var start = 0.0
        private var turns: [Double] = []

        init() {
            let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
            // After everything else that waits for the end of a turn, drawing included.
            observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, CFIndex.max) { [weak self] _, activity in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let now = Self.time
                    if activity == .afterWaiting {
                        self.start = now
                    } else if self.start > 0 {
                        self.turns.append(now - self.start)
                        self.start = 0
                    }
                }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }

        /// Processor time of the main thread, in milliseconds.
        private static var time: Double {
            var time = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
            return Double(time.tv_sec) * 1_000 + Double(time.tv_nsec) / 1_000_000
        }

        /// The turns that did something, shortest first.
        func stop(minMillis: Double = 0.15) -> [Double] {
            if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
            observer = nil
            return turns.filter { $0 > minMillis }.sorted()
        }
    }

    /// 20,000 characters of prose, lists, code and tables.
    static let longAnswer: String = {
        var text = ""
        while text.count < 20_000 { text += answer + "\n\n" + codeAnswer + "\n\n" }
        return String(text.prefix(20_000))
    }()
}
#endif
