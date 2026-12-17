#!/usr/bin/env bash
set -euo pipefail

if [[ "${EUID}" -ne 0 ]]; then
  echo "Please run this script with sudo: sudo bash update.sh"
  exit 1
fi

CONFIG_DIR="/etc/adsbitalia"
CONFIG_FILE="${CONFIG_DIR}/feeder.conf"

FEED_HOST="feed.adsbitalia.it"
MLAT_HOST="mlat.adsbitalia.it"
FEED_PORT="31108"
MLAT_PORT="41113"
LOCAL_BEAST_PORT_DEFAULT="30005"
MLAT_RETURN_PORT_DEFAULT="33106"
SITE_URL="https://adsbitalia.it"
REGISTER_URL="${SITE_URL}/api/register-feeder"

if [[ -f "$CONFIG_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$CONFIG_FILE"
fi

FEEDER_NAME="${FEEDER_NAME:-}"
LAT="${LAT:-}"
LON="${LON:-}"
ALT="${ALT:-}"
LOCAL_BEAST_PORT="${LOCAL_BEAST_PORT:-$LOCAL_BEAST_PORT_DEFAULT}"
MLAT_RETURN_PORT="${MLAT_RETURN_PORT:-$MLAT_RETURN_PORT_DEFAULT}"
BEAST_REDUCE_MS="${BEAST_REDUCE_MS:-500}"
FEEDER_ID="${FEEDER_ID:-}"
FEEDER_TOKEN="${FEEDER_TOKEN:-}"

FEEDER_NAME="$(whiptail --inputbox "Enter feeder name:" 12 60 "$FEEDER_NAME" --title "Update Feeder Configuration" 3>&1 1>&2 2>&3)" || exit 1
FEEDER_NAME="${FEEDER_NAME// /_}"

LAT="$(whiptail --inputbox "Enter latitude (e.g. 44.8040):" 12 60 "$LAT" --title "Coordinates" 3>&1 1>&2 2>&3)" || exit 1
LON="$(whiptail --inputbox "Enter longitude (e.g. 11.9730):" 12 60 "$LON" --title "Coordinates" 3>&1 1>&2 2>&3)" || exit 1
ALT="$(whiptail --inputbox "Enter altitude in meters (e.g. 15):" 12 60 "$ALT" --title "Altitude" 3>&1 1>&2 2>&3)" || exit 1

LOCAL_BEAST_PORT="$(whiptail --inputbox "Enter local Beast OUT port (e.g. 30005):" 12 60 "$LOCAL_BEAST_PORT" --title "Local Beast OUT Port" 3>&1 1>&2 2>&3)" || exit 1
MLAT_RETURN_PORT="$(whiptail --inputbox "Enter local MLAT results return port (e.g. 33106):" 12 60 "$MLAT_RETURN_PORT" --title "MLAT Results Return Port" 3>&1 1>&2 2>&3)" || exit 1

if whiptail --title "Beast Reduce (Bandwidth Saver)" --yesno "Enable Beast Reduce (recommended)?

Yes: reduces redundant Mode-S/ADS-B frames (500ms) saving ~50% bandwidth.
No: sends 100% raw unreduced Beast frames." 12 72; then
  BEAST_REDUCE_MS="500"
else
  BEAST_REDUCE_MS="0"
fi

cat > "$CONFIG_FILE" <<EOFCONF
FEEDER_ID=${FEEDER_ID}
FEEDER_TOKEN=${FEEDER_TOKEN}
FEEDER_NAME=${FEEDER_NAME}
LAT=${LAT}
LON=${LON}
ALT=${ALT}
LOCAL_BEAST_PORT=${LOCAL_BEAST_PORT}
FEED_HOST=${FEED_HOST}
MLAT_HOST=${MLAT_HOST}
FEED_PORT=${FEED_PORT}
BEAST_REDUCE_MS=${BEAST_REDUCE_MS}
MLAT_PORT=${MLAT_PORT}
MLAT_RETURN_PORT=${MLAT_RETURN_PORT}
SITE_URL=${SITE_URL}
REGISTER_URL=${REGISTER_URL}
TAR1090_LOCAL_URL=${TAR1090_LOCAL_URL:-}
EOFCONF
chmod 600 "$CONFIG_FILE"

FEED_BIN="/usr/local/bin/adsbitalia-feed"
FEED_BASE_URL="https://adsbitalia.it/downloads/feed"
MLAT_BIN="/usr/local/bin/mlatc"
MLAT_BASE_URL="https://adsbitalia.it/downloads/mlatc"

install_mlatc_if_needed() {
  if [[ -x "$MLAT_BIN" ]] && "$MLAT_BIN" --version >/dev/null 2>&1; then
    return 0
  fi
  local arch=""
  case "$(uname -m)" in
    x86_64|amd64)          arch="x86_64" ;;
    aarch64|arm64)         arch="aarch64" ;;
    armv7l|armv7*|armhf)   arch="armv7" ;;
    *) echo "[ADSBItalia] Unsupported CPU architecture for mlatc: $(uname -m)" >&2; return 1 ;;
  esac
  echo "[ADSBItalia] Installing native MLAT client (mlatc for ${arch})..."
  local tmp_bin
  tmp_bin="$(mktemp)"
  if curl -4fsSL --connect-timeout 10 --max-time 60 "${MLAT_BASE_URL}/mlatc-${arch}" -o "$tmp_bin"; then
    install -m 755 "$tmp_bin" "$MLAT_BIN"
    rm -f "$tmp_bin"
    "$MLAT_BIN" --version >/dev/null 2>&1 && return 0
  fi
  rm -f "$tmp_bin"
  return 1
}

# Re-generate systemd services if present (and migrate Python mlat-client -> mlatc)
if [[ -f "/etc/systemd/system/adsbitalia-mlat.service" ]] && install_mlatc_if_needed; then
  UUID_ARG=""
  if [[ -n "${FEEDER_ID}" ]]; then
    UUID_ARG="  --uuid ${FEEDER_ID} \\
"
  fi
  cat > /etc/systemd/system/adsbitalia-mlat.service <<EOFUNIT
[Unit]
Description=ADSBItalia MLAT Service
Wants=network-online.target
After=network-online.target
StartLimitIntervalSec=0

[Service]
Type=simple
ExecStart=${MLAT_BIN} \
  --input-type dump1090 \
  --input-connect 127.0.0.1:${LOCAL_BEAST_PORT} \
  --server ${MLAT_HOST}:${MLAT_PORT} \
$(printf "%b" "$UUID_ARG")  --user ${FEEDER_NAME} \
  --lat ${LAT} \
  --lon ${LON} \
  --alt ${ALT} \
  --results beast,listen,${MLAT_RETURN_PORT}
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOFUNIT
  if [[ -d "/opt/adsbitalia-mlat" ]]; then
    echo "[ADSBItalia] Removing legacy Python MLAT environment (/opt/adsbitalia-mlat)..."
    rm -rf /opt/adsbitalia-mlat
  fi
elif [[ -f "/etc/systemd/system/adsbitalia-mlat.service" ]]; then
  sed -i "s|--user .*|--user ${FEEDER_NAME} \\|g" /etc/systemd/system/adsbitalia-mlat.service
  sed -i "s|--lat .*|--lat ${LAT} \\|g" /etc/systemd/system/adsbitalia-mlat.service
  sed -i "s|--lon .*|--lon ${LON} \\|g" /etc/systemd/system/adsbitalia-mlat.service
  sed -i "s|--alt .*|--alt ${ALT} \\|g" /etc/systemd/system/adsbitalia-mlat.service
  sed -i "s|--input-connect 127.0.0.1:.*|--input-connect 127.0.0.1:${LOCAL_BEAST_PORT} \\|g" /etc/systemd/system/adsbitalia-mlat.service
  sed -i "s|--results beast,listen:.*|--results beast,listen,${MLAT_RETURN_PORT}|g" /etc/systemd/system/adsbitalia-mlat.service
  sed -i "s|--results beast,listen,.*|--results beast,listen,${MLAT_RETURN_PORT}|g" /etc/systemd/system/adsbitalia-mlat.service
fi

install_feed_if_needed() {
  if [[ -x "$FEED_BIN" ]] && "$FEED_BIN" --version >/dev/null 2>&1; then
    return 0
  fi
  local arch=""
  case "$(uname -m)" in
    x86_64|amd64)          arch="x86_64" ;;
    aarch64|arm64)         arch="aarch64" ;;
    armv7l|armv7*|armhf)   arch="armv7" ;;
    *) return 1 ;;
  esac
  echo "[ADSBItalia] Installing native Beast forwarder (adsbitalia-feed for ${arch})..."
  local tmp_bin
  tmp_bin="$(mktemp)"
  if curl -4fsSL --connect-timeout 10 --max-time 60 "${FEED_BASE_URL}/adsbitalia-feed-${arch}" -o "$tmp_bin"; then
    install -m 755 "$tmp_bin" "$FEED_BIN"
    rm -f "$tmp_bin"
    "$FEED_BIN" --version >/dev/null 2>&1 && return 0
  fi
  rm -f "$tmp_bin"
  return 1
}

if [[ -f "/etc/systemd/system/adsbitalia-feed.service" ]] && install_feed_if_needed; then
  cat > /etc/systemd/system/adsbitalia-feed.service <<EOFUNIT
[Unit]
Description=ADSBItalia Feed Service
Wants=network-online.target
After=network-online.target
StartLimitIntervalSec=0

[Service]
Type=simple
ExecStart=${FEED_BIN} --input 127.0.0.1:${LOCAL_BEAST_PORT} --output ${FEED_HOST}:${FEED_PORT} --reduce-ms ${BEAST_REDUCE_MS}
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOFUNIT
elif [[ -f "/etc/systemd/system/adsbitalia-feed.service" ]]; then
  sed -i "s|--input 127.0.0.1:[0-9]*|--input 127.0.0.1:${LOCAL_BEAST_PORT}|g" /etc/systemd/system/adsbitalia-feed.service
fi

systemctl daemon-reload
systemctl restart adsbitalia-feed.service 2>/dev/null || true
systemctl restart adsbitalia-mlat.service 2>/dev/null || true
systemctl start adsbitalia-registration.service 2>/dev/null || true

whiptail --title "Update Completed" --msgbox "ADSBItalia feeder settings updated successfully!

Feeder: ${FEEDER_NAME}
Coordinates: ${LAT}, ${LON} (${ALT}m)
Beast OUT port: ${LOCAL_BEAST_PORT}
MLAT Return port: ${MLAT_RETURN_PORT}

Services have been reloaded and restarted." 16 68
