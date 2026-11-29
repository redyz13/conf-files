#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

MOUSE_NAME="${1:-}"
MODE="${2:-toggle}"
CONFIG_FILE="/etc/X11/xorg.conf.d/90-mouse-accel.conf"
PROPERTY="libinput Accel Profile Enabled"

if [[ -z "$MOUSE_NAME" || $# -gt 2 ]]; then
    echo "Usage: $0 \"Exact Mouse Name\" [flat|adaptive|toggle]"
    exit 1
fi

case "$MODE" in
    flat|adaptive|toggle) ;;
    *)
        echo "Invalid mode: $MODE"
        exit 1
        ;;
esac

case "$MOUSE_NAME" in
    *\"*|*\\*|*\|*|*$'\n'*|*$'\r'*)
        echo "Invalid mouse name."
        exit 1
        ;;
esac

DEVICE_ID=$(xinput list --id-only "pointer:$MOUSE_NAME" 2>/dev/null || true)

if [[ ! "$DEVICE_ID" =~ ^[0-9]+$ ]]; then
    echo "Mouse not found or ambiguous: $MOUSE_NAME"
    exit 1
fi

if [[ "$(xinput list --name-only "$DEVICE_ID")" != "$MOUSE_NAME" ]]; then
    echo "Mouse name does not match exactly."
    exit 1
fi

PROPS=$(xinput list-props "$DEVICE_ID")

NODE=$(sed -nE 's/^[[:space:]]*Device Node \([0-9]+\):[[:space:]]*"([^"]+)".*/\1/p' <<< "$PROPS")

if [[ ! -c "$NODE" ]]; then
    echo "Physical input device not found."
    exit 1
fi

UDEV_PROPS=$(udevadm info --query=property --name="$NODE")

if ! grep -qx 'ID_INPUT_MOUSE=1' <<< "$UDEV_PROPS" ||
    grep -qx 'ID_INPUT_TOUCHPAD=1' <<< "$UDEV_PROPS"; then
    echo "Selected device is not a mouse."
    exit 1
fi

get_values() {
    local line
    line=$(grep -F "$1 (" <<< "$PROPS") || return 1
    line="${line#*:}"
    echo "${line//,/ }"
}

if ! CURRENT_VALUES=$(get_values "$PROPERTY") ||
    ! AVAILABLE_VALUES=$(get_values "libinput Accel Profiles Available"); then
    echo "Acceleration profiles not supported."
    exit 1
fi

read -r -a CURRENT <<< "$CURRENT_VALUES"
read -r -a AVAILABLE <<< "$AVAILABLE_VALUES"

if [[ ${#CURRENT[@]} -ne 2 && ${#CURRENT[@]} -ne 3 ]] ||
    [[ ${#CURRENT[@]} -ne ${#AVAILABLE[@]} ]]; then
    echo "Unsupported acceleration profile format."
    exit 1
fi

if [[ "$MODE" == "toggle" ]]; then
    if [[ "${CURRENT[1]}" == "1" ]]; then
        MODE="adaptive"
    else
        MODE="flat"
    fi
fi

if [[ "$MODE" == "flat" ]]; then
    TARGET=(0 1)
    INDEX=1
else
    TARGET=(1 0)
    INDEX=0
fi

if [[ "${AVAILABLE[$INDEX]}" != "1" ]]; then
    echo "Acceleration profile not available: $MODE"
    exit 1
fi

if [[ ${#CURRENT[@]} -eq 3 ]]; then
    TARGET+=(0)
fi

TMP_FILE=$(mktemp)
trap 'rm -f "$TMP_FILE"' EXIT

cat > "$TMP_FILE" <<EOF
Section "InputClass"
    Identifier "Mouse Accel Toggle"
    MatchProduct "$MOUSE_NAME"
    MatchIsPointer "on"
    MatchIsTouchpad "off"
    Driver "libinput"
    Option "AccelProfile" "$MODE"
EndSection
EOF

sudo -v

if [[ -L "$CONFIG_FILE" ]] ||
    { [[ -e "$CONFIG_FILE" ]] &&
      ! sudo grep -Fxq '    Identifier "Mouse Accel Toggle"' "$CONFIG_FILE"; }; then
    echo "Refusing to overwrite an unrelated configuration."
    exit 1
fi

xinput set-prop "$DEVICE_ID" "$PROPERTY" "${TARGET[@]}"

if ! sudo install -m 644 "$TMP_FILE" "$CONFIG_FILE"; then
    xinput set-prop "$DEVICE_ID" "$PROPERTY" "${CURRENT[@]}" ||
        echo "Failed to restore previous acceleration profile."
    echo "Failed to persist acceleration profile."
    exit 1
fi

echo "Mouse: $MOUSE_NAME"
echo "Acceleration: $MODE (persisted)"
