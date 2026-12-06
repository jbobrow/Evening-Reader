import BackgroundAssets
import Foundation
import os
import System

/// The word lists the keyboard chooses from, for the languages that are typed by sound
/// and picked from candidates: Chinese by Zhuyin, and Japanese by romaji.
///
/// A list is megabytes, and most readers will never type in its language, so none of
/// them is in the app. Each is an asset pack that Apple hosts: fetched once, the first
/// time the reader is found to have its language, and kept on the device from then on.
/// It is asked for as soon as the language is known to be wanted — at launch, not at the
/// first key — so that by the time the board is up the list is usually already there,
/// and typing never waits on the network.
@MainActor
final class KeyboardWordLists: ObservableObject {
    static let shared = KeyboardWordLists()

    /// One list: the asset pack it comes in, its files in the pack, and what to do with
    /// them once they are on the device.
    struct WordList {
        var pack: String
        var files: [String]
        var install: @MainActor ([Data]) -> Void
    }

    enum State: Equatable {
        /// Not asked for, or cannot be had on this system.
        case absent
        /// Asked for; nothing has come yet.
        case waiting
        case downloading(Double)
        case ready
        case failed
    }

    /// Every list there is, by the name a layout gives in its `wordList`.
    static let lists: [String: WordList] = [
        "zhuyin-lexicon": WordList(pack: "zhuyin-lexicon", files: ["ZhuyinLexicon.txt"]) { data in
            ReadingLexicon.shared = ReadingLexicon(data: data[0])
        },
        "japanese-lexicon": WordList(pack: "japanese-lexicon",
                                     files: ["JapaneseLexicon.txt", "JapaneseConnections.bin"]) { data in
            JapaneseDictionary.shared = JapaneseDictionary(words: data[0], connections: data[1])
        },
    ]

    @Published private(set) var states: [String: State] = [:]

    /// Why a list did not come, for whoever is reading the console: the strip only says
    /// that it did not.
    private static let log = Logger(subsystem: "com.jonbobrow.AmberGlow", category: "WordLists")

    func state(of name: String) -> State { states[name] ?? .absent }

    /// Whether a list can be had at all: it is on the device already, or this system
    /// can fetch it. Apple-hosted packs came with iOS 26; before that the language is
    /// simply not offered.
    func canProvide(_ name: String) -> Bool {
        guard let list = Self.lists[name] else { return false }
        if state(of: name) == .ready || localData(for: list) != nil { return true }
        if #available(iOS 26, *) { return true }
        return false
    }

    /// Makes sure a list is on its way, or already here. Safe to call as often as the
    /// board appears; after a failure, calling it again is the retry.
    func want(_ name: String) {
        guard let list = Self.lists[name] else { return }
        switch state(of: name) {
        case .ready, .waiting, .downloading: return
        case .absent, .failed: break
        }
        if let data = localData(for: list) {
            list.install(data)
            states[name] = .ready
            return
        }
        guard #available(iOS 26, *) else { return }
        states[name] = .waiting
        Task { await download(list, named: name) }
    }

    @available(iOS 26, *)
    private func download(_ list: WordList, named name: String) async {
        let progress = Task { [weak self] in
            for await update in AssetPackManager.shared.statusUpdates(forAssetPackWithID: list.pack) {
                guard case .downloading(_, let progress) = update else { continue }
                await MainActor.run { self?.states[name] = .downloading(progress.fractionCompleted) }
            }
        }
        defer { progress.cancel() }
        do {
            let pack = try await AssetPackManager.shared.assetPack(withID: list.pack)
            if #available(iOS 26.4, *) {
                try await AssetPackManager.shared.ensureLocalAvailability(of: pack, requireLatestVersion: false)
            } else {
                try await AssetPackManager.shared.ensureLocalAvailability(of: pack)
            }
            guard let data = localData(for: list) else {
                Self.log.error("\(name, privacy: .public): downloaded, but its files could not be read")
                states[name] = .failed
                return
            }
            list.install(data)
            states[name] = .ready
        } catch {
            Self.log.error("\(name, privacy: .public): \(String(describing: error), privacy: .public)")
            states[name] = .failed
        }
    }

    /// The list's files, if every one of them is on the device: mapped, not read, so
    /// their megabytes cost nothing until a line is looked up.
    private func localData(for list: WordList) -> [Data]? {
        var all: [Data] = []
        for file in list.files {
            guard let data = localData(file: file, pack: list.pack) else { return nil }
            all.append(data)
        }
        return all
    }

    private func localData(file: String, pack: String) -> Data? {
        if #available(iOS 26, *),
           let data = try? AssetPackManager.shared.contents(at: FilePath(file),
                                                            searchingInAssetPackWithID: pack,
                                                            options: .alwaysMapped) {
            return data
        }
        #if DEBUG && targetEnvironment(simulator)
        // The simulator shares the Mac's disk, so a debug build there reads the list
        // straight from the source tree: the board can be worked on without a server to
        // fetch it from. Never in a build that ships.
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AssetPacks/\(pack)/\(file)")
        return try? Data(contentsOf: source, options: .alwaysMapped)
        #else
        return nil
        #endif
    }
}
