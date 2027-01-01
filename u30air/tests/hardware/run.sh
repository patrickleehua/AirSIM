#!/bin/sh
# Tests for u30air/scripts/doctor.sh: a fake root in OpenWrt's own BusyBox ash (arm64), without network and with a
# read-only container. Needs Docker. Another image: DOCTOR_TEST_IMAGE=alpine:3.20 DOCTOR_TEST_PLATFORM=linux/arm64
set -eu
here=$(cd "$(dirname "$0")" && pwd)
top=$(cd "$here/../.." && pwd)
image=${DOCTOR_TEST_IMAGE:-openwrt/rootfs@sha256:9e0fde8e583894ddcecc6cdc05f107e8885ce3cac3273fe3240841690df625aa}
platform=${DOCTOR_TEST_PLATFORM:-linux/aarch64_generic}

# the values in the script are the gateway's own
python3 -I - "$top" <<'PY'
import json, re, sys
from pathlib import Path
top = Path(sys.argv[1])
doctor = (top / 'scripts/doctor.sh').read_text()
value = lambda name: re.search(rf"^{name}='?([^'\n]+)'?$", doctor, re.M).group(1)
catalog = json.loads((top / 'gateway/cmd/airsim-mu300d/audio_catalog.json').read_text())['profiles']
usable = {(p['kernel'], p['config_sha256']) for p in catalog if p['available']}
assert usable == {(value('K54'), value('K54_CONFIG')), (value('K618'), value('K618_CONFIG'))}, 'catalog and doctor.sh differ'
assert {p['kernel'] for p in catalog if not p['available']} == set(value('REFERENCE_ONLY').split()), 'reference profiles differ'
preflight = (top / 'gateway/packaging/openwrt/audio-preflight').read_text()
for name in ('K54_CONFIG', 'K618_CONFIG', 'K618_BUILD', 'K618_SIPC', 'K618_PCM', 'K618_TIMER', 'RANGES'):
    assert value(name) in preflight, f'{name} is not in audio-preflight'
assert value('AGDSP') in (top / 'gateway/packaging/openwrt/audio-setup').read_text(), 'AGDSP hash differs'
print('ok   constants match the gateway')
PY

exec docker run --rm --network none --read-only --tmpfs /work:exec --tmpfs /tmp --platform "$platform" \
    --entrypoint /bin/sh -v "$top/scripts:/scripts:ro" -v "$here:/tests:ro" "$image" /tests/cases.sh
