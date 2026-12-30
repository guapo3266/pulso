import SwiftUI

// The band, with what is going on with it on its screen
struct BandDrawing: View {
    enum Face: Equatable {
        case battery(Int?)
        case searching
        case progress(Double?)
        case confirm        // it is waiting for a tap on its own screen
        case away           // left to Huawei Health
        case ringing
        case problem
    }

    let face: Face
    var height: CGFloat = 250

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var size: CGSize { CGSize(width: height * 0.36, height: height * 0.62) }

    var body: some View {
        ZStack {
            strap
            RoundedRectangle(cornerRadius: size.width * 0.32, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.42), Color(white: 0.2), Color(white: 0.34)], startPoint: .leading, endPoint: .trailing))
                .frame(width: size.width, height: size.height)
            RoundedRectangle(cornerRadius: size.width * 0.28, style: .continuous)
                .fill(.black)
                .overlay { screen.padding(size.width * 0.12) }
                .frame(width: size.width * 0.92, height: size.height * 0.955)
        }
        .frame(height: height)
        .compositingGroup()
        .opacity(face == .away ? 0.45 : 1)
        .animation(.smooth, value: face)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var strap: some View {
        RoundedRectangle(cornerRadius: size.width * 0.2, style: .continuous)
            .fill(LinearGradient(colors: [Color(white: 0.3), Color(white: 0.24), Color(white: 0.3)], startPoint: .leading, endPoint: .trailing))
            .frame(width: size.width * 0.8, height: height)
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.16),
                                       .init(color: .black, location: 0.84), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
            }
    }

    @ViewBuilder private var screen: some View {
        switch face {
        case .battery(let level?):
            ring(Double(level) / 100, color: level <= 15 ? .red : .green) {
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text("\(level)")
                        .font(.system(size: height * 0.09, weight: .semibold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText(value: Double(level)))
                    Text("%")
                        .font(.system(size: height * 0.05, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                }
                .fixedSize()
            }
        case .battery(nil):
            symbol("checkmark")
        case .searching:
            symbol("dot.radiowaves.left.and.right")
                .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !reduceMotion)
        case .progress(let fraction?):
            // The band goes quiet while it gets a file ready: the arrows go on turning
            ring(fraction, color: .white) {
                symbol("arrow.triangle.2.circlepath", scale: 0.8)
                    .symbolEffect(.rotate, options: .repeating, isActive: !reduceMotion)
            }
        case .progress(nil):
            ProgressView().controlSize(.large)
        case .confirm:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: height * 0.2))
                .foregroundStyle(.white, .green)
                .symbolEffect(.pulse.wholeSymbol, options: .repeating, isActive: !reduceMotion)
        case .away:
            symbol("arrow.up.forward")
        case .ringing:
            symbol("bell.and.waves.left.and.right.fill")
                .symbolEffect(.wiggle, options: .repeating, isActive: !reduceMotion)
        case .problem:
            symbol("exclamationmark")
        }
    }

    private func symbol(_ name: String, scale: CGFloat = 1) -> some View {
        Image(systemName: name)
            .font(.system(size: height * 0.11 * scale, weight: .semibold))
            .foregroundStyle(.white)
    }

    private func ring(_ fraction: Double, color: Color, @ViewBuilder center: () -> some View) -> some View {
        ZStack {
            Circle().stroke(color.opacity(0.25), lineWidth: height * 0.022)
            Circle()
                .trim(from: 0, to: min(1, max(0, fraction)))
                .stroke(color, style: StrokeStyle(lineWidth: height * 0.022, lineCap: .round))
                .rotationEffect(.degrees(-90))
            center()
        }
        .foregroundStyle(.white)
    }

    private var spoken: String {
        switch face {
        case .battery(let level?): String(localized: "Batería, \(level) por ciento")
        case .battery(nil): String(localized: "Conectada")
        case .searching: String(localized: "Buscando la pulsera")
        case .progress(let fraction): fraction.map { String(localized: "Sincronizando, \(Int($0 * 100)) por ciento") } ?? String(localized: "En curso")
        case .confirm: String(localized: "Esperando en la pulsera")
        case .away: String(localized: "Liberada")
        case .ringing: String(localized: "Sonando")
        case .problem: String(localized: "Con un problema")
        }
    }
}

extension BandLink.State {
    func face(battery: Int?, isSyncing: Bool, progress: Double?) -> BandDrawing.Face {
        switch self {
        case .ready: isSyncing ? .progress(progress ?? 0) : .battery(battery)
        case .noBand, .connecting: .searching
        case .pairing(.confirmOnBand): .confirm
        case .pairing: .progress(nil)
        case .released: .away
        case .failed, .bluetoothOff, .bluetoothDenied: .problem
        }
    }
}
