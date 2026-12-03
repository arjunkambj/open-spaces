import CommonCrypto
import CryptoKit
import Foundation
import SpacesDomain

/// Locks and unlocks files with a key made from the user's passphrase, so the storage
/// company holds only bytes it cannot read.
///
/// A locked file is the four ASCII bytes `SPL1`, then an AES-GCM sealed box: a 12-byte nonce,
/// the locked bytes and a 16-byte tag. The file's key in the bucket (UTF-8) is sealed in as
/// authenticated data, so a locked file copied to another key does not unlock there. The key is PBKDF2-HMAC-SHA256 of the passphrase with the
/// bucket's salt, 600,000 rounds, 32 bytes. Making the key takes a good fraction of a second,
/// so keep a `CloudLock` instead of making it again.
struct CloudLock: Sendable {
  private let key: SymmetricKey

  static let magic = Data("SPL1".utf8)
  static let rounds: UInt32 = 600_000
  static let saltLength = 16
  /// What `check` in the manifest holds, locked.
  static let checkText = Data("spaces".utf8)

  /// Makes the key from `passphrase` and `salt`. Slow on purpose.
  init(passphrase: String, salt: Data) throws {
    let password = Array(passphrase.utf8)
    var derived = [UInt8](repeating: 0, count: 32)
    let status = salt.withUnsafeBytes { saltBytes in
      password.withUnsafeBufferPointer { passwordBytes in
        CCKeyDerivationPBKDF(
          CCPBKDFAlgorithm(kCCPBKDF2),
          passwordBytes.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) },
          password.count,
          saltBytes.bindMemory(to: UInt8.self).baseAddress,
          salt.count,
          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
          CloudLock.rounds,
          &derived,
          derived.count
        )
      }
    }
    guard status == kCCSuccess else {
      throw SpacesError.cloud("The key could not be made from your passphrase.")
    }
    key = SymmetricKey(data: derived)
  }

  /// A new random salt.
  static func newSalt() -> Data {
    SymmetricKey(size: SymmetricKeySize(bitCount: saltLength * 8)).withUnsafeBytes { Data($0) }
  }

  /// `data`, locked for the bucket key `name`.
  func lock(_ data: Data, for name: String) throws -> Data {
    guard let combined = try? AES.GCM.seal(data, using: key, authenticating: Data(name.utf8)).combined else {
      throw SpacesError.cloud("A file could not be locked with your passphrase.")
    }
    return CloudLock.magic + combined
  }

  /// The bytes inside a file locked for the bucket key `name`. `nil` when the file is not
  /// locked with this key, was changed after it was locked, or was locked for another name.
  func unlock(_ data: Data, for name: String) -> Data? {
    guard data.count > CloudLock.magic.count, data.prefix(CloudLock.magic.count) == CloudLock.magic,
      let box = try? AES.GCM.SealedBox(combined: data.dropFirst(CloudLock.magic.count))
    else { return nil }
    return try? AES.GCM.open(box, using: key, authenticating: Data(name.utf8))
  }

  /// `checkText` locked, for the manifest.
  func check() throws -> Data {
    try lock(CloudLock.checkText, for: BucketManifest.key)
  }

  /// Whether `check` (from the manifest) was locked with this key.
  func opens(check: Data) -> Bool {
    unlock(check, for: BucketManifest.key) == CloudLock.checkText
  }
}
