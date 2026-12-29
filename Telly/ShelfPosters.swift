// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import UIKit
import Vision

/// Makes the pictures for the Apple TV home screen: a programme's artwork in the shape its card has, with its channel's
/// logo lightly in one corner and the episode and time left in the other, saved where the Top Shelf extension can read it.
/// The label's look and the sizes are adapted from NuvioTVOS (GPL-3.0), December 2026; see NOTICE.md.
actor ShelfPosters {
    static let shared = ShelfPosters()
    private typealias Found = (image: UIImage, source: URL, proper: Bool)
    private static let day: TimeInterval = 86400
    private var working = false
    /// When a card's picture last couldn't be had, so that it isn't asked for every few seconds.
    private var failed = [String: Date]()

    /// True when there is a new picture to show. While something plays it waits, unless Telly is being left.
    func make(_ cards: [ShelfPoster.Card], leaving: Bool = false) async -> Bool {
        guard !working, let folder = TellyShared.posterFolder else { return false }
        working = true
        defer { working = false }
        var changed = await relabel(cards)
        for card in cards {
            if Task.isCancelled { break }
            if !leaving, await PlaybackActivity.active { break }
            let old = saved(card)
            if let old, Self.isCurrent(old, card) { continue }
            if failedLately(card) { continue }
            let found = await find(card)
            // Leaving Telly cuts a lookup short, and what it had by then may be only the second-best picture.
            if Task.isCancelled { break }
            guard let found else { failed[card.key] = Date(); continue }
            // Nor does a cut picture ever take the place of a real poster.
            if let old, old.source == found.source || (card.shape == .poster && old.proper && !found.proper) {
                TellyShared.shelfPosters[card.key] = ShelfPosterFile(file: old.file, source: old.source, proper: old.source == found.source ? found.proper : old.proper,
                                                                     checked: Date(), label: old.label)
                continue
            }
            if save(found, card, in: folder) { changed = true } else { failed[card.key] = Date() }
        }
        if !changed, !Task.isCancelled { tidy(folder, keeping: Set(cards.map(\.key))) }
        return changed
    }
    /// Writes the new time left on pictures already made. This needs no lookup, so it is quick enough to do as Telly is
    /// left, even while `make` is still busy. True when any changed.
    func relabel(_ cards: [ShelfPoster.Card]) async -> Bool {
        guard let folder = TellyShared.posterFolder else { return false }
        var changed = false
        for card in cards {
            guard let old = saved(card), old.label != card.label, !failedLately(card) else { continue }
            guard let image = try? await ProgrammeArtworkLoader.shared.image(old.source, maxPixels: Self.pixels(poster: card.shape == .poster && old.proper)) else {
                failed[card.key] = Date(); continue
            }
            // Another call may have done it in the meantime.
            guard let now = saved(card), now.source == old.source, now.label != card.label else { continue }
            if save((image, old.source, old.proper), card, in: folder, checked: old.checked) { changed = true }
        }
        return changed
    }
    private func failedLately(_ card: ShelfPoster.Card) -> Bool { failed[card.key].map { Date().timeIntervalSince($0) < 600 } ?? false }
    private func saved(_ card: ShelfPoster.Card) -> ShelfPosterFile? {
        TellyShared.shelfPosters[card.key].flatMap { TellyShared.poster($0.file) == nil ? nil : $0 }
    }
    private func save(_ found: Found, _ card: ShelfPoster.Card, in folder: URL, checked: Date = Date()) -> Bool {
        // A new picture gets a new name, or the home screen would go on showing the one it has.
        let text = [card.key, found.source.absoluteString, card.label].compactMap { $0 }.joined(separator: "\n")
        let name = SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() + ".jpg"
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let data = Self.draw(found, card), (try? data.write(to: folder.appendingPathComponent(name), options: .atomic)) != nil else { return false }
        TellyShared.shelfPosters[card.key] = ShelfPosterFile(file: name, source: found.source, proper: found.proper, checked: checked, label: card.label)
        return true
    }
    /// Deletes pictures that neither the next cards nor those on the home screen use.
    private func tidy(_ folder: URL, keeping wanted: Set<String>) {
        let made = TellyShared.shelfPosters, shown = Set(TellyShared.shelfEntries.compactMap(\.poster))
        let kept = made.filter { wanted.contains($0.key) || shown.contains($0.value.file) }
        if kept.count != made.count { TellyShared.shelfPosters = kept }
        let files = Set(kept.values.map(\.file)).union(shown)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !files.contains(name) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }
    private static func isCurrent(_ old: ShelfPosterFile, _ card: ShelfPoster.Card) -> Bool {
        let age = Date().timeIntervalSince(old.checked)
        // The lookup may only have failed for the moment.
        guard old.proper else { return age < day / 24 }
        // A wide picture follows the episode, so it changes as soon as that does.
        if card.shape != .poster { return old.source == ShelfPoster.wide(card).first && age < 14 * day }
        // Broadcasters change their posters, for a new series or for Christmas.
        if let known = ShelfPoster.proper(card), known != old.source { return age < day }
        return age < 14 * day
    }

    // MARK: Finding the picture

    /// The broadcaster's poster, then TVmaze's, then the best other picture there is.
    private func find(_ card: ShelfPoster.Card) async -> Found? {
        if card.shape != .poster {
            for (index, url) in ShelfPoster.wide(card).enumerated() {
                if let image = try? await ProgrammeArtworkLoader.shared.image(url, maxPixels: Self.pixels(poster: false)) { return (image, url, index == 0) }
            }
            return nil
        }
        func poster(_ url: URL?) async -> Found? {
            guard let url, let image = try? await ProgrammeArtworkLoader.shared.image(url, maxPixels: Self.pixels(poster: true)),
                  (0.55...0.8).contains(image.size.width / max(1, image.size.height)) else { return nil }
            return (image, url, true)
        }
        if let found = await poster(ShelfPoster.proper(card)) { return found }
        var card = card
        // The BBC puts posters on a programme's episodes, and what was saved or watched earlier doesn't have them.
        if ContentProvider.of(card.id) == .bbc, let fresh = try? await DiscoveryAPI().show(card.id) {
            if let found = await poster(fresh.portraitImage) { return found }
            card = .init(id: card.id, show: card.show ?? fresh, plain: card.plain ?? fresh.episodes.first?.programme.image)
        }
        if let show = card.show, let found = await poster(await AirDateService.shared.poster(show)) { return found }
        for url in ShelfPoster.others(card) {
            if let image = try? await ProgrammeArtworkLoader.shared.image(url, maxPixels: Self.pixels(poster: false)) { return (image, url, false) }
        }
        return nil
    }

    // MARK: Drawing

    private static func size(_ shape: ShelfShape) -> CGSize {
        switch shape {
        case .poster: return CGSize(width: 800, height: 1200)
        case .wide: return CGSize(width: 1600, height: 900)
        case .screen: return CGSize(width: 1920, height: 1080)
        }
    }
    /// How large a source picture is worth having.
    private static func pixels(poster: Bool) -> Int { poster ? 1200 : 1920 }
    private static func draw(_ found: Found, _ card: ShelfPoster.Card) -> Data? {
        let size = Self.size(card.shape), edge: CGFloat = card.shape == .screen ? 80 : 44
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let picture = found.image.size
        guard picture.width > 0, picture.height > 0 else { return nil }
        let fill = max(size.width / picture.width, size.height / picture.height)
        let drawn = CGSize(width: picture.width * fill, height: picture.height * fill)
        // A cut of a wide picture keeps what the eye goes to; a poster only loses a sliver from its edges.
        let middle = found.proper ? 0.5 : found.image.cgImage.map(centre) ?? 0.5
        let left = min(max(middle * drawn.width - size.width / 2, 0), drawn.width - size.width)
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.88) { context in
            found.image.draw(in: CGRect(x: -left, y: (size.height - drawn.height) / 2, width: drawn.width, height: drawn.height))
            let mark = badge(ContentProvider.of(card.id).logo)
            // Last, so that the shade behind the logo doesn't dim it.
            defer { if let text = card.label { write(text, width: size.width - 2 * edge - (mark.map { $0.size.width + 20 } ?? 0)) } }
            guard let logo = mark else { return }
            let place = CGRect(x: size.width - edge - logo.size.width, y: edge, width: logo.size.width, height: logo.size.height)
            let point = CGPoint(x: place.midX, y: place.midY)
            let colours = [UIColor.black.withAlphaComponent(0.5).cgColor, UIColor.black.withAlphaComponent(0).cgColor] as CFArray
            if let shade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colours, locations: [0, 1]) {
                context.cgContext.drawRadialGradient(shade, startCenter: point, startRadius: 0, endCenter: point, endRadius: 260, options: [])
            }
            logo.draw(in: place, blendMode: .normal, alpha: 0.85)
        }
    }
    /// The episode and time left, in a dark pill at the top left. Long ones get smaller to stay clear of the logo.
    private static func write(_ text: String, width: CGFloat) {
        let padding: CGFloat = 28, height: CGFloat = 84
        func styled(_ points: CGFloat) -> NSAttributedString {
            NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: points, weight: .bold), .foregroundColor: UIColor.white])
        }
        let full = styled(42), room = width - 2 * padding
        let words = full.size().width > room ? styled(max(28, 42 * room / full.size().width)) : full
        let measured = words.size()
        let pill = CGRect(x: 36, y: 36, width: min(measured.width, room) + 2 * padding, height: height)
        UIColor.black.withAlphaComponent(0.76).setFill()
        UIBezierPath(roundedRect: pill, cornerRadius: height / 2).fill()
        words.draw(with: CGRect(x: pill.minX + padding, y: pill.midY - measured.height / 2, width: ceil(min(measured.width, room)), height: ceil(measured.height)),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
    }
    /// The channel's logo in white.
    private static func badge(_ name: String) -> UIImage? {
        guard let logo = UIImage(named: name), logo.size.height > 0 else { return nil }
        let scale = min(68 / logo.size.height, 184 / logo.size.width)
        let target = CGSize(width: logo.size.width * scale, height: logo.size.height * scale)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = false
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            logo.draw(in: CGRect(origin: .zero, size: target))
            UIColor.white.setFill()
            UIRectFillUsingBlendMode(CGRect(origin: .zero, size: target), .sourceIn)
        }
    }
    /// How far across a picture its subject is, from 0 to 1.
    private static func centre(of picture: CGImage) -> CGFloat {
        let request = VNGenerateAttentionBasedSaliencyImageRequest()
        try? VNImageRequestHandler(cgImage: picture).perform([request])
        let found = request.results?.first?.salientObjects?.map(\.boundingBox) ?? []
        guard let first = found.first else { return 0.5 }
        return found.dropFirst().reduce(first) { $0.union($1) }.midX
    }
}

extension TopShelfFeed {
    /// Makes any posters still missing for the cards that would be shown now, and shows them.
    static func makePosters(records: [WatchRecord], saved: [CatalogueShow], kids: Bool) async {
        guard TellyShared.shelfProgrammes, !PlaybackActivity.active else { return }
        if await ShelfPosters.shared.make(chosen(records: records, saved: saved, kids: kids).map { $0.card }) {
            publish(records: records, saved: saved, kids: kids)
        }
    }
    /// Called as the app is left. What was just watched has less time left than its picture says, or no picture yet.
    static func leave(records: [WatchRecord], saved: [CatalogueShow], kids: Bool) {
        publish(records: records, saved: saved, kids: kids)
        guard TellyShared.shelfProgrammes else { return }
        let cards = chosen(records: records, saved: saved, kids: kids).map { $0.card }
        let work = Task {
            if await ShelfPosters.shared.relabel(cards) { publish(records: records, saved: saved, kids: kids) }
            if await ShelfPosters.shared.make(cards, leaving: true) { publish(records: records, saved: saved, kids: kids) }
        }
        // Asks for the few seconds this can take, or Telly could be paused half-way.
        let time = UIApplication.shared.beginBackgroundTask { work.cancel() }
        Task { await work.value; UIApplication.shared.endBackgroundTask(time) }
    }
}
