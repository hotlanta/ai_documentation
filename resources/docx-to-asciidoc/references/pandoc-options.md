# Pandoc Options for DOCX → AsciiDoc

## Recommended Command
```bash
pandoc input.docx -f docx -t asciidoc \
  --standalone \
  --toc \
  --number-sections \
  --extract-media=media \
  -o output.adoc
```

## Useful Flags
- `--wrap=none`: Prevent unwanted wrapping
- `--ascii`: Force ASCII output
- `--markdown-headings=atx`: Use # style headings if preferred
- `--shift-heading-level-by=-1`: Adjust heading levels