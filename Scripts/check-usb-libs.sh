#!/bin/bash
# Checks that the USB libraries can go into the app: complete, up to date, for Apple silicon and
# macOS 14, and independent of the Mac that built them. Prints every problem and exits with 1 if
# there is one.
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
# find does not follow the folder itself if it is a link.
folder=$(cd "$folder" && pwd -P)

problems=0
problem() {
    echo "error: $1" >&2
    problems=$((problems + 1))
}

# What the libraries can find in the app with @rpath.
bundled=$(find "$folder" -type f -name '*.dylib' -exec basename {} \;)

check_library() {
    local name=$1 library=$2 file archs arch commands platform minimum id reference path
    file=$(basename "$library")

    # A link could lead to a file outside the folder.
    if [ -L "$library" ] || ! archs=$(lipo -archs "$library" 2>/dev/null); then
        problem "$name: $file is not a library."
        return
    fi
    [ "$archs" = arm64 ] || problem "$name: is built for $archs, but must be for arm64 only."
    case " $archs " in *" arm64 "*) arch=arm64 ;; *) arch=${archs%% *} ;; esac

    commands=$(otool -arch "$arch" -l "$library")
    platform=$(awk '$1 == "platform" { print $2 }' <<<"$commands")
    [ "$platform" = 1 ] || problem "$name: is not built for macOS, but for platform ${platform:-(unknown)}."
    minimum=$(awk '$1 == "minos" { print $2 }' <<<"$commands")
    [ "$minimum" = "$minimum_macos" ] ||
        problem "$name: is built for macOS ${minimum:-(unknown)} or later, but must be for $minimum_macos."

    id=$(otool -arch "$arch" -D "$library" | tail -n 1)
    [ "$id" = "@rpath/$file" ] || problem "$name: has the install name $id, but must have @rpath/$file."

    while read -r path; do
        problem "$name: looks for libraries in $path (LC_RPATH), but only the app may decide that."
    done < <(awk '$1 == "path" { sub(/^ *path /, ""); sub(/ \(offset [0-9]*\)$/, ""); print }' <<<"$commands")

    codesign --verify --strict "$library" 2>/dev/null ||
        problem "$name: has no valid code signature, so macOS does not load it."

    [ "$(plutil -extract AvailableLibraries.0.LibraryPath raw "$folder/$name.xcframework/Info.plist" 2>/dev/null)" = "$file" ] ||
        problem "$name: Info.plist is missing or does not name $file, so Xcode does not find the library."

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
    libraries=$(find "$folder/$name.xcframework" ! -type d ! -name Info.plist ! -path '*/Headers/*.h' ! -name .DS_Store 2>/dev/null || true)
    case $libraries in
        "") problem "$name: is missing, there is no library in $folder/$name.xcframework." ;;
        *$'\n'*) problem "$name: has more than one library or other file in $folder/$name.xcframework." ;;
        *) check_library "$name" "$libraries" ;;
    esac
done

for header in libplist:plist/plist.h libimobiledevice:libimobiledevice/{libimobiledevice,lockdown,diagnostics_relay}.h; do
    [ -f "$folder/${header%%:*}.xcframework/macos-arm64/Headers/${header#*:}" ] ||
        problem "${header%%:*}: the header ${header#*:} is missing."
done

expected=" $(printf '%s.xcframework ' $names)build-script.sha256 .DS_Store "
while IFS= read -r entry; do
    case $expected in
        *" $entry "*) ;;
        *) problem "$entry: does not belong to the USB libraries and was not checked." ;;
    esac
done < <(find "$folder" -mindepth 1 -maxdepth 1 -exec basename {} \;)

script=$(dirname "$0")/build-usb-libs.sh
[ "$(cat "$folder/build-script.sha256" 2>/dev/null)" = "$(shasum -a 256 <"$script" | cut -d ' ' -f 1)" ] ||
    problem "The libraries are from another version of Scripts/build-usb-libs.sh. Run it again."

# The files are published with the app. A path of the Mac that built them tells about its owner, and
# on another Mac somebody else could put a file there.
# grep exits with 1 if it finds nothing, and with more if it could not read everything.
lines=$(LC_ALL=C grep -raoE '(/opt/homebrew|/opt/local/|/usr/local|/Users/|/Volumes/|/tmp/|/var/tmp/|/private/var/|/var/folders/)[[:print:]]*' "$folder") ||
    [ $? -eq 1 ] || problem "Not all files in $folder could be read and searched for local paths."
while IFS= read -r line; do
    [ -n "$line" ] || continue
    line=${line#"$folder"/}
    problem "${line%%:*}: contains a path of the Mac that built it, ${line#*:}"
done < <(sort -u <<<"$lines")

if [ "$problems" -gt 0 ]; then
    echo "$problems problem(s) found in $folder." >&2
    exit 1
fi
echo "The USB libraries are complete and built for macOS $minimum_macos on Apple silicon."
