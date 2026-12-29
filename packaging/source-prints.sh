#!/bin/sh
# Lists a mark of what each source file holds, for the Compatibility report: a
# proof outlives a new build when the code behind its option is the same.
# Usage: source-prints.sh <source directory> <output file>
set -e
mkdir -p "$(dirname "$2")"
find "$1" -type f \( -name '*.x' -o -name '*.m' \) | LC_ALL=C sort | while IFS= read -r file; do
    printf '@"%s": @"%s",\n' "$(basename "$file")" "$(cksum < "$file" | tr -d ' ')"
done > "$2.new"
# Left untouched when nothing changed, so the build has nothing to redo.
if cmp -s "$2.new" "$2"; then rm "$2.new"; else mv "$2.new" "$2"; fi
