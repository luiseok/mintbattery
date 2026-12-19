#!/bin/bash
# Checks that the USB libraries can go into the app: complete, for Apple silicon and macOS 14,
# and independent of the Mac that built them. Prints every problem and exits with 1 if there is one.
#
# Usage: Scripts/check-usb-libs.sh Packages/MintBatteryUSB/Vendor
set -euo pipefail

minimum_macos=14.0
names="libplist libimobiledevice-glue libusbmuxd libimobiledevice libssl libcrypto"

if [ $# -ne 1 ]; then
    echo "Usage: $0 <folder with the .xcframework folders>" >&2
    exit 2
fi
folder=$1
if [ ! -d "$folder" ]; then
    echo "error: there is no folder $folder. Run Scripts/build-usb-libs.sh to build the libraries." >&2
    exit 1
fi

problems=0
problem() {
    echo "error: $1" >&2
    problems=$((problems + 1))
}

# What the libraries can find in the app with @rpath.
bundled=$(find "$folder" -type f -name '*.dylib' -exec basename {} \;)

check_library() {
    local name=$1 library=$2 file archs arch minimum id reference
    file=$(basename "$library")

    if ! archs=$(lipo -archs "$library" 2>/dev/null); then
        problem "$name: $file is not a library."
        return
    fi
    [ "$archs" = arm64 ] || problem "$name: is built for $archs, but must be for arm64 only."
    case " $archs " in *" arm64 "*) arch=arm64 ;; *) arch=${archs%% *} ;; esac

    minimum=$(otool -arch "$arch" -l "$library" | awk '$1 == "minos" { print $2 }')
    [ "$minimum" = "$minimum_macos" ] ||
        problem "$name: is built for macOS ${minimum:-(unknown)} or later, but must be for $minimum_macos."

    id=$(otool -arch "$arch" -D "$library" | tail -n 1)
    [ "$id" = "@rpath/$file" ] || problem "$name: has the install name $id, but must have @rpath/$file."

    while read -r reference; do
        case $reference in
            "$id" | /usr/lib/* | /System/Library/*) ;;
            @rpath/*)
                grep -qxF "${reference#@rpath/}" <<<"$bundled" ||
                    problem "$name: needs $reference, which is not in $folder."
                ;;
            /opt/homebrew/* | /usr/local/*)
                problem "$name: links to $reference. Homebrew libraries are not on every Mac." ;;
            *)
                problem "$name: links to $reference, which is neither in the app nor part of macOS." ;;
        esac
    done < <(otool -arch "$arch" -L "$library" | awk 'NR > 1 { sub(/ \(compatibility.*/, ""); sub(/^[ \t]+/, ""); print }')
}

for name in $names; do
    libraries=$(find "$folder/$name.xcframework" -type f -name '*.dylib' 2>/dev/null || true)
    case $libraries in
        "") problem "$name: is missing, there is no library in $folder/$name.xcframework." ;;
        *$'\n'*) problem "$name: has more than one library in $folder/$name.xcframework." ;;
        *) check_library "$name" "$libraries" ;;
    esac
done

# The files are published with the app. A path of the Mac that built them tells about its owner, and
# on another Mac somebody else could put a file there.
while IFS= read -r line; do
    line=${line#"$folder"/}
    problem "${line%%:*}: contains a path of the Mac that built it, ${line#*:}"
done < <(LC_ALL=C grep -raoE '(/opt/homebrew|/usr/local|/Users/|/Volumes/|/private/tmp/|/private/var/|/var/folders/)[[:print:]]*' "$folder" | sort -u)

if [ "$problems" -gt 0 ]; then
    echo "$problems problem(s) found in $folder." >&2
    exit 1
fi
echo "The USB libraries are complete and built for macOS $minimum_macos on Apple silicon."
