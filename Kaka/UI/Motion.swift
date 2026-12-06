import SwiftUI

// MARK: Motion language

/// How Kaka moves: calm springs, and one moving accent, the 青石 thread that marks where
/// screenshots join. It reads the album while finding, sews pages while stitching and ties off
/// each join when the long image appears.
enum Motion {
    /// Cards and pages settling into place.
    static let settle = Animation.spring(duration: 0.55, bounce: 0.16)
    /// Small confirmations: a tick, a check mark.
    static let snap = Animation.spring(duration: 0.4, bounce: 0.3)
    /// The long image wiping in over the stitching strip.
    static let unroll = Animation.easeInOut(duration: 0.8)
    /// A card for screenshots picked just now shows its result once they have flown in.
    static let arrivalHold = 0.8
}

/// Where `t` is between `start` and `end`, clamped to 0...1.
private func ramp(_ t: Double, _ start: Double, _ end: Double) -> Double {
    min(1, max(0, (t - start) / (end - start)))
}

private func easeOut(_ x: Double) -> Double { 1 - pow(1 - x, 3) }

private func easeInOut(_ x: Double) -> Double { x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2 }

/// 0 → 1 with one small overshoot, like a spring with a little bounce.
private func springy(_ x: Double) -> Double { x >= 1 ? 1 : 1 - exp(-6 * x) * cos(9 * x) }

/// 1 → 0 in two shrinking swings: a page sliding past its place and back before it settles.
private func wobble(_ x: Double) -> Double { (1 - x) * exp(-2.5 * x) * cos(3 * .pi * x) }

private func mix(_ a: CGFloat, _ b: CGFloat, _ x: Double) -> CGFloat { a + (b - a) * CGFloat(x) }

private func mix(_ a: CGRect, _ b: CGRect, _ x: Double) -> CGRect {
    CGRect(x: mix(a.minX, b.minX, x), y: mix(a.minY, b.minY, x),
           width: mix(a.width, b.width, x), height: mix(a.height, b.height, x))
}

private extension GraphicsContext {
    /// Scales later drawing by `amount` around `point`.
    mutating func scale(_ amount: CGFloat, around point: CGPoint) {
        translateBy(x: point.x, y: point.y)
        scaleBy(x: amount, y: amount)
        translateBy(x: -point.x, y: -point.y)
    }
}

// MARK: A made-up chat

/// Repeatable pseudo-random numbers, so every illustration draws the same chat each time.
private struct SeededRandom {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 1 }
    mutating func next() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(state >> 11) / Double(UInt64(1) << 53)
    }
}

/// The chat drawn on the illustrated screenshots. Rows sit at fixed positions in one long
/// document, so two pages cut from it line up exactly where they overlap, as real screenshots do.
private struct ChatDocument {
    enum Kind { case incoming, outgoing, picture, time }
    struct Row { let y: CGFloat; let height: CGFloat; let width: CGFloat; let kind: Kind }

    let rows: [Row]
    /// The chat repeats after this many points, so a strip can scroll forever.
    let period: CGFloat
    let scale: CGFloat
    /// Incoming bubbles: a shade off the paper, darker in light mode and lighter in dark mode.
    static let bubble = Color(light: 0xE2E2DC, dark: 0x3B4446)

    init(period: CGFloat, scale: CGFloat, seed: UInt64) {
        var random = SeededRandom(seed)
        var rows: [Row] = []
        var y = 9 * scale
        while true {
            let roll = random.next()
            let kind: Kind = roll < 0.07 ? .time : roll < 0.16 ? .picture : roll < 0.58 ? .incoming : .outgoing
            let lines = random.next() < 0.35 ? 2.0 : 1.0
            let height: CGFloat = switch kind {
            case .time: 5
            case .picture: 44
            case .incoming, .outgoing: lines == 2 ? 24 : 14
            }
            let row = Row(y: y, height: height * scale, width: 0.34 + 0.4 * random.next(), kind: kind)
            guard row.y + row.height + 9 * scale <= period else { break }
            rows.append(row)
            y += row.height + (kind == .time ? 9 : 7) * scale
        }
        self.rows = rows
        self.period = period
        self.scale = scale
    }

    /// Draws the rows between document positions `top` and `bottom` into a page column at `x`;
    /// a row at document position `y` lands at `y + shift`.
    func draw(in context: inout GraphicsContext, top: CGFloat, bottom: CGFloat, shift: CGFloat,
              x: CGFloat, width: CGFloat) {
        guard bottom > top else { return }
        let inset = 8 * scale, avatar = 7 * scale, radius = 5 * scale
        let lane = width - inset * 2 - avatar - 4 * scale
        var lap = (top / period).rounded(.down)
        while lap * period < bottom {
            for row in rows {
                let position = lap * period + row.y
                guard position + row.height >= top, position <= bottom else { continue }
                let y = position + shift
                switch row.kind {
                case .time:
                    let pill = CGRect(x: x + (width - 24 * scale) / 2, y: y, width: 24 * scale, height: row.height)
                    context.fill(Path(roundedRect: pill, cornerRadius: row.height / 2), with: .color(Theme.tertiaryInk.opacity(0.4)))
                case .incoming, .picture:
                    context.fill(Path(ellipseIn: CGRect(x: x + inset, y: y, width: avatar, height: avatar)),
                                 with: .color(Theme.tertiaryInk.opacity(0.45)))
                    let bubble = CGRect(x: x + inset + avatar + 4 * scale, y: y,
                                        width: lane * (row.kind == .picture ? 0.62 : row.width), height: row.height)
                    let shape = Path(roundedRect: bubble, cornerRadius: radius, style: .continuous)
                    context.fill(shape, with: .color(Self.bubble))
                    if row.kind == .picture { drawPicture(in: context, clippedTo: shape, rect: bubble) }
                case .outgoing:
                    let bubbleWidth = lane * row.width
                    let bubble = CGRect(x: x + width - inset - bubbleWidth, y: y, width: bubbleWidth, height: row.height)
                    context.fill(Path(roundedRect: bubble, cornerRadius: radius, style: .continuous),
                                 with: .color(Theme.seam.opacity(0.24)))
                }
            }
            lap += 1
        }
    }

    /// A tiny landscape: sun and two hills.
    private func drawPicture(in context: GraphicsContext, clippedTo shape: Path, rect: CGRect) {
        var picture = context
        picture.clip(to: shape)
        let w = rect.width, h = rect.height
        picture.fill(Path(ellipseIn: CGRect(x: rect.minX + w * 0.64, y: rect.minY + h * 0.18, width: h * 0.24, height: h * 0.24)),
                     with: .color(Theme.raised.opacity(0.9)))
        picture.fill(Path(ellipseIn: CGRect(x: rect.minX - w * 0.2, y: rect.minY + h * 0.55, width: w * 0.9, height: h)),
                     with: .color(Theme.secondaryInk.opacity(0.14)))
        picture.fill(Path(ellipseIn: CGRect(x: rect.minX + w * 0.35, y: rect.minY + h * 0.66, width: w * 0.9, height: h)),
                     with: .color(Theme.secondaryInk.opacity(0.22)))
    }
}

// MARK: Finding

/// Looking for screenshots: a 青石 ring reads the album tile by tile and marks the screenshots
/// taken one after another; they lift out and join into one long strip, stitched with thread.
struct FindingIllustration: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            let time = reduceMotion ? 2.6 : timeline.date.timeIntervalSince(start)
            Canvas { context, size in
                FindingScene(time: time, size: size).draw(in: &context)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct FindingScene {
    static let cycle = 3.6
    /// The screenshots taken in a row, by tile.
    static let run = [5, 6, 7]
    static let document = ChatDocument(period: 3 * 74, scale: 0.62, seed: 5)

    let time: Double
    let size: CGSize
    private let tile: CGFloat = 52
    private let gap: CGFloat = 6
    private let slip = CGSize(width: 64, height: 74)

    private func tileRect(_ index: Int) -> CGRect {
        let x = (size.width - tile * 4 - gap * 3) / 2, y = (size.height - tile * 3 - gap * 2) / 2
        return CGRect(x: x + CGFloat(index % 4) * (tile + gap), y: y + CGFloat(index / 4) * (tile + gap),
                      width: tile, height: tile)
    }

    private func slipRect(_ position: Int, spacing: CGFloat) -> CGRect {
        let top = (size.height - slip.height * 3 - spacing * 2) / 2
        return CGRect(x: (size.width - slip.width) / 2, y: top + CGFloat(position) * (slip.height + spacing),
                      width: slip.width, height: slip.height)
    }

    /// When the reading ring reaches a tile.
    private func arrival(_ index: Int) -> Double { 0.12 + Double(index) * 0.068 }

    func draw(in context: inout GraphicsContext) {
        let t = time.truncatingRemainder(dividingBy: Self.cycle)
        let reset = easeInOut(ramp(t, 2.95, 3.45))
        let stepBack = easeInOut(ramp(t, 1.1, 1.55)) * (1 - reset)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)

        // The rest of the album steps back while the screenshots are pulled out of it.
        var album = context
        album.opacity = 1 - 0.72 * stepBack
        album.scale(1 - 0.05 * stepBack, around: center)
        for index in 0..<12 where !Self.run.contains(index) { drawPhoto(index, in: &album) }
        if reset > 0 {
            // The loop starts over: the screenshots are back in the album, unmarked.
            var returning = album
            returning.opacity = album.opacity * reset
            for (position, index) in Self.run.enumerated() {
                drawScreenshot(position, rect: tileRect(index), radius: 8, shadow: 0, in: &returning)
            }
        }
        drawRing(t, in: &context)
        drawRun(t, reset: reset, in: &context)
    }

    private func drawRing(_ t: Double, in context: inout GraphicsContext) {
        let visible = ramp(t, 0.06, 0.16) * (1 - ramp(t, 0.94, 1.08))
        guard visible > 0 else { return }
        let hop = 0.068
        let u = (t - arrival(0)) / hop
        let index = min(11, max(0, Int(u.rounded(.down))))
        let move = index == 0 ? 1 : easeOut(min(1, max(0, (u - Double(index)) / 0.65)))
        let rect = mix(tileRect(max(0, index - 1)), tileRect(index), move).insetBy(dx: -3.5, dy: -3.5)
        let ring = Path(roundedRect: rect, cornerRadius: 11, style: .continuous)
        context.fill(ring, with: .color(Theme.seam.opacity(0.08 * visible)))
        context.stroke(ring, with: .color(Theme.seam.opacity(visible)), lineWidth: 2)
    }

    private func drawRun(_ t: Double, reset: Double, in context: inout GraphicsContext) {
        let join = springy(ramp(t, 1.85, 2.3))
        let drift = -1.5 * sin(.pi * ramp(t, 2.3, 3.1))
        var group = context
        group.opacity = 1 - reset
        group.scale(1 - 0.04 * reset, around: CGPoint(x: size.width / 2, y: size.height / 2))

        for (position, index) in Self.run.enumerated() {
            let marked = ramp(t, arrival(index) + 0.045, arrival(index) + 0.3)
            let lift = easeInOut(ramp(t, 1.15 + 0.07 * Double(position), 1.75 + 0.07 * Double(position)))
            var rect = mix(tileRect(index), mix(slipRect(position, spacing: 10), slipRect(position, spacing: 0), join), lift)
            rect.origin.y += drift * lift
            let bump = 1 + 0.08 * sin(.pi * ramp(t, arrival(index) + 0.045, arrival(index) + 0.27)) * (1 - lift)
            var screenshot = group
            screenshot.scale(bump, around: CGPoint(x: rect.midX, y: rect.midY))
            drawScreenshot(position, rect: rect, radius: mix(8, 4, lift),
                           joinedAbove: position > 0 ? join : 0, joinedBelow: position < 2 ? join : 0,
                           shadow: 0.14 * lift, in: &screenshot)

            // Recognised: a 青石 outline and a check badge, gone once it leaves the album.
            let badge = marked * (1 - lift)
            guard badge > 0 else { continue }
            screenshot.stroke(Path(roundedRect: rect, cornerRadius: 8, style: .continuous),
                              with: .color(Theme.seam.opacity(badge)), lineWidth: 1.8)
            let pop = springy(marked), radius = 7.5 * pop
            let dot = CGPoint(x: rect.maxX - 3, y: rect.minY + 3)
            screenshot.fill(Path(ellipseIn: CGRect(x: dot.x - radius, y: dot.y - radius, width: radius * 2, height: radius * 2)),
                            with: .color(Theme.seam.opacity(1 - lift)))
            var check = Path()
            check.move(to: CGPoint(x: dot.x - 3 * pop, y: dot.y))
            check.addLine(to: CGPoint(x: dot.x - 0.8 * pop, y: dot.y + 2.2 * pop))
            check.addLine(to: CGPoint(x: dot.x + 3.2 * pop, y: dot.y - 2.3 * pop))
            screenshot.stroke(check, with: .color(.white.opacity(1 - lift)),
                              style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }

        // Joined: thread across each join, then a hairline around the whole strip.
        let thread = easeOut(ramp(t, 2.0, 2.4))
        guard thread > 0 else { return }
        for position in 1..<3 {
            let y = slipRect(position, spacing: 0).minY + drift
            let x = slipRect(position, spacing: 0).minX - 5
            var line = Path()
            line.move(to: CGPoint(x: x, y: y))
            line.addLine(to: CGPoint(x: x + (slip.width + 10) * thread, y: y))
            group.stroke(line, with: .color(Theme.seam),
                         style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [4, 3]))
        }
    }

    /// One illustrated screenshot. Corners square off as it joins the one above or below.
    private func drawScreenshot(_ position: Int, rect: CGRect, radius: CGFloat, joinedAbove: Double = 0,
                                joinedBelow: Double = 0, shadow: Double, in context: inout GraphicsContext) {
        let top = radius * (1 - min(1, max(0, joinedAbove)))
        let bottom = radius * (1 - min(1, max(0, joinedBelow)))
        let shape = Path(roundedRect: rect, cornerRadii: RectangleCornerRadii(topLeading: top, bottomLeading: bottom,
                                                                              bottomTrailing: bottom, topTrailing: top),
                         style: .continuous)
        if shadow > 0 {
            context.drawLayer { layer in
                layer.addFilter(.shadow(color: .black.opacity(shadow), radius: 8, y: 4))
                layer.fill(shape, with: .color(Theme.raised))
            }
        } else {
            context.fill(shape, with: .color(Theme.raised))
        }
        var content = context
        content.clip(to: shape)
        let documentTop = CGFloat(position) * slip.height
        Self.document.draw(in: &content, top: documentTop, bottom: documentTop + rect.height,
                           shift: rect.minY - documentTop, x: rect.minX, width: rect.width)
        context.stroke(shape, with: .color(Theme.hairline), lineWidth: 1)
    }

    /// Photos that are not screenshots: a few landscapes and portraits in muted washes.
    private func drawPhoto(_ index: Int, in context: inout GraphicsContext) {
        let rect = tileRect(index)
        let shape = Path(roundedRect: rect, cornerRadius: 8, style: .continuous)
        context.fill(shape, with: .color(Theme.sunken))
        var photo = context
        photo.clip(to: shape)
        let washes: [Color?] = [Theme.seam, Theme.warning, Theme.success, nil]
        if let wash = washes[index % 4] { photo.fill(shape, with: .color(wash.opacity(0.14))) }
        let w = rect.width, h = rect.height
        if index % 3 == 1 {
            let figure = Theme.secondaryInk.opacity(0.2)
            photo.fill(Path(ellipseIn: CGRect(x: rect.midX - w * 0.15, y: rect.minY + h * 0.24, width: w * 0.3, height: w * 0.3)),
                       with: .color(figure))
            photo.fill(Path(ellipseIn: CGRect(x: rect.midX - w * 0.36, y: rect.minY + h * 0.62, width: w * 0.72, height: h * 0.62)),
                       with: .color(figure))
        } else {
            let sun = index % 2 == 0 ? 0.62 : 0.18
            photo.fill(Path(ellipseIn: CGRect(x: rect.minX + w * sun, y: rect.minY + h * 0.18, width: w * 0.2, height: w * 0.2)),
                       with: .color(Theme.raised.opacity(0.9)))
            photo.fill(Path(ellipseIn: CGRect(x: rect.minX - w * 0.3, y: rect.minY + h * 0.56, width: w, height: h * 0.8)),
                       with: .color(Theme.secondaryInk.opacity(0.13)))
            photo.fill(Path(ellipseIn: CGRect(x: rect.minX + w * 0.28, y: rect.minY + h * 0.66, width: w, height: h * 0.7)),
                       with: .color(Theme.secondaryInk.opacity(0.2)))
        }
        context.stroke(shape, with: .color(Theme.hairline), lineWidth: 1)
    }
}

// MARK: Stitching

/// Stitching in progress: a strip of paper grows downward. Each new page drifts in translucent,
/// wobbles until its lines sit exactly on the lines beneath, locks, and the 青石 thread is drawn
/// across the join before it pulls back into a tick at the edge.
struct StitchingStrip: View {
    var isActive = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now

    var body: some View {
        let moving = isActive && !reduceMotion
        TimelineView(.animation(paused: !moving)) { timeline in
            let time = moving ? timeline.date.timeIntervalSince(start) : (isActive ? 1.34 : 0)
            Canvas { context, size in
                StripScene(time: time, size: size).draw(in: &context)
            }
        }
        .frame(width: 210, height: 250)
        .mask {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.16),
                                   .init(color: .black, location: 0.82), .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .onChange(of: isActive) { _, active in if active { start = .now } }
        .accessibilityHidden(true)
    }
}

private struct StripScene {
    static let cycle = 1.8
    /// Pages before the chat repeats; the document period is this many page steps.
    static let laps = 6
    static let document = ChatDocument(period: CGFloat(laps) * 224, scale: 1, seed: 11)

    let time: Double
    let size: CGSize
    private let width: CGFloat = 150
    /// One screenshot, and the part it shares with the next one.
    private let page: CGFloat = 320
    private let overlap: CGFloat = 96
    private var step: CGFloat { page - overlap }

    func draw(in context: inout GraphicsContext) {
        let lap = Int((time / Self.cycle).rounded(.down))
        let t = time - Double(lap) * Self.cycle
        let k = CGFloat(lap % Self.laps)
        let x = (size.width - width) / 2
        // Window position = document position - scroll. At rest the strip ends at 60% height.
        let scroll = (k + CGFloat(easeInOut(ramp(t, 1.15, 1.7)))) * step + page - size.height * 0.6
        let incoming = (k + 1) * step
        let locked = t >= 1.06
        let end = (locked ? incoming + page : k * step + page) - scroll
        let overlapTop = incoming - scroll, overlapBottom = k * step + page - scroll

        // The strip so far, running up out of view.
        let strip = CGRect(x: x, y: -30, width: width, height: max(0, end + 30))
        context.drawLayer { layer in
            layer.addFilter(.shadow(color: .black.opacity(0.1), radius: 10, y: 5))
            layer.fill(Path(strip), with: .color(Theme.raised))
        }
        var paper = context
        paper.clip(to: Path(strip))
        Self.document.draw(in: &paper, top: scroll - 30, bottom: scroll + end, shift: -scroll, x: x, width: width)
        context.stroke(Path(strip), with: .color(Theme.hairline), lineWidth: 1)

        drawSeams(t, k: k, locked: locked, scroll: scroll, x: x, in: &context)
        if !locked { drawIncoming(t, documentTop: incoming, lockedTop: overlapTop, x: x, in: &context) }

        // The overlap glows once as the page locks.
        let wash = 0.16 * ramp(t, 0.96, 1.03) * (1 - ramp(t, 1.06, 1.5))
        if wash > 0 {
            context.fill(Path(CGRect(x: x, y: overlapTop, width: width, height: overlapBottom - overlapTop)),
                         with: .color(Theme.seam.opacity(wash)))
        }

        // Reading the overlap: a scan line runs down it while the new page looks for its place.
        let scan = ramp(t, 0.45, 0.97)
        if scan > 0, scan < 1 {
            let y = mix(overlapTop, overlapBottom, easeInOut(scan))
            let strength = sin(.pi * scan)
            let glow = CGRect(x: x, y: y - 22, width: width, height: 22)
            context.fill(Path(glow), with: .linearGradient(
                Gradient(colors: [Theme.seam.opacity(0), Theme.seam.opacity(0.2 * strength)]),
                startPoint: CGPoint(x: 0, y: glow.minY), endPoint: CGPoint(x: 0, y: glow.maxY)))
            context.fill(Path(CGRect(x: x - 4, y: y - 0.75, width: width + 8, height: 1.5)),
                         with: .color(Theme.seam.opacity(0.9 * strength)))
        }
    }

    /// The page being matched: translucent, a little tilted, outlined in 青石 until it locks.
    private func drawIncoming(_ t: Double, documentTop: CGFloat, lockedTop: CGFloat, x: CGFloat,
                              in context: inout GraphicsContext) {
        let arriving = easeOut(ramp(t, 0, 0.42))
        let offset = t < 0.42 ? mix(size.height * 0.55, 24, arriving) : 24 * wobble(ramp(t, 0.42, 0.98))
        let lock = ramp(t, 0.98, 1.06)
        let rect = CGRect(x: x, y: lockedTop + offset, width: width, height: page)
        let shape = Path(roundedRect: rect, cornerRadius: 10 * (1 - lock), style: .continuous)
        let appear = easeOut(ramp(t, 0, 0.3))

        var incoming = context
        incoming.translateBy(x: rect.midX, y: rect.midY)
        incoming.rotate(by: .degrees(2.4 * (1 - easeOut(ramp(t, 0, 0.9)))))
        let lift = 1 + 0.025 * (1 - easeOut(ramp(t, 0.3, 0.98)))
        incoming.scaleBy(x: lift, y: lift)
        incoming.translateBy(x: -rect.midX, y: -rect.midY)
        incoming.drawLayer { layer in
            layer.opacity = 0.55 * appear + 0.45 * lock
            layer.fill(shape, with: .color(Theme.raised))
            var content = layer
            content.clip(to: shape)
            Self.document.draw(in: &content, top: documentTop, bottom: documentTop + page,
                               shift: rect.minY - documentTop, x: x, width: width)
        }
        incoming.stroke(shape, with: .color(Theme.seam.opacity(0.85 * appear * (1 - lock))), lineWidth: 1.2)
    }

    /// Each join: a dashed thread runs across, fades, and leaves a 青石 tick at the strip's edge.
    private func drawSeams(_ t: Double, k: CGFloat, locked: Bool, scroll: CGFloat, x: CGFloat,
                           in context: inout GraphicsContext) {
        let newest = Int(k) + (locked ? 1 : 0)
        let first = Int(((scroll - 20 - overlap / 2) / step).rounded(.down))
        let last = min(newest, Int(((scroll + size.height + 20 - overlap / 2) / step).rounded(.up)))
        guard first <= last else { return }
        for join in first...last {
            let y = CGFloat(join) * step + overlap / 2 - scroll
            let isNewest = locked && join == newest
            let grow = isNewest ? springy(ramp(t, 1.06, 1.4)) : 1
            context.fill(Path(roundedRect: CGRect(x: x + 4, y: y - 7 * grow, width: 3, height: 14 * grow), cornerRadius: 1.5),
                         with: .color(Theme.seam))
            guard isNewest else { continue }
            let thread = easeOut(ramp(t, 0.98, 1.3))
            var line = Path()
            line.move(to: CGPoint(x: x, y: y))
            line.addLine(to: CGPoint(x: x + width * thread, y: y))
            context.stroke(line, with: .color(Theme.seam.opacity(1 - ramp(t, 1.35, 1.72))),
                           style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [5, 3.5]))
        }
    }
}

/// Determinate progress drawn as stitches: a dashed track that fills with 青石 from the left,
/// led by a small needle dot.
struct ThreadProgress: View {
    let fraction: Double
    var width: CGFloat = 150

    var body: some View {
        let stitches = StrokeStyle(lineWidth: 2.2, lineCap: .round, dash: [5, 4.5])
        let filled = width * min(1, max(0, fraction))
        ZStack(alignment: .leading) {
            ThreadLine().stroke(Theme.tertiaryInk.opacity(0.45), style: stitches)
            ThreadLine().stroke(Theme.seam, style: stitches)
                .mask(alignment: .leading) { Rectangle().frame(width: filled) }
            Circle()
                .fill(Theme.seam)
                .frame(width: 7, height: 7)
                .offset(x: filled - 3.5)
                .opacity(fraction > 0 && fraction < 1 ? 1 : 0)
        }
        .frame(width: width, height: 8)
        .animation(.smooth(duration: 0.4), value: fraction)
        .accessibilityRepresentation { ProgressView(value: fraction) }
    }
}

/// A horizontal line through the middle of its frame.
nonisolated struct ThreadLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + 1, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX - 1, y: rect.midY))
        return path
    }
}

// MARK: Long image

/// Removal of the stitching view: it wipes away from the top, uncovering the long image that is
/// already in place beneath it, so the result unrolls downward.
struct UnrollAway: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content.mask {
            GeometryReader { proxy in
                let edge: CGFloat = 120
                VStack(spacing: 0) {
                    Color.clear.frame(height: proxy.size.height)
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: edge)
                    Color.black.frame(height: proxy.size.height)
                }
                .offset(y: phase.isIdentity ? -(proxy.size.height + edge) : 0)
            }
        }
    }
}

/// Where two screenshots join: a short 青石 tick at the card's edge. Right after stitching, a
/// dashed thread first runs across the join, then fades and leaves the tick behind.
struct SeamMark: View {
    let animated: Bool
    let delay: Double
    @State private var thread: CGFloat = 0
    @State private var fade = 0.0
    @State private var tick: CGFloat

    init(animated: Bool = false, delay: Double = 0) {
        self.animated = animated
        self.delay = delay
        _tick = State(initialValue: animated ? 0 : 1)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            if animated {
                ThreadLine()
                    .trim(from: 0, to: thread)
                    .stroke(Theme.seam, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [5, 4]))
                    .opacity(1 - fade)
                    .frame(height: 2)
            }
            Capsule()
                .fill(Theme.seam)
                .frame(width: 4, height: 18)
                .scaleEffect(x: 1, y: tick)
                .padding(.leading, 3)
        }
        // Pinned to the leading edge even when only the tick is drawn.
        .frame(maxWidth: .infinity, minHeight: 18, maxHeight: 18, alignment: .leading)
        .onAppear {
            guard animated else { return }
            withAnimation(.easeOut(duration: 0.45).delay(delay)) { thread = 1 }
            withAnimation(Motion.snap.delay(delay + 0.28)) { tick = 1 }
            withAnimation(.easeIn(duration: 0.4).delay(delay + 0.62)) { fade = 1 }
        }
    }
}

// MARK: Saving

/// A check mark drawn as one stroke, so it can write itself in.
nonisolated struct CheckShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.55))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.37, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
    }
}

/// An arc that runs around the inside of a round button while it works.
struct BusyRing: View {
    @State private var start = Date.now

    var body: some View {
        TimelineView(.animation) { timeline in
            let turns = timeline.date.timeIntervalSince(start) / 1.1
            Circle()
                .trim(from: 0, to: 0.26 + 0.08 * sin(turns * 2 * .pi))
                .stroke(Theme.onAccent.opacity(0.9), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(turns * 360))
        }
        .accessibilityHidden(true)
    }
}

/// One ring spreading out from a button, for a finished save.
nonisolated struct RippleValue: Sendable {
    var scale: CGFloat = 1
    var opacity: Double = 0
}

// MARK: Picked screenshots arriving

/// Screenshots just chosen in the picker, flying from the + button into their new card.
struct PageArrival: Identifiable, Equatable {
    let id = UUID()
    let count: Int
    let from: CGPoint
    let to: CGPoint

    /// When the first page lands, and when the last one has.
    var firstLanding: Double { FlightScene.delay + FlightScene.flight }
    var duration: Double { firstLanding + Double(count - 1) * FlightScene.stagger }
}

struct FlyingPages: View {
    let arrival: PageArrival
    @State private var start = Date.now

    var body: some View {
        TimelineView(.animation) { timeline in
            let time = timeline.date.timeIntervalSince(start)
            Canvas { context, _ in
                FlightScene(arrival: arrival, time: time).draw(in: &context)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct FlightScene {
    /// Lets the picker sheet start moving out of the way first.
    static let delay = 0.16
    static let stagger = 0.06
    static let flight = 0.52
    static let document = ChatDocument(period: 4 * 64, scale: 0.55, seed: 3)

    let arrival: PageArrival
    let time: Double

    func draw(in context: inout GraphicsContext) {
        let size = CGSize(width: 44, height: 64)
        for index in (0..<arrival.count).reversed() {
            let u = ramp(time - Self.delay - Double(index) * Self.stagger, 0, Self.flight)
            guard u > 0, u < 1 else { continue }
            let e = easeInOut(u)
            // A curve that drops from the button first, then swings into the card.
            let from = arrival.from, to = arrival.to
            let control = CGPoint(x: from.x + 6, y: to.y - 30)
            let a = (1 - e) * (1 - e), b = 2 * (1 - e) * e, c = e * e
            let point = CGPoint(x: a * from.x + b * control.x + c * to.x, y: a * from.y + b * control.y + c * to.y)
            let scale = mix(0.3, 1, easeOut(ramp(u, 0, 0.45))) * (1 - 0.18 * ramp(u, 0.78, 1))
            let settle = index.isMultiple(of: 2) ? -3.0 : 3.5
            let angle = mix(-16, CGFloat(settle), easeOut(u))

            var page = context
            page.opacity = ramp(u, 0, 0.12) * (1 - ramp(u, 0.84, 1))
            page.translateBy(x: point.x, y: point.y)
            page.rotate(by: .degrees(Double(angle)))
            page.scaleBy(x: scale, y: scale)
            let rect = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
            let shape = Path(roundedRect: rect, cornerRadius: 7, style: .continuous)
            page.drawLayer { layer in
                layer.addFilter(.shadow(color: .black.opacity(0.16), radius: 8, y: 4))
                layer.fill(shape, with: .color(Theme.raised))
            }
            var content = page
            content.clip(to: shape)
            let top = CGFloat(index) * size.height
            Self.document.draw(in: &content, top: top, bottom: top + size.height, shift: rect.minY - top,
                               x: rect.minX, width: rect.width)
            page.stroke(shape, with: .color(Theme.hairline), lineWidth: 1)
        }
    }
}
