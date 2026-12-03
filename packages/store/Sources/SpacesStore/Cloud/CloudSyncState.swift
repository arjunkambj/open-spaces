import CryptoKit
import Foundation
import SpacesDomain

/// What this Mac last copied to and from the bucket, kept in `<root>/.sync/`:
///
/// - `state.json`: `{"library": "<UUID>", "files": {"<path>": {"etag": "...", "hash": "..."}}}`,
///   one entry per path both sides held the same content for at the end of the last round that
///   copied it. `etag` is the bucket's tag for it; `hash` the SHA-256 (hex) of the local bytes.
/// - `base/<path>`: those local bytes, the starting point when both sides changed since.
///
/// Not safe to share between threads: `BucketCloudStore` uses it from its own queue.
struct CloudSyncState: Codable, Equatable {
  struct Entry: Codable, Equatable {
    var etag: String
    var hash: String
  }

  var library: UUID
  var files: [String: Entry]

  init(library: UUID, files: [String: Entry] = [:]) {
    self.library = library
    self.files = files
  }
}

/// The `.sync` folder.
struct CloudSyncFolder {
  let folder: URL

  init(root: URL) {
    folder = root.appendingPathComponent(".sync", isDirectory: true)
  }

  private var stateFile: URL { folder.appendingPathComponent("state.json") }
  private var baseFolder: URL { folder.appendingPathComponent("base", isDirectory: true) }

  /// The saved state. `nil` when there is none, or it cannot be read: the next round is then a
  /// first round, which merges both sides and deletes nothing.
  func load() throws -> CloudSyncState? {
    guard let (data, _) = try FileAccess.read(stateFile) else { return nil }
    return try? LibraryJSON.decode(CloudSyncState.self, from: data)
  }

  func save(_ state: CloudSyncState) throws {
    try FileAccess.createFolder(folder)
    try FileAccess.writeAtomically(try LibraryJSON.encode(state), to: stateFile)
  }

  /// Forgets everything and starts again with `library` and no entries.
  func reset(library: UUID) throws {
    try FileAccess.remove(folder)
    try save(CloudSyncState(library: library))
  }

  func removeAll() throws {
    try FileAccess.remove(folder)
  }

  /// The content of `path` as of the last copy, or `nil` when none is kept.
  func base(_ path: SyncPath) throws -> Data? {
    try FileAccess.read(baseFile(path))?.data
  }

  func setBase(_ path: SyncPath, _ data: Data?) throws {
    let file = baseFile(path)
    guard let data else {
      try FileAccess.remove(file)
      return
    }
    try FileAccess.createFolder(file.deletingLastPathComponent())
    try FileAccess.writeAtomically(data, to: file)
  }

  private func baseFile(_ path: SyncPath) -> URL {
    // `SyncPath` only ever names a file inside the library: never `..`, never a leading `/`.
    path.key.split(separator: "/").reduce(baseFolder) { $0.appendingPathComponent(String($1)) }
  }
}

/// A file that is copied: a key in the bucket, and a file in the data folder.
enum SyncPath: Hashable, Comparable {
  case words
  case snippets
  case tasks
  case meeting(UUID)

  /// The only top-level files that are copied.
  static let topLevel: [SyncPath] = [.words, .snippets, .tasks]

  /// What the file holds, for a message.
  var label: String {
    switch self {
    case .words: "Your dictionary"
    case .snippets: "Your snippets"
    case .tasks: "Your daily tasks"
    case .meeting(let id): "The meeting \(id.uuidString)"
    }
  }

  /// The key in the bucket, which is also the path inside the data folder.
  var key: String {
    switch self {
    case .words: FolderLayout.words
    case .snippets: FolderLayout.snippets
    case .tasks: FolderLayout.tasks
    case .meeting(let id): "\(FolderLayout.meetings)/\(id.uuidString)/\(FolderLayout.meetingFile)"
    }
  }

  /// The path a bucket key stands for, or `nil` for any key that is not one of ours (the
  /// manifest, `shared/`, or anything else). Only these exact spellings count, so no key
  /// can ever point outside the data folder.
  init?(key: String) {
    if let top = SyncPath.topLevel.first(where: { $0.key == key }) {
      self = top
      return
    }
    let parts = key.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0] == FolderLayout.meetings, parts[2] == FolderLayout.meetingFile,
      let id = UUID(uuidString: String(parts[1])), id.uuidString == parts[1]
    else { return nil }
    self = .meeting(id)
  }

  static func < (a: SyncPath, b: SyncPath) -> Bool { a.key < b.key }
}

/// `spaces.json`, the label at the top of the bucket. Always plain JSON, never locked:
/// `{"format":1,"library":"<UUID>","lock":{"salt":"<base64>","check":"<base64>"},"version":1}`.
struct BucketManifest: Codable, Equatable {
  struct Lock: Codable, Equatable {
    /// The salt the key is made with.
    var salt: Data
    /// `CloudLock.checkText`, locked: a passphrase that unlocks it is the right one.
    var check: Data
  }

  static let key = "spaces.json"
  static let currentFormat = 1
  /// The version of the copied files' content that this app reads and writes.
  ///
  /// Bump it whenever a copied model (`DictionaryWord`, `Snippet`, `TaskList` and `DailyTask`,
  /// `Meeting` and everything it holds) gains a field or an enum case. A Mac reads every file into
  /// its own types and writes them back, so an older app would drop what it does not know, and
  /// copy that loss to every Mac. The bucket says the newest version that wrote it; an older app
  /// stops copying until it is updated.
  static let libraryVersion = 1

  var format: Int
  var library: UUID
  var lock: Lock?
  /// `libraryVersion` of the newest app that copied into this bucket. Missing means 0.
  var version: Int?

  init(library: UUID, lock: Lock?) {
    format = BucketManifest.currentFormat
    self.library = library
    self.lock = lock
    version = BucketManifest.libraryVersion
  }

  func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(self)
  }

  /// Reads a manifest. Throws `SpacesError.cloud` when it is not one this version understands.
  static func decode(_ data: Data) throws -> BucketManifest {
    guard let manifest = try? JSONDecoder().decode(BucketManifest.self, from: data) else {
      throw SpacesError.cloud(
        "This bucket holds a spaces.json file that Spaces cannot read. Use an empty bucket instead."
      )
    }
    guard manifest.format <= currentFormat else {
      throw SpacesError.cloud("This bucket was set up by a newer version of Spaces. Update Spaces to use it.")
    }
    return manifest
  }
}

extension Data {
  /// SHA-256 as lower-case hex.
  var sha256Hex: String { SigV4.hex(SHA256.hash(data: self)) }
}
