import Foundation
import Observation

struct RealtimeChange: Decodable, Sendable, Equatable {
  var kind: String
  var id: String?
  var caseID: String?
  var chatID: String?
  var conversationID: String?
  var operation: String
  var lastMessageSeq: Int?
  var ownerReadSeq: Int?
  var claimantReadSeq: Int?

  enum CodingKeys: String, CodingKey {
    case kind, id, operation
    case caseID = "case_id", chatID = "chat_id", conversationID = "conversation_id"
    case lastMessageSeq = "last_message_seq", ownerReadSeq = "owner_read_seq", claimantReadSeq = "claimant_read_seq"
  }
}

enum RealtimeEvent: Sendable, Equatable {
  case reset
  case change(RealtimeChange)
}

/// SSE framing is separate from networking, so fragmented frames and comments are testable.
struct RealtimeEventDecoder {
  private var name = ""
  private var payload = ""
  private var lineBytes: [UInt8] = []
  private var skipLineFeed = false
  private var firstLine = true

  /// AsyncBytes.lines drops empty lines; SSE needs them as event delimiters.
  mutating func accept(byte: UInt8) throws -> RealtimeEvent? {
    if skipLineFeed {
      skipLineFeed = false
      if byte == 10 { return nil }
    }
    if byte == 10 || byte == 13 {
      skipLineFeed = byte == 13
      guard var line = String(bytes: lineBytes, encoding: .utf8) else {
        throw APIError(code: "invalid_response", message: "Не удалось обновить данные")
      }
      lineBytes.removeAll(keepingCapacity: true)
      if firstLine, line.hasPrefix("\u{FEFF}") { line.removeFirst() }
      firstLine = false
      return try accept(line)
    }
    guard lineBytes.count < 65_536 else {
      throw APIError(code: "invalid_response", message: "Не удалось обновить данные")
    }
    lineBytes.append(byte)
    return nil
  }

  mutating func accept(_ line: String) throws -> RealtimeEvent? {
    if line.isEmpty {
      defer { name = ""; payload = "" }
      if name == "reset" { return .reset }
      if name == "change" {
        return .change(try JSONDecoder().decode(RealtimeChange.self, from: Data(payload.utf8)))
      }
      if name == "auth" {
        struct Failure: Decodable { let code: String }
        let failure = try JSONDecoder().decode(Failure.self, from: Data(payload.utf8))
        throw APIError(code: failure.code, message: "Необходимо проверить сессию",
                       status: failure.code == "session_expired" ? 401 : 403)
      }
      return nil
    }
    guard !line.hasPrefix(":") else { return nil }
    let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
    var value = parts.count > 1 ? String(parts[1]) : ""
    if value.hasPrefix(" ") { value.removeFirst() }
    if parts[0] == "event" { name = value }
    if parts[0] == "data" {
      guard payload.utf8.count + value.utf8.count < 65_536 else {
        throw APIError(code: "invalid_response", message: "Не удалось обновить данные")
      }
      payload += (payload.isEmpty ? "" : "\n") + value
    }
    return nil
  }
}

/// One authenticated connection per foreground account, shared by the visible screens.
@MainActor @Observable final class RealtimeStore {
  private(set) var connected = false
  @ObservationIgnored private let api: APIClient
  @ObservationIgnored private var connection: Task<Void, Never>?
  @ObservationIgnored private var account: String?
  @ObservationIgnored private var city: String?
  @ObservationIgnored private var active = false
  @ObservationIgnored private var generation = 0
  private struct Observer {
    var cities: Set<String>
    var cases: Set<String>
    var chats: Set<String>
    let continuation: AsyncStream<RealtimeEvent>.Continuation
  }
  @ObservationIgnored private var observers: [UUID: Observer] = [:]

  init(api: APIClient) { self.api = api }

  func configure(account: String?, city: String?, active: Bool) {
    guard self.account != account || self.city != city || self.active != active else { return }
    if self.account != nil && self.account != account {
      for observer in observers.values { observer.continuation.finish() }
      observers.removeAll()
    }
    self.account = account
    self.city = city
    self.active = active
    restart()
  }

  func events(caseIDs: [String] = [], chatIDs: [String] = [], cityIDs: [String] = []) -> AsyncStream<RealtimeEvent> {
    let id = UUID()
    let (stream, continuation) = AsyncStream<RealtimeEvent>.makeStream(bufferingPolicy: .bufferingNewest(128))
    let before = query
    observers[id] = Observer(cities: Set(cityIDs), cases: Set(caseIDs), chats: Set(chatIDs), continuation: continuation)
    continuation.yield(.reset)
    continuation.onTermination = { [weak self] _ in
      Task { @MainActor in self?.removeObserver(id) }
    }
    if before != query { restart() }
    return stream
  }

  func publish(_ change: RealtimeChange) { broadcast(.change(change)) }

  private var query: [String: String] {
    ["city_id": city ?? "",
     "city_ids": Set(observers.values.flatMap(\.cities)).sorted().prefix(5).joined(separator: ","),
     "case_ids": Set(observers.values.flatMap(\.cases)).sorted().prefix(20).joined(separator: ","),
     "chat_ids": Set(observers.values.flatMap(\.chats)).sorted().prefix(10).joined(separator: ",")]
  }

  private func removeObserver(_ id: UUID) {
    let before = query
    observers[id] = nil
    if before != query { restart() }
  }

  private func broadcast(_ event: RealtimeEvent) {
    for observer in observers.values {
      if case .dropped = observer.continuation.yield(event) {
        observer.continuation.yield(.reset)
      }
    }
  }

  private func restart() {
    generation += 1
    let current = generation
    connection?.cancel()
    connected = false
    guard active, account != nil else { connection = nil; return }
    let query = query
    connection = Task { [weak self, api] in
      // Coalesce navigation/visibility changes, not data refreshes.
      do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
      var failures = 0
      while !Task.isCancelled {
        guard let self, self.generation == current else { return }
        do {
          try await api.listen(query: query) { [weak self] event in
            await self?.receive(event, generation: current)
          }
          failures = 0
        } catch {
          guard !Task.isCancelled, self.generation == current else { return }
          self.connected = false
          if let failure = error as? APIError, failure.status == 403 { return }
          failures = min(failures + 1, 6)
        }
        // Retry only a broken connection. Successful idle connections perform no data polling.
        let delay = min(30.0, pow(2.0, Double(failures))) + Double.random(in: 0...0.5)
        do { try await Task.sleep(for: .seconds(delay)) } catch { return }
      }
    }
  }

  private func receive(_ event: RealtimeEvent, generation expected: Int) {
    guard generation == expected else { return }
    connected = true
    broadcast(event)
  }
}
