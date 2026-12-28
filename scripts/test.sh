#!/bin/bash
# Runs every test, in four parts at the same time: scripts/test.sh
# It takes 3 to 5 minutes with the build, where `swift test` takes about 11. The slowest test alone takes 2 to 4.
# The whole output of each part is in build/test-logs.
set -euo pipefail
cd "$(dirname "$0")/.."

LOGS="build/test-logs"
SLOWEST="PytoplasmTests.LayoutTests/testPageStaysCenteredAroundTheTutor"
rm -rf "$LOGS"
mkdir -p "$LOGS"

echo "Building the tests..."
if ! swift build --build-tests > "$LOGS/build.log" 2>&1; then
    grep "error:" "$LOGS/build.log" || tail -20 "$LOGS/build.log"
    exit 1
fi
BUNDLE="$(swift build --show-bin-path)/PytoplasmTests.xctest"
swift test list --skip-build 2>/dev/null | grep -E '^[A-Za-z0-9_]+\.[A-Za-z0-9_]+/' | sort -u > "$LOGS/expected.txt"
# The other layout tests by name, so that new ones are run too.
LAYOUT="$(grep '^PytoplasmTests\.LayoutTests/' "$LOGS/expected.txt" | grep -vxF "$SLOWEST" | paste -sd, -)"

echo "Running $(wc -l < "$LOGS/expected.txt" | tr -d ' ') tests..."
PIDS=()
trap 'kill "${PIDS[@]}" 2>/dev/null || true' INT TERM
xcrun xctest -XCTest "$SLOWEST" "$BUNDLE" > "$LOGS/1.log" 2>&1 & PIDS+=($!)
xcrun xctest -XCTest "$LAYOUT" "$BUNDLE" > "$LOGS/2.log" 2>&1 & PIDS+=($!)
xcrun xctest -XCTest PytoplasmTests.TutorStreamTests "$BUNDLE" > "$LOGS/3.log" 2>&1 & PIDS+=($!)
swift test --skip-build --skip 'PytoplasmTests\.(LayoutTests|TutorStreamTests)/' > "$LOGS/4.log" 2>&1 & PIDS+=($!)

FAILED=0
for i in 0 1 2 3; do
    wait "${PIDS[$i]}" || { FAILED=1; echo "Part $((i + 1)) failed: $LOGS/$((i + 1)).log"; }
done
grep -hE '\.swift:[0-9]+: error:' "$LOGS"/[1-4].log || true

# Every test must have ended, so that one left out, or cut off by a crash, is not taken for a pass.
results() { sed -nE "s/^Test Case '-\[([^ ]+) ([^]]+)\]' ($1) .*/\1\/\2/p" "$LOGS"/[1-4].log | sort -u; }
results 'passed|failed|skipped' > "$LOGS/ended.txt"
MISSING="$(comm -23 "$LOGS/expected.txt" "$LOGS/ended.txt")"
if [ -n "$MISSING" ]; then
    FAILED=1
    echo "Did not run to the end:"
    echo "$MISSING"
fi

count() { results "$1" | wc -l | tr -d ' '; }
echo "$(count passed) passed, $(count skipped) skipped, $(count failed) failed, in $((SECONDS / 60)) min $((SECONDS % 60)) s"
exit "$FAILED"
