#!/bin/bash
# Checks the PDF converter against a private folder of real chord-chart PDFs (kept out of this public repo).
#   tools/pdf-corpus.sh [folder]            check: lists PDFs whose conversion changed (.actual files written beside them)
#   tools/pdf-corpus.sh [folder] --approve  accept what the converter makes now
# Folder: the argument, else $CUES_PDF_CORPUS.
set -euo pipefail
cd "$(dirname "$0")/.."
DIR="${1:-${CUES_PDF_CORPUS:-}}"
[ -n "$DIR" ] && [ -d "$DIR" ] || { echo "usage: tools/pdf-corpus.sh <folder of PDFs> [--approve]"; exit 2; }
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode-26.6.app/Contents/Developer}"
export CUES_PDF_CORPUS="$DIR"
if [ "${2:-}" = "--approve" ]; then
  export CUES_PDF_CORPUS_RECORD=1
  find "$DIR" -name "*.actual.*" -delete
fi
swift test --filter PDFCorpusTests 2>&1 | grep -E "PDF corpus|Conversion changed|error:|Executed .* tests" | sed 's/.*error: //' | sort -u || true
