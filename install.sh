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
# The kit is stepx-<release>-<amd64|arm64>.tar. It is taken from beside this file or, where KIT_URL has
# an address, fetched from there. With a newer kit on a machine that has StepX already, the new release
# is put in place of the old one and the data stays (setup.sh beside the release's own files).
set -euo pipefail

# The kits this file goes with. The release command fills these lines in (scripts/onprem_release). As
# they stand here nothing is known of a kit, and whoever runs this is told so and asked.
# shellcheck disable=SC2034 # read by the name of the CPU (check_kit)
KIT_SHA256_AMD64="9bdc28ea556bae780459333035d876c1799bc86f02bb3c3752608897a1c5fe1b"
# shellcheck disable=SC2034
KIT_SHA256_ARM64="4bfe552e545a6b864e590a35c023d9abb0c0d5b02f622828da9cad166b51fb9e"
# The folder the kits can be fetched from, https://…/, and their release: they lie there by their names.
KIT_URL="https://github.com/nvtuehcmus/stepx-onprem-installer/releases/latest/download/"
KIT_TAG="20261223-0301"

CONF_DIR=/etc/stepx
RELEASES_DIR=/opt/stepx/releases
CURRENT_LINK=/opt/stepx/current
UPDATER=/usr/local/lib/stepx-updater/stepx_updater.py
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
  printf 'LỖI: %s\n' "$*" >&2
  exit 1
}
problem() { PROBLEMS+=("$*"); }
note() { NOTES+=("$*"); }

ask_yes() { # question; without a terminal the answer is no
  local said=""
  { printf '%s [c = có / k = không] ' "$1" >/dev/tty && read -r said </dev/tty; } 2>/dev/null || return 1
  case "$said" in c | C | co | Co | CO | có | Có | CÓ | y | Y | yes) ;; *) return 1 ;; esac
}

read_arguments() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --check) CHECK_ONLY=1 ;;
      --own-web-server) OWN_WEB_SERVER=1 ;;
      --kit)
        [ -n "${2:-}" ] || die "--kit cần tên file bộ cài đi sau nó."
        KIT="$2"
        shift
        ;;
      *) die "Không có lựa chọn $1. Các lựa chọn: --check, --kit <file>, --own-web-server." ;;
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
    *) problem "Hệ điều hành là $name. StepX chạy trên Ubuntu 22.04, 24.04, 26.04 và Debian 12, 13." ;;
  esac
  if [ ! -d /run/systemd/system ]; then
    problem "Máy không chạy systemd. Cần một server hoặc máy ảo đầy đủ."
  elif systemd-detect-virt --container --quiet 2>/dev/null; then
    problem "Đây là một container hoặc WSL ($(systemd-detect-virt --container 2>/dev/null || true)). Cần một server hoặc máy ảo đầy đủ."
  fi
  if ! grep -qsw memory "$ROOT/sys/fs/cgroup/cgroup.controllers"; then
    problem "Nhân Linux chưa bật cgroup v2 cho bộ nhớ (/sys/fs/cgroup/cgroup.controllers không có memory), Kubernetes không chạy được."
  fi
}

# MongoDB's own rule for each kind of processor.
check_processor() {
  local cores
  case "$(uname -m)" in
    x86_64)
      CPU=amd64
      grep -qw avx "$ROOT/proc/cpuinfo" ||
        problem "Bộ xử lý không có AVX, thứ MongoDB cần. Nếu đây là máy ảo (Proxmox, Hyper-V, VMware), chọn cho nó loại CPU của máy thật (host)."
      ;;
    aarch64 | arm64)
      CPU=arm64
      grep -qE '^Features.* (fphp|dcpop|sha3|sm3|sm4|asimddp|sha512|sve)( |$)' "$ROOT/proc/cpuinfo" ||
        problem "Bộ xử lý ARM này cũ hơn ARMv8.2-A, thứ MongoDB cần."
      ;;
    *)
      CPU=""
      problem "Bộ xử lý là $(uname -m). StepX có bản cho amd64 (Intel, AMD) và arm64."
      ;;
  esac
  cores="$(nproc)"
  if [ "$cores" -lt "$CORES_NEEDED" ]; then
    problem "Máy có $cores nhân CPU. StepX cần ít nhất $CORES_NEEDED, nên có $CORES_ADVISED."
  elif [ "$cores" -lt "$CORES_ADVISED" ]; then
    note "Máy có $cores nhân CPU; nên có $CORES_ADVISED."
  fi
}

check_memory() {
  local kib gib
  kib="$(awk '/^MemTotal:/ { print $2 }' "$ROOT/proc/meminfo")"
  gib=$((kib / 1048576))
  MEMORY="$(((kib + 524288) / 1048576)) GB"
  if [ "$gib" -lt "$MEMORY_NEEDED" ]; then
    problem "Máy có $MEMORY RAM. StepX cần ít nhất 8 GB, nên có 16 GB."
  elif [ "$gib" -lt "$MEMORY_ADVISED" ]; then
    note "Máy có $MEMORY RAM; nên có 16 GB."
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
    own=" Muốn để dữ liệu ở một ổ riêng thì gắn ổ đó vào /var/lib/rancher trước khi cài."
  else
    read -r _ system < <(gigabytes_of_disk /var/lib)
    [ "$system" -ge "$SYSTEM_NEEDED" ] ||
      problem "Ổ đĩa của hệ điều hành còn trống $system GB. Dữ liệu đã có ổ riêng, nhưng ổ này vẫn cần ít nhất $SYSTEM_NEEDED GB."
  fi
  older="$(compgen -G "/var/lib/rancher/*/storage/pvc-*_stepx-v2_*" | sed -n '1s|/storage/pvc-.*||p' || true)"
  [ -z "$older" ] ||
    own=" Trên máy còn $older, dữ liệu của một bản StepX cài trước đây: ĐỪNG XOÁ, cần chỗ thì chuyển nó sang một ổ khác."
  if [ "$free" -lt "$DISK_NEEDED" ]; then
    problem "Ổ đĩa của $folder còn trống $free GB. StepX cần ít nhất $DISK_NEEDED GB, nên có $DISK_ADVISED GB.$own"
  elif [ "$usable" -lt "$USABLE_NEEDED" ]; then
    problem "Ổ đĩa của $folder còn trống $free trên $total GB. StepX ngừng nhận file khi còn dưới 15%, nên phần dùng được chỉ là $((usable > 0 ? usable : 0)) GB: dọn bớt trước khi cài.$own"
  elif [ "$free" -lt "$DISK_ADVISED" ]; then
    note "Ổ đĩa của $folder còn trống $free GB; nên có $DISK_ADVISED GB cho dữ liệu nhiều năm.$own"
  fi
}

check_kubernetes() {
  local found
  for found in k3s kubelet microk8s k0s; do
    if command -v "$found" >/dev/null; then
      problem "Máy đang có Kubernetes ($found). StepX mang theo Kubernetes riêng: dùng một máy khác hoặc một máy ảo."
      return
    fi
  done
  # The system was installed anew, and the data of the StepX before it is still on its own disk.
  if compgen -G "/var/lib/rancher/k3s/storage/pvc-*_stepx-v2_*" >/dev/null; then
    problem "/var/lib/rancher/k3s đang giữ dữ liệu của một bản StepX cài trước đây: ĐỪNG XOÁ. Có file sao lưu thì đổi tên thư mục đó, cài lại, rồi khôi phục (hướng dẫn, phần 6). Không có thì gọi StepX trước khi làm gì."
    return
  fi
  # Only where files are: what an uninstaller leaves behind is empty, and so is a disk that was just mounted.
  for found in /etc/rancher/k3s /var/lib/rancher/k3s /var/lib/rancher/rke2 /etc/kubernetes /var/lib/kubelet; do
    if [ -n "$(find -H "$found" -name lost+found -prune -o ! -type d -print -quit 2>/dev/null)" ]; then
      problem "Máy còn thư mục $found của một Kubernetes khác. StepX mang theo Kubernetes riêng: dùng một máy khác, hoặc gỡ hẳn cái cũ rồi chạy lại."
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
        problem "Mạng của máy dùng địa chỉ $to. StepX giữ 10.41.x.x, 10.42.x.x và 10.43.x.x cho riêng nó, nên máy phải ở một mạng khác."
      fi
    elif [ "$bits" -ge 8 ]; then
      first=$((second >> (16 - bits) << (16 - bits))) last=$((first + (1 << (16 - bits)) - 1))
      if [ "$first" -le 43 ] && [ "$last" -ge 41 ]; then
        note "Mạng công ty dùng cả dải $to: từ máy này sẽ không tới được các máy có địa chỉ 10.41.x.x, 10.42.x.x và 10.43.x.x."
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
    [ "$holder" != "?" ] || holder="một chương trình khác"
    case "$port" in
      80 | 443)
        if [ -n "$OWN_WEB_SERVER" ]; then
          note "Port $port do $holder giữ: StepX sẽ dùng port khác, hoặc đứng sau chương trình đó."
        else
          problem "Port $port đang do $holder giữ. Tắt nó đi, hoặc chạy lại với --own-web-server để StepX dùng port khác."
        fi
        ;;
      *) problem "Port $port đang do $holder giữ. StepX cần port này trên máy: tắt chương trình đó đi." ;;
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
    note "Máy chưa có curl nên chưa thử được đường ra internet."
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
    problem "Máy không ra được các địa chỉ này qua HTTPS (port 443): ${closed[*]}. Mở chúng ở firewall của mạng. StepX không đi qua proxy của công ty."
  fi
  CERTIFICATES_REPLACED="${replaced[*]}"
}

check_clock() {
  local now made apart
  now="$(date +%s)"
  if [ -n "$ANSWERED_AT" ]; then
    apart=$((now - ANSWERED_AT))
    if [ "${apart#-}" -gt 300 ]; then
      problem "Đồng hồ của máy lệch $((${apart#-} / 60)) phút (máy đang ghi $(date '+%d/%m/%Y %H:%M %Z')). Chỉnh bằng: sudo timedatectl set-ntp true"
      # A wrong clock takes every certificate for a wrong one: that is no other reason.
      return 0
    fi
  elif [[ "$TAG" =~ ^([0-9]{4})([0-9]{2})([0-9]{2})- ]]; then
    made="$(date -d "${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-${BASH_REMATCH[3]}" +%s)"
    if [ "$now" -lt $((made - 86400)) ]; then
      problem "Đồng hồ của máy đang ghi $(date '+%d/%m/%Y %H:%M %Z'), trước ngày làm ra bộ cài này. Chỉnh bằng: sudo timedatectl set-ntp true"
    fi
  fi
  [ -z "$CERTIFICATES_REPLACED" ] ||
    problem "Mạng này mở gói HTTPS tới $CERTIFICATES_REPLACED (certificate không phải của họ). Cho máy này ra thẳng, không qua bộ lọc đó."
}

check_firewall() {
  if systemctl is-active --quiet firewalld 2>/dev/null; then
    note "Máy dùng firewalld, mà StepX chỉ tự thêm rule vào ufw. Bạn tự mở port 80, 443 và cho hai dải 10.42.0.0/16, 10.43.0.0/16 đi qua."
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
      note "Máy chưa có gói iproute2 nên chưa xem được mạng và các port đang dùng."
    fi
    check_way_out
    check_firewall
    check_clock
  fi
}

tell_machine() {
  local text
  if [ "${#PROBLEMS[@]}" -gt 0 ]; then
    echo "Máy này chưa cài được StepX, vì:"
    for text in "${PROBLEMS[@]}"; do echo "  - $text"; done
    [ "${#NOTES[@]}" = 0 ] || echo "Ngoài ra:"
  else
    echo "Máy này cài được StepX: $SYSTEM, $CPU, $(nproc) nhân, RAM $MEMORY${DISK:+, đĩa còn trống $DISK}."
  fi
  for text in "${NOTES[@]}"; do echo "  - Lưu ý: $text"; done
  [ "${#PROBLEMS[@]}" = 0 ] || {
    echo "Chưa có gì trên máy bị đổi."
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

find_kit() {
  local folder
  [ -n "$CPU" ] || return 0
  if [ -n "$KIT" ]; then
    [ -f "$KIT" ] || problem "Không có file $KIT."
  else
    # Piped into bash there is no file to lie beside: then it is the folder one is in.
    folder="$(dirname "${BASH_SOURCE[0]:-./here}")"
    KIT="$(beside "$folder")"
    if [ -z "$KIT" ] && { [ -z "$KIT_URL" ] || [ -z "$KIT_TAG" ]; }; then
      problem "Không thấy bộ cài stepx-…-$CPU.tar cạnh install.sh. Chép nó vào cùng thư mục, hoặc chỉ chỗ: --kit <file>."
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
    echo "Tải $name…"
    install -d -m 755 "$RELEASES_DIR"
    # A download that broke off goes on where it was.
    curl -fL --retry 5 --noproxy '*' --proto '=https' --proto-redir '=https' -C - -o "$KIT.part" "${KIT_URL%/}/$name" ||
      die "Không tải được bộ cài từ ${KIT_URL%/}/$name. Chạy lại lệnh này: nó tải tiếp phần còn lại."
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
    echo "File install.sh này không biết mã SHA-256 của bộ cài, nên bộ cài CHƯA được kiểm có đúng là của StepX hay không."
    ask_yes "Bạn nhận bộ cài này trực tiếp từ StepX và muốn cài?" || {
      echo "Chưa đổi gì."
      exit 1
    }
    return 0
  fi
  echo "Kiểm bộ cài $(basename "$KIT")…"
  has="$(sha256sum "$KIT" | cut -d' ' -f1)"
  [ "$has" = "$wanted" ] || {
    [ -z "${FETCHED:-}" ] || rm -f "$KIT"
    die "Bộ cài không đúng: mã SHA-256 của $KIT là $has, phải là $wanted. File hỏng khi tải hoặc không phải của StepX: tải lại. Chưa đổi gì."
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
  flock -n 9 || die "Máy này đang chạy một lệnh khác của StepX. Chờ nó xong rồi chạy lại."
  export STEPX_TURN=taken

  manifest="$(read_manifest)"
  TAG="$(sed -n 's/.*"tag":"\([0-9]\{8\}-[0-9]\{4\}\)".*/\1/p' <<<"$manifest")"
  [ -n "$TAG" ] || die "$KIT không phải bộ cài của StepX. Chưa đổi gì."
  tar -tf "$KIT" "$image" >/dev/null 2>&1 || die "$KIT không dành cho CPU của máy này ($CPU). Chưa đổi gì."
  echo "Giải nén StepX $TAG…"
  part="$RELEASES_DIR/$TAG.part"
  rm -rf "$part"
  install -d -m 755 "$RELEASES_DIR" "$part"
  tar -xf "$KIT" -C "$part" --no-same-owner manifest release_keys.json installer.tar.gz "$image" ||
    die "Không giải nén được $KIT vào $RELEASES_DIR. Kiểm dung lượng đĩa: df -h /opt"
  for name in installer.tar.gz "$image"; do
    [ "$(sha256sum "$part/$name" | cut -d' ' -f1)" = "$(listed_sha256 "$manifest" "$name")" ] ||
      die "File $name trong bộ cài bị hỏng. Tải lại bộ cài."
  done
  # tar takes no name that leads out of the folder.
  tar -xzf "$part/installer.tar.gz" -C "$part" --no-same-owner installer
  [ -f "$part/installer/iac/onprem/setup.sh" ] || die "Bộ cài không đủ file. Tải lại bộ cài."
  rm "$part/installer.tar.gz"
  sync
  rm -rf "${RELEASES_DIR:?}/$TAG"
  mv -T "$part" "$RELEASES_DIR/$TAG"
}

main() {
  local options=()
  read_arguments "$@"
  [ "$(id -u)" = 0 ] || die "Chạy lệnh này bằng root: sudo bash install.sh"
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
