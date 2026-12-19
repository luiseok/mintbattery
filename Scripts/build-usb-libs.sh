#!/bin/bash
# Builds the libraries that read iPhones and iPads over USB, from pinned sources, for macOS 14 on
# Apple silicon. The result is Packages/MintBatteryUSB/Vendor, which is not committed. Only Xcode
# is needed, and Homebrew libraries on this Mac are not used.
#
# Usage: Scripts/build-usb-libs.sh
set -euo pipefail

openssl_version=3.5.10
openssl_sha256=809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03
libplist_version=2.8.1
libplist_sha256=2a1792e5820e1657c173735fde75baeebd6dd967d2ac47be1e3891ddc64ebefa
glue_version=1.3.3
glue_sha256=920ce01382a32695f49b23292b4979a03f0afd16c58e8755d8b7f41804acc1a9
libusbmuxd_version=2.1.1
libusbmuxd_sha256=5546f1aba1c3d1812c2b47d976312d00547d1044b84b6a461323c621f396efce
libimobiledevice_version=1.4.0
libimobiledevice_sha256=23cc0077e221c7d991bd0eb02150a0d49199bcca1ddf059edccee9ffd914939d

# Variables such as CPATH, CFLAGS or PKG_CONFIG_PATH, and Homebrew in PATH, would let other
# libraries in. Start again without them.
if [ "${1:-}" != --clean-environment ]; then
    environment=(PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$HOME" TMPDIR="${TMPDIR:-/private/tmp}")
    for name in DEVELOPER_DIR http_proxy https_proxy HTTPS_PROXY all_proxy ALL_PROXY no_proxy NO_PROXY; do
        if [ -n "${!name:-}" ]; then environment+=("$name=${!name}"); fi
    done
    exec /usr/bin/env -i "${environment[@]}" /bin/bash "$0" --clean-environment
fi

root=$(cd "$(dirname "$0")/.." && pwd -P)
vendor=$root/Packages/MintBatteryUSB/Vendor
cache=$root/build/usb-libs
log=$cache/build.log

checksum() { shasum -a 256 <"$1" | cut -d ' ' -f 1; }
this_script=$(checksum "$root/Scripts/build-usb-libs.sh")

# The sources cannot be built in a path with spaces, which the repository may have.
case $TMPDIR in *[!A-Za-z0-9/._+-]*) TMPDIR=/private/tmp ;; esac
work=$(mktemp -d "${TMPDIR%/}/usb-libs.XXXXXX")
mkdir -p "$cache"
# On the volume of the repository, so that the finished folder only has to be renamed.
new=$(mktemp -d "$cache/new.XXXXXX")

exec 3>&1 >"$log" 2>&1

say() { echo "$1" | tee /dev/fd/3; }
explained=
fail() {
    say "error: $1"
    explained=yes
    exit 1
}
finish() {
    local status=$?
    rm -rf "$work" "$new"
    if [ "$status" -ne 0 ]; then
        if [ -z "$explained" ]; then tail -n 30 "$log" >&3; fi
        echo "The libraries were not built. The whole log is in $log" >&3
    fi
}
trap finish EXIT
trap 'explained=yes; exit 130' HUP INT TERM

[ "$(uname -m)" = arm64 ] || fail "The libraries can only be built on a Mac with Apple silicon, and not in Rosetta."
xcodebuild -version || fail "Xcode is needed. Install it, open it once, and choose it with: sudo xcode-select -s /Applications/Xcode.app"

# The compiler in /usr/bin also looks for headers in /usr/local/include, the one it starts does not.
toolchain=$(dirname "$(xcrun --sdk macosx --find clang)")
SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
export PATH=$toolchain:$PATH SDKROOT MACOSX_DEPLOYMENT_TARGET=14.0
# OpenSSL puts the time of the build in its version text. The same source gives the same library.
export SOURCE_DATE_EPOCH=0

# The SDK also has functions that macOS 14 does not have. Using one is an error.
macos=(-mmacosx-version-min=14.0 -Werror=unguarded-availability-new)
# The libraries are configured for this folder, so that no path of this Mac gets into them. It is part
# of macOS, always empty, and only root can write to it. They are installed into a copy of it.
nowhere=/var/empty
installed=$work/installed$nowhere
mkdir -p "$installed/include" "$installed/lib"

# get_source <name> <checksum> <address>: leaves the source in $work/<name>.
get_source() {
    local name=$1 expected=$2 address=$3 actual message
    local kept=$cache/${address##*/} new_file=$work/${address##*/}
    if [ -f "$kept" ]; then
        actual=$(checksum "$kept")
        [ "$actual" = "$expected" ] ||
            fail "$kept has the checksum $actual, but must have $expected. The file was not opened. If you did not change it, delete it and run this script again. If you changed it on purpose, put its checksum at the top of Scripts/build-usb-libs.sh."
    else
        # Without --retry: with it, the curl of macOS can exit with 0 although the download failed.
        message=$(curl -q --fail --silent --show-error --location --proto =https --proto-redir =https \
            --output "$new_file" "$address" 2>&1) || fail "$address could not be downloaded. $message"
        actual=$(checksum "$new_file")
        if [ "$actual" != "$expected" ]; then
            rm "$new_file"
            fail "${address##*/} has the checksum $actual, but must have $expected. The file was deleted and not opened. If this happens again, do not change the checksum, but report it."
        fi
        mv "$new_file" "$kept"
    fi
    mkdir "$work/$name"
    tar -xf "$kept" -C "$work/$name" --strip-components 1
}

# configure <name> <more arguments>: there is no pkg-config, so each call names the libraries it needs.
configure() {
    local name=$1
    shift
    cd "$work/$name"
    ./configure --prefix="$nowhere" --disable-static --disable-dependency-tracking PKG_CONFIG=/usr/bin/false \
        CC=clang CXX=clang++ CFLAGS="-arch arm64 -O2 ${macos[*]}" CXXFLAGS="-arch arm64 -O2 ${macos[*]}" \
        LDFLAGS="-arch arm64 -mmacosx-version-min=14.0" "$@"
}

# install_library [variables for make]
install_library() {
    make -j6 -C src "$@" DESTDIR="$work/installed" install-libLTLIBRARIES
    make -C include DESTDIR="$work/installed" install
    # libtool would look for the libraries in the folder these files name.
    rm "$installed"/lib/*.la
}

# package <name> <name for the linker> [headers]: gives the library the name that the app looks for,
# which also gets into the libraries that are linked to it later.
package() {
    local name=$1 file
    file=$(readlink "$installed/lib/$2.dylib")
    install_name_tool -id "@rpath/$file" "$installed/lib/$file"
    xcodebuild -create-xcframework -library "$installed/lib/$file" ${3:+-headers "$3"} -output "$new/Vendor/$name.xcframework"
}

say "Sources"
github=https://github.com/libimobiledevice
get_source openssl "$openssl_sha256" \
    "https://github.com/openssl/openssl/releases/download/openssl-$openssl_version/openssl-$openssl_version.tar.gz"
get_source libplist "$libplist_sha256" \
    "$github/libplist/releases/download/$libplist_version/libplist-$libplist_version.tar.bz2"
get_source glue "$glue_sha256" \
    "$github/libimobiledevice-glue/releases/download/$glue_version/libimobiledevice-glue-$glue_version.tar.bz2"
get_source libusbmuxd "$libusbmuxd_sha256" \
    "$github/libusbmuxd/releases/download/$libusbmuxd_version/libusbmuxd-$libusbmuxd_version.tar.bz2"
get_source libimobiledevice "$libimobiledevice_sha256" \
    "$github/libimobiledevice/releases/download/$libimobiledevice_version/libimobiledevice-$libimobiledevice_version.tar.bz2"

say "OpenSSL $openssl_version"
cd "$work/openssl"
# OpenSSL keeps these two paths in the library and would look for settings, certificates and modules
# there. The other options leave out the code that loads settings and modules at all.
CC=clang ./Configure darwin64-arm64-cc shared no-tests no-apps no-docs \
    no-autoload-config no-engine no-module no-dso no-legacy \
    --prefix="$nowhere" --openssldir="$nowhere" --libdir=lib "${macos[@]}"
make -j6 build_libs
cp -R include/openssl "$installed/include/"
cp -P libcrypto*.dylib libssl*.dylib "$installed/lib/"
install_name_tool -change "$nowhere/lib/$(readlink libcrypto.dylib)" "@rpath/$(readlink libcrypto.dylib)" \
    "$installed/lib/$(readlink libssl.dylib)"
package libcrypto libcrypto
package libssl libssl

say "libplist $libplist_version"
# A device could end the app with a string that contains U+0000, because of an assertion. None of the
# assertions in libplist guards memory; look at them again for a new version.
configure libplist --without-cython --without-tools --without-tests CPPFLAGS=-DNDEBUG
make -j6 -C libcnary
# Without the second library, which is for C++.
install_library lib_LTLIBRARIES=libplist-2.0.la
mkdir -p "$work/headers/libplist/plist"
cp include/plist/plist.h "$work/headers/libplist/plist/"
package libplist libplist-2.0 "$work/headers/libplist"

say "libimobiledevice-glue $glue_version"
use_libplist=(libplist_CFLAGS="-I$installed/include" libplist_LIBS="-L$installed/lib -lplist-2.0")
configure glue "${use_libplist[@]}"
install_library
package libimobiledevice-glue libimobiledevice-glue-1.0

say "libusbmuxd $libusbmuxd_version"
use_glue=(limd_glue_CFLAGS="-I$installed/include" limd_glue_LIBS="-L$installed/lib -limobiledevice-glue-1.0")
configure libusbmuxd "${use_libplist[@]}" "${use_glue[@]}"
install_library
package libusbmuxd libusbmuxd-2.0

say "libimobiledevice $libimobiledevice_version"
# Only a command line tool needs libtatsu, and with it libcurl. The tools are not built, but configure
# wants to know where it is. Wireless pairing is for the Apple TV, and is the only part that needs the
# code in 3rd_party.
configure libimobiledevice --without-cython --without-readline --disable-wireless-pairing \
    "${use_libplist[@]}" "${use_glue[@]}" libtatsu_CFLAGS=not-built libtatsu_LIBS=not-built \
    libusbmuxd_CFLAGS="-I$installed/include" libusbmuxd_LIBS="-L$installed/lib -lusbmuxd-2.0" \
    openssl_CFLAGS="-I$installed/include" openssl_LIBS="-L$installed/lib -lssl -lcrypto"
make -j6 -C common
install_library
mkdir -p "$work/headers/libimobiledevice/libimobiledevice"
# Only what the app needs. This version has known security holes in parts that it does not need, such
# as AFC and Web Inspector, and without the headers nobody calls them by accident.
for header in libimobiledevice lockdown diagnostics_relay; do
    cp "include/libimobiledevice/$header.h" "$work/headers/libimobiledevice/libimobiledevice/"
done
package libimobiledevice libimobiledevice-1.0 "$work/headers/libimobiledevice"

cd "$root"
# grep exits with 1 if it finds nothing, and with more if it could not read everything.
found=$(grep -ralF "$work" "$new/Vendor") || [ $? -eq 1 ] || fail "The libraries could not be searched for local paths."
[ -z "$found" ] || fail "The folder of the build, $work, is in $found"
# With this the check notices libraries that are older than the script.
echo "$this_script" >"$new/Vendor/build-script.sha256"
"$root/Scripts/check-usb-libs.sh" "$new/Vendor"

mkdir -p "${vendor%/*}"
# An interruption between these lines would lose the old folder.
trap '' HUP INT TERM
if [ -e "$vendor" ]; then mv "$vendor" "$new/old"; fi
if ! mv "$new/Vendor" "$vendor"; then
    rm -rf "$vendor"
    if [ -e "$new/old" ]; then mv "$new/old" "$vendor"; fi
    fail "The libraries could not be moved to $vendor."
fi
say "The libraries are in ${vendor#"$root"/}"
