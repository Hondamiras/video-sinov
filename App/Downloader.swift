import Foundation

/// Yuklashni iOS'ning o'ziga topshiradi: ekran o'chsa yoki boshqa ilovaga
/// o'tilsa ham davom etadi. Ilova surib yopilsa, iOS yuklashni to'xtatadi.
final class Downloader: NSObject, URLSessionDownloadDelegate {
    enum Outcome {
        case saved
        case failed(message: String, resumeData: Data?)
    }

    var onProgress: ((_ received: Int64, _ expected: Int64) -> Void)?
    var onFinish: ((Outcome) -> Void)?
    /// Faqat asosiy oqimdan ishlatiladi.
    var backgroundCompletion: (() -> Void)?

    /// Faqat URLSession navbatidan ishlatiladi.
    private var outcomes: [Int: Outcome] = [:]

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: "video-sinov.downloads")
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    /// Oldingi ishga tushirishdan qolgan yuklashga qayta ulanadi.
    func reconnect(_ found: @escaping (Bool) -> Void) {
        session.getAllTasks { tasks in
            found(tasks.contains { $0.state == .running || $0.state == .suspended })
        }
    }

    func start(_ url: URL) {
        session.downloadTask(with: url).resume()
    }

    func resume(_ data: Data) {
        session.downloadTask(withResumeData: data).resume()
    }

    func cancel() {
        session.getAllTasks { $0.forEach { $0.cancel() } }
    }

    // MARK: URLSessionDownloadDelegate

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        onProgress?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL
    ) {
        // Bu funksiya tugashi bilan iOS vaqtincha faylni o'chiradi, shuning uchun darhol ko'chiramiz.
        outcomes[downloadTask.taskIdentifier] = store(downloadTask, location)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let stored = outcomes.removeValue(forKey: task.taskIdentifier)
        if let error = error as NSError? {
            let data = error.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
            let cancelled = error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled
            let message = cancelled ? "Yuklash to'xtatildi." : "Yuklab bo'lmadi: \(error.localizedDescription)"
            onFinish?(.failed(message: message, resumeData: data))
        } else {
            onFinish?(stored ?? .failed(message: "Video saqlanmadi.", resumeData: nil))
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            self.backgroundCompletion?()
            self.backgroundCompletion = nil
        }
    }

    // MARK: Javobni tekshirish

    private func store(_ task: URLSessionDownloadTask, _ location: URL) -> Outcome {
        func fail(_ message: String) -> Outcome { .failed(message: message, resumeData: nil) }

        guard let response = task.response as? HTTPURLResponse else { return fail("Sayt javob bermadi.") }
        guard (200..<300).contains(response.statusCode) else {
            return fail("Sayt videoni bermadi (xato \(response.statusCode)).")
        }
        let mime = response.mimeType?.lowercased() ?? ""
        if mime.contains("mpegurl") {
            return fail("Bu bo'laklab beriladigan video (HLS). Sinov ilovasi uni hali yuklamaydi.")
        }
        if mime.hasPrefix("text/") {
            return fail("Bu sayt sahifasi, video faylning o'zi emas. Sinovga to'g'ridan-to'g'ri video havolasi kerak.")
        }

        let names = [response.suggestedFilename, task.originalRequest?.url?.lastPathComponent].compactMap { $0 }
        let known = ["mp4", "m4v", "mov"]
        let byMime = ["video/mp4": "mp4", "video/x-m4v": "m4v", "video/quicktime": "mov"]
        let byName = names.map { ($0 as NSString).pathExtension.lowercased() }.first { known.contains($0) }
        guard let fileExtension = byName ?? byMime[mime] else {
            return fail("iPhone bu turdagi faylni ocholmaydi (\(mime.isEmpty ? "noma'lum" : mime)). MP4 yoki MOV kerak.")
        }

        let title = names.first.map { ($0 as NSString).deletingPathExtension } ?? "Video"
        do {
            let item = PendingVideo(id: UUID(), title: title, fileExtension: fileExtension)
            try Storage.addPending(item, from: location)
            return .saved
        } catch {
            return fail("Telefonga saqlab bo'lmadi: \(error.localizedDescription)")
        }
    }
}
