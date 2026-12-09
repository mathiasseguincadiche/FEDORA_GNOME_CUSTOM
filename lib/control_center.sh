#!/usr/bin/env bash
# Core Control Center actions and CLI dispatch. Interactive presentation
# (cc_header, cc_doctor_menu, cc_kvm_menu, cc_main_menu, cc_help) has one
# authoritative definition in lib/control_center_presentation.sh, and the
# kernel menu and inventory (cc_kernel_menu, cc_show_kernel_inventory) in
# lib/control_center_kernel_rolling.sh.
# Workstation Control Center — operator UI and dispatcher only.
# Business logic remains in install.sh, diagnostics/* and scripts/*.
# REPO_ROOT, STATE_ROOT, LOG_ROOT, REPORT_ROOT and versioned config are loaded by bootstrap.

CONTROL_WIDTH=86
CC_RESET=''
CC_BOLD=''
CC_DIM=''
CC_BLUE=''
CC_CYAN=''
CC_GREEN=''
CC_YELLOW=''
CC_RED=''
CC_MAGENTA=''

cc_init_colors() {
  if [[ -t 1 && -z "${NO_COLOR:-}" && "${TERM:-dumb}" != dumb ]]; then
    CC_RESET=$'\033[0m'
    CC_BOLD=$'\033[1m'
    CC_DIM=$'\033[2m'
    # CC_BLUE is consumed by the presentation layer sourced after this file.
    # shellcheck disable=SC2034
    CC_BLUE=$'\033[34m'
    CC_CYAN=$'\033[36m'
    CC_GREEN=$'\033[32m'
    CC_YELLOW=$'\033[33m'
    CC_RED=$'\033[31m'
    CC_MAGENTA=$'\033[35m'
  fi
}

cc_repeat() {
  local char="$1"
  local count="${2:-$CONTROL_WIDTH}"
  local i
  for ((i = 0; i < count; i++)); do
    printf '%s' "$char"
  done
}

cc_rule() {
  cc_repeat '─'
  printf '\n'
}

cc_double_rule() {
  cc_repeat '═'
  printf '\n'
}

cc_clear() {
  if [[ -t 1 ]] && command_exists clear; then
    clear
  fi
}

cc_pause() {
  if [[ -t 0 ]]; then
    read -r -p 'Appuyez sur Entrée pour continuer… ' _
  fi
}

cc_badge() {
  local state="${1^^}"
  local color="$CC_DIM"
  case "$state" in
    PASS|OK|CLEAN|VALID|NORMAL) color="$CC_GREEN" ;;
    WARN|DIRTY|PENDING|REBOOT|STALE) color="$CC_YELLOW" ;;
    KO|FAIL|FAILED|BLOCKED) color="$CC_RED" ;;
    EXPECTED|DEFERRED|N/A|UNKNOWN) color="$CC_CYAN" ;;
  esac
  printf '%s[%-8s]%s' "$color" "$state" "$CC_RESET"
}

cc_version() {
  if [[ -r "$REPO_ROOT/VERSION" ]]; then
    tr -d '[:space:]' < "$REPO_ROOT/VERSION"
  else
    printf 'unknown'
  fi
}

cc_project_sha() {
  local sha=''
  sha="$(repo_commit)"
  if [[ "$sha" =~ ^[0-9a-fA-F]{40}$ ]]; then
    printf '%.10s' "$sha"
  else
    printf '%s' "$sha"
  fi
}

cc_fedora_version() {
  local os_id=''
  local version=''
  if [[ ! -r /etc/os-release ]]; then
    printf 'N/A'
    return 0
  fi
  os_id="$(awk -F= '$1=="ID" {gsub(/"/,"",$2); print $2; exit}' /etc/os-release)"
  if [[ "$os_id" != fedora ]]; then
    printf 'N/A'
    return 0
  fi
  version="$(awk -F= '$1=="VERSION_ID" {gsub(/"/,"",$2); print $2; exit}' /etc/os-release)"
  printf '%s' "${version:-unknown}"
}

cc_git_state() {
  if ! command_exists git; then
    printf 'UNKNOWN'
    return 0
  fi
  if ! git -C "$REPO_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    printf 'UNKNOWN'
    return 0
  fi
  if [[ -z "$(git -C "$REPO_ROOT" status --porcelain --untracked-files=normal 2>/dev/null)" ]]; then
    printf 'CLEAN'
  else
    printf 'DIRTY'
  fi
}

cc_marker_value() {
  local file="$1"
  local key="$2"
  [[ -r "$file" ]] || return 1
  awk -F= -v wanted="$key" '$1==wanted {sub(/^[^=]*=/, ""); print; exit}' "$file"
}

# Same identity rule as the APPLY gate: commit, configuration, module plan
# and, on bare metal, hardware. The exact archive is verified by backup-doctor.
cc_backup_state() {
  local marker="$STATE_ROOT/last-full-backup.ok"
  if [[ ! -r "$marker" ]]; then
    printf 'PENDING'
    return 0
  fi
  if evidence_require_current_identity "$marker" 2>/dev/null; then
    printf 'PASS'
  else
    printf 'WARN'
  fi
}

cc_backup_detail() {
  local marker="$STATE_ROOT/last-full-backup.ok"
  local utc=''
  if [[ ! -r "$marker" ]]; then
    printf 'aucune preuve'
    return 0
  fi
  utc="$(cc_marker_value "$marker" utc || true)"
  printf '%s' "${utc:-preuve présente}"
}

# The dashboard shows VALID only when the shared certificate check used by
# the doctors passes: identities, every contract and the imported Live proof.
cc_cert_state() {
  local marker="$STATE_ROOT/final/certified.ok"
  if [[ ! -s "$marker" ]]; then
    printf 'PENDING'
    return 0
  fi
  if validation_final_certificate_valid 2>/dev/null; then
    printf 'VALID'
  else
    printf 'STALE'
  fi
}

cc_gpu_detail() {
  local dev
  local vendor=''
  local device=''
  local driver=''
  if ! runtime_is_baremetal; then
    printf 'preuve physique différée'
    return 0
  fi
  for dev in /sys/bus/pci/devices/*; do
    [[ -r "$dev/vendor" && -r "$dev/device" ]] || continue
    read -r vendor < "$dev/vendor"
    read -r device < "$dev/device"
    if [[ "${vendor,,}" == 0x8086 && "${device,,}" == 0xe20b ]]; then
      driver='sans pilote'
      if [[ -L "$dev/driver" ]]; then
        driver="$(basename "$(readlink -f "$dev/driver")")"
      fi
      printf 'Arc B580 / %s' "$driver"
      return 0
    fi
  done
  printf 'Arc B580 non détectée'
}

cc_kvm_state() {
  if ! runtime_is_baremetal; then
    printf 'EXPECTED'
    return 0
  fi
  if ! command_exists virsh; then
    printf 'WARN'
    return 0
  fi
  if virsh -c "${LIBVIRT_URI:-qemu:///system}" net-info "${KVM_NETWORK_NAME:-devops-nat}" >/dev/null 2>&1; then
    printf 'PASS'
  else
    printf 'WARN'
  fi
}

cc_reboot_state() {
  if ! command_exists needs-restarting; then
    printf 'N/A'
    return 0
  fi
  if needs-restarting -r >/dev/null 2>&1; then
    printf 'OK'
  else
    printf 'REBOOT'
  fi
}

# The dashboard runs about ten probes (performance doctor, needs-restarting,
# virsh, Git, proof checks). In the interactive menu they are computed once and
# reused while the operator moves between screens; every menu action discards
# them, and they expire after CC_DASHBOARD_TTL seconds.
CC_DASHBOARD_TTL="${CC_DASHBOARD_TTL:-60}"
CC_DASHBOARD_AT=-1
declare -gA CC_DASHBOARD=()

cc_dashboard_invalidate() { CC_DASHBOARD_AT=-1; }

cc_dashboard_refresh() {
  if ((CC_DASHBOARD_AT >= 0 && SECONDS - CC_DASHBOARD_AT < CC_DASHBOARD_TTL)); then
    return 0
  fi
  # CC_DASHBOARD is read by cc_header in the presentation layer.
  # shellcheck disable=SC2034
  CC_DASHBOARD=(
    [version]="$(cc_version)"
    [fedora]="$(cc_fedora_version)"
    [kernel]="$(uname -r 2>/dev/null || printf unknown)"
    [sha]="$(cc_project_sha)"
    [gpu]="$(cc_gpu_detail)"
    [git]="$(cc_git_state)"
    [backup]="$(cc_backup_state)"
    [backup_detail]="$(cc_backup_detail)"
    [cert]="$(cc_cert_state)"
    [kvm]="$(cc_kvm_state)"
    [reboot]="$(cc_reboot_state)"
    [data]="$(cc_data_state)"
    [data_detail]="$(cc_data_detail)"
    [gaming]="$(cc_gaming_state)"
    [gaming_detail]="$(cc_gaming_detail)"
    [performance]="$(cc_performance_state)"
    [performance_detail]="$(cc_performance_detail)"
  )
  CC_DASHBOARD_AT=$SECONDS
}

cc_section() {
  printf '\n%s%s%s%s\n' "$CC_BOLD" "$CC_MAGENTA" "$1" "$CC_RESET"
  cc_rule
}

cc_option() {
  printf '  %s[%s]%s %-31s %s%s%s\n' "$CC_CYAN" "$1" "$CC_RESET" "$2" "$CC_DIM" "${3:-}" "$CC_RESET"
}

cc_result() {
  local rc="$1"
  if ((rc == 0)); then
    printf '\n%s✓ Opération terminée avec succès.%s\n' "$CC_GREEN" "$CC_RESET"
    ui_record PASS 'Centre de contrôle' 'Opération du menu terminée'
  else
    printf '\n%s✗ Opération terminée avec rc=%s.%s\n' "$CC_RED" "$rc" "$CC_RESET"
    printf '  Une erreur a interrompu cette action. Consultez « Logs & preuves » puis le dernier journal utile avant de relancer.\n'
    ui_record KO 'Centre de contrôle' "Action interrompue, code rc=$rc ; consulter les journaux et la phase en échec avant de relancer"
  fi
}

cc_interactive_exec() {
  local title="$1"
  local rc=0
  shift
  cc_clear
  cc_header
  cc_section "$title"
  ui_record INFO 'Action du menu' "$title"
  if "$@"; then
    rc=0
  else
    rc=$?
  fi
  cc_result "$rc"
  # The action may have changed what the dashboard shows.
  cc_dashboard_invalidate
  cc_pause
  return 0
}

cc_confirm() {
  local prompt="$1"
  local answer=''
  read -r -p "$prompt [o/N] : " answer
  case "${answer,,}" in
    o|oui|y|yes) return 0 ;;
    *) return 1 ;;
  esac
}

cc_show_module_plan() {
  awk -F'|' 'BEGIN {printf "%-22s %-14s %s\n", "MODULE", "SCOPE", "SCRIPT"} /^[[:space:]]*#/ || NF<4 {next} {printf "%-22s %-14s %s\n", $1, $2, $4}' "$REPO_ROOT/manifests/module-plan.conf"
}

cc_show_logs() {
  printf 'Derniers runs :\n'
  find "$LOG_ROOT" -mindepth 1 -maxdepth 1 -type d -printf '  %f\n' 2>/dev/null | sort -r | sed -n 1,10p || true
  printf '\nRapports :\n'
  find "$REPORT_ROOT" -maxdepth 1 -type f -printf '  %f\n' 2>/dev/null | sort | tail -n 15 || true
  printf "\nPreuves d'état :\n"
  find "$STATE_ROOT" -maxdepth 2 -type f \( -name '*.ok' -o -name '*.json' \) -printf '  %P\n' 2>/dev/null | sort | sed -n 1,30p || true
}

cc_tail_latest_log() {
  local latest='' candidate='' file='' shown=0
  # `control.sh logs tail` creates its own *empty* run at bootstrap. Select
  # only runs with evidence; an interactive session may legitimately have
  # produced useful evidence in its current run.
  while IFS= read -r candidate; do
    [[ ! -L "$LOG_ROOT/$candidate" ]] || continue
    if [[ -s "$LOG_ROOT/$candidate/operator.log" || -s "$LOG_ROOT/$candidate/main.log" || -s "$LOG_ROOT/$candidate/modules.log" ]]; then
      latest="$candidate"
      break
    fi
  done < <(find "$LOG_ROOT" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null | sort -r)
  if [[ -z "$latest" ]]; then
    printf "Aucun journal renseigné dans les exécutions disponibles.\n"
    return 0
  fi
  printf 'Exécution utile : %s\n' "$latest"
  for file in operator.log main.log modules.log; do
    if [[ -s "$LOG_ROOT/$latest/$file" && -f "$LOG_ROOT/$latest/$file" && ! -L "$LOG_ROOT/$latest/$file" ]]; then
      printf '\n=== %s ===\n' "$LOG_ROOT/$latest/$file"
      tail -n 60 "$LOG_ROOT/$latest/$file"
      shown=1
    fi
  done
  ((shown == 1)) || printf 'Journaux inaccessibles ; vérifier les permissions et les chemins.\n'
}

cc_interactive_view() {
  # Read-only views must not manufacture the newest "useful" log event by
  # recording their own launch or success before showing previous operations.
  # A view that ends in error (no transaction yet, profile disabled) reports
  # its code and returns to the menu instead of closing the Control Center.
  local title="$1"
  local rc=0
  shift
  cc_clear
  cc_header
  cc_section "$title"
  "$@" || rc=$?
  if ((rc != 0)); then
    printf '\n%sConsultation terminée avec rc=%s.%s\n' "$CC_YELLOW" "$rc" "$CC_RESET"
  fi
  cc_pause
}

cc_view_latest_log() { cc_interactive_view 'DERNIER JOURNAL UTILE' cc_tail_latest_log; }

cc_show_git_source() {
  git -C "$REPO_ROOT" status --short --branch
  git -C "$REPO_ROOT" rev-parse HEAD
}

cc_system_snapshot() {
  printf 'Charge / mémoire :\n'
  uptime || true
  free -h 2>/dev/null || true
  printf '\nVolumes :\n'
  if ! df -hT / "${KVM_DATA_MOUNT:-/data}" 2>/dev/null; then
    df -hT / 2>/dev/null || true
  fi
  printf '\nServices systemd en échec :\n'
  if ! systemctl --failed --no-pager 2>/dev/null; then
    printf 'systemd non disponible dans cet environnement.\n'
  fi
}

cc_install_menu() {
  local choice=''
  while true; do
    cc_clear
    cc_header
    cc_section '1 — INSTALLATION & CONVERGENCE'
    cc_option 1 'Préflight complet' 'non mutant'
    cc_option 2 'Préparer backup pré-APPLY' 'fail-closed'
    cc_option 3 'Installation complète' 'APPLY réel protégé'
    cc_option 4 'État baseline matérielle' 'read-only'
    cc_option 5 'Plan des modules' 'ordre de convergence'
    cc_option 6 'Préparer les outils de baseline' 'installation explicite des paquets'
    cc_option 0 'Retour'
    read -r -p 'Choix : ' choice
    case "$choice" in
      1) cc_interactive_exec 'PRÉFLIGHT COMPLET' "$REPO_ROOT/install.sh" --dry-run ;;
      2) cc_interactive_exec 'BACKUP PRÉ-APPLY' "$REPO_ROOT/prepare-preapply-backup.sh" ;;
      3)
        if cc_confirm 'Lancer le chemin APPLY protégé ?'; then
          cc_interactive_exec 'INSTALLATION COMPLÈTE — APPLY PROTÉGÉ' "$REPO_ROOT/install.sh" --apply
        fi
        ;;
      4) cc_interactive_exec 'BASELINE MATÉRIELLE' "$REPO_ROOT/diagnostics/baseline-doctor" status ;;
      5) cc_interactive_exec 'PLAN DE CONVERGENCE' cc_show_module_plan ;;
      6) cc_interactive_exec 'PRÉPARATION DES OUTILS BASELINE' "$REPO_ROOT/diagnostics/baseline-doctor" prepare-tools ;;
      0) return 0 ;;
      *) printf 'Choix invalide.\n'; sleep 1 ;;
    esac
  done
}

cc_update_menu() {
  local choice=''
  while true; do
    cc_clear
    cc_header
    cc_section '2 — MISES À JOUR'
    cc_option 1 'Vérifier les mises à jour' 'Fedora + Flatpak + firmware'
    cc_option 2 'Mise à jour complète sécurisée' 'backup → DNF → Flatpak → diagnostic'
    cc_option 3 'Mise à jour Fedora seulement' 'DNF, backup obligatoire'
    cc_option 4 'Mise à jour Flatpak seulement'
    cc_option 5 'Firmware disponible' 'consultation uniquement'
    cc_option 6 'État de la transaction' 'préparée / redémarrage / finalisation'
    cc_option 7 'Journal DNF5 hors ligne' 'preuve de la dernière transaction'
    cc_option 8 'Redémarrer pour appliquer' 'après préparation ; confirmation requise'
    cc_option 9 'Finaliser après redémarrage' 'noyau / RPM / Flatpak / diagnostics'
    cc_option 10 'Périmètre des mises à jour' 'RPM / Steam / Proton / extensions / AppImage'
    cc_option 0 'Retour'
    read -r -p 'Choix : ' choice
    case "$choice" in
      1) cc_interactive_exec 'VÉRIFICATION DES MISES À JOUR' "$REPO_ROOT/scripts/maintenance/update-system.sh" --check ;;
      2)
        if cc_confirm 'Créer un backup puis mettre à jour tout le système ?'; then
          cc_interactive_exec 'MISE À JOUR COMPLÈTE SÉCURISÉE' "$REPO_ROOT/scripts/maintenance/update-system.sh" --apply
        fi
        ;;
      3)
        if cc_confirm 'Créer un backup puis appliquer les mises à jour Fedora ?'; then
          cc_interactive_exec 'MISE À JOUR FEDORA' "$REPO_ROOT/scripts/maintenance/update-system.sh" --dnf-only
        fi
        ;;
      4) cc_interactive_exec 'MISE À JOUR FLATPAK' "$REPO_ROOT/scripts/maintenance/update-system.sh" --flatpak-only ;;
      5) cc_interactive_exec 'FIRMWARE DISPONIBLE — AUCUN FLASH' "$REPO_ROOT/scripts/maintenance/update-system.sh" --firmware-check ;;
      6) cc_interactive_view 'ÉTAT DE LA TRANSACTION' "$REPO_ROOT/scripts/maintenance/update-system.sh" --offline-status ;;
      7) cc_interactive_view 'JOURNAL DNF5 HORS LIGNE' "$REPO_ROOT/scripts/maintenance/update-system.sh" --offline-log ;;
      8)
        if cc_confirm 'Redémarrer maintenant pour appliquer la transaction DNF5 déjà préparée ?'; then
          cc_interactive_exec 'REDÉMARRAGE DNF5 HORS LIGNE' "$REPO_ROOT/scripts/maintenance/update-system.sh" --offline-reboot
        fi
        ;;
      9) cc_interactive_exec 'FINALISATION ET DIAGNOSTICS' "$REPO_ROOT/scripts/maintenance/update-system.sh" --finalize ;;
      10) cc_interactive_view 'COUVERTURE DES MISES À JOUR' "$REPO_ROOT/scripts/maintenance/update-system.sh" --scope ;;
      0) return 0 ;;
      *) printf 'Choix invalide.\n'; sleep 1 ;;
    esac
  done
}

cc_backup_menu() {
  local choice=''
  local snap=''
  while true; do
    cc_clear
    cc_header
    cc_section '3 — SAUVEGARDE & RESTAURATION'
    cc_option 1 'Backup complet HOST' 'Borg + intégrité'
    cc_option 2 'Backup utilisateur XDG' 'Bureau/Documents/Images/Vidéos/Musique'
    cc_option 3 'Lister les archives Borg'
    cc_option 4 'Vérifier le dépôt Borg' 'doctor'
    cc_option 5 'Vérification profonde Borg'
    cc_option 6 'Restaurer vers staging' 'non destructif'
    cc_option 7 'Plan Disaster Recovery'
    cc_option 8 'Appliquer rétention Borg' 'manuel: full + daily'
    cc_option 0 'Retour'
    read -r -p 'Choix : ' choice
    case "$choice" in
      1) cc_interactive_exec 'BACKUP COMPLET HOST' "$REPO_ROOT/scripts/backup/backup-now.sh" ;;
      2) cc_interactive_exec 'BACKUP UTILISATEUR XDG' "$REPO_ROOT/scripts/backup/daily-user-backup.sh" ;;
      3) cc_interactive_exec 'ARCHIVES BORG' "$REPO_ROOT/scripts/backup/restore.sh" list ;;
      4) cc_interactive_exec 'BACKUP / RECOVERY DOCTOR' "$REPO_ROOT/diagnostics/backup-doctor" ;;
      5) cc_interactive_exec 'VÉRIFICATION PROFONDE BORG' "$REPO_ROOT/diagnostics/backup-doctor" --deep ;;
      6)
        read -r -p 'Snapshot [latest] : ' snap
        cc_interactive_exec 'RESTAURATION VERS STAGING' "$REPO_ROOT/scripts/backup/restore.sh" restore "${snap:-latest}"
        ;;
      7) cc_interactive_exec 'PLAN DISASTER RECOVERY' "$REPO_ROOT/scripts/backup/disaster-recovery.sh" ;;
      8)
        if cc_confirm 'Créer un backup complet HOST puis appliquer la rétention Borg full + daily ?'; then
          cc_interactive_exec 'RÉTENTION BORG MANUELLE' "$REPO_ROOT/scripts/backup/backup-now.sh" --prune
        fi
        ;;
      0) return 0 ;;
      *) printf 'Choix invalide.\n'; sleep 1 ;;
    esac
  done
}

cc_performance_menu() {
  local choice=''
  local frametime_log=''
  while true; do
    cc_clear
    cc_header
    cc_section '7 — PERFORMANCE FEDORA LINUX'
    cc_option 1 'État performance' 'AMD P-State / EPP / TuneD / zram / SCX'
    cc_option 2 'Profil balanced' 'mode Golden normal'
    cc_option 3 'Profil performance' 'temporaire'
    cc_option 4 'Profil powersave' 'temporaire'
    cc_option 5 'État sched_ext / SCX' 'read-only'
    cc_option 6 'Smoke test SCX' 'borné, bare-metal'
    cc_option 7 'État zram' 'defaults Fedora'
    cc_option 8 'État scheduler NVMe' 'read-only'
    cc_option 9 'Benchmark scheduler T705' 'none vs mq-deadline, restauration automatique'
    cc_option 10 'Analyser frametimes MangoHud' 'CSV p50/p95/p99/p99.9'
    cc_option 0 'Retour'
    read -r -p 'Choix : ' choice
    case "$choice" in
      1) cc_interactive_exec 'PERFORMANCE DOCTOR' "$REPO_ROOT/diagnostics/performance-doctor" ;;
      2) cc_interactive_exec 'PROFIL BALANCED' bash "$REPO_ROOT/scripts/performance/profile.sh" balanced ;;
      3) cc_interactive_exec 'PROFIL PERFORMANCE' bash "$REPO_ROOT/scripts/performance/profile.sh" performance ;;
      4) cc_interactive_exec 'PROFIL POWERSAVE' bash "$REPO_ROOT/scripts/performance/profile.sh" powersave ;;
      5) cc_interactive_exec 'SCHED_EXT / SCX' "$REPO_ROOT/diagnostics/sched-ext-doctor" ;;
      6)
        if cc_confirm 'Lancer le smoke test SCX borné sur le noyau actif ?'; then
          cc_interactive_exec 'SCX SMOKE TEST' "$REPO_ROOT/diagnostics/sched-ext-doctor" --smoke
        fi
        ;;
      7) cc_interactive_exec 'ZRAM DOCTOR' "$REPO_ROOT/diagnostics/zram-doctor" ;;
      8) cc_interactive_exec 'NVME SCHEDULER DOCTOR' "$REPO_ROOT/diagnostics/nvme-scheduler-doctor" ;;
      9)
        if cc_confirm 'Lancer le benchmark filesystem-safe sur le T705 /data ?'; then
          cc_interactive_exec 'T705 SCHEDULER BENCHMARK' bash "$REPO_ROOT/scripts/performance/nvme-scheduler-benchmark.sh"
        fi
        ;;
      10)
        read -r -p 'CSV MangoHud : ' frametime_log
        if [[ -n "$frametime_log" ]]; then
          cc_interactive_exec 'ANALYSE FRAMETIMES' "$REPO_ROOT/diagnostics/frametime-doctor" "$frametime_log"
        fi
        ;;
      0) return 0 ;;
      *) printf 'Choix invalide.\n'; sleep 1 ;;
    esac
  done
}
cc_maintenance_menu() {
  local choice=''
  while true; do
    cc_clear
    cc_header
    cc_section '8 — MAINTENANCE'
    cc_option 1 'État système rapide' 'charge / RAM / disques / services KO'
    cc_option 2 'Réparer affichage certifié'
    cc_option 3 'Mesurer cold-start Nautilus'
    cc_option 4 'Suspend / resume doctor'
    cc_option 5 'Vérifier mises à jour' 'aucune mutation'
    cc_option 0 'Retour'
    read -r -p 'Choix : ' choice
    case "$choice" in
      1) cc_interactive_exec 'ÉTAT SYSTÈME RAPIDE' cc_system_snapshot ;;
      2) cc_interactive_exec 'RÉPARATION AFFICHAGE' "$REPO_ROOT/repair.sh" display ;;
      3) cc_interactive_exec 'NAUTILUS COLD START' "$REPO_ROOT/diagnostics/nautilus-coldstart-doctor" ;;
      4) cc_interactive_exec 'SUSPEND / RESUME DOCTOR' "$REPO_ROOT/diagnostics/suspend-doctor" ;;
      5) cc_interactive_exec 'VÉRIFICATION DES MISES À JOUR' "$REPO_ROOT/scripts/maintenance/update-system.sh" --check ;;
      0) return 0 ;;
      *) printf 'Choix invalide.\n'; sleep 1 ;;
    esac
  done
}

cc_cert_menu() {
  local choice=''
  while true; do
    cc_clear
    cc_header
    cc_section '9 — CERTIFICATION'
    cc_option 1 'Statut certification finale'
    cc_option 2 'Enregistrer cycle suspend'
    cc_option 3 'Certifier Golden Workstation'
    cc_option 4 'État baseline pré-APPLY'
    cc_option 5 'Certifier baseline pré-APPLY'
    cc_option 0 'Retour'
    read -r -p 'Choix : ' choice
    case "$choice" in
      1) cc_interactive_exec 'STATUT CERTIFICATION' "$REPO_ROOT/diagnostics/final-certification" status ;;
      2) cc_interactive_exec 'ENREGISTRER CYCLE SUSPEND' "$REPO_ROOT/diagnostics/final-certification" record-suspend ;;
      3)
        if cc_confirm 'Lancer la certification finale complète ?'; then
          cc_interactive_exec 'CERTIFICATION GOLDEN WORKSTATION' "$REPO_ROOT/diagnostics/final-certification" certify
        fi
        ;;
      4) cc_interactive_exec 'BASELINE STATUS' "$REPO_ROOT/diagnostics/baseline-doctor" status ;;
      5) cc_interactive_exec 'CERTIFICATION BASELINE' "$REPO_ROOT/diagnostics/baseline-doctor" certify ;;
      0) return 0 ;;
      *) printf 'Choix invalide.\n'; sleep 1 ;;
    esac
  done
}

cc_validation_export_interactive() {
  local destination=''
  read -r -p 'Dossier sur le support externe : ' destination
  if [[ -z "$destination" ]]; then
    printf 'Dossier obligatoire.\n'
    cc_pause
    return 0
  fi
  cc_interactive_exec 'EXPORT DE LA PREUVE LIVE' "$REPO_ROOT/scripts/validation/export-proof.sh" 2 "$destination"
}

cc_validation_import_interactive() {
  local proof=''
  read -r -p 'Fichier de preuve Live (.json) : ' proof
  if [[ -z "$proof" ]]; then
    printf 'Fichier obligatoire.\n'
    cc_pause
    return 0
  fi
  cc_interactive_exec 'IMPORT DE LA PREUVE LIVE' "$REPO_ROOT/scripts/validation/import-proof.sh" "$proof"
}

# Same routes as ./control.sh validate, in the order of the installation path:
# Live USB (Gate 2), then the installed PC (Gate 3). Final certification stays
# in the Certification menu.
cc_validation_menu() {
  local choice=''
  local gate3="$REPO_ROOT/scripts/validation/gate3-baremetal.sh"
  while true; do
    cc_clear
    cc_header
    cc_section '11 — VALIDATION LIVE & GATE 3'
    cc_option 1 'État de la validation' 'preuves Live et Gate 3'
    cc_option 2 'Plan Live USB' 'Gate 2, sans rien exécuter'
    cc_option 3 'Contrôle Live USB' 'Gate 2, depuis la clé Live'
    cc_option 4 'Exporter la preuve Live' 'vers un support externe'
    cc_option 5 'Importer la preuve Live' "après l'installation"
    cc_option 6 'État Gate 3' 'PC installé'
    cc_option 7 'Essais physiques' 'état des preuves'
    cc_option 8 'Essai GPU Vulkan' '15 min minimum'
    cc_option 9 'Essai réseau filaire'
    cc_option 10 'Essai Wi-Fi'
    cc_option 11 'Essai audio'
    cc_option 12 'Essai affichage' 'capacités EDID / VRR / HDR'
    cc_option 0 'Retour'
    read -r -p 'Choix : ' choice
    case "$choice" in
      1) cc_interactive_view 'ÉTAT DE LA VALIDATION' "$REPO_ROOT/scripts/validation/status.sh" ;;
      2) cc_interactive_view 'PLAN LIVE USB' "$REPO_ROOT/scripts/validation/live-usb.sh" plan ;;
      3)
        if cc_confirm 'Lancer le contrôle Live USB (observations et questions) ?'; then
          cc_interactive_exec 'CONTRÔLE LIVE USB' "$REPO_ROOT/scripts/validation/live-usb.sh" run
        fi
        ;;
      4) cc_validation_export_interactive ;;
      5) cc_validation_import_interactive ;;
      6) cc_interactive_exec 'GATE 3 — ÉTAT' "$gate3" status ;;
      7) cc_interactive_exec 'GATE 3 — ESSAIS PHYSIQUES' "$gate3" physical-status ;;
      8)
        if cc_confirm "Lancer l'essai GPU Vulkan (15 minutes minimum) ?"; then
          cc_interactive_exec 'GATE 3 — ESSAI GPU' "$gate3" gpu-soak
        fi
        ;;
      9)
        if cc_confirm "Lancer l'essai du réseau filaire ?"; then
          cc_interactive_exec 'GATE 3 — RÉSEAU FILAIRE' "$gate3" network-lan
        fi
        ;;
      10)
        if cc_confirm "Lancer l'essai Wi-Fi ?"; then
          cc_interactive_exec 'GATE 3 — WI-FI' "$gate3" network-wifi
        fi
        ;;
      11)
        if cc_confirm "Lancer l'essai audio ?"; then
          cc_interactive_exec 'GATE 3 — AUDIO' "$gate3" audio-cert
        fi
        ;;
      12)
        if cc_confirm "Lancer l'essai d'affichage ?"; then
          cc_interactive_exec 'GATE 3 — AFFICHAGE' "$gate3" display-cert
        fi
        ;;
      0) return 0 ;;
      *) printf 'Choix invalide.\n'; sleep 1 ;;
    esac
  done
}

cc_logs_menu() {
  local choice=''
  while true; do
    cc_clear
    cc_header
    cc_section '10 — LOGS & PREUVES'
    cc_option 1 'Lister logs / rapports / markers'
    cc_option 2 'Afficher dernier journal utile' 'opérateur puis détails techniques'
    cc_option 3 'Collecter panne de boot'
    cc_option 4 'Afficher commit courant'
    cc_option 0 'Retour'
    read -r -p 'Choix : ' choice
    case "$choice" in
      1) cc_interactive_view 'LOGS & PREUVES' cc_show_logs ;;
      2) cc_view_latest_log ;;
      3) cc_interactive_exec 'COLLECTE PANNE DE BOOT' "$REPO_ROOT/scripts/collect-boot-failure.sh" ;;
      4) cc_interactive_view 'SOURCE DE VÉRITÉ GIT' cc_show_git_source ;;
      0) return 0 ;;
      *) printf 'Choix invalide.\n'; sleep 1 ;;
    esac
  done
}

cc_cli_dispatch() {
  local domain="${1:-help}"
  local action="${2:-}"
  local extra="${3:-}"
  case "$domain" in
    status) cc_header ;;
    install)
      case "$action" in
        prepare-tools) "$REPO_ROOT/diagnostics/baseline-doctor" prepare-tools ;;
        dry-run) "$REPO_ROOT/install.sh" --dry-run ;;
        backup) "$REPO_ROOT/prepare-preapply-backup.sh" ;;
        apply) "$REPO_ROOT/install.sh" --apply ;;
        *) cc_help; return "$EXIT_USAGE" ;;
      esac
      ;;
    update)
      case "$action" in
        check) "$REPO_ROOT/scripts/maintenance/update-system.sh" --check ;;
        scope) "$REPO_ROOT/scripts/maintenance/update-system.sh" --scope ;;
        all) "$REPO_ROOT/scripts/maintenance/update-system.sh" --apply ;;
        dnf) "$REPO_ROOT/scripts/maintenance/update-system.sh" --dnf-only ;;
        flatpak) "$REPO_ROOT/scripts/maintenance/update-system.sh" --flatpak-only ;;
        firmware) "$REPO_ROOT/scripts/maintenance/update-system.sh" --firmware-check ;;
        *) cc_help; return "$EXIT_USAGE" ;;
      esac
      ;;
    backup)
      case "$action" in
        now) "$REPO_ROOT/scripts/backup/backup-now.sh" ;;
        daily) "$REPO_ROOT/scripts/backup/daily-user-backup.sh" ;;
        list) "$REPO_ROOT/scripts/backup/restore.sh" list ;;
        check) "$REPO_ROOT/diagnostics/backup-doctor" ;;
        deep) "$REPO_ROOT/diagnostics/backup-doctor" --deep ;;
        restore) "$REPO_ROOT/scripts/backup/restore.sh" restore "${extra:-latest}" ;;
        dr-plan) "$REPO_ROOT/scripts/backup/disaster-recovery.sh" ;;
        prune) "$REPO_ROOT/scripts/backup/backup-now.sh" --prune ;;
        *) cc_help; return "$EXIT_USAGE" ;;
      esac
      ;;
    doctor)
      case "$action" in
        all) "$REPO_ROOT/diagnostic.sh" ;;
        baseline) "$REPO_ROOT/diagnostics/baseline-doctor" status ;;
        kernel) "$REPO_ROOT/diagnostics/kernel-doctor" ;;
        graphics) "$REPO_ROOT/diagnostics/graphics-doctor" ;;
        storage) "$REPO_ROOT/diagnostics/storage-doctor" ;;
        display) "$REPO_ROOT/diagnostics/display-doctor" ;;
        gnome) "$REPO_ROOT/diagnostics/gnome-doctor" ;;
        apps) "$REPO_ROOT/diagnostics/applications-doctor" ;;
        media) "$REPO_ROOT/diagnostics/media-doctor" ;;
        kvm) "$REPO_ROOT/diagnostics/virtualization-doctor" ;;
        backup) "$REPO_ROOT/diagnostics/backup-doctor" ;;
        *) cc_help; return "$EXIT_USAGE" ;;
      esac
      ;;
    kernel)
      case "$action" in
        status) cc_show_kernel_inventory ;;
        doctor) "$REPO_ROOT/diagnostics/kernel-doctor" ;;
        install-latest|prune|rollback|fallback|refresh-fallback) bash "$REPO_ROOT/scripts/kernel/kernel-lifecycle.sh" "$action" ;;
        rollback-fedora) "$REPO_ROOT/scripts/kernel/rollback-to-fedora.sh" ;;
        *) cc_help; return "$EXIT_USAGE" ;;
      esac
      ;;
    kvm)
      case "$action" in
        status) "$REPO_ROOT/diagnostics/virtualization-doctor" ;;
        guard-check) sudo "$REPO_ROOT/scripts/kvm/kvm_network_guard.sh" check ;;
        guard-reconcile) sudo "$REPO_ROOT/scripts/kvm/kvm_network_guard.sh" reconcile ;;
        certify) "$REPO_ROOT/scripts/kvm/runtime_certification.sh" ;;
        nautilus-refresh) "$REPO_ROOT/scripts/kvm/configure_nautilus_vm_access.sh" refresh ;;
        create-rocky) "$REPO_ROOT/scripts/kvm/create_rocky_devops_vm.sh" ;;
        *) cc_help; return "$EXIT_USAGE" ;;
      esac
      ;;
    cert)
      case "$action" in
        status) "$REPO_ROOT/diagnostics/final-certification" status ;;
        record-suspend) "$REPO_ROOT/diagnostics/final-certification" record-suspend ;;
        certify) "$REPO_ROOT/diagnostics/final-certification" certify ;;
        baseline-status) "$REPO_ROOT/diagnostics/baseline-doctor" status ;;
        baseline-certify) "$REPO_ROOT/diagnostics/baseline-doctor" certify ;;
        *) cc_help; return "$EXIT_USAGE" ;;
      esac
      ;;
    logs)
      case "$action" in
        list) cc_show_logs ;;
        tail) cc_tail_latest_log ;;
        boot-failure) "$REPO_ROOT/scripts/collect-boot-failure.sh" ;;
        *) cc_help; return "$EXIT_USAGE" ;;
      esac
      ;;
    help|-h|--help) cc_help ;;
    *) cc_help; return "$EXIT_USAGE" ;;
  esac
}

control_center_main() {
  cc_init_colors
  if (($# == 0)); then
    if [[ ! -t 0 ]]; then
      cc_help
      return "$EXIT_USAGE"
    fi
    cc_main_menu
  else
    cc_cli_dispatch "$@"
  fi
}
