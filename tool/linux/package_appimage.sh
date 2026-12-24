#!/usr/bin/env bash
# Construit un AppImage x86_64 à partir du bundle Flutter Linux.
# Usage : tool/linux/package_appimage.sh VERSION RÉPERTOIRE_BUNDLE FICHIER.AppImage
set -euo pipefail
PATH="/usr/sbin:/sbin:${PATH}"

if [ "$#" -ne 3 ]; then
  echo "Usage : tool/linux/package_appimage.sh VERSION RÉPERTOIRE_BUNDLE FICHIER.AppImage" >&2
  exit 1
fi

VERSION="$1"
BUNDLE="$2"
OUTPUT="$3"

APPIMAGETOOL_VERSION="1.9.1"
APPIMAGETOOL_URL="https://github.com/AppImage/appimagetool/releases/download/${APPIMAGETOOL_VERSION}/appimagetool-x86_64.AppImage"
APPIMAGETOOL_SHA256="ed4ce84f0d9caff66f50bcca6ff6f35aae54ce8135408b3fa33abfc3cb384eb0"
RUNTIME_VERSION="20251108"
RUNTIME_URL="https://github.com/AppImage/type2-runtime/releases/download/${RUNTIME_VERSION}/runtime-x86_64"
RUNTIME_SHA256="2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d"

fail() {
  echo "$1" >&2
  exit 1
}

need() {
  command -v "$1" >/dev/null 2>&1 || fail "$1 manquant."
}

need awk
need basename
need chmod
need cp
need find
need head
need ldconfig
need ldd
need ln
need mkdir
need objdump
need readlink
need sha256sum

if [ ! -x "${BUNDLE}/podavio" ]; then
  fail "Bundle Linux introuvable : ${BUNDLE}/podavio"
fi

desktop="${BUNDLE}/share/applications/org.podavio.app.desktop"
icon="${BUNDLE}/share/icons/hicolor/scalable/apps/org.podavio.app.svg"
if [ ! -f "${desktop}" ] || [ ! -f "${icon}" ]; then
  fail "Le bundle n'a pas le fichier .desktop ou l'icône."
fi

# Bibliothèques laissées au système : liste AppImage, plus GTK/GLib/Wayland
# pour que le thème, les dialogues et le GPU restent ceux de l'hôte.
# linuxdeploy reprend la liste AppImage ; elle ne retire plus GTK, d'où
# ce script plutôt qu'un déploiement linuxdeploy sans exclusion.
excluded_lib() {
  local name="$1"
  case "${name}" in
    linux-vdso.so.1|linux-gate.so.1) return 0 ;;
    ld-linux.so.2|ld-linux-x86-64.so.2) return 0 ;;
    libanl.so.1|libBrokenLocale.so.1|libcidn.so.1) return 0 ;;
    libc.so.6|libdl.so.2|libm.so.6|libmvec.so.1) return 0 ;;
    libnss_compat.so.2|libnss_dns.so.2|libnss_files.so.2) return 0 ;;
    libnss_hesiod.so.2|libnss_nisplus.so.2|libnss_nis.so.2) return 0 ;;
    libpthread.so.0|libresolv.so.2|librt.so.1|libthread_db.so.1|libutil.so.1) return 0 ;;
    libstdc++.so.6|libgcc_s.so.1) return 0 ;;
    libGL.so.1|libEGL.so.1|libGLdispatch.so.0|libGLX.so.0|libOpenGL.so.0) return 0 ;;
    libdrm.so.2|libglapi.so.0|libgbm.so.1) return 0 ;;
    libxcb.so.1|libxcb-*.so.*|libX11.so.6|libX11-xcb.so.1|libX*.so.*) return 0 ;;
    libwayland-client.so.0|libwayland-*.so.*) return 0 ;;
    libasound.so.2|libjack.so.0|libpipewire-0.3.so.0|libpulse.so.0|libpulse-simple.so.0|libpulsecommon-*.so) return 0 ;;
    libfontconfig.so.1|libfreetype.so.6|libharfbuzz.so.0|libfribidi.so.0) return 0 ;;
    libcom_err.so.2|libexpat.so.1|libgpg-error.so.0|libICE.so.6|libSM.so.6) return 0 ;;
    libusb-1.0.so.0|libuuid.so.1|libz.so.1|libgmp.so.10) return 0 ;;
    libgtk-3.so.0|libgdk-3.so.0) return 0 ;;
    libglib-2.0.so.0|libgio-2.0.so.0|libgobject-2.0.so.0) return 0 ;;
    libgmodule-2.0.so.0|libgthread-2.0.so.0) return 0 ;;
    libpango-1.0.so.0|libpangocairo-1.0.so.0|libpangoft2-1.0.so.0) return 0 ;;
    libcairo.so.2|libcairo-gobject.so.2|libcairo-script-interpreter.so.2) return 0 ;;
    libgdk_pixbuf-2.0.so.0|libatk-1.0.so.0|libatk-bridge-2.0.so.0|libatspi.so.0) return 0 ;;
    libepoxy.so.0|libdbus-1.so.3|libudev.so.1) return 0 ;;
    libxkbcommon.so.0|libxkbcommon-x11.so.0) return 0 ;;
    libva.so.2|libva-*.so.*|libvdpau.so.1) return 0 ;;
    libvulkan.so.1|libOpenCL.so.1|libcuda.so.1|libnvidia-*.so.*) return 0 ;;
    libdecor-0.so.0) return 0 ;;
  esac
  return 1
}

soname_of() {
  local file="$1"
  local soname
  soname="$(objdump -p "${file}" 2>/dev/null | awk '/SONAME/ { print $2; exit }')"
  if [ -n "${soname}" ]; then
    printf '%s\n' "${soname}"
  else
    basename "${file}"
  fi
}

is_elf() {
  local file="$1"
  [ -f "${file}" ] || return 1
  objdump -f "${file}" >/dev/null 2>&1
}

resolve_libmpv() {
  local name path
  for name in libmpv.so.2 libmpv.so.1 libmpv.so; do
    path="$(ldconfig -p 2>/dev/null | awk -v n="${name}" '$1 == n { print $NF; exit }')"
    if [ -n "${path}" ] && [ -e "${path}" ]; then
      printf '%s\n' "${path}"
      return 0
    fi
  done
  path="$(find /usr/lib /usr/lib64 /lib /lib64 \( -name 'libmpv.so.*' -o -name 'libmpv.so' \) 2>/dev/null | head -n 1 || true)"
  if [ -n "${path}" ] && [ -e "${path}" ]; then
    printf '%s\n' "${path}"
    return 0
  fi
  return 1
}

download_checked() {
  local url="$1"
  local dest="$2"
  local sha="$3"
  local label="$4"
  if [ -f "${dest}" ] && echo "${sha}  ${dest}" | sha256sum --check --status; then
    return 0
  fi
  need curl
  mkdir -p "$(dirname "${dest}")"
  curl -fsSL --retry 3 --retry-delay 2 -o "${dest}.part" "${url}"
  if ! echo "${sha}  ${dest}.part" | sha256sum --check --status; then
    rm -f "${dest}.part"
    fail "Empreinte SHA-256 incorrecte pour ${label}."
  fi
  mv "${dest}.part" "${dest}"
}

work="$(mktemp -d "${TMPDIR:-/tmp}/podavio-appimage.XXXXXX")"
cleanup() {
  rm -rf "${work}"
}
trap cleanup EXIT

appdir="${work}/AppDir"
libdir="${appdir}/usr/lib"
mkdir -p "${appdir}/usr" "${libdir}"
cp -a "${BUNDLE}/." "${appdir}/usr/"
chmod 755 "${appdir}/usr/podavio"

# media_kit charge libmpv avec dlopen : ldd du binaire ne la voit pas.
mpv_path="$(resolve_libmpv)" || fail "libmpv introuvable. Installez libmpv-dev."
mpv_real="$(readlink -f "${mpv_path}")"
mpv_soname="$(soname_of "${mpv_real}")"
cp -L "${mpv_real}" "${libdir}/${mpv_soname}"
if [ ! -e "${libdir}/libmpv.so" ]; then
  ln -s "${mpv_soname}" "${libdir}/libmpv.so"
fi

declare -A seen=()
queue=()

enqueue_elf() {
  local file="$1"
  local key
  key="$(readlink -f "${file}")"
  if [ -n "${seen[${key}]:-}" ]; then
    return 0
  fi
  seen["${key}"]=1
  queue+=("${file}")
}

enqueue_elf "${appdir}/usr/podavio"
while IFS= read -r -d '' elf; do
  enqueue_elf "${elf}"
done < <(find "${appdir}/usr" -type f -print0)

copied=0
while [ "${#queue[@]}" -gt 0 ]; do
  current="${queue[0]}"
  queue=("${queue[@]:1}")
  is_elf "${current}" || continue
  while IFS= read -r dep; do
    [ -n "${dep}" ] || continue
    [ -e "${dep}" ] || continue
    base="$(basename "${dep}")"
    if excluded_lib "${base}"; then
      continue
    fi
    dest_name="$(soname_of "${dep}")"
    if excluded_lib "${dest_name}"; then
      continue
    fi
    dest="${libdir}/${dest_name}"
    if [ ! -e "${dest}" ]; then
      cp -L "${dep}" "${dest}"
      chmod 644 "${dest}"
      copied=$((copied + 1))
    fi
    enqueue_elf "${dest}"
  done < <(
    LD_LIBRARY_PATH="${libdir}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}" \
      ldd "${current}" 2>/dev/null \
      | awk '/=> \// { print $3 } $1 ~ /^\// { print $1 }'
  )
done

if [ ! -e "${libdir}/${mpv_soname}" ]; then
  fail "libmpv n'a pas été copiée dans l'AppDir."
fi

while IFS= read -r -d '' bundled; do
  base="$(basename "${bundled}")"
  if excluded_lib "${base}"; then
    fail "Bibliothèque système copiée par erreur : ${base}"
  fi
done < <(find "${libdir}" -maxdepth 1 -type f -print0)

cat > "${appdir}/AppRun" <<'EOF'
#!/bin/sh
set -eu
HERE="$(CDPATH= cd -- "$(dirname "$0")" && pwd)"
export LD_LIBRARY_PATH="${HERE}/usr/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
if [ -z "${LIBMPV_LIBRARY_PATH:-}" ]; then
  for candidate in \
    "${HERE}/usr/lib/libmpv.so" \
    "${HERE}/usr/lib/libmpv.so.2" \
    "${HERE}/usr/lib/libmpv.so.1"
  do
    if [ -e "${candidate}" ]; then
      LIBMPV_LIBRARY_PATH="${candidate}"
      export LIBMPV_LIBRARY_PATH
      break
    fi
  done
fi
exec "${HERE}/usr/podavio" "$@"
EOF
chmod 755 "${appdir}/AppRun"

cp "${desktop}" "${appdir}/org.podavio.app.desktop"
cp "${icon}" "${appdir}/org.podavio.app.svg"
if [ ! -e "${appdir}/.DirIcon" ]; then
  ln -s org.podavio.app.svg "${appdir}/.DirIcon"
fi

cache_dir="${XDG_CACHE_HOME:-${HOME}/.cache}/podavio-appimage"
tool="${APPIMAGETOOL:-${cache_dir}/appimagetool-${APPIMAGETOOL_VERSION}-x86_64.AppImage}"
runtime="${cache_dir}/runtime-${RUNTIME_VERSION}-x86_64"
if [ -z "${APPIMAGETOOL:-}" ]; then
  download_checked "${APPIMAGETOOL_URL}" "${tool}" "${APPIMAGETOOL_SHA256}" "appimagetool ${APPIMAGETOOL_VERSION}"
  chmod 755 "${tool}"
else
  [ -x "${tool}" ] || fail "APPIMAGETOOL introuvable : ${tool}"
fi
download_checked "${RUNTIME_URL}" "${runtime}" "${RUNTIME_SHA256}" "type2-runtime ${RUNTIME_VERSION}"

mkdir -p "$(dirname "${OUTPUT}")"
rm -f "${OUTPUT}"
# Les runners GitHub n'ont pas FUSE : extraire l'outil au lieu de le monter.
export APPIMAGE_EXTRACT_AND_RUN=1
ARCH=x86_64 "${tool}" --appimage-extract-and-run --no-appstream --runtime-file "${runtime}" "${appdir}" "${OUTPUT}"
chmod 755 "${OUTPUT}"
echo "AppImage ${OUTPUT} (${VERSION}, ${copied} bibliothèques ajoutées, libmpv ${mpv_soname})"
