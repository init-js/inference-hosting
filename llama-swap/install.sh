#!/bin/bash
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: install.sh [--scripts-only | --check | --help]

  No arguments    Build and install llama-swap, scripts and systemd units (root).
  --scripts-only  Update both helper scripts and refresh config.yaml (root).
  --check         Validate templates and generated config without installing.
  -h, --help      Show this help.
EOF
}

if (( $# > 1 )); then usage >&2; exit 2; fi
mode=${1:-full}
case "$mode" in
    -h|--help) usage; exit 0 ;;
    full|--scripts-only|--check) ;;
    *) usage >&2; exit 2 ;;
esac
if [[ "$mode" != --check && $EUID -ne 0 ]]; then
    echo "Installation requires root. Use --check for validation only." >&2
    exit 1
fi

LLAMASWAPD=/usr/local/bin/llama-swap
LLAMASWAPCTL=/usr/local/sbin/llama-swap-ctl
LLAMASWAP_ETC=/etc/llama-swap
LLAMASWAP_HOME=/var/lib/llama-swap
LLAMASWAP_CONFIG="$LLAMASWAP_ETC/config.yaml"
LLAMASWAP_BIND=0.0.0.0:8080

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE_FILE="$(realpath "$HERE/../llamacpp/compose.yaml")"
MODELS_INI="$(realpath "$HERE/../llamacpp/presets/models.ini")"
t=$(mktemp -d)
trap 'rm -rf -- "$t"' EXIT

build_router() (
    cd "$t"
    git clone https://github.com/mostlygeek/llama-swap.git
    cd llama-swap
    docker run --rm \
      -e HOST_UID="$(id -u)" \
      -e HOST_GID="$(id -g)" \
      -v "$PWD:/src" \
      -w /src \
      golang:1.26.1-bookworm \
      bash -c '
        apt-get update &&
        apt-get install -y curl make git ca-certificates &&
        curl -fsSL https://deb.nodesource.com/setup_22.x | bash - &&
        apt-get install -y nodejs &&
        node --version &&
        go version &&
        git config --global --add safe.directory /src &&
        make linux-amd64
      '
)

# Stage the same scripts for validation and installation.
for template in "$HERE/templates/"*.in; do
    script="$t/$(basename "$template" .in)"
    sed -e "s|@@COMPOSE_FILE@@|$COMPOSE_FILE|g" \
        -e "s|@@MODELS_INI@@|$MODELS_INI|g" \
        -e "s|@@LLAMASWAPCTL@@|$LLAMASWAPCTL|g" \
        -e "s|@@LLAMASWAP_CONFIG@@|$LLAMASWAP_CONFIG|g" \
        "$template" > "$script"
    bash -n "$script"
done

router="$LLAMASWAPD"
if [[ "$mode" == full ]]; then
    build_router
    binaries=("$t"/llama-swap/build/llama-swap-*)
    if (( ${#binaries[@]} != 1 )) || [[ ! -x ${binaries[0]} ]]; then
        echo "Expected exactly one executable llama-swap build." >&2
        exit 1
    fi
    router="${binaries[0]}"
fi
bash "$t/llama-config-refresh" --stdout > "$t/config.yaml"
"$router" -config "$t/config.yaml" -validate
if [[ "$mode" == --check ]]; then exit 0; fi

if [[ "$mode" == full ]]; then
    if ! id llamaswap &>/dev/null; then
        useradd \
            --system \
            --home-dir "$LLAMASWAP_HOME" \
            --shell /usr/sbin/nologin \
            llamaswap
    fi
    install -d \
        -o llamaswap \
        -g llamaswap \
        -m 750 \
        "$LLAMASWAP_HOME"
    install -d -o root -g llamaswap -m 755 "$LLAMASWAP_ETC"
    install -m 755 "$router" "$LLAMASWAPD"
elif [[ ! -d "$LLAMASWAP_ETC" ]] || ! id llamaswap &>/dev/null; then
    echo "Run the full installation first." >&2
    exit 1
fi

install -o root -g root -m 755 "$t/llama-swap-ctl" "$t/llama-config-refresh" /usr/local/sbin/
/usr/local/sbin/llama-config-refresh
if [[ "$mode" == --scripts-only ]]; then exit 0; fi

# let llamaswap sudo that control script
SUDOERS_FILE=/etc/sudoers.d/llama-swap
tmp="$t/sudoers"
cat > "$tmp" <<EOF
llamaswap ALL=(root) NOPASSWD: ${LLAMASWAPCTL}
EOF
chmod 440 "$tmp"
chown root:root "$tmp"

if visudo -cf "$tmp"; then
    mv "$tmp" "$SUDOERS_FILE"
else
    echo "Invalid sudoers configuration" >&2
    rm -f "$tmp"
    exit 1
fi


#
# LLAMA SWAP DAEMON
#
cat > /etc/systemd/system/llama-swap.service <<EOF
[Unit]
Description=llama-swap model router
After=network-online.target docker.service
Wants=network-online.target
Requires=docker.service

[Service]
Type=simple
User=llamaswap
Group=llamaswap

ExecStart=$LLAMASWAPD \
    -config ${LLAMASWAP_CONFIG} \
    -listen ${LLAMASWAP_BIND} \
    -watch-config

ExecStopPost=/usr/bin/sudo -n $LLAMASWAPCTL stop-all

Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

#
# LLAMA-SWAP-CONFIG REFRESHER
#
cat > /etc/systemd/system/llama-config-refresh.service <<EOF
[Unit]
Description=Regenerate llama-swap config

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/llama-config-refresh
EOF


#
# MODELS INI WATCHER
#
cat > /etc/systemd/system/llama-config-refresh.path <<EOF
[Unit]
Description=Watch llama.cpp models.ini

[Path]
PathChanged=${MODELS_INI}
Unit=llama-config-refresh.service

[Install]
WantedBy=multi-user.target
EOF



systemctl daemon-reload
systemctl enable --now llama-swap
systemctl enable --now llama-config-refresh.path

