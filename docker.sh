#!/bin/bash
# Installazione pulita di Docker CLI + Docker Desktop su un PC qualsiasi (Debian/Ubuntu).
#
# Premessa: PC nuovo/formattato, NIENTE di Docker installato in precedenza.
# - NON installa Docker Engine come servizio: Docker Desktop include gia' il suo
#   motore dentro la VM virtualizzata (QEMU/KVM).
# - Installa solo CLI, Buildx e Compose (dipendenze del pacchetto .deb).
# - NON rimuove servizi/container/volumi preesistenti di alcun tipo.
#
# Uso: sudo bash install-docker-desktop.sh [utente]
#      (senza argomento, rileva l'utente tramite SUDO_USER/PKEXEC_UID/logname)
set -euo pipefail

# --- Utente target (chi usera' Docker Desktop) -----------------------------
TARGET_USER="${1:-${SUDO_USER:-}}"
if [ -z "$TARGET_USER" ] || [ "$TARGET_USER" = "root" ]; then
  if [ -n "${PKEXEC_UID:-}" ]; then
    TARGET_USER="$(getent passwd "$PKEXEC_UID" | cut -d: -f1)"
  fi
fi
if [ -z "$TARGET_USER" ] || [ "$TARGET_USER" = "root" ]; then
  TARGET_USER="$(logname 2>/dev/null || true)"
fi
TARGET_USER="${TARGET_USER:-alex}"
echo "==> Utente target: $TARGET_USER"

export DEBIAN_FRONTEND=noninteractive

# --- Architettura + distro (Debian, derivata Debian, oppure Ubuntu) ----
ARCH="$(dpkg --print-architecture)"
case "$ARCH" in
  amd64) QEMU_PKG="qemu-system-x86" ;;
  arm64) QEMU_PKG="qemu-system-arm" ;;
  *) echo "Architettura non supportata da Docker Desktop: $ARCH" >&2; exit 1 ;;
esac

# shellcheck disable=SC1091
. /etc/os-release
case " ${ID:-} ${ID_LIKE:-} " in
  *" ubuntu "*) REPO_DISTRO="ubuntu" ;;
  *)            REPO_DISTRO="debian" ;;   # include Debian e derivati (ID_LIKE=debian)
esac
CODENAME="${VERSION_CODENAME:-$(lsb_release -cs 2>/dev/null || echo trixie)}"
echo "==> Sistema: ${PRETTY_NAME:-$ID} | repo Docker: $REPO_DISTRO $CODENAME | arch: $ARCH"

# --- Pacchetti base --------------------------------------------------------
echo "==> Aggiornamento indici e installazione pacchetti base..."
apt-get update
apt-get install -y ca-certificates curl "$QEMU_PKG" cpu-checker kmod pass gnupg2 uidmap

# --- Repository ufficiale Docker (per CLI/plugin) --------------------------
echo "==> Aggiunta chiave GPG e repository Docker..."
install -m 0755 -d /etc/apt/keyrings
if [ ! -f /etc/apt/keyrings/docker.asc ]; then
  curl -fsSL "https://download.docker.com/linux/${REPO_DISTRO}/gpg" -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
fi
cat > /etc/apt/sources.list.d/docker.list <<EOF
deb [arch=${ARCH} signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/${REPO_DISTRO} ${CODENAME} stable
EOF

echo "==> Installazione Docker CLI, Buildx e Compose..."
apt-get update
apt-get install -y docker-ce-cli docker-buildx-plugin docker-compose-plugin

# --- Verifica KVM (obbligatoria per la VM di Docker Desktop) ---------------
echo "==> Verifica supporto virtualizzazione (KVM)..."
case "$ARCH" in
  amd64) modprobe kvm_intel 2>/dev/null || modprobe kvm_amd 2>/dev/null || true ;;
  arm64) modprobe kvm 2>/dev/null || true ;;
esac
if command -v kvm-ok >/dev/null 2>&1; then kvm-ok 2>/dev/null || true; fi
if [ -e /dev/kvm ]; then
  echo "    /dev/kvm presente: OK"
else
  echo "    !!! AVVISO: /dev/kvm assente. Docker Desktop potra' avviarsi solo con la"
  echo "    !!! virtualizzazione (VT-x/AMD-V) abilitata nel BIOS + riavvio."
fi

# --- Pacchetto Docker Desktop (.deb ufficiale) -----------------------------
if dpkg -s docker-desktop >/dev/null 2>&1 && dpkg -s docker-desktop | grep -q "Status: install ok installed"; then
  echo "==> Docker Desktop gia' installato ($(dpkg-query -W -f='${Version}' docker-desktop)), salto download/installazione."
else
  echo "==> Download e installazione Docker Desktop..."
  DESKTOP_DEB="/tmp/docker-desktop-${ARCH}.deb"
  DOWNLOADS_DEB="/home/${TARGET_USER}/Downloads/docker-desktop-${ARCH}.deb"
  if [ ! -f "$DESKTOP_DEB" ] || [ "$(stat -c%s "$DESKTOP_DEB" 2>/dev/null || echo 0)" -lt 100000000 ]; then
    if [ -f "$DOWNLOADS_DEB" ]; then
      cp "$DOWNLOADS_DEB" "$DESKTOP_DEB"
    else
      curl -fL -o "$DESKTOP_DEB" "https://desktop.docker.com/linux/main/${ARCH}/docker-desktop-${ARCH}.deb"
    fi
  fi
  chmod 644 "$DESKTOP_DEB"
  apt-get install -y "$DESKTOP_DEB"
fi

# --- Gruppi docker/kvm per l'utente ----------------------------------------
echo "==> Aggiunta di $TARGET_USER ai gruppi docker e kvm..."
getent group docker >/dev/null || groupadd --system docker
getent group kvm >/dev/null || groupadd --system kvm
if id "$TARGET_USER" >/dev/null 2>&1; then
  usermod -aG docker,kvm "$TARGET_USER" || true
fi

# --- Abilitazione del servizio utente (se la sessione utente e' attiva) ---
if systemctl --user --machine="${TARGET_USER}@.host" enable docker-desktop.service >/dev/null 2>&1; then
  echo "==> Servizio utente docker-desktop abilitato per $TARGET_USER."
else
  echo "==> (Sessione utente non attiva al momento; abilitalo dopo il login con:"
  echo "      systemctl --user enable --now docker-desktop.service )"
fi

# --- Verifica finale -------------------------------------------------------
echo "==> Verifica:"
dpkg -s docker-desktop | grep -E '^(Package|Version|Status):'
docker --version
docker compose version || true
ls -l /opt/docker-desktop/bin/docker-desktop /usr/lib/systemd/user/docker-desktop.service

MARKER="/home/${TARGET_USER}/.docker-desktop-install.done"
touch "$MARKER"
chown "${TARGET_USER}:${TARGET_USER}" "$MARKER" 2>/dev/null || true

echo ""
echo "FATTO! Docker CLI + Docker Desktop installati."
echo "Prossimi passi (come utente $TARGET_USER):"
echo "  1) Logout/login (per attivare i gruppi docker+kvm)."
echo "  2) Avvio: systemctl --user start docker-desktop"
echo "     oppure aprire l'app 'Docker Desktop' dal menu applicazioni"
echo "     e completare la schermata iniziale (accettare i termini / uso personale)."
echo "  3) Test: docker run --rm hello-world"
