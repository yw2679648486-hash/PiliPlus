#!/bin/bash
# Makes the app use the libmpv of build.sh, to be called after "pub get".
#
# usage: install.sh <archive of build.sh>
#
# The pod would download one, unless there is an archive in its cache already.
set -euo pipefail

pod="$(jq -r '.plugins.ios[] | select(.name == "media_kit_libs_ios_video") | .path' \
  .flutter-plugins-dependencies)/ios"
version="$(sed -n 's/^MPV_XCFRAMEWORKS_VERSION=//p' "$pod/Makefile")"
[ -n "$version" ]

rm -rf "$pod/.cache/xcframeworks" "$pod"/Frameworks/*.xcframework "$pod/Frameworks/.symlinks"
mkdir -p "$pod/.cache/xcframeworks"
cp "$1" "$pod/.cache/xcframeworks/libmpv-xcframeworks-$version-ios-universal.tar.gz"
make -C "$pod"
ls "$pod/Frameworks"
[ -d "$pod/Frameworks/Mpv.xcframework" ]
