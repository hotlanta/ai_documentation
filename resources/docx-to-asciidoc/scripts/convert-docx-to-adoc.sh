#!/bin/bash
# Simple wrapper for DOCX to AsciiDoc conversion

INPUT="$1"
OUTPUT="${2:-${INPUT%.docx}.adoc}"
MEDIA_DIR="media"

if [ -z "$INPUT" ]; then
  echo "Usage: $0 <input.docx> [output.adoc]"
  exit 1
fi

pandoc "$INPUT" --from=docx --to=asciidoc \
  --standalone --toc --number-sections \
  --extract-media="$MEDIA_DIR" -o "$OUTPUT"

echo "Converted $INPUT to $OUTPUT"
echo "Media extracted to $MEDIA_DIR/"