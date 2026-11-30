#!/usr/bin/env bash
set -euo pipefail

sdk=${ANDROID_HOME:?Set ANDROID_HOME to the Android SDK directory}
apt-get update
apt-get install -y --no-install-recommends \
  autoconf automake autopoint bison build-essential flex libtool \
  libtool-bin m4 meson nasm openjdk-21-jdk-headless patch patchelf \
  perl python3 zip

tools="$sdk/cmdline-tools/15859902"
if [ ! -x "$tools/bin/sdkmanager" ]; then
  mkdir -p "$(dirname "$tools")"
  scratch="$(mktemp -d "$(dirname "$tools")/.install.XXXXXX")"
  trap 'rm -rf "$scratch"' EXIT
  curl -fsSL https://dl.google.com/android/repository/commandlinetools-linux-15859902_latest.zip \
    -o "$scratch/tools.zip"
  echo "4e4c464f145a7512b57d088ac6c278c03c9eea610886b35a5e0804e74eedf583  $scratch/tools.zip" | sha256sum -c -
  unzip -q "$scratch/tools.zip" -d "$scratch"
  mv -T "$scratch/cmdline-tools" "$tools"
fi
if [ ! -x "$sdk/build-tools/36.0.0/aapt2" ] ||
   [ ! -f "$sdk/platforms/android-36/android.jar" ] ||
   [ ! -f "$sdk/ndk/30.0.16248370/source.properties" ]; then
  "$tools/bin/sdkmanager" --sdk_root="$sdk" --licenses < <(yes) >/dev/null
  "$tools/bin/sdkmanager" --sdk_root="$sdk" \
    'build-tools;36.0.0' 'platforms;android-36' 'ndk;30.0.16248370'
fi
