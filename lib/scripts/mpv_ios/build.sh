#!/bin/bash
# Builds libmpv for iOS as one framework, everything it needs is linked into it.
#
# usage: build.sh <iphoneos|iphonesimulator> <output .tar.gz>
#
# The archive is laid out like the one media_kit_libs_ios_video downloads.
set -euo pipefail

SDK="$1"
OUTPUT="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="${WORK:-${TMPDIR:-/tmp}/mpv_ios_$SDK}"
MIN_IOS=14.0
JOBS="$(sysctl -n hw.ncpu)"

FREETYPE=0a0221a1347e2f1e07c395263540026e9a0aa7c7   # 2.14.3
FRIBIDI=15393e4937aa95bcf865d92143735746aeb654fa    # 1.0.18
HARFBUZZ=ed51d202cfd0c29372d3ee056eb0dc715688a410   # 15.2.0
LIBASS=4a05d8127f525943ebf45fdc6497c9e665947f0d     # 0.17.5
DAV1D=6c7bee685677fd997a431302be4fea8ea4017606      # 1.5.5
MBEDTLS=82e69999f91126589a28b70dd75b69fbcabe2711    # 3.6.8
LIBPLACEBO=275f7dea27924cdd34ab2e6c20e448b6bc4fab65 # 7.387.0
FFMPEG=74e4393595cf2b5857f0da925c4e0dd74ea306e5     # 9.1
MPV=b0841e8c4d156b8403dc1876c4cbd9011eb583f3        # 0.42.0

case "$SDK" in
  iphoneos)
    TARGET="arm64-apple-ios$MIN_IOS"
    SLICE=ios-arm64
    SUBSYSTEM=ios
    # There is no hardware decoding for OpenGL ES in the simulator.
    IOS_GL=enabled
    ;;
  iphonesimulator)
    TARGET="arm64-apple-ios$MIN_IOS-simulator"
    SLICE=ios-arm64-simulator
    SUBSYSTEM=ios-simulator
    IOS_GL=disabled
    ;;
  *) echo "unknown sdk $SDK" >&2; exit 1 ;;
esac

SYSROOT="$(xcrun --sdk "$SDK" --show-sdk-path)"
SDK_VERSION="$(xcrun --sdk "$SDK" --show-sdk-version)"
CC="$(xcrun --sdk "$SDK" -f clang)"
CXX="$(xcrun --sdk "$SDK" -f clang++)"
AR="$(xcrun --sdk "$SDK" -f ar)"
NM="$(xcrun --sdk "$SDK" -f nm)"
RANLIB="$(xcrun --sdk "$SDK" -f ranlib)"
STRIP="$(xcrun --sdk "$SDK" -f strip)"
PREFIX="$WORK/prefix"
FLAGS=(-target "$TARGET" -isysroot "$SYSROOT")

mkdir -p "$WORK/src" "$WORK/logs" "$PREFIX/lib/pkgconfig"
# Only what is built here, nothing of the computer.
export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig"
unset PKG_CONFIG_PATH SDKROOT

# Runs a step and only shows what it printed if it fails.
step() {
  local name="$1" log="$WORK/logs/$1.log" start=$SECONDS status
  shift
  # Not in a condition, where bash would ignore errors inside.
  set +e
  (set -e; "$@") >"$log" 2>&1
  status=$?
  set -e
  if [ $status != 0 ]; then
    echo "=== $name failed"
    grep -nE "error:|ERROR|undefined|not found" "$log" | head -40 || true
    tail -80 "$log"
    return 1
  fi
  echo "=== $name $((SECONDS - start)) s"
}

# Gets exactly one commit, which also verifies the content.
fetch() {
  local dir="$WORK/src/$1" url="$2" commit="$3"
  shift 3
  rm -rf "$dir"
  git init -q "$dir"
  git -C "$dir" remote add origin "$url"
  git -C "$dir" fetch -q --depth 1 origin "$commit"
  git -C "$dir" checkout -q FETCH_HEAD
  if [ $# -gt 0 ]; then
    git -C "$dir" submodule update -q --init --depth 1 -- "$@"
  fi
}

list() {
  local out="" item
  for item in "$@"; do out="$out'$item', "; done
  echo "[${out%, }]"
}

write_cross_file() {
  local flags
  flags="$(list "${FLAGS[@]}")"
  cat >"$WORK/cross.ini" <<EOF
[host_machine]
system = 'darwin'
subsystem = '$SUBSYSTEM'
kernel = 'xnu'
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'

[binaries]
c = '$CC'
cpp = '$CXX'
objc = '$CC'
objcpp = '$CXX'
ar = '$AR'
nm = '$NM'
strip = '$STRIP'
pkg-config = '$(command -v pkg-config)'

[built-in options]
c_args = $flags
cpp_args = $flags
objc_args = $flags
objcpp_args = $flags
c_link_args = $flags
cpp_link_args = $flags
objc_link_args = $flags
objcpp_link_args = $flags
EOF
}

# meson_install <name> <options>
meson_install() {
  local dir="$WORK/src/$1"
  shift
  meson setup "$dir/build" "$dir" \
    --cross-file "$WORK/cross.ini" \
    --prefix "$PREFIX" --libdir lib \
    --buildtype release --default-library static \
    --auto-features disabled --wrap-mode nofallback \
    -Db_staticpic=true "$@"
  meson compile -C "$dir/build"
  meson install -C "$dir/build"
}

build_mbedtls() {
  local dir="$WORK/src/mbedtls"
  # The video and the audio are loaded by different threads.
  python3 "$dir/scripts/config.py" -f "$dir/include/mbedtls/mbedtls_config.h" set MBEDTLS_THREADING_C
  python3 "$dir/scripts/config.py" -f "$dir/include/mbedtls/mbedtls_config.h" set MBEDTLS_THREADING_PTHREAD
  cmake -S "$dir" -B "$dir/out" -G Ninja \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$SYSROOT" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET="$MIN_IOS" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
    -DENABLE_PROGRAMS=OFF -DENABLE_TESTING=OFF \
    -DUSE_STATIC_MBEDTLS_LIBRARY=ON -DUSE_SHARED_MBEDTLS_LIBRARY=OFF
  cmake --build "$dir/out"
  cmake --install "$dir/out"
}

build_ffmpeg() {
  local dir="$WORK/src/ffmpeg" options=() item
  git -C "$dir" apply "$HERE/ffmpeg.patch"
  for item in \
    aac aac_latm ac3 alac eac3 flac mp1 mp1float mp2 mp2float mp3 mp3float opus \
    vorbis dca truehd pcm_alaw pcm_mulaw pcm_f32le pcm_s16be pcm_s16le \
    pcm_s24le pcm_s32le pcm_u8 \
    av1 libdav1d flv h263 h264 hevc mjpeg mpeg1video mpeg2video mpeg4 \
    msmpeg4v2 msmpeg4v3 png vp6 vp6f vp8 vp9 \
    ass movtext srt ssa subrip text webvtt; do
    options+=("--enable-decoder=$item")
  done
  for item in \
    aac aac_latm ac3 av1 dca flac h263 h264 hevc mjpeg mpeg4video mpegaudio \
    mpegvideo opus png vorbis vp8 vp9; do
    options+=("--enable-parser=$item")
  done
  for item in \
    aac ac3 ass av1 avi concat data eac3 flac flv h264 hevc hls image2 \
    live_flv matroska mjpeg mov mp3 mpegps mpegts ogg srt wav webvtt; do
    options+=("--enable-demuxer=$item")
  done
  for item in \
    async cache concat crypto data ffrtmphttp file http httpproxy https \
    pipe rtmp rtmps rtmpt subfile tcp tls udp; do
    options+=("--enable-protocol=$item")
  done
  for item in av1 h263 h264 hevc mpeg1 mpeg2 mpeg4 vp9; do
    options+=("--enable-hwaccel=${item}_videotoolbox")
  done
  for item in \
    acompressor aformat alimiter anull aresample atempo dynaudnorm equalizer \
    loudnorm volume format null scale; do
    options+=("--enable-filter=$item")
  done
  cd "$dir"
  ./configure \
    --prefix="$PREFIX" --enable-cross-compile --target-os=darwin --arch=arm64 \
    --cc="$CC" --cxx="$CXX" --objcc="$CC" --as="$CC" --ar="$AR" --nm="$NM" \
    --ranlib="$RANLIB" --strip="$STRIP" --host-cc=/usr/bin/clang \
    --pkg-config=pkg-config --pkg-config-flags=--static \
    --extra-cflags="${FLAGS[*]}" --extra-objcflags="${FLAGS[*]}" \
    --extra-ldflags="${FLAGS[*]}" \
    --disable-autodetect --disable-all --disable-debug \
    --disable-shared --enable-static --enable-pic --enable-pthreads \
    --enable-optimizations --enable-neon --enable-version3 \
    --enable-avcodec --enable-avformat --enable-avfilter --enable-avutil \
    --enable-swresample --enable-swscale --enable-network \
    --enable-zlib --enable-mbedtls --enable-libdav1d \
    --enable-videotoolbox --enable-audiotoolbox \
    "${options[@]}"
  # These are what this is built for, configure only leaves out what it can't do.
  local missing=0
  for item in \
    CONFIG_AV1_VIDEOTOOLBOX_HWACCEL CONFIG_HEVC_VIDEOTOOLBOX_HWACCEL \
    CONFIG_H264_VIDEOTOOLBOX_HWACCEL CONFIG_LIBDAV1D_DECODER \
    CONFIG_HTTPS_PROTOCOL CONFIG_TLS_PROTOCOL CONFIG_HLS_DEMUXER \
    CONFIG_ALIMITER_FILTER CONFIG_LOUDNORM_FILTER CONFIG_DYNAUDNORM_FILTER \
    CONFIG_EQUALIZER_FILTER; do
    if ! grep -qE "^(#define )?$item[ =](1|yes)" config_components.h; then
      echo "error: $item is missing"
      missing=1
    fi
  done
  grep -E "define HAVE_(NEON|DOTPROD|I8MM) " config.h
  grep -q "define HAVE_NEON 1" config.h || missing=1
  [ $missing = 0 ]
  make -j"$JOBS"
  make install
}

build_mpv() {
  local dir="$WORK/src/mpv"
  git -C "$dir" apply "$HERE/mpv.patch"
  # mpv links with the SDK of macOS otherwise. The version stands for what it
  # may use, iOS 15 is the counterpart of macOS 12.
  export MACOS_SDK="$SYSROOT" MACOS_SDK_VERSION=12.0
  meson setup "$dir/build" "$dir" \
    --cross-file "$WORK/cross.ini" \
    --prefix "$PREFIX" --libdir lib \
    --buildtype release --default-library shared \
    --auto-features disabled --wrap-mode nofallback \
    -Dprefer_static=true -Dcpp_link_args="$(list "${FLAGS[@]}")" \
    -Dlibmpv=true -Dcplayer=false -Dgpl=false -Dbuild-date=false \
    -Dgl=enabled -Dplain-gl=enabled -Dios-gl=$IOS_GL \
    -Daudiounit=enabled -Davfoundation=enabled \
    -Dmacos-10-15-4-features=enabled -Dmacos-11-features=enabled \
    -Dmacos-11-3-features=enabled -Dmacos-12-features=enabled \
    -Diconv=enabled -Dzlib=enabled -Dvector=enabled
  meson compile -C "$dir/build"
  meson install -C "$dir/build"
}

package() {
  local out="$WORK/out/mpv" framework
  framework="$out/Mpv.xcframework/$SLICE/Mpv.framework"
  rm -rf "$WORK/out"
  mkdir -p "$WORK/out/framework/Mpv.framework/Headers"
  cp -L "$PREFIX/lib/libmpv.dylib" "$WORK/out/framework/Mpv.framework/Mpv"
  cp "$PREFIX/include/mpv/"*.h "$WORK/out/framework/Mpv.framework/Headers/"
  install_name_tool -id @rpath/Mpv.framework/Mpv "$WORK/out/framework/Mpv.framework/Mpv"
  "$STRIP" -x "$WORK/out/framework/Mpv.framework/Mpv"
  cat >"$WORK/out/framework/Mpv.framework/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>Mpv</string>
  <key>CFBundleIdentifier</key><string>com.github.media-kit.Mpv</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>Mpv</string>
  <key>CFBundlePackageType</key><string>FMWK</string>
  <key>CFBundleShortVersionString</key><string>0.42.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>MinimumOSVersion</key><string>$MIN_IOS</string>
</dict>
</plist>
EOF
  plutil -convert binary1 "$WORK/out/framework/Mpv.framework/Info.plist"
  codesign --force --sign - "$WORK/out/framework/Mpv.framework"
  xcodebuild -create-xcframework \
    -framework "$WORK/out/framework/Mpv.framework" \
    -output "$out/Mpv.xcframework"

  # Nothing but the system may be missing on a phone.
  local binary="$framework/Mpv"
  otool -L "$binary"
  if otool -L "$binary" | tail -n +3 | grep -vE "^\s+(/usr/lib/|/System/Library/Frameworks/)"; then
    echo "error: needs something that isn't part of iOS"
    return 1
  fi
  xcrun vtool -show-build "$binary"
  nm -gU "$binary" | grep -c _mpv_
  if nm -gU "$binary" | grep -v " _mpv_"; then
    echo "error: shows more than mpv"
    return 1
  fi
  tar -czf "$OUTPUT" -C "$WORK/out" mpv
}

echo "sdk $SDK $SDK_VERSION, $("$CC" --version | head -1), meson $(meson --version)"
write_cross_file

GITHUB=https://github.com
fetch freetype $GITHUB/freetype/freetype "$FREETYPE" &
fetch fribidi $GITHUB/fribidi/fribidi "$FRIBIDI" &
fetch harfbuzz $GITHUB/harfbuzz/harfbuzz "$HARFBUZZ" &
fetch libass $GITHUB/libass/libass "$LIBASS" &
fetch dav1d $GITHUB/videolan/dav1d "$DAV1D" &
fetch mbedtls $GITHUB/Mbed-TLS/mbedtls "$MBEDTLS" framework &
# It needs the headers of Vulkan even without Vulkan.
fetch libplacebo $GITHUB/haasn/libplacebo "$LIBPLACEBO" \
  3rdparty/jinja 3rdparty/markupsafe 3rdparty/fast_float 3rdparty/Vulkan-Headers &
fetch ffmpeg $GITHUB/FFmpeg/FFmpeg "$FFMPEG" &
fetch mpv $GITHUB/mpv-player/mpv "$MPV" &
wait
for name in freetype fribidi harfbuzz libass dav1d mbedtls libplacebo ffmpeg mpv; do
  git -C "$WORK/src/$name" rev-parse -q --verify HEAD >/dev/null
done

step freetype meson_install freetype -Dharfbuzz=disabled -Dzlib=disabled
step fribidi meson_install fribidi -Ddocs=false -Dbin=false -Dtests=false
step harfbuzz meson_install harfbuzz \
  -Draster=disabled -Dvector=disabled -Dgpu=disabled -Dsubset=disabled \
  -Dtests=disabled -Dutilities=disabled
step libass meson_install libass -Dcoretext=enabled -Dasm=enabled
step dav1d meson_install dav1d \
  -Denable_tools=false -Denable_tests=false -Denable_asm=true
step mbedtls build_mbedtls
step libplacebo meson_install libplacebo -Ddemos=false
step ffmpeg build_ffmpeg
step mpv build_mpv
step package package
cat "$WORK/logs/package.log"
ls -l "$OUTPUT"
