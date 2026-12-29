import SwiftUI

/// The shelf is ordered newest first. Clockwise advances the year, but moves
/// forward in the current result order for all other sorts.
enum TVLibraryDialTarget: Equatable {
    case year(Int), position(Int)

    static func year(of film: CompanionFilm) -> Int? {
        guard let text = film.released, text.count == 4, let year = Int(text),
              (1000...9999).contains(year) else { return nil }
        return year
    }

    func moved(by delta: Int, in items: [TVListFilm], preceding: Bool, following: Bool) -> Self {
        switch self {
        case .position(let index):
            return .position(max(0, min(index + delta, following ? Int.max : items.count - 1)))
        case .year(let year):
            let upper = preceding ? 9999 : items.lazy.compactMap { Self.year(of: $0.film) }.first ?? year
            let lower = following ? 1000 : items.reversed().lazy.compactMap { Self.year(of: $0.film) }.first ?? year
            return .year(max(lower, min(upper, year + delta)))
        }
    }

    /// A missing year snaps to the nearest work. The numeric cursor continues
    /// counting calendar years so a complete turn always spans a decade.
    func closest(in items: [TVListFilm]) -> Int? {
        switch self {
        case .position(let index):
            return items.indices.contains(index) ? index : nil
        case .year(let target):
            return Self.closestYear(target, count: items.count) { items[$0].film }?.index
        }
    }

    static func closestYear(_ year: Int, count: Int, film: (Int) -> CompanionFilm) -> (index: Int, year: Int)? {
        var match: (index: Int, year: Int)?
        for index in 0..<count {
            guard let value = Self.year(of: film(index)) else { continue }
            if let match, abs(match.year - year) <= abs(value - year) { continue }
            match = (index, value)
            if year == value { break }
        }
        return match
    }
}

/// Locate a distant year without downloading the intervening pages. The
/// cache belongs to one query and is discarded on refresh or filter changes.
@MainActor
final class TVLibraryYearPages {
    struct Match {
        let number: Int
        let response: CompanionPage
        let index: Int
        let year: Int
    }

    private var cache = [Int: CompanionPage]()

    func find(_ year: Int, in pages: ClosedRange<Int>,
              fetch: (Int) async throws -> CompanionPage) async throws -> Match? {
        var lower = pages.lowerBound
        var upper = pages.upperBound
        var best: Match?
        while lower <= upper {
            try Task.checkCancellation()
            let number = lower + (upper - lower) / 2
            let page: CompanionPage
            if let saved = cache[number] {
                page = saved
            } else {
                page = try await fetch(number)
                try Task.checkCancellation()
                if cache.count >= 16 { cache.removeAll(keepingCapacity: true) }
                cache[number] = page
            }
            guard let candidate = TVLibraryDialTarget.closestYear(year, count: page.items.count,
                                                                   film: { page.items[$0] }) else {
                // Undated items sort after the known years.
                upper = number - 1
                continue
            }
            if abs(candidate.year - year) < (best.map { abs($0.year - year) } ?? Int.max) {
                best = Match(number: number, response: page, index: candidate.index, year: candidate.year)
            }
            if candidate.year == year { break }
            if candidate.year > year { lower = number + 1 }
            else { upper = number - 1 }
        }
        return best
    }
}

struct TVLibraryDialIndicator: View {
    let target: TVLibraryDialTarget
    let waiting: Bool

    private var ticks: (count: Int, selected: Int) {
        switch target {
        case .year(let year): (10, year % 10)
        case .position(let index): (7, index % 7)
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            if waiting {
                CinemaLoading("正在定位片库", iconOnly: true)
            } else {
                Image(systemName: "dial.medium")
            }
            switch target {
            case .year(let year): Text(String(year))
            case .position(let index): Text("第 \(index + 1) 部")
            }
        }
        .font(.system(size: 28, weight: .semibold)).monospacedDigit()
        .foregroundStyle(Cinema.accent).lineLimit(1)
        .padding(.bottom, 10)
        .overlay(alignment: .bottom) {
            let marks = ticks
            HStack(spacing: 4) {
                ForEach(0..<marks.count, id: \.self) { number in
                    Capsule().fill(number == marks.selected ? Cinema.accent : Cinema.ink.opacity(0.35))
                        .frame(height: number == marks.selected ? 7 : 4)
                }
            }
            .accessibilityHidden(true)
        }
        .accessibilityIdentifier("library.dial")
    }
}
