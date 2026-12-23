#!/usr/bin/env bash
# Installs StepX on this machine: Ubuntu 22.04, 24.04, 26.04 or Debian 12, 13, amd64 or arm64.
#
#   sudo bash install.sh              installs, or goes on with an install that broke off
#   sudo bash install.sh --check      only looks whether this machine will do; changes nothing
#
#   --kit <file>       the kit, when it does not lie beside this file
#   --own-web-server   another program of this machine keeps the ports 80 and 443: StepX gets another
#                      port, or that program passes on to it (install_guide.html)
#
# For a Mac there is install_mac.sh. It makes a small Linux in a container of Docker, the box, and runs this
# in there.
#
# The kit is stepx-<release>-<amd64|arm64>.tar. It is taken from beside this file or, where KIT_URL has
# an address, fetched from there. With a newer kit on a machine that has StepX already, the new release
# is put in place of the old one and the data stays (setup.sh beside the release's own files).
set -euo pipefail

# The kits this file goes with. The release command fills these lines in (scripts/onprem_release). As
# they stand here nothing is known of a kit, and whoever runs this is told so and asked.
# shellcheck disable=SC2034 # read by the name of the CPU (check_kit)
KIT_SHA256_AMD64="0151102a0d01b746ca0bc5c636a6eaf19fb7d73a5498fbc65d7c198cc7734934"
# shellcheck disable=SC2034
KIT_SHA256_ARM64="077a1c5fcd5e2ce7b1613d244d7bc33af4426048984a527f32c3d29f5edd8b36"
# The folder the kits can be fetched from, https://…/, and their release: they lie there by their names.
KIT_URL="https://github.com/nvtuehcmus/stepx-onprem-installer/releases/latest/download/"
KIT_TAG="20261223-1810"

CONF_DIR=/etc/stepx
RELEASES_DIR=/opt/stepx/releases
CURRENT_LINK=/opt/stepx/current
UPDATER=/usr/local/lib/stepx-updater/stepx_updater.py
BOX_FILE=/etc/stepx_box # the first program of the box makes it (box/box_init.sh)
# Tests have a /proc and a /sys of their own.
ROOT="${STEPX_TEST_ROOT:-}"

# What the machine has to have, and what is better.
CORES_NEEDED=2 CORES_ADVISED=4
MEMORY_NEEDED=7 MEMORY_ADVISED=15 # GiB as Linux counts it: a machine of 8 GB says 7.6
DISK_NEEDED=25 DISK_ADVISED=80    # GB free
USABLE_NEEDED=15                  # GB of them above the 15 % that stay free
SYSTEM_NEEDED=10                  # GB on the system's own disk, where the data has another

PATH="$PATH:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export PATH

KIT=""
CHECK_ONLY=""
OWN_WEB_SERVER=""
PROBLEMS=()
NOTES=()

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}
problem() { PROBLEMS+=("$*"); }
note() { NOTES+=("$*"); }

ask_yes() { # question; without a terminal the answer is no
  local said=""
  { printf '%s [y/n] ' "$1" >/dev/tty && read -r said </dev/tty; } 2>/dev/null || return 1
  case "$said" in y | Y | yes | Yes | YES) ;; *) return 1 ;; esac
}

read_arguments() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --check) CHECK_ONLY=1 ;;
      --own-web-server) OWN_WEB_SERVER=1 ;;
      --kit)
        [ -n "${2:-}" ] || die "--kit needs the name of the kit after it."
        KIT="$2"
        shift
        ;;
      *) die "There is no option $1. The options are: --check, --kit <file>, --own-web-server." ;;
    esac
    shift
  done
}

# ─── The machine ────────────────────────────────────────────────────────────
# Every reason against it is found before anything changes, and all are told at once.

check_system() {
  local id version name
  # shellcheck source=/dev/null
  read -r id version name < <(. /etc/os-release && echo "$ID ${VERSION_ID:-0} ${PRETTY_NAME:-$ID}")
  SYSTEM="$name"
  case "$id $version" in
    "ubuntu 22.04" | "ubuntu 24.04" | "ubuntu 26.04" | "debian 12" | "debian 13") ;;
    *) problem "The system is $name. StepX runs on Ubuntu 22.04, 24.04, 26.04 and Debian 12, 13." ;;
  esac
  if [ ! -d /run/systemd/system ]; then
    problem "This machine does not run systemd. StepX needs a whole server or virtual machine."
  elif [ ! -f "$BOX_FILE" ] && systemd-detect-virt --container --quiet 2>/dev/null; then
    problem "This is a container or WSL ($(systemd-detect-virt --container 2>/dev/null || true)). StepX needs a whole server or virtual machine."
  fi
  if ! grep -qsw memory "$ROOT/sys/fs/cgroup/cgroup.controllers"; then
    problem "The Linux kernel has cgroup v2 switched off for memory (/sys/fs/cgroup/cgroup.controllers does not name memory), so Kubernetes cannot run."
  fi
}

# MongoDB's own rule for each kind of processor.
check_processor() {
  local cores
  case "$(uname -m)" in
    x86_64)
      CPU=amd64
      grep -qw avx "$ROOT/proc/cpuinfo" ||
        problem "The processor has no AVX, which MongoDB needs. If this is a virtual machine (Proxmox, Hyper-V, VMware), give it the CPU type of the real machine (host)."
      ;;
    aarch64 | arm64)
      CPU=arm64
      grep -qE '^Features.* (fphp|dcpop|sha3|sm3|sm4|asimddp|sha512|sve)( |$)' "$ROOT/proc/cpuinfo" ||
        problem "This ARM processor is older than ARMv8.2-A, which MongoDB needs."
      ;;
    *)
      CPU=""
      problem "The processor is $(uname -m). StepX is available for amd64 (Intel, AMD) and arm64."
      ;;
  esac
  cores="$(nproc)"
  if [ "$cores" -lt "$CORES_NEEDED" ]; then
    problem "CPU cores: $cores. StepX needs at least $CORES_NEEDED, and $CORES_ADVISED are advised."
  elif [ "$cores" -lt "$CORES_ADVISED" ]; then
    note "CPU cores: $cores. $CORES_ADVISED are advised."
  fi
}

check_memory() {
  local kib gib
  kib="$(awk '/^MemTotal:/ { print $2 }' "$ROOT/proc/meminfo")"
  gib=$((kib / 1048576))
  MEMORY="$(((kib + 524288) / 1048576)) GB"
  if [ "$gib" -lt "$MEMORY_NEEDED" ]; then
    problem "RAM: $MEMORY. StepX needs at least 8 GB, and 16 GB is advised."
  # How much of its memory a computer gives to Docker is looked at out there.
  elif [ "$gib" -lt "$MEMORY_ADVISED" ] && [ ! -f "$BOX_FILE" ]; then
    note "RAM: $MEMORY. 16 GB is advised."
  fi
}

gigabytes_of_disk() { df -Pk "$1" | awk 'NR == 2 { print int($2 / 1048576), int($4 / 1048576) }'; } # folder: all, free

# The data goes to /var/lib/rancher, and a disk of its own may be mounted there. The files are taken in no more
# once less than 15 % of its disk is free (k8s/components/seaweedfs), so that much of it does not count.
check_disk() {
  local folder total free usable system older own=""
  for folder in /var/lib/rancher/k3s /var/lib/rancher /var/lib; do [ ! -d "$folder" ] || break; done
  read -r total free < <(gigabytes_of_disk "$folder")
  usable=$((free - total * 15 / 100))
  DISK="$free GB"
  if [ "$(stat -Lc %d "$folder")" = "$(stat -Lc %d /var/lib)" ]; then
    own=" To keep the data on a disk of its own, mount that disk at /var/lib/rancher before the install."
  else
    read -r _ system < <(gigabytes_of_disk /var/lib)
    [ "$system" -ge "$SYSTEM_NEEDED" ] ||
      problem "The disk of the system has $system GB free. The data has a disk of its own, but this one still needs at least $SYSTEM_NEEDED GB."
  fi
  [ ! -f "$BOX_FILE" ] || own=" Docker gets more disk in its settings, Resources."
  older="$(compgen -G "/var/lib/rancher/*/storage/pvc-*_stepx-v2_*" | sed -n '1s|/storage/pvc-.*||p' || true)"
  [ -z "$older" ] ||
    own=" $older on this machine holds the data of a StepX that was installed before: DO NOT DELETE IT. If you need the room, move it to another disk."
  if [ "$free" -lt "$DISK_NEEDED" ]; then
    problem "The disk of $folder has $free GB free. StepX needs at least $DISK_NEEDED GB, and $DISK_ADVISED GB is advised.$own"
  elif [ "$usable" -lt "$USABLE_NEEDED" ]; then
    problem "The disk of $folder has $free of $total GB free. StepX takes no more files once less than 15% is free, so only $((usable > 0 ? usable : 0)) GB can be used: make room before the install.$own"
  elif [ "$free" -lt "$DISK_ADVISED" ]; then
    note "The disk of $folder has $free GB free. $DISK_ADVISED GB is advised for the data of many years.$own"
  fi
}

check_kubernetes() {
  local found
  for found in k3s kubelet microk8s k0s; do
    if command -v "$found" >/dev/null; then
      problem "This machine already has a Kubernetes ($found). StepX brings its own: use another machine, or a virtual one."
      return
    fi
  done
  # The system was installed anew, and the data of the StepX before it is still on its own disk.
  if compgen -G "/var/lib/rancher/k3s/storage/pvc-*_stepx-v2_*" >/dev/null; then
    problem "/var/lib/rancher/k3s holds the data of a StepX that was installed before: DO NOT DELETE IT. If you have a backup file: rename that folder, install again, then restore (guide, section 6). If you have none, contact StepX before you do anything."
    return
  fi
  # Only where files are: what an uninstaller leaves behind is empty, and so is a disk that was just mounted.
  for found in /etc/rancher/k3s /var/lib/rancher/k3s /var/lib/rancher/rke2 /etc/kubernetes /var/lib/kubelet; do
    if [ -n "$(find -H "$found" -name lost+found -prune -o ! -type d -print -quit 2>/dev/null)" ]; then
      problem "The folder $found of another Kubernetes is still here. StepX brings its own: use another machine, or remove the old one completely and run this again."
      return
    fi
  done
}

# 10.41 is the cluster's own address, 10.42 its pods', 10.43 its services'.
check_addresses() {
  local to second bits first last
  while read -r to _; do
    [[ "$to" =~ ^10\.([0-9]+)\.[0-9]+\.[0-9]+(/([0-9]+))?$ ]] || continue
    second="${BASH_REMATCH[1]}" bits="${BASH_REMATCH[3]:-32}"
    if [ "$bits" -ge 16 ]; then
      if [ "$second" -ge 41 ] && [ "$second" -le 43 ]; then
        problem "The network of this machine uses the addresses $to. StepX keeps 10.41.x.x, 10.42.x.x and 10.43.x.x for itself, so the machine has to be in another network."
      fi
    elif [ "$bits" -ge 8 ]; then
      first=$((second >> (16 - bits) << (16 - bits))) last=$((first + (1 << (16 - bits)) - 1))
      if [ "$first" -le 43 ] && [ "$last" -ge 41 ]; then
        note "The office network uses the whole range $to: this machine will not reach computers at 10.41.x.x, 10.42.x.x and 10.43.x.x."
      fi
    fi
  done < <(ip -4 route)
}

check_ports() {
  local port holder listening
  # Its name comes with -p, for root.
  listening="$(ss -Hltnp | awk '{
    port = $4; sub(/.*:/, "", port)
    name = $0
    if (sub(/.*users:\(\("/, "", name)) sub(/".*/, "", name); else name = "?"
    print port, name
  }')"
  for port in 80 443 8780 8781 6443 10250; do
    holder="$(awk -v port="$port" '$1 == port { print $2; exit }' <<<"$listening")"
    [ -n "$holder" ] || continue
    [ "$holder" != "?" ] || holder="another program"
    case "$port" in
      80 | 443)
        if [ -n "$OWN_WEB_SERVER" ]; then
          note "Port $port is held by $holder: StepX will use another port, or stand behind that program."
        else
          problem "Port $port is held by $holder. Stop it, or run this again with --own-web-server, and StepX uses another port."
        fi
        ;;
      *) problem "Port $port is held by $holder. StepX needs this port on the machine: stop that program." ;;
    esac
  done
}

ANSWERED_AT="" # seconds since 1970, by the clock of whoever answered
# How one address answers: "yes", "certificate" (somebody in between answers in its place), or "no".
ask_address() { # address
  local head
  if head="$(curl -sS -o /dev/null -D - --noproxy '*' --connect-timeout 8 --max-time 15 "$1" 2>/dev/null)"; then
    REACHED=yes
  elif head="$(curl -sSk -o /dev/null -D - --noproxy '*' --connect-timeout 8 --max-time 15 "$1" 2>/dev/null)"; then
    REACHED=certificate
  else
    REACHED=no
    return 0
  fi
  if [ -z "$ANSWERED_AT" ]; then
    head="$(awk 'tolower($1) == "date:" && !found++ { sub(/^[^:]*: */, ""); sub(/\r$/, ""); print }' <<<"$head")"
    [ -z "$head" ] || ANSWERED_AT="$(date -d "$head" +%s 2>/dev/null || true)"
  fi
}

# The machine fetches Kubernetes and the stores itself, straight from who makes them. The large files of both
# come from hosts of their own, the last two.
check_way_out() {
  local address closed=() replaced=()
  command -v curl >/dev/null || {
    note "This machine has no curl yet, so its way to the internet could not be tried."
    return 0
  }
  for address in https://raw.githubusercontent.com https://github.com https://registry-1.docker.io/v2/ https://auth.docker.io/token \
    https://release-assets.githubusercontent.com https://production.cloudfront.docker.com; do
    ask_address "$address"
    address="${address#https://}"
    case "$REACHED" in
      no) closed+=("${address%%/*}") ;;
      certificate) replaced+=("${address%%/*}") ;;
    esac
  done
  if [ "${#closed[@]}" -gt 0 ]; then
    problem "This machine cannot reach these addresses over HTTPS (port 443): ${closed[*]}. Open them in the firewall of the network. StepX does not work through a company proxy."
  fi
  CERTIFICATES_REPLACED="${replaced[*]}"
}

check_clock() {
  local now made apart mend="Set it with: sudo timedatectl set-ntp true"
  [ ! -f "$BOX_FILE" ] || mend="Set the clock of the computer itself, then restart Docker"
  now="$(date +%s)"
  if [ -n "$ANSWERED_AT" ]; then
    apart=$((now - ANSWERED_AT))
    if [ "${apart#-}" -gt 300 ]; then
      problem "The clock of this machine is $((${apart#-} / 60)) minutes off (it says $(date '+%Y-%m-%d %H:%M %Z')). $mend"
      # A wrong clock takes every certificate for a wrong one: that is no other reason.
      return 0
    fi
  elif [[ "$TAG" =~ ^([0-9]{4})([0-9]{2})([0-9]{2})- ]]; then
    made="$(date -d "${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-${BASH_REMATCH[3]}" +%s)"
    if [ "$now" -lt $((made - 86400)) ]; then
      problem "The clock of this machine says $(date '+%Y-%m-%d %H:%M %Z'), which is before the day this kit was made. $mend"
    fi
  fi
  [ -z "$CERTIFICATES_REPLACED" ] ||
    problem "This network intercepts the HTTPS traffic to $CERTIFICATES_REPLACED (the certificate is not theirs). Let this machine reach the internet directly, not through that filter."
}

check_firewall() {
  if systemctl is-active --quiet firewalld 2>/dev/null; then
    note "This machine uses firewalld, and StepX adds its rules to ufw only. Open the ports 80 and 443 yourself, and let the ranges 10.42.0.0/16 and 10.43.0.0/16 through."
  fi
}

check_machine() {
  SYSTEM="" CPU="" MEMORY="" DISK="" CERTIFICATES_REPLACED=""
  check_system
  check_processor
  check_memory
  # The rest is StepX's own once it is here: an upgrade, or an install that broke off.
  if [ ! -e "$CONF_DIR/made" ]; then
    check_disk
    check_kubernetes
    if command -v ip >/dev/null && command -v ss >/dev/null; then
      check_addresses
      check_ports
    else
      note "This machine has no iproute2 yet, so its network and the ports in use could not be looked at."
    fi
    check_way_out
    check_firewall
    check_clock
  fi
}

tell_machine() {
  local text
  if [ "${#PROBLEMS[@]}" -gt 0 ]; then
    echo "StepX cannot be installed on this machine yet:"
    for text in "${PROBLEMS[@]}"; do echo "  - $text"; done
    [ "${#NOTES[@]}" = 0 ] || echo "Also:"
  else
    echo "StepX can be installed on this machine: $SYSTEM, $CPU, $(nproc) cores, $MEMORY RAM${DISK:+, $DISK of disk free}."
  fi
  for text in "${NOTES[@]}"; do echo "  - Note: $text"; done
  [ "${#PROBLEMS[@]}" = 0 ] || {
    echo "Nothing on this machine was changed."
    exit 1
  }
}

# ─── The kit ────────────────────────────────────────────────────────────────

# The newest that lies there: names begin with the day of the release.
beside() { # folder
  local file newest="" tag="${KIT_TAG:-*}"
  # shellcheck disable=SC2231 # the * is meant
  for file in "$1"/stepx-$tag-"$CPU".tar; do
    [ ! -f "$file" ] || newest="$file"
  done
  echo "$newest"
}

# A kit that was handed into the box has only its name outside.
kit_name() { if [ -f "$BOX_FILE" ]; then basename "$KIT"; else echo "$KIT"; fi; }

find_kit() {
  local folder installer="install.sh"
  [ ! -f "$BOX_FILE" ] || installer="install_mac.sh"
  [ -n "$CPU" ] || return 0
  if [ -n "$KIT" ]; then
    [ -f "$KIT" ] || problem "There is no file $KIT."
  else
    # Piped into bash there is no file to lie beside: then it is the folder one is in.
    folder="$(dirname "${BASH_SOURCE[0]:-./here}")"
    KIT="$(beside "$folder")"
    if [ -z "$KIT" ] && { [ -z "$KIT_URL" ] || [ -z "$KIT_TAG" ]; }; then
      problem "There is no kit stepx-…-$CPU.tar beside $installer. Copy it into the same folder, or say where it is: --kit <file>."
      return 0
    fi
  fi
  TAG="$KIT_TAG"
  if [[ "${KIT##*/}" =~ ([0-9]{8}-[0-9]{4}) ]]; then TAG="${BASH_REMATCH[1]}"; fi
}

fetch_kit() {
  local name="stepx-$KIT_TAG-$CPU.tar"
  KIT="$RELEASES_DIR/$name"
  if [ ! -f "$KIT" ]; then
    echo "Downloading $name…"
    install -d -m 755 "$RELEASES_DIR"
    # A download that broke off goes on where it was.
    curl -fL --retry 5 --noproxy '*' --proto '=https' --proto-redir '=https' -C - -o "$KIT.part" "${KIT_URL%/}/$name" ||
      die "The kit could not be downloaded from ${KIT_URL%/}/$name. Run this command again: it goes on where it stopped."
    mv "$KIT.part" "$KIT"
  fi
  FETCHED=1
}

check_kit() {
  local wanted=KIT_SHA256_${CPU^^} has
  wanted="${!wanted}"
  if [ -z "$wanted" ]; then
    # On a machine that has StepX the signature of the release says whose it is (place_kit).
    [ -z "$IS_INSTALLED" ] || return 0
    echo "This install.sh does not know the SHA-256 of the kit, so it was NOT checked whether the kit is StepX's."
    ask_yes "Did you get this kit from StepX directly, and do you want to install it?" || {
      echo "Nothing was changed."
      exit 1
    }
    return 0
  fi
  echo "Checking the kit $(basename "$KIT")…"
  has="$(sha256sum "$KIT" | cut -d' ' -f1)"
  [ "$has" = "$wanted" ] || {
    [ -z "${FETCHED:-}" ] || rm -f "$KIT"
    die "This is not the right kit: the SHA-256 of $(kit_name) is $has, and it should be $wanted. The download is broken, or the file is not StepX's: download it again. Nothing was changed."
  }
}

# The part of the manifest that says what is in the release: JSON, before the signature.
read_manifest() {
  local text
  text="$(tar -xOf "$KIT" manifest 2>/dev/null | cut -d. -f1 | tr -d '\r\n' | tr '_-' '/+')"
  while [ $((${#text} % 4)) -ne 0 ]; do text+="="; done
  base64 -d <<<"$text" 2>/dev/null || true
}
listed_sha256() { # manifest, file
  tr '{' '\n' <<<"$1" | grep -F "\"name\":\"$2\"" | sed -n 's/.*"sha256":"\([0-9a-f]\{64\}\)".*/\1/p'
}

# The files of the release under its own name, whole or not at all.
place_kit() {
  local manifest name part image="image-$CPU.tar.gz"
  if [ -n "$IS_INSTALLED" ]; then
    # It takes a release only from the keys this machine got with its first install.
    TAG="$(python3 -I "$UPDATER" --place "$KIT" | tee /dev/stderr | tail -n 1)" || exit 1
    return 0
  fi

  # Root's alone, as take_turn of the release has it (lib/common.sh).
  (umask 077 && : >>/run/stepx.lock)
  chmod 600 /run/stepx.lock
  exec 9>/run/stepx.lock
  flock -n 9 || die "Another StepX command is running on this machine. Wait until it is done, then run this again."
  export STEPX_TURN=taken

  manifest="$(read_manifest)"
  TAG="$(sed -n 's/.*"tag":"\([0-9]\{8\}-[0-9]\{4\}\)".*/\1/p' <<<"$manifest")"
  [ -n "$TAG" ] || die "$(kit_name) is no kit of StepX. Nothing was changed."
  tar -tf "$KIT" "$image" >/dev/null 2>&1 || die "$(kit_name) is not for the CPU of this machine ($CPU). Nothing was changed."
  echo "Unpacking StepX $TAG…"
  part="$RELEASES_DIR/$TAG.part"
  rm -rf "$part"
  install -d -m 755 "$RELEASES_DIR" "$part"
  tar -xf "$KIT" -C "$part" --no-same-owner manifest release_keys.json installer.tar.gz "$image" ||
    die "$(kit_name) could not be unpacked into $RELEASES_DIR. Look at the free space: df -h /opt"
  for name in installer.tar.gz "$image"; do
    [ "$(sha256sum "$part/$name" | cut -d' ' -f1)" = "$(listed_sha256 "$manifest" "$name")" ] ||
      die "The file $name in the kit is broken. Download the kit again."
  done
  # tar takes no name that leads out of the folder.
  tar -xzf "$part/installer.tar.gz" -C "$part" --no-same-owner installer
  [ -f "$part/installer/iac/onprem/setup.sh" ] || die "The kit lacks some of its files. Download it again."
  rm "$part/installer.tar.gz"
  sync
  rm -rf "${RELEASES_DIR:?}/$TAG"
  mv -T "$part" "$RELEASES_DIR/$TAG"
}

main() {
  local options=()
  read_arguments "$@"
  case "$(uname -s)" in
    Linux) ;;
    Darwin) die "This installs StepX on Linux. On a Mac run: bash install_mac.sh" ;;
    *) die "This installs StepX on Linux (Ubuntu, Debian)." ;;
  esac
  [ "$(id -u)" = 0 ] || die "Run this as root: sudo bash install.sh"
  TAG="$KIT_TAG"
  IS_INSTALLED=""
  if [ -L "$CURRENT_LINK" ] && [ -f "$UPDATER" ] && [ -f "$CONF_DIR/release_keys.json" ]; then IS_INSTALLED=1; fi

  # The kit first: its name says how old the release is, and the clock is held against that.
  case "$(uname -m)" in x86_64) CPU=amd64 ;; aarch64 | arm64) CPU=arm64 ;; *) CPU="" ;; esac
  [ -n "$CHECK_ONLY" ] || find_kit
  check_machine
  tell_machine
  [ -z "$CHECK_ONLY" ] || exit 0

  [ -n "$KIT" ] || fetch_kit
  check_kit
  place_kit
  [ -z "${FETCHED:-}" ] || rm -f "$KIT"
  [ -z "$OWN_WEB_SERVER" ] || options+=(--own-web-server)
  exec bash "$RELEASES_DIR/$TAG/installer/iac/onprem/setup.sh" "${options[@]}"
}

# The last line: a download of this file that broke off runs nothing.
main "$@"
