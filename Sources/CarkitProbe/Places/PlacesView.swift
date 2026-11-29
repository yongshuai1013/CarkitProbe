import CoreLocation
import SwiftUI

/// 清單 3 總入口頁：天氣角標／卡、搜尋、分享連結解析、收藏與歷史、收藏地球。
struct PlacesView: View {
    @ObservedObject var store: PlaceStore
    @StateObject private var weather = WeatherViewModel()
    let anchor: CLLocationCoordinate2D
    let currentSimulated: LocationTarget?
    var onApply: (LocationTarget) -> Void

    @AppStorage("weather.enabled") private var weatherEnabled = true
    @State private var showingWeatherCard = false
    @State private var linkText = ""
    @State private var linkStatus = ""
    @State private var isParsingLink = false

    var body: some View {
        List {
            if weatherEnabled {
                Section(header: Text("天氣")) {
                    HStack {
                        Text(weather.placeName ?? "目前位置")
                        Spacer()
                        WeatherBadgeView(model: weather) {
                            showingWeatherCard = true
                        }
                    }
                    Button("查看天氣卡") { showingWeatherCard = true }
                }
            }

            Section(header: Text("找地點")) {
                NavigationLink("搜尋地點（國內／全球）") {
                    SearchPlacesView(center: anchor, onApply: onApply)
                }
                NavigationLink("收藏與歷史") {
                    SavedPlacesView(store: store, onApply: onApply)
                        .navigationTitle("收藏與歷史")
                        .navigationBarTitleDisplayMode(.inline)
                }
                NavigationLink("收藏地球") {
                    GlobeView(
                        favourites: store.favourites,
                        currentSimulated: currentSimulated,
                        onSelect: onApply
                    )
                }
            }

            Section(header: Text("分享連結解析")) {
                TextField("貼上蘋果地圖／高德分享連結或整段文字", text: $linkText)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                Button {
                    parseLink()
                } label: {
                    HStack {
                        if isParsingLink { ProgressView() }
                        Text("解析並套用")
                    }
                }
                .disabled(isParsingLink || linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if !linkStatus.isEmpty {
                    Text(linkStatus)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                Text("支援蘋果地圖與高德（含短鏈）；連結加 datum=wgs84 可指定座標系。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("地點")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if weatherEnabled {
                weather.updateAnchor(anchor)
            }
        }
        .sheet(isPresented: $showingWeatherCard) {
            WeatherCardView(model: weather)
        }
    }

    private func parseLink() {
        let text = linkText
        isParsingLink = true
        linkStatus = ""
        Task {
            let hit = await MapLinkParser.parse(text)
            await MainActor.run {
                isParsingLink = false
                guard let hit else {
                    linkStatus = "無法從這段內容識別座標。支持蘋果地圖與高德的分享連結，或直接給出「緯度,經度」。"
                    return
                }
                let target = PlaceTargetConversion.target(
                    name: hit.name ?? "連結地點",
                    subtitle: "分享連結解析",
                    latitude: hit.latitude,
                    longitude: hit.longitude,
                    datum: hit.datum
                )
                linkStatus = "已解析：\(target.name)"
                onApply(target)
            }
        }
    }
}
