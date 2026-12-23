#!/usr/bin/env bash
# Removes StepX from this machine: all of it, with its data, every key and the backups.
#
#   sudo bash uninstall.sh                  everything goes, and nothing can be brought back afterwards
#   sudo bash uninstall.sh --keep-backups   StepX and its data go. The backups stay, and so do the logs and
#                                           the data of a StepX that was here before (`sudo stepx uninstall`)
#
# It says what is about to go and waits for a word to be typed. Before that nothing changes.
#
# The installer writes down what it puts on a machine as it puts it there (/etc/stepx/made). That goes, and
# the files that nobody but StepX makes; nothing else does. So whatever was here before StepX is as it was,
# and the packages of the system stay, for other programs may use them by now.
#
# This file needs no other beside it. It takes off any release, and an install that broke off as well. What
# does not go is told at the end and keeps nothing else from going. Safe to run again: the list goes last.
set -euo pipefail

CONF_DIR=/etc/stepx
MADE_FILE=$CONF_DIR/made
STEPX_DIR=/opt/stepx
RELEASES_DIR=$STEPX_DIR/releases
BACKUPS_DIR=$STEPX_DIR/backups
LOGS=(/var/log/stepx-install.log /var/log/stepx-backup.log)
# Where k3s keeps the volumes of the stores: <folder>/storage/pvc-<uid>_stepx-v2_<claim>.
CLUSTER_DIR=/var/lib/rancher
NAMESPACE=stepx-v2

# sudo may leave out where k3s puts itself.
PATH="$PATH:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export PATH

KEEPS_BACKUPS=""
# What could not be taken off, and what stays for a reason.
LEFT=()
STAYS=()
# Everything the programs below print, for when one of them fails. It goes with a run that ended well.
DETAILS=""
FINISHED=""

# ─── What whoever runs this reads ───────────────────────────────────────────

# A terminal that is gone is no reason to stop half way.
SCREEN=1
say() { (printf '%s\n' "$*" >&"$SCREEN") 2>/dev/null || true; }

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

usage() {
  cat <<'EOF'
Removes StepX from this machine.

  sudo bash uninstall.sh                  everything: StepX, its data, every key, the backups and the logs
  sudo bash uninstall.sh --keep-backups   the same, but the backups and the logs stay

Both say what is about to go and ask first.
EOF
}

# Asked of the terminal itself: stdin may be a pipe. Without a terminal the answer is no.
ask_yes() { # question
  local said=""
  { printf '%s [y/n] ' "$1" >/dev/tty && read -r said </dev/tty; } 2>/dev/null || return 1
  case "$said" in y | Y | yes | Yes | YES) ;; *) return 1 ;; esac
}

# For what cannot be taken back: words to type, not a key to press.
ask_word() { # words, question
  local typed=""
  { printf '%s\nType "%s" and press Enter to go on. Enter alone stops here: ' "$2" "$1" >/dev/tty &&
    read -r typed </dev/tty; } 2>/dev/null ||
    die "This asks before it deletes anything, so it needs a terminal. Nothing was changed."
  [ "$typed" = "$1" ] || {
    say "Nothing was changed."
    exit 1
  }
}

size_of() { # file or folder…
  du -skc -- "$@" 2>/dev/null | awk 'END {
    gb = $1 / 1048576
    if (gb < 0.1) printf "%d MB", $1 / 1024 + 0.5; else if (gb < 10) printf "%.1f GB", gb; else printf "%.0f GB", gb
  }'
}

# ─── What is on this machine ────────────────────────────────────────────────

was_made() { # what, value
  grep -qsxF -- "$1 $2" "$MADE_FILE"
}
all_made() { # what
  [ ! -f "$MADE_FILE" ] || sed -n "s/^$1 //p" "$MADE_FILE"
}

# By the names that only StepX gives (backup.sh, update.sh). Whatever else is in that folder is somebody's.
# The folder may be a link to another disk.
backup_files() {
  find -H "$BACKUPS_DIR" -maxdepth 1 -type f \( -name 'stepx-backup-*.tar' -o -name 'stepx-backup-*.tar.*' \
    -o -name 'before-*.dump' -o -name 'before-*.dump.part' \) 2>/dev/null || true
}
newest_backup() {
  local file newest=""
  for file in "$BACKUPS_DIR"/stepx-backup-*.tar; do
    if [ -f "$file" ] && { [ -z "$newest" ] || [ "$file" -nt "$newest" ]; }; then newest="$file"; fi
  done
  echo "$newest"
}

# The folders with the data of a StepX that was here before this one, by whatever name somebody gave them
# (install_guide.html, section 6). That of the cluster in use is not one of them.
older_data() {
  local volume folder
  for volume in "$CLUSTER_DIR"/*/storage/pvc-*_"$NAMESPACE"_*; do
    [ -d "$volume" ] || continue
    folder="${volume%/storage/*}"
    [ "$folder" = "$CLUSTER_DIR/k3s" ] && [ -n "$(all_made k3s)" ] || echo "$folder"
  done | sort -u
}

logs() {
  local file
  for file in "${LOGS[@]}"; do [ ! -e "$file" ] || echo "$file"; done
}

# A release, or a kit on its way here. The folder alone may be a disk of its own that stayed mounted.
is_installed() { [ -f "$MADE_FILE" ] || compgen -G "$RELEASES_DIR/*[0-9]*" >/dev/null; }

# The installer refuses a machine with a Kubernetes of its own. So where one is that is not in the list, StepX
# is not here, and what looks like the data of an earlier one may be what that cluster works with: StepX's
# own cloud has the same names.
refuse_other_cluster() {
  [ -z "$(all_made k3s)" ] || return 0
  if command -v k3s >/dev/null || [ -e /etc/systemd/system/k3s.service ] || [ -e /etc/systemd/system/k3s-agent.service ]; then
    die "This machine runs a Kubernetes (k3s) that the installer of StepX did not put here, so there is no StepX here to remove. Nothing was changed."
  fi
}

# An update in the middle of this would spoil both (lib/common.sh, take_turn).
take_turn() {
  (umask 077 && : >>/run/stepx.lock)
  chmod 600 /run/stepx.lock
  exec 9>/run/stepx.lock
  flock -n 9 ||
    die "Another StepX command is running on this machine (an install, an update, a backup). Wait until it is done, then run this again. Nothing was changed."
}

# ─── The question ───────────────────────────────────────────────────────────

count_of() { if [ "$1" = 1 ]; then echo "1 file"; else echo "$1 files"; fi; }

ask_about_everything() {
  local text files=() older folder
  mapfile -t files < <(backup_files)
  older="$(older_data)"
  text=$'\nThis removes StepX from this machine and DELETES, for good:\n'
  ! is_installed ||
    text+=$'  - StepX with all its data: conversations, customers, documents, accounts, settings and every key\n'
  ! was_made ollama yes || text+=$'  - Ollama and its models, which "stepx ai" installed\n'
  [ "${#files[@]}" = 0 ] ||
    text+="  - the backups in $BACKUPS_DIR: $(count_of "${#files[@]}"), $(size_of "${files[@]}")"$'\n'
  while IFS= read -r folder; do
    [ -z "$folder" ] || text+="  - the data of an earlier StepX in $folder, $(size_of "$folder")"$'\n'
  done <<<"$older"
  [ -z "$(logs)" ] || text+=$'  - the logs of StepX in /var/log\n'
  text+=$'\nNothing of it can be brought back.'
  if [ "${#files[@]}" -gt 0 ]; then
    text+=" To keep a backup, stop here and copy it to another machine first."
  elif is_installed; then
    text+=" There is NO backup in $BACKUPS_DIR. To keep the data, stop here and run: sudo stepx backup <a folder on another disk>"
  fi
  ask_word "delete everything" "$text"$'\n'
}

ask_about_stepx() {
  local newest kept
  newest="$(newest_backup)"
  if [ -n "$newest" ]; then
    kept="The backups stay. The newest is $newest."
  else
    kept="There is NO backup in $BACKUPS_DIR. To keep the data, stop here and run: sudo stepx backup"
  fi
  ask_word delete "
This removes StepX from this machine and DELETES all its data: conversations, customers, documents, accounts,
settings and every key. It cannot be undone. $kept
"
}

# ─── Taking it off ──────────────────────────────────────────────────────────

attempt() { # what it is about, command…
  local about="$1"
  shift
  "$@" || LEFT+=("$about")
}

remove_services() {
  local unit
  # Not in the list: its own installer puts it there (updater/install.sh).
  systemctl disable --now stepx-updater.service || true
  while IFS= read -r unit; do
    systemctl disable --now "$unit" || true
    # When a timer last ran, which systemd keeps for ever.
    rm -f "/var/lib/systemd/timers/stamp-$unit"
  done < <(all_made unit)
}

remove_cluster() {
  local folder name
  [ -n "$(all_made k3s)" ] || return 0
  if [ -x /usr/local/bin/k3s-uninstall.sh ]; then
    /usr/local/bin/k3s-uninstall.sh || {
      LEFT+=("Kubernetes (k3s), with the data: sudo /usr/local/bin/k3s-uninstall.sh")
      return 0
    }
  else
    # Its install broke off before it was more than a program and its other names.
    for name in kubectl crictl ctr; do
      [ "$(readlink "/usr/local/bin/$name" || true)" != k3s ] || rm -f "/usr/local/bin/$name"
    done
    rm -f /usr/local/bin/k3s /usr/local/bin/k3s-killall.sh
  fi
  while IFS= read -r folder; do rm -rf "$folder"; done < <(all_made k3s_folder)
  ip link delete stepx0 || true
  # What its own uninstaller leaves behind. The pods are gone; what systemd kept for them is empty.
  systemctl stop kubepods.slice || true
  rm -rf /etc/rancher/node
  rmdir /etc/rancher || true
  (cd /usr/libexec && rmdir -p kubernetes/kubelet-plugins/volume/exec) || true
  remove_kubectl_cache /root
  remove_kubectl_cache ""
  STAYS+=("some settings of the running kernel that Kubernetes made: they go when this machine restarts")
}

# What kubectl learned of the cluster, in the home of whoever called it. A unit of systemd has no home, so for
# the first releases that was / as well.
remove_kubectl_cache() { # home
  local cache="$1/.kube/cache"
  [ -d "$cache" ] || return 0
  rm -rf "$cache/discovery/127.0.0.1_6443"
  # In here lie the answers of every cluster: it goes where there was no other.
  ! rmdir "$cache/discovery" || rm -rf "$cache/http"
  rmdir "$cache" "$1/.kube" || true
}

is_allowed_in_ufw() { # rule, as in `allow 443/tcp`
  grep -qE "^ufw $1( |\$)" <<<"$(LC_ALL=C ufw show added)"
}

remove_firewall_rules() {
  local rule
  command -v ufw >/dev/null || return 0
  while read -r rule; do
    # shellcheck disable=SC2086 # the rule is several words
    ! is_allowed_in_ufw "$rule" || attempt "a rule of ufw: sudo ufw delete $rule" ufw delete $rule </dev/null
  done < <(all_made ufw)
}

remove_swap() {
  local file line
  while IFS= read -r file; do
    if grep -qxF "$file" <<<"$(swapon --show=NAME --noheadings)" && ! swapoff "$file"; then
      LEFT+=("the swap file $file: the machine is short of memory, so it could not be switched off")
      continue
    fi
    rm -f "$file"
    while IFS= read -r line; do
      # In a file beside it that then takes its place: without /etc/fstab the machine does not start.
      sed -i --follow-symlinks "\\|^$line\$|d" /etc/fstab
    done < <(all_made fstab)
  done < <(all_made swap)
}

put_back_kernel_settings() {
  local setting
  rm -f /etc/sysctl.d/60-stepx.conf
  while read -r setting; do sysctl -w "$setting" || true; done < <(all_made sysctl)
}

remove_files() {
  local file folder
  if was_made file /etc/apparmor.d/stepx-v2; then
    apparmor_parser -R /etc/apparmor.d/stepx-v2 || true
    rm -f /var/cache/apparmor/*/stepx-v2
  fi
  while IFS= read -r file; do rm -f "$file"; done < <(all_made file)
  # Those that were made for them, the innermost first, and only when nothing else is in there.
  while IFS= read -r folder; do
    [ -d "$folder" ] || continue
    if mountpoint -q "$folder"; then
      # Somebody has mounted a disk there since. What StepX wrote before that is out of reach, and still there.
      STAYS+=("the disk mounted at $folder. Data and keys that StepX wrote before that disk was mounted may still lie beneath it: run sudo umount $folder, then look into $folder")
    else
      rmdir --ignore-fail-on-non-empty "$folder" || true
    fi
  done < <(all_made folder | sort -r)
  systemctl daemon-reload
  # It reads its files again: ours is gone.
  systemctl kill -s HUP systemd-logind || true
}

# The model server of `stepx ai`, which others on this machine may have come to use.
remove_ollama() {
  local settings=/etc/systemd/system/ollama.service.d/stepx.conf
  if [ -n "$REMOVES_OLLAMA" ]; then
    systemctl disable --now ollama.service || true
    rm -f /etc/systemd/system/ollama.service /usr/local/bin/ollama
    rm -rf /usr/local/lib/ollama /usr/share/ollama
    userdel ollama || true
    groupdel ollama || true
  elif was_made ollama yes; then
    STAYS+=("Ollama and its models")
  elif was_made file "$settings"; then
    STAYS+=("the models that \"stepx ai\" fetched into the Ollama that was here before: ollama list")
  fi
  # As it was before StepX set it: its own settings are read again once the file is gone (restart_ollama).
  if [ -z "$REMOVES_OLLAMA" ] && was_made file "$settings"; then RESTARTS_OLLAMA=1; fi
}
restart_ollama() { [ -z "$RESTARTS_OLLAMA" ] || systemctl restart ollama.service || true; }

# A folder that is a disk of its own is emptied: the disk stays where it is mounted.
delete_folder() {
  rm -rf "$1" || [ -z "$(ls -A "$1")" ]
}

remove_older_data() {
  local folder
  while IFS= read -r folder; do
    [ -z "$folder" ] || attempt "the data of an earlier StepX: sudo rm -rf $folder" delete_folder "$folder"
  done < <(older_data)
}

remove_backups() {
  local file
  while IFS= read -r file; do
    [ -z "$file" ] || attempt "a backup: sudo rm $file" rm -f "$file"
  done < <(backup_files)
}

# The list, and then the folder this may run from. By their names: other programs may keep something in a
# folder called stepx too.
remove_install() {
  local name
  for name in answers asleep last_backup name_servers release_keys.json updater_key restore restore.new; do
    rm -rf "${CONF_DIR:?}/$name"
  done
  rm -f "$CONF_DIR"/release_keys.json.?????? "$CONF_DIR"/updater_key.?????? "$MADE_FILE"
  rmdir --ignore-fail-on-non-empty "$CONF_DIR" || true
  rm -rf /var/lib/stepx-updater "$STEPX_DIR/current" "$STEPX_DIR/current.new" "$STEPX_DIR/before"
  delete_folder "$RELEASES_DIR" || true
  # A link that somebody made to another disk goes too, unless there is something behind it.
  if [ -L "$BACKUPS_DIR" ] && [ -z "$(ls -A "$BACKUPS_DIR/")" ]; then rm -f "$BACKUPS_DIR"; fi
  rmdir --ignore-fail-on-non-empty "$RELEASES_DIR" "$BACKUPS_DIR" "$STEPX_DIR" || true
}

# ─── The end ────────────────────────────────────────────────────────────────

# By what was done and not by an exit code: after a signal there is none to trust.
ended() {
  [ -z "$FINISHED" ] || return 0
  say "Stopped half way. The last lines of $DETAILS:"
  (tail -n 12 "$DETAILS" | sed 's/^/  | /' >&"$SCREEN") 2>/dev/null || true
  say "Run the same command again: it goes on from here."
}

tell_what_is_left() {
  local text
  say "Could not be removed:"
  for text in "${LEFT[@]}"; do say "  - $text"; done
  [ -n "$KEEPS_BACKUPS" ] || say "The backups and the logs go last, so they are still there too."
  say "What was said about it is in $DETAILS. Once it is fixed, run the same command again."
}

tell_what_stays() { # the last backup, as StepX knew it
  local text other
  if [ -n "$KEEPS_BACKUPS" ]; then
    if [ -n "$(newest_backup)" ]; then
      STAYS+=("the backups in $BACKUPS_DIR, with every key in them")
    elif [ -n "$(backup_files)" ]; then
      STAYS+=("the files in $BACKUPS_DIR, with data of StepX in them")
    fi
    other="$(older_data | paste -sd, - | sed 's/,/, /g')"
    [ -z "$other" ] || STAYS+=("the data and the keys of the StepX that was here before this one, in $other")
    [ -z "$(logs)" ] || STAYS+=("the logs: $(logs | paste -sd' ' -)")
  elif [ -n "$(find -H "$BACKUPS_DIR" -mindepth 1 -name lost+found -prune -o -print -quit 2>/dev/null)" ]; then
    STAYS+=("files in $BACKUPS_DIR that StepX did not write")
  fi
  # Wherever somebody had it written to (`stepx backup <folder>`).
  if [ -f "$1" ] && [ "${1%/*}" != "$BACKUPS_DIR" ]; then
    STAYS+=("a backup in another place, with all data and every key: $1")
  fi
  # As the guide has it for a backup every night.
  if grep -q '^[^#]*bin/stepx ' <<<"$(crontab -l 2>/dev/null)"; then
    STAYS+=("the line in root's crontab that runs stepx: sudo crontab -e")
  fi
  [ ! -d "$CONF_DIR" ] || STAYS+=("files in $CONF_DIR that StepX did not write")
  # The backups in it are spoken of above, and the releases are gone even where their folder is a disk.
  [ -z "$(find -H "$STEPX_DIR" -mindepth 1 -maxdepth 1 ! -path "$RELEASES_DIR" ! -path "$BACKUPS_DIR" ! -name lost+found -print -quit 2>/dev/null)" ] ||
    STAYS+=("files in $STEPX_DIR that StepX did not write")
  STAYS+=("packages of the system that the installer may have added, such as curl and openssl: other programs may use them by now")
  STAYS+=("what the logs of the system itself say of StepX, until the system drops them")
  say ""
  say "Still on this machine:"
  for text in "${STAYS[@]}"; do say "  - $text"; done
}

main() {
  local last_backup
  REMOVES_OLLAMA=""
  RESTARTS_OLLAMA=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --keep-backups) KEEPS_BACKUPS=1 ;;
      -h | --help)
        usage
        exit 0
        ;;
      *) die "There is no option $1. See: bash uninstall.sh --help" ;;
    esac
    shift
  done
  case "$(uname -s)" in
    Linux) ;;
    Darwin) die "This removes StepX from Linux. On a Mac run: stepx uninstall" ;;
    *) die "This removes StepX from Linux." ;;
  esac
  [ ! -f /etc/stepx_box ] || die "This is the box of StepX on another computer, which removes it from outside: stepx uninstall"
  [ "$(id -u)" = 0 ] || die "Run this as root: put sudo in front of the command."
  refuse_other_cluster
  if ! is_installed; then
    [ -z "$KEEPS_BACKUPS" ] && [ -n "$(backup_files)$(older_data)$(logs)" ] || die "There is no StepX on this machine."
  fi
  take_turn

  if [ -n "$KEEPS_BACKUPS" ]; then
    ask_about_stepx
    if was_made ollama yes && ask_yes "Remove Ollama and its models too, which \"stepx ai\" installed?"; then REMOVES_OLLAMA=1; fi
  else
    ask_about_everything
    ! was_made ollama yes || REMOVES_OLLAMA=1
  fi

  # From here on it goes to its end, also when the connection to this machine is lost.
  trap '' HUP
  DETAILS="$(mktemp)"
  exec 3>&1 >>"$DETAILS" 2>&1
  SCREEN=3
  trap ended EXIT
  last_backup="$(cat "$CONF_DIR/last_backup" 2>/dev/null || true)"

  say ""
  say "Removing StepX. This takes a minute or two…"
  remove_ollama
  remove_services
  remove_cluster
  [ -n "$KEEPS_BACKUPS" ] || remove_older_data
  remove_firewall_rules
  remove_swap
  put_back_kernel_settings
  remove_files
  restart_ollama
  if [ "${#LEFT[@]}" = 0 ] && [ -z "$KEEPS_BACKUPS" ]; then
    # Last of the data: until here there was a way back.
    remove_backups
    rm -f "${LOGS[@]}"
  fi
  if [ "${#LEFT[@]}" -gt 0 ]; then
    FINISHED=1
    tell_what_is_left
    exit 1
  fi
  remove_install
  FINISHED=1

  say ""
  if [ -n "$KEEPS_BACKUPS" ]; then
    say "StepX was removed from this machine."
  else
    say "StepX is gone from this machine, with all its data, every key, the backups and the logs."
  fi
  tell_what_stays "$last_backup"
  if [ -z "$KEEPS_BACKUPS" ]; then
    say ""
    say "The licence key is still tied to the StepX that was here. To use it again, ask StepX to free it first."
  fi
  rm -rf "$DETAILS" /run/stepx.lock /run/stepx_update_reason /run/stepx_update_waiting /run/stepx_kubectl
}

# The last line: a download of this file that broke off runs nothing.
main "$@"
