#!/usr/bin/env bash
# With `set -o pipefail`, a reader that stops before the end of its input makes
# the pipeline fail: a producer still writing dies of SIGPIPE (status 141).
# `producer | grep -q PATTERN` then reports "no match" although the pattern is
# there, and `| head -n1` or an awk program that exits early turns a valid
# result into an error. The larger the output (journalctl, ldconfig -p,
# semanage fcontext -l, dnf5 --dump-main-config), the more likely. Every tracked
# shell script reads to the end: `| grep PATTERN >/dev/null`, `| sed -n 1p`,
# awk with a `done` flag instead of `exit`.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "pipefail readers contract: FAIL: $*" >&2; exit 1; }

grep_q='(^|[^|])[|][[:space:]]*(command[[:space:]]+)?grep([[:space:]]+(-[A-Za-z0-9]+|--[a-z-]+(=[^[:space:]]+)?))*[[:space:]]+(-[A-Za-z0-9]*q[A-Za-z0-9]*|--quiet|--silent)([[:space:]]|$)'
head_n='(^|[^|])[|][[:space:]]*head([[:space:]]|$)'
awk_exit='(^|[^|])[|][[:space:]]*awk([[:space:]].*)?;[[:space:]]*exit[[:space:]]*}'
pattern="$grep_q|$head_n|$awk_exit"
# The guard itself must recognise the forms it forbids, and only those.
for bad in 'x | grep -q y' 'x|grep -Fxq y' 'x | grep -E -q y' 'x | command grep --quiet y' \
  'x | head -n1' 'x | head' "x | awk '/y/ {print; exit}'" "x | awk -F: '\$1==\"y\" { print \$2; exit }'"; do
  grep -E "$pattern" <<<"$bad" >/dev/null || fail "guard misses: $bad"
done
for good in 'x | grep -F y >/dev/null' 'x || grep -q y file' 'grep -q y file' 'x | grep -c y' \
  'x | sed -n 1p' 'head -n1 file' "x | awk '/y/ && !done {print; done=1}'" "x | awk '/y/ {f=1} END {exit !f}'"; do
  ! grep -E "$pattern" <<<"$good" >/dev/null || fail "guard rejects: $good"
done

offenders=()
while IFS= read -r -d '' file; do
  # This contract names the forbidden forms on purpose.
  [[ "$file" != tests/test_pipefail_readers_contract.sh ]] || continue
  case "$file" in
    *.sh) ;;
    *.py|*.md|*.json|*.yml|*.yaml|*.txt|*.conf|*.tsv) continue ;;
    *) [[ -f "$ROOT/$file" ]] || continue
       head -n1 "$ROOT/$file" | grep -E '^#!.*(bash|sh)([[:space:]]|$)' >/dev/null || continue ;;
  esac
  while IFS= read -r hit; do offenders+=("$file:$hit"); done < <(
    grep -nE "$pattern" "$ROOT/$file" | grep -vE '^[0-9]+:[[:space:]]*#' || true)
done < <(git -C "$ROOT" ls-files -z)

if (( ${#offenders[@]} )); then
  printf '%s\n' "${offenders[@]}" >&2
  fail "${#offenders[@]} pipeline reader(s) stop early; read to the end instead"
fi
echo 'Pipefail readers contract OK'
