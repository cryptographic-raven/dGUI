#!/usr/bin/env bash
# dGUI build script (Linux counterpart of build.bat)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FLAGS=(-collection:dgui="$ROOT" -vet -strict-style)
mkdir -p "$ROOT/bin"

case "${1:-}" in
	check)
		for t in windows_amd64 linux_amd64; do
			odin check "$ROOT/dgui" "${FLAGS[@]}" -no-entry-point -target:"$t"
		done
		echo "OK"
		;;
	test)
		odin test "$ROOT/tests" "${FLAGS[@]}" -out:"$ROOT/bin/dgui_tests"
		;;
	*)
		echo "usage: ./build.sh check | test"
		exit 1
		;;
esac
