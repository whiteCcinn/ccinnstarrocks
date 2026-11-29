import Foundation

/// How much longer some work takes on an input `factor` times larger.
///
/// Linear work grows about `factor`-fold and quadratic work about `factor²`-fold, on any machine. A busy CI runner slows
/// both sizes alike, and the fastest of several interleaved runs drops the passes the scheduler interrupted. A wall-clock
/// bound instead fails whenever the runner is busy.
///
/// Measured in CPU time of the thread that does the work, not by the clock on the wall: on an overloaded machine (load 85
/// on 12 cores) the short run fits into one time slice while the long one is sliced against every other thread, and a
/// plain `reduce` measured ×48 for 8 times the input.
struct Growth: Sendable, CustomStringConvertible {
    let size: Int
    let factor: Int
    /// The fastest run at `size` and at `size × factor`.
    let small: Duration
    let large: Duration

    var ratio: Double { Self.seconds(large) / max(Self.seconds(small), 1e-6) }

    /// Linear or n·log n growth, with 3× room for noise. Quadratic growth is about `factor` times larger still.
    var isLinear: Bool { ratio < Double(factor * 3) }

    var description: String {
        "n = \(size): \(small), \(factor)n: \(large), ×\(String(format: "%.1f", ratio)) (linear ≈ ×\(factor), quadratic ≈ ×\(factor * factor))"
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) * 1e-18
    }
}

/// Measures `run` on `make(size)` and `make(size × factor)`, `repeats` times each, interleaved, on a thread of its own.
/// Inputs are made before timing starts. `run` does its work on the thread it is called on; what it hands to others is
/// not counted.
func measureGrowth<Input, Output>(size: Int, factor: Int = 8, repeats: Int = 3,
                                  make: @escaping @Sendable (Int) -> Input,
                                  run: @escaping @Sendable (Input) -> Output) async -> Growth {
    await onDedicatedThread {
        let smallInput = make(size)
        let largeInput = make(size * factor)
        var small = Duration.seconds(86_400)
        var large = Duration.seconds(86_400)
        for _ in 0..<max(repeats, 1) {
            small = min(small, cpuTime { keep(run(smallInput)) })
            large = min(large, cpuTime { keep(run(largeInput)) })
        }
        return Growth(size: size, factor: factor, small: small, large: large)
    }
}

/// The CPU time this thread spends in `body`.
private func cpuTime(_ body: () -> Void) -> Duration {
    let start = threadCPUTime()
    body()
    return threadCPUTime() - start
}

private func threadCPUTime() -> Duration {
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return .seconds(time.tv_sec) + .nanoseconds(time.tv_nsec)
}

/// Keeps a result alive so an optimised build cannot drop the work that produced it.
@inline(never)
private func keep<T>(_ value: T) {
    withExtendedLifetime(value) {}
}
