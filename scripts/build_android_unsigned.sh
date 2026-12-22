#!/usr/bin/env bash
set -euo pipefail

if [[ $# -gt 1 || ( $# == 1 && "$1" != "--bundle" ) ]]; then
  echo "Usage: bash scripts/build_android_unsigned.sh [--bundle]" >&2
  exit 64
fi

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
export GEMSNOTE_UNSIGNED_RELEASE=true
export TZ=UTC
export LC_ALL=C.UTF-8
export SOURCE_DATE_EPOCH="$(git show -s --format=%ct HEAD)"

version_line="$(sed -n 's/^version: \([0-9][0-9.]*\)+\([0-9][0-9]*\)$/\1 \2/p' pubspec.yaml)"
if [[ -z "$version_line" ]]; then
  echo "Missing application version in pubspec.yaml" >&2
  exit 1
fi
read -r version build_number <<< "$version_line"
sdk_root="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
tools="$sdk_root/build-tools/36.0.0"
if [[ -z "$sdk_root" || ! -x "$tools/aapt" || ! -x "$tools/zipalign" ]]; then
  echo "Set ANDROID_HOME or ANDROID_SDK_ROOT to an SDK with build-tools 36.0.0." >&2
  exit 1
fi

flutter pub get --enforce-lockfile
# Retain Flutter's release plugin registration step.
flutter build apk --release --build-name "$version" --build-number "$build_number"
git diff --exit-code -- pubspec.lock

apk=build/app/outputs/flutter-apk/app-release.apk
badging="$("$tools/aapt" dump badging "$apk")"
actual_version=$(sed -n "s/^package:.*versionName='\([^']*\)'.*/\1/p" <<< "$badging")
actual_build=$(sed -n "s/^package:.*versionCode='\([^']*\)'.*/\1/p" <<< "$badging")
if [[ "$actual_version" != "$version" || "$actual_build" != "$build_number" ]]; then
  echo "APK version mismatch: $actual_version+$actual_build" >&2
  exit 1
fi

mkdir -p unsigned
"$tools/zipalign" -P 16 -f 4 "$apk" unsigned/app-release.apk
sha256sum unsigned/app-release.apk
if [[ "${1:-}" == "--bundle" ]]; then
  flutter build appbundle --release --build-name "$version" --build-number "$build_number"
  git diff --exit-code -- pubspec.lock
  cp build/app/outputs/bundle/release/app-release.aab unsigned/app-release.aab
fi
