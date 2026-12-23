import CryptoKit
import Foundation
import VaultCore

struct VideoItem: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    var fileExtension: String
    var size: Int64
    var duration: Double
    var added: Date
}

/// Yuklangan, lekin hali shifrlanmagan video.
struct PendingVideo: Codable {
    let id: UUID
    let title: String
    let fileExtension: String
}

/// Ilova fayllari qayerda turishi.
enum Storage {
    private static let files = FileManager.default
    private static let root = URL.applicationSupportDirectory.appendingPathComponent("Vault")
    private static let videos = root.appendingPathComponent("Videos")
    private static let pending = root.appendingPathComponent("Pending")
    private static let vaultFile = root.appendingPathComponent("vault.json")
    private static let indexFile = root.appendingPathComponent("index.enc")

    static func prepare() throws {
        for folder in [videos, pending] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        // Katta videolar iCloud zaxirasini to'ldirib yubormasin.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var folder = root
        try folder.setResourceValues(values)
    }

    // MARK: Kalit

    static var hasVault: Bool { files.fileExists(atPath: vaultFile.path) }

    static func loadVault() throws -> KeyVault {
        try JSONDecoder().decode(KeyVault.self, from: Data(contentsOf: vaultFile))
    }

    static func saveVault(_ vault: KeyVault) throws {
        try JSONEncoder().encode(vault).write(to: vaultFile, options: .atomic)
    }

    // MARK: Ro'yxat

    static func loadIndex(key: SymmetricKey) throws -> [VideoItem] {
        guard files.fileExists(atPath: indexFile.path) else { return [] }
        let data = try EncryptedBlob.open(Data(contentsOf: indexFile), key: key)
        return try JSONDecoder().decode([VideoItem].self, from: data)
    }

    static func saveIndex(_ items: [VideoItem], key: SymmetricKey) throws {
        let data = try EncryptedBlob.seal(JSONEncoder().encode(items), key: key)
        try data.write(to: indexFile, options: .atomic)
    }

    static func videoFile(_ id: UUID) -> URL {
        videos.appendingPathComponent(id.uuidString + ".vid")
    }

    static func deleteVideo(_ id: UUID) throws {
        try files.removeItem(at: videoFile(id))
    }

    // MARK: Navbat

    static func pendingFile(_ item: PendingVideo) -> URL {
        pending.appendingPathComponent(item.id.uuidString).appendingPathExtension(item.fileExtension)
    }

    private static func pendingInfo(_ id: UUID) -> URL {
        pending.appendingPathComponent(id.uuidString + ".json")
    }

    static func addPending(_ item: PendingVideo, from location: URL) throws {
        try prepare()
        try files.moveItem(at: location, to: pendingFile(item))
        try JSONEncoder().encode(item).write(to: pendingInfo(item.id), options: .atomic)
    }

    static func nextPending() -> PendingVideo? {
        let urls = (try? files.contentsOfDirectory(at: pending, includingPropertiesForKeys: nil)) ?? []
        return urls.lazy
            .filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(PendingVideo.self, from: Data(contentsOf: $0)) }
            .first
    }

    static func removePending(_ item: PendingVideo) {
        try? files.removeItem(at: pendingInfo(item.id))
        try? files.removeItem(at: pendingFile(item))
    }

    // MARK: Joy

    static func size(of url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    static var freeSpace: Int64 {
        let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }
}
