#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror "$HERE/test_perf_policy.c" -o "$T/test_perf_policy"
"$T/test_perf_policy"
