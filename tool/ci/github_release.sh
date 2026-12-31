#!/usr/bin/env sh
# Release lancée par .github/workflows/release.yml
# quand develop est fusionné dans main par un commit de merge.
# Une bêta (.github/workflows/beta.yml) compile la ref choisie (develop par défaut)
# et dépose l'artefact sur le run, sans publier de release.
set -eu

ROOT="$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)"
cd "${ROOT}"

VERSION="${PODAVIO_RELEASE_VERSION:-}"
SHA_FULL="${GITHUB_SHA:-$(git rev-parse HEAD)}"
SHA="$(printf '%s' "${SHA_FULL}" | cut -c1-7)"

fail() {
  echo "$1" >&2
  exit 1
}

changelog_version() {
  python3 - <<'PY'
from pathlib import Path
import re
text = Path("CHANGELOG.md").read_text(encoding="utf-8")
heading = re.compile(r"^[0-9]{4}\.[0-9]+\.[0-9]+$")
for line in text.splitlines():
    if not line.startswith("## "):
        continue
    title = line[3:].strip()
    if title == "Non publié":
        continue
    title = title.split(" - ", 1)[0].strip("[]")
    if heading.fullmatch(title):
        print(title)
        raise SystemExit(0)
raise SystemExit("CHANGELOG.md n'a pas de titre ## AAAA.M.N à publier.")
PY
}

carry_published() {
  top="$(python3 tool/changelog.py top)"
  if [ -z "${top}" ]; then
    return 0
  fi
  if ! gh release view "${top}" >/dev/null 2>&1; then
    return 0
  fi
  gh release view "${top}" --json body --jq .body > published-notes.md
  TZ=Europe/Paris python3 tool/changelog.py carry published-notes.md
  rm -f published-notes.md
}

prepare_release_notes() {
  carry_published
  TZ=Europe/Paris python3 tool/changelog.py collect
  VERSION="$(changelog_version)"
  python3 tool/changelog.py check "${VERSION}"
  python3 tool/changelog.py notes "${VERSION}" > release-notes.md
}

build_ids() {
  # $1 : windows, seulement pour build-windows. Android, Wear et Linux
  # n'utilisent que le code de version Android.
  if [ "${1:-}" = "windows" ]; then
    ids="$(python3 tool/changelog.py build-ids --windows "${VERSION}")"
    WINDOWS="$(printf '%s\n' "${ids}" | sed -n '2p')"
    [ -n "${WINDOWS}" ] || fail "Numéro Windows vide pour ${VERSION}."
  else
    ids="$(python3 tool/changelog.py build-ids "${VERSION}")"
  fi
  BUILD="$(printf '%s\n' "${ids}" | sed -n '1p')"
  [ -n "${BUILD}" ] || fail "Numéro Android vide pour ${VERSION}."
}

defines() {
  printf '%s\n' \
    --build-name="${VERSION}" \
    --build-number="${BUILD}" \
    --dart-define=PODAVIO_VERSION="${VERSION}" \
    --dart-define=GITLAB_COMMIT_SHA="${SHA}"
  if [ -n "${SENTRY_DSN:-}" ]; then
    printf '%s\n' --dart-define=SENTRY_DSN="${SENTRY_DSN}"
  fi
}

upload_symbols() {
  if [ -z "${SENTRY_AUTH_TOKEN:-}" ]; then
    echo "SENTRY_AUTH_TOKEN absent : symboles non envoyés."
    return 0
  fi
  dart run sentry_dart_plugin
}

case "${1:-}" in
  gate)
    if ! git rev-parse --verify -q HEAD^2 >/dev/null; then
      echo "Pas un commit de fusion. Pas de release."
      echo "release=false" >> "${GITHUB_OUTPUT:?}"
      exit 0
    fi
    git fetch origin develop
    second="$(git rev-parse HEAD^2)"
    develop="$(git rev-parse origin/develop)"
    if [ "${second}" != "${develop}" ]; then
      echo "Le second parent n'est pas develop. Pas de release."
      echo "release=false" >> "${GITHUB_OUTPUT:?}"
      exit 0
    fi
    prepare_release_notes
    remote="$(git ls-remote --tags origin "refs/tags/${VERSION}" | awk 'END { print $1 }')"
    if [ -n "${remote}" ] && [ "${remote}" != "${SHA_FULL}" ]; then
      if gh release view "${VERSION}" >/dev/null 2>&1; then
        echo "La release ${VERSION} est déjà publiée."
        echo "release=false" >> "${GITHUB_OUTPUT:?}"
        exit 0
      fi
      fail "Le tag ${VERSION} existe déjà et pointe vers un autre commit, sans release GitHub."
    fi
    if [ "${remote}" = "${SHA_FULL}" ]; then
      echo "Le tag ${VERSION} est déjà sur ce commit."
      echo "release=false" >> "${GITHUB_OUTPUT:?}"
      exit 0
    fi
    echo "release=true" >> "${GITHUB_OUTPUT:?}"
    echo "version=${VERSION}" >> "${GITHUB_OUTPUT:?}"
    echo "sha=${SHA_FULL}" >> "${GITHUB_OUTPUT:?}"
    echo "Release ${VERSION} pour ${SHA}."
    ;;

  beta)
    # HEAD est la ref cochée par le job gate (develop si l'entrée est laissée vide).
    SHA_FULL="$(git rev-parse HEAD)"
    SHA="$(printf '%s' "${SHA_FULL}" | cut -c1-7)"
    top="$(python3 tool/changelog.py top)"
    [ -n "${top}" ] || fail "CHANGELOG.md n'a pas de version."
    pre="$(gh release view "${top}" --json isPrerelease --jq .isPrerelease 2>/dev/null || true)"
    released_flag=""
    if [ "${pre}" = "false" ]; then
      released_flag="--released"
    fi
    case "${PODAVIO_BUILD_TARGET:-}" in
      android-arm64|android-armeabi-v7a|android-x86_64|android-universal|android-wear|linux|windows) ;;
      *) fail "Cible inconnue : ${PODAVIO_BUILD_TARGET:-}." ;;
    esac
    # L'API ne permet pas de renommer le run : PATCH répond 404.
    # Le numéro se lit sur les artefacts déjà déposés, podavio-AAAA.M.N-beta.K-cible.
    # displayTitle vaut « cible · ref » : beta-tag n'y cherche que AAAA.M.N-beta.K.
    titles="$(gh run list --workflow beta.yml --limit 100 --json displayTitle --jq '.[].displayTitle' 2>/dev/null || true)"
    artifacts=""
    if [ -n "${GITHUB_REPOSITORY:-}" ]; then
      artifacts="$(gh api --paginate "repos/${GITHUB_REPOSITORY}/actions/artifacts?per_page=100" --jq '.artifacts[].name' 2>/dev/null || true)"
    fi
    # shellcheck disable=SC2086
    VERSION="$(python3 tool/changelog.py beta-tag --today "$(TZ=Europe/Paris date +%F)" ${released_flag} --tags "${titles} ${artifacts}")"
    [ -n "${VERSION}" ] || fail "Nom de bêta vide."
    echo "version=${VERSION}" >> "${GITHUB_OUTPUT:?}"
    echo "sha=${SHA_FULL}" >> "${GITHUB_OUTPUT:?}"
    echo "Bêta ${VERSION} (${PODAVIO_BUILD_TARGET}) pour ${SHA}."
    ;;

  manual)
    [ -n "${PODAVIO_RUN_ID:-}" ] || fail "PODAVIO_RUN_ID manquant."
    sha="$(gh run view "${PODAVIO_RUN_ID}" --json headSha --jq .headSha)"
    [ -n "${sha}" ] || fail "Run ${PODAVIO_RUN_ID} introuvable."
    git fetch origin "${sha}"
    git checkout --detach "${sha}"
    prepare_release_notes
    echo "release=true" >> "${GITHUB_OUTPUT:?}"
    echo "version=${VERSION}" >> "${GITHUB_OUTPUT:?}"
    echo "sha=${sha}" >> "${GITHUB_OUTPUT:?}"
    echo "Publication manuelle ${VERSION} depuis ${sha}."
    ;;

  keystore)
    [ -n "${ANDROID_KEYSTORE_BASE64:-}" ] || fail "Secret ANDROID_KEYSTORE_BASE64 manquant."
    [ -n "${ANDROID_KEYSTORE_PASSWORD:-}" ] || fail "Secret ANDROID_KEYSTORE_PASSWORD manquant."
    [ -n "${ANDROID_KEY_PASSWORD:-}" ] || fail "Secret ANDROID_KEY_PASSWORD manquant."
    [ -n "${ANDROID_KEY_ALIAS:-}" ] || fail "Secret ANDROID_KEY_ALIAS manquant."
    printf '%s' "${ANDROID_KEYSTORE_BASE64}" | base64 -d > android/upload-keystore.jks
    umask 077
    cat > android/key.properties <<EOF
storePassword=${ANDROID_KEYSTORE_PASSWORD}
keyPassword=${ANDROID_KEY_PASSWORD}
keyAlias=${ANDROID_KEY_ALIAS}
storeFile=upload-keystore.jks
EOF
    ;;

  build-android)
    # Compile le pont montre dans l’APK téléphone, et le module :wear
    # quand la cible est la release complète ou la montre.
    export ORG_GRADLE_PROJECT_podavioWear=true
    [ -n "${VERSION}" ] || fail "PODAVIO_RELEASE_VERSION manquant."
    [ -f android/key.properties ] || fail "android/key.properties manquant."
    [ -f android/upload-keystore.jks ] || fail "android/upload-keystore.jks manquant."
    build_ids
    mkdir -p dist/android
    target="${PODAVIO_BUILD_TARGET:-all}"
    case "${target}" in
      all)
        # shellcheck disable=SC2046
        flutter build apk --release $(defines)
        # shellcheck disable=SC2046
        flutter build apk --release --split-per-abi $(defines)
        cp build/app/outputs/flutter-apk/app-release.apk \
          "dist/android/podavio-${VERSION}-android-universal.apk"
        cp build/app/outputs/flutter-apk/app-armeabi-v7a-release.apk \
          "dist/android/podavio-${VERSION}-android-armeabi-v7a.apk"
        cp build/app/outputs/flutter-apk/app-arm64-v8a-release.apk \
          "dist/android/podavio-${VERSION}-android-arm64-v8a.apk"
        cp build/app/outputs/flutter-apk/app-x86_64-release.apk \
          "dist/android/podavio-${VERSION}-android-x86_64.apk"
        export PODAVIO_VERSION_NAME="${VERSION}"
        export PODAVIO_VERSION_CODE="${BUILD}"
        ( cd android && ./gradlew :wear:assembleRelease )
        cp build/wear/outputs/apk/release/wear-release.apk \
          "dist/android/podavio-${VERSION}-android-wear.apk"
        ;;
      android-arm64)
        # shellcheck disable=SC2046
        flutter build apk --release --split-per-abi --target-platform android-arm64 $(defines)
        cp build/app/outputs/flutter-apk/app-arm64-v8a-release.apk \
          "dist/android/podavio-${VERSION}-android-arm64-v8a.apk"
        ;;
      android-armeabi-v7a)
        # shellcheck disable=SC2046
        flutter build apk --release --split-per-abi --target-platform android-arm $(defines)
        cp build/app/outputs/flutter-apk/app-armeabi-v7a-release.apk \
          "dist/android/podavio-${VERSION}-android-armeabi-v7a.apk"
        ;;
      android-x86_64)
        # shellcheck disable=SC2046
        flutter build apk --release --split-per-abi --target-platform android-x64 $(defines)
        cp build/app/outputs/flutter-apk/app-x86_64-release.apk \
          "dist/android/podavio-${VERSION}-android-x86_64.apk"
        ;;
      android-universal)
        # shellcheck disable=SC2046
        flutter build apk --release $(defines)
        cp build/app/outputs/flutter-apk/app-release.apk \
          "dist/android/podavio-${VERSION}-android-universal.apk"
        ;;
      android-wear)
        export PODAVIO_VERSION_NAME="${VERSION}"
        export PODAVIO_VERSION_CODE="${BUILD}"
        ( cd android && ./gradlew :wear:assembleRelease )
        cp build/wear/outputs/apk/release/wear-release.apk \
          "dist/android/podavio-${VERSION}-android-wear.apk"
        ;;
      *)
        fail "Cible Android inconnue : ${target}."
        ;;
    esac
    PODAVIO_STORE_PASS="$(sed -n 's/^storePassword=//p' android/key.properties | head -1)"
    export PODAVIO_STORE_PASS
    expected="$(
      keytool -list -v -keystore android/upload-keystore.jks \
        -storepass:env PODAVIO_STORE_PASS 2>/dev/null \
        | sed -n 's/^[[:space:]]*SHA256: //p' | head -1 | tr -d ':' | tr 'A-F' 'a-f'
    )"
    unset PODAVIO_STORE_PASS
    [ -n "${expected}" ] || fail "Impossible de lire l'empreinte du keystore."
    apksigner="$(find "${ANDROID_HOME:-$ANDROID_SDK_ROOT}/build-tools" -name apksigner -type f | sort | tail -1)"
    [ -n "${apksigner}" ] || fail "apksigner introuvable."
    for apk in dist/android/podavio-"${VERSION}"-android-*.apk; do
      actual="$(
        "${apksigner}" verify --print-certs "${apk}" \
          | sed -n 's/.*SHA-256 digest: //p' | head -1 | tr 'A-F' 'a-f'
      )"
      [ "${actual}" = "${expected}" ] || fail "Signature incorrecte : ${apk}"
    done
    if [ "${target}" != "android-wear" ]; then
      upload_symbols
    fi
    ;;

  build-linux)
    [ -n "${VERSION}" ] || fail "PODAVIO_RELEASE_VERSION manquant."
    build_ids
    # shellcheck disable=SC2046
    flutter build linux --release $(defines)
    mkdir -p dist/linux
    tool/linux/package_appimage.sh "${VERSION}" build/linux/x64/release/bundle \
      "dist/linux/podavio-${VERSION}-x86_64.AppImage"
    upload_symbols
    ;;

  build-windows)
    [ -n "${VERSION}" ] || fail "PODAVIO_RELEASE_VERSION manquant."
    build_ids windows
    flutter config --enable-windows-desktop
    # shellcheck disable=SC2046
    flutter build windows --release $(defines)
    source="$(cygpath -w "${PWD}/build/windows/x64/runner/Release")"
    msi_version="${WINDOWS}"
    dotnet tool install --global wix --version 7.0.1
    export PATH="${HOME}/.dotnet/tools:${PATH}"
    mkdir -p dist/windows
    # WiX 7 refuse de démarrer sans cet accord. En dessous de 10 000 $
    # de revenu annuel, la redevance de maintenance ne s’applique pas.
    wix build windows/installer/podavio.wxs \
      -acceptEula wix7 \
      -arch x64 \
      -d "ProductVersion=${msi_version}" \
      -d "SourceDir=${source}" \
      -o "dist/windows/podavio-${VERSION}-windows-x64.msi"
    stage="${PWD}/dist/windows/podavio-${VERSION}-windows-x64"
    rm -rf "${stage}" "${stage}.zip"
    cp -a "${PWD}/build/windows/x64/runner/Release" "${stage}"
    # Compress-Archive lit un chemin Windows. Git Bash laisse /d/a/...,
    # que PowerShell transforme en \d\a\... et ne trouve pas.
    stage_win="$(cygpath -w "${stage}")"
    powershell.exe -NoProfile -Command \
      "Compress-Archive -LiteralPath '${stage_win}' -DestinationPath '${stage_win}.zip' -Force"
    rm -rf "${stage}"
    upload_symbols
    ;;

  publish)
    [ -n "${VERSION}" ] || fail "PODAVIO_RELEASE_VERSION manquant."
    if [ -z "${GH_TOKEN:-}" ] && [ -n "${GITHUB_TOKEN:-}" ]; then
      export GH_TOKEN="${GITHUB_TOKEN}"
    fi
    [ -n "${GH_TOKEN:-}" ] || fail "GH_TOKEN manquant."
    if [ -f release-notes.md ]; then
      notes="$(cat release-notes.md)"
    else
      python3 tool/changelog.py check "${VERSION}"
      notes="$(python3 tool/changelog.py notes "${VERSION}")"
    fi
    if ! git rev-parse -q --verify "refs/tags/${VERSION}" >/dev/null; then
      git -c user.name="neosis91" -c user.email="bertrand.jaunet@posteo.net" \
        tag -a "${VERSION}" -m "Podavio ${VERSION}"
    fi
    git push origin "refs/tags/${VERSION}"
    if gh release view "${VERSION}" >/dev/null 2>&1; then
      echo "Release GitHub ${VERSION} déjà présente."
    else
      prerelease=""
      case "${VERSION}" in
        *-beta.*) prerelease="--prerelease" ;;
      esac
      set --
      missing=0
      for spec in \
        "dist/android/podavio-${VERSION}-android-universal.apk#APK universel" \
        "dist/android/podavio-${VERSION}-android-armeabi-v7a.apk#APK armeabi-v7a" \
        "dist/android/podavio-${VERSION}-android-arm64-v8a.apk#APK arm64-v8a" \
        "dist/android/podavio-${VERSION}-android-x86_64.apk#APK x86_64" \
        "dist/android/podavio-${VERSION}-android-wear.apk#APK Wear OS" \
        "dist/linux/podavio-${VERSION}-x86_64.AppImage#Linux x86_64 (.AppImage)" \
        "dist/windows/podavio-${VERSION}-windows-x64.msi#Windows x64 (.msi)" \
        "dist/windows/podavio-${VERSION}-windows-x64.zip#Windows x64 (.zip)"
      do
        file="${spec%%#*}"
        if [ -f "${file}" ]; then
          set -- "$@" "${spec}"
        else
          echo "Absent : ${file}" >&2
          missing=1
        fi
      done
      case "${VERSION}" in
        *-beta.*) ;;
        *) [ "${missing}" -eq 0 ] || fail "Des fichiers de release manquent." ;;
      esac
      [ "$#" -gt 0 ] || fail "Aucun fichier à publier."
      # shellcheck disable=SC2086
      gh release create "${VERSION}" \
        ${prerelease} \
        --title "Podavio ${VERSION}" \
        --notes "${notes}" \
        "$@"
    fi
    echo "Release ${VERSION} publiée."
    ;;

  *)
    fail "Usage : tool/ci/github_release.sh gate|beta|manual|keystore|build-android|build-linux|build-windows|publish"
    ;;
esac
