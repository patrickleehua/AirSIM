#!/bin/sh
# Fetch the inputs that are kept out of Git. Every byte is checked against a
# pinned SHA-256 (or a pinned Git commit); any mismatch stops with an error and
# leaves nothing behind. The DSP firmware agdsp.bin is never fetched or written.
set -eu
U30=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
LOCK=$U30/upstream/manifest.lock
RECOVERY_LOCK=$U30/gateway/third_party/recovery.lock.json
DEST=$U30/gateway
WANT_TESTS=0 WANT_PACKAGE=0
fail() { echo "fetch-inputs: $*" >&2; exit 1; }
usage() {
 cat <<'USAGE'
Usage: fetch-inputs.sh [--tests] [--package] [--dest DIR]
  (default)   the prebuilt files listed under [excluded] in upstream/manifest.lock
  --tests     also the public sources used by the audio guard and kernel updater tests
  --package   also the packaging inputs (ALSA packages, audio bundle, licence sources);
              streams a 255 MB archive and keeps only the two ALSA packages;
              U30AIR_RECOVERY_ARCHIVE=FILE reads a local copy of it instead
  --dest DIR  write below DIR, which mirrors u30air/gateway (default: u30air/gateway)
USAGE
}
while [ $# -gt 0 ]; do
 case "$1" in
  --tests) WANT_TESTS=1 ;;
  --package) WANT_PACKAGE=1 ;;
  --dest) [ $# -ge 2 ] || fail '--dest needs a directory'; mkdir -p "$2"; DEST=$(CDPATH= cd -- "$2" && pwd); shift ;;
  --help|-h) usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
 esac
 shift
done
for tool in curl python3 git; do command -v "$tool" >/dev/null || fail "missing tool: $tool"; done
digest() {
 if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi
}
stream() { curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time "$1" "$2"; }
# Retry here: curl 8.14.1 on macOS exits 0 after a failed transfer with --retry.
get() {
 for attempt in 1 2 3; do
  if stream "$1" "$2" > "$WORK/file"; then return 0; fi
  [ "$attempt" = 3 ] || sleep 2
 done
 return 1
}

WORK=$(mktemp -d "$DEST/.fetch-inputs.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
trap 'exit 1' HUP INT TERM

# 1. Prebuilt files that the snapshot commit contains but this repository does not.
source=$(sed -n 's/^source = //p' "$LOCK")
commit=$(sed -n 's/^commit = //p' "$LOCK")
[ "${#commit}" = 40 ] || fail 'manifest.lock has no full commit id'
case "$source" in https://github.com/*) ;; *) fail 'manifest.lock has an unexpected source' ;; esac
sed -n '/^\[excluded\]$/,/^\[/p' "$LOCK" | grep -E '^[0-9a-f]{64}  ' > "$WORK/excluded" || fail 'manifest.lock lists no excluded files'
while read -r sha path; do
 case "$path" in /*|*..*|'') fail "unsafe path in manifest.lock: $path" ;; esac
 if [ -f "$DEST/$path" ] && [ "$(digest "$DEST/$path")" = "$sha" ]; then echo "verified  $path"; continue; fi
 get 180 "https://raw.githubusercontent.com/${source#https://github.com/}/$commit/$path" || fail "download failed: $path"
 actual=$(digest "$WORK/file")
 [ "$actual" = "$sha" ] || fail "SHA-256 mismatch for $path: expected $sha, got $actual"
 mkdir -p "$DEST/$(dirname "$path")"
 mv "$WORK/file" "$DEST/$path"
 echo "fetched   $path"
done < "$WORK/excluded"

# 2. Public test sources. Git checks the content against the commit id.
if [ "$WANT_TESTS" = 1 ]; then
 audio=$DEST/out/test-inputs/mu300-audio
 audio_commit=53cbe6a7344b7fa175ff87a73630f05e5862f483
 if [ ! -d "$audio" ]; then
  git init -q "$WORK/audio"
  git -C "$WORK/audio" fetch -q --depth=1 https://github.com/kai-wu-cortex/mu300-audio.git "$audio_commit" || fail 'audio test source unavailable'
  git -C "$WORK/audio" -c advice.detachedHead=false checkout -q --detach "$audio_commit"
  for p in guard-reservation startup-check; do
   git -C "$WORK/audio" apply "$U30/gateway/packaging/openwrt-audio/$p.patch"
  done
  mkdir -p "$(dirname "$audio")"
  mv "$WORK/audio" "$audio"
  echo "fetched   out/test-inputs/mu300-audio"
 fi
 [ "$(git -C "$audio" rev-parse HEAD)" = "$audio_commit" ] || fail 'audio test source is at another commit'
 mkdir -p "$DEST/out/kernel73"
 while read -r sha rev name; do
  if [ -f "$DEST/out/kernel73/$name" ] && [ "$(digest "$DEST/out/kernel73/$name")" = "$sha" ]; then echo "verified  out/kernel73/$name"; continue; fi
  get 60 "https://raw.githubusercontent.com/dikeckaan/mu300-linux/$rev/rootfs/overlay/opt/mu300/bin/mu300-update" || fail "download failed: $name"
  [ "$(digest "$WORK/file")" = "$sha" ] || fail "SHA-256 mismatch for $name"
  mv "$WORK/file" "$DEST/out/kernel73/$name"
  echo "fetched   out/kernel73/$name"
 done <<'FIXTURES'
d2b4594130654047d9b91cedb22e8b18b888515192073ff8a94d0cc688b74a23 c760e49e28e872cc0a51a656f36206cecaaf091f mu300-update.legacy
cda543e8c077e92fffbea947a4662f571a5718ae9b82fba6491801674a6df12e 8aadd074673a23a7e1e37fc07cfd1dd3a7773917 mu300-update.original
FIXTURES
fi

# 3. Packaging inputs, pinned by gateway/scripts/fetch-deps.sh and fetch-sources.sh.
# Provenance: those scripts still name the original URLs. The release pages of
# kai-wu-cortex/airsim-mu300 (r12, r16) and dikeckaan/mu300-audio (v1.0.5) are
# gone, so their files come from the public fork FaLao2011/airsim-mu300.
if [ "$WANT_PACKAGE" = 1 ]; then
 while read -r sha path url; do
  if [ -f "$DEST/$path" ] && [ "$(digest "$DEST/$path")" = "$sha" ]; then echo "verified  $path"; continue; fi
  get 300 "$url" || fail "download failed: $path"
  actual=$(digest "$WORK/file")
  [ "$actual" = "$sha" ] || fail "SHA-256 mismatch for $path: expected $sha, got $actual"
  mkdir -p "$DEST/$(dirname "$path")"
  mv "$WORK/file" "$DEST/$path"
  echo "fetched   $path"
 done <<'PACKAGE'
5af9b2dd888905b453b61273668736c24e1dd67b821d5fdb5a59c807a0134af3 out/audio-deps/airsim-audio-0.1.0-r16.tar.gz https://github.com/FaLao2011/airsim-mu300/releases/download/v0.1.0-r16/airsim-audio-0.1.0-r16.tar.gz
8e2eb2774c485a2df4e28e4e77592a457ffbb626f1dace3b6d1cdc338b786e2b out/audio-deps/mu300-audio-5.4.tar.gz https://github.com/FaLao2011/airsim-mu300/releases/download/v0.1.0-r12/mu300-audio-5.4.tar.gz
42f991d76e0246a1385fbe46e75102dcd46db138dbfd816e853f4f245b02cf91 out/audio-deps/SHA256SUMS https://github.com/FaLao2011/airsim-mu300/releases/download/v0.1.0-r12/mu300-audio-v1.0.5-SHA256SUMS
81bb1902e255f2e1f710fff9f0f84e2011f667ba90a50f616368a35d57646b64 out/release-sources/recovered-audio-r16-source.tar.gz https://github.com/FaLao2011/airsim-mu300/releases/download/v0.1.0-r16/airsim-audio-0.1.0-r16-sources.tar.gz
9f3f2f69b995f9ad37359072fbc69a3a88bfba081fc83e9be30e14662795bb4d out/release-sources/alsa-lib-1.2.11.tar.bz2 https://www.alsa-project.org/files/pub/lib/alsa-lib-1.2.11.tar.bz2
9ac6ca3a883f151e568dcf979b8d2e5cbecc51b819bb0e6bb8a2e9b34cc428a7 out/release-sources/alsa-utils-1.2.11.tar.bz2 https://www.alsa-project.org/files/pub/utils/alsa-utils-1.2.11.tar.bz2
e281c14721e2f6c6281af86f7fd47bb84591bb1144b8a3352a31696f1050da0d out/release-sources/mu300-audio-v1.0.5-source.tar.gz https://codeload.github.com/kai-wu-cortex/mu300-audio/tar.gz/ea03fba2e79684a729b16e4dc481316cf4ec2e39
c4baab767c5b7f345327e664975eb7e215b94b4eb572960468590eb688aa1476 out/release-sources/openwrt-packages-source.tar.gz https://codeload.github.com/openwrt/packages/tar.gz/4f3530534ce198fdc90e7667502706e9ee179692
3bcc1c21005249ea7e7137a16ef068c7f8b15e63834ddef4778e24561018ebf4 out/release-sources/mu300-linux-kernel-build-source.tar.gz https://codeload.github.com/dikeckaan/mu300-linux/tar.gz/c760e49e28e872cc0a51a656f36206cecaaf091f
PACKAGE
 # OpenWrt rebuilt both ALSA packages on 2026-12-18 under the same file names, so
 # the pinned bytes are no longer at the original location:
 #   https://downloads.openwrt.org/releases/25.12.6/packages/aarch64_generic/packages/
 # Only the r27 recovery archive still has them. It also contains agdsp.bin, so it
 # is read as a stream: only the two allow-listed members are written, and only
 # moved into place after the archive and both members match their pinned digests.
 cat > "$WORK/extract.py" <<'PY'
import hashlib, json, os, sys, tarfile
from pathlib import Path

lock, stage, dest, archive_sha = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3]), sys.argv[4]
want = {f['path']: f['sha256'] for f in json.loads(lock.read_text())['files'] if f['path'].startswith('out/alsa-packages/')}

def sha(path):
    h = hashlib.sha256()
    with path.open('rb') as f:
        for block in iter(lambda: f.read(1 << 20), b''):
            h.update(block)
    return h.hexdigest()

if all((dest / p).is_file() and sha(dest / p) == d for p, d in want.items()):
    print('verified  out/alsa-packages (%d files)' % len(want))
    sys.exit(0)
if len(sys.argv) > 5:
    sys.exit(3)

class Hashing:
    def __init__(self, raw):
        self.raw, self.h = raw, hashlib.sha256()
    def read(self, n=-1):
        data = self.raw.read(n)
        self.h.update(data)
        return data

stream, found = Hashing(sys.stdin.buffer), {}
with tarfile.open(fileobj=stream, mode='r|gz') as tar:
    for member in tar:
        name = member.name[2:] if member.name.startswith('./') else member.name
        if name not in want or name in found or not member.isreg():
            continue
        if name.endswith('agdsp.bin'):
            sys.exit('firmware must not be extracted')
        target = stage / name
        target.parent.mkdir(parents=True, exist_ok=True)
        h, source = hashlib.sha256(), tar.extractfile(member)
        with target.open('xb') as out:
            for block in iter(lambda: source.read(1 << 20), b''):
                h.update(block)
                out.write(block)
        found[name] = h.hexdigest()
while stream.read(1 << 20):
    pass
if stream.h.hexdigest() != archive_sha:
    sys.exit('recovery archive SHA-256 mismatch: got ' + stream.h.hexdigest())
bad = [p for p, d in want.items() if found.get(p) != d]
if bad:
    sys.exit('missing or mismatched members: ' + ', '.join(sorted(bad)))
for p in want:
    (dest / p).parent.mkdir(parents=True, exist_ok=True)
    os.replace(stage / p, dest / p)
    print('fetched   ' + p)
PY
 archive_sha=e8dd71f5f25286d1919e07ccf412a322682808bf6edeb332aa228eb0a962950c
 mkdir "$WORK/stage"
 rc=0
 python3 -I "$WORK/extract.py" "$RECOVERY_LOCK" "$WORK/stage" "$DEST" "$archive_sha" check || rc=$?
 case "$rc" in
  0) ;;
  3) { if [ -n "${U30AIR_RECOVERY_ARCHIVE:-}" ]; then cat "$U30AIR_RECOVERY_ARCHIVE"; else
       stream 1800 https://github.com/FaLao2011/airsim-mu300/releases/download/v0.1.0-r27/airsim-mu300-0.1.0-r27-recovery.tar.gz; fi; } |
      python3 -I "$WORK/extract.py" "$RECOVERY_LOCK" "$WORK/stage" "$DEST" "$archive_sha" || fail 'ALSA packages unavailable or not verified' ;;
  *) fail 'cannot check the ALSA packages' ;;
 esac
fi
echo 'fetch-inputs: all requested inputs are present and verified'
