import Foundation
import Observation

/// The page zoom. It follows a pinch, sticks at the stops, and always comes to rest on one.
@MainActor @Observable
public final class Zoom {
    public static let stops: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    /// What is on screen now.
    public private(set) var value: Double
    /// Where it rests, and what is remembered.
    public private(set) var stop: Double
    /// Called when a pinch reaches a stop.
    @ObservationIgnored public var onStick: () -> Void = {}
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var pinch: Double?
    @ObservationIgnored private var settling: Task<Void, Never>?
    /// A frame of the animation lasts 16 ms.
    private static let tooSlow = Duration.milliseconds(60)
    /// Whether the last step took too long to animate.
    @ObservationIgnored var slow = false

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.double(forKey: "Zoom")
        let start = saved > 0 ? Self.nearest(saved) : 1
        stop = start
        value = start
    }

    /// The stop closest in proportion: halfway between 1 and 2 is 1.41.
    static func nearest(_ value: Double) -> Double {
        stops.min { abs(log($0 / value)) < abs(log($1 / value)) }!
    }

    public var canZoomIn: Bool { stop < Self.stops.last! }
    public var canZoomOut: Bool { stop > Self.stops.first! }

    public func zoomIn() { settle(at: Self.stops.first { $0 > stop + 0.001 } ?? stop) }
    public func zoomOut() { settle(at: Self.stops.last { $0 < stop - 0.001 } ?? stop) }
    public func reset() { settle(at: 1) }
    /// From Settings.
    public func set(_ stop: Double) { settle(at: Self.nearest(stop)) }

    public func beginPinch() {
        settling?.cancel()
        pinch = value
    }

    public func changePinch(by amount: Double) {
        if pinch == nil { beginPinch() }
        let raw = min(max(pinch! * max(0.1, 1 + amount), Self.stops.first! * 0.9), Self.stops.last! * 1.1)
        pinch = raw
        let near = Self.nearest(raw)
        let sticks = abs(log(raw / near)) < 0.04
        // Whole percents, so a slow pinch does not lay the page out for nothing.
        let next = sticks ? near : (raw * 100).rounded() / 100
        guard next != value else { return }
        value = next
        if sticks { onStick() }
    }

    public func endPinch() {
        guard pinch != nil else { return }
        pinch = nil
        settle(at: Self.nearest(value))
    }

    private func settle(at target: Double) {
        settling?.cancel()
        pinch = nil
        stop = target
        defaults.set(target, forKey: "Zoom")
        let start = value
        guard start != target else { return }
        // In a notebook too large to animate, one step instead of two.
        if slow {
            value = target
            settling = Task { [weak self] in
                let begin = ContinuousClock.now
                await Task.yield()
                try? await Task.sleep(for: .milliseconds(16))
                self?.slow = ContinuousClock.now - begin > Self.tooSlow
            }
            return
        }
        settling = Task { [weak self] in
            // By time, not by frames: a large notebook skips frames instead of taking longer.
            let duration = 0.144
            let begin = ContinuousClock.now
            while !Task.isCancelled {
                let passed = (ContinuousClock.now - begin) / .seconds(1) + 0.016
                guard passed < duration else {
                    self?.value = target
                    return
                }
                let rest = 1 - passed / duration
                self?.value = target + (start - target) * rest * rest * rest
                let frame = ContinuousClock.now
                try? await Task.sleep(for: .milliseconds(16))
                if ContinuousClock.now - frame > Self.tooSlow { self?.slow = true }
            }
        }
    }
}
