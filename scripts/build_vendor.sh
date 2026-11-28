#!/bin/zsh
# Downloads and builds the small, LGPL-only ffmpeg helper FileOps bundles, plus its codec libraries
# (all static, arm64, macOS 13+). Output goes to vendor/out, licences to vendor/licenses.
# Build-time only: the app itself never touches the network.
#
# The built codec libraries stay in vendor/out/lib (a few MB) with a stamp per library and version
# (vendor/out/.done-<name>-<version>), so a later run only downloads and builds what changed, plus
# ffmpeg itself, which links them all in. Sources and build folders are always deleted at the end.
set -euo pipefail
cd "${0:A:h}/.."
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"   # pkg-config, also when started outside a login shell
# check_updates.sh builds a new set in a staging folder first (VENDOR_DIR, MANIFEST), so the working
# helper is untouched until the new one has passed its tests.
V=${VENDOR_DIR:-$PWD/vendor}
MANIFEST=${MANIFEST:-scripts/vendor-packages.txt}
SRC=$V/src; BUILD=$V/build; OUT=$V/out; LIC=$V/licenses
mkdir -p "$SRC" "$BUILD" "$OUT" "$LIC"

# progress <0…1> <message>: also written to FILEOPS_STATUS_FILE for the app's Check for Updates window.
progress() {
  echo "== $2"
  if [[ -n ${FILEOPS_STATUS_FILE:-} ]]; then
    print -r -- "run|$1|$2" > "$FILEOPS_STATUS_FILE.tmp" && mv -f "$FILEOPS_STATUS_FILE.tmp" "$FILEOPS_STATUS_FILE"
  fi
}

export CC=gcc CXX=g++
export CFLAGS="-O2 -arch arm64 -mmacosx-version-min=13.0"
export CXXFLAGS="$CFLAGS" LDFLAGS="-arch arm64 -mmacosx-version-min=13.0"
export PKG_CONFIG_PATH="$OUT/lib/pkgconfig"
JOBS=$(sysctl -n hw.ncpu)

# Versions and download URLs come from scripts/vendor-packages.txt (check_updates.sh edits it).
typeset -A VER
SOURCES=()
while IFS='|' read -r name ver url _; do
  [[ -z $name || $name == \#* ]] && continue
  VER[$name]=$ver; SOURCES+=("$name|${url//\{v\}/$ver}")
done < "$MANIFEST"

# The cached libraries' pkg-config files must point at wherever this folder is now (it may have been
# copied into a staging folder, or moved back from one).
for pc in "$OUT"/lib/pkgconfig/*.pc(N); do sed -i '' "s|^prefix=.*|prefix=$OUT|" "$pc"; done

have() { [[ -f $OUT/.done-$1-${VER[$1]} ]]; }   # is this exact version already built?
typeset -a NEED
for entry in $SOURCES; do have "${entry%%|*}" || NEED+=$entry; done
# Any rebuilt library means ffmpeg must be linked again.
if (( $#NEED )) && have ffmpeg; then rm -f "$OUT"/.done-ffmpeg-*; NEED+=${(M)SOURCES:#ffmpeg\|*}; fi
if (( ! $#NEED )) && [[ -x $OUT/bin/ffmpeg ]]; then rmdir "$SRC" "$BUILD" 2>/dev/null; echo "== everything is already built"; exit 0; fi

fetch() {
  local name=$1 url=$2
  mkdir -p "$SRC/$name"
  local file="$SRC/$name/${url:t}"
  # VENDOR_SOURCES: a folder with the tarballs already downloaded (the Homebrew formula fetches and
  # checksums them itself), so the build never goes online.
  if [[ -n ${VENDOR_SOURCES:-} ]]; then
    [[ -s $VENDOR_SOURCES/${url:t} ]] || { echo "error: ${url:t} is missing from $VENDOR_SOURCES" >&2; exit 1; }
    cp "$VENDOR_SOURCES/${url:t}" "$file"
  fi
  # A stalled connection (under 2 KB/s for 30 s) is dropped and resumed instead of hanging for minutes.
  if [[ ! -s $file ]]; then
    curl -fsSL --connect-timeout 60 --speed-limit 2000 --speed-time 30 --retry 4 --retry-all-errors --retry-delay 2 \
         -C - -o "$file.part" "$url"
    mv "$file.part" "$file"
  fi
  # One line per library: replace this library's old line.
  { grep -v "  $name " "$V/sha256.txt" 2>/dev/null || true
    print -r -- "$(shasum -a 256 "$file" | cut -d' ' -f1)  $name ${VER[$name]}  ${url:t}"; } > "$V/sha256.tmp"
  mv "$V/sha256.tmp" "$V/sha256.txt"
  rm -rf -- "$BUILD/$name"; mkdir -p "$BUILD/$name"
  tar -xzf "$file" -C "$BUILD/$name" --strip-components 1
}

k=0
for entry in $NEED; do
  progress $(( 0.02 + 0.13 * k / $#NEED )) "Downloading ${entry%%|*} ${VER[${entry%%|*}]} ($((k+1)) of $#NEED)"
  fetch "${entry%%|*}" "${entry#*|}"; k=$((k+1))
done
echo "== sources ready"; cat "$V/sha256.txt"

built() {   # name licence-file… : stamp this version and keep the licence texts the app ships
  local name=$1 f; shift
  for f in "$@"; do cp "$BUILD/$name/$f" "$LIC/$name-$f"; done
  rm -f "$OUT"/.done-$name-*(N); touch "$OUT/.done-$name-${VER[$name]}"
}

autobuild() {   # name progress licence-file configure-args…: configure/make/install for autotools projects
  local name=$1 at=$2 lic=$3; shift 3
  have $name && return
  progress $at "Building $name ${VER[$name]}"
  ( cd "$BUILD/$name" && ./configure --prefix="$OUT" --enable-static --disable-shared "$@" && make -j$JOBS && make install )
  built $name $lic
}

autobuild libogg 0.16 COPYING
have libvorbis || sed -i '' 's/-force_cpusubtype_ALL//g' "$BUILD/libvorbis/configure"   # flag rejected by the modern linker
autobuild libvorbis 0.19 COPYING --with-ogg="$OUT" --disable-oggtest --disable-examples --disable-docs
autobuild opus 0.24 COPYING --disable-doc --disable-extra-programs
autobuild lame 0.3 COPYING --build=aarch64-apple-darwin --host=aarch64-apple-darwin --disable-frontend --disable-decoder --disable-gtktest --disable-analyzer-hooks
autobuild libwebp 0.35 COPYING --disable-libwebpdemux --disable-png --disable-jpeg --disable-tiff --disable-gif --disable-wic

if ! have libvpx; then
  progress 0.40 "Building libvpx ${VER[libvpx]}"
  target=arm64-darwin22-gcc   # darwin22 = macOS 13, our minimum
  ( cd "$BUILD/libvpx" && ./configure --prefix="$OUT" --target="$target" --enable-static --disable-shared \
      --disable-examples --disable-tools --disable-docs --disable-unit-tests --enable-vp8 --enable-vp9 \
      --enable-pic --disable-debug && make -j$JOBS && make install )
  built libvpx LICENSE PATENTS
fi

if ! have ffmpeg; then
  progress 0.52 "Building ffmpeg ${VER[ffmpeg]} (the longest step)"
  ( cd "$BUILD/ffmpeg" && ./configure --prefix="$OUT" --cc=gcc --arch=arm64 --target-os=darwin \
      --extra-cflags="-I$OUT/include -mmacosx-version-min=13.0" --extra-ldflags="-L$OUT/lib -mmacosx-version-min=13.0" \
      --pkg-config-flags=--static \
      --enable-static --disable-shared --disable-doc --disable-debug --disable-network --disable-autodetect \
      --disable-programs --enable-ffmpeg --disable-everything \
      --enable-zlib --enable-videotoolbox --enable-audiotoolbox \
      --enable-libvpx --enable-libmp3lame --enable-libopus --enable-libvorbis --enable-libwebp \
      --enable-protocol=file,pipe \
      --enable-demuxer=mov,matroska,avi,asf,mp3,ogg,flac,wav,aiff,aac,image2,gif,srt,webvtt,mpegps,mpegts,flv,h264,hevc,concat,m4v,caf,amr,ac3,eac3,w64,image_png_pipe,image_jpeg_pipe,image_webp_pipe \
      --enable-muxer=mp4,mov,ipod,matroska,webm,avi,asf,mp3,ogg,opus,flac,wav,aiff,adts,gif,webp,image2,srt,webvtt,null,caf \
      --enable-decoder=h264,hevc,mpeg4,msmpeg4v1,msmpeg4v2,msmpeg4v3,wmv1,wmv2,wmv3,vc1,vp8,vp9,mjpeg,prores,mpeg1video,mpeg2video,theora,flv,h263,gif,png,webp,rawvideo,dvvideo,mjpegb,aac,aac_latm,mp1,mp2,mp3,mp3float,ac3,eac3,flac,vorbis,opus,wmav1,wmav2,wmapro,wmalossless,alac,pcm_s16le,pcm_s16be,pcm_s24le,pcm_s24be,pcm_s32le,pcm_f32le,pcm_f32be,pcm_u8,pcm_alaw,pcm_mulaw,adpcm_ms,adpcm_ima_wav,adpcm_ima_qt,amrnb,amrwb,subrip,webvtt,ass,ssa,mov_text \
      --enable-encoder=libvpx_vp8,libvpx_vp9,h264_videotoolbox,hevc_videotoolbox,mpeg4,msmpeg4v3,wmv2,gif,png,mjpeg,libwebp,libwebp_anim,aac,aac_at,libmp3lame,libopus,libvorbis,flac,wmav2,alac,pcm_s16le,pcm_s16be,pcm_s24le,rawvideo,subrip,webvtt,mov_text \
      --enable-parser=h264,hevc,aac,aac_latm,mpegaudio,vp8,vp9,flac,opus,vorbis,ac3,mpeg4video,mpegvideo,vc1,png,mjpeg,gif,webp \
      --enable-bsf=h264_mp4toannexb,hevc_mp4toannexb,aac_adtstoasc,vp9_superframe,extract_extradata \
      --enable-filter=scale,format,fps,palettegen,paletteuse,split,asplit,aresample,anull,null,atrim,trim,setpts,asetpts,atempo,crop,volume,pan,aformat,concat,copy,pad,transpose,hflip,vflip,setsar,drawbox,boxblur,overlay,loudnorm,volumedetect,sine,amix,anullsrc,afade,channelmap \
      && make -j$JOBS )
  # Only the program is kept (ffmpeg's own libraries are already inside it).
  mkdir -p "$OUT/bin"; cp "$BUILD/ffmpeg/ffmpeg" "$OUT/bin/ffmpeg"; strip -x "$OUT/bin/ffmpeg"
  built ffmpeg COPYING.LGPLv2.1
fi

cat > "$LIC/README.txt" <<EOF
FileOps bundles one helper, Contents/Helpers/ffmpeg, built from unmodified upstream sources
as an LGPL build (no --enable-gpl, no --enable-nonfree) with: FFmpeg ${VER[ffmpeg]}, libvpx ${VER[libvpx]},
LAME ${VER[lame]}, Opus ${VER[opus]}, libogg ${VER[libogg]}, libvorbis ${VER[libvorbis]}, libwebp ${VER[libwebp]}.
Rebuild with scripts/build_vendor.sh. Each project's licence is in this folder.
EOF
ls -la "$OUT/bin/ffmpeg"; "$OUT/bin/ffmpeg" -hide_banner -version | head -3
# Drop the sources and build files (~400 MB; KEEP_VENDOR_BUILD=1 keeps them while debugging the build)
# and everything in out/ that neither the app nor the next build needs.
[[ -n ${KEEP_VENDOR_BUILD:-} ]] || rm -rf -- "$SRC" "$BUILD"
find "$OUT" -mindepth 1 -maxdepth 1 ! -name bin ! -name lib ! -name include ! -name '.done-*' -exec rm -rf -- {} +
find "$OUT/bin" -mindepth 1 ! -name ffmpeg -exec rm -rf -- {} +
rm -f "$OUT"/lib/*.la(N)
echo "== vendor build done"
