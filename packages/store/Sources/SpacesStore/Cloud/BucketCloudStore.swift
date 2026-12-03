import Foundation
import SpacesDomain

/// `CloudStore` backed by one bucket that speaks the S3 API (Cloudflare R2, Amazon S3,
/// Backblaze B2...), in the user's own account.
///
/// The bucket holds `spaces.json` (its label, always plain), `dictionary.json`, `snippets.json`,
/// `tasks.json` and `meetings/<ID>/meeting.json` for finished meetings. Anything else in it,
/// `shared/` included, is left alone. What was copied when is kept in `<root>/.sync/`; see
/// `docs/data-format.md`.
///
/// Make one per process, next to the `FileLibrary` of the same folder, and share it.
public actor BucketCloudStore: CloudStore {
  // File work blocks, so it gets a queue of its own instead of the shared pool.
  private let queue: DispatchSerialQueue
  private let layout: FolderLayout
  private let lock: FolderLock
  private let syncFolder: CloudSyncFolder
  private let library: any Library
  private let secrets: any SecretStore
  private let session: URLSession
  /// The key last made from a passphrase, by a fingerprint of the passphrase and salt.
  private var keyCache: (fingerprint: String, lock: CloudLock)?
  /// The call in progress, or the last one. Each call waits for the one before.
  private var tail: Task<Void, Never>?

  /// Runs this store's work on its own queue.
  public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

  /// Copies the library in `root`. `library` must be the one that reads and writes the same
  /// folder; `secrets` holds the storage key and the passphrase. Cheap, and never fails.
  public init(root: URL = SpacesPaths.defaultRoot(), library: any Library, secrets: any SecretStore) {
    let layout = FolderLayout(root: root.standardizedFileURL)
    self.queue = DispatchSerialQueue(label: "dev.openspaces.store.cloud", qos: .utility)
    self.layout = layout
    self.lock = FolderLock(layout: layout)
    self.syncFolder = CloudSyncFolder(root: layout.root)
    self.library = library
    self.secrets = secrets
    self.session = BucketClient.makeSession()
  }

  // MARK: CloudStore

  public func connect(_ cloud: CloudSettings, secretKey: String, passphrase: String?) async throws {
    try await inTurn { try await self.connectNow(cloud, secretKey: secretKey, passphrase: passphrase) }
  }

  public func disconnect() async throws {
    try await inTurn { try await self.disconnectNow() }
  }

  public func sync() async throws -> CloudSyncReport {
    try await inTurn { try await self.round() }
  }

  /// Runs `work` after every call made before it has finished, so two never overlap. An actor
  /// alone does not give that: it lets another call in at every `await`.
  private func inTurn<Result: Sendable>(
    _ work: @escaping @Sendable () async throws -> Result
  ) async throws -> Result {
    let previous = tail
    let task = Task {
      await previous?.value
      return try await work()
    }
    tail = Task { _ = await task.result }
    return try await task.value
  }

  // MARK: Connecting

  private func connectNow(_ given: CloudSettings, secretKey: String, passphrase: String?) async throws {
    var cloud = given
    cloud.endpoint = given.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
    cloud.bucket = given.bucket.trimmingCharacters(in: .whitespacesAndNewlines)
    cloud.region = given.region.trimmingCharacters(in: .whitespacesAndNewlines)
    cloud.accessKeyID = given.accessKeyID.trimmingCharacters(in: .whitespacesAndNewlines)
    let secret = secretKey.trimmingCharacters(in: .whitespacesAndNewlines)
    let passphrase = (passphrase?.isEmpty ?? true) ? nil : passphrase
    let host = try cloud.endpointHost()
    guard !cloud.bucket.isEmpty, !cloud.accessKeyID.isEmpty, !secret.isEmpty else {
      throw SpacesError.cloud("Fill in the bucket's name and both halves of the access key.")
    }
    guard !cloud.bucket.contains(where: { $0 == "/" || $0.isWhitespace }) else {
      throw SpacesError.cloud("A bucket's name has no slashes or spaces. Check the name.")
    }
    guard !cloud.region.isEmpty else {
      throw SpacesError.cloud("Fill in the region. For Cloudflare R2 it is auto.")
    }

    let client = try BucketClient(cloud: cloud, secretKey: secret, session: session)
    try await client.checkAccess()
    let manifest = try await manifestForConnecting(client, passphrase: passphrase)
    if let lock = manifest.lock {
      guard let passphrase else {
        throw SpacesError.cloud("This bucket is locked with a passphrase. Enter it to connect.")
      }
      guard try key(passphrase, salt: lock.salt).opens(check: lock.check) else {
        throw SpacesError.cloud("That passphrase does not unlock this bucket.")
      }
    } else if passphrase != nil {
      throw SpacesError.cloud(
        "This bucket was set up without a passphrase, so its files are not locked. Leave the passphrase empty."
      )
    }

    // Every check passed. Only now is anything saved.
    let previous = try await library.settings().cloud
    cloud.locked = manifest.lock != nil
    let saved = cloud
    try await secrets.setAPIKey(secret, host: host)
    try await secrets.setCloudPassphrase(saved.locked ? passphrase : nil)
    try await library.updateSettings { $0.cloud = saved }
    try syncFolder.reset(library: manifest.library)
    // The key of a bucket this Mac used before, at another address, is not needed any more.
    if let old = try? previous?.endpointHost(), old != host {
      try await secrets.setAPIKey(nil, host: old)
    }
  }

  /// The bucket's manifest. A bucket that has none is set up now: with a lock when
  /// `passphrase` is given.
  private func manifestForConnecting(_ client: BucketClient, passphrase: String?) async throws
    -> BucketManifest
  {
    if let (data, _) = try await client.get(BucketManifest.key) { return try BucketManifest.decode(data) }
    var lock: BucketManifest.Lock?
    if let passphrase {
      let salt = CloudLock.newSalt()
      lock = BucketManifest.Lock(salt: salt, check: try key(passphrase, salt: salt).lock(CloudLock.checkText))
    }
    let manifest = BucketManifest(library: UUID(), lock: lock)
    switch try await client.put(BucketManifest.key, try manifest.encoded(), when: .absent) {
    case .written:
      return manifest
    case .conflict:
      // Another Mac set the bucket up at the same moment. Its manifest is the one.
      guard let (data, _) = try await client.get(BucketManifest.key) else {
        throw SpacesError.cloud("The bucket could not be set up. Try again in a moment.")
      }
      return try BucketManifest.decode(data)
    }
  }

  private func disconnectNow() async throws {
    if let host = try? await library.settings().cloud?.endpointHost() {
      try await secrets.setAPIKey(nil, host: host)
    }
    try await secrets.setCloudPassphrase(nil)
    try await library.updateSettings { $0.cloud = nil }
    try syncFolder.removeAll()
    keyCache = nil
  }

  /// The key for `passphrase` and `salt`, made once and then kept.
  private func key(_ passphrase: String, salt: Data) throws -> CloudLock {
    let fingerprint = (salt + Data([0]) + Data(passphrase.utf8)).sha256Hex
    if let keyCache, keyCache.fingerprint == fingerprint { return keyCache.lock }
    let made = try CloudLock(passphrase: passphrase, salt: salt)
    keyCache = (fingerprint, made)
    return made
  }

  // MARK: One round

  /// What one round works with.
  private struct Context {
    var client: BucketClient
    /// Set when the bucket is locked.
    var lock: CloudLock?
  }

  /// A copied file as it is in the data folder.
  private struct LocalFile {
    var url: URL
    var data: Data
    var hash: String
  }

  private static let bucketChanged = SpacesError.cloud(
    "The bucket was changed or emptied since this Mac connected to it, so nothing was copied. "
      + "Connect again in Settings."
  )

  private func round() async throws -> CloudSyncReport {
    guard let cloud = try await library.settings().cloud else { return CloudSyncReport() }
    guard let secret = try await secrets.apiKey(for: try cloud.endpointHost()) else {
      throw SpacesError.cloud(
        "The secret half of your storage access key is missing. Connect again in Settings."
      )
    }
    let client = try BucketClient(cloud: cloud, secretKey: secret, session: session)

    // A bucket with no label, or another one, is not "everything was deleted": stop here.
    guard let (manifestData, _) = try await client.get(BucketManifest.key) else { throw Self.bucketChanged }
    let manifest = try BucketManifest.decode(manifestData)
    let saved = try syncFolder.load()
    var state = saved ?? CloudSyncState(library: manifest.library)
    guard manifest.library == state.library, (manifest.lock != nil) == cloud.locked else {
      throw Self.bucketChanged
    }
    var context = Context(client: client)
    if let lock = manifest.lock {
      guard let passphrase = try await secrets.cloudPassphrase() else {
        throw SpacesError.cloud(
          "The passphrase for your cloud storage is missing. Connect again in Settings."
        )
      }
      let unlocking = try key(passphrase, salt: lock.salt)
      guard unlocking.opens(check: lock.check) else {
        throw SpacesError.cloud("That passphrase does not unlock this bucket. Connect again in Settings.")
      }
      context.lock = unlocking
    }

    var remote: [SyncPath: String] = [:]
    for object in try await client.list() {
      if let path = SyncPath(key: object.key) { remote[path] = object.etag }
    }
    let (local, skipped) = try readLocal(state)

    var report = CloudSyncReport()
    do {
      for path in Set(remote.keys).union(local.keys).subtracting(skipped).sorted() {
        try await settle(path, local: local[path], remoteTag: remote[path], context, &state, &report)
      }
    } catch {
      // What was done stays done; the next round carries on from there.
      if state != saved { try? syncFolder.save(state) }
      throw error
    }
    if state != saved { try syncFolder.save(state) }
    report.finishedAt = Date()
    return report
  }

  /// The copied files in the data folder, and the paths to leave alone this round: a meeting
  /// still being recorded or processed, or a file that changed and cannot be read.
  private func readLocal(_ state: CloudSyncState) throws -> (
    files: [SyncPath: LocalFile], skipped: Set<SyncPath>
  ) {
    var urls: [SyncPath: URL] = [:]
    for path in SyncPath.topLevel { urls[path] = layout.file(path.key) }
    let names = (try? FileManager.default.contentsOfDirectory(atPath: layout.meetingsFolder.path)) ?? []
    for name in names where name.count == 36 {
      guard let id = UUID(uuidString: name) else { continue }
      // On a disk that tells upper and lower case apart, the usual spelling wins.
      if urls[.meeting(id)] != nil, name != id.uuidString { continue }
      urls[.meeting(id)] = layout.meetingFolder(name).appendingPathComponent(FolderLayout.meetingFile)
    }

    var files: [SyncPath: LocalFile] = [:]
    var skipped = Set<SyncPath>()
    for (path, url) in urls {
      guard let (data, _) = try FileAccess.read(url) else { continue }
      let file = LocalFile(url: url, data: data, hash: data.sha256Hex)
      files[path] = file
      // A file that is as it was at the last copy was fine then, and still is.
      guard state.files[path.key]?.hash != file.hash else { continue }
      if case .ready? = Self.prepare(path, data) { continue }
      skipped.insert(path)
    }
    return (files, skipped)
  }

  /// Brings one path to the same content on both sides, or leaves it for the next round.
  private func settle(
    _ path: SyncPath,
    local: LocalFile?,
    remoteTag: String?,
    _ context: Context,
    _ state: inout CloudSyncState,
    _ report: inout CloudSyncReport
  ) async throws {
    let entry = state.files[path.key]
    let localChanged = entry == nil || local?.hash != entry?.hash
    let remoteChanged = entry == nil || remoteTag != entry?.etag
    if !localChanged && !remoteChanged { return }

    if localChanged && !remoteChanged {
      if let local {
        try await upload(
          path,
          local,
          when: remoteTag.map { .matches($0) } ?? .absent,
          context,
          &state,
          &report
        )
      } else if remoteTag != nil {
        // Deleted here, left alone there.
        try await context.client.delete(path.key)
        try forget(path, &state)
        report.sent += 1
      } else {
        try forget(path, &state)
      }
      return
    }

    if !localChanged {
      if remoteTag != nil {
        try await download(path, over: local, context, &state, &report)
      } else if let local, try removeLocal(path, local) {
        // Deleted there, left alone here.
        try forget(path, &state)
        report.received += 1
      }
      return
    }

    // Changed on both sides (or never copied before). A change beats a delete.
    switch (local, remoteTag) {
    case (let local?, let tag?):
      try await merge(path, local, remoteTag: tag, context, &state, &report)
    case (let local?, nil):
      try await upload(path, local, when: .absent, context, &state, &report)
    case (nil, _?):
      try await download(path, over: nil, context, &state, &report)
    case (nil, nil):
      try forget(path, &state)
    }
  }

  private func upload(
    _ path: SyncPath,
    _ local: LocalFile,
    when condition: BucketClient.Condition,
    _ context: Context,
    _ state: inout CloudSyncState,
    _ report: inout CloudSyncReport
  ) async throws {
    guard case .ready(let content, _)? = Self.prepare(path, local.data) else { return }
    let body = try context.lock?.lock(content) ?? content
    guard case .written(let etag) = try await context.client.put(path.key, body, when: condition) else {
      return
    }
    try remember(path, etag: etag, hash: local.hash, base: content, &state)
    report.sent += 1
  }

  private func download(
    _ path: SyncPath,
    over local: LocalFile?,
    _ context: Context,
    _ state: inout CloudSyncState,
    _ report: inout CloudSyncReport
  ) async throws {
    guard case .ready(let remote) = try await fetch(path, context) else { return }
    if remote.content != local?.data {
      guard try writeLocal(path, remote.content, markdown: remote.markdown, replacing: local) else { return }
      report.received += 1
    }
    try remember(path, etag: remote.etag, hash: remote.content.sha256Hex, base: remote.content, &state)
  }

  private func merge(
    _ path: SyncPath,
    _ local: LocalFile,
    remoteTag: String,
    _ context: Context,
    _ state: inout CloudSyncState,
    _ report: inout CloudSyncReport
  ) async throws {
    let remote: Remote
    switch try await fetch(path, context) {
    case .gone, .unfinished:
      return
    case .unreadable(let etag):
      // The bucket's copy is not a file Spaces can use. This Mac's changed one replaces it.
      try await upload(path, local, when: .matches(etag), context, &state, &report)
      return
    case .ready(let found):
      remote = found
    }
    guard case .ready(let mine, let mineMarkdown)? = Self.prepare(path, local.data) else { return }
    var merged = (content: mine, markdown: mineMarkdown)
    if mine != remote.content {
      let base = state.files[path.key] == nil ? nil : try syncFolder.base(path)
      guard let result = Self.merge(path, base: base, local: mine, remote: remote.content),
        case .ready(let content, let markdown)? = Self.prepare(path, result)
      else { return }
      merged = (content, markdown)
    }
    if merged.content != local.data {
      guard try writeLocal(path, merged.content, markdown: merged.markdown, replacing: local) else { return }
      report.received += 1
    }
    var etag = remote.etag
    if merged.content != remote.content {
      let body = try context.lock?.lock(merged.content) ?? merged.content
      // Somebody else wrote in between: the next round merges again, with this Mac's file as it is now.
      guard case .written(let tag) = try await context.client.put(path.key, body, when: .matches(remote.etag))
      else { return }
      etag = tag
      report.sent += 1
    }
    try remember(path, etag: etag, hash: merged.content.sha256Hex, base: merged.content, &state)
  }

  /// The bucket's copy of a file, unlocked and checked.
  private struct Remote {
    /// Written the way the data folder writes it.
    var content: Data
    /// The `notes.md` of a meeting.
    var markdown: String?
    var etag: String
  }

  private enum Fetched {
    case ready(Remote)
    /// Deleted since the listing.
    case gone
    /// A meeting that is not finished. Not used, and looked at again next round.
    case unfinished
    /// It does not unlock, or does not read as its type. Never written into the data folder.
    case unreadable(etag: String)
  }

  private func fetch(_ path: SyncPath, _ context: Context) async throws -> Fetched {
    guard let (body, etag) = try await context.client.get(path.key) else { return .gone }
    var plain: Data? = body
    if let lock = context.lock { plain = lock.unlock(body) }
    switch plain.flatMap({ Self.prepare(path, $0) }) {
    case .ready(let content, let markdown)?:
      return .ready(Remote(content: content, markdown: markdown, etag: etag))
    case .unfinished?: return .unfinished
    case nil: return .unreadable(etag: etag)
    }
  }

  private func remember(
    _ path: SyncPath,
    etag: String,
    hash: String,
    base: Data,
    _ state: inout CloudSyncState
  ) throws {
    try syncFolder.setBase(path, base)
    state.files[path.key] = CloudSyncState.Entry(etag: etag, hash: hash)
  }

  private func forget(_ path: SyncPath, _ state: inout CloudSyncState) throws {
    try syncFolder.setBase(path, nil)
    state.files[path.key] = nil
  }

  // MARK: Local files

  /// Writes `content` as the local file of `path`, under the folder lock, but only when the
  /// file is still exactly `replacing` (or still missing). Returns whether it wrote.
  private func writeLocal(
    _ path: SyncPath,
    _ content: Data,
    markdown: String?,
    replacing local: LocalFile?
  ) throws -> Bool {
    let url = local?.url ?? layout.root.appendingPathComponent(path.key)
    return try lock.withLock {
      guard try FileAccess.read(url)?.data.sha256Hex == local?.hash else { return false }
      let folder = url.deletingLastPathComponent()
      try FileAccess.createFolder(folder)
      try FileAccess.writeAtomically(content, to: url)
      if let markdown {
        // As `MeetingIndex` keeps it: the same meeting, for reading.
        let notes = folder.appendingPathComponent(FolderLayout.meetingNotes)
        let text = Data(markdown.utf8)
        if try FileAccess.read(notes)?.data != text { try FileAccess.writeAtomically(text, to: notes) }
      }
      return true
    }
  }

  /// Deletes the local file of `path` (for a meeting, its whole folder, audio and all, as
  /// `Library.deleteMeeting` does), under the folder lock, but only when the file is still
  /// exactly `local`. Returns whether it deleted.
  private func removeLocal(_ path: SyncPath, _ local: LocalFile) throws -> Bool {
    try lock.withLock {
      guard try FileAccess.read(local.url)?.data.sha256Hex == local.hash else { return false }
      guard case .meeting = path else {
        try FileAccess.remove(local.url)
        return true
      }
      let folder = local.url.deletingLastPathComponent()
      // Out of sight in one step first, so nobody ever sees half a meeting.
      let trash = layout.meetingsFolder.appendingPathComponent(MeetingIndex.trashPrefix + UUID().uuidString)
      if rename(folder.path, trash.path) == 0 {
        try FileAccess.remove(trash)
      } else {
        try FileAccess.remove(folder)
      }
      return true
    }
  }

  // MARK: Content

  /// A copied file, checked.
  private enum Prepared: Equatable {
    /// It reads as its type. `content` is that value written the way the data folder writes
    /// it; `markdown` is the `notes.md` of a meeting.
    case ready(content: Data, markdown: String?)
    /// A meeting still being recorded or processed. Not copied either way.
    case unfinished
  }

  /// `data` read as the type of `path` and written again, so what is saved is always valid
  /// and in the data folder's own format. `nil` when it does not read.
  private static func prepare(_ path: SyncPath, _ data: Data) -> Prepared? {
    guard !LibraryJSON.isBlank(data) else { return nil }
    func again<Value: Codable>(_ type: Value.Type, _ change: (inout Value) -> Void = { _ in }) -> Prepared? {
      guard var value = try? LibraryJSON.decode(type, from: data) else { return nil }
      change(&value)
      return (try? LibraryJSON.encode(value)).map { .ready(content: $0, markdown: nil) }
    }
    switch path {
    case .words:
      return again([DictionaryWord].self)
    case .snippets:
      return again([Snippet].self)
    case .tasks:
      return again(TaskList.self) { list in
        // Two Macs may each have done half: a task can end up in a category the other removed.
        // It goes where removing a category sends its tasks.
        let home = list.defaultCategory
        for index in list.tasks.indices where !list.categories.contains(list.tasks[index].category) {
          list.tasks[index].category = home
        }
      }
    case .meeting(let id):
      guard var meeting = try? LibraryJSON.decode(Meeting.self, from: data) else { return nil }
      // The folder's name is the meeting's id, whatever the file says.
      meeting.id = id
      guard meeting.status == .ready || meeting.status == .failed else { return .unfinished }
      return (try? LibraryJSON.encode(meeting)).map { .ready(content: $0, markdown: meeting.markdown()) }
    }
  }

  /// The three-way merge of two versions of `path`, as JSON. `nil` when one does not read as JSON.
  private static func merge(_ path: SyncPath, base: Data?, local: Data, remote: Data) -> Data? {
    let decoder = JSONDecoder()
    guard let mine = try? decoder.decode(JSONValue.self, from: local),
      let theirs = try? decoder.decode(JSONValue.self, from: remote)
    else { return nil }
    // A base that does not read is no base: the merge then keeps everything from both sides.
    let start = base.flatMap { try? decoder.decode(JSONValue.self, from: $0) }
    var merged = JSONMerge.merge(base: start, local: mine, remote: theirs)
    // Each Mac may have removed a different category, leaving none. A list needs one.
    if path == .tasks, case .object(var fields) = merged, fields["categories"] == .array([]),
      case .object(let localFields) = mine
    {
      fields["categories"] = localFields["categories"]
      merged = .object(fields)
    }
    return try? JSONEncoder().encode(merged)
  }
}
