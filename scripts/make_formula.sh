#!/bin/zsh
# Writes the Homebrew formula for a FileOps release (for the Garvit-Agr/homebrew-tap repository).
#
#   scripts/make_formula.sh 0.1.0 [output-file]
#
# The release tag (v0.1.0) must already be pushed to GitHub. Every download in the formula is pinned
# by its SHA-256: the source of this release, and each library in scripts/vendor-packages.txt.
# Checksums of the libraries are taken from vendor/sha256.txt when it lists the same version,
# otherwise the tarball is downloaded once to compute it.
# FILEOPS_SOURCE_URL overrides the release download (used to test the formula with a local tarball).
set -euo pipefail
cd "${0:A:h}/.."
VERSION=${1:?usage: scripts/make_formula.sh <version> [output-file]}
OUT=${2:-/dev/stdout}
URL=${FILEOPS_SOURCE_URL:-https://github.com/Garvit-Agr/fileops/archive/refs/tags/v$VERSION.tar.gz}

sha_of_url() {   # url → sha256 of what it serves
  curl -fsSL --retry 4 --retry-all-errors --connect-timeout 60 "$1" | shasum -a 256 | cut -d' ' -f1
}

SRC_SHA=$(sha_of_url "$URL")
{
cat <<RUBY
class Fileops < Formula
  desc "Private, offline file converter for macOS: drag a file, tap a key, pick a format"
  homepage "https://github.com/Garvit-Agr/fileops"
  url "$URL"
  version "$VERSION"
  sha256 "$SRC_SHA"
  license "MIT"

  depends_on "pkgconf" => :build
  depends_on arch: :arm64
  depends_on macos: :ventura

  # Sources of the audio/video helper (a minimal, LGPL-only FFmpeg build and its codec libraries).
RUBY
while IFS='|' read -r name ver url _; do
  [[ -z $name || $name == \#* ]] && continue
  u=${url//\{v\}/$ver}
  sha=$(awk -v n=$name -v v=$ver '$2==n && $3==v {print $1}' vendor/sha256.txt 2>/dev/null || true)
  [[ -n $sha ]] || sha=$(sha_of_url "$u")
  cat <<RUBY
  resource "$name" do
    url "$u"
    sha256 "$sha"
  end

RUBY
done < scripts/vendor-packages.txt
cat <<'RUBY'
  def install
    # Hand the checksummed tarballs to the build script, so the build itself never goes online.
    sources = buildpath/"vendor-sources"
    sources.mkpath
    resources.each { |r| cp r.cached_download, sources/File.basename(r.url) }
    ENV["VENDOR_SOURCES"] = sources.to_s
    # libvpx and FFmpeg compile some files for newer Apple-silicon instructions (-march=...+i8mm) and
    # pick the right code at run time; Homebrew's compiler wrapper would otherwise drop those flags.
    ENV.permit_arch_flags
    ENV.runtime_cpu_detection
    ENV["FILEOPS_HOMEBREW"] = "1" # Homebrew handles updates: the app is built without its updater

    system "scripts/build_vendor.sh"
    system "scripts/bundle.sh"
    prefix.install "build/FileOps.app"

    (bin/"fileops").write <<~SH
      #!/bin/sh
      # Opens FileOps (it lives in the menu bar).
      exec open "#{opt_prefix}/FileOps.app" "$@"
    SH
  end

  def caveats
    <<~EOS
      FileOps runs in the menu bar. Start it with:
        fileops

      To also find it in Spotlight and /Applications:
        ln -sfn "#{opt_prefix}/FileOps.app" /Applications/FileOps.app

      Update it with:
        brew upgrade fileops
    EOS
  end

  test do
    app = prefix/"FileOps.app"
    assert_predicate app/"Contents/MacOS/FileOps", :executable?
    assert_predicate app/"Contents/Helpers/ffmpeg", :executable?
    system "codesign", "--verify", "--strict", app
  end
end
RUBY
} > "$OUT"
[[ $OUT == /dev/stdout ]] || echo "wrote $OUT (FileOps $VERSION)"
