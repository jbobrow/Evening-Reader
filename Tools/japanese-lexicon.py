#!/usr/bin/env python3
"""Builds the Japanese word list the keyboard chooses from.

    python3 Tools/japanese-lexicon.py <mozc>/src/data/dictionary_oss AssetPacks/japanese-lexicon

The source is Mozc's open-source dictionary (BSD 3-Clause, with the notices of the data
it is derived from; they go beside the output as LICENSE.txt). Three of its files are
read, and nothing in the Mozc checkout is run:

  dictionary00.txt … dictionary09.txt   one word a line, tab-separated:
        reading (hiragana)   left id   right id   cost   surface
  connection_single_column.txt          how readily one kind of word follows another:
        the number of kinds N, then N × N costs, the cost of kind `l` after kind `r`
        at line r × N + l
  id.def                                what each kind is, to find the plain noun

A word's cost only means something beside the cost of what it follows — は as a particle
costs nothing, but nothing may start a sentence with it — so both are kept, and the
keyboard adds them up along every way of cutting the kana into words.

Two files are written into the output folder:

  JapaneseLexicon.txt       the format `ReadingLexicon` reads: one line per reading,
        readings in byte order, each followed by its words, cheapest first —
            にほんご<TAB>日本語 3808 1920 1920<TAB>…
        surface, cost, left id, right id
  JapaneseConnections.bin   little-endian 16-bit: N, the id of the plain noun (what an
        unknown kana is taken for), then the N × N costs in the same order as the source

To keep the list to what a strip of candidates can use, a reading keeps its MAX_WORDS
cheapest words, and readings longer than the keyboard looks for are left out.
"""
import array
import glob
import os
import sys

MAX_WORDS = 48
MAX_READING = 12      # kana; the composer looks for nothing longer


def is_hiragana(text):
    return bool(text) and all("ぁ" <= ch <= "ゖ" or ch == "ー" for ch in text)


def read_words(source):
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
                reading, surface = parts[0], parts[4]
                if not is_hiragana(reading) or len(reading) > MAX_READING:
                    continue
                if not surface or "\t" in surface or " " in surface:
                    continue
                try:
                    lid, rid, cost = int(parts[1]), int(parts[2]), int(parts[3])
                except ValueError:
                    continue
                words = best.setdefault(reading, {})
                key = (surface, lid, rid)
                if cost < words.get(key, 1 << 30):
                    words[key] = cost
    return best


def write_words(best, path):
    kept = 0
    # Byte order, which is what the keyboard's binary search walks.
    with open(path, "w", encoding="utf-8") as out:
        for reading in sorted(best, key=lambda r: r.encode("utf-8")):
            ranked = sorted(best[reading].items(), key=lambda item: (item[1], item[0]))[:MAX_WORDS]
            out.write(reading)
            for (surface, lid, rid), cost in ranked:
                out.write("\t%s %d %d %d" % (surface, cost, lid, rid))
            out.write("\n")
            kept += len(ranked)
    return kept


def plain_noun(source):
    with open(os.path.join(source, "id.def"), encoding="utf-8") as f:
        for line in f:
            number, _, kind = line.rstrip("\n").partition(" ")
            if kind == "名詞,一般,*,*,*,*,*":
                return int(number)
    sys.exit("no plain noun in id.def")


def write_connections(source, noun, path):
    with open(os.path.join(source, "connection_single_column.txt"), encoding="ascii") as f:
        n = int(f.readline())
        costs = array.array("h", (min(int(line), 32767) for line in f))
    if len(costs) != n * n:
        sys.exit("expected %d connection costs, found %d" % (n * n, len(costs)))
    header = array.array("H", [n, noun])
    if sys.byteorder != "little":
        costs.byteswap()
        header.byteswap()
    with open(path, "wb") as out:
        header.tofile(out)
        costs.tofile(out)
    return n


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    source, target = sys.argv[1], sys.argv[2]
    os.makedirs(target, exist_ok=True)
    best = read_words(source)
    kept = write_words(best, os.path.join(target, "JapaneseLexicon.txt"))
    n = write_connections(source, plain_noun(source), os.path.join(target, "JapaneseConnections.bin"))
    print("%d readings, %d words, %d kinds of word" % (len(best), kept, n))


if __name__ == "__main__":
    main()
