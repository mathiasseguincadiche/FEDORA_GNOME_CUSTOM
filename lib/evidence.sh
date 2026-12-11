#!/usr/bin/env bash
# Common immutable-evidence helpers. REPO_ROOT/STATE_ROOT are provided by bootstrap.
# shellcheck disable=SC2153

evidence_atomic_write() {
  local path="$1" mode="${2:-0600}" dir tmp
  dir="$(dirname "$path")"
  mkdir -p "$dir" || return 1
  tmp="$(mktemp "$dir/.evidence.XXXXXX")" || return 1
  # Callers may capture a path with $() || return; explicitly propagate failures
  # even when Bash disables errexit through that conditional call chain.
  if ! cat > "$tmp" || ! chmod "$mode" "$tmp" || ! mv -f "$tmp" "$path"; then
    rm -f -- "$tmp"
    return 1
  fi
}

evidence_file_sha256() {
  local file="$1" digest
  [[ -f "$file" && ! -L "$file" && -r "$file" ]] || return 1
  digest="$(sha256sum -- "$file")" || return 1
  digest="${digest%% *}"
  [[ "$digest" =~ ^[0-9a-f]{64}$ ]] || return 1
  printf '%s\n' "$digest"
}

effective_config_payload() {
  local file rel digest files links root
  for root in config manifests virtualization/xml profiles installer; do
    [[ -d "$REPO_ROOT/$root" && ! -L "$REPO_ROOT/$root" ]] || return 1
  done
  [[ ! -L "$REPO_ROOT/virtualization" ]] || return 1
  links="$(find "$REPO_ROOT/config" "$REPO_ROOT/manifests" "$REPO_ROOT/virtualization/xml" "$REPO_ROOT/profiles" -type l -print)" || return 1
  [[ -z "$links" ]] || return 1
  [[ -f "$REPO_ROOT/installer/fedora45-media.lock" && ! -L "$REPO_ROOT/installer/fedora45-media.lock" ]] || return 1
  files="$(
    set -o pipefail
    {
      find "$REPO_ROOT/config" -type f \
        \( -name '*.conf' -o -name '*.lock' -o -name '*.policy' -o -name '*.repo' -o -name 'schema.digest' -o -name 'schema-enums.tsv' \) -print || exit 1
      find "$REPO_ROOT/manifests" -maxdepth 1 -type f \
        \( -name '*.txt' -o -name '*.tsv' -o -name 'module-plan.conf' \) -print || exit 1
      find "$REPO_ROOT/virtualization/xml" -type f -name '*.xml' -print || exit 1
      find "$REPO_ROOT/profiles" -type f \
        \( -name '*.json' -o -name '*.lock' -o -name '*.txt' \) -print || exit 1
      printf '%s\n' "$REPO_ROOT/installer/fedora45-media.lock"
    } | LC_ALL=C sort -u
  )" || return 1
  [[ -n "$files" ]] || return 1
  while IFS= read -r file; do
    rel="${file#"$REPO_ROOT"/}"
    digest="$(evidence_file_sha256 "$file")" || return 1
    [[ "$digest" =~ ^[0-9a-f]{64}$ ]] || return 1
    printf '%s\t%s\n' "$rel" "$digest" || return 1
  done <<< "$files"
}

effective_config_sha256() {
  local payload digest
  payload="$(effective_config_payload)" || return 1
  [[ -n "$payload" ]] || return 1
  digest="$(printf '%s\n' "$payload" | sha256sum)" || return 1
  digest="${digest%% *}"
  [[ "$digest" =~ ^[0-9a-f]{64}$ ]] || return 1
  printf '%s\n' "$digest"
}

module_plan_sha256() {
  evidence_file_sha256 "$REPO_ROOT/manifests/module-plan.conf"
}

evidence_hardware_fingerprint() {
  if declare -F runtime_is_baremetal >/dev/null && runtime_is_baremetal && declare -F baseline_fingerprint >/dev/null; then
    baseline_fingerprint
  else
    printf 'deferred:%s\n' "${RUNTIME_ENVIRONMENT:-unknown}"
  fi
}

evidence_marker_value() {
  local file="$1" key="$2"
  [[ -r "$file" ]] || return 1
  awk -F= -v wanted="$key" '$1==wanted {sub(/^[^=]*=/, ""); print; exit}' "$file"
}

evidence_require_current_identity() {
  local marker="$1" commit config_hash plan_hash hardware current_config current_plan
  [[ -s "$marker" ]] || return 1
  commit="$(evidence_marker_value "$marker" commit 2>/dev/null || true)"
  config_hash="$(evidence_marker_value "$marker" effective_config_sha256 2>/dev/null || true)"
  plan_hash="$(evidence_marker_value "$marker" module_plan_sha256 2>/dev/null || true)"
  hardware="$(evidence_marker_value "$marker" hardware_fingerprint 2>/dev/null || true)"
  # Outside a Git checkout repo_commit prints "unknown": that is no identity.
  [[ "$commit" =~ ^[0-9a-f]{40}$ && "$commit" == "$(repo_commit)" ]] || return 1
  current_config="$(effective_config_sha256)" || return 1
  current_plan="$(module_plan_sha256)" || return 1
  [[ -n "$config_hash" && "$config_hash" == "$current_config" ]] || return 1
  [[ -n "$plan_hash" && "$plan_hash" == "$current_plan" ]] || return 1
  if runtime_is_baremetal; then
    # An unreadable baseline prints nothing; an empty field never matches it.
    [[ -n "$hardware" && "$hardware" == "$(baseline_fingerprint)" ]] || return 1
  fi
}
