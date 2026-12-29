// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
#if os(tvOS)
import TVServices
#endif

/// The groups of programme cards, in the order they start in.
enum ShelfPart: String, Codable, CaseIterable {
    case watching, saved, featured
    var title: String { switch self { case .watching: return "Continue Watching"; case .saved: return "Saved"; case .featured: return "Featured" } }
    var note: String {
        switch self {
        case .watching: return "Part-watched episodes and the next one up"
        case .saved: return "Programmes you have saved"
        case .featured: return "What the channels are promoting"
        }
    }
}

/// How the cards are laid out. The styles follow NuvioTVOS's.
enum ShelfStyle: String, Codable, CaseIterable {
    case posters, big, wide, full
    var title: String {
        switch self {
        case .posters: return "Posters"
        case .big: return "Big card, then posters"
        case .wide: return "Wide cards"
        case .full: return "Full screen"
        }
    }
    /// The shape of the card at a place in the row.
    func shape(at index: Int) -> ShelfShape {
        switch self {
        case .posters: return .poster
        case .big: return index == 0 ? .wide : .poster
        case .wide: return .wide
        case .full: return .screen
        }
    }
}

/// Settings › ATV Top Shelf: which programmes appear, and how. Only the app needs these, so they stay out of the App Group.
struct ShelfChoices: Codable, Equatable {
    static let broadcasters: [ContentProvider] = [.bbc, .itv, .channel4, .channel5, .u]
    static let limits = [5, 10, 15, 20, 25]
    private static let key = "shelfChoices-v1"
    var order = ShelfPart.allCases
    var off: Set<ShelfPart> = []
    /// Broadcasters left out of Featured.
    var excluded: Set<String> = []
    var limit = 15
    var style = ShelfStyle.posters
    /// The episode and time left on Continue Watching's cards.
    var labels = true

    static func load(_ defaults: UserDefaults = .standard) -> ShelfChoices {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(ShelfChoices.self, from: $0) } ?? ShelfChoices()
    }
    func save(_ defaults: UserDefaults = .standard) { defaults.set(try? JSONEncoder().encode(self), forKey: Self.key) }

    func isOn(_ part: ShelfPart) -> Bool { !off.contains(part) }
    /// The last part that is on can't be turned off: with nothing to show, the shelf would only have the live channels.
    func canTurnOff(_ part: ShelfPart) -> Bool { !isOn(part) || off.count < ShelfPart.allCases.count - 1 }
    mutating func set(_ part: ShelfPart, on: Bool) {
        if on { off.remove(part) } else if canTurnOff(part) { off.insert(part) }
    }
    /// One place up (-1) or down (+1).
    func canMove(_ part: ShelfPart, by step: Int) -> Bool { order.firstIndex(of: part).map { order.indices.contains($0 + step) } ?? false }
    mutating func move(_ part: ShelfPart, by step: Int) {
        guard canMove(part, by: step), let index = order.firstIndex(of: part) else { return }
        order.swapAt(index, index + step)
    }
    /// The broadcasters Featured draws on: those chosen that Networks hasn't turned off. If that leaves none,
    /// all that Networks leaves on.
    func channels(hidden: Set<String>) -> [ContentProvider] {
        let shown = Self.broadcasters.filter { !hidden.contains($0.rawValue) }
        let chosen = shown.filter { !excluded.contains($0.rawValue) }
        return chosen.isEmpty ? shown : chosen
    }
    /// The last one chosen stays on.
    mutating func set(_ channel: ContentProvider, on: Bool, hidden: Set<String>) {
        var chosen = Set(channels(hidden: hidden))
        if on { chosen.insert(channel) } else { chosen.remove(channel) }
        guard !chosen.isEmpty else { return }
        // Hidden broadcasters keep their choice for when Networks turns them back on.
        for shown in Self.broadcasters where !hidden.contains(shown.rawValue) {
            if chosen.contains(shown) { excluded.remove(shown.rawValue) } else { excluded.insert(shown.rawValue) }
        }
    }
    /// The parts that are on, in their order, sharing the space.
    func cards(watching: [ShelfEntry], saved: [ShelfEntry], featured: [ShelfEntry], hidden: Set<String>) -> [ShelfEntry] {
        let chosen = Set(channels(hidden: hidden))
        let promoted = featured.filter { chosen.contains(ContentProvider.of($0.id)) }
        let rows = order.filter(isOn).map { part -> [ShelfEntry] in
            switch part {
            case .watching: return watching
            case .saved: return saved
            case .featured: return promoted
            }
        }
        return ShelfEntry.share(rows, limit: limit)
    }
}

extension ShelfChoices {
    /// Choices saved by an earlier version lack the newer ones, and must not be lost for it.
    init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        order = try saved.decodeIfPresent([ShelfPart].self, forKey: .order) ?? order
        off = try saved.decodeIfPresent(Set<ShelfPart>.self, forKey: .off) ?? off
        excluded = try saved.decodeIfPresent(Set<String>.self, forKey: .excluded) ?? excluded
        limit = try saved.decodeIfPresent(Int.self, forKey: .limit) ?? limit
        style = try saved.decodeIfPresent(ShelfStyle.self, forKey: .style) ?? style
        labels = try saved.decodeIfPresent(Bool.self, forKey: .labels) ?? labels
    }
}

/// What a card says about the episode it carries on with, in the short form that fits on it.
enum ShelfLabel {
    private static func number(_ text: String) -> String? {
        guard let range = text.range(of: #"^\s*(series|season)\s+\d+\b"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return String(text[range].drop { !$0.isNumber })
    }
    /// "S2 · E5", or a daily programme's "25 Dec". Nil when the episode has only a name, which would not fit.
    static func episode(_ episode: CatalogueEpisode) -> String? {
        let badge = EpisodeLabel(episode).badge.map { badge -> String in
            if badge.hasPrefix("Episode ") { return "E" + badge.dropFirst(8) }
            // "Fri, 25 Dec 2026" and "25 Dec 2026"
            return badge.replacingOccurrences(of: #"^[A-Za-z]{3},? (?=\d)| \d{4}$"#, with: "", options: .regularExpression)
        }
        guard let badge else { return nil }
        // A date says enough without the series.
        let series = badge.first?.isNumber == true ? nil : number(episode.seriesTitle) ?? number(episode.subtitle)
        return [series.map { "S" + $0 }, badge].compactMap { $0 }.joined(separator: " · ")
    }
    static func left(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes)m left" : minutes % 60 == 0 ? "\(minutes / 60)h left" : "\(minutes / 60)h \(minutes % 60)m left"
    }
    static func text(_ record: WatchRecord) -> String? {
        guard let episode = record.completed ? record.nextEpisode : record.episode else { return nil }
        // A film has no episode, so it says when it was made.
        let what = record.show?.singleEpisode == true ? (record.show?.productionYear ?? episode.programme.productionYear).map(String.init) : self.episode(episode)
        return [what, record.completed ? "Up next" : left(record.remainingMinutes)].compactMap { $0 }.joined(separator: " · ")
    }
}

/// The picture for a programme's card: the broadcaster's own poster, or else a 2:3 cut of a wide picture.
enum ShelfPoster {
    /// What a card's poster can be found from.
    struct Card {
        let id: String, show: CatalogueShow?, plain: URL?
        var shape = ShelfShape.poster
        /// It is about an episode, so that episode's own picture suits a wide card best.
        var resumes = false
        /// What to write on it.
        var label: String? = nil
        /// One programme can need two shapes, after a change of style.
        var key: String { shape == .poster ? id : shape.rawValue + ":" + id }
    }
    /// Pictures for a wide card or the whole screen, best first. A wide card has no other room for the title, so a
    /// picture with it is welcome there; the full-screen layout writes the title itself.
    static func wide(_ card: Card) -> [URL] {
        let bbc = card.plain?.host == "ichef.bbci.co.uk", stillFirst = card.resumes || (bbc && card.shape == .screen)
        let pictures = (stillFirst ? [card.plain, card.show?.image] : [card.show?.image, card.plain]).compactMap { $0 }
        // Each at full size, then at a size the broadcaster is sure to have.
        return pictures.flatMap { [ArtworkSize.screen($0), ArtworkSize.card($0)] }
    }
    /// The broadcaster's 2:3 poster, when its address is known without asking. Channel 4's are square.
    static func proper(_ card: Card) -> URL? {
        switch ContentProvider.of(card.id) {
        case .bbc, .u: return card.show?.portraitImage
        case .itv: return [card.show?.image, card.plain].lazy.compactMap { $0 }.filter { $0.host == "ovp.itv.com" }.compactMap(cut).first
        case .channel5: return card.show?.portraitImage ?? URL(string: "https://api-images.channel5.com/otis/images/show/\(card.id.dropFirst(3))/400x600.jpg")
        case .channel4: return nil
        }
    }
    /// Pictures of other shapes, best first, for when there is no poster anywhere.
    static func others(_ card: Card) -> [URL] {
        ([card.show?.portraitImage] + inOrder(card.show, card.plain)).compactMap { $0 }.map(ArtworkSize.screen)
    }
    private static func inOrder(_ show: CatalogueShow?, _ plain: URL?) -> [URL?] {
        // The BBC's programme pictures carry the title right across them, so a cut would slice through it.
        plain?.host == "ichef.bbci.co.uk" ? [plain, show?.image] : [show?.image, plain]
    }
    /// `plain` is a picture without the title written on it: an episode still, or Home's artwork.
    static func picture(for show: CatalogueShow?, plain: URL?) -> URL? {
        if let poster = show?.portraitImage { return poster }
        let pictures = inOrder(show, plain).compactMap { $0 }
        // A programme with no picture that can be cut keeps its wide one rather than being left off.
        return pictures.lazy.compactMap(cut).first
            ?? pictures.first.map { $0.host == "ic.c4assets.com" ? ArtworkSize.screen($0) : ArtworkSize.card($0) }
    }
    /// Nil where the image server can't do it. Channel 4's and U's only squeeze a picture into a new shape.
    private static func cut(_ url: URL) -> URL? {
        switch url.host {
        case "ichef.bbci.co.uk": return replacing(#"/ic/\d+x\d+/"#, in: url, with: "/ic/640x960/")
        case "api-images.channel5.com": return replacing(#"/\d+x\d+(?=\.jpg$)"#, in: url, with: "/400x600")
        case "ovp.itv.com":
            // ITV has real posters under the same address as its wide pictures.
            guard let tall = replacing(#"/itv_hub/[^/?]+/\d+x\d+"#, in: url, with: "/itv_hub/07_RailTilePortrait/2x3"),
                  var parts = URLComponents(url: tall, resolvingAgainstBaseURL: false) else { return nil }
            // Without the title treatment ITV can answer with a blank background.
            parts.queryItems = (parts.queryItems ?? []).filter { !["treatment", "w", "h"].contains($0.name) }
                + [URLQueryItem(name: "treatment", value: "title"), URLQueryItem(name: "w", value: "600"), URLQueryItem(name: "h", value: "900")]
            return parts.url
        default: return nil
        }
    }
    private static func replacing(_ pattern: String, in url: URL, with text: String) -> URL? {
        let address = url.absoluteString
        guard let range = address.range(of: pattern, options: .regularExpression) else { return nil }
        return URL(string: address.replacingCharacters(in: range, with: text))
    }
}

/// Fills the Top Shelf from Continue Watching, Saved and what Home features.
@MainActor enum TopShelfFeed {
    private static let featuredKey = "shelfFeatured-v1", showsKey = "shelfShows-v1"
    /// What Home is featuring, set by Home. It is remembered, so it is still here after Featured has been switched
    /// off and on again, or in a launch that never opens Home.
    static var featured: [HomeFeature] {
        get { UserDefaults.standard.data(forKey: featuredKey).flatMap { try? JSONDecoder().decode([HomeFeature].self, from: $0) } ?? [] }
        set { if !newValue.isEmpty { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: featuredKey) } }
    }

    /// Called as the app is left, just before the home screen appears.
    static func publish(records: [WatchRecord], saved: [CatalogueShow], kids: Bool) {
        guard let defaults = TellyShared.defaults else { return }
        let old = TellyShared.shelfEntries, oldShows = shows, pictures = TellyShared.shelfPosters
        let new = chosen(records: records, saved: saved, kids: kids).map { entry, card -> ShelfEntry in
            var entry = entry; entry.poster = pictures[card.key]?.file; return entry
        }
        guard new != old else { return }
        let known = Dictionary((saved + (kids ? [] : featured).map(\.show)).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let kept = Dictionary(uniqueKeysWithValues: new.filter { !$0.resumes }.compactMap { entry in
            (known[entry.id] ?? oldShows[entry.id]).map { (entry.id, $0) }
        })
        defaults.set(try? JSONEncoder().encode(kept), forKey: showsKey)
        TellyShared.shelfEntries = new
        reload()
    }
    /// The cards that would be shown now, each with what is known about its picture.
    static func chosen(records: [WatchRecord], saved: [CatalogueShow], kids: Bool, choices: ShelfChoices = .load()) -> [(entry: ShelfEntry, card: ShelfPoster.Card)] {
        let hidden = Set(TellyShared.hiddenNetworks)
        let cards = choices.cards(watching: entries(records: records), saved: entries(saved: saved),
                                  featured: entries(featured: kids ? [] : featured, hidden: hidden), hidden: hidden)
        var known = [String: ShelfPoster.Card]()
        func add(_ id: String, _ show: CatalogueShow?, _ plain: URL?) {
            // The same programme can be on two rows, and only one of them may know its poster.
            guard let first = known[id] else { known[id] = .init(id: id, show: show, plain: plain); return }
            known[id] = .init(id: id, show: first.show?.portraitImage == nil ? show ?? first.show : first.show, plain: first.plain ?? plain)
        }
        for record in records { add(record.id, record.show, (record.target ?? record.episode.programme).image) }
        for show in saved { add(show.id, show, show.episodes.first?.programme.image) }
        for feature in kids ? [] : featured { add(feature.show.id, feature.show, feature.image) }
        return cards.enumerated().compactMap { index, entry -> (entry: ShelfEntry, card: ShelfPoster.Card)? in
            guard var card = known[entry.id] else { return nil }
            var entry = entry
            let shape = choices.style.shape(at: index)
            if !choices.labels { entry.label = nil }
            card.shape = shape; card.resumes = entry.resumes; card.label = shape == .screen ? nil : entry.label
            if shape != .poster {
                entry.shape = shape
                entry.image = ShelfPoster.wide(card).first ?? entry.image
            }
            // The home screen is only given what its layout shows.
            if shape != .screen { entry.summary = nil; entry.genre = nil; entry.minutes = nil; entry.date = nil; entry.uhd = nil; entry.hdr = nil }
            return (entry, card)
        }
    }
    static func setProgrammes(_ on: Bool) { TellyShared.shelfProgrammes = on; reload() }
    private static func reload() {
        #if os(tvOS)
        TVTopShelfContentProvider.topShelfContentDidChange()
        #endif
    }
    private static var shows: [String: CatalogueShow] {
        TellyShared.defaults?.data(forKey: showsKey).flatMap { try? JSONDecoder().decode([String: CatalogueShow].self, from: $0) } ?? [:]
    }
    /// The programme behind a card. Only programmes on the shelf can be opened by a link.
    static func show(_ id: String) -> CatalogueShow? { shows[id] }

    static func entries(records: [WatchRecord]) -> [ShelfEntry] {
        records.compactMap { record in
            // A finished programme with nothing next has nothing to play.
            guard let episode = record.completed ? record.nextEpisode : record.episode,
                  let image = ShelfPoster.picture(for: record.show, plain: episode.programme.image) else { return nil }
            return ShelfEntry(id: record.id, title: record.show?.title ?? episode.programme.showTitle ?? episode.programme.title,
                              row: ShelfPart.watching.title, image: image,
                              progress: record.completed ? nil : record.fraction, resumes: true, label: ShelfLabel.text(record),
                              summary: words(episode.programme.summary) ?? words(record.show?.summary), genre: genre(record.show?.categories ?? []),
                              minutes: record.completed ? nil : Int(record.duration / 60),
                              date: AirDate.date(episode.programme) ?? made(record.show?.productionYear ?? episode.programme.productionYear),
                              uhd: episode.programme.uhdListed, hdr: episode.programme.hdrListed)
        }
    }
    static func entries(saved: [CatalogueShow]) -> [ShelfEntry] {
        saved.compactMap { show in
            ShelfPoster.picture(for: show, plain: show.episodes.first?.programme.image).map { entry(show, .saved, show.summary, image: $0) }
        }
    }
    static func entries(featured: [HomeFeature], hidden: Set<String>) -> [ShelfEntry] {
        featured.filter { !hidden.contains($0.show.provider.rawValue) }.compactMap { feature in
            ShelfPoster.picture(for: feature.show, plain: feature.image).map { entry(feature.show, .featured, words(feature.synopsis) ?? feature.show.summary, image: $0) }
        }
    }
    private static func entry(_ show: CatalogueShow, _ part: ShelfPart, _ summary: String, image: URL) -> ShelfEntry {
        ShelfEntry(id: show.id, title: show.title, row: part.title, image: image, summary: words(summary), genre: genre(show.categories),
                   date: made(show.productionYear), uhd: show.uhdListed, hdr: show.hdrListed)
    }
    private static func words(_ text: String?) -> String? { text.flatMap { $0.isEmpty ? nil : $0 } }
    /// The layout shows only the year of a date, so any day well inside the year will do.
    private static func made(_ year: Int?) -> Date? { year.flatMap { CategorySorting.date("\($0)-07-01") } }
    /// "science-and-nature" and "category:drama" are how BBC and U name what the others call "Drama".
    static func genre(_ categories: [String]) -> String? {
        let name = categories.first { $0.hasPrefix("category:") }?.dropFirst(9).description ?? categories.first { $0 != "audio-described" }
        guard let text = name?.replacingOccurrences(of: "-", with: " "), let first = text.first else { return nil }
        return first.uppercased() + text.dropFirst()
    }
}
