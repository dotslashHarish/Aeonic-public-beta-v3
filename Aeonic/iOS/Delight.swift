#if os(iOS)
import SwiftUI
import UIKit

// The touches that make Aeonic feel alive: swiping between months, budget rings, the cash
// keypad and confetti. Confetti is only for rare moments, so everyday screens stay calm.

// MARK: Swiping between months

/// Swiping a whole page sideways to change month. Leaves up-and-down scrolling, rows that scroll sideways
/// themselves and the field you're typing in alone.
struct MonthSwipe: UIGestureRecognizerRepresentable {
    var onMove: (CGFloat) -> Void
    var onEnd: (Int) -> Void        // -1 the month before, 1 the month after, 0 stay

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer, let page = pan.view else { return false }
            let v = pan.velocity(in: page)
            guard abs(v.x) > abs(v.y) * 1.5 else { return false }
            var view = page.hitTest(pan.location(in: page), with: nil)
            while let v = view, v !== page {
                if let s = v as? UIScrollView, s.contentSize.width > s.bounds.width + 1 { return false }
                if v is UITextField && v.isFirstResponder { return false }
                view = v.superview
            }
            return true
        }
    }
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let g = UIPanGestureRecognizer()
        g.maximumNumberOfTouches = 1
        g.delegate = context.coordinator
        return g
    }
    func handleUIGestureRecognizerAction(_ g: UIPanGestureRecognizer, context: Context) {
        let x = g.translation(in: g.view).x
        switch g.state {
        case .began, .changed: onMove(x)
        case .ended:
            let aim = x + g.velocity(in: g.view).x * 0.15      // a quick flick counts too
            onEnd(abs(aim) > 80 && aim * x > 0 ? (x > 0 ? -1 : 1) : 0)
        case .cancelled, .failed: onEnd(0)
        default: break
        }
    }
}

// MARK: Cash keypad

/// A big amount whose digits roll as you type.
struct BigAmount: View {
    let amount: String
    let caption: String
    var body: some View {
        VStack(spacing: 6) {
            Text(caption).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("€").font(.system(size: 34, weight: .semibold, design: .rounded)).foregroundStyle(.secondary)
                Text(amount.isEmpty ? "0" : amount)
                    .font(.system(size: 60, weight: .bold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(amount.isEmpty ? .tertiary : .primary)
                    .contentTransition(.numericText())
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            .animation(Motion.quick, value: amount)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Amount: \(amount.isEmpty ? "0" : amount) euros")
    }
}

/// Number keys for cash amounts. Keys that wouldn't make a valid amount give a small warning buzz.
struct AmountKeypad: View {
    @Binding var amount: String
    @State private var taps = 0
    @State private var refused = 0
    private let keys = ["1", "2", "3", "4", "5", "6", "7", "8", "9", ".", "0", "⌫"]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            ForEach(keys, id: \.self) { k in
                Button { press(k) } label: {
                    Group {
                        if k == "⌫" { Image(systemName: "delete.left").font(.title3.weight(.medium)) }
                        else { Text(k).font(.system(size: 26, weight: .medium, design: .rounded)) }
                    }
                    .frame(maxWidth: .infinity).frame(height: 50)
                    .background(Theme.cardRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.press)
                .accessibilityLabel(k == "⌫" ? "Delete" : (k == "." ? "Decimal point" : k))
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: taps)
        .sensoryFeedback(.warning, trigger: refused)
    }

    private func press(_ k: String) {
        guard let next = Self.next(amount, k) else { refused += 1; return }
        taps += 1
        amount = next
    }

    /// The amount after pressing a key, or nil if that key doesn't fit (at most 5 digits and 2 decimals).
    static func next(_ a: String, _ k: String) -> String? {
        if k == "⌫" { return a.isEmpty ? nil : String(a.dropLast()) }
        if k == "." { return a.contains(".") ? nil : (a.isEmpty ? "0." : a + ".") }
        if let dot = a.firstIndex(of: ".") { return a.distance(from: dot, to: a.endIndex) > 2 ? nil : a + k }
        if a == "0" { return k == "0" ? nil : k }
        return a.count >= 5 ? nil : a + k
    }
}

// MARK: Budget rings

/// Part of a circle from the top, clockwise. Only the fraction animates.
struct RingArc: Shape {
    var fraction: Double
    var inset: CGFloat
    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }
    func path(in r: CGRect) -> Path {
        var p = Path()
        let f = min(1, max(0, fraction))
        guard f > 0.001 else { return p }
        p.addArc(center: CGPoint(x: r.midX, y: r.midY), radius: min(r.width, r.height) / 2 - inset,
                 startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * f), clockwise: false)
        return p
    }
}

/// One ring per kind of spending, closing as the budget is used. Red once it's over.
struct BudgetRings: View {
    struct Ring: Identifiable { let id: String; let used: Double; let budget: Double; let color: Color
        var fraction: Double { budget > 0 ? used / budget : (used > 0 ? 1 : 0) }
        var over: Bool { used > budget + 0.004 }
        var tint: Color { over ? Theme.bad : color }
        var percent: String? { budget > 0 ? "\(Int((used / budget * 100).rounded()))%" : nil }        // nothing to compare with without a budget
        var spoken: String { (percent.map { "\(id): \($0) of budget used" } ?? "\(id): no budget set") + (over ? ", over budget" : "") }
    }
    /// "Needs 78%", with a small warning sign once it's over: the colour isn't the only thing that says so.
    struct Legend: View {
        let ring: Ring
        var body: some View {
            HStack(spacing: 5) {
                Circle().fill(ring.tint).frame(width: 9, height: 9)
                Text(ring.id).foregroundStyle(.secondary)
                if let p = ring.percent { Text(p).monospacedDigit().foregroundStyle(ring.over ? Theme.bad : .primary) }
                if ring.over { Image(systemName: "exclamationmark.triangle.fill").imageScale(.small).foregroundStyle(Theme.bad) }
            }
            .font(.caption.weight(.medium)).lineLimit(1).fixedSize()
            .accessibilityElement(children: .ignore).accessibilityLabel(ring.spoken)
        }
    }
    let rings: [Ring]
    var size: CGFloat = 104
    var width: CGFloat = 13
    @State private var shown = 0.0

    var body: some View {
        ZStack {
            ForEach(Array(rings.enumerated()), id: \.element.id) { i, r in
                let inset = CGFloat(i) * (width + 4) + width / 2
                Circle().inset(by: inset).stroke(r.tint.opacity(0.18), lineWidth: width)
                RingArc(fraction: r.fraction * shown, inset: inset)
                    .stroke(r.tint, style: StrokeStyle(lineWidth: width, lineCap: .round))
                // Over budget the ring is full either way, so it gets a mark at the top.
                if r.over { Image(systemName: "exclamationmark").font(.system(size: width * 0.68, weight: .black)).foregroundStyle(Theme.card).offset(y: inset - size / 2) }
            }
        }
        .frame(width: size, height: size)
        .onReveal { withReveal(.spring(response: 0.75, dampingFraction: 0.72).delay(0.1)) { shown = 1 } } reset: { shown = 0 }
        .accessibilityElement()
        .accessibilityLabel(rings.map(\.spoken).joined(separator: ", "))
    }
}

// MARK: Confetti

/// A short burst of confetti each time `trigger` changes. Nothing moves if Reduce Motion is on.
struct Confetti: View {
    let trigger: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start: Date?
    private static let colors = [Theme.accent, Theme.sky, Theme.orange, Theme.pink, Theme.amber, Theme.violet]
    private static let length = 2.8

    var body: some View {
        ZStack {
            if let start {
                TimelineView(.animation) { tl in
                    Canvas { ctx, size in draw(&ctx, size, tl.date.timeIntervalSince(start)) }
                }
                .ignoresSafeArea()
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .sensoryFeedback(.success, trigger: trigger)
        .onChange(of: trigger) { _, _ in if !reduceMotion && !CalmAnimations.never { start = Date() } }
        .task(id: start) {
            guard start != nil else { return }
            try? await Task.sleep(for: .seconds(Self.length))
            if !Task.isCancelled { start = nil }
        }
    }

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize, _ t: Double) {
        func rnd(_ i: Int, _ k: Double) -> Double { let v = sin(Double(i) * 12.9898 + k * 78.233) * 43758.5453; return v - v.rounded(.down) }
        for i in 0..<110 {
            let angle = -Double.pi / 2 + (rnd(i, 1) - 0.5) * 2.0
            let speed = size.height * (0.55 + rnd(i, 2) * 0.75)
            let drag = (1 - exp(-2.2 * t)) / 2.2     // shoots up fast, then floats
            let x = size.width / 2 + cos(angle) * speed * drag + sin(t * 3 + rnd(i, 3) * 6) * 10
            let y = size.height * 0.62 + sin(angle) * speed * drag + 190 * t * t
            var c = ctx
            c.opacity = max(0, min(1, (Self.length - 0.3 - t) / 0.7))
            c.translateBy(x: x, y: y)
            c.rotate(by: .radians(rnd(i, 4) * 6 + t * (rnd(i, 5) - 0.5) * 12))
            c.scaleBy(x: 1, y: cos(t * (5 + rnd(i, 6) * 6)))   // tumbles
            c.fill(Path(roundedRect: CGRect(x: -4, y: -6, width: 8, height: 12), cornerRadius: 2), with: .color(Self.colors[i % Self.colors.count]))
        }
    }
}
#endif
