import SwiftUI

extension FilmCatalog {
    // Local libraries sometimes have just names. Enrich those names with the matching
    // credit, while retaining distinct people with the same name and different IDs.
    var tvCredits: [Credit] {
        func inRole(_ role: String, names: [String]) -> [Credit] {
            let entries = (people ?? []).filter { $0.role == role && $0.name.filmText != nil }
            var used = Set<String>()
            var result: [Credit] = []
            for name in names.compactMap(\.filmText) {
                let credits = entries.filter { $0.name.filmText == name }
                let matches = credits.isEmpty ? [Credit(id: "name:" + name, name: name, role: role,
                                                        image: nil, character: nil)] : credits
                result += matches.filter { used.insert($0.identity).inserted }
            }
            return result + entries.filter { used.insert($0.identity).inserted }
        }
        return inRole("creator", names: directors ?? []) + inRole("actor", names: cast ?? [])
    }
}
