import BackgroundAssets
import ExtensionFoundation
import StoreKit

/// What Background Assets runs when the app is not running, to fetch or update the asset
/// packs Apple hosts for it — the keyboard's word lists. The packs are all fetched on
/// demand, when the app finds the reader has their language (see `KeyboardWordLists`), so
/// there is nothing to decide here: one that is already on the device is kept up to date.
@main
struct DownloaderExtension: StoreDownloaderExtension {
    func shouldDownload(_ assetPack: AssetPack) -> Bool { true }
}
