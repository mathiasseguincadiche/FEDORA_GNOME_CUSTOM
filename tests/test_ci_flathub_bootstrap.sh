#!/usr/bin/env bash
# CI contract: official HTTPS and signed Fedora fallback, no fake-success on failure.
# All flatpak calls are mocked: no network traffic or system repo mutations.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
cat > "$tmp/bin/flatpak" <<'MOCK'
#!/usr/bin/env bash
set -Eeuo pipefail
if [[ "${1:-}" == remote-add ]]; then
  case "${*: -1}" in
    https://dl.flathub.org/repo/flathub.flatpakrepo|https://flathub.org/repo/flathub.flatpakrepo)
      printf '%s\n' "${*: -1}" >> "${CI_TEST_STATE:?}"
      count="$(wc -l < "${CI_TEST_STATE:?}")"
      ((count >= ${CI_TEST_SUCCEED_AFTER:-99})) || exit 7 ;;
    "${CI_TEST_DESCRIPTOR:?}") [[ "${CI_TEST_FEDORA:-0}" == 1 ]] || exit 7 ;;
    *) exit 99 ;;
  esac
elif [[ "${1:-}" == remotes ]]; then
  url="${CI_TEST_REMOTE_URL:-https://dl.flathub.org/repo/}"
  if [[ -e "$CI_TEST_STATE.alternate" ]]; then url="$(<"$CI_TEST_STATE.alternate")"; fi
  printf 'flathub %s %s\n' "$url" "${CI_TEST_REMOTE_OPTIONS:-system}"
elif [[ "${1:-}" == remote-info ]]; then
  [[ "$*" == 'remote-info --system flathub com.bitwarden.desktop' ]] || exit 99
  if [[ -e "$CI_TEST_STATE.alternate" ]]; then
    case "$(cat "$CI_TEST_STATE.alternate")" in
      https://mirror.sjtu.edu.cn/flathub) outcome="${CI_TEST_SJTU:-success}" ;;
      https://mirrors.ustc.edu.cn/flathub) outcome="${CI_TEST_USTC:-success}" ;;
      *) exit 99 ;;
    esac
    case "$outcome" in
      success) exit 0 ;;
      dns) echo 'Could not resolve hostname' >&2; exit 1 ;;
      signature) echo 'Signature verification failed' >&2; exit 1 ;;
      *) exit 99 ;;
    esac
  fi
  case "${CI_TEST_PROBE:-success}" in
    success) exit 0 ;;
    redirect) echo 'Number of redirects hit maximum amount' >&2; exit 1 ;;
    signature) echo 'Signature verification failed' >&2; exit 1 ;;
    *) exit 99 ;;
  esac
elif [[ "${1:-}" == remote-modify ]]; then
  [[ "$2" == --system && "$4" == flathub && $# == 4 ]] || exit 99
  case "$3" in
    --url=https://mirror.sjtu.edu.cn/flathub|--url=https://mirrors.ustc.edu.cn/flathub) ;;
    *) exit 99 ;;
  esac
  printf '%s\n' "${3#--url=}" > "$CI_TEST_STATE.alternate"
  printf '%s\n' "${3#--url=}" >> "$CI_TEST_STATE.transports"
else
  exit 98
fi
MOCK
cat > "$tmp/bin/sleep" <<'MOCK'
#!/usr/bin/env bash
exit 0
MOCK
cat > "$tmp/bin/dnf" <<'MOCK'
#!/usr/bin/env bash
[[ "$*" == '-y --repo=fedora --repo=updates --setopt=gpgcheck=1 install fedora-flathub-remote' ]] || exit 99
[[ "${CI_TEST_FEDORA:-0}" == 1 ]]
MOCK
cat > "$tmp/bin/rpm" <<'MOCK'
#!/usr/bin/env bash
[[ "$*" == '-ql fedora-flathub-remote' ]] || exit 99
printf '%s\n' "${CI_TEST_DESCRIPTOR:?}"
MOCK
chmod +x "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" CI_TEST_STATE="$tmp/attempts"
export CI_TEST_DESCRIPTOR="$tmp/fedora-third-party/conf.d/fedora-flathub.flatpakrepo"
mkdir -p "$(dirname "$CI_TEST_DESCRIPTOR")"
printf '[Flatpak Repo]\nUrl=https://dl.flathub.org/repo/\nGPGKey=YWJjZA==\n' > "$CI_TEST_DESCRIPTOR"
touch "$CI_TEST_STATE"
if CI_TEST_SUCCEED_AFTER=5 bash "$ROOT/scripts/ci/ensure-flathub.sh" >"$tmp/failure.log" 2>&1; then
  echo 'Flathub bootstrap incorrectly succeeded after four failures' >&2; exit 1
fi
[[ "$(wc -l < "$CI_TEST_STATE")" -eq 4 ]]
grep -Fq 'fails closed' "$tmp/failure.log" || {
  echo 'exhausted retry diagnostic missing' >&2; exit 1;
}
: > "$CI_TEST_STATE"
CI_TEST_SUCCEED_AFTER=3 bash "$ROOT/scripts/ci/ensure-flathub.sh" >"$tmp/success.log" 2>&1
[[ "$(wc -l < "$CI_TEST_STATE")" -eq 3 ]]
grep -Fq 'attempt 3' "$tmp/success.log"
[[ "$(sed -n '2p' "$CI_TEST_STATE")" == https://flathub.org/repo/flathub.flatpakrepo ]]
: > "$CI_TEST_STATE"
CI_TEST_FEDORA=1 bash "$ROOT/scripts/ci/ensure-flathub.sh" >"$tmp/fedora.log" 2>&1
grep -Fq 'signed Fedora RPM descriptor' "$tmp/fedora.log"
for bad in no-gpg-verify disabled; do
  : > "$CI_TEST_STATE"
  if CI_TEST_SUCCEED_AFTER=1 CI_TEST_FEDORA=1 CI_TEST_REMOTE_OPTIONS="$bad" bash "$ROOT/scripts/ci/ensure-flathub.sh" >"$tmp/bad.log" 2>&1; then
    echo "invalid remote accepted: $bad" >&2; exit 1
  fi
done
: > "$CI_TEST_STATE"
if CI_TEST_SUCCEED_AFTER=1 CI_TEST_FEDORA=1 CI_TEST_REMOTE_URL=https://example.invalid/repo/ bash "$ROOT/scripts/ci/ensure-flathub.sh" >"$tmp/bad.log" 2>&1; then
  echo 'unapproved remote accepted' >&2; exit 1
fi
: > "$CI_TEST_STATE"
if bash "$ROOT/scripts/ci/ensure-flathub.sh" --unsafe >"$tmp/argument.log" 2>&1; then
  echo 'Flathub bootstrap accepted unexpected argument' >&2; exit 1
fi
[[ ! -s "$CI_TEST_STATE" ]]
# Bootstrap success alone is not enough for the live preflight.
CI_TEST_SUCCEED_AFTER=1 CI_TEST_PROBE=success bash "$ROOT/scripts/ci/ensure-flathub.sh" --verify-apps >"$tmp/live.log" 2>&1
grep -Fq 'primary transport: real application ref resolved' "$tmp/live.log"
[[ ! -e "$CI_TEST_STATE.alternate" ]]
: > "$CI_TEST_STATE"
CI_TEST_SUCCEED_AFTER=1 CI_TEST_PROBE=redirect bash "$ROOT/scripts/ci/ensure-flathub.sh" --verify-apps >"$tmp/live.log" 2>&1
grep -Fq 'cache transport: real application ref resolved via https://mirror.sjtu.edu.cn/flathub' "$tmp/live.log"
[[ "$(cat "$CI_TEST_STATE.alternate")" == https://mirror.sjtu.edu.cn/flathub ]]
rm "$CI_TEST_STATE.alternate"
: > "$CI_TEST_STATE"
CI_TEST_SUCCEED_AFTER=1 CI_TEST_PROBE=redirect CI_TEST_SJTU=dns bash "$ROOT/scripts/ci/ensure-flathub.sh" --verify-apps >"$tmp/live.log" 2>&1
grep -Fq 'cache transport: real application ref resolved via https://mirrors.ustc.edu.cn/flathub' "$tmp/live.log"
rm "$CI_TEST_STATE.alternate"
: > "$CI_TEST_STATE"
if CI_TEST_SUCCEED_AFTER=1 CI_TEST_PROBE=redirect CI_TEST_SJTU=dns CI_TEST_USTC=dns bash "$ROOT/scripts/ci/ensure-flathub.sh" --verify-apps >"$tmp/live.log" 2>&1; then
  echo 'both cache transport failures accepted' >&2; exit 1
fi
grep -Fq 'preflight fails closed' "$tmp/live.log"
rm "$CI_TEST_STATE.alternate"
: > "$CI_TEST_STATE"
: > "$CI_TEST_STATE.transports"
if CI_TEST_SUCCEED_AFTER=1 CI_TEST_PROBE=redirect CI_TEST_SJTU=signature bash "$ROOT/scripts/ci/ensure-flathub.sh" --verify-apps >"$tmp/live.log" 2>&1; then
  echo 'cache signature failure accepted' >&2; exit 1
fi
[[ "$(cat "$CI_TEST_STATE.transports")" == https://mirror.sjtu.edu.cn/flathub ]]
rm "$CI_TEST_STATE.alternate"
: > "$CI_TEST_STATE"
if CI_TEST_SUCCEED_AFTER=1 CI_TEST_PROBE=signature bash "$ROOT/scripts/ci/ensure-flathub.sh" --verify-apps >"$tmp/live.log" 2>&1; then
  echo 'signature error accepted' >&2; exit 1
fi
[[ ! -e "$CI_TEST_STATE.alternate" ]]
printf '%s\n' 'Strict Flathub retry/bootstrap fixtures: PASS'
