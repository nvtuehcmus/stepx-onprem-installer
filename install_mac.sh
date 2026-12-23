#!/bin/bash
# Installs StepX on a Mac with an Apple chip, in Docker:
#
#   bash install_mac.sh              installs, or goes on with an install that broke off. A newer one of these
#                                    files brings the StepX there is to its release; the data stays
#   bash install_mac.sh --check      only looks whether this Mac will do; changes nothing
#
#   --kit <file>           the kit, when it does not lie beside this file
#   --own-web-server       another program of this Mac keeps the ports 80 and 443: StepX gets another port, or
#                          that program passes on to it (install_guide.html)
#   --backups <folder>     where the folder "StepX backups" goes, in place of your home folder
#   --command-in <folder>  where the command stepx goes, in place of /usr/local/bin
#
# StepX runs on Linux. So this puts a small one into a container of Docker, the box, and in there StepX is
# installed as on Ubuntu (install.sh). The box is stepx-box-<release>-arm64.tar.gz: it is taken from beside
# this file or, where BOX_URL has an address, fetched from there. In it are the install.sh of that release
# and the command stepx for this Mac, which goes on where this ends (`stepx install`, mac/stepx).
#
# macOS has bash 3.2: no ${x^^}, no mapfile, and ${a[@]+"${a[@]}"} for a list that may be empty.
set -euo pipefail

# The box this file goes with. The release command fills these lines in (scripts/onprem_release). As they
# stand here nothing is known of a box, and whoever runs this is told so and asked.
BOX_SHA256="316968fd8aaf5065e0acfd112c44a04792835f4d13e4faa1b5e94dc4be91be30"
# The folder it can be fetched from, https://…/, and its release: it lies there by its name.
BOX_URL="https://github.com/nvtuehcmus/stepx-onprem-installer/releases/latest/download/"
BOX_TAG="20261223-1810"

FOLDER="$HOME/Library/Application Support/StepX"
SETTINGS="$FOLDER/settings"
# What StepX has in Docker, and how it is known there (mac/stepx).
CONTAINER=stepx
VOLUME=stepx
LABEL=vn.stepx.box
IMAGE_NAME=stepx-box

# What this Mac has to have, and what is better.
MAC_MEMORY_NEEDED=12                # GB: Docker needs 8 of them for StepX
MEMORY_NEEDED=7                     # GiB as Docker counts it: one that is given 8 GB says 7.6
CORES_NEEDED=2 CORES_ADVISED=4      # for Docker
DISK_NEEDED=25 DISK_ADVISED=80      # GB free

PATH="$PATH:/usr/local/bin:/opt/homebrew/bin:$HOME/.docker/bin:$HOME/.rd/bin:$HOME/.orbstack/bin"
PATH="$PATH:/Applications/Docker.app/Contents/Resources/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export PATH

KIT=""
CHECK_ONLY=""
OWN_WEB_SERVER=""
BACKUPS=""
COMMAND=""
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

# Of a StepX that is here already.
setting_of() { [ ! -f "$SETTINGS" ] || sed -n "s/^$1=//p" "$SETTINGS"; }

read_arguments() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --check) CHECK_ONLY=1 ;;
      --own-web-server) OWN_WEB_SERVER=true ;;
      --kit | --backups | --command-in)
        [ -n "${2:-}" ] || die "$1 needs a name after it."
        case "$1" in
          --kit)
            [ -f "$2" ] || die "There is no file $2."
            KIT="$2"
            ;;
          --backups)
            [ -d "$2" ] || die "There is no folder $2."
            BACKUPS="$(cd "$2" && pwd -P)" BACKUPS="${BACKUPS%/}/StepX backups"
            ;;
          --command-in)
            [ -d "$2" ] || die "There is no folder $2."
            COMMAND="$(cd "$2" && pwd -P)/stepx"
            ;;
        esac
        shift
        ;;
      *) die "There is no option $1. The options are: --check, --kit <file>, --own-web-server, --backups <folder>, --command-in <folder>." ;;
    esac
    shift
  done
  [ -n "$BACKUPS" ] || BACKUPS="$(setting_of BACKUPS)"
  BACKUPS="${BACKUPS:-$HOME/StepX backups}"
  [ -n "$COMMAND" ] || COMMAND="$(setting_of COMMAND)"
  COMMAND="${COMMAND:-/usr/local/bin/stepx}"
  # Docker takes it for the end of the name.
  case "$BACKUPS" in *:*) die "The folder $BACKUPS has a colon in its name, which Docker does not take. Choose another one: --backups <folder>." ;; esac
}

# ─── This Mac ───────────────────────────────────────────────────────────────
# Every reason against it is found before anything changes, and all are told at once.

check_mac() {
  local memory
  SYSTEM="macOS $(sw_vers -productVersion)" CHIP="$(sysctl -n machdep.cpu.brand_string)"
  # A terminal that runs for Intel (Rosetta) says so of the whole Mac to whoever asks uname.
  [ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" = 1 ] ||
    problem "This Mac has an Intel chip ($CHIP). StepX is available for Macs with an Apple chip, M1 or newer."
  memory=$(($(sysctl -n hw.memsize) / 1073741824))
  [ "$memory" -ge "$MAC_MEMORY_NEEDED" ] ||
    problem "This Mac has $memory GB of RAM. StepX needs a Mac with 16 GB: 8 GB are for Docker alone."
}

check_disk() {
  local free
  free="$(df -Pk "$HOME" | awk 'NR == 2 { print int($4 / 1048576) }')"
  DISK="$free GB"
  if [ "$free" -lt "$DISK_NEEDED" ]; then
    problem "The disk of this Mac has $free GB free. StepX needs at least $DISK_NEEDED GB, and $DISK_ADVISED GB is advised."
  elif [ "$free" -lt "$DISK_ADVISED" ]; then
    note "The disk of this Mac has $free GB free. $DISK_ADVISED GB is advised for the data of many years."
  fi
}

# Where Docker listens: the one that has StepX already, else the one this terminal works with.
find_docker() {
  local host
  if ! command -v docker >/dev/null; then
    problem "Docker is not on this Mac, and StepX runs in it. Install one of these two, open it, wait until it runs, then run this again:
      Docker Desktop   https://docs.docker.com/desktop/setup/install/mac-install/
                       It costs money for government offices, and for companies with 250 people or more, or with
                       more than 10 million USD a year.
      Rancher Desktop  https://rancherdesktop.io
                       It is free. In its Preferences choose the container engine dockerd (moby), and switch
                       Kubernetes off: StepX brings its own."
    return 1
  fi
  host="$(setting_of DOCKER)"
  [ -n "$host" ] || host="$(docker context inspect -f '{{.Endpoints.docker.Host}}' 2>/dev/null || true)"
  # Another Docker may put its own there one day.
  if [ "$host" = unix:///var/run/docker.sock ] && [ -L /var/run/docker.sock ]; then
    host="unix://$(readlink /var/run/docker.sock)"
  fi
  case "$host" in
    */.docker/*) ENGINE="Docker Desktop" ;;
    */.rd/*) ENGINE="Rancher Desktop" ;;
    */.orbstack/*) ENGINE="OrbStack" ;;
    unix://*) ENGINE="Docker" ;;
    *)
      problem "The command docker works with a Docker on another machine here (${host:-it does not say where}). StepX has to be in one on this Mac: set it back (unset DOCKER_HOST, or docker context use <name>), then run this again."
      return 1
      ;;
  esac
  unset DOCKER_CONTEXT DOCKER_TLS_VERIFY DOCKER_CERT_PATH
  export DOCKER_HOST="$host"
  docker version -f '{{.Server.Version}}' >/dev/null 2>&1 || {
    problem "$ENGINE does not run. Open it, wait until it says that it runs, then run this again.$([ "$ENGINE" != "Rancher Desktop" ] || echo " If it runs: choose the container engine dockerd (moby) in its Preferences.")"
    return 1
  }
}

check_docker() {
  local cpu memory cores cgroup
  read -r cpu memory cores cgroup < <(docker info -f '{{.Architecture}} {{.MemTotal}} {{.NCPU}} {{.CgroupVersion}}')
  MEMORY="$(((memory + 536870912) / 1073741824)) GB" CORES="$cores"
  case "$cpu" in
    aarch64 | arm64) ;;
    *) problem "$ENGINE runs for the CPU $cpu, and StepX needs the one of this Mac (arm64)." ;;
  esac
  [ "$((memory / 1073741824))" -ge "$MEMORY_NEEDED" ] ||
    problem "$ENGINE may use $MEMORY of RAM. StepX needs 8 GB: raise it in the settings of $ENGINE, Resources, Memory (Rancher Desktop: Preferences, Virtual Machine, Hardware)."
  if [ "$cores" -lt "$CORES_NEEDED" ]; then
    problem "$ENGINE may use $cores CPU core. StepX needs at least $CORES_NEEDED, and $CORES_ADVISED are advised: raise it in the settings of $ENGINE."
  elif [ "$cores" -lt "$CORES_ADVISED" ]; then
    note "$ENGINE may use $cores CPU cores. $CORES_ADVISED are advised."
  fi
  [ "$cgroup" = 2 ] || problem "This version of $ENGINE is too old for StepX (cgroup v$cgroup). Update it."
}

# What has these names already is StepX's own, or somebody else's.
is_ours() { grep -q "\"$LABEL\"" <<<"$1"; } # labels, in JSON
check_names() {
  local labels
  if labels="$(docker container inspect -f '{{json .Config.Labels}}' "$CONTAINER" 2>/dev/null)"; then
    if is_ours "$labels"; then
      [ "$(docker container inspect -f '{{.State.Status}}' "$CONTAINER")" != running ] || IS_RUNNING=1
    else
      problem "In $ENGINE there is another container called $CONTAINER. Give it another name: docker rename $CONTAINER <name>"
    fi
  fi
  if labels="$(docker volume inspect -f '{{json .Labels}}' "$VOLUME" 2>/dev/null)" && ! is_ours "$labels"; then
    problem "In $ENGINE there is another volume called $VOLUME. StepX needs that name. Look what is in it before you remove it."
  fi
}

check_command() {
  if [ -e "$COMMAND" ] && [ "$(readlink "$COMMAND" || true)" != "$FOLDER/stepx" ]; then
    problem "$COMMAND is another program. Remove it, or choose another folder for the command stepx: --command-in <folder>."
  fi
}

# Who listens at a port of this Mac: a name, "another program" where macOS tells none, nothing where it is free.
holder_of() { # port
  local name
  netstat -an -p tcp | awk -v port="$1" '
    $NF == "LISTEN" { sub(/.*\./, "", $4); if ($4 == port) found = 1 } END { exit !found }' || return 0
  name="$(docker ps --filter "publish=$1" --format 'the container {{.Names}}' 2>/dev/null | head -n 1)"
  [ -n "$name" ] || name="$(lsof -nP -iTCP:"$1" -sTCP:LISTEN -Fc 2>/dev/null | sed -n 's/^c//p' | head -n 1)"
  echo "${name:-another program}"
}
check_ports() {
  local port holder ports="80 443"
  # One that is here already has those that its address asks for.
  [ ! -f "$SETTINGS" ] || ports="$(setting_of PORTS)"
  for port in $ports 8780 8781; do
    holder="$(holder_of "$port")"
    [ -n "$holder" ] || continue
    case "$port" in
      80 | 443)
        if [ -n "$OWN_WEB_SERVER" ]; then
          note "Port $port is held by $holder: StepX will use another port, or stand behind that program."
        else
          problem "Port $port is held by $holder. Stop it, or run this again with --own-web-server, and StepX uses another port."
        fi
        ;;
      *) problem "Port $port is held by $holder. StepX needs this port on this Mac: stop that program." ;;
    esac
  done
}

# In the box 10.41 is the cluster's own address, 10.42 its pods', 10.43 its services'.
check_addresses() {
  local address mask second bits ours
  while read -r address mask; do
    case "$address" in 10.*) ;; *) continue ;; esac
    second="${address#10.}" second="${second%%.*}" bits=$(((mask >> 16) & 255))
    for ours in 41 42 43; do
      if [ $((second & bits)) = $((ours & bits)) ]; then
        note "This Mac is in a network of the addresses 10.x.x.x: StepX will not reach computers at 10.41.x.x, 10.42.x.x and 10.43.x.x."
        return 0
      fi
    done
  done < <(ifconfig | awk '$1 == "inet" { for (i = 3; i < NF; i++) if ($i == "netmask") print $2, $(i + 1) }')
}

check_all() {
  SYSTEM="" CHIP="" DISK="" ENGINE="" MEMORY="" CORES="" IS_RUNNING=""
  check_mac
  if find_docker; then
    check_docker
    check_names
  fi
  check_command
  # The rest is StepX's own while it runs.
  if [ -z "$IS_RUNNING" ]; then
    check_disk
    check_ports
    check_addresses
  fi
}

tell() {
  local text
  if [ "${#PROBLEMS[@]}" -gt 0 ]; then
    echo "StepX cannot be installed on this Mac yet:"
    for text in "${PROBLEMS[@]}"; do echo "  - $text"; done
    [ "${#NOTES[@]}" = 0 ] || echo "Also:"
  else
    echo "StepX can be installed on this Mac: $SYSTEM, $CHIP, $ENGINE with $CORES cores and $MEMORY of RAM${DISK:+, $DISK of disk free}."
  fi
  for text in ${NOTES[@]+"${NOTES[@]}"}; do echo "  - Note: $text"; done
  [ "${#PROBLEMS[@]}" = 0 ] || {
    echo "Nothing on this Mac was changed."
    exit 1
  }
}

# ─── The box ────────────────────────────────────────────────────────────────

# The newest that lies there: names begin with the day of the release.
beside() { # what comes before the release in the name, what comes after
  local file newest="" folder tag="${BOX_TAG:-*}"
  # Piped into bash there is no file to lie beside: then it is the folder one is in.
  folder="$(cd "$(dirname "${BASH_SOURCE[0]:-./here}")" && pwd -P)"
  # shellcheck disable=SC2027,SC2231 # the * is meant
  for file in "$folder/$1"$tag"$2"; do
    [ ! -f "$file" ] || newest="$file"
  done
  echo "$newest"
}

# shellcheck disable=SC2174 # the folder it lies in is there
make_folder() { mkdir -p -m 700 "$FOLDER"; }

fetch_box() {
  local name="$IMAGE_NAME-$BOX_TAG-arm64.tar.gz"
  BOX="$FOLDER/$name"
  if [ ! -f "$BOX" ]; then
    echo "Downloading ${name}…"
    make_folder
    # A download that broke off goes on where it was.
    curl -fL --retry 5 --noproxy '*' --proto '=https' --proto-redir '=https' -C - -o "$BOX.part" "${BOX_URL%/}/$name" ||
      die "It could not be downloaded from ${BOX_URL%/}/$name. Run this command again: it goes on where it stopped."
    mv "$BOX.part" "$BOX"
  fi
  FETCHED=1
}

check_box() {
  local has
  if [ -z "$BOX_SHA256" ]; then
    echo "This install_mac.sh does not know the SHA-256 of $(basename "$BOX"), so it was NOT checked whether that file is StepX's."
    ask_yes "Did you get it from StepX directly, and do you want to install it?" || {
      echo "Nothing was changed."
      exit 1
    }
    return 0
  fi
  echo "Checking $(basename "$BOX")…"
  has="$(shasum -a 256 "$BOX" | cut -d' ' -f1)"
  [ "$has" = "$BOX_SHA256" ] || {
    [ -z "$FETCHED" ] || rm -f "$BOX"
    die "This is not the right file: the SHA-256 of $BOX is $has, and it should be $BOX_SHA256. The download is broken, or the file is not StepX's: download it again. Nothing was changed."
  }
}

# Puts the image of the box into Docker, and its name into IMAGE.
take_box() {
  local had
  FETCHED=""
  BOX="$(beside "$IMAGE_NAME-" -arm64.tar.gz)"
  had="$(setting_of IMAGE)" had="${had##*:}"
  if [ -n "$BOX" ] && [[ "$(basename "$BOX")" =~ ([0-9]{8}-[0-9]{4}) ]]; then BOX_TAG="${BASH_REMATCH[1]}"; fi
  [ -n "$BOX_TAG" ] || die "There is no file $IMAGE_NAME-…-arm64.tar.gz beside install_mac.sh. Copy it into the same folder. Nothing was changed."
  [[ ! "$had" > "$BOX_TAG" ]] ||
    die "StepX was put on this Mac by a newer installer ($had, and this one is $BOX_TAG). Get the newest install_mac.sh, then run this again. Nothing was changed."
  IMAGE="$IMAGE_NAME:$BOX_TAG"
  if [ -z "$BOX" ]; then
    ! docker image inspect "$IMAGE" >/dev/null 2>&1 || return 0
    [ -n "$BOX_URL" ] || die "There is no file $IMAGE_NAME-$BOX_TAG-arm64.tar.gz beside install_mac.sh. Copy it into the same folder. Nothing was changed."
    fetch_box
  fi
  check_box
  echo "Putting it into ${ENGINE}…"
  docker load -q -i "$BOX" >/dev/null || die "$ENGINE did not take the file $BOX (it says why above)."
  docker image inspect "$IMAGE" >/dev/null 2>&1 || die "$BOX is no box of StepX."
  [ -z "$FETCHED" ] || rm -f "$BOX"
}

# The command for this Mac. In one move: the one that is there may be running.
take_command() {
  make_folder
  docker run --rm --pull never --network none --entrypoint cat "$IMAGE" /usr/share/stepx/mac/stepx >"$FOLDER/stepx.part" ||
    die "The command stepx could not be taken out of the box (Docker says why above)."
  chmod 755 "$FOLDER/stepx.part"
  mv "$FOLDER/stepx.part" "$FOLDER/stepx"
}

main() {
  local words
  read_arguments "$@"
  case "$(uname -s)" in
    Darwin) ;;
    Linux) die "This installs StepX on a Mac. On Linux run: sudo bash install.sh" ;;
    *) die "This installs StepX on a Mac." ;;
  esac
  [ "$(id -u)" != 0 ] || die "Run this without sudo: bash install_mac.sh. Docker and StepX belong to your own account on this Mac."
  check_all
  tell
  [ -z "$CHECK_ONLY" ] || exit 0

  take_box
  take_command
  [ -n "$KIT" ] || KIT="$(beside stepx- -arm64.tar)"
  words=(--docker "$DOCKER_HOST" --image "$IMAGE" --backups "$BACKUPS" --command "$COMMAND")
  [ -z "$KIT" ] || words+=(--kit "$KIT")
  [ -z "$OWN_WEB_SERVER" ] || words+=(--own-web-server true)
  exec "$FOLDER/stepx" install "${words[@]}"
}

# The last line: a download of this file that broke off runs nothing.
main "$@"
