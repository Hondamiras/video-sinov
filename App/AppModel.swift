import AVFoundation
import CryptoKit
import SwiftUI
import UIKit
import VaultCore

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    enum Stage {
        case setup
        /// Kalit faqat foydalanuvchi kodni yozib olganini tasdiqlagach saqlanadi.
        case showCode(vault: KeyVault, key: SymmetricKey, code: String)
        case locked
        case open(SymmetricKey)
    }

    struct Progress: Equatable {
        var received: Int64 = 0
        var expected: Int64 = 0
        var fraction: Double? { expected > 0 ? Double(received) / Double(expected) : nil }
    }

    @Published private(set) var stage: Stage = .setup
    @Published private(set) var items: [VideoItem] = []
    @Published private(set) var download: Progress?
    @Published private(set) var encrypting: Double?
    @Published private(set) var resumeData: Data?
    @Published private(set) var busy = false
    @Published var playing: VideoItem?
    @Published var message: String?

    let downloader = Downloader()
    private var processing = false
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var started = false

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        do {
            try Storage.prepare()
        } catch {
            message = "Ilova papkasi ochilmadi: \(error.localizedDescription)"
        }
        stage = Storage.hasVault ? .locked : .setup

        downloader.onProgress = { received, expected in
            Task { @MainActor in
                let model = AppModel.shared
                // Kechikkan xabar tugagan yuklashni qayta "tiriltirmasin".
                if model.download != nil { model.download = Progress(received: received, expected: expected) }
            }
        }
        downloader.onFinish = { outcome in
            Task { @MainActor in AppModel.shared.downloadFinished(outcome) }
        }
        downloader.reconnect { active in
            Task { @MainActor in
                if active, AppModel.shared.download == nil { AppModel.shared.download = Progress() }
            }
        }
    }

    // MARK: - Parol

    func create(password: String) async {
        busy = true
        defer { busy = false }
        do {
            let made = try await Task.detached { try KeyVault.create(password: password) }.value
            stage = .showCode(vault: made.vault, key: made.key, code: made.recoveryCode)
        } catch {
            message = "Parol o'rnatilmadi: \(error.localizedDescription)"
        }
    }

    func confirmCodeSaved() {
        guard case let .showCode(vault, key, _) = stage else { return }
        do {
            try Storage.saveVault(vault)
            open(key)
        } catch {
            message = "Parol saqlanmadi: \(error.localizedDescription)"
        }
    }

    func unlock(password: String) async {
        await unlock(wrong: "Parol noto'g'ri.") {
            try Storage.loadVault().unlock(password: password)
        }
    }

    func reset(code: String, newPassword: String) async {
        await unlock(wrong: "Tiklash kodi noto'g'ri.") {
            var vault = try Storage.loadVault()
            let key = try vault.resetPassword(recoveryCode: code, newPassword: newPassword)
            try Storage.saveVault(vault)
            return key
        }
    }

    private func unlock(wrong: String, _ work: @escaping @Sendable () throws -> SymmetricKey) async {
        busy = true
        defer { busy = false }
        do {
            let key = try await Task.detached { try work() }.value
            // Kalit hisoblanayotganda ilova yopilgan bo'lsa, qulfda qolamiz.
            guard UIApplication.shared.applicationState != .background else { return }
            open(key)
        } catch VaultError.wrongSecret {
            message = wrong
        } catch {
            message = "Ochib bo'lmadi: \(error.localizedDescription)"
        }
    }

    private func open(_ key: SymmetricKey) {
        do {
            items = try Storage.loadIndex(key: key)
            stage = .open(key)
            Task { await processPending() }
        } catch {
            message = "Videolar ro'yxati ochilmadi: \(error.localizedDescription)"
        }
    }

    func lock() {
        guard case .open = stage else { return }
        playing = nil
        items = []
        stage = .locked
    }

    // MARK: - Yuklash

    func startDownload(_ text: String) {
        let link = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host != nil else {
            message = "Havola noto'g'ri. U https:// bilan boshlanishi kerak."
            return
        }
        guard download == nil else { return }
        resumeData = nil
        download = Progress()
        downloader.start(url)
    }

    func resumeDownload() {
        guard let data = resumeData, download == nil else { return }
        resumeData = nil
        download = Progress()
        downloader.resume(data)
    }

    private func downloadFinished(_ outcome: Downloader.Outcome) {
        download = nil
        switch outcome {
        case .saved:
            Task { await processPending() }
        case let .failed(text, data):
            message = text
            resumeData = data
        }
    }

    /// Yuklangan videolarni shifrlab, ochiq nusxasini o'chiradi.
    private func processPending() async {
        guard !processing else { return }
        processing = true
        beginBackgroundTime()
        defer {
            processing = false
            encrypting = nil
            endBackgroundTime()
        }
        while case let .open(key) = stage, let item = Storage.nextPending() {
            do {
                try await encrypt(item, key: key)
            } catch {
                message = "Video shifrlanmadi: \(error.localizedDescription) Ilova keyingi ochilganda qayta uriniladi."
                return
            }
        }
    }

    /// iOS'dan fonda biroz qo'shimcha vaqt so'raydi. Vaqt tugaganda uni qaytarmasak,
    /// iOS ilovani majburan yopadi.
    private func beginBackgroundTime() {
        backgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTime() }
        }
    }

    private func endBackgroundTime() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func encrypt(_ item: PendingVideo, key: SymmetricKey) async throws {
        encrypting = 0
        let source = Storage.pendingFile(item)
        let asset = AVURLAsset(url: source)
        guard let (playable, duration) = try? await asset.load(.isPlayable, .duration), playable else {
            Storage.removePending(item)
            message = "\"\(item.title)\" buzilgan yoki iPhone uni ocholmaydi."
            return
        }
        let size = Storage.size(of: source)
        guard Storage.freeSpace > size + 200_000_000 else { throw CocoaError(.fileWriteOutOfSpace) }

        let target = Storage.videoFile(item.id)
        try await Task.detached(priority: .userInitiated) {
            var shown = 0.0
            try EncryptedVideo.encrypt(from: source, to: target, key: key) { value in
                guard value - shown >= 0.01 else { return }
                shown = value
                Task { @MainActor in
                    if AppModel.shared.encrypting != nil { AppModel.shared.encrypting = value }
                }
            }
        }.value

        // Shifrlash paytida ilova qulflangan bo'lishi mumkin, shuning uchun ro'yxat diskdan olinadi.
        var all = try Storage.loadIndex(key: key).filter { $0.id != item.id }
        let seconds = duration.seconds.isFinite ? duration.seconds : 0
        all.insert(VideoItem(
            id: item.id, title: item.title, fileExtension: item.fileExtension,
            size: size, duration: seconds, added: Date()
        ), at: 0)
        try Storage.saveIndex(all, key: key)
        Storage.removePending(item)
        if case .open = stage { items = all }
    }

    // MARK: - Ro'yxat

    func delete(_ item: VideoItem) {
        guard case let .open(key) = stage else { return }
        let rest = items.filter { $0.id != item.id }
        do {
            try Storage.saveIndex(rest, key: key)
            items = rest
            try Storage.deleteVideo(item.id)
        } catch {
            message = "O'chirib bo'lmadi: \(error.localizedDescription)"
        }
    }
}
