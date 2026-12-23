import CommonCrypto
import CryptoKit
import Foundation

public enum VaultError: Error, Equatable {
    case wrongSecret
    case damagedFile
    case emptyFile
    case keyDerivationFailed
}

/// Videolarni ochadigan asosiy kalit tasodifiy yaratiladi. Bu yerda uning ikki
/// qulflangan nusxasi turadi: biri parol bilan, biri tiklash kodi bilan ochiladi.
/// Parolning o'zi hech qayerda saqlanmaydi.
public struct KeyVault: Codable {
    private struct Lock: Codable {
        let salt: Data
        let rounds: UInt32
        let box: Data
    }

    private var password: Lock
    private let recovery: Lock

    public static let defaultRounds: UInt32 = 600_000

    public static func create(password: String, rounds: UInt32 = defaultRounds) throws
        -> (vault: KeyVault, key: SymmetricKey, recoveryCode: String) {
        let key = SymmetricKey(size: .bits256)
        let code = makeRecoveryCode()
        let vault = KeyVault(
            password: try seal(key, with: normalizePassword(password), rounds: rounds),
            recovery: try seal(key, with: normalizeCode(code), rounds: rounds)
        )
        return (vault, key, code)
    }

    public func unlock(password secret: String) throws -> SymmetricKey {
        try Self.open(password, with: Self.normalizePassword(secret))
    }

    public func unlock(recoveryCode: String) throws -> SymmetricKey {
        try Self.open(recovery, with: Self.normalizeCode(recoveryCode))
    }

    /// Tiklash kodi bilan yangi parol qo'yadi. Videolar qayta shifrlanmaydi.
    public mutating func resetPassword(recoveryCode: String, newPassword: String) throws -> SymmetricKey {
        let key = try unlock(recoveryCode: recoveryCode)
        password = try Self.seal(key, with: Self.normalizePassword(newPassword), rounds: password.rounds)
        return key
    }

    // MARK: - Ichki qism

    private static func seal(_ key: SymmetricKey, with secret: String, rounds: UInt32) throws -> Lock {
        let salt = randomBytes(16)
        let wrapping = try deriveKey(secret, salt: salt, rounds: rounds)
        let raw = key.withUnsafeBytes { Data($0) }
        guard let box = try AES.GCM.seal(raw, using: wrapping).combined else {
            throw VaultError.keyDerivationFailed
        }
        return Lock(salt: salt, rounds: rounds, box: box)
    }

    private static func open(_ lock: Lock, with secret: String) throws -> SymmetricKey {
        let wrapping = try deriveKey(secret, salt: lock.salt, rounds: lock.rounds)
        do {
            let raw = try AES.GCM.open(AES.GCM.SealedBox(combined: lock.box), using: wrapping)
            return SymmetricKey(data: raw)
        } catch {
            throw VaultError.wrongSecret
        }
    }

    private static func deriveKey(_ secret: String, salt: Data, rounds: UInt32) throws -> SymmetricKey {
        let saltBytes = [UInt8](salt)
        var output = [UInt8](repeating: 0, count: 32)
        let status = CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2),
            secret, secret.utf8.count,
            saltBytes, saltBytes.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
            rounds,
            &output, output.count
        )
        guard status == Int32(kCCSuccess) else { throw VaultError.keyDerivationFailed }
        return SymmetricKey(data: output)
    }

    private static func normalizePassword(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping
    }

    private static func normalizeCode(_ text: String) -> String {
        String(text.uppercased().filter { alphabet.contains($0) })
    }

    /// 0/O va 1/I yo'q: qog'ozdan ko'chirganda adashtirmaslik uchun.
    private static let alphabet = Array("23456789ABCDEFGHJKLMNPQRSTUVWXYZ")

    private static func makeRecoveryCode() -> String {
        (0..<5).map { _ in
            String((0..<5).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] })
        }.joined(separator: "-")
    }
}

func randomBytes(_ count: Int) -> Data {
    SymmetricKey(size: SymmetricKeySize(bitCount: count * 8)).withUnsafeBytes { Data($0) }
}
