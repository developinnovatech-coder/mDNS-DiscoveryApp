#!/usr/bin/env bash
# =============================================================================
# Installation Flutter SDK + Android CMDLINE-TOOLS (Ubuntu 22.04 / 24.04)
# Projet : SatBridge Discovery (mobile_flutter)
# Usage :
#   1) LIRE CE SCRIPT AVANT EXECUTION.
#   2) chmod +x install_flutter_android_ubuntu.sh
#   3) ./install_flutter_android_ubuntu.sh
#
# Ce script n'installe RIEN de global sauf paquets apt listés ci-dessous.
# Tout le reste est mis dans $HOME/Dev et $HOME/Android (aucun sudo nécessaire
# après les paquets apt).
# =============================================================================
set -euo pipefail

FLUTTER_VERSION="3.22.3"
ANDROID_CMDLINE_VER="11076708"
ANDROID_PLATFORM="android-34"
ANDROID_BUILDTOOLS="34.0.0"
ANDROID_NDK="25.1.8937393"

FLUTTER_HOME="${FLUTTER_HOME:-$HOME/Dev/flutter}"
ANDROID_HOME="${ANDROID_HOME:-$HOME/Android/Sdk}"

BASHRC="$HOME/.bashrc"
mkdir -p "$HOME/Dev"

log()  { printf '\033[1;36m==> %s\033[0m\n' "$*" >&2; }
ok()   { printf '\033[1;32m✔  %s\033[0m\n'   "$*" >&2; }
warn() { printf '\033[1;33m!  %s\033[0m\n'   "$*" >&2; }

# ---------------------------------------------------------------------------
# 1) Paquets apt système (sudo demande le mot de passe interactif)
# ---------------------------------------------------------------------------
log "[1/6] Installation des dépendances apt (openjdk-17, outils de build)"
if ! command -v java >/dev/null 2>&1 || \
   ! java -version 2>&1 | head -1 | grep -qE 'version "17|version "21'; then
  sudo apt-get update -y
  sudo apt-get install -y --no-install-recommends \
    curl wget git ca-certificates unzip zip xz-utils \
    lib32stdc++6 libgl1-mesa-glx \
    openjdk-17-jdk-headless \
    clang cmake ninja-build pkg-config
else
  ok "Java déjà installé : $(java -version 2>&1 | head -1)"
fi
export JAVA_HOME="$(dirname "$(dirname "$(readlink -f "$(command -v java)")")")"
ok "JAVA_HOME=$JAVA_HOME"

# ---------------------------------------------------------------------------
# 2) Flutter SDK
# ---------------------------------------------------------------------------
log "[2/6] Téléchargement / installation Flutter SDK v$FLUTTER_VERSION"
if [ -x "$FLUTTER_HOME/bin/flutter" ]; then
  ok "Flutter SDK déjà présent dans $FLUTTER_HOME"
else
  FLUTTER_TARBALL="flutter_linux_${FLUTTER_VERSION}-stable.tar.xz"
  FLUTTER_URL="https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/$FLUTTER_TARBALL"
  DOWNLOAD_DIR="$(mktemp -d)"
  trap 'rm -rf "$DOWNLOAD_DIR"' RETURN
  ( cd "$DOWNLOAD_DIR"
    wget -O "$FLUTTER_TARBALL" "$FLUTTER_URL"
    tar -xf "$FLUTTER_TARBALL" -C "$HOME/Dev"
  )
  ok "Flutter SDK déployé : $($FLUTTER_HOME/bin/flutter --version --machine | head -c 200)..."
fi

# ---------------------------------------------------------------------------
# 3) Android SDK commandline-tools
# ---------------------------------------------------------------------------
log "[3/6] Android SDK commandline-tools (version $ANDROID_CMDLINE_VER)"
mkdir -p "$ANDROID_HOME/cmdline-tools"
if [ -x "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" ]; then
  ok "sdkmanager déjà présent"
else
  TOOLS_ZIP="commandlinetools-linux-${ANDROID_CMDLINE_VER}_latest.zip"
  URL="https://dl.google.com/android/repository/$TOOLS_ZIP"
  TMPDIR2="$(mktemp -d)"
  trap 'rm -rf "$TMPDIR2"' RETURN
  ( cd "$TMPDIR2"
    wget -O "$TOOLS_ZIP" "$URL"
    unzip -q "$TOOLS_ZIP"
    mv cmdline-tools "$ANDROID_HOME/cmdline-tools/latest"
  )
  ok "sdkmanager installé"
fi

export PATH="$FLUTTER_HOME/bin:$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH"

# ---------------------------------------------------------------------------
# 4) Plateformes / build-tools / NDK Android
# ---------------------------------------------------------------------------
log "[4/6] Téléchargement plateformes Android $ANDROID_PLATFORM, build-tools $ANDROID_BUILDTOOLS, NDK $ANDROID_NDK"
yes | sdkmanager --licenses >/dev/null || warn "sdkmanager --licenses a retourné un warning non bloquant"
sdkmanager --install \
  "platforms;$ANDROID_PLATFORM" \
  "build-tools;$ANDROID_BUILDTOOLS" \
  "platform-tools" \
  "ndk;$ANDROID_NDK"
ok "SDK Android prêt"

# ---------------------------------------------------------------------------
# 5) Flutter config -> Android SDK
# ---------------------------------------------------------------------------
log "[5/6] Rattachement Flutter <-> Android SDK"
flutter config --android-sdk "$ANDROID_HOME" --no-analytics >/dev/null 2>&1 || true
yes | flutter doctor --android-licenses >/dev/null 2>&1 || true

# ---------------------------------------------------------------------------
# 6) Variables d'environnement persistantes
# ---------------------------------------------------------------------------
log "[6/6] Ajout chemins dans ~/.bashrc"
append_if_missing() {
  local key="$1"; shift
  local line="$1"; shift
  if ! grep -Fq "$key" "$BASHRC" 2>/dev/null; then
    printf '%s\n' "$line" >> "$BASHRC"
    ok "+ $line"
  else
    ok "déjà présent : $key"
  fi
}
append_if_missing "FLUTTER_HOME="        "export FLUTTER_HOME=\"$FLUTTER_HOME\""
append_if_missing "ANDROID_HOME="        "export ANDROID_HOME=\"$ANDROID_HOME\""
append_if_missing "PATH=\"\$FLUTTER_HOME"  'export PATH="$FLUTTER_HOME/bin:$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH"'

# ---------------------------------------------------------------------------
# Résumé final
# ---------------------------------------------------------------------------
printf '\n\033[1;36m%s\033[0m\n' '==================================================================='
printf '\033[1;32m%s\033[0m\n' 'Installation terminée.'
printf '\033[1;36m%s\033[0m\n' '==================================================================='
printf '\n\033[1mPour charger les nouveaux PATH DANS CE TERMINAL :\033[0m\n'
printf '  source ~/.bashrc\n\n'
printf '\033[1mVérifier l\'installation :\033[0m\n'
printf '  flutter doctor -v\n\n'
printf '\033[1mPuis générer le projet Flutter Android (Gradle wrapper, local.properties, etc.) :\033[0m\n'
printf '  cd %s\n' "$(dirname "$0")"
printf '  flutter create --platforms=android --project-name=satbridge_discovery .\n\n'
printf '\033[1mEt enfin build APK debug :\033[0m\n'
printf '  flutter pub get\n'
printf '  flutter build apk --debug\n'
