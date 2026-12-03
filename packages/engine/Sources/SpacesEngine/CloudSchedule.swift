import Foundation
import Observation
import SpacesDomain

/// How the copy in the user's cloud storage is doing, for screens. See `AppModel.cloudSync`.
public enum CloudSyncState: Sendable, Equatable {
  /// No cloud storage is connected.
  case off
  /// A round is under way. `lastSynced` is when the last round that went well ended, if one did
  /// since the app opened.
  case syncing(lastSynced: Date?)
  /// The last round went well. It ended at this time.
  case synced(Date)
  /// The last round failed. The text says why, plainly.
  case failed(String, lastSynced: Date?)

  public var isSyncing: Bool {
    if case .syncing = self { true } else { false }
  }

  /// When the last round that went well ended, if one did since the app opened.
  public var lastSynced: Date? {
    switch self {
    case .off: nil
    case .syncing(let date), .failed(_, let date): date
    case .synced(let date): date
    }
  }
}

/// Runs rounds of `CloudStore.sync()` while cloud storage is connected: one at `start`, one a
/// short while after `changed`, and one every few minutes. Never two at once.
@MainActor
@Observable
final class CloudSchedule {
  private(set) var state = CloudSyncState.off

  @ObservationIgnored private let cloud: any CloudStore
  @ObservationIgnored private let changeDelay: Duration
  @ObservationIgnored private let interval: Duration
  @ObservationIgnored private(set) var isOn = false
  /// The round under way. It is kept after `stop`, so a `start` right after waits for it.
  @ObservationIgnored private var round: Task<Void, Never>?
  /// Another round was asked for while one was under way.
  @ObservationIgnored private var another = false
  /// The round a change asked for, waiting for `changeDelay`.
  @ObservationIgnored private var soon: Task<Void, Never>?
  @ObservationIgnored private var timer: Task<Void, Never>?
  /// Goes up with every `stop`, so a round that was under way then does not report.
  @ObservationIgnored private var epoch = 0
  @ObservationIgnored private var lastSynced: Date?

  /// - changeDelay: how long after a change its round runs. Changes in the meantime ride along.
  /// - interval: how often a round runs with no change.
  init(cloud: any CloudStore, changeDelay: Duration = .seconds(10), interval: Duration = .seconds(300)) {
    self.cloud = cloud
    self.changeDelay = changeDelay
    self.interval = interval
  }

  /// Runs a round now and keeps running them. Does nothing when already started.
  func start() {
    guard !isOn else { return }
    isOn = true
    timer = Task { [weak self, interval] in
      while !Task.isCancelled {
        try? await Task.sleep(for: interval)
        guard !Task.isCancelled else { return }
        self?.syncNow()
      }
    }
    syncNow()
  }

  /// Runs no more rounds, and forgets how the last one went. A round under way is left to end.
  func stop() {
    guard isOn else { return }
    isOn = false
    epoch += 1
    another = false
    soon?.cancel()
    soon = nil
    timer?.cancel()
    timer = nil
    lastSynced = nil
    state = .off
  }

  /// Runs a round now, or right after the one under way.
  func syncNow() {
    guard isOn else { return }
    soon?.cancel()
    soon = nil
    guard round == nil else {
      another = true
      return
    }
    round = Task { [weak self] in await self?.runRounds() }
  }

  /// Something that is copied changed here: runs a round in a little while.
  func changed() {
    guard isOn, soon == nil else { return }
    soon = Task { [weak self, changeDelay] in
      try? await Task.sleep(for: changeDelay)
      guard !Task.isCancelled else { return }
      self?.syncNow()
    }
  }

  private func runRounds() async {
    repeat {
      another = false
      let epoch = epoch
      if isOn { state = .syncing(lastSynced: lastSynced) }
      let outcome: Result<CloudSyncReport, any Error>
      do {
        outcome = .success(try await cloud.sync())
      } catch {
        outcome = .failure(error)
      }
      // Stopped while it ran: what it found is not news any more.
      guard epoch == self.epoch else { continue }
      switch outcome {
      case .success(let report):
        lastSynced = report.finishedAt
        state = .synced(report.finishedAt)
      case .failure(let error):
        state = .failed(error.localizedDescription, lastSynced: lastSynced)
      }
    } while another && isOn
    round = nil
  }
}
