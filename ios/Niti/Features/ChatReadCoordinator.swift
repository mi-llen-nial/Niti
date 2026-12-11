import Foundation

/// Coalesces visible read boundaries without cancelling a request when row geometry changes.
/// Network failures keep the boundary pending for the next event or foreground transition.
@MainActor final class ChatReadCoordinator {
  typealias Write = @MainActor (String, Int) async throws -> Void
  private let write: Write
  private let settleDelay: Duration
  private var task: Task<Void, Never>?
  private var generation = 0
  private var active = false
  private var visible: [String: Int] = [:]
  private(set) var confirmed: [String: Int] = [:]
  var didAdvance: (@MainActor () async -> Void)?

  init(settleDelay: Duration = .milliseconds(180), write: @escaping Write = { id, seq in
    try await ProductRepository().readChat(id, seq: seq)
  }) {
    self.settleDelay = settleDelay
    self.write = write
  }

  func reconcile(_ boundaries: [String: Int]) {
    confirmed.merge(boundaries, uniquingKeysWith: max)
  }

  func update(visible: [String: Int], active: Bool) {
    self.visible = visible
    self.active = active
    if !active {
      generation += 1
      task?.cancel()
      task = nil
      return
    }
    guard task == nil, !unconfirmed.isEmpty else { return }
    generation += 1
    let current = generation
    task = Task {
      defer { if generation == current { task = nil } }
      do {
        // Let a fast scroll settle, but never restart a request already on the wire.
        try await Task.sleep(for: settleDelay)
        while active && generation == current {
          var advanced = false
          while active && generation == current {
            let pending = unconfirmed
            guard !pending.isEmpty else { break }
            for (id, seq) in pending.sorted(by: { $0.key < $1.key }) {
              try Task.checkCancellation()
              guard active, generation == current else { return }
              try await write(id, seq)
              confirmed[id] = max(confirmed[id] ?? 0, seq)
              advanced = true
            }
          }
          guard advanced, active, generation == current, !Task.isCancelled else { break }
          await didAdvance?()
          // Geometry can advance while metadata is refreshing; drain that boundary too.
        }
      } catch {
        // The next invalidation, changed viewport or activation retries idempotently.
      }
    }
  }

  private var unconfirmed: [String: Int] {
    visible.filter { $0.value > (confirmed[$0.key] ?? 0) }
  }
}
