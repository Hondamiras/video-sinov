import CryptoKit
import XCTest
@testable import VaultCore

final class VaultCoreTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    // MARK: Parol

    func testPasswordUnlocksAndWrongOneDoesNot() throws {
        let made = try KeyVault.create(password: "To'g'ri parol", rounds: 1000)
        let stored = try JSONDecoder().decode(KeyVault.self, from: JSONEncoder().encode(made.vault))
        XCTAssertEqual(try stored.unlock(password: "To'g'ri parol"), made.key)
        XCTAssertThrowsError(try stored.unlock(password: "boshqa")) {
            XCTAssertEqual($0 as? VaultError, .wrongSecret)
        }
    }

    func testRecoveryCodeResetsPassword() throws {
        var made = try KeyVault.create(password: "eski", rounds: 1000)
        let typed = made.recoveryCode.lowercased().replacingOccurrences(of: "-", with: " ")
        XCTAssertEqual(try made.vault.resetPassword(recoveryCode: typed, newPassword: "yangi"), made.key)
        XCTAssertEqual(try made.vault.unlock(password: "yangi"), made.key)
        XCTAssertThrowsError(try made.vault.unlock(password: "eski"))
        XCTAssertThrowsError(try made.vault.unlock(recoveryCode: "AAAAA-AAAAA-AAAAA-AAAAA-AAAAA"))
    }

    // MARK: Video

    private func encrypted(size: Int, key: SymmetricKey) throws -> (plain: Data, url: URL) {
        let plain = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 256) })
        let source = folder.appendingPathComponent("source-\(size)")
        let target = folder.appendingPathComponent("target-\(size)")
        try plain.write(to: source)
        try EncryptedVideo.encrypt(from: source, to: target, key: key, chunkSize: 1000)
        return (plain, target)
    }

    func testReadsWholeFileAndRandomRanges() throws {
        let key = SymmetricKey(size: .bits256)
        for size in [1, 999, 1000, 1001, 10_000, 12_345] {
            let (plain, url) = try encrypted(size: size, key: key)
            let reader = try EncryptedVideoReader(url: url, key: key)
            XCTAssertEqual(reader.size, Int64(size))
            XCTAssertEqual(try reader.read(offset: 0, length: size + 50), plain)
            XCTAssertEqual(try reader.read(offset: Int64(size), length: 10), Data())
            for _ in 0..<100 {
                let from = Int.random(in: 0..<size)
                let length = Int.random(in: 1...3000)
                XCTAssertEqual(
                    try reader.read(offset: Int64(from), length: length),
                    plain.subdata(in: from..<min(size, from + length))
                )
            }
        }
    }

    func testPlainBytesAreNotVisible() throws {
        let key = SymmetricKey(size: .bits256)
        let (plain, url) = try encrypted(size: 5000, key: key)
        let raw = try Data(contentsOf: url)
        XCTAssertNil(raw.range(of: plain.subdata(in: 100..<132)))
    }

    func testWrongKeyChangedByteAndCutFileAreRejected() throws {
        let key = SymmetricKey(size: .bits256)
        let (_, url) = try encrypted(size: 5000, key: key)

        let other = try EncryptedVideoReader(url: url, key: SymmetricKey(size: .bits256))
        XCTAssertThrowsError(try other.read(offset: 0, length: 10))

        let raw = try Data(contentsOf: url)
        var changed = raw
        changed[2000] ^= 1
        try changed.write(to: url)
        let reader = try EncryptedVideoReader(url: url, key: key)
        XCTAssertThrowsError(try reader.read(offset: 0, length: 5000))

        try raw.dropLast(1).write(to: url)
        XCTAssertThrowsError(try EncryptedVideoReader(url: url, key: key))
    }

    func testEmptyFileIsRejected() throws {
        XCTAssertThrowsError(try encrypted(size: 0, key: SymmetricKey(size: .bits256)))
    }

    func testBlobRoundTrip() throws {
        let key = SymmetricKey(size: .bits256)
        let box = try EncryptedBlob.seal(Data("nom".utf8), key: key)
        XCTAssertEqual(try EncryptedBlob.open(box, key: key), Data("nom".utf8))
        XCTAssertThrowsError(try EncryptedBlob.open(box, key: SymmetricKey(size: .bits256)))
    }
}
