import Foundation
import SpacesDomain

/// `CloudStore` backed by one bucket that speaks the S3 API (Cloudflare R2, Amazon S3,
/// Backblaze B2...), in the user's own account.
///
/// The bucket holds `spaces.json` (its label, always plain), `dictionary.json`, `snippets.json`,
/// `tasks.json` and `meetings/<ID>/meeting.json` for finished meetings, plus `shared/<token>.json`,
/// the page of each shared meeting (always plain), which the user's own server shows. Anything
/// else in it is left alone. What was copied when is kept in `<root>/.sync/`; see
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

  public func connectServer(_ address: String, token: String) async throws {
    try await inTurn { try await self.connectServerNow(address, token: token) }
  }

  public func disconnectServer() async throws {
    try await inTurn { try await self.disconnectServerNow() }
  }

  public func share(_ meeting: Meeting.ID) async throws -> URL {
    try await inTurn { try await self.shareNow(meeting) }
  }

  public func stopSharing(_ meeting: Meeting.ID) async throws {
    try await inTurn { try await self.stopSharingNow(meeting) }
  }

  /// Runs `work` after every call made before it has finished, so two never overlap. An actor
  /// alone does not give that: it lets another call in at every `await`.
  private func inTurn<Result: Sendable>(
    _ work: @escaping @Sendable () async throws -> Result
  ) async throws -> Result {
    let previous = tail
    let task = Task {
      await previous?.value
      do {
        return try await work()
      } catch let failure as BucketError {
        throw failure.error
      }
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
    let (found, tag) = try await manifestForConnecting(client, passphrase: passphrase)
    try Self.checkVersion(found)
    if let lock = found.lock {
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

    let manifest = try await upgrade(found, tag: tag, client)

    // Every check passed. Only now is anything saved.
    let previous = try await library.settings().cloud
    cloud.locked = manifest.lock != nil
    // The server reads one bucket. It stays connected only when this is that same bucket again.
    let sameBucket = (try? previous?.endpointHost()) == host && previous?.bucket == cloud.bucket
    cloud.serverURL = sameBucket ? previous?.serverURL : nil
    let saved = cloud
    try await secrets.setAPIKey(secret, host: host)
    try await secrets.setCloudPassphrase(saved.locked ? passphrase : nil)
    try await library.updateSettings { $0.cloud = saved }
    try syncFolder.reset(library: manifest.library)
    // The key of a bucket this Mac used before, at another address, is not needed any more.
    if let old = try? previous?.endpointHost(), old != host {
      try await secrets.setAPIKey(nil, host: old)
    }
    if !sameBucket, let oldServer = try? previous?.server()?.host?.lowercased(), oldServer != host {
      try await secrets.setAPIKey(nil, host: oldServer)
    }
  }

  /// The bucket's manifest and its tag. A bucket that has none is set up now: with a lock
  /// when `passphrase` is given.
  private func manifestForConnecting(_ client: BucketClient, passphrase: String?) async throws
    -> (manifest: BucketManifest, tag: String)
  {
    if let found = try await readManifest(client) { return found }
    var lock: BucketManifest.Lock?
    if let passphrase {
      let salt = CloudLock.newSalt()
      lock = BucketManifest.Lock(salt: salt, check: try key(passphrase, salt: salt).check())
    }
    let manifest = BucketManifest(library: UUID(), lock: lock)
    switch try await client.put(BucketManifest.key, try manifest.encoded(), when: .absent) {
    case .written(let tag):
      return (manifest, tag)
    case .conflict:
      // Another Mac set the bucket up at the same moment. Its manifest is the one.
      guard let found = try await readManifest(client) else {
        throw SpacesError.cloud("The bucket could not be set up. Try again in a moment.")
      }
      return found
    }
  }

  private func readManifest(_ client: BucketClient) async throws -> (manifest: BucketManifest, tag: String)? {
    guard let (data, tag) = try await client.get(BucketManifest.key) else { return nil }
    return (try BucketManifest.decode(data), tag)
  }

  /// Throws when an app newer than this one copied into the bucket: this one would drop what
  /// that app wrote that it does not know.
  private static func checkVersion(_ manifest: BucketManifest) throws {
    guard (manifest.version ?? 0) <= BucketManifest.libraryVersion else {
      throw SpacesError.cloud("Another Mac uses a newer Spaces. Update Spaces on this Mac to keep syncing.")
    }
  }

  /// The manifest, saying this app's `libraryVersion` when it said an older one, so older apps
  /// stop copying before this one writes anything they would not keep.
  private func upgrade(_ manifest: BucketManifest, tag: String, _ client: BucketClient) async throws
    -> BucketManifest
  {
    guard (manifest.version ?? 0) < BucketManifest.libraryVersion else { return manifest }
    var upgraded = manifest
    upgraded.version = BucketManifest.libraryVersion
    guard
      case .written = try await client.put(BucketManifest.key, try upgraded.encoded(), when: .matches(tag))
    else {
      throw SpacesError.cloud("The bucket changed while this Mac was reading it. Try again in a moment.")
    }
    return upgraded
  }

  private func disconnectNow() async throws {
    let cloud = try? await library.settings().cloud
    if let server = try? cloud?.server()?.host {
      try await secrets.setAPIKey(nil, host: server.lowercased())
    }
    if let host = try? cloud?.endpointHost() {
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
      + "Disconnect and connect again in Settings → Cloud."
  )

  private func round() async throws -> CloudSyncReport {
    guard let cloud = try await library.settings().cloud else { return CloudSyncReport() }
    let client = try await storage(cloud)

    // A bucket with no label, or another one, is not "everything was deleted": stop here.
    guard let (found, tag) = try await readManifest(client) else { throw Self.bucketChanged }
    try Self.checkVersion(found)
    let saved = try syncFolder.load()
    var state = saved ?? CloudSyncState(library: found.library)
    guard found.library == state.library, (found.lock != nil) == cloud.locked else {
      throw Self.bucketChanged
    }
    let manifest = try await upgrade(found, tag: tag, client)
    var context = Context(client: client)
    if let lock = manifest.lock {
      guard let passphrase = try await secrets.cloudPassphrase() else {
        throw SpacesError.cloud(
          "The passphrase for your cloud storage is missing. Disconnect and connect again in Settings → Cloud."
        )
      }
      let unlocking = try key(passphrase, salt: lock.salt)
      guard unlocking.opens(check: lock.check) else {
        throw SpacesError.cloud(
          "Your saved passphrase does not unlock this bucket. Disconnect and connect again in Settings → Cloud."
        )
      }
      context.lock = unlocking
    }

    var remote: [SyncPath: String] = [:]
    var pages: [BucketClient.Object] = []
    for object in try await client.list() {
      if let path = SyncPath(key: object.key) {
        remote[path] = object.etag
      } else if SpacesServer.token(inKey: object.key) != nil {
        pages.append(object)
      }
    }
    let (local, skipped) = try readLocal(state)

    var report = CloudSyncReport()
    // A file that fails is left for the next round, and the others go on. Only a bucket that
    // cannot be used at all stops the round.
    var firstFailure: SpacesError?
    for path in Set(remote.keys).union(local.keys).subtracting(skipped).sorted() {
      do {
        try await settle(path, local: local[path], remoteTag: remote[path], context, &state, &report)
      } catch let failure as BucketError where failure.stopsRound {
        // What was done stays done; the next round carries on from there.
        if state != saved { try? syncFolder.save(state) }
        throw failure
      } catch {
        let reason =
          (error as? BucketError)?.error ?? (error as? SpacesError) ?? .storage(error.localizedDescription)
        firstFailure =
          firstFailure
          ?? .cloud("\(path.label) could not be copied this time. \(reason.errorDescription ?? "")")
      }
    }
    if state != saved { try syncFolder.save(state) }
    report.sent += try await removeOrphanPages(pages, remote: remote, state: state, client)
    if let firstFailure { throw firstFailure }
    report.finishedAt = Date()
    return report
  }

  /// How long a share page whose meeting is nowhere on this Mac is kept: another Mac may have
  /// shared the meeting a moment ago, and its `meeting.json` not have arrived yet.
  private static let orphanGrace: TimeInterval = 3_600

  /// Deletes the share pages no meeting names any more: its meeting was deleted (here, on
  /// another Mac or by an AI tool), shared twice on two Macs with one link kept by the merge, or
  /// not saved after its page was written. A page goes when it is older than `orphanGrace` and
  /// no meeting on this Mac names its token, unless this Mac may be behind on the meeting the
  /// page says it shows: that meeting is in the bucket (`remote`, as listed this round) and
  /// either is not here or was listed with another tag than this Mac last copied (`state`).
  /// Another Mac may have shared it and this one not have its change yet. Returns how many it
  /// deleted.
  private func removeOrphanPages(
    _ pages: [BucketClient.Object],
    remote: [SyncPath: String],
    state: CloudSyncState,
    _ client: BucketClient
  ) async throws -> Int {
    let cutoff = Date().addingTimeInterval(-Self.orphanGrace)
    // Reading every meeting is only worth it when some page is old enough to go.
    guard !Self.orphans(pages, keeping: [], before: cutoff).isEmpty else { return 0 }
    // Every meeting counts, finished or not: one being processed again keeps its page.
    let meetings = try await library.meetings()
    let named = Set(meetings.compactMap { $0.share?.token })
    let here = Set(meetings.map(\.id))
    var removed = 0
    for key in Self.orphans(pages, keeping: named, before: cutoff) {
      guard let (data, _) = try await client.get(key) else { continue }
      if let id = (try? JSONDecoder().decode(PageMeeting.self, from: data))?.meeting,
        let listed = remote[.meeting(id)],
        !(here.contains(id) || hasMeetingFolder(id)) || listed != state.files[SyncPath.meeting(id).key]?.etag
      {
        continue
      }
      try await client.delete(key)
      removed += 1
    }
    return removed
  }

  /// The one field of a share page the sweep reads.
  private struct PageMeeting: Decodable {
    var meeting: UUID?
  }

  /// Whether this Mac has a folder for the meeting, even one whose `meeting.json` is set aside.
  private func hasMeetingFolder(_ id: Meeting.ID) -> Bool {
    [id.uuidString, id.uuidString.lowercased()].contains { name in
      FileManager.default.fileExists(atPath: layout.meetingFolder(name).path)
    }
  }

  /// The keys of the share pages in `pages` whose token is not in `keeping` and that were last
  /// written before `cutoff`. A page with no time is kept.
  private static func orphans(_ pages: [BucketClient.Object], keeping: Set<String>, before cutoff: Date)
    -> [String]
  {
    pages.compactMap { page in
      guard let token = SpacesServer.token(inKey: page.key), !keeping.contains(token),
        let written = page.lastModified, written < cutoff
      else { return nil }
      return page.key
    }
  }

  /// A client for the bucket in `cloud`, with the secret key saved for its address.
  private func storage(_ cloud: CloudSettings) async throws -> BucketClient {
    guard let secret = try await secrets.apiKey(for: try cloud.endpointHost()) else {
      throw SpacesError.cloud(
        "The secret half of your storage access key is missing. Disconnect and connect again in Settings → Cloud."
      )
    }
    return try BucketClient(cloud: cloud, secretKey: secret, session: session)
  }

  // MARK: Own server and share links

  private func connectServerNow(_ address: String, token given: String) async throws {
    guard var cloud = try await library.settings().cloud else {
      throw SpacesError.cloud("Connect your storage first.")
    }
    let server = try CloudSettings.serverAddress(address)
    let host = server.host!.lowercased()
    let token = given.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !token.isEmpty else { throw SpacesError.cloud("Fill in the server's password.") }
    // Each host has one saved key. The storage service's must never be replaced by this one.
    guard host != (try cloud.endpointHost()) else {
      throw SpacesError.cloud("The server address must be your Spaces server, not the storage address.")
    }

    let status = try await SpacesServer.status(of: server, token: token, session: session)
    guard let (manifestData, _) = try await storage(cloud).get(BucketManifest.key) else {
      throw Self.bucketChanged
    }
    let manifest = try BucketManifest.decode(manifestData)
    guard status.library == manifest.library else {
      throw SpacesError.cloud(
        "Your server uses a different bucket from this Mac. Bind it to the bucket \(cloud.bucket)."
      )
    }

    // Every check passed. Only now is anything saved.
    let previous = try? cloud.server()?.host?.lowercased()
    cloud.serverURL = server.absoluteString
    let saved = cloud
    try await secrets.setAPIKey(token, host: host)
    try await library.updateSettings { $0.cloud = saved }
    if let previous, previous != host { try await secrets.setAPIKey(nil, host: previous) }
  }

  private func disconnectServerNow() async throws {
    if let host = try? await library.settings().cloud?.server()?.host {
      try await secrets.setAPIKey(nil, host: host.lowercased())
    }
    try await library.updateSettings { $0.cloud?.serverURL = nil }
  }

  private func shareNow(_ id: Meeting.ID) async throws -> URL {
    guard let cloud = try await library.settings().cloud, let server = try cloud.server() else {
      throw SpacesError.cloud("Connect your own server in Settings to share meetings.")
    }
    guard let meeting = try await library.meeting(id) else { throw SpacesError.notFound("The meeting") }
    // A meeting that is not copied would keep its link on this Mac only.
    guard Self.isCopied(meeting) else {
      throw SpacesError.cloud(
        meeting.status == .ready
          ? "Part of this meeting needs to be tried again first. Then you can share it."
          : "Only a finished meeting can be shared. Try again when its notes are ready."
      )
    }
    // A token that is not in the form the server reads would make a link that never works.
    let token =
      meeting.share.map(\.token).flatMap { SpacesServer.isToken($0) ? $0 : nil } ?? MeetingShare.newToken()
    let sharedAt = Date()
    let client = try await storage(cloud)
    // Always plain, even in a locked bucket: the server shows it to anyone with the link.
    let page = try LibraryJSON.encode(SpacesServer.Page(meeting, sharedAt: sharedAt))
    _ = try await client.put(SpacesServer.pageKey(token), page, when: .always)
    let saved = try await library.updateMeeting(id) {
      $0.share = MeetingShare(token: token, sharedAt: sharedAt)
    }
    guard saved != nil else {
      // Deleted while the page was being written: take the page down again.
      try await client.delete(SpacesServer.pageKey(token))
      throw SpacesError.notFound("The meeting")
    }
    return server.appendingPathComponent("s").appendingPathComponent(token)
  }

  private func stopSharingNow(_ id: Meeting.ID) async throws {
    guard let token = try await library.meeting(id)?.share?.token else { return }
    guard let cloud = try await library.settings().cloud else {
      throw SpacesError.cloud("Connect your storage in Settings → Cloud to stop sharing this meeting.")
    }
    if SpacesServer.isToken(token) { try await storage(cloud).delete(SpacesServer.pageKey(token)) }
    try await library.updateMeeting(id) { meeting in
      if meeting.share?.token == token { meeting.share = nil }
    }
  }

  /// The copied files in the data folder, and the paths to leave alone this round: a meeting
  /// that is not finished (see `Prepared.unfinished`), a meeting folder with no `meeting.json`,
  /// or a file that changed and cannot be read.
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
      guard let (data, _) = try FileAccess.read(url) else {
        // A meeting folder without its file is not a deleted meeting: the file may have been
        // set aside because it would not load, or not be written yet. Only a gone folder is.
        if case .meeting = path { skipped.insert(path) }
        continue
      }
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
    if SyncPath.topLevel.contains(path) {
      try await settleTopLevel(path, local: local, remoteTag: remoteTag, context, &state, &report)
      return
    }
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
      } else if let remoteTag {
        // Deleted here, left alone there. Unless it was changed there since the listing: then
        // the next round brings the change back, since a change beats a delete.
        guard try await context.client.head(path.key) == remoteTag else { return }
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

  /// The dictionary, snippets and tasks are never deleted, on either side: the app never deletes
  /// them, so a missing file means nothing is there yet, or one that would not load was set
  /// aside. Each side that lacks the file gets the other's.
  private func settleTopLevel(
    _ path: SyncPath,
    local: LocalFile?,
    remoteTag: String?,
    _ context: Context,
    _ state: inout CloudSyncState,
    _ report: inout CloudSyncReport
  ) async throws {
    guard let local else {
      if remoteTag != nil {
        try await download(path, over: nil, context, &state, &report)
      } else {
        try forget(path, &state)
      }
      return
    }
    guard let remoteTag else {
      try await upload(path, local, when: .absent, context, &state, &report)
      return
    }
    let entry = state.files[path.key]
    let localChanged = entry == nil || local.hash != entry?.hash
    let remoteChanged = entry == nil || remoteTag != entry?.etag
    switch (localChanged, remoteChanged) {
    case (false, false): return
    case (true, false): try await upload(path, local, when: .matches(remoteTag), context, &state, &report)
    case (false, true): try await download(path, over: local, context, &state, &report)
    case (true, true): try await merge(path, local, remoteTag: remoteTag, context, &state, &report)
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
    let body = try context.lock?.lock(content, for: path.key) ?? content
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
    guard case .ready(let remote) = try await fetch(path, context, local: local) else { return }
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
    switch try await fetch(path, context, local: local) {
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
      let body = try context.lock?.lock(merged.content, for: path.key) ?? merged.content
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
    /// A meeting that is not finished (see `Prepared.unfinished`). Not used, and looked at again
    /// next round.
    case unfinished
    /// It does not unlock, or nothing in it reads as its type. Never written into the data folder.
    case unreadable(etag: String)
  }

  /// The bucket's copy of `path`. A copy another tool damaged is first mended from `local`,
  /// this Mac's copy, then salvaged, so a bad entry costs only what this Mac never had.
  private func fetch(_ path: SyncPath, _ context: Context, local: LocalFile?) async throws -> Fetched {
    guard let (body, etag) = try await context.client.get(path.key) else { return .gone }
    var plain: Data? = body
    if let lock = context.lock { plain = lock.unlock(body, for: path.key) }
    guard let plain else { return .unreadable(etag: etag) }
    let prepared =
      Self.prepare(path, plain)
      ?? Self.prepare(path, Self.mended(path, plain, from: local) ?? plain, salvaging: true)
    switch prepared {
    case .ready(let content, let markdown)?:
      return .ready(Remote(content: content, markdown: markdown, etag: etag))
    case .unfinished?: return .unfinished
    case nil: return .unreadable(etag: etag)
    }
  }

  /// A damaged `data` with what does not read taken from `local`, as JSON: a meeting's
  /// top-level fields, a task list's categories, and each list entry whose `id` this Mac has.
  /// Something another tool wrote badly is not a change to bring in, and must not read as
  /// having been removed there. `nil` when there is nothing to mend from.
  private static func mended(_ path: SyncPath, _ data: Data, from local: LocalFile?) -> Data? {
    let decoder = JSONDecoder()
    guard let local, let theirs = try? decoder.decode(JSONValue.self, from: data),
      let mine = try? decoder.decode(JSONValue.self, from: local.data)
    else { return nil }
    let result: JSONValue
    switch (path, theirs, mine) {
    case (.words, .array(let entries), .array(let own)):
      result = .array(mendEntries(entries, from: own, as: DictionaryWord.self))
    case (.snippets, .array(let entries), .array(let own)):
      result = .array(mendEntries(entries, from: own, as: Snippet.self))
    case (.tasks, .object(var fields), .object(let own)):
      // The categories read when they are a list of names that is not empty.
      let names = (try? JSONEncoder().encode(fields["categories"])).flatMap {
        try? JSONDecoder().decode([String].self, from: $0)
      }
      if names?.isEmpty ?? true { fields["categories"] = own["categories"] }
      if case .array(let entries)? = fields["tasks"], case .array(let ownTasks)? = own["tasks"] {
        fields["tasks"] = .array(mendEntries(entries, from: ownTasks, as: DailyTask.self))
      }
      result = .object(fields)
    case (.meeting, .object(var fields), .object(let own)):
      for key in LibraryJSON.salvageObjectKeys(Meeting.self, from: data)?.dropped ?? [] {
        fields[key] = own[key]
      }
      result = .object(fields)
    default:
      return nil
    }
    return try? JSONEncoder().encode(result)
  }

  /// `entries` with each one that does not read as `Value` replaced by this Mac's entry with the
  /// same `id`, when it has one.
  private static func mendEntries<Value: Decodable>(
    _ entries: [JSONValue],
    from own: [JSONValue],
    as type: Value.Type
  ) -> [JSONValue] {
    func id(_ entry: JSONValue) -> String? {
      guard case .object(let fields) = entry, case .string(let text)? = fields["id"] else { return nil }
      return UUID(uuidString: text)?.uuidString ?? text
    }
    var mine: [String: JSONValue] = [:]
    for entry in own { if let key = id(entry) { mine[key] = entry } }
    return entries.map { entry in
      guard let key = id(entry), let replacement = mine[key],
        let bytes = try? JSONEncoder().encode(entry), (try? LibraryJSON.decode(type, from: bytes)) == nil
      else { return entry }
      return replacement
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
    /// A meeting that is not copied (see `isCopied`), either way, until that changes.
    case unfinished
  }

  /// `data` read as the type of `path` and written again, so what is saved is always valid
  /// and in the data folder's own format. `nil` when it does not read.
  ///
  /// With `salvaging`, a file that does not read whole keeps what can be read, as `FileLibrary`
  /// does with its own damaged files: the entries that do not read are left out. A file from
  /// which nothing (or only an empty value) can be saved does not read.
  private static func prepare(_ path: SyncPath, _ data: Data, salvaging: Bool = false) -> Prepared? {
    guard !LibraryJSON.isBlank(data) else { return nil }
    func again<Value: Codable & Equatable>(
      _ type: Value.Type,
      empty: Value,
      salvage: (Data) -> Value?,
      _ change: (inout Value) -> Void = { _ in }
    ) -> Prepared? {
      var value: Value
      if let whole = try? LibraryJSON.decode(type, from: data) {
        value = whole
      } else if salvaging, let rescued = salvage(data), rescued != empty {
        value = rescued
      } else {
        return nil
      }
      change(&value)
      return (try? LibraryJSON.encode(value)).map { .ready(content: $0, markdown: nil) }
    }
    switch path {
    case .words:
      return again([DictionaryWord].self, empty: []) {
        LibraryJSON.salvageArray(DictionaryWord.self, from: $0)
      }
    case .snippets:
      return again([Snippet].self, empty: []) { LibraryJSON.salvageArray(Snippet.self, from: $0) }
    case .tasks:
      return again(TaskList.self, empty: TaskList(), salvage: LibraryJSON.salvageTaskList(from:)) { list in
        // Two Macs may each have done half: a task can end up in a category the other removed.
        // It goes where removing a category sends its tasks.
        let home = list.defaultCategory
        for index in list.tasks.indices where !list.categories.contains(list.tasks[index].category) {
          list.tasks[index].category = home
        }
      }
    case .meeting(let id):
      let whole = try? LibraryJSON.decode(Meeting.self, from: data)
      guard var meeting = whole ?? (salvaging ? LibraryJSON.salvageObject(Meeting.self, from: data) : nil)
      else { return nil }
      // The folder's name is the meeting's id, whatever the file says.
      meeting.id = id
      guard isCopied(meeting) else { return .unfinished }
      return (try? LibraryJSON.encode(meeting)).map { .ready(content: $0, markdown: meeting.markdown()) }
    }
  }

  /// Whether a meeting is copied: see `Meeting.isSettled`. A meeting that still needs this
  /// Mac's audio is held back, so a retry on another Mac can never clear its failure everywhere.
  private static func isCopied(_ meeting: Meeting) -> Bool {
    meeting.isSettled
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
