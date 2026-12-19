import Foundation

/// Inertial ("fling") scrolling for the reader's custom scroll mode -- the same exponential
/// deceleration `UIScrollView` uses: velocity is multiplied by `rate` every millisecond
/// (`UIScrollView.DecelerationRate.normal` is 0.998), which is also what Legado's `Scroller`-driven
/// fling approximates. Integrated exactly rather than per-frame Euler steps, so the distance
/// travelled doesn't depend on the frame rate (60 vs 120 Hz, or a dropped frame).
public enum ScrollDeceleration {
    public static let normalRate = 0.998

    /// Velocity below this (points/second) counts as stopped.
    public static let stopVelocity = 15.0

    /// Advances a fling by `dt` seconds: how far it moves in that time and the velocity after.
    public static func advance(velocity: Double, dt: Double, rate: Double = normalRate) -> (displacement: Double, velocity: Double) {
        guard dt > 0, rate > 0, rate < 1 else { return (0, velocity) }
        let k = 1000 * log(rate)  // per second, negative
        let decay = exp(k * dt)
        return (velocity * (decay - 1) / k, velocity * decay)
    }

    /// Total distance a fling starting at `velocity` travels before stopping completely.
    public static func projectedDistance(velocity: Double, rate: Double = normalRate) -> Double {
        guard rate > 0, rate < 1 else { return 0 }
        return -velocity / (1000 * log(rate))
    }
}
