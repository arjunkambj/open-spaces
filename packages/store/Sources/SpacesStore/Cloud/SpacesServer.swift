import Foundation
import SpacesDomain

/// The user's own Spaces server (`apps/cloud`): the status check the Mac makes, and the page
/// a share link shows.
enum SpacesServer {
  /// What `GET /api/status` says: the library in the bucket the server reads (`nil` when that
  /// bucket has none yet).
  struct Status: Decodable {
    var ok: Bool
    var library: UUID?
    var locked: Bool?
  }

  /// Asks the server at `server` whether `token` is its password and which library it reads.
  /// `token` is sent to that server only. Throws `SpacesError.cloud` with a plain message.
  static func status(of server: URL, token: String, session: URLSession) async throws -> Status {
    var request = URLRequest(url: server.appendingPathComponent("api").appendingPathComponent("status"))
    request.httpMethod = "GET"
    request.timeoutInterval = 15
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Accept")

    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await session.data(for: request)
    } catch {
      throw SpacesError.cloud("Could not reach your server. Check its address and your internet connection.")
    }
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    // The server words its own problems for people; nothing in them is secret.
    let said = (try? JSONDecoder().decode(Refusal.self, from: data))?.error
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let saidSomething = said.map { !$0.isEmpty } ?? false
    switch status {
    case 200:
      guard let answer = try? JSONDecoder().decode(Status.self, from: data), answer.ok else { break }
      return answer
    case 401:
      throw SpacesError.cloud(
        "The server did not accept that password. Check that it is the SPACES_TOKEN you set when you made "
          + "the server."
      )
    case 503:
      throw SpacesError.cloud(
        saidSomething
          ? said! : "Your server is not set up yet. Set its SPACES_TOKEN and its bucket, then try again."
      )
    case 500...599:
      throw SpacesError.cloud(
        saidSomething ? "Your server had a problem: \(said!)" : "Your server had a problem (error \(status))."
      )
    default:
      break
    }
    throw SpacesError.cloud("There is no Spaces server at this address. Check the address.")
  }

  private struct Refusal: Decodable {
    var error: String
  }

  /// `shared/<token>.json`: what the share page of a meeting shows. Never the transcript.
  struct Page: Encodable {
    struct Item: Encodable {
      var text: String
      var owner: String?
      var done: Bool
    }

    var format = 1
    /// The meeting the page shows, so a page whose meeting is still around somewhere is never
    /// taken for a leftover. The server does not show it.
    var meeting: UUID
    var title: String
    var startedAt: Date
    var endedAt: Date?
    var summary: String
    var keyPoints: [String]
    var decisions: [String]
    var actionItems: [Item]
    var userNotes: String
    var sharedAt: Date

    init(_ meeting: Meeting, sharedAt: Date) {
      self.meeting = meeting.id
      title = meeting.title
      startedAt = meeting.startedAt
      endedAt = meeting.endedAt
      summary = meeting.notes?.summary ?? ""
      keyPoints = meeting.notes?.keyPoints ?? []
      decisions = meeting.notes?.decisions ?? []
      actionItems = (meeting.notes?.actionItems ?? []).map {
        Item(text: $0.text, owner: $0.owner, done: $0.done)
      }
      userNotes = meeting.userNotes
      self.sharedAt = sharedAt
    }
  }

  /// The bucket key of a share page.
  static func pageKey(_ token: String) -> String { "\(sharedFolder)\(token).json" }

  static let sharedFolder = "shared/"

  /// The token a share page key names, or `nil` for any other key under `shared/`.
  static func token(inKey key: String) -> String? {
    guard key.hasPrefix(sharedFolder), key.hasSuffix(".json") else { return nil }
    let token = String(key.dropFirst(sharedFolder.count).dropLast(".json".count))
    return isToken(token) ? token : nil
  }

  /// Whether `text` has the form of a share token: 32 letters, digits, `-` or `_`.
  static func isToken(_ text: String) -> Bool {
    text.utf8.count == 32
      && text.utf8.allSatisfy { byte in
        (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
          || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
          || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: "-")
          || byte == UInt8(ascii: "_")
      }
  }
}
