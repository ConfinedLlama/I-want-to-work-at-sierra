"""Parse a private copy of a proposed edit. Never import or run the edited code."""

import ast
import io
import json
import re
import sys
import textwrap
import tokenize


def statement_starts(lines):
    """Find top-level logical lines, even when the excerpt starts inside a block."""
    # Ignore indentation only while tokenizing. A partial initial block can have
    # a dedent to a level we never saw. The parser still gets the original bytes.
    reader = iter(line.lstrip(" \t\f") for line in lines)
    at_start = True
    for token in tokenize.generate_tokens(reader.__next__):
        if token.type == tokenize.NEWLINE:
            at_start = True
        elif token.type not in (tokenize.NL, tokenize.COMMENT, tokenize.ENDMARKER):
            row = token.start[0] - 1
            if at_start and not lines[row][0].isspace() and token.string not in (
                "elif", "else", "except", "finally"
            ):
                yield row
            at_start = False


def selected_source(before, selected, after, reply, clipped):
    """Use the complete edited excerpt whenever its original is valid."""
    original = before + selected + after
    edited = before + reply + after
    try:
        ast.parse(original)
    except SyntaxError:
        # A repair may itself make the whole excerpt parseable.
        try:
            ast.parse(edited)
        except SyntaxError:
            pass
        else:
            return edited, 0

        # The excerpt's edges can cut off unrelated statements. Derive bounds
        # from the original, so the reply cannot move its own syntax boundary.
        first = before.count("\n")
        last = first + selected.count("\n")
        lines = io.StringIO(original).readlines()
        start, stop = 0, len(lines)
        for row in statement_starts(lines):
            if row <= first:
                start = row
            elif row > last:
                stop = row
                break
        left = before[len("".join(lines[:start])):]
        right = after[:len(after) - len("".join(lines[stop:]))]
        focused = left + reply + right
        # The first visible suite can be missing its header. Keep the actual
        # indentation and account for the added line in any error location.
        code = (line for line in lines if line.strip() and not line.lstrip().startswith("#"))
        if clipped and start == 0 and next(code, "")[:1].isspace():
            return "if True:\n" + focused, -1
        return focused, start
    return edited, 0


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
    except (tokenize.TokenError, ValueError, RecursionError):
        print("invalid")
    else:
        print("ok")


if __name__ == "__main__":
    main(sys.argv[1])
