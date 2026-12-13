import Foundation
import Testing

@testable import VoiceCore

private let legacyContext =
  #"{"file":"a.py","filetype":"python","buffer":1,"window":1000,"changedtick":3,"row":1,"column":4,"mode":"v","startLine":1,"code":"alpha = beta","selection":"alpha","identifiers":["alpha","beta"],"openFiles":["a.py"]}"#

@Test func visualSelectionIdentitySurvivesContextRoundTrip() throws {
  var json = try #require(
    JSONSerialization.jsonObject(with: Data(legacyContext.utf8)) as? [String: Any])
  let identity = #"[[0,1,1,0],[0,1,5,0],"inclusive",""]"#
  json["selectionState"] = identity
  let context = try JSONDecoder().decode(
    EditorContext.self, from: JSONSerialization.data(withJSONObject: json))
  #expect(context.selectionState == identity)
  let encoded = try #require(
    JSONSerialization.jsonObject(with: JSONEncoder().encode(context)) as? [String: Any])
  #expect(encoded["selectionState"] as? String == identity)
  #expect(encoded["selection"] as? String == "alpha")
}

@Test func legacyEditorContextRemainsDecodable() throws {
  let context = try JSONDecoder().decode(EditorContext.self, from: Data(legacyContext.utf8))
  #expect(context.selectionState == nil)
  #expect(context.selection == "alpha")
}
