import SwiftUI

struct ExportIndicator: View {
    let phase: VideoEditorModel.SavePhase

    var body: some View {
        Group {
            if case .encoding(let percent) = phase {
                VStack(spacing: 12) {
                    ZStack {
                        Circle().stroke(.white.opacity(0.16), lineWidth: 5)
                        Circle()
                            .trim(from: 0, to: Double(percent) / 100)
                            .stroke(.white, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text("\(percent)%")
                            .font(.system(size: 19, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                    }
                    .frame(width: 68, height: 68)
                    Text("Exporting…")
                }
                .accessibilityRepresentation {
                    ProgressView("Exporting", value: Double(percent), total: 100)
                }
            } else {
                ProgressView(phase == .preparing ? "Preparing…" : "Finalizing…")
                    .controlSize(.large)
            }
        }
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(.white)
        .tint(.white)
        .environment(\.colorScheme, .dark)
        .frame(width: 152, height: 144)
        .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.15))
        }
    }
}
