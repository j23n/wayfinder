import Foundation
import Synchronization

/// Does something with each of some things, several at the same time, and returns what comes out in the same order.
public func atOnce<Item: Sendable, Out: Sendable>(_ items: [Item], _ work: @Sendable (Item) -> Out) -> [Out] {
    guard items.count > 1 else { return items.map(work) }
    let all = Mutex([Out?](repeating: nil, count: items.count))
    DispatchQueue.concurrentPerform(iterations: items.count) { i in
        let out = work(items[i])
        all.withLock { $0[i] = out }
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
