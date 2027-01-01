import Dispatch

/// Lets a pointer cross into `concurrentPerform`. Each use below hands every task its own
/// slice, so no two tasks write the same element.
struct Shared<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// Runs `body` over slices of `0..<count`, on several cores once there is enough work to
/// pay for waking them.
@inline(__always)
func parallelRanges(_ count: Int, grain: Int = 4096, _ body: @Sendable (Range<Int>) -> Void) {
    guard count > grain * 2 else {
        if count > 0 { body(0..<count) }
        return
    }
    let pieces = (count + grain - 1) / grain
    DispatchQueue.concurrentPerform(iterations: pieces) { i in
        body(i * grain..<min(count, (i + 1) * grain))
    }
}
