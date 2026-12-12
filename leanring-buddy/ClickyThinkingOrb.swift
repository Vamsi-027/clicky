//
//  ClickyThinkingOrb.swift
//  leanring-buddy
//
//  Clicky's loading indicator: a Swift port of Jakub Antalik's dotted
//  "thinking orbs" (thinking-orbs, MIT, credited in Acknowledgements.txt).
//  The geometry is transcribed formula for formula from the library's
//  engine (src/engine/core.ts, lattice.ts, orbits.ts, web.ts) and its
//  tuned presets (src/presets.ts, src/engine/profiles.ts), so the orbs
//  move exactly like the originals: honestly 3D dot fields, spun, tilted,
//  depth-shaded and drawn far to near, with depth carried only by dot size
//  and ink weight. Only the three states Clicky uses are ported:
//
//  - searching: a scan meridian sweeps a dotted globe (the cursor while
//    Clicky thinks, and the screenshot check)
//  - working: particles running on tilted orbits (tidying up a task)
//  - connecting: a constellation wiring itself (signing in)
//
//  The original is strictly monochrome; here the ink is Clicky's navy
//  (#0E1C36) on light surfaces. On the cursor overlay, where the screen
//  behind can be anything, the orb sits on a small white disc so it reads
//  the same on every background.
//

import SwiftUI

enum ClickyThinkingOrbState {
    case searching
    case working
    case connecting

    var accessibilityLabel: String {
        switch self {
        case .searching: return "Thinking"
        case .working: return "Working"
        case .connecting: return "Connecting"
        }
    }
}

struct ClickyThinkingOrb: View {
    var orbState: ClickyThinkingOrbState = .searching
    /// Width and height of the dot field in points.
    var orbDiameter: CGFloat = 20
    /// Draws the orb on a small white disc with a soft shadow, for the
    /// cursor overlay where the background is unknown.
    var sitsOnWhiteDisc: Bool = false
    /// False freezes the orb on its current frame, for an orb that stays in
    /// the view tree but is faded out (the cursor overlay keeps it there to
    /// avoid a pop).
    var isThinking: Bool = true

    @Environment(\.accessibilityReduceMotion) private var isReduceMotionOn

    /// The ink at value 0 (nearest, darkest dots); value 1 is the white paper.
    private static let darkestInkRed: Double = 0x0E / 255
    private static let darkestInkGreen: Double = 0x1C / 255
    private static let darkestInkBlue: Double = 0x36 / 255

    /// White disc diameter around the dot field on the overlay.
    private var whiteDiscDiameter: CGFloat { orbDiameter + 10 }

    var body: some View {
        let resolvedPreset = ThinkingOrbPresets.resolvedPreset(for: orbState, orbDiameter: Double(orbDiameter))

        ZStack {
            if sitsOnWhiteDisc {
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(Color(hex: "#0E1C36").opacity(0.12), lineWidth: 0.5))
                    .shadow(color: Color.black.opacity(0.25), radius: 2, x: 0, y: 1)
                    .frame(width: whiteDiscDiameter, height: whiteDiscDiameter)
            }

            TimelineView(.animation(minimumInterval: nil, paused: !isThinking || isReduceMotionOn)) { timelineContext in
                // Reduce Motion: one still, representative frame (the
                // library's own choice of t = 0.6), never animated.
                let orbTime = isReduceMotionOn
                    ? 0.6
                    : timelineContext.date.timeIntervalSince(ThinkingOrbClock.sharedStartDate) * resolvedPreset.speed

                Canvas { graphicsContext, canvasSize in
                    let orbFrame = ThinkingOrbGeometry.frame(
                        mode: resolvedPreset.mode,
                        size: Double(min(canvasSize.width, canvasSize.height)),
                        time: orbTime,
                        options: resolvedPreset.options
                    )
                    Self.paint(orbFrame, in: graphicsContext)
                }
                .frame(width: orbDiameter, height: orbDiameter)
            }
        }
        .frame(
            width: sitsOnWhiteDisc ? whiteDiscDiameter : orbDiameter,
            height: sitsOnWhiteDisc ? whiteDiscDiameter : orbDiameter
        )
        .accessibilityElement()
        .accessibilityLabel(orbState.accessibilityLabel)
    }

    /// Ink value 0 is the darkest ink, 1 the paper (white), as in the
    /// library's light theme.
    private static func inkColor(inkValue: Double, alpha: Double) -> Color {
        let clampedInkValue = min(1, max(0, inkValue))
        return Color(
            red: darkestInkRed + (1 - darkestInkRed) * clampedInkValue,
            green: darkestInkGreen + (1 - darkestInkGreen) * clampedInkValue,
            blue: darkestInkBlue + (1 - darkestInkBlue) * clampedInkValue,
            opacity: alpha
        )
    }

    /// Lines first, so nodes sit on top of their edges; dots are already
    /// sorted far to near.
    private static func paint(_ orbFrame: ThinkingOrbFrame, in graphicsContext: GraphicsContext) {
        for orbLine in orbFrame.lines {
            var linePath = Path()
            linePath.move(to: CGPoint(x: orbLine.startX, y: orbLine.startY))
            linePath.addLine(to: CGPoint(x: orbLine.endX, y: orbLine.endY))
            graphicsContext.stroke(
                linePath,
                with: .color(inkColor(inkValue: orbLine.inkValue, alpha: orbLine.alpha)),
                lineWidth: orbLine.width
            )
        }
        for orbDot in orbFrame.dots {
            graphicsContext.fill(
                Path(ellipseIn: CGRect(
                    x: orbDot.x - orbDot.radius,
                    y: orbDot.y - orbDot.radius,
                    width: orbDot.radius * 2,
                    height: orbDot.radius * 2
                )),
                with: .color(inkColor(inkValue: orbDot.inkValue, alpha: orbDot.alpha))
            )
        }
    }
}

/// One clock for every orb, like the library's shared performance.now
/// clock, so orbs on several displays move in step. Counting from app
/// launch keeps the time small, which the sine-based hash needs to stay
/// precise.
private enum ThinkingOrbClock {
    static let sharedStartDate = Date()
}

// MARK: - Presets (src/presets.ts + src/engine/profiles.ts)

enum ThinkingOrbMode {
    case globe
    case orbits
    case web
}

struct ThinkingOrbResolvedPreset {
    let mode: ThinkingOrbMode
    let speed: Double
    let options: [String: Double]
}

enum ThinkingOrbPresets {
    /// The library ships two tuned designs, 64 (avatar scale) and 20
    /// (inline scale). Orbs of 24 pt or more use the 64 design.
    static func resolvedPreset(for orbState: ClickyThinkingOrbState, orbDiameter: Double) -> ThinkingOrbResolvedPreset {
        let usesLargeDesign = orbDiameter >= 24
        switch orbState {
        case .searching:
            return resolve(
                mode: .globe,
                baseProfile: [
                    "latRings": 17, "lonDensity": 44, "rBase": 0.6, "rDepth": 1.7, "rBoost": 1.0,
                    "inkFar": 0.62, "inkSpan": 0.54, "rsPow": 0.6, "rMin": 0.3
                ],
                speed: usesLargeDesign ? 2.015 : 2.665,
                countScale: usesLargeDesign ? 0.42 : 0.105,
                sizeScale: usesLargeDesign ? 1.15 : 1.75,
                extraOptions: ["scanMul": usesLargeDesign ? 4.08 : 4.335, "dimBase": 0.45]
            )
        case .working:
            return resolve(
                mode: .orbits,
                baseProfile: [
                    "orbitN": 12, "ghostN": 40, "ghostR": 0.9, "ghostA": 0.5, "particles": 3,
                    "partR": 1.2, "partRDepth": 1.6, "rsPow": 0.6, "rMin": 0.3
                ],
                speed: usesLargeDesign ? 1.885 : 3.9,
                countScale: usesLargeDesign ? 1 : 0.238,
                sizeScale: usesLargeDesign ? 1 : 2.4,
                extraOptions: [:]
            )
        case .connecting:
            return resolve(
                mode: .web,
                baseProfile: [
                    "nodeN": 30, "thr": 0.72, "signals": 5, "nodeR": 1.4, "nodeRDepth": 1.8,
                    "lineW": 0.8, "rsPow": 0.6, "rMin": 0.3
                ],
                speed: usesLargeDesign ? 3.315 : 6.63,
                countScale: usesLargeDesign ? 1.35 : 0.25,
                sizeScale: usesLargeDesign ? 0.95 : 1.52,
                extraOptions: [:]
            )
        }
    }

    private static func resolve(
        mode: ThinkingOrbMode,
        baseProfile: [String: Double],
        speed: Double,
        countScale: Double,
        sizeScale: Double,
        extraOptions: [String: Double]
    ) -> ThinkingOrbResolvedPreset {
        var options = baseProfile
        if countScale != 1 { options = scaleCounts(options, scale: countScale) }
        if sizeScale != 1 { options = scaleRadii(options, scale: sizeScale) }
        options.merge(extraOptions) { _, extraValue in extraValue }
        return ThinkingOrbResolvedPreset(mode: mode, speed: speed, options: options)
    }

    /// JavaScript's Math.round (halves round up), which the presets rely on.
    private static func javaScriptRound(_ value: Double) -> Double {
        return (value + 0.5).rounded(.down)
    }

    /// 2-D lattices come in pairs: each side takes √scale so the total dot
    /// count scales by `scale`; flat counts scale linearly; 0 stays 0.
    private static func scaleCounts(_ options: [String: Double], scale: Double) -> [String: Double] {
        var scaledOptions = options
        var alreadyScaledKeys = Set<String>()
        let squareRootOfScale = scale.squareRoot()
        for (firstKey, secondKey) in [("latRings", "lonDensity"), ("rings", "lonDensity"), ("lanes", "segs")] {
            if let firstValue = scaledOptions[firstKey], let secondValue = scaledOptions[secondKey],
               !alreadyScaledKeys.contains(firstKey), !alreadyScaledKeys.contains(secondKey) {
                scaledOptions[firstKey] = max(2, javaScriptRound(firstValue * squareRootOfScale))
                scaledOptions[secondKey] = max(2, javaScriptRound(secondValue * squareRootOfScale))
                alreadyScaledKeys.insert(firstKey)
                alreadyScaledKeys.insert(secondKey)
            }
        }
        for countKey in ["orbitN", "ghostN", "nodeN", "strandN", "signals"] {
            if let countValue = scaledOptions[countKey], countValue != 0, !alreadyScaledKeys.contains(countKey) {
                scaledOptions[countKey] = max(1, javaScriptRound(countValue * scale))
            }
        }
        return scaledOptions
    }

    private static func scaleRadii(_ options: [String: Double], scale: Double) -> [String: Double] {
        var scaledOptions = options
        for radiusKey in ["rBase", "rDepth", "rActive", "rDot", "ghostR", "partR", "partRDepth", "nodeR", "nodeRDepth"] {
            if let radiusValue = scaledOptions[radiusKey] {
                scaledOptions[radiusKey] = radiusValue * scale
            }
        }
        scaledOptions["rSizeMul"] = (scaledOptions["rSizeMul"] ?? 1) * scale
        return scaledOptions
    }
}

// MARK: - Geometry (src/engine/core.ts, lattice.ts, orbits.ts, web.ts)

struct ThinkingOrbDot {
    var x: Double
    var y: Double
    var z: Double
    var radius: Double
    /// 0 = darkest ink, 1 = paper.
    var inkValue: Double
    var alpha: Double = 1
}

struct ThinkingOrbLine {
    var startX: Double
    var startY: Double
    var endX: Double
    var endY: Double
    var inkValue: Double
    var alpha: Double
    var width: Double
}

/// One finished frame: dots sorted far to near with radii clamped, lines
/// drawn first.
struct ThinkingOrbFrame {
    var dots: [ThinkingOrbDot]
    var lines: [ThinkingOrbLine]
}

enum ThinkingOrbGeometry {
    static func frame(mode: ThinkingOrbMode, size: Double, time: Double, options: [String: Double]) -> ThinkingOrbFrame {
        switch mode {
        case .globe: return globeFrame(size: size, time: time, options: options)
        case .orbits: return orbitsFrame(size: size, time: time, options: options)
        case .web: return webFrame(size: size, time: time, options: options)
        }
    }

    // MARK: Shared primitives

    static func linearInterpolation(_ start: Double, _ end: Double, _ fraction: Double) -> Double {
        return start + (end - start) * fraction
    }

    static func fractionalPart(_ value: Double) -> Double {
        return value - value.rounded(.down)
    }

    /// Deterministic hash in [0, 1).
    static func hashValue(_ first: Double, _ second: Double) -> Double {
        let hashed = sin(first * 12.9898 + second * 78.233) * 43758.5453
        return hashed - hashed.rounded(.down)
    }

    /// Value noise on a 2D lattice: smooth, deterministic, cheap.
    static func valueNoise(_ x: Double, _ y: Double) -> Double {
        let latticeX = x.rounded(.down)
        let latticeY = y.rounded(.down)
        var fractionX = x - latticeX
        var fractionY = y - latticeY
        fractionX = fractionX * fractionX * (3 - 2 * fractionX)
        fractionY = fractionY * fractionY * (3 - 2 * fractionY)
        let cornerA = hashValue(latticeX, latticeY)
        let cornerB = hashValue(latticeX + 1, latticeY)
        let cornerC = hashValue(latticeX, latticeY + 1)
        let cornerD = hashValue(latticeX + 1, latticeY + 1)
        return cornerA + (cornerB - cornerA) * fractionX + (cornerC - cornerA) * fractionY
            + (cornerA - cornerB - cornerC + cornerD) * fractionX * fractionY
    }

    /// Stable directions on a unit sphere (Fibonacci lattice).
    static func fibonacciDirection(_ index: Int, _ count: Int) -> (Double, Double, Double) {
        let goldenAngle = Double.pi * (3 - 5.0.squareRoot())
        let y = 1 - (2 * (Double(index) + 0.5)) / Double(count)
        let ringRadius = (1 - y * y).squareRoot()
        let angle = Double(index) * goldenAngle
        return (ringRadius * cos(angle), y, ringRadius * sin(angle))
    }

    /// Shortest signed angular distance, wrapped to (-π, π].
    static func angleDelta(_ first: Double, _ second: Double) -> Double {
        return atan2(sin(first - second), cos(first - second))
    }

    /// Shared spin + tilt + orthographic projection.
    struct Projector {
        let sineOfTilt: Double
        let cosineOfTilt: Double
        let sineOfYaw: Double
        let cosineOfYaw: Double
        let centerX: Double
        let centerY: Double
        let scale: Double

        init(yaw: Double, tilt: Double, centerX: Double, centerY: Double, scale: Double) {
            sineOfTilt = sin(tilt)
            cosineOfTilt = cos(tilt)
            sineOfYaw = sin(yaw)
            cosineOfYaw = cos(yaw)
            self.centerX = centerX
            self.centerY = centerY
            self.scale = scale
        }

        func project(_ x: Double, _ y: Double, _ z: Double) -> (Double, Double, Double) {
            let x1 = x * cosineOfYaw + z * sineOfYaw
            let z1 = -x * sineOfYaw + z * cosineOfYaw
            let y1 = y * cosineOfTilt - z1 * sineOfTilt
            let z2 = y * sineOfTilt + z1 * cosineOfTilt
            return (centerX + x1 * scale, centerY - y1 * scale, z2)
        }
    }

    /// Dot radii were tuned for a 300 pt frame; sub-linear scaling keeps
    /// small orbs legible.
    static func radiusScale(size: Double, power: Double) -> Double {
        return pow(size / 300, power)
    }

    /// Drop invisible marks, clamp radii to the mode's floor, sort far to near.
    static func finalizedFrame(dots: [ThinkingOrbDot], lines: [ThinkingOrbLine], minimumRadius: Double?) -> ThinkingOrbFrame {
        let radiusFloor = minimumRadius ?? 0.3
        var visibleDots: [ThinkingOrbDot] = []
        visibleDots.reserveCapacity(dots.count)
        for var orbDot in dots where orbDot.alpha >= 0.02 {
            orbDot.radius = max(radiusFloor, orbDot.radius)
            visibleDots.append(orbDot)
        }
        visibleDots.sort { $0.z < $1.z }
        return ThinkingOrbFrame(dots: visibleDots, lines: lines.filter { $0.alpha >= 0.02 })
    }

    // MARK: Globe (searching): a scan meridian sweeps a dotted globe

    static func globeFrame(size: Double, time: Double, options: [String: Double]) -> ThinkingOrbFrame {
        let spin = 0.5
        let center = size / 2
        let radius = (size / 2) * 0.82
        let tilt = 0.4 + 0.06 * sin(time * 0.35)
        let projector = Projector(yaw: time * spin, tilt: tilt, centerX: center, centerY: center, scale: radius)
        // the scan sweeps relative to the spin; scanMul scales that rate
        let scan = time * (spin + (1.7 - spin) * (options["scanMul"] ?? 1))
        let dotRadiusScale = radiusScale(size: size, power: options["rsPow"] ?? 0.6)
        let dimBase = options["dimBase"] ?? 1

        var dots: [ThinkingOrbDot] = []
        let latitudeRingCount = Int(options["latRings"] ?? 17)
        let longitudeDensity = options["lonDensity"] ?? 44
        for latitudeIndex in 0...latitudeRingCount {
            let latitude = -Double.pi / 2 + (Double(latitudeIndex) / Double(latitudeRingCount)) * Double.pi
            let cosineOfLatitude = cos(latitude)
            let sineOfLatitude = sin(latitude)
            let longitudeCount = max(1, Int((abs(cosineOfLatitude) * longitudeDensity + 0.5).rounded(.down)))
            for longitudeIndex in 0..<longitudeCount {
                let longitude = (Double(longitudeIndex) / Double(longitudeCount)) * 2 * Double.pi
                let (projectedX, projectedY, z) = projector.project(
                    cosineOfLatitude * cos(longitude), sineOfLatitude, cosineOfLatitude * sin(longitude)
                )
                let depth = (z + 1) / 2
                // the scan: a moving meridian read as a size ripple, not a shine
                let distanceFromScan = angleDelta(longitude + time * spin, scan)
                let boost = exp(-(distanceFromScan * distanceFromScan) / 0.18) * max(0, z)
                dots.append(ThinkingOrbDot(
                    x: projectedX,
                    y: projectedY,
                    z: z,
                    radius: ((options["rBase"] ?? 0.6) + (options["rDepth"] ?? 1.7) * depth + (options["rBoost"] ?? 1) * boost) * dotRadiusScale,
                    inkValue: (options["inkFar"] ?? 0.62) - (options["inkSpan"] ?? 0.54) * depth,
                    // dimBase < 1 fades un-scanned dots so the meridian reads clearly
                    alpha: dimBase + (1 - dimBase) * min(1, boost)
                ))
            }
        }
        return finalizedFrame(dots: dots, lines: [], minimumRadius: options["rMin"])
    }

    // MARK: Orbits (working): particles on tilted orbits

    static func orbitsFrame(size: Double, time: Double, options: [String: Double]) -> ThinkingOrbFrame {
        let center = size / 2
        let orbitRadiusLimit = (size / 2) * 0.82
        let projector = Projector(yaw: time * 0.12, tilt: 0.3, centerX: center, centerY: center, scale: 1)
        let dotRadiusScale = radiusScale(size: size, power: options["rsPow"] ?? 0.6)

        var dots: [ThinkingOrbDot] = []
        let orbitCount = Int(options["orbitN"] ?? 12)
        let ghostDotCount = Int(options["ghostN"] ?? 40)
        let particleCount = Int(options["particles"] ?? 3)

        for orbitIndex in 0..<orbitCount {
            let firstHash = hashValue(Double(orbitIndex), 1.7)
            let secondHash = hashValue(Double(orbitIndex), 5.2)
            let thirdHash = hashValue(Double(orbitIndex), 8.9)
            let orbitRadius = orbitRadiusLimit * (0.45 + 0.52 * firstHash)
            let theta = firstHash * 2 * Double.pi
            let phi = acos(2 * secondHash - 1)
            // orbit plane basis (u, v perpendicular to normal n)
            let normalX = sin(phi) * cos(theta)
            let normalY = cos(phi)
            let normalZ = sin(phi) * sin(theta)
            var basisUX = -normalY
            var basisUY = normalX
            let basisUZ = 0.0
            let basisULength = max(1e-6, (basisUX * basisUX + basisUY * basisUY).squareRoot())
            basisUX /= basisULength
            basisUY /= basisULength
            let basisVX = normalY * basisUZ - normalZ * basisUY
            let basisVY = normalZ * basisUX - normalX * basisUZ
            let basisVZ = normalX * basisUY - normalY * basisUX
            let particleSpeed = (0.25 + 0.55 * thirdHash) * (thirdHash > 0.5 ? 1 : -1)

            func pointOnOrbit(angle: Double) -> (Double, Double, Double) {
                return projector.project(
                    (basisUX * cos(angle) + basisVX * sin(angle)) * orbitRadius,
                    (basisUY * cos(angle) + basisVY * sin(angle)) * orbitRadius,
                    (basisUZ * cos(angle) + basisVZ * sin(angle)) * orbitRadius
                )
            }

            // ghost path
            for ghostIndex in 0..<ghostDotCount {
                let angle = (Double(ghostIndex) / Double(ghostDotCount)) * 2 * Double.pi
                let (projectedX, projectedY, z) = pointOnOrbit(angle: angle)
                let depth = (z / orbitRadius + 1) / 2
                dots.append(ThinkingOrbDot(
                    x: projectedX,
                    y: projectedY,
                    z: z,
                    radius: (options["ghostR"] ?? 0.9) * dotRadiusScale,
                    inkValue: 0.72,
                    alpha: (options["ghostA"] ?? 0.5) * (0.4 + 0.6 * depth)
                ))
            }
            // the particles doing the work
            for particleIndex in 0..<particleCount {
                let angle = time * particleSpeed + (Double(particleIndex) / Double(particleCount)) * 2 * Double.pi + secondHash * 6
                let (projectedX, projectedY, z) = pointOnOrbit(angle: angle)
                let depth = (z / orbitRadius + 1) / 2
                dots.append(ThinkingOrbDot(
                    x: projectedX,
                    y: projectedY,
                    z: z,
                    radius: ((options["partR"] ?? 1.2) + (options["partRDepth"] ?? 1.6) * depth) * dotRadiusScale,
                    inkValue: 0.3 - 0.22 * depth
                ))
            }
        }
        return finalizedFrame(dots: dots, lines: [], minimumRadius: options["rMin"])
    }

    // MARK: Web (connecting): a constellation wires itself

    static func webFrame(size: Double, time: Double, options: [String: Double]) -> ThinkingOrbFrame {
        let center = size / 2
        let sphereRadius = (size / 2) * 0.8 * (options["spread"] ?? 1)
        // the projector carries the radius as its scale, so node vectors stay
        // unit length and distances below are in unit-sphere space
        let projector = Projector(yaw: time * 0.12, tilt: 0.32, centerX: center, centerY: center, scale: sphereRadius)
        let dotRadiusScale = radiusScale(size: size, power: options["rsPow"] ?? 0.6)

        let nodeCount = Int(options["nodeN"] ?? 30)
        let edgeThreshold = options["thr"] ?? 0.72
        let nodeRadius = options["nodeR"] ?? 1.4
        let nodeRadiusDepth = options["nodeRDepth"] ?? 1.8

        // nodes: Fibonacci lattice + slow noise wander, back onto the surface
        var nodes: [(Double, Double, Double)] = []
        nodes.reserveCapacity(nodeCount)
        for nodeIndex in 0..<nodeCount {
            let direction = fibonacciDirection(nodeIndex, nodeCount)
            let index = Double(nodeIndex)
            let x = direction.0 + 0.3 * (valueNoise(index * 0.31 + 9, time * 0.24) - 0.5) * 2
            let y = direction.1 + 0.3 * (valueNoise(index * 0.53 + 27, time * 0.21) - 0.5) * 2
            let z = direction.2 + 0.3 * (valueNoise(index * 0.77 + 55, time * 0.27) - 0.5) * 2
            let length = (x * x + y * y + z * z).squareRoot()
            nodes.append((x / length, y / length, z / length))
        }

        var lines: [ThinkingOrbLine] = []
        var dots: [ThinkingOrbDot] = []

        // edges between close neighbours, alpha by proximity + depth
        for firstIndex in 0..<nodeCount {
            for secondIndex in (firstIndex + 1)..<max(firstIndex + 1, nodeCount) {
                let deltaX = nodes[firstIndex].0 - nodes[secondIndex].0
                let deltaY = nodes[firstIndex].1 - nodes[secondIndex].1
                let deltaZ = nodes[firstIndex].2 - nodes[secondIndex].2
                let distance = (deltaX * deltaX + deltaY * deltaY + deltaZ * deltaZ).squareRoot()
                if distance >= edgeThreshold { continue }
                let (startX, startY, startZ) = projector.project(nodes[firstIndex].0, nodes[firstIndex].1, nodes[firstIndex].2)
                let (endX, endY, endZ) = projector.project(nodes[secondIndex].0, nodes[secondIndex].1, nodes[secondIndex].2)
                let depth = ((startZ + endZ) / 2 + 1) / 2
                lines.append(ThinkingOrbLine(
                    startX: startX,
                    startY: startY,
                    endX: endX,
                    endY: endY,
                    inkValue: 0.42,
                    alpha: (1 - distance / edgeThreshold) * (0.3 + 0.55 * depth),
                    width: max(0.6, (options["lineW"] ?? 0.8) * dotRadiusScale)
                ))
            }
        }

        for nodeIndex in 0..<nodeCount {
            let (projectedX, projectedY, z) = projector.project(nodes[nodeIndex].0, nodes[nodeIndex].1, nodes[nodeIndex].2)
            let depth = (z + 1) / 2
            let pulse = 1 + 0.25 * sin(time * 1.4 + Double(nodeIndex) * 2.7)
            dots.append(ThinkingOrbDot(
                x: projectedX,
                y: projectedY,
                z: z,
                radius: (nodeRadius + nodeRadiusDepth * depth) * pulse * dotRadiusScale,
                inkValue: 0.55 - 0.45 * depth
            ))
        }

        // signals: bright packets running between paired nodes
        let signalCount = Int(options["signals"] ?? 5)
        for signalIndex in 0..<signalCount {
            let signal = Double(signalIndex)
            let segment = (time * 0.55 + signal * 7.31).rounded(.down)
            let fromNode = Int((hashValue(segment, signal * 3.1 + 1.7) * Double(nodeCount)).rounded(.down))
            let toNode = Int((hashValue(segment, signal * 5.7 + 4.2) * Double(nodeCount)).rounded(.down))
            if fromNode == toNode { continue }
            let travelFraction = fractionalPart(time * 0.55 + signal * 7.31)
            let x = linearInterpolation(nodes[fromNode].0, nodes[toNode].0, travelFraction)
            let y = linearInterpolation(nodes[fromNode].1, nodes[toNode].1, travelFraction)
            let z = linearInterpolation(nodes[fromNode].2, nodes[toNode].2, travelFraction)
            let length = max(1e-6, (x * x + y * y + z * z).squareRoot())
            let (projectedX, projectedY, projectedZ) = projector.project(x / length, y / length, z / length)
            let depth = (projectedZ + 1) / 2
            dots.append(ThinkingOrbDot(
                x: projectedX,
                y: projectedY,
                z: projectedZ,
                radius: (nodeRadius * 1.5 + nodeRadiusDepth * depth) * dotRadiusScale,
                inkValue: 0.05,
                alpha: 0.5 + 0.5 * depth
            ))
        }

        return finalizedFrame(dots: dots, lines: lines, minimumRadius: options["rMin"])
    }
}
