import CryptoKit
import Foundation

/// Shifrlangan video fayl bo'laklardan iborat, har biri alohida shifrlangan.
/// Shuning uchun pleyer butun kinoni ochmasdan istalgan joyiga o'ta oladi.
///
///     sarlavha (32 bayt): "VID1" | bo'lak hajmi u32 | asl hajm u64 | salt 16 bayt
///     keyin bo'laklar:    shifrlangan matn | 16 baytli tekshiruv belgisi
///
/// Har shifrlashda yangi salt olinadi, ya'ni kalit ham yangi bo'ladi. Shu sabab
/// bo'lak raqamini nonce sifatida ishlatish xavfsiz.
public enum EncryptedVideo {
    static let magic = Data("VID1".utf8)
    static let headerSize = 32
    static let tagSize = 16
    static let maxChunkSize = 4 * 1024 * 1024
    public static let defaultChunkSize = 256 * 1024

    public static func encrypt(
        from source: URL,
        to destination: URL,
        key: SymmetricKey,
        chunkSize: Int = defaultChunkSize,
        progress: (Double) -> Void = { _ in }
    ) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let size = try input.seekToEnd()
        try input.seek(toOffset: 0)
        guard size > 0 else { throw VaultError.emptyFile }

        let salt = randomBytes(16)
        var header = magic
        header.append(littleEndian(UInt32(chunkSize)))
        header.append(littleEndian(size))
        header.append(salt)
        let fileKey = deriveFileKey(key, salt: salt)

        let files = FileManager.default
        let partial = destination.appendingPathExtension("tmp")
        try? files.removeItem(at: partial)
        guard files.createFile(atPath: partial.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }

        do {
            let output = try FileHandle(forWritingTo: partial)
            defer { try? output.close() }
            try output.write(contentsOf: header)

            var done: UInt64 = 0
            var index: UInt64 = 0
            while done < size {
                try autoreleasepool {
                    let expected = Int(min(UInt64(chunkSize), size - done))
                    guard let plain = try input.read(upToCount: expected), plain.count == expected else {
                        throw VaultError.damagedFile
                    }
                    let box = try AES.GCM.seal(plain, using: fileKey, nonce: nonce(index), authenticating: header)
                    try output.write(contentsOf: box.ciphertext)
                    try output.write(contentsOf: box.tag)
                    done += UInt64(expected)
                    index += 1
                }
                progress(Double(done) / Double(size))
            }
            try output.synchronize()
        } catch {
            try? files.removeItem(at: partial)
            throw error
        }

        try? files.removeItem(at: destination)
        try files.moveItem(at: partial, to: destination)
    }

    static func deriveFileKey(_ key: SymmetricKey, salt: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: key, salt: salt, info: Data("video-file".utf8), outputByteCount: 32
        )
    }

    static func nonce(_ index: UInt64) throws -> AES.GCM.Nonce {
        try AES.GCM.Nonce(data: Data(repeating: 0, count: 4) + littleEndian(index))
    }

    static func littleEndian<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    static func number(_ bytes: [UInt8]) -> UInt64 {
        bytes.reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }
}

/// Shifrlangan videoning kerakli joyini o'qiydi. Bir vaqtda bitta oqimdan ishlating.
public final class EncryptedVideoReader {
    public let size: Int64

    private let handle: FileHandle
    private let header: Data
    private let chunkSize: Int64
    private let key: SymmetricKey
    private var cached: (index: Int64, data: Data)?

    public init(url: URL, key: SymmetricKey) throws {
        let handle = try FileHandle(forReadingFrom: url)
        guard let header = try handle.read(upToCount: EncryptedVideo.headerSize),
              header.count == EncryptedVideo.headerSize else { throw VaultError.damagedFile }
        let bytes = [UInt8](header)
        let chunk = EncryptedVideo.number(Array(bytes[4..<8]))
        let plain = EncryptedVideo.number(Array(bytes[8..<16]))
        guard Data(bytes[0..<4]) == EncryptedVideo.magic,
              chunk > 0, chunk <= UInt64(EncryptedVideo.maxChunkSize),
              plain > 0, plain < UInt64(1) << 50 else { throw VaultError.damagedFile }

        let chunks = (plain + chunk - 1) / chunk
        let expected = UInt64(EncryptedVideo.headerSize) + plain + chunks * UInt64(EncryptedVideo.tagSize)
        guard try handle.seekToEnd() == expected else { throw VaultError.damagedFile }

        self.handle = handle
        self.header = header
        self.chunkSize = Int64(chunk)
        self.size = Int64(plain)
        self.key = EncryptedVideo.deriveFileKey(key, salt: Data(bytes[16..<32]))
    }

    deinit { try? handle.close() }

    /// `offset` dan boshlab ko'pi bilan `length` bayt qaytaradi (fayl oxirida kamroq).
    public func read(offset: Int64, length: Int) throws -> Data {
        guard offset >= 0, length > 0, offset < size else { return Data() }
        let end = min(size, offset + Int64(length))
        var result = Data()
        var position = offset
        while position < end {
            let index = position / chunkSize
            let chunk = try loadChunk(index)
            let from = Int(position - index * chunkSize)
            let to = Int(min(Int64(chunk.count), end - index * chunkSize))
            result.append(chunk.subdata(in: from..<to))
            position = index * chunkSize + Int64(to)
        }
        return result
    }

    private func loadChunk(_ index: Int64) throws -> Data {
        if let cached, cached.index == index { return cached.data }
        let tagSize = EncryptedVideo.tagSize
        let plainCount = Int(min(chunkSize, size - index * chunkSize))
        let start = Int64(EncryptedVideo.headerSize) + index * (chunkSize + Int64(tagSize))
        try handle.seek(toOffset: UInt64(start))
        guard let raw = try handle.read(upToCount: plainCount + tagSize),
              raw.count == plainCount + tagSize else { throw VaultError.damagedFile }
        do {
            let box = try AES.GCM.SealedBox(
                nonce: EncryptedVideo.nonce(UInt64(index)),
                ciphertext: raw.prefix(plainCount),
                tag: raw.suffix(tagSize)
            )
            let plain = try AES.GCM.open(box, using: key, authenticating: header)
            cached = (index, plain)
            return plain
        } catch {
            throw VaultError.damagedFile
        }
    }
}

/// Kichik ma'lumotlarni (masalan, video nomlari ro'yxatini) shifrlash.
public enum EncryptedBlob {
    public static func seal(_ data: Data, key: SymmetricKey) throws -> Data {
        guard let box = try AES.GCM.seal(data, using: key).combined else { throw VaultError.damagedFile }
        return box
    }

    public static func open(_ data: Data, key: SymmetricKey) throws -> Data {
        do {
            return try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key)
        } catch {
            throw VaultError.damagedFile
        }
    }
}
