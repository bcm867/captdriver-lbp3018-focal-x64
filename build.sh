#!/usr/bin/env bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C
export LANG=C

apt-get update -qq
apt-get install -y -qq --no-install-recommends \
  ca-certificates git build-essential pkg-config \
  libcups2-dev libcupsimage2-dev cups-ppdc dpkg-dev binutils file >/dev/null

WORK=/tmp/build
mkdir -p "$WORK"
cd "$WORK"
git clone -q https://github.com/mounaiban/captdriver.git src
cd src
git checkout -q f2d2da812d8d5344030a1898a15d856d4f7a5c3b
git apply --ignore-space-change --ignore-whitespace /build/patches/0001-capt-status-decode-by-payload-size.patch
git apply --ignore-space-change --ignore-whitespace /build/patches/0002-ppd-1284-device-id.patch
echo "Applied patches cleanly to $(git rev-parse HEAD)"

CFLAGS="$(cups-config --cflags)"
LIBS="$(cups-config --image --libs)"
echo "CUPS CFLAGS: $CFLAGS"
echo "CUPS LIBS: $LIBS"
SRC_DIR="$WORK/src/src"
SOURCES="rastertocapt.c capt-command.c capt-status.c generic-ops.c printer.c paper.c hiscoa-common.c hiscoa-compress.c prn_lbp2900.c"
OBJ_FILES=""
for s in $SOURCES; do OBJ_FILES="$OBJ_FILES $SRC_DIR/$s"; done
# shellcheck disable=SC2086
gcc -O2 -g0 -std=c99 -Wall $CFLAGS -o "$WORK/rastertocapt" $OBJ_FILES $LIBS

mkdir -p "$WORK/ppd"
LC_ALL=C LC_NUMERIC=C ppdc -d "$WORK/ppd" "$SRC_DIR/canon-lbp.drv"
ls -l "$WORK/ppd"
test -f "$WORK/ppd/CanonLBP-3010-3018-3050.ppd"
grep -q '1284DeviceID.*LBP3010/LBP3018/LBP3050' "$WORK/ppd/CanonLBP-3010-3018-3050.ppd"

readelf -h "$WORK/rastertocapt"
readelf -d "$WORK/rastertocapt" | grep NEEDED || true
ldd "$WORK/rastertocapt"
GLIBCS="$(objdump -T "$WORK/rastertocapt" | grep -oE 'GLIBC_[0-9.]+' | sort -uV || true)"
echo "GLIBC versions required: $GLIBCS"
MAXGLIBC="$(echo "$GLIBCS" | tail -n 1 | sed 's/GLIBC_//')"
echo "Max GLIBC required: $MAXGLIBC"
dpkg --compare-versions "$MAXGLIBC" le "2.30"

for so in $(readelf -d "$WORK/rastertocapt" | awk '/NEEDED/{gsub(/\[|\]/,"",$5); print $5}'); do
  echo "Checking DT_NEEDED: $so"
  case "$so" in
    libc.so.6|libcups.so.2|libcupsimage.so.2|libm.so.6|ld-linux-x86-64.so.2) ;;
    *) echo "Unexpected DT_NEEDED library: $so" >&2; exit 1 ;;
  esac
done

VER="0.2.1.20260813-focal1"
PKG="captdriver"
STAGE="/tmp/pkgroot"
rm -rf "$STAGE"
mkdir -p "$STAGE/DEBIAN" "$STAGE/usr/lib/cups/filter" "$STAGE/usr/share/cups/model/captdriver" "$STAGE/usr/share/doc/captdriver"
install -m 0755 "$WORK/rastertocapt" "$STAGE/usr/lib/cups/filter/rastertocapt"
install -m 0644 "$WORK/ppd/"*.ppd "$STAGE/usr/share/cups/model/captdriver/"
cp "$WORK/src/COPYING" "$STAGE/usr/share/doc/captdriver/copyright"
cp "$WORK/src/README" "$STAGE/usr/share/doc/captdriver/README" || true

cat > "$STAGE/DEBIAN/control" <<EOF
Package: $PKG
Version: $VER
Section: net
Priority: optional
Architecture: amd64
Maintainer: Offline CAPT Builder <root@localhost>
Depends: libc6 (>= 2.14), libcups2 (>= 1.5)
Description: Open-source CAPT filter rastertocapt for Canon LBP printers (native x86_64)
 captdriver is an open-source CUPS raster filter (rastertocapt) for Canon CAPT
 laser printers. Native x86_64 build on Ubuntu 20.04 (focal, glibc 2.31) from
 mounaiban/captdriver 0.2.1-pr commit f2d2da8 plus CaramOS patches 0001 and 0002
 (status payload size decode fix and 1284DeviceID PPD fix).
 Supports LBP2900/3000, LBP3010/LBP3018/LBP3050, LBP3100/3108/3150, LBP6000/6018.
 Works via standard CUPS usb:// (libusb) backend without ccpd daemon.
EOF

(cd "$STAGE" && find . -type f ! -path './DEBIAN/*' -printf '%P\n' | sort | xargs -r md5sum > DEBIAN/md5sums)
find "$STAGE" -type d -exec chmod 0755 {} +
find "$STAGE/usr" -type f -exec chmod 0644 {} +
chmod 0755 "$STAGE/usr/lib/cups/filter/rastertocapt"

mkdir -p /build/dist
DEB_PATH="/build/dist/captdriver_${VER}_amd64.deb"
dpkg-deb --build "$STAGE" "$DEB_PATH"
echo "=== dpkg-deb info ==="
dpkg-deb -I "$DEB_PATH"
echo "=== dpkg-deb contents ==="
dpkg-deb -c "$DEB_PATH"

tar -czf /build/dist/captdriver-source-f2d2da8-patched.tar.gz -C "$WORK" src

echo "=== Container install & ldd verification ==="
dpkg -i "$DEB_PATH"
ldd /usr/lib/cups/filter/rastertocapt
ldd /usr/lib/cups/filter/rastertocapt | grep -q 'not found' && { echo 'ldd not found!' >&2; exit 1; } || true
dpkg -P captdriver
sha256sum /build/dist/*.deb /build/dist/*.tar.gz
