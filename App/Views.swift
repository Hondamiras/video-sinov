import AVKit
import CryptoKit
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            switch model.stage {
            case .setup: SetupView()
            case let .showCode(_, _, code): RecoveryCodeView(code: code)
            case .locked: UnlockView()
            case let .open(key):
                ZStack {
                    LibraryView()
                    if let item = model.playing {
                        PlayerScreen(item: item, key: key) { model.playing = nil }
                    }
                }
            }
        }
        .alert("Xabar", isPresented: Binding(
            get: { model.message != nil },
            set: { if !$0 { model.message = nil } }
        )) {
            Button("Tushunarli", role: .cancel) {}
        } message: {
            Text(model.message ?? "")
        }
    }
}

private let minimumPassword = 6

private struct NewPasswordFields: View {
    @Binding var first: String
    @Binding var second: String

    var body: some View {
        SecureField("Yangi parol (kamida \(minimumPassword) belgi)", text: $first)
            .textContentType(.newPassword)
        SecureField("Parolni takrorlang", text: $second)
            .textContentType(.newPassword)
        if !second.isEmpty, first != second {
            Text("Parollar bir xil emas").font(.footnote).foregroundStyle(.red)
        }
    }

    static func valid(_ first: String, _ second: String) -> Bool {
        first.count >= minimumPassword && first == second
    }
}

struct SetupView: View {
    @EnvironmentObject private var model: AppModel
    @State private var first = ""
    @State private var second = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NewPasswordFields(first: $first, second: $second)
                } footer: {
                    Text("Videolar shu parol bilan shifrlanadi. Uzunroq parol xavfsizroq.")
                }
                Button(model.busy ? "Kuting…" : "Davom etish") {
                    Task { await model.create(password: first) }
                }
                .disabled(model.busy || !NewPasswordFields.valid(first, second))
            }
            .navigationTitle("Parol qo'ying")
        }
    }
}

struct RecoveryCodeView: View {
    @EnvironmentObject private var model: AppModel
    let code: String
    @State private var saved = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(code)
                        .font(.system(.title3, design: .monospaced).bold())
                        .textSelection(.enabled)
                        .padding(.vertical, 8)
                } footer: {
                    Text("Bu kodni qog'ozga yozib qo'ying, u boshqa ko'rsatilmaydi. Parolni ham, kodni ham yo'qotsangiz, videolarni hech kim ocholmaydi.")
                }
                Toggle("Kodni yozib oldim", isOn: $saved)
                Button("Ilovani ochish") { model.confirmCodeSaved() }.disabled(!saved)
            }
            .navigationTitle("Tiklash kodi")
        }
    }
}

struct UnlockView: View {
    @EnvironmentObject private var model: AppModel
    @State private var password = ""
    @State private var forgot = false

    var body: some View {
        NavigationStack {
            Form {
                SecureField("Parol", text: $password)
                    .textContentType(.password)
                    .submitLabel(.go)
                    .onSubmit(unlock)
                Button(model.busy ? "Kuting…" : "Ochish", action: unlock)
                    .disabled(model.busy || password.isEmpty)
                Button("Parolni unutdim") { forgot = true }
            }
            .navigationTitle("Qulflangan")
            .navigationDestination(isPresented: $forgot) { ResetView() }
        }
    }

    private func unlock() {
        guard !model.busy, !password.isEmpty else { return }
        let typed = password
        password = ""
        Task { await model.unlock(password: typed) }
    }
}

struct ResetView: View {
    @EnvironmentObject private var model: AppModel
    @State private var code = ""
    @State private var first = ""
    @State private var second = ""

    var body: some View {
        Form {
            TextField("Tiklash kodi", text: $code)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            NewPasswordFields(first: $first, second: $second)
            Button(model.busy ? "Kuting…" : "Yangi parol qo'yish") {
                Task { await model.reset(code: code, newPassword: first) }
            }
            .disabled(model.busy || code.isEmpty || !NewPasswordFields.valid(first, second))
        }
        .navigationTitle("Parolni tiklash")
    }
}

struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var link = ""

    var body: some View {
        NavigationStack {
            List {
                Section("Yangi video") {
                    HStack {
                        TextField("https://…", text: $link)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        PasteButton(payloadType: String.self) { texts in
                            let text = texts.first ?? ""
                            Task { @MainActor in link = text }
                        }
                        .labelStyle(.iconOnly)
                    }
                    downloadStatus
                }
                Section("Videolar") {
                    if model.items.isEmpty {
                        Text("Hali video yo'q").foregroundStyle(.secondary)
                    }
                    ForEach(model.items) { item in
                        Button { model.playing = item } label: { row(item) }
                            .swipeActions {
                                Button("O'chirish", role: .destructive) { model.delete(item) }
                            }
                    }
                }
            }
            .navigationTitle("Video sinov")
            .toolbar {
                Button { model.lock() } label: { Image(systemName: "lock") }
                    .accessibilityLabel("Qulflash")
            }
        }
    }

    @ViewBuilder private var downloadStatus: some View {
        if let progress = model.download {
            VStack(alignment: .leading) {
                if let fraction = progress.fraction {
                    ProgressView(value: min(fraction, 1))
                } else {
                    ProgressView()
                }
                Text("Yuklanmoqda: \(bytes(progress.received))"
                    + (progress.expected > 0 ? " / \(bytes(progress.expected))" : ""))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button("To'xtatish", role: .destructive) { model.downloader.cancel() }
        } else {
            Button("Yuklash") {
                model.startDownload(link)
            }
            .disabled(link.isEmpty)
            if model.resumeData != nil {
                Button("To'xtagan joyidan davom ettirish") { model.resumeDownload() }
            }
        }
        if let value = model.encrypting {
            ProgressView("Shifrlanmoqda…", value: min(value, 1))
        }
    }

    private func row(_ item: VideoItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.title).foregroundStyle(.primary).lineLimit(2)
            Text("\(time(item.duration)) · \(bytes(item.size))").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    private func time(_ seconds: Double) -> String {
        let total = Int(seconds)
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

struct PlayerScreen: View {
    let item: VideoItem
    let key: SymmetricKey
    let close: () -> Void
    @State private var vault: VaultPlayer?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Yopish", action: close)
                Spacer()
                Text(item.title).lineLimit(1).foregroundStyle(.white)
            }
            .padding()
            if let vault {
                PlayerView(player: vault.player)
            } else {
                Spacer()
            }
        }
        .background(Color.black.ignoresSafeArea())
        .onAppear {
            guard vault == nil else { return }
            // Jim rejim yoqilgan bo'lsa ham ovoz chiqsin.
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
            vault = VaultPlayer(item: item, key: key)
            vault?.player.play()
        }
    }
}

private struct PlayerView: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = false
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: ()) {
        controller.player?.pause()
        controller.player?.replaceCurrentItem(with: nil)
        controller.player = nil
    }
}
