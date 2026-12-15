#!/usr/bin/env bash
# -*- compile-command: "./scripts/publish-github-release-artifacts.sh"; -*-
#
# Copyright 2026 Glenn Lewis. All rights reserved.
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program. If not, see <https://www.gnu.org/licenses/>.

# publish-github-release-artifacts.sh is a thin wrapper around the Go program
# cmd/publish-github-release-artifacts. It changes to the repo root and
# forwards all arguments (e.g. --force) verbatim so the Go program does the
# real work of building, checksumming, and publishing the GitHub release.
#
# The Go program's LAST step prunes release-asset storage: the assets of every
# release older than the newest 10 releases that still have assets are deleted.
# Releases, their notes, and their git tags are never deleted, so module
# checksums and changelog links stay valid.
#
# Publishing is resumable. The release is created as a draft and its artifacts
# uploaded to it one at a time, each retried with exponential backoff, and only
# then is the draft published — so a failure (GitHub's upload endpoint
# intermittently answers with "HTTP 500: Error saving asset") leaves an
# unpublished draft rather than a half-visible release. Re-run the same command
# to finish it: the draft is adopted, the artifacts already uploaded are not
# sent again, and the release is published. Nothing to clean up by hand.
#
# Usage:
#
#	./scripts/publish-github-release-artifacts.sh          # publish a new release
#	./scripts/publish-github-release-artifacts.sh --force  # replace an existing one
#
#	# Preview everything a publish would do, changing nothing remotely:
#	./scripts/publish-github-release-artifacts.sh --dry-run
#
#	# Fast preview (or real run) of the asset pruning alone, no build:
#	./scripts/publish-github-release-artifacts.sh --prune-only --dry-run
#	./scripts/publish-github-release-artifacts.sh --prune-only
#
#	# Change the retention window (default 3 releases):
#	./scripts/publish-github-release-artifacts.sh --keep-releases 20
#
# The prune is safe to interrupt: it recomputes its plan from live state on
# every run, so re-running --prune-only picks up where it left off.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
cd "${REPO_ROOT}"

if [[ -d "/opt/homebrew/bin" && ":$PATH:" != *":/opt/homebrew/bin:"* ]]; then
	export PATH="${PATH}:/opt/homebrew/bin"
fi

# source_esp_idf sources an ESP-IDF export.sh as best-effort PATH setup. A
# failing export.sh must not abort this script: under `set -e`, errexit stays
# in force inside a sourced file even when the `source` command itself sits in
# a `|| true` list, so a failed source (for example a checkout whose toolchains
# were never installed) would terminate the shell silently. Disable errexit
# around the source and warn instead; the Go program skips the ESP32-C5
# firmware build when idf.py is still not in PATH.
source_esp_idf() {
	local export_sh="$1"
	set +e
	# shellcheck disable=SC1090
	. "${export_sh}" >/dev/null 2>&1
	local status=$?
	set -e
	if [[ ${status} -ne 0 ]]; then
		echo "warning: ESP-IDF setup failed (${export_sh}, exit ${status});" \
			"ESP32-C5 firmware will be skipped unless idf.py is in PATH" >&2
	fi
}

# If idf.py is not in PATH, try sourcing ESP-IDF export.sh if IDF_PATH is set or in standard location:
if ! command -v idf.py >/dev/null 2>&1; then
	if [[ -n "${IDF_PATH:-}" && -f "${IDF_PATH}/export.sh" ]]; then
		source_esp_idf "${IDF_PATH}/export.sh"
	elif [[ -f "${HOME}/tools/esp/esp-idf/export.sh" ]]; then
		source_esp_idf "${HOME}/tools/esp/esp-idf/export.sh"
	elif [[ -f "${HOME}/esp/esp-idf/export.sh" ]]; then
		source_esp_idf "${HOME}/esp/esp-idf/export.sh"
	fi
fi

go run ./cmd/publish-github-release-artifacts "$@"

# Pull the tags into this repo, but only for a run that could have created one.
# A publish tags HEAD, so the tag it pushed is worth fetching; --prune-only and
# --dry-run touch no tags at all, and pulling then is not just pointless but
# actively misleading: under `set -e` a failing `git pull` (for example with an
# unstaged edit in the tree) would make a successful prune report failure.
for arg in "$@"; do
	case "${arg}" in
	# Only the forms that turn these flags ON skip the pull; --dry-run=false or
	# --prune-only=false is a real publish, which does tag HEAD and wants the pull.
	--prune-only | --prune-only=true | -n | -n=true | --dry-run | --dry-run=true | -h | --help | -help)
		exit 0
		;;
	esac
done

git pull --tags
