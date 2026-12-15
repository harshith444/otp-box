#!/bin/bash
# Runs the self test with made-up messages. Never opens your real texts or emails.
set -euo pipefail
cd "$(dirname "$0")"
. ./tools.sh
"${SWIFT[@]}" -module-name OTPBoxTest App/*.swift Test/main.swift -o build/selftest
build/selftest "$@"
