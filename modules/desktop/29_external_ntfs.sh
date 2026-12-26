#!/usr/bin/env bash
set -Eeuo pipefail

# Volumes NTFS externes : pilote noyau natif « ntfs » (Linux 7.1+) exclusivement, jamais ntfs3 ni NTFS-3G/FUSE ; aucun volume monté, réparé ou modifié ici (ADR 0031).
# Contrat de module : precheck, plan, apply, postcheck (docs/ARCHITECTURE.md, section « Contrat d'exécution »).
desktop_external_ntfs_precheck() { command_exists rpm && command_exists udevadm; }
desktop_external_ntfs_plan() { echo 'Allow only the native kernel ntfs driver for NTFS volumes (GNOME Files, UDisks2, mount): guard /usr/bin/mount.ntfs, refuse the ntfs3 module, keep ntfs-3g installed but unused. No volume is mounted, repaired or written.'; }
desktop_external_ntfs_apply() { run_mutating DESKTOP sudo bash "$REPO_ROOT/scripts/storage/ntfs-native.sh" install || return "$EXIT_APPLY_FAILED"; }
desktop_external_ntfs_postcheck() { is_true "${DRY_RUN:-true}" && return 0; "$REPO_ROOT/diagnostics/ntfs-doctor" --quiet || return "$EXIT_POSTCHECK_FAILED"; }
