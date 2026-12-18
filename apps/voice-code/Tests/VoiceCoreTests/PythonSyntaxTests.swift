import Foundation
import Testing

@testable import VoiceCode
@testable import VoiceCore

private func pythonResponse(_ code: String, question: String = "") throws -> String {
  let encoded = try JSONEncoder().encode(["code": code, "question": question])
  let body = try JSONEncoder().encode([
    "message": ["content": String(decoding: encoded, as: UTF8.self)]
  ])
  return String(decoding: body, as: UTF8.self)
}

@MainActor @Test func invalidPythonCannotReachInsertionAndAValidRetryPreservesFormatting()
  async throws
{
  let invalid = "def total(items):\n    private_name = )"
  let valid = "def total(items):\n    return sum(items)\n"
  let server = try await ReadinessHTTPFixture.start(
    body: pythonResponse(invalid), nextBodies: [pythonResponse(valid)])
  defer { server.stop() }
  var settings = Settings.load()
  settings.ollama = server.address
  var deliveries: [String] = []
  func generate() async throws {
    _ = try await PipelineCoordinator.run(
      transcript: "sum the items", mode: .python, intent: .insert,
      generate: { text in
        try await Models.code(instruction: text, settings: settings, context: nil, selectedText: "")
      },
      deliver: { deliveries.append($0) })
  }
  do {
    try await generate()
    Issue.record("Malformed Python should have been rejected.")
  } catch {
    #expect(error.localizedDescription.contains("line 2"))
    #expect(error.localizedDescription.contains("retry"))
    #expect(!error.localizedDescription.contains("private_name"))
  }
  #expect(deliveries.isEmpty)
  try await generate()
  #expect(deliveries == [valid])
}

@MainActor @Test func syntaxErrorsKeepTheClarificationAndAnswerAvailableForRetry() async throws {
  let server = try await ReadinessHTTPFixture.start(
    body: pythonResponse("", question: "Which count?"),
    nextBodies: [pythonResponse("user_count +="), pythonResponse("user_count += 1")])
  defer { server.stop() }
  let model = AppModel(captureTarget: { nil })
  model.mode = .python
  model.input = "increment count"
  model.settings.useContext = false
  model.settings.ollama = server.address
  func waitForReady() async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while model.busy && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(!model.busy)
  }
  model.tryInstruction()
  try await waitForReady()
  try #require(model.pendingQuestion?.question == "Which count?")
  model.answer = "user_count"
  model.answerQuestion()
  try await waitForReady()
  #expect(model.isError)
  #expect(model.result.isEmpty)
  #expect(model.pendingQuestion?.question == "Which count?")
  #expect(model.answer == "user_count")
  model.answerQuestion()
  try await waitForReady()
  #expect(!model.isError)
  #expect(model.result == "user_count += 1")
}

@Test(
  .serialized,
  arguments: [
    "    return café + 1\n",
    "    elif ready:\n        return target\n",
    "else:\n    total = 0",
    "except ValueError:\n    return None",
    "finally:\n    close()",
    "raise RuntimeError('This valid snippet must never run')",
  ])
func syntaxCheckAcceptsPythonSnippetsWithoutRunningThem(code: String) async throws {
  try await PythonSyntax.validate(code)
}

@Test(
  .serialized,
  arguments: [
    "while True:\n",
    "except ValueError:\n    count = ]",
    "if enabled:\n    run()\n  bad_indent()",
    "total = 1\u{0}2",
    "def broken()\n    pass",
  ])
func syntaxCheckRejectsMalformedBlocks(code: String) async {
  do {
    try await PythonSyntax.validate(code)
    Issue.record("Invalid syntax reached the user.")
  } catch {
    #expect(error.localizedDescription.contains("syntax check failed"))
  }
}

@Test func syntaxCheckRejectsOversizedSourceBeforeLaunchingPython() async {
  await #expect(throws: VoiceError.self) {
    try await PythonSyntax.validate(String(repeating: "é", count: 140_000)) { _ in
      Issue.record("Oversized input should not reach the parser.")
      return "ok"
    }
  }
}

@Test func unavailablePythonFailsClosedWithoutExposingSource() async {
  do {
    try await PythonSyntax.validate("private_name = 42") { _ in
      throw VoiceError.message("private_name")
    }
    Issue.record("Missing Python must prevent delivery.")
  } catch {
    #expect(error.localizedDescription.contains("Xcode Command Line Tools"))
    #expect(!error.localizedDescription.contains("private_name"))
  }
}

@Test func cancelledSyntaxCheckRemovesPrivateSourceBeforeReturning() async throws {
  let source = "π = 3.14"
  let (paths, writer) = AsyncStream.makeStream(of: URL.self)
  let task = Task {
    defer { writer.finish() }
    try await PythonSyntax.validate(source) { file in
      writer.yield(file)
      try await Task.sleep(for: .seconds(10))
      return "ok"
    }
  }
  defer { task.cancel() }
  var iterator = paths.makeAsyncIterator()
  let file = try #require(await iterator.next())
  let directory = file.deletingLastPathComponent()
  let files = FileManager.default
  #expect(try String(contentsOf: file, encoding: .utf8) == source)
  #expect(try files.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
  #expect(try files.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int == 0o700)
  task.cancel()
  await #expect(throws: CancellationError.self) { try await task.value }
  #expect(!files.fileExists(atPath: directory.path))
}

private func neovimPlacement(mode: String, line: String, column: Int) -> PythonPlacement {
  PythonPlacement(
    neovim: EditorContext(
      file: "totals.py", filetype: "python", buffer: 1, window: 1001, changedtick: 3, row: 2,
      column: column, mode: mode, startLine: 1, code: "def f():\n\(line)\nreturn_value = 0\n",
      selection: "", identifiers: [], openFiles: []))
}

@Test func syntaxCheckUsesTheIndentationBeforeTheNeovimCursor() async throws {
  // Neovim pastes later lines as written, so a valid reply at column 4 indents only them.
  let reply = "x = 1\n    y = 2"
  try await PythonSyntax.validate(
    reply, placement: neovimPlacement(mode: "i", line: "    ", column: 4))
  try await PythonSyntax.validate(
    reply, placement: neovimPlacement(mode: "n", line: "    ", column: 3))
  await #expect(throws: VoiceError.self) { try await PythonSyntax.validate(reply) }
  await #expect(throws: VoiceError.self) {
    try await PythonSyntax.validate(
      "    x = 1\n    y = 2", placement: neovimPlacement(mode: "i", line: "    ", column: 4))
  }
  // At the end of an expression this produces a valid chained assignment.
  try await PythonSyntax.validate(
    reply, placement: neovimPlacement(mode: "i", line: "    z = ", column: 8))
  await #expect(throws: VoiceError.self) {
    try await PythonSyntax.validate(
      reply, placement: neovimPlacement(mode: "i", line: "    z + ", column: 8))
  }
}

private struct ParserEdit: Decodable {
  let before, selected, after, reply: String
}

@Test func inlineEditsCheckTheExactByteColumnAndKeepTheSuffix() async throws {
  let prefix = "    return {'猫': 1, "
  let placement = neovimPlacement(mode: "i", line: prefix + "}", column: prefix.utf8.count)
  try await PythonSyntax.validate("'dogs': 2", placement: placement)
  // The same text would be valid alone but is missing a key in this dictionary.
  do {
    try await PythonSyntax.validate("dogs = 2", placement: placement)
    Issue.record("An invalid insertion reached the editor")
  } catch {
    #expect(error.localizedDescription.contains("Neovim excerpt near line 2"))
    #expect(!error.localizedDescription.contains("dogs"))
  }
  // In Normal mode a paste follows the whole cursor character, even at EOF.
  for name in ["café", "cafe\u{301}"] {
    let base = "label = '🐍'\nreturn_value = "
    let context = EditorContext(
      file: "totals.py", filetype: "python", buffer: 1, window: 1001, changedtick: 3, row: 32,
      column: "return_value = caf".utf8.count, mode: "n", startLine: 31,
      code: base + name, selection: "", identifiers: [], openFiles: [])
    let end = PythonPlacement(neovim: context)
    try await PythonSyntax.validate(" * 2", placement: end)
    let copy = try end.input(for: " * 2")
    let parts = try JSONDecoder().decode(ParserEdit.self, from: copy.data)
    #expect(parts.before.utf8.elementsEqual((base + name).utf8))
    #expect(parts.after == "")
  }
}

@Test func inlineEditsNeverGuessAtInvalidByteColumns() async {
  for column in [-1, 5, 20, Int.max] {
    let placement = neovimPlacement(mode: "i", line: "    猫", column: column)
    await #expect(throws: VoiceError.self) {
      try await PythonSyntax.validate("x", placement: placement) { _ in
        Issue.record("Unlocatable cursor positions must fail before parsing")
        return "ok"
      }
    }
  }
}

private func selectedEntry() -> EditorContext {
  let prefix = "label = '🐍'\ndata = {'猫': 1, "
  let selected = "'猫': 1,"
  return EditorContext(
    file: "totals.py", filetype: "python", buffer: 1, window: 1001, changedtick: 3, row: 32,
    column: "data = {'猫': 1, ".utf8.count, mode: "v", startLine: 31,
    code: prefix + selected + "}", selection: selected, selectionOffset: prefix.utf8.count,
    identifiers: [], openFiles: [])
}

@Test func characterwiseEditsCheckTheExactOccurrenceWithoutChangingTheReply() async throws {
  let context = selectedEntry()
  let placement = PythonPlacement(neovim: context)
  let fragment = "'a': 1, 'b': 2,"
  let server = try await ReadinessHTTPFixture.start(
    body: pythonResponse(fragment), nextBodies: [pythonResponse("'a': 1, 'b': ),")])
  defer { server.stop() }
  let settings = Settings(
    whisper: "", model: "", ollama: server.address, codingModel: "fixture", nvim: "", socket: "",
    useContext: true)
  let reply = try await Models.code(
    instruction: "replace the entry", settings: settings, context: context, selectedText: "",
    placement: placement)
  #expect(reply.code == fragment)
  let input = try placement.input(for: reply.code)
  let parts = try JSONDecoder().decode(ParserEdit.self, from: input.data)
  #expect(parts.before == "label = '🐍'\ndata = {'猫': 1, ")
  #expect(parts.after == "}")
  #expect(parts.selected == "'猫': 1,")
  #expect(parts.reply == fragment)
  #expect(input.firstLine == 31)
  do {
    _ = try await Models.code(
      instruction: "replace the entry", settings: settings, context: context, selectedText: "",
      placement: placement)
    Issue.record("Malformed dictionary fragment reached insertion")
  } catch {
    #expect(error.localizedDescription.contains("Neovim excerpt near line 32"))
    #expect(!error.localizedDescription.contains("猫"))
  }
  // Valid as a standalone statement, invalid in the selected dictionary.
  await #expect(throws: VoiceError.self) {
    try await PythonSyntax.validate("x = 2", placement: placement)
  }
  await #expect(throws: VoiceError.self) {
    try await PythonSyntax.validate(
      fragment, placement: neovimPlacement(mode: "V", line: "    data = {'a': 1}", column: 12))
  }
}

@Test func characterwiseEditsNeverGuessWhenTheSelectionIsOutsideTheExcerpt() async {
  for offset in [nil, -1, 0, Int.max] as [Int?] {
    var context = selectedEntry()
    context.selectionOffset = offset
    let placement = PythonPlacement(neovim: context)
    await #expect(throws: VoiceError.self) {
      try await PythonSyntax.validate("x", placement: placement) { _ in
        Issue.record("A missing or mismatched selection must fail before parsing")
        return "ok"
      }
    }
  }
}

@Test func characterwiseEditsIgnoreBlocksCutAtTheExcerptEdges() async throws {
  // The excerpt starts inside one function body and ends inside another, as a bounded excerpt does.
  let prefix = [
    "        total += item", "    return total", "", "@cache", "def label(name):", "    if name:",
    "        return {'name': ",
  ].joined(separator: "\n")
  let selected = "name"
  let suffix = ["}", "    else:", "        return None", "", "def other():", "    while True:"]
    .joined(separator: "\n")
  let context = EditorContext(
    file: "totals.py", filetype: "python", buffer: 1, window: 1001, changedtick: 3, row: 56,
    column: 22, mode: "v", startLine: 50, code: prefix + selected + suffix, selection: selected,
    selectionOffset: prefix.utf8.count, identifiers: [], openFiles: [])
  let placement = PythonPlacement(neovim: context)
  try await PythonSyntax.validate("name.title()", placement: placement)
  do {
    try await PythonSyntax.validate("name.title(", placement: placement)
    Issue.record("An unmatched parenthesis in the selected statement reached insertion")
  } catch {
    #expect(error.localizedDescription.contains("excerpt near line 56."))
  }
}

@Test(arguments: ["", "        partial = True\n    return partial\n"])
func visualEditsRespectPythonLogicalLines(incomplete: String) async throws {
  func placement(_ before: String, _ selection: String, _ after: String) -> PythonPlacement {
    let origin = incomplete + before
    let row = 20 + origin.filter { $0 == "\n" }.count
    let column = origin.utf8.reversed().prefix { $0 != 10 }.count
    return PythonPlacement(
      neovim: EditorContext(
        file: "report.py", filetype: "python", buffer: 1, window: 1001, changedtick: 3,
        row: row, column: column, mode: "v", startLine: 20, code: origin + selection + after,
        selection: selection, selectionOffset: origin.utf8.count, identifiers: [], openFiles: []))
  }
  let list = placement("values = [\n", "1", ",\n2,\n]\nother = 3")
  try await PythonSyntax.validate("7", placement: list)
  await #expect(throws: VoiceError.self) {
    try await PythonSyntax.validate("x = 1", placement: list)
  }
  let method = placement(
    "def f():\n    sql = \"\"\"\nSELECT *\nFROM t\n\"\"\"\n    return sql.", "upper", "()")
  try await PythonSyntax.validate("lower", placement: method)
  await #expect(throws: VoiceError.self) {
    try await PythonSyntax.validate("bad)", placement: method)
  }
  let literal = placement("message = '''\n", "hello", "\n'''\nresult = message")
  try await PythonSyntax.validate("a note with ) and ]", placement: literal)
}

@Test func blankContinuationLinesRetainExpressionContext() async throws {
  for mode in ["n", "i"] {
    let placement = PythonPlacement(
      neovim: EditorContext(
        file: "values.py", filetype: "python", buffer: 1, window: 1, changedtick: 3, row: 2,
        column: 0, mode: mode, startLine: 1, code: "lookup = {\n\n}", selection: "",
        identifiers: [], openFiles: []))
    await #expect(throws: VoiceError.self) {
      try await PythonSyntax.validate("answer = 42", placement: placement)
    }
    try await PythonSyntax.validate("'answer': 42", placement: placement)
  }
}

@Test func editsInsideLongFunctionsKeepTheEnclosingIndentation() async throws {
  // The 100-line lookback cannot include the start of a 132-line function.
  func insertion(startLine: Int) -> PythonPlacement {
    let earlier = String(repeating: "    count = 0\n", count: 100)
    return PythonPlacement(
      neovim: EditorContext(
        file: "long.py", filetype: "python", buffer: 1, window: 1, changedtick: 3,
        row: startLine + 100, column: "    values = [".utf8.count, mode: "i",
        startLine: startLine, code: earlier + "    values = []\n    return values",
        selection: "", identifiers: [], openFiles: []))
  }
  let clipped = insertion(startLine: 32)
  try await PythonSyntax.validate("count", placement: clipped)
  do {
    try await PythonSyntax.validate("count = 2", placement: clipped)
    Issue.record("An assignment was accepted inside a list")
  } catch {
    #expect(error.localizedDescription.contains("Neovim excerpt near line 132"))
  }
  // An indented first line of the actual file still has no enclosing block.
  await #expect(throws: VoiceError.self) {
    try await PythonSyntax.validate("count", placement: insertion(startLine: 1))
  }
}

@Test(
  arguments: ["n", "i", "v"],
  [
    "def f():\n" + String(repeating: "    count = 0\n", count: 99),
    String(repeating: "# Totals for the report\n", count: 100),
  ])
func editsAfterACompleteFirstLineIgnoreATruncatedTrailingHeader(mode: String, earlier: String)
  async throws
{
  let selection = mode == "v" ? "total = 1" : ""
  let placement = PythonPlacement(
    neovim: EditorContext(
      file: "long.py", filetype: "python", buffer: 1, window: 1, changedtick: 3, row: 132,
      column: 0, mode: mode, startLine: 32, code: earlier + selection + "\n\ndef g():",
      selection: selection, selectionOffset: mode == "v" ? earlier.utf8.count : nil,
      identifiers: [], openFiles: []))
  try await PythonSyntax.validate("y = 2", placement: placement)
  do {
    try await PythonSyntax.validate("y = )", placement: placement)
    Issue.record("Malformed Python was accepted before a truncated header")
  } catch {
    #expect(error.localizedDescription.contains("Neovim excerpt near line 132."))
  }
}

@Test(arguments: [
  "    def later(self):", "    def later(self):\n        \"\"\"A long description",
  "    def later(self):\n        return summarize(", "    '''An unfinished sibling string",
])
func editsInClippedClassMethodsIgnoreIncompleteSiblings(tail: String) async throws {
  // The excerpt starts in an earlier method, then reaches a complete method.
  let earlier = String(repeating: "        total = 0\n", count: 98)
  let method = "    def report(self):\n        total = 1\n        \n        return total\n"
  let placement = PythonPlacement(
    neovim: EditorContext(
      file: "report.py", filetype: "python", buffer: 1, window: 1, changedtick: 3, row: 132,
      column: 8, mode: "i", startLine: 32, code: earlier + method + tail,
      selection: "", identifiers: [], openFiles: []))
  try await PythonSyntax.validate("total += 1", placement: placement)
  do {
    try await PythonSyntax.validate("total = )", placement: placement)
    Issue.record("An invalid assignment was accepted inside a method")
  } catch {
    #expect(error.localizedDescription.contains("Neovim excerpt near line 132."))
  }
}

@Test(arguments: ["    def later(self):", "    @property", "    x = summarize("])
func clippedMethodBodiesIgnoreAShallowerIncompleteSibling(tail: String) async throws {
  // The excerpt starts inside a method whose header is above the 100-line window.
  let before = String(repeating: "        total = 1\n", count: 99) + "        "
  let placement = reportPlacement(before, "\n        return total\n\n" + tail, startLine: 32)
  try await PythonSyntax.validate("total += 1", placement: placement)
  do {
    try await PythonSyntax.validate("total = )", placement: placement)
    Issue.record("An invalid assignment was accepted inside a clipped method")
  } catch {
    #expect(error.localizedDescription.contains("Neovim excerpt near line 131."))
  }
}

@Test func clippedMethodsKeepUnindentedContinuationLinesInTheExpression() async throws {
  for (open, entry, close) in [("[", "count", "]"), ("{", "'count': count", "}")] {
    let lines = [
      "        return 0", "    def report(self, count):", "        values = " + open, "",
      close, "        return values", "    def later(",
    ]
    let placement = PythonPlacement(
      neovim: EditorContext(
        file: "report.py", filetype: "python", buffer: 1, window: 1, changedtick: 3, row: 35,
        column: 0, mode: "n", startLine: 32, code: lines.joined(separator: "\n"),
        selection: "", identifiers: [], openFiles: []))
    try await PythonSyntax.validate(entry, placement: placement)
    // A statement is valid on its own but cannot replace a list or dictionary entry.
    do {
      try await PythonSyntax.validate("count = 1", placement: placement)
      Issue.record("The parser lost the enclosing expression")
    } catch {
      #expect(error.localizedDescription.contains("Neovim excerpt near line 35."))
    }
  }
}

private func reportPlacement(
  _ before: String, _ after: String, startLine: Int
) -> PythonPlacement {
  PythonPlacement(
    neovim: EditorContext(
      file: "report.py", filetype: "python", buffer: 1, window: 1, changedtick: 3,
      row: startLine + before.filter { $0 == "\n" }.count,
      column: before.utf8.reversed().prefix { $0 != 10 }.count, mode: "i", startLine: startLine,
      code: before + after, selection: "", identifiers: [], openFiles: []))
}

@Test(
  arguments: [1, 32],
  [
    "    def later(self):", "    def later(self):\n        \"\"\"A long description",
    "    def later(self):\n        return summarize(", "    @property",
    "    @property\n    def later(self):", "        return summarize(",
    "        if total:\n            return total\n        else:",
  ])
func editsBelowAVisibleClassHeaderIgnoreAnIncompleteTail(startLine: Int, tail: String)
  async throws
{
  let earlier = startLine == 1 ? "" : "    return 0\n\n"
  let before = earlier + "class Report:\n    def a(self):\n        total = 1\n        "
  let placement = reportPlacement(
    before, "\n        total += 2\n\n" + tail, startLine: startLine)
  try await PythonSyntax.validate("total += 1", placement: placement)
  let line = startLine + before.filter { $0 == "\n" }.count
  do {
    try await PythonSyntax.validate("total = )", placement: placement)
    Issue.record("An invalid assignment was accepted inside a method")
  } catch {
    #expect(error.localizedDescription.contains("Neovim excerpt near line \(line)."))
  }
}

@Test(arguments: [1, 32])
func editsBeforeAnIncompleteTailStillCheckTheFollowingCompleteCode(startLine: Int) async throws {
  let placement = reportPlacement(
    "class Report:\n    def a(self):\n        ",
    "total = 1\n        return total\n\n    def later(self):", startLine: startLine)
  try await PythonSyntax.validate("count = 0\n        ", placement: placement)
  // The trailing newline would move the next statement out of the method.
  await #expect(throws: VoiceError.self) {
    try await PythonSyntax.validate("count = 0\n", placement: placement)
  }
}

@Test(arguments: [1, 32])
func decoratorEditsStayAttachedToTheirDefinition(startLine: Int) async throws {
  let placement = reportPlacement(
    "class Report:\n    @mark(\"x\", [",
    "])\n    def a(self):\n        return 1\n\n    def later(self):", startLine: startLine)
  try await PythonSyntax.validate("1, 2", placement: placement)
  await #expect(throws: VoiceError.self) {
    try await PythonSyntax.validate("x = 1", placement: placement)
  }
}

@Test(arguments: [(1, false), (32, false), (32, true)], ["i", "v"])
func definitionEditsKeepTheirDecorators(excerpt: (startLine: Int, method: Bool), mode: String)
  async throws
{
  let indent = excerpt.method ? "    " : ""
  let before =
    (excerpt.method ? "        return 0\n\n" : "import app\n\n")
    + "\(indent)@app.first\n\(indent)@app.second\n\(indent)"
  let definition = "def total(self):\n\(indent)    return 1"
  let selected = mode == "v" ? definition : ""
  let after = (mode == "v" ? "" : definition) + "\n\n\(indent)def later(self):"
  let placement = PythonPlacement(
    neovim: EditorContext(
      file: "report.py", filetype: "python", buffer: 1, window: 1, changedtick: 3,
      row: excerpt.startLine + 4, column: indent.utf8.count, mode: mode,
      startLine: excerpt.startLine, code: before + selected + after, selection: selected,
      selectionOffset: selected.isEmpty ? nil : before.utf8.count, identifiers: [], openFiles: []))
  let separator = mode == "v" ? "" : "\n\(indent)"
  let valid = mode == "v" ? "def total(self): return 2" : "@app.third"
  try await PythonSyntax.validate(valid + separator, placement: placement)
  // Python permits only another decorator, a function or a class after a decorator.
  await #expect(throws: VoiceError.self) {
    try await PythonSyntax.validate("total = 1" + separator, placement: placement)
  }
}

@Test(arguments: ["", "\n    return 1"])
func repairingADecoratedDefinitionIgnoresAnIncompleteSibling(body: String) async throws {
  let before = "import app\n\n@app.first\n"
  let placement = PythonPlacement(
    neovim: EditorContext(
      file: "report.py", filetype: "python", buffer: 1, window: 1, changedtick: 3,
      row: 4, column: 0, mode: "v", startLine: 1, code: before + "?" + body + "\n\ndef later():",
      selection: "?", selectionOffset: before.utf8.count, identifiers: [], openFiles: []))
  try await PythonSyntax.validate(
    body.isEmpty ? "def total(): return 1" : "def total():", placement: placement)
  await #expect(throws: VoiceError.self) {
    try await PythonSyntax.validate(
      body.isEmpty ? "total = 1" : "if total:", placement: placement)
  }
}

@Test func repairsIgnoreAnIncompleteSibling() async throws {
  let placement = reportPlacement(
    "class Report:\n    def a(self):\n        total = ",
    "\n        return total\n\n    def later(self):", startLine: 1)
  try await PythonSyntax.validate("1", placement: placement)
  await #expect(throws: VoiceError.self) {
    try await PythonSyntax.validate("1 +", placement: placement)
  }
}

@Test(arguments: [1, 32], ["loop", "expression", "visual"])
func repairingAnIncompleteLineCannotHideBrokenFollowingCode(startLine: Int, kind: String)
  async throws
{
  let loop = kind == "loop"
  let selected = kind == "visual" ? "?" : ""
  let before =
    "def tally(xs):\n    total = 0\n" + (loop ? "    for x in xs:\n        " : "    total = ")
  let after = "\n    return total\n" + (startLine == 1 ? "" : "\ndef later():")
  let placement = PythonPlacement(
    neovim: EditorContext(
      file: "tally.py", filetype: "python", buffer: 1, window: 1, changedtick: 3,
      row: startLine + (loop ? 3 : 2), column: loop ? 8 : 12,
      mode: selected.isEmpty ? "i" : "v", startLine: startLine, code: before + selected + after,
      selection: selected, selectionOffset: selected.isEmpty ? nil : before.utf8.count,
      identifiers: [], openFiles: []))
  let repair = loop ? "total += x" : "1"
  try await PythonSyntax.validate(repair, placement: placement)
  // Dedenting the second line of the reply breaks the existing return statement.
  await #expect(throws: VoiceError.self) {
    try await PythonSyntax.validate(repair + "\nprint(total)", placement: placement)
  }
}

@Test(arguments: [1, 32])
func repairingAHeaderKeepsItsIndentedBody(startLine: Int) async throws {
  let prefix = "def tally(xs):\n    "
  let tail = "\n        return 1\n    return 0\n" + (startLine == 1 ? "" : "\ndef later():")
  let placement = PythonPlacement(
    neovim: EditorContext(
      file: "tally.py", filetype: "python", buffer: 1, window: 1, changedtick: 3,
      row: startLine + 1, column: 4, mode: "v", startLine: startLine, code: prefix + "?" + tail,
      selection: "?", selectionOffset: prefix.utf8.count, identifiers: [], openFiles: []))
  try await PythonSyntax.validate("if xs:", placement: placement)
  await #expect(throws: VoiceError.self) {
    try await PythonSyntax.validate("print(xs)", placement: placement)
  }
}

@Test(arguments: [1, 32], ["except", "finally", "else", "elif ready"])
func insertingAboveAClauseKeepsItsBody(startLine: Int, clause: String) async throws {
  let tail = startLine == 1 ? "" : "\n@cache\ndef later():  # clipped"
  let placement = reportPlacement("", "\n\(clause):\n    recover()" + tail, startLine: startLine)
  let header = clause == "except" || clause == "finally" ? "try:" : "if ready:"
  try await PythonSyntax.validate(header + "\n    work()", placement: placement)
  await #expect(throws: VoiceError.self) {
    try await PythonSyntax.validate("work()", placement: placement)
  }
}

@Test(arguments: [1, 32], [true, false])
func replacingBrokenTryOrHandlerKeepsTheOtherHalf(startLine: Int, missingTry: Bool) async throws {
  let before = missingTry ? "" : "try:\n    load()\n"
  let after =
    (missingTry ? "\n    load()\nexcept ValueError:" : "") + "\n    recover()\n"
    + (startLine == 1 ? "" : "def later():\n    return summarize(")
  let placement = PythonPlacement(
    neovim: EditorContext(
      file: "load.py", filetype: "python", buffer: 1, window: 1, changedtick: 3,
      row: startLine + (missingTry ? 0 : 2), column: 0, mode: "v", startLine: startLine,
      code: before + "?" + after, selection: "?", selectionOffset: before.utf8.count,
      identifiers: [], openFiles: []))
  try await PythonSyntax.validate(missingTry ? "try:" : "except ValueError:", placement: placement)
  await #expect(throws: VoiceError.self) {
    try await PythonSyntax.validate("if ready:", placement: placement)
  }
}

@Test(arguments: [1, 32], ["\"\"\"A long description", "return calculate(", "if ready:"])
func headerEditsRetainTheIndentationOfAnUnfinishedBody(startLine: Int, opening: String) async throws
{
  let method = startLine > 1
  let indent = method ? "    " : ""
  let before = method ? "        return 0\n\n    " : "import app\n\n"
  let selected = "def price():"
  let body = "\n\(indent)    # price calculation\n\(indent)    \(opening)"
  let placement = PythonPlacement(
    neovim: EditorContext(
      file: "price.py", filetype: "python", buffer: 1, window: 1, changedtick: 3,
      row: startLine + 2, column: indent.utf8.count, mode: "v", startLine: startLine,
      code: before + selected + body, selection: selected, selectionOffset: before.utf8.count,
      identifiers: [], openFiles: []))
  // An assignment would leave the body indented without a containing block.
  await #expect(throws: VoiceError.self) {
    try await PythonSyntax.validate("price = 10", placement: placement)
  }
  try await PythonSyntax.validate("def new_price():", placement: placement)
}

@Test func decoratorSurvivesRenamingAFunctionWithAClippedDocstring() async throws {
  let placement = reportPlacement("@cache\ndef price", "():\n\t\"\"\"More text", startLine: 1)
  try await PythonSyntax.validate("_with_tax", placement: placement)
  await #expect(throws: VoiceError.self) {
    try await PythonSyntax.validate("(): pass #", placement: placement)
  }
}
