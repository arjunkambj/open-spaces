import CryptoKit
import Foundation
import SpacesDomain

/// One bucket of an S3-compatible storage service, reached by path (`<endpoint>/<bucket>/<key>`)
/// and signed with AWS Signature Version 4.
///
/// The secret key is only ever used to sign; it is never sent, logged or put in an error.
/// Every failure is a `BucketError` worded for people, except a write or delete that lost a
/// race, which `put` and `delete` report as `.conflict` and `false`.
struct BucketClient: Sendable {
  /// One object as a listing describes it.
  struct Object: Sendable, Equatable {
    var key: String
    var etag: String
    var size: Int64
    /// When it was last written, by the service's clock. `nil` when the listing did not say.
    var lastModified: Date?
  }

  /// What a conditional write came to.
  enum PutResult: Sendable, Equatable {
    /// Saved. The service's tag for the new content.
    case written(etag: String)
    /// Somebody else wrote (or deleted) the object since it was looked at. Nothing was saved.
    case conflict
  }

  /// When a write may go ahead.
  enum Condition: Sendable, Equatable {
    /// Only while the object still has this tag.
    case matches(String)
    /// Only when there is no object with that key yet.
    case absent
    /// Whatever is there.
    case always
  }

  private let endpoint: URL
  private let bucket: String
  private let region: String
  private let accessKeyID: String
  private let secretKey: String
  private let session: URLSession

  init(cloud: CloudSettings, secretKey: String, session: URLSession) throws {
    endpoint = try cloud.endpointURL()
    bucket = cloud.bucket
    region = cloud.region
    accessKeyID = cloud.accessKeyID
    self.secretKey = secretKey
    self.session = session
  }

  /// A session for talking to storage: no cookies, no cache, and no waiting for ever.
  static func makeSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 30
    configuration.timeoutIntervalForResource = 300
    configuration.httpCookieAcceptPolicy = .never
    configuration.httpShouldSetCookies = false
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: configuration)
  }

  // MARK: Operations

  /// The address requests go to: the endpoint without a port that its scheme implies, so the
  /// `Host` header URLSession sends is exactly the one that is signed.
  private var port: Int? {
    guard let port = endpoint.port else { return nil }
    let implied = endpoint.scheme?.lowercased() == "https" ? 443 : 80
    return port == implied ? nil : port
  }

  /// Checks that the bucket is there and the key may read it. Cheap: lists one object.
  func checkAccess() async throws {
    let (status, body, _) = try await send("GET", key: nil, query: ["list-type": "2", "max-keys": "1"])
    guard status == 200 else { throw failure(status: status, body: body) }
  }

  /// Every object in the bucket, page by page.
  func list() async throws -> [Object] {
    var objects: [Object] = []
    var token: String?
    repeat {
      var query = ["list-type": "2"]
      if let token { query["continuation-token"] = token }
      let (status, body, _) = try await send("GET", key: nil, query: query)
      guard status == 200 else { throw failure(status: status, body: body) }
      guard let page = ListPage(parsing: body) else {
        throw BucketError.bucket("Your cloud storage sent a list of files that could not be read.")
      }
      objects += page.objects
      token = page.truncated ? page.nextToken : nil
      if page.truncated, token == nil {
        throw BucketError.bucket("Your cloud storage sent only part of the list of files.")
      }
    } while token != nil
    return objects
  }

  /// The object's bytes and its tag, or `nil` when there is no such object.
  func get(_ key: String) async throws -> (data: Data, etag: String)? {
    let (status, body, response) = try await send("GET", key: key)
    if status == 404, ServiceError(parsing: body)?.code != "NoSuchBucket" { return nil }
    guard status == 200 else { throw failure(status: status, body: body) }
    return (body, try etag(of: response))
  }

  /// Saves `data` as `key` when `condition` holds.
  func put(_ key: String, _ data: Data, when condition: Condition) async throws -> PutResult {
    var headers: [String: String] = [:]
    switch condition {
    case .matches(let tag): headers["if-match"] = ETag.tidy(tag)
    case .absent: headers["if-none-match"] = "*"
    case .always: break
    }
    let (status, body, response) = try await send("PUT", key: key, headers: headers, body: data)
    // 409 is how some services say two conditional writes met at once.
    if status == 412 || (status == 409 && ServiceError(parsing: body)?.code == "ConditionalRequestConflict") {
      return .conflict
    }
    // A condition on a key with no object, where the service says so instead of 412.
    if status == 404, ServiceError(parsing: body)?.code == "NoSuchKey" { return .conflict }
    guard status == 200 else { throw failure(status: status, body: body) }
    return .written(etag: try etag(of: response))
  }

  /// The object's tag, or `nil` when there is no such object. Reads no content.
  func head(_ key: String) async throws -> String? {
    let (status, _, response) = try await send("HEAD", key: key)
    // A HEAD reply has no body to say which kind of 404 it is.
    if status == 404 { return nil }
    guard status == 200 else { throw failure(status: status, body: Data()) }
    return try etag(of: response)
  }

  /// Deletes the object. With `ifMatch`, asks the service to delete it only while it still has
  /// that tag; a service that keeps that condition and finds another tag answers 412, and this
  /// returns false. An object that is not there is not an error.
  @discardableResult
  func delete(_ key: String, ifMatch tag: String? = nil) async throws -> Bool {
    let headers = tag.map { ["if-match": ETag.tidy($0)] } ?? [:]
    let (status, body, _) = try await send("DELETE", key: key, headers: headers)
    if status == 412 { return false }
    if status == 404, ServiceError(parsing: body)?.code != "NoSuchBucket" { return true }
    guard status == 200 || status == 204 else { throw failure(status: status, body: body) }
    return true
  }

  // MARK: Requests

  private func send(
    _ method: String,
    key: String?,
    query: [String: String] = [:],
    headers extra: [String: String] = [:],
    body: Data = Data()
  ) async throws -> (status: Int, body: Data, response: HTTPURLResponse) {
    // `CloudSettings.endpointURL` takes no address with a path, so the bucket comes first.
    var path = "/" + bucket
    if let key { path += "/" + key }
    let canonicalPath = path.split(separator: "/", omittingEmptySubsequences: false)
      .map { SigV4.encode(String($0)) }.joined(separator: "/")
    let canonicalQuery = query.map { (SigV4.encode($0.key), SigV4.encode($0.value)) }
      .sorted { $0.0 < $1.0 }
      .map { "\($0.0)=\($0.1)" }.joined(separator: "&")

    var parts = URLComponents()
    parts.scheme = endpoint.scheme
    parts.host = endpoint.host
    parts.port = port
    parts.percentEncodedPath = canonicalPath
    if !canonicalQuery.isEmpty { parts.percentEncodedQuery = canonicalQuery }
    guard let url = parts.url else {
      throw BucketError.bucket("The storage address is not a web address. It looks like https://example.com.")
    }

    var request = URLRequest(url: url)
    request.httpMethod = method
    if method == "PUT" { request.httpBody = body }
    let signed = SigV4.sign(
      method: method,
      host: port.map { "\(endpoint.host!):\($0)" } ?? endpoint.host!,
      path: canonicalPath,
      query: canonicalQuery,
      headers: extra,
      payload: body,
      region: region,
      accessKeyID: accessKeyID,
      secretKey: secretKey,
      date: Date()
    )
    for (name, value) in signed { request.setValue(value, forHTTPHeaderField: name) }

    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await session.data(for: request)
    } catch let error as URLError {
      throw BucketError(error: BucketClient.unreachable(error, host: endpoint.host ?? ""), stopsRound: true)
    } catch {
      throw BucketError.bucket("Could not reach your cloud storage. Check your internet connection.")
    }
    guard let http = response as? HTTPURLResponse else {
      throw BucketError.bucket("Your cloud storage sent a reply that could not be read.")
    }
    return (http.statusCode, data, http)
  }

  private func etag(of response: HTTPURLResponse) throws -> String {
    guard let value = response.value(forHTTPHeaderField: "ETag"), !value.isEmpty else {
      throw BucketError(
        error: .cloud("Your cloud storage did not say which version of a file it holds."),
        stopsRound: false
      )
    }
    return ETag.tidy(value)
  }

  // MARK: Errors

  private static func unreachable(_ error: URLError, host: String) -> SpacesError {
    switch error.code {
    case .cannotFindHost, .dnsLookupFailed:
      return .cloud(
        "Could not find a storage service at \(host). Check the address, and your internet connection."
      )
    case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
      .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected:
      return .cloud("Could not open a safe connection to \(host). Check the storage address.")
    case .timedOut:
      return .cloud("Your cloud storage did not answer in time. Try again in a moment.")
    default:
      return .cloud("Could not reach your cloud storage. Check your internet connection.")
    }
  }

  /// The error for a reply that is not a success. Only a refusal that is about one request
  /// (not about the address, the key, the bucket or the service as a whole) lets a round go on.
  private func failure(status: Int, body: Data) -> BucketError {
    let message = failureMessage(status: status, body: body)
    let known = ServiceError(parsing: body)?.code ?? ""
    let aboutThisRequest =
      (400..<500).contains(status) && ![401, 403, 404].contains(status)
      && ![
        "InvalidAccessKeyId", "SignatureDoesNotMatch", "InvalidToken", "AuthorizationHeaderMalformed",
        "PermanentRedirect", "IllegalLocationConstraintException", "NoSuchBucket", "AccessDenied",
        "AllAccessDisabled", "RequestTimeTooSkewed", "SlowDown",
      ].contains(known)
    return BucketError(error: message, stopsRound: !aboutThisRequest)
  }

  private func failureMessage(status: Int, body: Data) -> SpacesError {
    let error = ServiceError(parsing: body)
    let wrongRegion = error?.message.localizedCaseInsensitiveContains("region") == true
    switch error?.code {
    case "InvalidAccessKeyId", "SignatureDoesNotMatch", "InvalidToken":
      return .cloud("Your storage service did not accept the access key. Check both halves of it.")
    case "AuthorizationHeaderMalformed":
      return wrongRegion
        ? .cloud("The bucket \(bucket) is in a different region. Check the region.")
        : .cloud("Your storage service did not accept the access key. Check both halves of it.")
    case "PermanentRedirect", "IllegalLocationConstraintException":
      return .cloud("The bucket \(bucket) is in a different region. Check the region.")
    case "NoSuchBucket":
      return .cloud("There is no bucket named \(bucket) at this address.")
    case "AccessDenied", "AllAccessDisabled":
      return .cloud(
        "Your storage service did not let this access key use the bucket \(bucket). "
          + "Give the key permission to read and write it."
      )
    case "RequestTimeTooSkewed":
      return .cloud(
        "Your Mac's clock is too far off for your storage service. Set the date and time to automatic."
      )
    case "SlowDown", "ServiceUnavailable", "InternalError":
      return .cloud("Your cloud storage is busy right now. Try again in a moment.")
    default:
      break
    }
    switch status {
    case 301, 307: return .cloud("The bucket \(bucket) is in a different region. Check the region.")
    case 401, 403:
      return .cloud("Your storage service did not accept the access key. Check both halves of it.")
    case 404: return .cloud("There is no bucket named \(bucket) at this address.")
    case 500...599:
      return .cloud("Your cloud storage had a problem (error \(status)). Try again in a moment.")
    default:
      let code = error?.code.isEmpty == false ? "\(error!.code), " : ""
      return .cloud("Your cloud storage refused the request (\(code)error \(status)).")
    }
  }
}

/// A failed request to the bucket.
struct BucketError: Error {
  /// What to tell the person.
  var error: SpacesError
  /// True when the bucket cannot be used at all right now (no connection, the key refused, no
  /// such bucket, the service down): the round stops. False when only this one request failed.
  var stopsRound: Bool

  static func bucket(_ message: String) -> BucketError {
    BucketError(error: .cloud(message), stopsRound: true)
  }
}

/// A storage tag (ETag), always written with its quotes, so tags from a listing, a read and a
/// write compare equal.
enum ETag {
  static func tidy(_ tag: String) -> String {
    var bare = tag.trimmingCharacters(in: .whitespaces)
    if bare.hasPrefix("W/") { bare.removeFirst(2) }
    if bare.count >= 2, bare.hasPrefix("\""), bare.hasSuffix("\"") {
      bare = String(bare.dropFirst().dropLast())
    }
    return "\"" + bare + "\""
  }
}

// MARK: - Signature Version 4

/// AWS Signature Version 4 for the `s3` service.
enum SigV4 {
  /// The headers to add to a request: `x-amz-date`, `x-amz-content-sha256`, `Authorization`,
  /// and `headers` (signed too). `path` and `query` are already in their canonical form.
  static func sign(
    method: String,
    host: String,
    path: String,
    query: String,
    headers: [String: String],
    payload: Data,
    region: String,
    accessKeyID: String,
    secretKey: String,
    date: Date
  ) -> [String: String] {
    let (stamp, day) = timestamps(date)
    let payloadHash = hex(SHA256.hash(data: payload))
    var all = headers.reduce(into: [String: String]()) {
      $0[$1.key.lowercased()] = $1.value.trimmingCharacters(in: .whitespaces)
    }
    all["host"] = host
    all["x-amz-date"] = stamp
    all["x-amz-content-sha256"] = payloadHash
    let names = all.keys.sorted()
    let canonicalHeaders = names.map { "\($0):\(all[$0]!)\n" }.joined()
    let signedHeaders = names.joined(separator: ";")
    let canonicalRequest = [method, path, query, canonicalHeaders, signedHeaders, payloadHash]
      .joined(separator: "\n")
    let scope = "\(day)/\(region)/s3/aws4_request"
    let stringToSign = [
      "AWS4-HMAC-SHA256", stamp, scope, hex(SHA256.hash(data: Data(canonicalRequest.utf8))),
    ].joined(separator: "\n")

    var key = SymmetricKey(data: Data(("AWS4" + secretKey).utf8))
    for part in [day, region, "s3", "aws4_request"] {
      key = SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data(part.utf8), using: key)))
    }
    let signature = hex(HMAC<SHA256>.authenticationCode(for: Data(stringToSign.utf8), using: key))

    var result = all
    result["host"] = nil
    result["Authorization"] =
      "AWS4-HMAC-SHA256 Credential=\(accessKeyID)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)"
    return result
  }

  /// `text` with every byte but `A-Z a-z 0-9 - . _ ~` written as `%XY`.
  static func encode(_ text: String) -> String {
    var result = ""
    for byte in text.utf8 {
      switch byte {
      case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
        UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"),
        UInt8(ascii: "~"):
        result.append(Character(UnicodeScalar(byte)))
      default:
        result += String(format: "%%%02X", byte)
      }
    }
    return result
  }

  static func hex<Bytes: Sequence>(_ bytes: Bytes) -> String where Bytes.Element == UInt8 {
    bytes.map { String(format: "%02x", $0) }.joined()
  }

  /// `20261203T091500Z` and `20261203`, in UTC.
  private static func timestamps(_ date: Date) -> (stamp: String, day: String) {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    let day = String(format: "%04d%02d%02d", c.year!, c.month!, c.day!)
    return (day + String(format: "T%02d%02d%02dZ", c.hour!, c.minute!, c.second!), day)
  }
}

// MARK: - Replies

/// One page of a ListObjectsV2 reply.
private struct ListPage {
  var objects: [BucketClient.Object] = []
  var truncated = false
  var nextToken: String?

  init?(parsing data: Data) {
    let reader = XMLReader()
    guard reader.read(data) else { return nil }
    for element in reader.elements {
      switch element.path {
      case ["ListBucketResult", "Contents"]:
        guard let key = element.children["Key"] else { continue }
        objects.append(
          BucketClient.Object(
            key: key,
            etag: ETag.tidy(element.children["ETag"] ?? ""),
            size: Int64(element.children["Size"] ?? "") ?? 0,
            lastModified: element.children["LastModified"].flatMap(Timestamp.date(from:))
          )
        )
      case ["ListBucketResult", "IsTruncated"]:
        truncated = element.text == "true"
      case ["ListBucketResult", "NextContinuationToken"]:
        nextToken = element.text.isEmpty ? nil : element.text
      default:
        break
      }
    }
  }
}

/// The `<Error>` body of a failed reply.
private struct ServiceError {
  var code: String
  var message: String

  init?(parsing data: Data) {
    let reader = XMLReader()
    guard !data.isEmpty, reader.read(data),
      let error = reader.elements.first(where: { $0.path == ["Error"] })
    else { return nil }
    code = error.children["Code"] ?? ""
    message = error.children["Message"] ?? ""
  }
}

/// Reads XML into its elements, each with its path, its own text and the text of its children.
/// Enough for the small, flat replies of the S3 API.
private final class XMLReader: NSObject, XMLParserDelegate {
  struct Element {
    var path: [String]
    var text = ""
    var children: [String: String] = [:]
  }

  private(set) var elements: [Element] = []
  private var stack: [Element] = []

  func read(_ data: Data) -> Bool {
    let parser = XMLParser(data: data)
    parser.delegate = self
    parser.shouldResolveExternalEntities = false
    return parser.parse()
  }

  func parser(
    _ parser: XMLParser,
    didStartElement name: String,
    namespaceURI: String?,
    qualifiedName: String?,
    attributes: [String: String] = [:]
  ) {
    stack.append(Element(path: (stack.last?.path ?? []) + [name]))
  }

  func parser(_ parser: XMLParser, foundCharacters string: String) {
    guard !stack.isEmpty else { return }
    stack[stack.count - 1].text += string
  }

  func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?)
  {
    guard var element = stack.popLast() else { return }
    element.text = element.text.trimmingCharacters(in: .whitespacesAndNewlines)
    if !stack.isEmpty { stack[stack.count - 1].children[name] = element.text }
    elements.append(element)
  }
}
