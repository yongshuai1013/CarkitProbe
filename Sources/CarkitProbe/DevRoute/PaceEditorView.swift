import SwiftUI

/// 自由配速面板（增補批，對齊 Reloc 1.6.x）：步行／跑步按配速
/// （秒／公里）調整——步進 5 秒的滑桿＋－／＋、精確到 1 秒的
/// 分／秒步進、常用配速一鍵切換、km/h 直接輸入。模擬前與模擬中
/// 都可由速度膠囊開啟；調整即時寫入模擬速度（自訂檔），不中斷
/// 進行中的模擬。騎行／駕車無配速概念，面板給速度滑桿＋km/h 輸入。
struct PaceEditorView: View {
    @ObservedObject var path: PathSimulationController
    @Environment(\.presentationMode) private var presentationMode

    @State private var paceSeconds: Double = 330
    @State private var kmhText: String = ""

    private var mode: MovementMode { path.mode }
    private var usesPace: Bool { mode == .walking || mode == .running }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("目前")) {
                    HStack {
                        Text("速度")
                        Spacer()
                        Text(String(format: "%.1f km/h", path.speed.kilometresPerHour))
                            .foregroundColor(.secondary)
                    }
                    if usesPace {
                        HStack {
                            Text("配速")
                            Spacer()
                            Text(PaceFormat.text(secondsPerKilometre: currentPace))
                                .foregroundColor(.secondary)
                        }
                    }
                    Text("調整即時生效，進行中的模擬不中斷。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                if usesPace {
                    paceSection
                    minuteSecondSection
                    commonPaceSection
                } else {
                    speedSection
                }
                kmhInputSection
            }
            .navigationTitle("自由配速")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { presentationMode.wrappedValue.dismiss() }
                }
            }
            .onAppear { syncFromSpeed() }
        }
    }

    private var currentPace: Double {
        PaceFormat.secondsPerKilometre(forMetresPerSecond: path.speed.metresPerSecond)
    }

    private func syncFromSpeed() {
        paceSeconds = min(
            PaceFormat.paceRange(for: mode).upperBound,
            max(PaceFormat.paceRange(for: mode).lowerBound, currentPace)
        )
        kmhText = String(format: "%.1f", path.speed.kilometresPerHour)
    }

    private func applyPace(_ seconds: Double) {
        let range = PaceFormat.paceRange(for: mode)
        paceSeconds = min(range.upperBound, max(range.lowerBound, seconds))
        let mps = PaceFormat.metresPerSecond(forSecondsPerKilometre: paceSeconds)
        path.speed = MovementMode.customSpeed(kmh: mps * 3.6)
        kmhText = String(format: "%.1f", path.speed.kilometresPerHour)
    }

    private func applyKmh(_ kmh: Double) {
        let range = mode.customSpeedRange
        let clamped = min(range.upperBound, max(range.lowerBound, kmh))
        path.speed = MovementMode.customSpeed(kmh: clamped)
        if usesPace { syncFromSpeed() }
    }

    private var paceSection: some View {
        Section(header: Text("配速滑桿（步進 5 秒／公里）")) {
            HStack {
                Button {
                    applyPace(paceSeconds - 5)
                } label: {
                    Image(systemName: "minus.circle")
                        .font(.title3)
                }
                .buttonStyle(.borderless)
                Slider(
                    value: Binding(
                        get: { paceSeconds },
                        set: { applyPace($0) }
                    ),
                    in: PaceFormat.paceRange(for: mode),
                    step: 5
                )
                Button {
                    applyPace(paceSeconds + 5)
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.title3)
                }
                .buttonStyle(.borderless)
            }
            Text("左側 − 配速減 5 秒（更快），右側 ＋ 配速加 5 秒（更慢）。目前 \(PaceFormat.text(secondsPerKilometre: paceSeconds))")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private var minuteSecondSection: some View {
        Section(header: Text("分／秒微調（精確到 1 秒）")) {
            Stepper(value: minuteBinding, in: 0...59) {
                Text("分：\(Int(paceSeconds) / 60)")
            }
            Stepper(value: secondBinding, in: 0...59) {
                Text("秒：\(Int(paceSeconds) % 60)")
            }
        }
    }

    private var minuteBinding: Binding<Int> {
        Binding(
            get: { Int(paceSeconds) / 60 },
            set: { newMinute in
                applyPace(Double(newMinute * 60 + Int(paceSeconds) % 60))
            }
        )
    }

    private var secondBinding: Binding<Int> {
        Binding(
            get: { Int(paceSeconds) % 60 },
            set: { newSecond in
                applyPace(Double((Int(paceSeconds) / 60) * 60 + newSecond))
            }
        )
    }

    private var commonPaceSection: some View {
        Section(header: Text("常用配速")) {
            ForEach(PaceFormat.commonPaces(for: mode), id: \.self) { pace in
                Button {
                    applyPace(pace)
                } label: {
                    HStack {
                        Text(PaceFormat.text(secondsPerKilometre: pace))
                        Spacer()
                        Text(String(format: "%.1f km/h", PaceFormat.metresPerSecond(forSecondsPerKilometre: pace) * 3.6))
                            .foregroundColor(.secondary)
                        if abs(paceSeconds - pace) < 0.6 {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        }
    }

    private var speedSection: some View {
        Section(header: Text("速度滑桿")) {
            HStack {
                Text("自訂")
                Slider(
                    value: Binding(
                        get: { path.speed.kilometresPerHour },
                        set: { applyKmh($0) }
                    ),
                    in: mode.customSpeedRange,
                    step: mode.customSpeedStep
                )
                Text(String(format: "%.1f km/h", path.speed.kilometresPerHour))
                    .font(.footnote)
                    .frame(width: 76, alignment: .trailing)
            }
        }
    }

    private var kmhInputSection: some View {
        Section(header: Text("直接輸入 km/h")) {
            HStack {
                TextField("km/h", text: $kmhText)
                    .keyboardType(.decimalPad)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                Button("套用") {
                    if let value = Double(kmhText) {
                        applyKmh(value)
                    }
                }
            }
            Text("範圍 \(String(format: "%.0f", mode.customSpeedRange.lowerBound))–\(String(format: "%.0f", mode.customSpeedRange.upperBound)) km/h（\(mode.title)），超出自動夾回。")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }
}
