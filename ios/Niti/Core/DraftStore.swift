import Foundation

struct CaseDraft: Codable, Hashable {
  var category = "meeting"
  var cityID: String?
  var districtID = ""
  var story = ""
  var signs = ""
  var place = ""
  var occurred = ""
  var question = ""
  var answer = ""
  var anonymous = true
  var latitude = 43.2389
  var longitude = 76.8897
  var locationChosen = false
  var lostDirection = "lost"
  var lostKind = "item"
  var photos: [Data]?
  var searchAllowed = false
  var hasContent: Bool { !story.isEmpty || !place.isEmpty || !question.isEmpty || !signs.isEmpty || !(photos ?? []).isEmpty }
}
enum DraftStore {
  private static func url(_ userID: String) throws -> URL {
    let base = try FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
    ).appendingPathComponent("Drafts", isDirectory: true)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    return base.appendingPathComponent(userID + ".json")
  }
  static func load(userID: String) -> CaseDraft? {
    guard let file = try? url(userID), let data = try? Data(contentsOf: file) else { return nil }
    return try? JSONDecoder().decode(CaseDraft.self, from: data)
  }
  static func save(_ draft: CaseDraft, userID: String) throws {
    var file = try url(userID)
    try JSONEncoder().encode(draft).write(to: file, options: [.atomic, .completeFileProtection])
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try file.setResourceValues(values)
  }
  static func remove(userID: String) {
    if let file = try? url(userID) { try? FileManager.default.removeItem(at: file) }
  }
}
