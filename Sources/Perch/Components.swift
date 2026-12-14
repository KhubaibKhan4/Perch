import SwiftUI
import IOKit.ps

/// The notch outline: square top edge with small outward "ears", rounded bottom corners.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let tr = min(topRadius, rect.width / 4)
        let br = min(bottomRadius, (rect.width - tr * 2) / 2, rect.height - tr)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.minX + tr, y: rect.minY + tr), control: CGPoint(x: rect.minX + tr, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + tr, y: rect.maxY - br))
        p.addQuadCurve(to: CGPoint(x: rect.minX + tr + br, y: rect.maxY), control: CGPoint(x: rect.minX + tr, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - tr - br, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - tr, y: rect.maxY - br), control: CGPoint(x: rect.maxX - tr, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY + tr))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.maxX - tr, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

enum Theme {
    static let surface = Color.white.opacity(0.07)
    static let surfaceHover = Color.white.opacity(0.13)
    static let stroke = Color.white.opacity(0.08)
    static let secondary = Color.white.opacity(0.55)
    static let tertiary = Color.white.opacity(0.35)
    static let accentColor = Color(red: 0.7, green: 0.47, blue: 0.95)
    static let accent = LinearGradient(colors: [Color(red: 0.55, green: 0.45, blue: 1), Color(red: 0.95, green: 0.45, blue: 0.7)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
    static let spring = Animation.spring(response: 0.35, dampingFraction: 0.78)
}

/// The row that shares the notch's height: content on the left and right, the camera gap in the middle.
struct TopStrip<Leading: View, Trailing: View>: View {
    @EnvironmentObject var model: NotchModel
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) { leading }
            Spacer(minLength: model.hasPhysicalNotch ? model.notchSize.width + 24 : 24)
            HStack(spacing: 8) { trailing }
        }
        .padding(.horizontal, 30)
        .frame(height: max(model.notchSize.height, 30) + 6)
    }
}

/// App icon with a generated fallback (gradient + initial) until the real icon arrives.
struct AppIconView: View {
    @EnvironmentObject var icons: IconLoader
    let name: String
    let image: NSImage?
    var size: CGFloat = 48
    var tint: Color? = nil
    /// Mac app icons already have their own shape and padding, so draw them as they are.
    var isMacIcon = false

    var body: some View {
        if isMacIcon, let image {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size * 1.2, height: size * 1.2)
                .frame(width: size, height: size)
        } else {
            tile
        }
    }

    private var tile: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
        return ZStack {
            if let image {
                shape.fill(Color.white)
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            } else {
                shape.fill(LinearGradient(colors: [baseColor, baseColor.opacity(0.65)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                Text(String(name.prefix(1)).uppercased())
                    .font(.system(size: size * 0.44, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
    }

    private var baseColor: Color {
        if let tint { return tint }
        let hue = Double(abs(name.hashValue % 360)) / 360
        return Color(hue: hue, saturation: 0.55, brightness: 0.8)
    }
}

struct CircleButton: View {
    let symbol: String
    var help: String = ""
    var size: CGFloat = 26
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(.white.opacity(hovering ? 1 : 0.8))
                .frame(width: size, height: size)
                .background(Circle().fill(hovering ? Theme.surfaceHover : Theme.surface))
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
    }
}

/// Small scale-up and highlight when the pointer is over a control.
struct HoverLift: ViewModifier {
    @State private var hovering = false
    func body(content: Content) -> some View {
        content
            .scaleEffect(hovering ? 1.07 : 1)
            .brightness(hovering ? 0.05 : 0)
            .onHover { h in withAnimation(Theme.spring) { hovering = h } }
    }
}

extension View {
    func hoverLift() -> some View { modifier(HoverLift()) }
}

struct DarkField: View {
    let placeholder: String
    @Binding var text: String
    var onSubmit: () -> Void = {}

    var body: some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Color.white.opacity(0.35)))
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.stroke))
            .onSubmit(onSubmit)
    }
}

struct PillButton: View {
    let title: String
    var symbol: String? = nil
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .bold)) }
                Text(title).font(.system(size: 12.5, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background {
                if prominent { Capsule().fill(Theme.accent) } else { Capsule().fill(Theme.surface) }
            }
        }
        .buttonStyle(.plain)
        .hoverLift()
    }
}

/// Battery level from IOKit (nil on desktop Macs).
struct BatteryInfo {
    let percent: Int
    let charging: Bool
    /// Connected to a charger (even when full and not actively charging).
    let onAC: Bool

    static func read() -> BatteryInfo? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  let cap = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0
            else { continue }
            let charging = (d[kIOPSIsChargingKey] as? Bool) ?? false
            let onAC = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            return BatteryInfo(percent: Int(Double(cap) / Double(max) * 100), charging: charging, onAC: onAC)
        }
        return nil
    }

    var symbol: String {
        if charging { return "battery.100percent.bolt" }
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}
