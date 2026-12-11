#!/usr/bin/env bash
# Compatibility alias; all argument validation lives in the primary entrypoint.
set -Eeuo pipefail
exec bash "$(dirname "${BASH_SOURCE[0]}")/generate-fedora-kickstart.sh" "$@"
