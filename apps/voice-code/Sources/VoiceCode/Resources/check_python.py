"""Parse a private copy of a proposed edit. Never import or run the edited code."""

import ast
import io
import json
import re
import sys
import textwrap
import tokenize


def logical_lines(lines):
    """Yield each logical line's first row and whether it starts a statement."""
    # Ignore indentation only while tokenizing. A partial initial block can have
    # a dedent to a level we never saw. The parser still gets the original bytes.
    reader = iter(line.lstrip(" \t\f") for line in lines)
    at_start = True
    decorated = False
    try:
        for token in tokenize.generate_tokens(reader.__next__):
            if token.type == tokenize.NEWLINE:
                at_start = True
            elif token.type not in (tokenize.NL, tokenize.COMMENT, tokenize.ENDMARKER):
                if at_start:
                    clause = token.string in ("elif", "else", "except", "finally")
                    yield token.start[0] - 1, not (clause or decorated)
                    decorated = token.string == "@"
                at_start = False
    except tokenize.TokenError as error:
        # A truncated triple-quoted string never yields its first token. Its
        # opening line can still end the preceding statement.
        row = error.args[1][0] - 1
        if at_start and 0 <= row < len(lines):
            yield row, True


def parses(source):
    try:
        ast.parse(source)
    except SyntaxError:
        return False
    return True


def selected_source(before, selected, after, reply, clipped):
    """Use the complete edited excerpt whenever its original is valid."""
    original = before + selected + after
    edited = before + reply + after
    # A repair may itself make the whole excerpt parseable.
    if parses(original) or parses(edited):
        return edited, 0

    # The excerpt's edges can cut off unrelated statements. Derive the start
    # and the candidate stops from the original, not from the reply's syntax.
    first = before.count("\n")
    last = first + selected.count("\n")
    lines = io.StringIO(original).readlines()
    start, stops = 0, [len(lines)]
    # In a clipped class the shallowest visible statements can be sibling
    # methods. Keep the entire enclosing statement, including continuations.
    level = None if clipped else 0
    for row, starts_statement in logical_lines(lines):
        if row > last:
            stops.append(row)
        if not starts_statement:
            continue
        indent = len(re.match(r"[ \t\f]*", lines[row]).group().expandtabs())
        if level is None:
            level = indent
        if row <= first and indent <= level:
            start, level = row, indent

    # The first visible suite can be missing its header. Keep the actual
    # indentation and account for the added line in any error location.
    header = "if True:\n" if level else ""
    left = header + before[len("".join(lines[:start])):]
    # Decide how much context to keep independently of the reply. A bare name
    # can stand in for an expression, assignment target or statement. A header
    # keeps an existing indented body attached when repairing its first line.
    # Only a definition can follow a decorator, so try a function in both forms.
    probes = (selected, "_", "if True:", "def _(): pass", "def _():")
    for stop in sorted(stops, reverse=True):
        right = after[:len(after) - len("".join(lines[stop:]))]
        if any(parses(left + probe + right) for probe in probes):
            return left + reply + right, start - bool(header)
    # No reliable boundary. Validate the proposed repair against all later lines.
    return left + reply + after, start - bool(header)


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
