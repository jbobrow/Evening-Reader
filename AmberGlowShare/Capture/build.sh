#!/bin/sh
# Makes Capture.js, the script Safari runs in a page being shared to Evening Reader,
# and puts it in the share extension. Run by the AmberGlowShare target's build phase.
#
# Safari takes one file. The article is read with three of the app's own —
# extract.js, defuddle.js and defuddle-run.js, from AmberGlow/Reader/Resources — so they
# are wrapped in a function each and joined to capture.js here, at build time, rather
# than kept as a second copy that could drift from the app's. See capture.js for what
# the result does.
set -eu

scripts="$SRCROOT/AmberGlow/Reader/Resources"
here="$SRCROOT/AmberGlowShare/Capture"
out="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Capture.js"

mkdir -p "$(dirname "$out")"
{
  printf 'var ExtensionPreprocessingJS = (function () {\n'

  # extract.js and defuddle-run.js are each one expression whose value is the reading,
  # as JSON; `var out =` keeps it.
  printf 'function readPrimary() { var out =\n'
  cat "$scripts/extract.js"
  printf '\n; return out; }\n'

  # Given a `module` of its own, Defuddle's bundle hands itself to it rather than
  # putting itself on the page's window.
  printf 'function loadDefuddle() { var module = { exports: {} }, exports = module.exports, define;\n'
  cat "$scripts/defuddle.js"
  printf '\n; return module.exports; }\n'

  printf 'function readSecond(Defuddle) { var out =\n'
  cat "$scripts/defuddle-run.js"
  printf '\n; return out; }\n'

  cat "$here/capture.js"
  printf '\n})();\n'
} > "$out"
