"""Offline macOS coding dictation benchmark. No microphone, editor, or project data."""

import argparse
import json
from pathlib import Path
import re
import statistics
import subprocess
import tempfile
import time


WORDS_PER_MINUTE = 175

# Each phrase is paired with the specific coding vocabulary to preserve.
CORPUS = (
    ("Increment user count by one.", "user count"),
    ("Sort the list by file size.", "file size"),
    ("Create a function that returns even numbers.", "even numbers"),
    ("Handle an index error in the loop.", "index error"),
    ("Parse the JSON response into a dictionary.", "JSON"),
    ("Set the request timeout to ten seconds.", "request timeout"),
    ("Use binary search to find the target.", "binary search"),
    ("Append the file path to the queue.", "file path"),
)


def words(text):
    # Count snake_case as spoken words. Keep other spelling differences visible.
    numeric = {"1": "one", "10": "ten"}
    return [numeric.get(word, word) for word in re.findall(r"[^\W_]+", text.casefold())]


def edit_count(reference, actual):
    previous = list(range(len(actual) + 1))
    for i, expected in enumerate(reference, 1):
        current = [i]
        for j, observed in enumerate(actual, 1):
            current.append(
                min(
                    current[-1] + 1,
                    previous[j] + 1,
                    previous[j - 1] + (observed != expected),
                )
            )
        previous = current
    return previous[-1]


def run(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True, timeout=180)


def measure(args, directory, reference, term):
    source = directory / "speech.aiff"
    wav = directory / "input.wav"
    output = directory / "transcript"
    run(
        "/usr/bin/say",
        "-v",
        args.voice,
        "-r",
        str(WORDS_PER_MINUTE),
        "-o",
        source,
        reference,
    )
    run("/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", source, wav)

    # Time the same cold CLI invocation as VoiceCode, excluding speech synthesis and conversion.
    command = [
        args.cli,
        "-m",
        args.model,
        "-f",
        wav,
        "-otxt",
        "-of",
        output,
        "-np",
        "-l",
        "auto",
    ]
    if args.prompt:
        command.extend(["--prompt", args.prompt])
    started = time.perf_counter()
    run(*command)
    elapsed = time.perf_counter() - started
    transcript = output.with_suffix(".txt").read_text(encoding="utf-8").strip()
    expected, actual, target = words(reference), words(transcript), words(term)
    return {
        "reference": reference,
        "transcript": transcript,
        "term": term,
        "term_present": any(
            actual[i : i + len(target)] == target for i in range(len(actual))
        ),
        "word_edits": edit_count(expected, actual),
        "cli_ms": round(elapsed * 1000),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--model", type=Path, required=True, help="Existing whisper.cpp .bin model"
    )
    parser.add_argument("--cli", default="whisper-cli", help="Path to whisper-cli")
    parser.add_argument(
        "--voice", default="Samantha", help="Installed macOS speech voice"
    )
    parser.add_argument(
        "--prompt", default="", help="Optional synthetic identifier hints"
    )
    args = parser.parse_args()
    if not args.model.is_file():
        parser.error("Choose an existing model file with --model.")
    rows = []
    try:
        for phrase, term in CORPUS:
            with tempfile.TemporaryDirectory(prefix="voicecode-eval-") as folder:
                rows.append(measure(args, Path(folder), phrase, term))
    except subprocess.CalledProcessError as error:
        parser.error(
            f"{error.cmd[0]} exited with {error.returncode}. {error.stderr[-500:]}"
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        parser.error(str(error))

    total_words = sum(len(words(phrase)) for phrase, _ in CORPUS)
    report = {
        "model": args.model.name,
        "voice": args.voice,
        "words_per_minute": WORDS_PER_MINUTE,
        "prompt": args.prompt,
        "phrases": len(rows),
        "terms_preserved": sum(row["term_present"] for row in rows),
        # Word normalization hides accidental snake_case in otherwise correct dictation.
        "transcripts_with_underscores": sum("_" in row["transcript"] for row in rows),
        "word_error_rate": round(
            sum(row["word_edits"] for row in rows) / total_words, 4
        ),
        "median_cli_ms": statistics.median(row["cli_ms"] for row in rows),
        "results": rows,
    }
    print(json.dumps(report, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
