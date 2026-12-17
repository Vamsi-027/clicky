//
//  ScreenDrawingPictureLibrary.swift
//  leanring-buddy
//
//  Where a whiteboard picture comes from, so almost any subject gets a
//  detailed flat picture instead of a small icon:
//    1. the hand-drawn hero pictures (ScreenDrawingIllustrations.swift),
//    2. a picture the model drew in this very reply (picture(...) lines),
//    3. the picture library: Microsoft's Fluent Emoji (Flat), MIT,
//       converted offline into the same flat path layers and bundled as
//       ClickyPictureLibrary.deflate (about 1,570 subjects, 1.9 MB),
//    4. a picture the model drew in an earlier answer (kept on disk),
//    5. the SF Symbol, as before.
//  A node stores where its picture comes from in `iconSymbolName`: a plain
//  SF Symbol name, "library:<name>" or "drawn:<name>".
//

import CoreGraphics
import Foundation
import SwiftUI

// MARK: - Picture References

/// What a picture box shows, as stored in a node's `iconSymbolName`.
nonisolated enum ScreenDrawingPictureReference: Equatable {
    case symbol(String)
    case library(String)
    case drawn(String)

    static let libraryPrefix = "library:"
    static let drawnPrefix = "drawn:"
    /// A picture Clicky is still asking the model to draw: the box keeps an
    /// empty picture spot until it arrives (read as a symbol that doesn't
    /// exist, so nothing is drawn).
    static let pendingDrawnPrefix = "drawing:"

    init(storedName: String) {
        if storedName.hasPrefix(Self.libraryPrefix) {
            self = .library(String(storedName.dropFirst(Self.libraryPrefix.count)))
        } else if storedName.hasPrefix(Self.drawnPrefix) {
            self = .drawn(String(storedName.dropFirst(Self.drawnPrefix.count)))
        } else {
            self = .symbol(storedName)
        }
    }

    var storedName: String {
        switch self {
        case .symbol(let symbolName): return symbolName
        case .library(let pictureName): return Self.libraryPrefix + pictureName
        case .drawn(let pictureName): return Self.drawnPrefix + pictureName
        }
    }
}

/// A picture ready to draw: its layers back to front and their paths
/// (nil for a layer that didn't parse, which is skipped). `heroName` names
/// a hand-made picture, whose parts have their own motions.
nonisolated struct ScreenDrawingPictureArt {
    let heroName: String?
    let layers: [ScreenDrawingIllustrationLayer]
    let layerPaths: [Path?]

    init(heroName: String?, layers: [ScreenDrawingIllustrationLayer]) {
        self.heroName = heroName
        self.layers = layers
        self.layerPaths = layers.map { layer in
            ScreenDrawingIllustrationPathParser.path(fromPathData: layer.pathData).map { Path($0) }
        }
    }
}

// MARK: - Choosing A Picture

nonisolated enum ScreenDrawingPictureLookup {

    /// The picture for a box's icon word, best source first (see the top of
    /// this file). `drawnThisReply` holds the names the model drew in this
    /// answer; `symbolExists` asks whether this Mac has an SF Symbol.
    /// Nil when nothing fits (the box stays a plain box).
    static func pictureReference(
        forIconWord iconWord: String?,
        drawnThisReply: Set<String>,
        libraryPictureName: (String) -> String?,
        hasCachedDrawnPicture: (String) -> Bool,
        symbolExists: (String) -> Bool
    ) -> ScreenDrawingPictureReference? {
        guard let iconWord, !iconWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let symbolName = ScreenDrawingBoardIcons.symbolName(forIconWord: iconWord)
        if let symbolName, ScreenDrawingIllustrations.illustrationName(forSymbolName: symbolName) != nil {
            return .symbol(symbolName)
        }
        let drawnPictureName = ScreenDrawingDrawnPictureRules.normalizedName(iconWord)
        if drawnThisReply.contains(drawnPictureName) {
            return .drawn(drawnPictureName)
        }
        if let libraryName = libraryPictureName(iconWord) {
            return .library(libraryName)
        }
        if hasCachedDrawnPicture(drawnPictureName) {
            return .drawn(drawnPictureName)
        }
        if let symbolName, symbolExists(symbolName) {
            return .symbol(symbolName)
        }
        return nil
    }

    /// The art for a stored reference, or nil for an SF Symbol (drawn as
    /// text) or a picture that isn't there.
    static func art(forStoredName storedName: String) -> ScreenDrawingPictureArt? {
        switch ScreenDrawingPictureReference(storedName: storedName) {
        case .symbol(let symbolName):
            guard let illustrationName = ScreenDrawingIllustrations.illustrationName(forSymbolName: symbolName) else { return nil }
            return ScreenDrawingIllustrations.art(forIllustrationName: illustrationName)
        case .library(let pictureName):
            return ScreenDrawingPictureLibrary.shared.art(named: pictureName)
        case .drawn(let pictureName):
            return ScreenDrawingDrawnPictureStore.shared.art(named: pictureName)
        }
    }
}

// MARK: - The Picture Library (Fluent Emoji)

/// The bundled library, read once off the main thread on first use.
nonisolated final class ScreenDrawingPictureLibrary: @unchecked Sendable {

    static let shared = ScreenDrawingPictureLibrary()
    static let resourceName = "ClickyPictureLibrary"
    static let resourceExtension = "deflate"

    private let lock = NSLock()
    private var layerRecordsByName: [String: [[String: Any]]]?
    private var pictureNames: [String] = []
    private var namesByWord: [String: [String]] = [:]
    private var artByName: [String: ScreenDrawingPictureArt] = [:]
    private var hasTriedLoading = false

    /// Starts reading the library in the background, so the first board
    /// doesn't wait for it.
    func preloadInBackground() {
        Task.detached(priority: .utility) {
            self.loadIfNeeded()
        }
    }

    private func loadIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        guard !hasTriedLoading else { return }
        hasTriedLoading = true
        guard let libraryURL = Bundle.main.url(forResource: Self.resourceName, withExtension: Self.resourceExtension)
                ?? Bundle.main.url(forResource: Self.resourceName, withExtension: Self.resourceExtension, subdirectory: "Pictures"),
              let deflatedData = try? Data(contentsOf: libraryURL),
              let libraryJSONData = try? (deflatedData as NSData).decompressed(using: .zlib) as Data,
              let decodedLibrary = try? JSONSerialization.jsonObject(with: libraryJSONData) as? [String: [[String: Any]]] else {
            print("✏️ Screen drawing: the picture library could not be read; boxes use the built-in pictures and symbols")
            return
        }
        layerRecordsByName = decodedLibrary
        pictureNames = decodedLibrary.keys.sorted()
        namesByWord = ScreenDrawingPictureLibraryMatching.namesByWord(pictureNames)
        print("✏️ Screen drawing: picture library ready (\(decodedLibrary.count) pictures)")
    }

    /// The library picture for an icon word, or nil.
    func pictureName(forIconWord iconWord: String) -> String? {
        loadIfNeeded()
        lock.lock()
        defer { lock.unlock() }
        guard let layerRecordsByName else { return nil }
        return ScreenDrawingPictureLibraryMatching.bestPictureName(
            forIconWord: iconWord,
            hasPicture: { layerRecordsByName[$0] != nil },
            namesByWord: namesByWord
        )
    }

    func art(named pictureName: String) -> ScreenDrawingPictureArt? {
        loadIfNeeded()
        lock.lock()
        defer { lock.unlock() }
        if let cachedArt = artByName[pictureName] {
            return cachedArt
        }
        guard let layerRecords = layerRecordsByName?[pictureName] else { return nil }
        let layers = layerRecords.compactMap(ScreenDrawingPictureLibraryMatching.layer(fromRecord:))
        let pictureArt = ScreenDrawingPictureArt(heroName: nil, layers: layers)
        artByName[pictureName] = pictureArt
        return pictureArt
    }
}

/// The library's plain rules: reading a layer record and finding the best
/// picture name for a word.
nonisolated enum ScreenDrawingPictureLibraryMatching {

    /// A layer record from the library file: "f" fill color, "d" path,
    /// optional "o" opacity and "e" (1 = even-odd fill).
    static func layer(fromRecord layerRecord: [String: Any]) -> ScreenDrawingIllustrationLayer? {
        guard let pathData = layerRecord["d"] as? String,
              let fillHex = layerRecord["f"] as? String else { return nil }
        let opacity = (layerRecord["o"] as? NSNumber)?.doubleValue ?? 1
        let usesEvenOddFill = ((layerRecord["e"] as? NSNumber)?.intValue ?? 0) == 1
        return ScreenDrawingIllustrationLayer(pathData, fill: fillHex, opacity: opacity, usesEvenOddFill: usesEvenOddFill)
    }

    /// Everyday words that the library names differently.
    static let libraryNamesByWord: [String: String] = [
        "car": "automobile", "plane": "airplane", "idea": "light-bulb", "bulb": "light-bulb", "light": "light-bulb",
        "money": "money-bag", "coin": "coin", "dollar": "dollar-banknote", "cash": "dollar-banknote",
        "lock": "locked", "padlock": "locked", "tree": "deciduous-tree", "forest": "evergreen-tree",
        "leaf": "leaf-fluttering-in-wind", "music": "musical-note", "song": "musical-note", "phone": "mobile-phone",
        "computer": "desktop-computer", "server": "desktop-computer", "earth": "globe-showing-americas",
        "world": "globe-showing-americas", "globe": "globe-showing-americas", "internet": "globe-with-meridians",
        "mail": "envelope", "email": "envelope", "letter": "envelope", "chart": "bar-chart", "graph": "chart-increasing",
        "growth": "chart-increasing", "decline": "chart-decreasing", "heart": "red-heart", "love": "red-heart",
        "home": "house", "water": "droplet", "ocean": "water-wave", "sea": "water-wave", "wave": "water-wave",
        "river": "water-wave", "lake": "water-wave", "rain": "cloud-with-rain", "storm": "cloud-with-lightning-and-rain",
        "lightning": "high-voltage", "electricity": "high-voltage", "energy": "high-voltage", "power": "high-voltage",
        "plant": "seedling", "food": "fork-and-knife-with-plate", "meal": "fork-and-knife-with-plate",
        "coffee": "hot-beverage", "tea": "hot-beverage", "doctor": "health-worker", "nurse": "health-worker",
        "medicine": "pill", "drug": "pill", "virus": "microbe", "bacteria": "microbe", "germ": "microbe", "cell": "microbe",
        "chemistry": "test-tube", "science": "test-tube", "experiment": "test-tube", "flask": "test-tube",
        "atom": "atom-symbol", "student": "graduation-cap", "graduate": "graduation-cap", "time": "alarm-clock",
        "clock": "alarm-clock", "deadline": "hourglass-done", "calendar": "spiral-calendar", "date": "spiral-calendar",
        "search": "magnifying-glass-tilted-left", "find": "magnifying-glass-tilted-left", "game": "video-game",
        "gift": "wrapped-gift", "present": "wrapped-gift", "sound": "speaker-high-volume", "speaker": "speaker-high-volume",
        "audio": "speaker-high-volume", "video": "video-camera", "movie": "clapper-board", "film": "film-frames",
        "news": "newspaper", "book": "open-book", "document": "page-facing-up", "file": "page-facing-up",
        "page": "page-facing-up", "folder": "file-folder", "note": "memo", "notes": "memo", "pen": "black-nib",
        "paint": "artist-palette", "art": "artist-palette", "space": "milky-way", "galaxy": "milky-way",
        "planet": "ringed-planet", "snow": "snowflake", "cold": "snowflake", "ice": "ice", "hot": "fire", "heat": "fire",
        "temperature": "thermometer", "wind": "wind-face", "mountain": "snow-capped-mountain", "city": "cityscape",
        "building": "office-building", "office": "office-building", "company": "office-building", "shop": "convenience-store",
        "store": "convenience-store", "cart": "shopping-cart", "box": "package", "parcel": "package",
        "truck": "delivery-truck", "delivery": "delivery-truck", "boat": "sailboat", "train": "locomotive",
        "bike": "bicycle", "location": "round-pushpin", "place": "round-pushpin", "pin": "round-pushpin",
        "flag": "triangular-flag", "medal": "1st-place-medal", "winner": "trophy", "target": "bullseye", "goal": "bullseye",
        "security": "shield", "safety": "shield", "warning": "warning", "danger": "warning", "risk": "warning",
        "stop": "stop-sign", "yes": "check-mark-button", "done": "check-mark-button", "no": "cross-mark", "wrong": "cross-mark",
        "tools": "hammer-and-wrench", "tool": "hammer-and-wrench", "fix": "hammer-and-wrench", "settings": "gear",
        "ai": "robot", "bot": "robot", "law": "balance-scale", "justice": "balance-scale", "deal": "handshake",
        "agreement": "handshake", "team": "people-hugging", "people": "people-hugging", "bee": "honeybee",
        "flower": "tulip", "apple": "red-apple", "fruit": "red-apple", "cake": "birthday-cake", "milk": "glass-of-milk",
        "hourglass": "hourglass-done", "photo": "framed-picture", "picture": "framed-picture", "image": "framed-picture",
        "painting": "framed-picture", "muscle": "flexed-biceps", "strength": "flexed-biceps", "sleep": "zzz",
        "chat": "speech-balloon", "message": "speech-balloon", "talk": "speech-balloon", "question": "red-question-mark",
        "wifi": "antenna-bars", "signal": "antenna-bars", "network": "antenna-bars", "mouse": "computer-mouse",
        "disk": "computer-disk", "database": "card-file-box", "storage": "card-file-box", "archive": "card-file-box",
        "tv": "television", "fuel": "fuel-pump", "gas": "fuel-pump", "oil": "oil-drum", "card": "credit-card",
        "payment": "credit-card", "bill": "receipt", "beach": "beach-with-umbrella", "island": "desert-island",
        "whale": "spouting-whale", "sheep": "ewe", "dinosaur": "sauropod", "moon": "crescent-moon",
        "medicine bottle": "pill", "syringe": "syringe", "vaccine": "syringe", "bandage": "adhesive-bandage",
    ]

    /// Every picture name under each word in it ("water-wave" → "water"
    /// and "wave").
    static func namesByWord(_ pictureNames: [String]) -> [String: [String]] {
        var namesByWord: [String: [String]] = [:]
        for pictureName in pictureNames {
            for word in Set(pictureName.split(separator: "-").map(String.init)) {
                namesByWord[word, default: []].append(pictureName)
            }
        }
        return namesByWord
    }

    /// The best picture name for an icon word: a known everyday word, the
    /// exact name, the name without a plural, then the shortest name with
    /// that word in it (faces and people last). Nil when nothing fits.
    static func bestPictureName(
        forIconWord iconWord: String,
        hasPicture: (String) -> Bool,
        namesByWord: [String: [String]]
    ) -> String? {
        let cleanedWord = iconWord
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: " ")
        guard !cleanedWord.isEmpty else { return nil }
        let hyphenatedWord = cleanedWord
            .split(whereSeparator: { $0 == " " || $0 == "-" })
            .joined(separator: "-")
        var candidateWords = [hyphenatedWord]
        // "the server" or "a red apple": also try the last word alone.
        if let lastWord = hyphenatedWord.split(separator: "-").last.map(String.init), lastWord != hyphenatedWord {
            candidateWords.append(lastWord)
        }

        for candidateWord in candidateWords {
            let singularWord = singular(of: candidateWord)
            for word in [candidateWord, singularWord] {
                if let mappedName = libraryNamesByWord[word] ?? libraryNamesByWord[word.replacingOccurrences(of: "-", with: " ")],
                   hasPicture(mappedName) {
                    return mappedName
                }
                if hasPicture(word) {
                    return word
                }
            }
        }
        // Only a one-word ask looks inside longer names: "jet engine" must
        // not become "fire engine" (Clicky draws it instead).
        for candidateWord in candidateWords where candidateWord == hyphenatedWord && !candidateWord.contains("-") {
            for word in [candidateWord, singular(of: candidateWord)] {
                guard let namesWithWord = namesByWord[word], !namesWithWord.isEmpty else { continue }
                return namesWithWord.min { firstName, secondName in
                    let firstRank = rank(ofPictureName: firstName)
                    let secondRank = rank(ofPictureName: secondName)
                    return firstRank != secondRank ? firstRank < secondRank : firstName < secondName
                }
            }
        }
        return nil
    }

    /// Lower is better: fewer words, and faces, people and flags last.
    static func rank(ofPictureName pictureName: String) -> Int {
        let words = pictureName.split(separator: "-").map(String.init)
        var rank = words.count * 10
        if words.contains("face") { rank += 25 }
        if words.contains(where: { ["man", "woman", "person", "men", "women", "people"].contains($0) }) { rank += 15 }
        if words.first == "flag" { rank += 15 }
        return rank
    }

    static func singular(of word: String) -> String {
        if word.hasSuffix("ies"), word.count > 4 {
            return String(word.dropLast(3)) + "y"
        }
        if word.hasSuffix("es"), word.count > 4, ["s", "x", "h"].contains(String(word.dropLast(2).suffix(1))) {
            return String(word.dropLast(2))
        }
        if word.hasSuffix("s"), !word.hasSuffix("ss"), word.count > 3 {
            return String(word.dropLast())
        }
        return word
    }
}

// MARK: - Pictures The Model Draws

/// A picture the model drew with picture("name") … layer(…) … endPicture(),
/// after Clicky checked it.
nonisolated struct ScreenDrawingDrawnPicture: Codable, Equatable {
    struct Layer: Codable, Equatable {
        let colorHex: String
        let pathData: String
        /// Set for a line (stroke); nil for a filled shape.
        let strokeWidth: Double?
    }

    let name: String
    let layers: [Layer]

    var illustrationLayers: [ScreenDrawingIllustrationLayer] {
        layers.map { layer in
            if let strokeWidth = layer.strokeWidth {
                return ScreenDrawingIllustrationLayer(layer.pathData, stroke: layer.colorHex, lineWidth: CGFloat(strokeWidth))
            }
            return ScreenDrawingIllustrationLayer(layer.pathData, fill: layer.colorHex)
        }
    }
}

/// The checks every drawn layer must pass. A picture is model output, so
/// it is read, never run: only the path subset, inside the box, a known
/// color, and a limited size.
nonisolated enum ScreenDrawingDrawnPictureRules {

    static let maximumLayerCount = 40
    static let maximumPathDataLength = 1_500
    static let minimumValidLayerCount = 2
    /// The 100x100 box, with a little slack for round line ends.
    static let allowedBounds = CGRect(x: -2, y: -2, width: 104, height: 104)

    /// The fixed palette, by name (the model may also give #RRGGBB).
    static let paletteHexByName: [String: String] = [
        "navy": "#22385E", "deep": "#1B2A4A", "steel": "#5B78A8", "sky": "#A9BCD9", "pale": "#D6E0EE",
        "blue": "#3D85E0", "sun": "#FDCB57", "yellow": "#FDCB57", "gold": "#F4B740", "orange": "#F2A93B",
        "cream": "#FFF3D6", "green": "#4FA36B", "darkgreen": "#2E7D4F", "lightgreen": "#86C99A",
        "red": "#E5484D", "pink": "#F29BB0", "purple": "#8B6FD6", "brown": "#B07A4E", "gray": "#C9D2E0",
        "grey": "#C9D2E0", "darkgray": "#8D99AE", "white": "#FFFFFF", "black": "#1B2A4A",
    ]

    /// A short file-safe name: lowercase letters, digits and dashes.
    static func normalizedName(_ pictureName: String) -> String {
        let lowered = pictureName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        var normalized = ""
        for character in lowered {
            if character.isLetter || character.isNumber {
                normalized.append(character)
            } else if !normalized.isEmpty, normalized.last != "-" {
                normalized.append("-")
            }
        }
        while normalized.hasSuffix("-") {
            normalized.removeLast()
        }
        return String(normalized.prefix(40))
    }

    /// "#abc", "#AABBCC" or a palette name → "#AABBCC"; nil otherwise.
    static func colorHex(from colorText: String) -> String? {
        let trimmedColor = colorText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let paletteHex = paletteHexByName[trimmedColor.replacingOccurrences(of: " ", with: "")] {
            return paletteHex
        }
        guard trimmedColor.hasPrefix("#") else { return nil }
        let hexDigits = String(trimmedColor.dropFirst())
        guard hexDigits.allSatisfy({ $0.isHexDigit }) else { return nil }
        if hexDigits.count == 6 {
            return "#" + hexDigits.uppercased()
        }
        if hexDigits.count == 3 {
            return "#" + hexDigits.map { "\($0)\($0)" }.joined().uppercased()
        }
        return nil
    }

    /// One layer the model wrote, checked: nil when its color, path or
    /// size isn't allowed.
    static func validatedLayer(colorText: String, pathData: String, strokeWidth: Double?) -> ScreenDrawingDrawnPicture.Layer? {
        guard let colorHex = colorHex(from: colorText) else { return nil }
        let trimmedPathData = pathData.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPathData.isEmpty, trimmedPathData.count <= maximumPathDataLength,
              let parsedPath = ScreenDrawingIllustrationPathParser.path(fromPathData: trimmedPathData) else { return nil }
        let pathBounds = parsedPath.boundingBoxOfPath
        guard !pathBounds.isNull, allowedBounds.contains(pathBounds) else { return nil }
        var checkedStrokeWidth: Double?
        if let strokeWidth {
            guard strokeWidth > 0, strokeWidth <= 12 else { return nil }
            checkedStrokeWidth = strokeWidth
        }
        return ScreenDrawingDrawnPicture.Layer(colorHex: colorHex, pathData: trimmedPathData, strokeWidth: checkedStrokeWidth)
    }

    /// The finished picture: the layers that passed, at most 40. Nil when
    /// fewer than two passed (not worth drawing) or the name is empty.
    static func finishedPicture(name: String, checkedLayers: [ScreenDrawingDrawnPicture.Layer]) -> ScreenDrawingDrawnPicture? {
        let normalized = normalizedName(name)
        guard !normalized.isEmpty, checkedLayers.count >= minimumValidLayerCount else { return nil }
        return ScreenDrawingDrawnPicture(name: normalized, layers: Array(checkedLayers.prefix(maximumLayerCount)))
    }
}

/// Pictures the model drew, kept in memory and on disk
/// (~/Library/Application Support/Clicky/Drawn pictures/<name>.json, the
/// newest 200), so a subject drawn once looks the same next time.
nonisolated final class ScreenDrawingDrawnPictureStore: @unchecked Sendable {

    static let shared = ScreenDrawingDrawnPictureStore()
    static let maximumSavedPictureCount = 200

    private let lock = NSLock()
    private var picturesByName: [String: ScreenDrawingDrawnPicture] = [:]
    private var artByName: [String: ScreenDrawingPictureArt] = [:]

    static var folderURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Clicky", isDirectory: true)
            .appendingPathComponent("Drawn pictures", isDirectory: true)
    }

    private static func fileURL(forPictureName pictureName: String) -> URL? {
        folderURL?.appendingPathComponent(pictureName + ".json")
    }

    func save(_ drawnPicture: ScreenDrawingDrawnPicture) {
        lock.lock()
        picturesByName[drawnPicture.name] = drawnPicture
        artByName[drawnPicture.name] = nil
        lock.unlock()
        guard let folderURL = Self.folderURL, let pictureFileURL = Self.fileURL(forPictureName: drawnPicture.name) else { return }
        do {
            try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
            try JSONEncoder().encode(drawnPicture).write(to: pictureFileURL, options: .atomic)
            removeOldestSavedPicturesIfNeeded(in: folderURL)
        } catch {
            print("✏️ Screen drawing: couldn't save the drawn picture \"\(drawnPicture.name)\": \(error.localizedDescription)")
        }
    }

    func hasPicture(named pictureName: String) -> Bool {
        loadedPicture(named: pictureName) != nil
    }

    func art(named pictureName: String) -> ScreenDrawingPictureArt? {
        lock.lock()
        if let cachedArt = artByName[pictureName] {
            lock.unlock()
            return cachedArt
        }
        lock.unlock()
        guard let drawnPicture = loadedPicture(named: pictureName) else { return nil }
        let pictureArt = ScreenDrawingPictureArt(heroName: nil, layers: drawnPicture.illustrationLayers)
        lock.lock()
        artByName[pictureName] = pictureArt
        lock.unlock()
        return pictureArt
    }

    private func loadedPicture(named pictureName: String) -> ScreenDrawingDrawnPicture? {
        lock.lock()
        if let drawnPicture = picturesByName[pictureName] {
            lock.unlock()
            return drawnPicture
        }
        lock.unlock()
        guard let pictureFileURL = Self.fileURL(forPictureName: pictureName),
              let pictureData = try? Data(contentsOf: pictureFileURL),
              let decodedPicture = try? JSONDecoder().decode(ScreenDrawingDrawnPicture.self, from: pictureData) else { return nil }
        // Saved pictures are checked again, in case the file was edited.
        let recheckedLayers = decodedPicture.layers.compactMap { layer in
            ScreenDrawingDrawnPictureRules.validatedLayer(colorText: layer.colorHex, pathData: layer.pathData, strokeWidth: layer.strokeWidth)
        }
        guard let recheckedPicture = ScreenDrawingDrawnPictureRules.finishedPicture(name: decodedPicture.name, checkedLayers: recheckedLayers) else {
            return nil
        }
        lock.lock()
        picturesByName[pictureName] = recheckedPicture
        lock.unlock()
        return recheckedPicture
    }

    private func removeOldestSavedPicturesIfNeeded(in folderURL: URL) {
        guard let savedFileURLs = try? FileManager.default.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ), savedFileURLs.count > Self.maximumSavedPictureCount else { return }
        let filesOldestFirst = savedFileURLs.sorted { firstURL, secondURL in
            let firstDate = (try? firstURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let secondDate = (try? secondURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return firstDate < secondDate
        }
        for oldFileURL in filesOldestFirst.prefix(savedFileURLs.count - Self.maximumSavedPictureCount) {
            try? FileManager.default.removeItem(at: oldFileURL)
        }
    }
}

// MARK: - Asking The Model To Draw A Picture

/// The side request that draws one picture when a box's thing has no
/// detailed picture: a text-only prompt and reading its reply (only
/// layer(...) lines count, each checked like the ones in a drawing reply).
nonisolated enum ScreenDrawingPictureDrawingPrompt {

    static let systemPrompt = """
    you draw one small flat illustration for a whiteboard explainer, in the style of Microsoft's Fluent Emoji Flat: simple bold shapes, flat fills, no outlines, no text, no shading except a darker or lighter shape on top. reply with only lines like these, nothing else:
    layer("color", "path")
    layer("color", "path", width)
    draw back to front, 8 to 30 layers. each path is in a 100x100 box ((0, 0) top-left, x right, y down), uses only absolute M, L, C, Q and Z commands with numbers (no arcs, no lowercase letters, no H or V), and stays between 4 and 96. a third number makes the layer a line of that width (2 to 8) instead of a filled shape. colors: #rrggbb, or one of navy, steel, sky, blue, sun, orange, cream, green, darkgreen, lightgreen, red, pink, purple, brown, gray, darkgray, white. make the thing fill most of the box, recognizable at a glance, with its key parts visible (for a piston: the cylinder, the piston head, the rod and the crank).
    """

    static func userPrompt(forThing thingName: String) -> String {
        "draw: \(thingName)"
    }

    /// The checked picture from the model's reply, or nil when fewer than
    /// two layers pass the checks.
    static func drawnPicture(fromModelReply modelReply: String, thingName: String) -> ScreenDrawingDrawnPicture? {
        var checkedLayers: [ScreenDrawingDrawnPicture.Layer] = []
        for replyLine in modelReply.components(separatedBy: .newlines) {
            let trimmedLine = replyLine.trimmingCharacters(in: .whitespaces)
            guard trimmedLine.lowercased().hasPrefix("layer") || trimmedLine.lowercased().hasPrefix("fillpath") else { continue }
            guard case .command(.pictureLayer(let colorText, let pathData, let strokeWidth), _) = ScreenDrawingLineParser.parse(trimmedLine) else { continue }
            guard checkedLayers.count < ScreenDrawingDrawnPictureRules.maximumLayerCount else { break }
            if let checkedLayer = ScreenDrawingDrawnPictureRules.validatedLayer(colorText: colorText, pathData: pathData, strokeWidth: strokeWidth) {
                checkedLayers.append(checkedLayer)
            }
        }
        return ScreenDrawingDrawnPictureRules.finishedPicture(name: thingName, checkedLayers: checkedLayers)
    }
}
