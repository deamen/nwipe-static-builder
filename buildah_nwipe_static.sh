#!/bin/bash
set -e

# Create output directory
mkdir -p out
# Set default architecture to amd64 if not provided
ARCH=${1:-${ARCH:-amd64}}

NWIPE_VERSION=${NWIPE_VERSION:-0.43}
PARTED_VERSION=${PARTED_VERSION:-3.8}
LIBNVME_VERSION=${LIBNVME_VERSION:-1.16.2}
LIBNVME_SHA256=${LIBNVME_SHA256:-1d850d5a871559abf641d6e6b63bb86047e4cb26f3ad144597c2c64b3cff7231}

# Create the build container
export ctr=$(buildah from --arch $ARCH quay.io/deamen/alpine-base:latest)
buildah config --label maintainer="Song Tang" $ctr

# Install base build tools and dependencies
buildah run $ctr -- apk add --no-cache \
  gettext gperf texinfo rsync libuuid util-linux-dev device-mapper-libs \
  lvm2-dev readline-dev device-mapper-static util-linux-static lvm2-static \
  readline-static ncurses-static gcc build-base wget parted-dev \
  libconfig-dev automake autoconf make ncurses-dev linux-headers \
  ncurses-libs ncurses-static libconfig-static gnupg meson

# Set working directory
buildah run $ctr -- mkdir -p /build
buildah config --workingdir /build $ctr

# Download
buildah run $ctr -- wget -c https://ftpmirror.gnu.org/parted/parted-$PARTED_VERSION.tar.xz

# Verify gpg signature
buildah run $ctr -- wget -c https://ftpmirror.gnu.org/parted/parted-$PARTED_VERSION.tar.xz.sig
# savannah's release-gpgkeys page times out, use the GNU keyring instead
buildah run $ctr -- wget -c https://ftp.gnu.org/gnu/gnu-keyring.gpg
buildah run $ctr -- gpgv --keyring ./gnu-keyring.gpg parted-$PARTED_VERSION.tar.xz.sig parted-$PARTED_VERSION.tar.xz

# Build static parted
buildah run $ctr -- tar -xf parted-$PARTED_VERSION.tar.xz
buildah run $ctr -- sh -c "cd parted-$PARTED_VERSION && ./configure --enable-static && make -j$(nproc --ignore 1) && make install"

# Build static libnvme for NVMe secure erase, alpine ships no static libnvme.
# nwipe only needs the core NVMe commands, so disable all optional deps.
buildah run $ctr -- wget -c -O libnvme-$LIBNVME_VERSION.tar.gz https://github.com/linux-nvme/libnvme/archive/refs/tags/v$LIBNVME_VERSION.tar.gz
buildah run $ctr -- sh -c "echo '$LIBNVME_SHA256  libnvme-$LIBNVME_VERSION.tar.gz' | sha256sum -c -"
buildah run $ctr -- tar -zxf libnvme-$LIBNVME_VERSION.tar.gz
buildah run $ctr -- sh -c "cd libnvme-$LIBNVME_VERSION && meson setup build --prefix=/usr/local --libdir=lib \
  -Ddefault_library=static -Dpython=disabled -Dopenssl=disabled -Djson-c=disabled \
  -Dkeyutils=disabled -Dlibdbus=disabled -Dliburing=disabled \
  -Dexamples=false -Dtests=false -Ddocs=false -Dversion-tag=$LIBNVME_VERSION && meson install -C build"

# Download and build static nwipe
buildah run $ctr -- wget -c https://github.com/martijnvanbrummelen/nwipe/archive/refs/tags/v$NWIPE_VERSION.tar.gz
buildah run $ctr -- tar -zxf v$NWIPE_VERSION.tar.gz

# Build static nwipe
# The static link checks are upstream since 0.43, so no patches needed.
buildah run $ctr -- sh -c "cd nwipe-$NWIPE_VERSION && sh autogen.sh && PKG_CONFIG_PATH=/usr/local/lib/pkgconfig ./configure LDFLAGS=-static && make -j$(nproc --ignore 1)"
buildah run $ctr -- strip nwipe-$NWIPE_VERSION/src/nwipe

copy_script="copy_artifacts.sh"
cat << 'EOF' >> $copy_script
#!/bin/sh
mnt=$(buildah mount $ctr)
cp $mnt/$1 ./out/$2
buildah umount $ctr
EOF
chmod a+x $copy_script
buildah unshare ./$copy_script /build/nwipe-$NWIPE_VERSION/src/nwipe nwipe
rm ./$copy_script
buildah rm $ctr
