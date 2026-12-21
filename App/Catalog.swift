import Foundation
import SwiftUI

// كتالوجات تُحمَّل عند الطلب من Save Garage (GPL-3.0) — تحليل نصي فقط، لا تنفيذ.
// Based on Save Garage by NotHGM (https://github.com/NotHGM/save-garage)
struct CatalogItem: Identifiable, Hashable {
    let id: String; let kind: String; let list: Int; let who: String
    let slot: String; let category: String; let tags: String; let name: String; let text: String
    var title: String { text.isEmpty ? name : text }
}
struct CarModel: Identifiable, Hashable {
    let id: String; let name: String; let cls: String; let tag: String
}
struct MapPlace: Identifiable, Hashable {
    let id: String; let name: String; let category: String; let x: Double; let y: Double
}

@MainActor
final class CatalogStore: ObservableObject {
    @Published var items: [CatalogItem] = []
    @Published var cars: [CarModel] = []
    @Published var places: [MapPlace] = []
    @Published var loading = false
    @Published var status = "الكتالوجات تُحمَّل عند الطلب (~2.5MB) وتُحفظ محلياً"
    private let pin = "ebad89a7f68daa5a670082b6d8c63e228e199aa1"
    private func url(_ path: String) -> URL {
        URL(string: "https://raw.githubusercontent.com/NotHGM/save-garage/\(pin)/\(path)")!
    }
    private func cached(_ name: String, _ path: String) async throws -> Data {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let file = dir.appendingPathComponent("catalog-\(name)")
        if let data = try? Data(contentsOf: file), data.count > 1000 { return data }
        let (data, response) = try await URLSession.shared.data(from: url(path))
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count > 1000 else {
            throw fail("فشل تحميل \(name)")
        }
        try? data.write(to: file)
        return data
    }
    func load() async {
        guard !loading, items.isEmpty else { return }
        loading = true; defer { loading = false }
        do {
            let itemData = try await cached("itemcatalog.py", "engine/itemcatalog.py")
            items = Self.parseItems(String(decoding: itemData, as: UTF8.self))
            let carData = try await cached("garagedata.py", "engine/garagedata.py")
            cars = Self.parseCars(String(decoding: carData, as: UTF8.self))
            let placeData = try await cached("places.json", "ui/map/places.json")
            places = Self.parsePlaces(placeData)
            status = "حُمّل: \(items.count) عنصر، \(cars.count) سيارة، \(places.count) نقطة خريطة"
        } catch {
            status = "فشل التحميل: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
        }
    }
    static func parseItems(_ text: String) -> [CatalogItem] {
        var out: [CatalogItem] = []
        for line in text.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("{\"id\":") else { continue }
            let jsonText = t.hasSuffix(",") ? String(t.dropLast()) : t
            guard let obj = try? JSONSerialization.jsonObject(with: Data(jsonText.utf8)) as? [String: Any],
                  let id = obj["id"] as? String else { continue }
            out.append(CatalogItem(
                id: id, kind: obj["k"] as? String ?? "",
                list: (obj["l"] as? NSNumber)?.intValue ?? 0,
                who: obj["c"] as? String ?? "", slot: obj["s"] as? String ?? "",
                category: obj["cat"] as? String ?? "", tags: obj["tg"] as? String ?? "",
                name: obj["n"] as? String ?? "", text: obj["t"] as? String ?? ""))
        }
        return out
    }
    static func parseCars(_ text: String) -> [CarModel] {
        var out: [CarModel] = []
        let pattern = #"\('([a-z0-9_]+)',\s*0x[0-9a-f]+,\s*0x[0-9a-f]+,\s*'([^']*)',\s*'([^']*)',\s*'[^']*',\s*'([^']*)'"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return out }
        let ns = text as NSString
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out.append(CarModel(id: ns.substring(with: m.range(at: 1)),
                                name: ns.substring(with: m.range(at: 2)),
                                cls: ns.substring(with: m.range(at: 3)),
                                tag: ns.substring(with: m.range(at: 4))))
        }
        return out
    }
    static func parsePlaces(_ data: Data) -> [MapPlace] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cats = root["cats"] as? [[String: Any]],
              let pts = root["pts"] as? [String: Any] else { return [] }
        var names: [String: String] = [:]
        for cat in cats {
            if let id = cat["id"] as? String { names[id] = cat["name"] as? String ?? id }
        }
        var out: [MapPlace] = []
        for (catID, value) in pts {
            guard let entry = value as? [String: Any],
                  let coords = entry["p"] as? [NSNumber] else { continue }
            let catName = names[catID] ?? catID
            var i = 0
            while i + 2 < coords.count {
                out.append(MapPlace(id: "\(catID)-\(i / 3)", name: "\(catName) #\(i / 3 + 1)",
                                    category: catName,
                                    x: coords[i].doubleValue, y: coords[i + 1].doubleValue))
                i += 3
            }
        }
        return out.sorted { $0.category < $1.category }
    }
}
