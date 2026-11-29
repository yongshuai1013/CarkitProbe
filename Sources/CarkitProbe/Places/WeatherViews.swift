import SwiftUI

/// 清單 3 天氣角標：雲圖示＋氣溫，點開天氣卡（照 wloc WeatherViews 形精簡）。
struct WeatherBadgeView: View {
    @ObservedObject var model: WeatherViewModel
    var onTap: () -> Void

    var body: some View {
        if let snapshot = model.snapshot {
            Button(action: onTap) {
                HStack(spacing: 4) {
                    Image(systemName: snapshot.condition.symbol)
                    Text("\(Int(snapshot.temperature.rounded()))°")
                        .fontWeight(.semibold)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color(.secondarySystemBackground)))
            }
            .buttonStyle(.plain)
        } else if model.isLoading {
            ProgressView()
        }
    }
}

/// 天氣卡：城市、大號氣溫、最高最低、逐小時（含降水概率）、日出日落，
/// 底部署名 Open-Meteo（CC BY 4.0）。
struct WeatherCardView: View {
    @ObservedObject var model: WeatherViewModel
    @Environment(\.presentationMode) private var presentationMode

    var body: some View {
        NavigationView {
            List {
                if let snapshot = model.snapshot {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(model.placeName ?? "目前位置")
                                .font(.headline)
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: snapshot.condition.symbol)
                                    .font(.system(size: 40))
                                VStack(alignment: .leading) {
                                    Text("\(Int(snapshot.temperature.rounded()))°")
                                        .font(.system(size: 40, weight: .semibold))
                                    Text(snapshot.condition.label)
                                        .foregroundColor(.secondary)
                                }
                            }
                            if let high = snapshot.todayHigh, let low = snapshot.todayLow {
                                Text("最高 \(Int(high.rounded()))° · 最低 \(Int(low.rounded()))°")
                                    .font(.footnote)
                                    .foregroundColor(.secondary)
                            }
                            if model.lastRefreshFailed {
                                Text("最近一次刷新失敗，顯示的是上次的資料。")
                                    .font(.caption)
                                    .foregroundColor(.orange)
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    if !snapshot.hourly.isEmpty {
                        Section(header: Text("逐小時")) {
                            HStack(alignment: .top) {
                                ForEach(Array(snapshot.hourly.enumerated()), id: \.offset) { _, slot in
                                    VStack(spacing: 4) {
                                        Text(hourText(slot.time))
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                        Image(systemName: slot.condition.symbol)
                                        Text(slot.temperature.map { "\(Int($0.rounded()))°" } ?? "—")
                                            .font(.caption)
                                            .fontWeight(.semibold)
                                        Text(slot.precipitationProbability.map { "\(Int($0.rounded()))%" } ?? " ")
                                            .font(.caption2)
                                            .foregroundColor(.blue)
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    if snapshot.sunrise != nil || snapshot.sunset != nil {
                        Section(header: Text("日出日落")) {
                            if let sunrise = snapshot.sunrise {
                                HStack {
                                    Text("日出")
                                    Spacer()
                                    Text(timeText(sunrise)).foregroundColor(.secondary)
                                }
                            }
                            if let sunset = snapshot.sunset {
                                HStack {
                                    Text("日落")
                                    Spacer()
                                    Text(timeText(sunset)).foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                } else {
                    Section {
                        Text(model.isLoading ? "正在取得天氣…" : "尚無天氣資料（先選一個地點或等待定位）。")
                            .foregroundColor(.secondary)
                    }
                }

                Section {
                    Text("天氣資料：Open-Meteo（CC BY 4.0）")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("天氣")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { presentationMode.wrappedValue.dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func hourText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH"
        return formatter.string(from: date) + "時"
    }

    private func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}
