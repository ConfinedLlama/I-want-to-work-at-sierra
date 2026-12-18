"""Parse a private copy of a proposed edit. Never import or run the edited code."""

import ast
import io
import json
import re
import sys
import textwrap
import tokenize


def logical_lines(lines):
    """Yield each logical line's first row and whether it needs more input."""
    # Ignore indentation while tokenizing. The first dedent can lead to a
    # level outside the captured excerpt. The parser gets the original bytes.
    reader = iter(line.lstrip(" \t\f") for line in lines)
    first = last = None
    try:
        for token in tokenize.generate_tokens(reader.__next__):
            if token.type == tokenize.NEWLINE:
                if first is not None:
                    yield first.start[0] - 1, first.string == "@" or last.string == ":"
                first = last = None
            elif token.type not in (tokenize.NL, tokenize.COMMENT, tokenize.ENDMARKER):
                if first is None:
                    first = token
                last = token
    except tokenize.TokenError as error:
        # An open bracket has tokens but no NEWLINE. An unfinished triple
        # quote may produce no token at all, only its opening position.
        row = (first.start if first is not None else error.args[1])[0] - 1
        if 0 <= row < len(lines):
            yield row, True


def parses(source):
    try:
        ast.parse(source)
    except SyntaxError:
        return False
    return True


def indentation(line):
    return re.match(r"[ \t\f]*", line).group()


def selected_source(before, selected, after, reply, clipped):
    """Check the whole edit first, then remove only incomplete excerpt edges."""
    original = before + selected + after
    edited = before + reply + after
    if parses(original) or parses(edited):
        return edited, 0

    first = before.count("\n")
    last = first + selected.count("\n")
    lines = io.StringIO(original).readlines()
    start, stop = 0, len(lines)
    level = None if clipped else 0
    for row, unfinished in logical_lines(lines):
        # Only a dedent can end a partial outer suite. Keep same-level
        # statements, including decorators and the try owning a handler.
        if row <= first and level != 0:
            indent = len(indentation(lines[row]).expandtabs())
            if level is None or indent < level:
                start, level = row, indent
        # Only discard a trailing run of incomplete logical lines. A complete
        # body keeps every preceding header, even when the edit is a repair.
        if row > last:
            stop = min(stop, row) if unfinished else len(lines)

    header = "if True:\n" if level else ""
    left = header + before[len("".join(lines[:start])):]
    right = after[:len(after) - len("".join(lines[stop:]))]
    # An unfinished statement can be the only visible body of the edited
    # header. Keep its indentation in the parser copy so a replacement
    # cannot orphan that body and a valid rename still has a suite. A row
    # shallower than the wrapped suite cannot be such a body.
    if stop < len(lines) and len(indentation(lines[stop]).expandtabs()) >= (level or 0):
        right += indentation(lines[stop]) + "pass"
    return left + reply + right, start - bool(header)


def snippet_source(source):
    source = textwrap.dedent(source)
    # Continuation clauses need a parent when checked outside their file.
    if re.match(r"(?:elif|else)\b", source.lstrip()):
        return "if True: pass\n" + source, -1
    if re.match(r"(?:except|finally)\b", source.lstrip()):
        return "try: pass\n" + source, -1
    return source, 0


def main(path):
    offset = 0
    try:
        with open(path, encoding="utf-8", newline="") as data:
            if path.endswith(".json"):
                source, offset = selected_source(**json.load(data))
            else:
                source, offset = snippet_source(data.read())
        ast.parse(source)
    except SyntaxError as error:
        print(max(1, (error.lineno or 1) + offset))
    except (ValueError, RecursionError):
        print("invalid")
    else:
        print("ok")


if __name__ == "__main__":
    main(sys.argv[1])
