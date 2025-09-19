#!/usr/bin/env bash
# downloadfile.sh — Download file/folder via SSH key, tanpa rsync.
# Fitur:
# - Auto deteksi file vs folder (remote)
# - scp utama, fallback sftp
# - --sudo: baca pakai sudo di remote (file: copy tmp; folder: tar.gz di /tmp)
# - --untar: setelah download tar.gz folder, otomatis extract & hapus arsip lokal
#
# Contoh:
#   File:
#     ./downloadfile.sh -f "/home/a_888360/Tools/Report/uac-ewz-app1-htap3-linux-20250917150950.tar.gz" \
#       -i id_dsa -y a_940368@ewz-app1-htap3
#   Folder (tanpa sudo):
#     ./downloadfile.sh -f "/home/a_888360/Tools/Report" -i id_dsa a_940368@ewz-app1-htap3
#   Folder (dengan sudo → remote tar.gz, lalu ambil):
#     ./downloadfile.sh -f "/root/bigdir" -i id_dsa --sudo --untar a_940368@host

set -euo pipefail

PORT=22
LOCAL_OUT=""
OVERWRITE=0
DEBUG=0
SUDO_MODE=0
UNTAR_AFTER=0

usage() {
  cat <<'EOF'
Usage:
  downloadfile.sh -f <remote_path> -i <private_key> [-p port] [-o local_name] [-y] [-d] [--sudo] [--untar] user@host

Options:
  -f        Remote path (file atau folder). Gunakan path absolut, kutip jika ada spasi.
  -i        Path file private key.
  -p        Port SSH (default 22).
  -o        Nama output lokal:
              - jika file: nama file lokal (default: basename remote)
              - jika folder non-sudo: nama folder tujuan (default: basename remote)
              - jika folder dengan --sudo: nama arsip lokal .tar.gz (default: basename remote + .tar.gz)
  -y        Overwrite tanpa konfirmasi (jika output sudah ada).
  -d        Debug verbose.
  --sudo    Akses file/folder di remote menggunakan sudo (tanpa password).
            * file: disalin sementara ke /tmp lalu di-scp
            * folder: di-tar.gz-kan ke /tmp lalu di-scp
  --untar   Khusus folder dengan --sudo: setelah download .tar.gz, otomatis extract dan hapus arsip.
  -h        Help.
EOF
}

say()  { printf '[*] %s\n' "$*"; }
warn() { printf '[!] %s\n' "$*" >&2; }
die()  { printf '[x] %s\n' "$*" >&2; exit 1; }

# ---------- Parse args ----------
LONGOPTS=("sudo" "untar")
while getopts ":f:i:p:o:ydh-:" opt; do
  case "$opt" in
    f) REMOTE_PATH="$OPTARG" ;;
    i) KEY_FILE="$OPTARG" ;;
    p) PORT="$OPTARG" ;;
    o) LOCAL_OUT="$OPTARG" ;;
    y) OVERWRITE=1 ;;
    d) DEBUG=1 ;;
    h) usage; exit 0 ;;
    -)
      case "${OPTARG}" in
        sudo) SUDO_MODE=1 ;;
        untar) UNTAR_AFTER=1 ;;
        *) usage; exit 2 ;;
      esac
      ;;
    *) usage; exit 2 ;;
  esac
done
shift $((OPTIND-1))

if [ "${1-}" = "" ] || [ -z "${REMOTE_PATH:-}" ] || [ -z "${KEY_FILE:-}" ]; then
  usage; exit 2
fi
TARGET="$1"
[ -f "$KEY_FILE" ] || die "Private key tidak ditemukan: $KEY_FILE"

# ---------- Debug ----------
SSH_OPTS=(-i "$KEY_FILE" -p "$PORT" -o BatchMode=yes -o StrictHostKeyChecking=accept-new)
SCP_OPTS=(-i "$KEY_FILE" -P "$PORT" -o StrictHostKeyChecking=accept-new)
SFTP_OPTS=(-i "$KEY_FILE" -P "$PORT" -o StrictHostKeyChecking=accept-new)

if [ "$DEBUG" -eq 1 ]; then
  set -x
  SSH_OPTS+=(-v)
  SCP_OPTS+=(-v)
fi

# ---------- Test login ----------
say "Test koneksi SSH ke $TARGET (port $PORT)..."
if ! ssh "${SSH_OPTS[@]}" "$TARGET" "echo ok" >/dev/null 2>&1; then
  die "Gagal SSH ke $TARGET. Cek host/port/key/passphrase."
fi
say "Login SSH OK."

# ---------- Deteksi tipe remote path ----------
REMOTE_TEST_FILE="test -f \"$REMOTE_PATH\""
REMOTE_TEST_DIR="test -d \"$REMOTE_PATH\""
if [ "$SUDO_MODE" -eq 1 ]; then
  REMOTE_TEST_FILE="sudo -n $REMOTE_TEST_FILE"
  REMOTE_TEST_DIR="sudo -n $REMOTE_TEST_DIR"
fi

REMOTE_TYPE=""
if ssh "${SSH_OPTS[@]}" "$TARGET" "$REMOTE_TEST_DIR" ; then
  REMOTE_TYPE="dir"
elif ssh "${SSH_OPTS[@]}" "$TARGET" "$REMOTE_TEST_FILE" ; then
  REMOTE_TYPE="file"
else
  die "Remote path tidak ada/terbaca: $REMOTE_PATH"
fi
say "Tipe remote: $REMOTE_TYPE"

# ---------- Siapkan nama output ----------
basename_safe() { basename "$1"; }
if [ -z "$LOCAL_OUT" ]; then
  if [ "$REMOTE_TYPE" = "file" ]; then
    LOCAL_OUT="$(basename_safe "$REMOTE_PATH")"
  else
    if [ "$SUDO_MODE" -eq 1 ]; then
      # folder + sudo → arsip tar.gz
      LOCAL_OUT="$(basename_safe "$REMOTE_PATH").tar.gz"
    else
      # folder non-sudo → scp -r ke folder lokal
      LOCAL_OUT="$(basename_safe "$REMOTE_PATH")"
    fi
  fi
fi

# ---------- Cek konflik output lokal ----------
if [ "$REMOTE_TYPE" = "file" ]; then
  if [ -e "$LOCAL_OUT" ] && [ "$OVERWRITE" -ne 1 ]; then
    read -r -p "File lokal '$LOCAL_OUT' sudah ada. Overwrite? [y/N] " ans
    case "$ans" in y|Y|yes|YES) : ;; *) die "Dibatalkan."; esac
  fi
else
  # folder: jika target adalah folder/arsip
  if [ "$SUDO_MODE" -eq 1 ]; then
    # akan menghasilkan file .tar.gz
    if [ -e "$LOCAL_OUT" ] && [ "$OVERWRITE" -ne 1 ]; then
      read -r -p "Arsip lokal '$LOCAL_OUT' sudah ada. Overwrite? [y/N] " ans
      case "$ans" in y|Y|yes|YES) : ;; *) die "Dibatalkan."; esac
    fi
  else
    # scp -r ke folder tujuan
    if [ -e "$LOCAL_OUT" ] && [ "$OVERWRITE" -ne 1 ]; then
      read -r -p "Folder lokal '$LOCAL_OUT' sudah ada. Gabungkan/overwrite konten? [y/N] " ans
      case "$ans" in y|Y|yes|YES) : ;; *) die "Dibatalkan."; esac
    fi
  fi
fi

# ---------- Helper: fallback sftp get ----------
sftp_get_file() {
  local remote="$1" ; local localpath="$2"
  local batch; batch="$(mktemp)"
  printf 'get -p "%s" "%s"\n' "$remote" "$localpath" > "$batch"
  sftp "${SFTP_OPTS[@]}" "$TARGET" < "$batch"
  rm -f "$batch"
}

sftp_get_dir() {
  local remote="$1" ; local localdir="$2"
  local batch; batch="$(mktemp)"
  # -r recursive; sftp mendukung 'get -r'
  printf 'get -r "%s" "%s"\n' "$remote" "$localdir" > "$batch"
  sftp "${SFTP_OPTS[@]}" "$TARGET" < "$batch"
  rm -f "$batch"
}

# ---------- Transfer logic ----------
transfer_ok=0

if [ "$REMOTE_TYPE" = "file" ]; then
  # FILE MODE
  if [ "$SUDO_MODE" -eq 0 ]; then
    say "Mengunduh file via scp..."
    if scp "${SCP_OPTS[@]}" "$TARGET:$REMOTE_PATH" "$LOCAL_OUT"; then
      transfer_ok=1
    else
      warn "scp gagal, coba sftp..."
      if sftp_get_file "$REMOTE_PATH" "$LOCAL_OUT"; then
        transfer_ok=1
      fi
    fi
  else
    # sudo: copy ke /tmp dengan sudo, lalu ambil
    TMP_REMOTE="/tmp/.__dl_$(date +%s)_$RANDOM"
    say "Membuat salinan sementara dengan sudo: $TMP_REMOTE"
    if ! ssh "${SSH_OPTS[@]}" "$TARGET" "sudo -n install -D -m 0644 \"$REMOTE_PATH\" \"$TMP_REMOTE\""; then
      die "Gagal membuat salinan sementara (sudo install). Pastikan user punya sudo NOPASSWD."
    fi
    say "Mengunduh file tmp via scp..."
    if scp "${SCP_OPTS[@]}" "$TARGET:$TMP_REMOTE" "$LOCAL_OUT"; then
      transfer_ok=1
    else
      warn "scp gagal, coba sftp..."
      if sftp_get_file "$TMP_REMOTE" "$LOCAL_OUT"; then
        transfer_ok=1
      fi
    fi
    say "Bersihkan file sementara di remote..."
    ssh "${SSH_OPTS[@]}" "$TARGET" "sudo -n rm -f \"$TMP_REMOTE\"" || true
  fi

else
  # DIR MODE
  if [ "$SUDO_MODE" -eq 0 ]; then
    # langsung recursive
    say "Mengunduh folder via scp -r..."
    # Pastikan destinasi ada (scp -r akan membuat jika belum ada, tapi kita amankan)
    mkdir -p "$LOCAL_OUT"
    if scp -r "${SCP_OPTS[@]}" "$TARGET:$REMOTE_PATH/" "$LOCAL_OUT/"; then
      transfer_ok=1
    else
      warn "scp -r gagal, coba sftp -r..."
      mkdir -p "$LOCAL_OUT"
      if sftp_get_dir "$REMOTE_PATH" "$LOCAL_OUT"; then
        transfer_ok=1
      fi
    fi
  else
    # sudo: buat arsip tar.gz di remote /tmp, lalu ambil, opsional untar lokal
    base="$(basename "$REMOTE_PATH")"
    TMP_TAR="/tmp/.__dl_dir_${base}_$(date +%s)_$RANDOM.tar.gz"
    say "Membuat arsip tar.gz via sudo di remote: $TMP_TAR"
    # -C ke parent, lalu tar foldernya agar struktur rapi
    REMOTE_PARENT="$(dirname "$REMOTE_PATH")"
    if ! ssh "${SSH_OPTS[@]}" "$TARGET" "sudo -n sh -lc 'cd \"${REMOTE_PARENT}\" && tar -czf \"${TMP_TAR}\" \"${base}\"'"; then
      die "Gagal membuat arsip (sudo tar)."
    fi
    # pastikan nama lokal .tar.gz
    case "$LOCAL_OUT" in
      *.tar.gz) : ;;
      *) LOCAL_OUT="${LOCAL_OUT}.tar.gz" ;;
    esac
    if [ -e "$LOCAL_OUT" ] && [ "$OVERWRITE" -ne 1 ]; then
      read -r -p "Arsip lokal '$LOCAL_OUT' sudah ada. Overwrite? [y/N] " ans
      case "$ans" in y|Y|yes|YES) : ;; *) die "Dibatalkan."; esac
    fi
    say "Mengunduh arsip via scp..."
    if scp "${SCP_OPTS[@]}" "$TARGET:$TMP_TAR" "$LOCAL_OUT"; then
      transfer_ok=1
    else
      warn "scp gagal, coba sftp..."
      if sftp_get_file "$TMP_TAR" "$LOCAL_OUT"; then
        transfer_ok=1
      fi
    fi
    say "Bersihkan arsip sementara di remote..."
    ssh "${SSH_OPTS[@]}" "$TARGET" "sudo -n rm -f \"$TMP_TAR\"" || true

    if [ "$transfer_ok" -eq 1 ] && [ "$UNTAR_AFTER" -eq 1 ]; then
      say "Ekstrak arsip lokal dan hapus arsip (--untar)..."
      tar -xzf "$LOCAL_OUT"
      rm -f -- "$LOCAL_OUT"
    fi
  fi
fi

[ "$transfer_ok" -eq 1 ] || die "Semua metode transfer gagal."

say "Selesai."
exit 0

