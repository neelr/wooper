#!/bin/bash
set -euo pipefail
repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
test_dir="$(mktemp -d /tmp/wooper-film-tests.XXXXXX)"
mkdir -p "$test_dir/Looks.bundle"
cp "$repo_dir"/Wooper/Film/Looks/*.film-lut "$test_dir/Looks.bundle/"
swiftc "$repo_dir/Wooper/Film/FilmRecipe.swift" "$repo_dir/Wooper/Film/FilmRenderer.swift" \
  "$repo_dir/Wooper/Film/FilmEngine.swift" "$repo_dir/tests/FilmTests.swift" -o "$test_dir/film-tests"
"$test_dir/film-tests" "$test_dir"
