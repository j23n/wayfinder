import Foundation
import Synchronization

/// Does something with each of some things, a few at the same time, and returns what comes out in the same order.
///
/// Only a few, because all of SQLite's connections share two locks: with many maps at once, most threads would wait for them,
/// and the map on screen for a processor.
/// - Parameter stops: whether a canceled task leaves out the things at the end that weren't begun. `Task.isCancelled` is always
///   false on the other threads.
public func atOnce<Item: Sendable, Out: Sendable>(_ items: [Item], upTo most: Int = 4, stops: Bool = false, _ work: @Sendable (Item) -> Out) -> [Out] {
    guard items.count > 1 else { return items.map(work) }
    let all = Mutex([Out?](repeating: nil, count: items.count)), next = Mutex(0)
    withUnsafeCurrentTask { task in
        nonisolated(unsafe) let task = stops ? task : nil
        DispatchQueue.concurrentPerform(iterations: min(most, items.count)) { _ in
            while task?.isCancelled != true {
                let i = next.withLock { n in defer { n += 1 }; return n }
                guard i < items.count else { return }
                let out = work(items[i])
                all.withLock { $0[i] = out }
            }
        }
    }
    return all.withLock { $0 }.compactMap { $0 }
}

/// Something that's made once it's needed, and then kept.
final class Later<Value: Sendable>: Sendable {
    private let made = Mutex<Value?>(nil)
    private let make: @Sendable () -> Value

    init(_ make: @escaping @Sendable () -> Value) { self.make = make }

    var value: Value {
        made.withLock { made in
            if let made { return made }
            let value = make()
            made = value
            return value
        }
    }
}
