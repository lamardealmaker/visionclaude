import SwiftUI

/// Native controls keep press, focus and pointer behavior when paired with
/// external input. Labels name actions; the header reports actual media state.
struct LiveControls: View {
    let phase: LivePhase
    let configured: Bool
    let microphone: Bool
    let camera: Bool
    let videoAvailable: Bool
    let needsRetry: Bool
    let source: String
    let start: () -> Void
    let toggleMic: () -> Void
    let toggleVideo: () -> Void
    let end: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    private var primaryLabel: String {
        if !configured { return "Set up live voice" }
        return needsRetry ? "Try again" : "Start voice"
    }

    var body: some View {
        VStack(spacing: 12) {
            switch phase {
            case .idle:
                Text(configured ? "Provider usage charges may apply." : "Connect a broker in Settings to start.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button(action: start) {
                    Label(primaryLabel, systemImage: configured ? "mic.fill" : "gearshape.fill")
                        .font(.headline)
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(.anthropicOrange)
                .hoverEffect(.highlight)
            case .connecting, .ending:
                HStack(spacing: 12) {
                    ProgressView().tint(.white)
                    Text(phase == .ending ? "Ending call" : "Connecting")
                    Spacer()
                    Button("Cancel", action: end)
                        .frame(minHeight: 44)
                        .disabled(phase == .ending)
                }.tint(.anthropicOrange)
            case .active:
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 8))
                    : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    control(microphone ? "Mute" : "Unmute", icon: microphone ? "mic.fill" : "mic.slash.fill",
                            action: toggleMic)
                    control(camera ? "Stop video" : "Share video", icon: camera ? "video.slash.fill" : "video.fill",
                            action: toggleVideo)
                        .disabled(!videoAvailable)
                        .accessibilityHint(videoAvailable ? source : "The provider accepted only audio")
                    control("End", icon: "phone.down.fill", destructive: true, action: end)
                }
            }
        }
        .padding(12)
        .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .foregroundStyle(.white)
    }

    private func control(_ title: String, icon: String, destructive: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.title3)
                Text(title).font(.footnote.weight(.semibold)).multilineTextAlignment(.center)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 54)
        }
        .buttonStyle(.borderedProminent)
        .tint(destructive ? Color(red: 0.72, green: 0.09, blue: 0.14) : Color(white: 0.21))
        .hoverEffect(.highlight)
    }
}

#if DEBUG
#Preview("Voice controls") {
    ScrollView {
        VStack(spacing: 16) {
            ForEach(0..<7, id: \.self) { index in
                LiveControls(
                    phase: [LivePhase.idle, .idle, .connecting, .active, .active, .ending, .idle][index],
                    configured: index > 0, microphone: index == 3, camera: index == 3,
                    videoAvailable: index != 4, needsRetry: index == 6, source: "iPhone Camera",
                    start: {}, toggleMic: {}, toggleVideo: {}, end: {}
                )
            }
        }.padding()
    }.preferredColorScheme(.dark)
}
#endif
