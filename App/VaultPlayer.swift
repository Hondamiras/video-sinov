import AVFoundation
import CryptoKit
import UniformTypeIdentifiers
import VaultCore

/// Pleyer so'ragan bo'laknigina shifrdan ochib beradi.
/// Ochilgan video diskka yozilmaydi.
final class VaultPlayer: NSObject, AVAssetResourceLoaderDelegate {
    let player: AVPlayer

    private let file: URL
    private let key: SymmetricKey
    private let contentType: String
    private let callbacks = DispatchQueue(label: "vault.callbacks")
    private let work = DispatchQueue(label: "vault.work", qos: .userInitiated, attributes: .concurrent)

    init?(item: VideoItem, key: SymmetricKey) {
        guard let url = URL(string: "vaultvideo://local/\(item.id.uuidString).\(item.fileExtension)") else { return nil }
        file = Storage.videoFile(item.id)
        self.key = key
        contentType = UTType(filenameExtension: item.fileExtension)?.identifier ?? AVFileType.mp4.rawValue

        let asset = AVURLAsset(url: url)
        let playerItem = AVPlayerItem(asset: asset)
        playerItem.preferredForwardBufferDuration = 30
        player = AVPlayer(playerItem: playerItem)
        player.allowsExternalPlayback = false
        super.init()
        asset.resourceLoader.setDelegate(self, queue: callbacks)
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
    ) -> Bool {
        work.async { [self] in serve(request) }
        return true
    }

    private func serve(_ request: AVAssetResourceLoadingRequest) {
        do {
            // Har so'rov o'z o'quvchisiga ega: parallel so'rovlar bir-biriga xalaqit bermaydi.
            let reader = try EncryptedVideoReader(url: file, key: key)
            if let info = request.contentInformationRequest {
                info.contentType = contentType
                info.contentLength = reader.size
                info.isByteRangeAccessSupported = true
            }
            if let data = request.dataRequest {
                try send(data, from: reader, for: request)
            }
            if !request.isCancelled { request.finishLoading() }
        } catch {
            if !request.isCancelled { request.finishLoading(with: error) }
        }
    }

    private func send(
        _ data: AVAssetResourceLoadingDataRequest,
        from reader: EncryptedVideoReader,
        for request: AVAssetResourceLoadingRequest
    ) throws {
        let step = EncryptedVideo.defaultChunkSize
        let end = data.requestsAllDataToEndOfResource
            ? reader.size
            : min(reader.size, data.requestedOffset + Int64(data.requestedLength))
        var position = data.currentOffset
        var sent = 0
        while position < end, !request.isCancelled {
            try autoreleasepool {
                let part = try reader.read(offset: position, length: Int(min(Int64(step), end - position)))
                data.respond(with: part)
                position += Int64(part.count)
                sent += part.count
            }
            // Katta kinoni birdaniga xotiraga to'kmaslik uchun: 16 MB dan keyin sekundiga ko'pi bilan ~12 MB.
            if sent > 16 * 1024 * 1024 { Thread.sleep(forTimeInterval: 0.02) }
        }
    }
}
