import Foundation

/// Any JSON value, for merging files without knowing their type.
enum JSONValue: Codable, Equatable, Sendable {
  case null
  case bool(Bool)
  case int(Int64)
  case double(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode(Int64.self) {
      self = .int(value)
    } else if let value = try? container.decode(Double.self) {
      self = .double(value)
    } else if let value = try? container.decode(String.self) {
      self = .string(value)
    } else if let value = try? container.decode([JSONValue].self) {
      self = .array(value)
    } else {
      self = .object(try container.decode([String: JSONValue].self))
    }
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null: try container.encodeNil()
    case .bool(let value): try container.encode(value)
    case .int(let value): try container.encode(value)
    case .double(let value): try container.encode(value)
    case .string(let value): try container.encode(value)
    case .array(let value): try container.encode(value)
    case .object(let value): try container.encode(value)
    }
  }

  /// The string `id` of an object, when it has one.
  fileprivate var id: String? {
    guard case .object(let fields) = self, case .string(let id)? = fields["id"] else { return nil }
    return id
  }

  fileprivate var isScalar: Bool {
    switch self {
    case .array, .object: false
    default: true
    }
  }
}

/// Three-way merge of JSON documents: what changed on each side since the version both started
/// from (the base) is kept; where both sides changed the same thing, the local side wins.
///
/// - Equal sides are kept as they are. A side that did not change gives way to the one that did.
/// - Objects merge key by key. A key one side removed and the other left alone is removed.
/// - Arrays whose elements are all objects with a string `"id"` merge by id: elements added on
///   either side are kept, one removed on one side and left alone on the other is removed, one
///   changed on both sides merges. Local order first, then what only the remote side added.
/// - Arrays of plain values merge as ordered sets: removals from either side apply, additions
///   from both are kept.
/// - A removal on one side against a change on the other keeps the changed value.
/// - With no base, everything on either side counts as added: a union that removes nothing.
enum JSONMerge {
  static func merge(base: JSONValue?, local: JSONValue, remote: JSONValue) -> JSONValue {
    merge(base, local, remote, hasBase: base != nil) ?? local
  }

  /// `nil` stands for "not there". `hasBase` says whether `base` is known at all, as opposed to
  /// known to be missing.
  private static func merge(
    _ base: JSONValue?,
    _ local: JSONValue?,
    _ remote: JSONValue?,
    hasBase: Bool
  ) -> JSONValue? {
    if local == remote { return local }
    if hasBase {
      if local == base { return remote }
      if remote == base { return local }
    }
    guard let local else { return remote }
    guard let remote else { return local }

    switch (local, remote) {
    case (.object(let mine), .object(let theirs)):
      var baseFields: [String: JSONValue]?
      if case .object(let fields)? = base { baseFields = fields }
      let keyedBase = hasBase && baseFields != nil
      var result: [String: JSONValue] = [:]
      for key in Set(mine.keys).union(theirs.keys) {
        result[key] = merge(baseFields?[key], mine[key], theirs[key], hasBase: keyedBase)
      }
      return .object(result)

    case (.array(let mine), .array(let theirs)):
      var baseElements: [JSONValue]?
      if case .array(let elements)? = base { baseElements = elements }
      let all = mine + theirs + (baseElements ?? [])
      if all.allSatisfy({ $0.id != nil }) {
        return .array(mergeByID(baseElements, mine, theirs, hasBase: hasBase && baseElements != nil))
      }
      if all.allSatisfy(\.isScalar) {
        return .array(mergeSet(baseElements, mine, theirs, hasBase: hasBase && baseElements != nil))
      }
      return local

    default:
      return local
    }
  }

  private static func mergeByID(
    _ base: [JSONValue]?,
    _ local: [JSONValue],
    _ remote: [JSONValue],
    hasBase: Bool
  ) -> [JSONValue] {
    func byID(_ elements: [JSONValue]) -> [String: JSONValue] {
      elements.reduce(into: [:]) { map, element in
        if let id = element.id, map[id] == nil { map[id] = element }
      }
    }
    let baseByID = byID(base ?? [])
    let localByID = byID(local)
    let remoteByID = byID(remote)
    var order: [String] = []
    var seen = Set<String>()
    for element in local + remote {
      if let id = element.id, seen.insert(id).inserted { order.append(id) }
    }
    return order.compactMap { id in
      merge(baseByID[id], localByID[id], remoteByID[id], hasBase: hasBase)
    }
  }

  private static func mergeSet(
    _ base: [JSONValue]?,
    _ local: [JSONValue],
    _ remote: [JSONValue],
    hasBase: Bool
  ) -> [JSONValue] {
    var removed: [JSONValue] = []
    if hasBase, let base {
      removed = base.filter { !local.contains($0) || !remote.contains($0) }
    }
    var result: [JSONValue] = []
    for element in local + remote where !removed.contains(element) && !result.contains(element) {
      result.append(element)
    }
    return result
  }
}
