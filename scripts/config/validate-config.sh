#!/usr/bin/env bash
# Validates the keys and value types of config/*.conf and config/local.conf against
# config/schema.digest and config/schema-enums.tsv; --emit-schema prints the type digests.
set -Eeuo pipefail

config_dir="${1:-}"
mode="${2:-validate}"
[[ -n "$config_dir" && -d "$config_dir" ]] || { echo 'Usage: validate-config.sh <config-dir> [validate|--emit-schema]' >&2; exit 2; }
schema_file="$config_dir/schema.digest"
enum_file="$config_dir/schema-enums.tsv"
# Refuse symlinks before the validated inputs are sourced.
[[ ! -L "$config_dir" ]] || { echo "Symbolic config directory refused" >&2; exit 60; }
for candidate in "$config_dir"/*.conf "$config_dir"/*.lock "$schema_file" "$enum_file"; do
  [[ ! -L "$candidate" ]] || { echo "Symbolic config input refused: $candidate" >&2; exit 60; }
  if [[ -e "$candidate" ]]; then
    [[ -f "$candidate" && -r "$candidate" ]] || { echo "Non-regular or unreadable config input: $candidate" >&2; exit 60; }
  fi
done
CONFIG_LITERAL_DOLLAR_PAREN="\$("
CONFIG_LITERAL_HOME="\$HOME/"
CONFIG_LITERAL_BRACED_HOME="\${HOME}/"

# The helpers below write their result into the variable named by their first
# argument (printf -v) instead of printing it: config_load runs this validator
# before every command, and one subshell per line cost over a second.
trim_into() {
  local _trim_value="$2"
  _trim_value="${_trim_value#"${_trim_value%%[![:space:]]*}"}"
  _trim_value="${_trim_value%"${_trim_value##*[![:space:]]}"}"
  printf -v "$1" '%s' "$_trim_value"
}

safe_value() {
  local raw="$1" first last body
  [[ "$raw" != *"$CONFIG_LITERAL_DOLLAR_PAREN"* && "$raw" != *'`'* ]] || return 1

  if ((${#raw} >= 2)); then
    first="${raw:0:1}"
    last="${raw: -1}"
    if [[ "$first" == '"' && "$last" == '"' ]]; then
      body="${raw:1:${#raw}-2}"
      # Keep the grammar deliberately simple: one complete quoted scalar.
      # Shell metacharacters such as <Super>d are literal and safe inside it,
      # but nested quote boundaries are not accepted.
      [[ "$body" != *'"'* ]]
      return
    fi
    if [[ "$first" == "'" && "$last" == "'" ]]; then
      body="${raw:1:${#raw}-2}"
      [[ "$body" != *"'"* ]]
      return
    fi
  fi

  # Unquoted scalars must be one plain shell word. Control/redirection/pipeline
  # operators are forbidden because KEY=>file is executable shell redirection.
  [[ "$raw" != *'"'* && "$raw" != *"'"* && "$raw" != *';'* && "$raw" != *'<'* && "$raw" != *'>'* && "$raw" != *'|'* && "$raw" != *'&'* && ! "$raw" =~ [[:space:]] ]]
}

decode_value_into() {
  local _decode_raw _decode_first _decode_last
  trim_into _decode_raw "$2"
  safe_value "$_decode_raw" || return 1
  if ((${#_decode_raw} >= 2)); then
    _decode_first="${_decode_raw:0:1}"
    _decode_last="${_decode_raw: -1}"
    if [[ "$_decode_first" == '"' && "$_decode_last" == '"' ]]; then
      _decode_raw="${_decode_raw:1:${#_decode_raw}-2}"
    elif [[ "$_decode_first" == "'" && "$_decode_last" == "'" ]]; then
      _decode_raw="${_decode_raw:1:${#_decode_raw}-2}"
    fi
  fi
  printf -v "$1" '%s' "$_decode_raw"
}

is_ipv4() {
  local value="$1" octet
  local -a parts=()
  local IFS=.
  read -r -a parts <<<"$value"
  ((${#parts[@]} == 4)) || return 1
  for octet in "${parts[@]}"; do
    [[ "$octet" =~ ^[0-9]+$ ]] || return 1
    ((10#$octet >= 0 && 10#$octet <= 255)) || return 1
  done
}

classify_into() {
  local _classify_out="$1" key="$2" value="$3" ip prefix _classify_type
  case "$key" in
    BACKUP_REPOSITORY) _classify_type=repository ;;
    DATA_MOUNT) _classify_type=optional_path ;;
    VAAPI_DRM_DEVICE) _classify_type=device_or_auto ;;
    *)
      # The first matching rule wins, as before.
      if [[ "$value" == true || "$value" == false ]]; then _classify_type=bool
      elif [[ "$value" =~ ^[0-9a-fA-F]{64}$ ]]; then _classify_type=sha256
      elif [[ "$value" == https://* ]]; then _classify_type=https_url
      elif [[ "$value" == */* ]] && ip="${value%/*}" && prefix="${value##*/}" &&
        is_ipv4 "$ip" && [[ "$prefix" =~ ^[0-9]+$ ]] && ((10#$prefix <= 32)); then _classify_type=cidr4
      elif is_ipv4 "$value" 2>/dev/null; then _classify_type=ipv4
      elif [[ "$value" =~ ^[0-9]+$ ]]; then _classify_type=uint
      elif [[ "$value" =~ ^[0-9]+\.[0-9]+$ ]]; then _classify_type=number
      elif [[ "$value" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9._-]+)?$ ]]; then _classify_type=version
      elif [[ "$value" == /* || "$value" == "$CONFIG_LITERAL_HOME"* || "$value" == "$CONFIG_LITERAL_BRACED_HOME"* ]]; then _classify_type=path
      else _classify_type=string
      fi
      ;;
  esac
  printf -v "$_classify_out" '%s' "$_classify_type"
}

validate_class_value() {
  local key="$1" expected="$2" value="$3" actual
  case "$expected" in
    repository)
      [[ -z "$value" || "$value" == /* || "$value" =~ ^ssh://[^[:space:]]+/[^[:space:]]+$ || "$value" =~ ^[A-Za-z0-9._-]+@[A-Za-z0-9._-]+:[^[:space:]]+$ ]] || return 1
      ;;
    optional_path)
      [[ -z "$value" || "$value" == /* || "$value" == "$CONFIG_LITERAL_HOME"* || "$value" == "$CONFIG_LITERAL_BRACED_HOME"* ]] || return 1
      ;;
    device_or_auto)
      [[ "$value" == auto || "$value" =~ ^/dev/dri/renderD[0-9]+$ ]] || return 1
      ;;
    *)
      classify_into actual "$key" "$value"
      [[ "$actual" == "$expected" ]] || return 1
      ;;
  esac
}

schema_digest() {
  local type="$1"
  printf '%s\n' "${type_keys[$type]:-}" | sed '/^$/d' | sort -u | sha256sum | awk '{print $1}'
}

declare -A canonical_type=() canonical_value=() type_keys=() seen=() locked_keys=()
declare -a all_keys=()
shopt -s nullglob
for file in "$config_dir"/*.conf "$config_dir"/gnome-extensions.lock; do
  [[ -r "$file" ]] || { echo "Missing canonical config: $file" >&2; exit 60; }
  [[ "$(basename "$file")" == local.conf ]] && continue
  lock_file=false
  [[ "$file" != */gnome-extensions.lock ]] || lock_file=true
  lineno=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    ((lineno+=1))
    trim_into stripped "$line"
    [[ -z "$stripped" || "$stripped" == \#* ]] && continue
    [[ "$stripped" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]] || { echo "$file:$lineno: only KEY=VALUE assignments are allowed" >&2; exit 60; }
    key="${BASH_REMATCH[1]}"; raw="${BASH_REMATCH[2]}"
    [[ -z "${seen[$key]:-}" ]] || { echo "$file:$lineno: duplicate canonical key: $key" >&2; exit 60; }
    decode_value_into value "$raw" || { echo "$file:$lineno: unsafe value syntax for $key" >&2; exit 60; }
    classify_into type "$key" "$value"
    seen[$key]=1; canonical_type[$key]="$type"; canonical_value[$key]="$value"; all_keys+=("$key")
    if $lock_file; then locked_keys[$key]=1; fi
    type_keys[$type]+="$key"$'\n'
  done < "$file"
done
((${#all_keys[@]} > 0)) || { echo 'No canonical config keys found.' >&2; exit 60; }

emit_schema() {
  printf 'schema_version\t1\n'
  printf 'keyset\t%s\n' "$(printf '%s\n' "${all_keys[@]}" | sort -u | sha256sum | awk '{print $1}')"
  local type
  for type in bool cidr4 device_or_auto https_url ipv4 number optional_path path repository sha256 string uint version; do
    printf '%s\t%s\n' "$type" "$(schema_digest "$type")"
  done
}

if [[ "$mode" == '--emit-schema' || "$mode" == emit ]]; then
  emit_schema
  exit 0
fi
[[ "$mode" == validate ]] || { echo "Unknown mode: $mode" >&2; exit 2; }
[[ -f "$enum_file" && -r "$enum_file" ]] || { echo "Missing config enum policy: $enum_file" >&2; exit 60; }
[[ -r "$schema_file" ]] || { echo "Missing config schema: $schema_file" >&2; exit 60; }

declare -A expected_digest=()
while IFS=$'\t' read -r name digest extra; do
  [[ -z "$name" || "$name" == \#* ]] && continue
  [[ -z "${extra:-}" && "$digest" =~ ^([0-9a-f]{64}|1)$ ]] || { echo "Invalid schema line: $name" >&2; exit 60; }
  expected_digest[$name]="$digest"
done < "$schema_file"
[[ "${expected_digest[schema_version]:-}" == 1 ]] || { echo 'Unsupported config schema version.' >&2; exit 60; }
actual_keyset="$(printf '%s\n' "${all_keys[@]}" | sort -u | sha256sum | awk '{print $1}')"
[[ "${expected_digest[keyset]:-}" == "$actual_keyset" ]] || { echo 'Config keyset differs from schema; update schema deliberately.' >&2; exit 60; }
for type in bool cidr4 device_or_auto https_url ipv4 number optional_path path repository sha256 string uint version; do
  actual="$(schema_digest "$type")"
  [[ "${expected_digest[$type]:-}" == "$actual" ]] || { echo "Config type set differs from schema for: $type" >&2; exit 60; }
done

if [[ -r "$enum_file" ]]; then
  while IFS=$'\t' read -r key allowed extra; do
    [[ -z "$key" || "$key" == \#* ]] && continue
    [[ -n "${canonical_type[$key]:-}" && -n "$allowed" && -z "${extra:-}" ]] || { echo "Invalid enum schema entry for $key" >&2; exit 60; }
    case "|$allowed|" in *"|${canonical_value[$key]}|"*) ;; *) echo "Canonical value for $key is outside enum schema" >&2; exit 60 ;; esac
  done < "$enum_file"
fi

validate_overlay() {
  local file="$1" line stripped key raw value expected lineno=0 allowed
  declare -A local_seen=()
  [[ ! -e "$file" ]] && return 0
  [[ -f "$file" && -r "$file" && ! -L "$file" ]] || return 60
  while IFS= read -r line || [[ -n "$line" ]]; do
    ((lineno+=1))
    trim_into stripped "$line"
    [[ -z "$stripped" || "$stripped" == \#* ]] && continue
    [[ "$stripped" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]] || { echo "$file:$lineno: only KEY=VALUE assignments are allowed" >&2; return 60; }
    key="${BASH_REMATCH[1]}"; raw="${BASH_REMATCH[2]}"
    [[ -z "${locked_keys[$key]:-}" ]] || { echo "$file:$lineno: immutable extension key: $key (edit gnome-extensions.lock)" >&2; return 60; }
    [[ -n "${canonical_type[$key]:-}" ]] || { echo "$file:$lineno: unknown config key: $key" >&2; return 60; }
    [[ -z "${local_seen[$key]:-}" ]] || { echo "$file:$lineno: duplicate override key: $key" >&2; return 60; }
    decode_value_into value "$raw" || { echo "$file:$lineno: unsafe value syntax for $key" >&2; return 60; }
    expected="${canonical_type[$key]}"
    validate_class_value "$key" "$expected" "$value" || { echo "$file:$lineno: invalid $expected value for $key" >&2; return 60; }
    if [[ -r "$enum_file" ]]; then
      allowed="$(awk -F '\t' -v key="$key" '$1==key {print $2; exit}' "$enum_file")"
      if [[ -n "$allowed" ]]; then
        case "|$allowed|" in *"|$value|"*) ;; *) echo "$file:$lineno: value for $key is outside enum schema" >&2; return 60 ;; esac
      fi
    fi
    local_seen[$key]=1
    overlay_value[$key]="$value"
  done < "$file"
}

declare -A overlay_value=()
validate_overlay "$config_dir/local.conf"
# Blur my Shell is optional and has no qualified build in the Fedora 45 RPM lock:
# enabling it would install an unreviewed version (requalification first).
blur_enabled="${overlay_value[ENABLE_BLUR_MY_SHELL]:-${canonical_value[ENABLE_BLUR_MY_SHELL]:-false}}"
if [[ "${blur_enabled,,}" == true ]]; then
  rpm_lock="$config_dir/../profiles/fedora45/gnome-rpms.json"
  if [[ ! -f "$rpm_lock" ]] || ! grep -F '"gnome-shell-extension-blur-my-shell"' "$rpm_lock" >/dev/null; then
    echo 'ENABLE_BLUR_MY_SHELL=true is refused: Blur my Shell has no qualified build in profiles/fedora45/gnome-rpms.json (requalification required: supply chain guide).' >&2
    exit 60
  fi
fi
printf 'config schema validation: PASS (%s keys)\n' "${#all_keys[@]}"
