#!/usr/bin/env python3
"""Builds the Japanese word list the keyboard chooses from.

    python3 Tools/japanese-lexicon.py <mozc>/src/data/dictionary_oss AssetPacks/japanese-lexicon/JapaneseLexicon.txt

The source is Mozc's open-source dictionary (BSD 3-Clause, with the notices of the data
it is derived from; copy its README/licence beside the output as LICENSE.txt). Its files
dictionary00.txt … dictionary09.txt hold one word a line, tab-separated:

    reading (hiragana)   left id   right id   cost   surface

where a lower cost is a commoner word. The output is the format `ReadingLexicon` reads,
the same as Zhuyin's: one line per reading, readings in byte order, each followed by its
writings, likeliest first —

    にほんご<TAB>日本語 -4.123<TAB>…

Only the lists themselves are read; nothing in the Mozc checkout is run.

The score is the cost turned over and scaled (cost / -1000), so that as in Zhuyin's list
a higher score is likelier and scores add up along a sentence. A word may appear several
times in Mozc with different grammar; its best cost is kept. To keep the list to what a
strip of candidates can use, a reading keeps its twenty likeliest writings, and words
rarer than MAX_COST are left out unless they are a reading's only writing.
"""
import glob
import os
import sys

MAX_WRITINGS = 20
MAX_COST = 9000
MAX_READING = 12      # kana; the composer looks for nothing longer


def is_hiragana(text):
    return bool(text) and all("ぁ" <= ch <= "ゖ" or ch == "ー" for ch in text)


def read(source):
    best = {}
    files = sorted(glob.glob(os.path.join(source, "dictionary[0-9][0-9].txt")))
    if not files:
        sys.exit("no dictionaryNN.txt files in %s" % source)
    for path in files:
        with open(path, encoding="utf-8") as f:
            for line in f:
                parts = line.rstrip("\n").split("\t")
                if len(parts) < 5:
                    continue
                reading, cost, surface = parts[0], parts[3], parts[4]
                if not is_hiragana(reading) or len(reading) > MAX_READING:
                    continue
                if "\t" in surface or " " in surface or not surface:
                    continue
                try:
                    cost = int(cost)
                except ValueError:
                    continue
                writings = best.setdefault(reading, {})
                if cost < writings.get(surface, 1 << 30):
                    writings[surface] = cost
    return best


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    best = read(sys.argv[1])
    kept = 0
    # Byte order, which is what the keyboard's binary search walks.
    readings = sorted(best, key=lambda r: r.encode("utf-8"))
    with open(sys.argv[2], "w", encoding="utf-8") as out:
        for reading in readings:
            ranked = sorted(best[reading].items(), key=lambda item: (item[1], item[0]))
            common = [item for item in ranked if item[1] <= MAX_COST] or ranked[:1]
            common = common[:MAX_WRITINGS]
            out.write(reading)
            for surface, cost in common:
                out.write("\t%s %.3f" % (surface, cost / -1000))
            out.write("\n")
            kept += len(common)
    print("%d readings, %d writings" % (len(readings), kept))


if __name__ == "__main__":
    main()
