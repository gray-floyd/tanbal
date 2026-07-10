import SwiftUI

/// Apple-style battery pill with the percentage inside — same design as the
/// web frontend's Battery.tsx (green, red at <=20%, bolt while charging).
struct BatteryView: View {
    @State private var percent: Int?
    @State private var charging = false

    private let timer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 4) {
            if let percent {
                if charging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(Color(red: 0.20, green: 0.78, blue: 0.35))
                }
                ZStack {
                    HStack(spacing: 1) {
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(.white.opacity(0.5), lineWidth: 1.2)
                            .frame(width: 34, height: 15)
                            .overlay(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(percent <= 20
                                          ? Color(red: 1.0, green: 0.23, blue: 0.19)
                                          : Color(red: 0.20, green: 0.78, blue: 0.35))
                                    .frame(width: max(3, 30 * CGFloat(percent) / 100), height: 11)
                                    .padding(.leading, 2)
                            }
                        // battery cap
                        RoundedRectangle(cornerRadius: 1)
                            .fill(.white.opacity(0.5))
                            .frame(width: 2, height: 6)
                    }
                    Text("\(percent)")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.white)
                        .offset(x: -1)
                }
            }
        }
        .task { await poll() }
        .onReceive(timer) { _ in Task { await poll() } }
    }

    private func poll() async {
        await Config.waitResolved()
        var req = Config.request("battery")
        req.timeoutInterval = 8
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pct = json["percent"] as? Int else {
            percent = nil
            return
        }
        percent = min(100, max(0, pct))
        charging = json["charging"] as? Bool ?? false
    }
}
