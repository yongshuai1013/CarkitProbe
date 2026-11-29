import CoreLocation
import SwiftUI

/// 清單 3 搜尋：國內（MapKit）／全球（OSM 經 Worker）雙模式。
///
/// 全球模式的結果是 WGS-84，套用前換成 App 內 GCJ-02；境外地名的
/// 中文搜尋在 wloc 靠 iOS 18 的 Translation 框架先譯成英文——
/// iOS 15 無此設施，屬缺格：全球模式請直接輸入英文或拼音（介面與
/// 支援範圍頁皆有明示，不假裝）。
struct SearchPlacesView: View {
    let center: CLLocationCoordinate2D
    var onApply: (LocationTarget) -> Void
    @Environment(\.presentationMode) private var presentationMode

    private enum Mode: String, CaseIterable {
        case local = "國內"
        case global = "全球"
    }

    private struct RowItem: Identifiable {
        let id = UUID()
        let name: String
        let detail: String
        let coordinate: CLLocationCoordinate2D
        let isGlobal: Bool
    }

    @State private var mode: Mode = .local
    @State private var query = ""
    @State private var results: [RowItem] = []
    @State private var status = "輸入關鍵字後按搜尋。"
    @State private var isSearching = false

    var body: some View {
        Form {
            Section {
                Picker("搜尋範圍", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { value in
                        Text(value.rawValue).tag(value)
                    }
                }
                .pickerStyle(.segmented)
                HStack {
                    TextField("搜尋地點", text: $query)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    Button("搜尋") { runSearch() }
                        .disabled(isSearching || query.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if mode == .global {
                    Text("全球模式經 Worker 搜尋 OpenStreetMap。中文地名請改用英文或拼音（中文翻譯需 iOS 18，15 為缺格）。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Section(header: Text("結果")) {
                if isSearching {
                    HStack {
                        ProgressView()
                        Text("搜尋中…")
                    }
                }
                if results.isEmpty {
                    Text(status)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                ForEach(results) { item in
                    Button {
                        apply(item)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name)
                            if !item.detail.isEmpty {
                                Text(item.detail)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                            }
                            Text(String(format: "%.6f, %.6f", item.coordinate.latitude, item.coordinate.longitude))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .navigationTitle("搜尋地點")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func apply(_ item: RowItem) {
        let target: LocationTarget
        if item.isGlobal {
            target = PlaceTargetConversion.targetFromWGS84(
                name: item.name,
                subtitle: item.detail,
                latitude: item.coordinate.latitude,
                longitude: item.coordinate.longitude
            )
        } else {
            target = LocationTarget(
                name: item.name,
                subtitle: item.detail,
                latitude: item.coordinate.latitude,
                longitude: item.coordinate.longitude
            )
        }
        onApply(target)
        presentationMode.wrappedValue.dismiss()
    }

    private func runSearch() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearching = true
        results = []
        switch mode {
        case .local:
            LocalPlaceSearch.search(trimmed, near: center) { result in
                DispatchQueue.main.async {
                    isSearching = false
                    switch result {
                    case .success(let places):
                        results = places.map {
                            RowItem(name: $0.name, detail: $0.detail, coordinate: $0.coordinate, isGlobal: false)
                        }
                        status = places.isEmpty ? "沒有找到結果。" : ""
                    case .failure(let error):
                        status = "搜尋失敗：\(error.localizedDescription)"
                    }
                }
            }
        case .global:
            Task {
                do {
                    let places = try await GlobalPlaceSearch.search(trimmed)
                    await MainActor.run {
                        isSearching = false
                        results = places.map {
                            RowItem(name: $0.name, detail: $0.detail, coordinate: $0.coordinate, isGlobal: true)
                        }
                        status = places.isEmpty ? "沒有找到結果。" : ""
                    }
                } catch {
                    await MainActor.run {
                        isSearching = false
                        status = "全球搜尋失敗：\(error.localizedDescription)"
                    }
                }
            }
        }
    }
}
