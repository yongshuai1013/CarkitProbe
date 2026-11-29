import Foundation
import MapKit

/// 地圖來源（增補批，對齊 Reloc 1.6.x）：Apple 地圖原生底圖，或
/// Web 墨卡托瓦片（OSM／ArcGIS 街道／Esri 衛星）以 MKTileOverlay
/// 取代底圖內容。瓦片需網路；無網路時瓦片區空白、標註照常。
enum MapSource: String, CaseIterable, Identifiable {
    case apple
    case osm
    case arcgis
    case satellite

    var id: Self { self }

    var title: String {
        switch self {
        case .apple: return "Apple 地圖"
        case .osm: return "OSM"
        case .arcgis: return "ArcGIS"
        case .satellite: return "衛星"
        }
    }

    /// 瓦片 URL 模板（MKTileOverlay 格式：{z}／{x}／{y}）。
    /// Apple 地圖不用瓦片，回 nil。
    var tileURLTemplate: String? {
        switch self {
        case .apple:
            return nil
        case .osm:
            return "https://tile.openstreetmap.org/{z}/{x}/{y}.png"
        case .arcgis:
            return "https://services.arcgisonline.com/ArcGIS/rest/services/World_Street_Map/MapServer/tile/{z}/{y}/{x}"
        case .satellite:
            return "https://services.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}"
        }
    }

    /// 瓦片服務的最大縮放級別。
    var maximumZoomLevel: Int {
        switch self {
        case .osm: return 19
        case .arcgis, .satellite: return 18
        case .apple: return 20
        }
    }
}
