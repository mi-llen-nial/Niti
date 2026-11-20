import Foundation

struct Cached<Value: Codable>: Codable {
  let savedAt: Date
  let value: Value
}
enum CacheStore {
  // Keep the existing on-device directory so cached data survives the rename.
  private static func directory() throws -> URL {
    let url = try FileManager.default.url(
      for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
    ).appendingPathComponent("Findudu", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }
  static func save<T: Codable>(_ value: T, key: String) {
    guard let base = try? directory(),
      let data = try? JSONEncoder().encode(Cached(savedAt: .now, value: value))
    else { return }
    try? data.write(
      to: base.appendingPathComponent(key + ".json"), options: [.atomic, .completeFileProtection])
  }
  static func load<T: Codable>(_ type: T.Type, key: String) -> T? {
    guard let base = try? directory(),
      let data = try? Data(contentsOf: base.appendingPathComponent(key + ".json")),
      let cache = try? JSONDecoder().decode(Cached<T>.self, from: data),
      Date.now.timeIntervalSince(cache.savedAt) < 86400
    else { return nil }
    return cache.value
  }
  static func clear() {
    if let base = try? directory() { try? FileManager.default.removeItem(at: base) }
  }
}
