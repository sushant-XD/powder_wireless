#!/bin/bash
# Quectel attach. boot.sh ue cots. Config: configs/cots-ue.env or COTS_ENV.

set -euo pipefail

PROFILE="${PROFILE:-/local/repository}"
COTS_ENV="${COTS_ENV:-$PROFILE/configs/cots-ue.env}"
LOG="${COTS_LOG:-/tmp/cots-ue.log}"

if [[ -f "$COTS_ENV" ]]; then
  set -a
  source "$COTS_ENV"
  set +a
fi

PLMN="${PLMN:-00101}"
BAND="${BAND:-78}"
APN="${APN:-srsapn}"
COPS_ACT="${COPS_ACT:-12}"
AT_DEV="${AT_DEV:-auto}"
QMI_DEV="${QMI_DEV:-auto}"
WWAN_IF="${WWAN_IF:-auto}"
REG_TIMEOUT="${REG_TIMEOUT:-180}"

exec > >(tee -a "$LOG") 2>&1
echo "=== $(date -Is) start-cots-ue PLMN=$PLMN BAND=$BAND APN=$APN ==="

export DEBIAN_FRONTEND=noninteractive
if ! command -v qmicli >/dev/null; then
  apt-get update
  apt-get install -y libqmi-utils python3 iproute2
fi

systemctl stop ModemManager 2>/dev/null || true
docker rm -f rtue_b210 2>/dev/null || true

python3 - "$AT_DEV" "$QMI_DEV" "$WWAN_IF" "$PLMN" "$BAND" "$APN" "$COPS_ACT" "$REG_TIMEOUT" <<'PY'
import glob
import os
import re
import select
import subprocess
import sys
import termios
import time

at_opt, qmi_opt, wwan_opt, plmn, band, apn, cops_act, reg_timeout = sys.argv[1:]
reg_timeout = int(reg_timeout)


def run(cmd, check=True):
    print("+", " ".join(cmd), flush=True)
    return subprocess.run(cmd, check=check, text=True, capture_output=True)


def at_exchange(dev, cmd, timeout=8.0):
    fd = os.open(dev, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    try:
        attrs = termios.tcgetattr(fd)
        attrs[0] = 0
        attrs[1] = 0
        attrs[2] = termios.CS8 | termios.CREAD | termios.CLOCAL
        attrs[3] = 0
        attrs[4] = termios.B115200
        attrs[5] = termios.B115200
        termios.tcsetattr(fd, termios.TCSANOW, attrs)
        termios.tcflush(fd, termios.TCIOFLUSH)
        os.write(fd, (cmd + "\r").encode())
        buf = ""
        end = time.time() + timeout
        while time.time() < end:
            r, _, _ = select.select([fd], [], [], max(0.0, end - time.time()))
            if not r:
                break
            chunk = os.read(fd, 4096).decode(errors="replace")
            buf += chunk
            if re.search(r"\r\n(OK|ERROR|\+CME ERROR:)\r\n", buf):
                break
        return buf
    finally:
        os.close(fd)


def looks_like_at(dev):
    try:
        resp = at_exchange(dev, "AT", timeout=2.0)
    except OSError:
        return False
    return "OK" in resp


def find_at(explicit):
    if explicit != "auto":
        if not os.path.exists(explicit):
            raise SystemExit(f"AT_DEV {explicit} does not exist")
        return explicit
    candidates = []
    candidates.extend(sorted(glob.glob("/dev/serial/by-id/*Quectel*")))
    candidates.extend(sorted(glob.glob("/dev/serial/by-id/*quectel*")))
    candidates.extend(sorted(glob.glob("/dev/ttyUSB*")))
    seen = set()
    for path in candidates:
        real = os.path.realpath(path)
        if real in seen:
            continue
        seen.add(real)
        if looks_like_at(real):
            return real
    raise SystemExit("No Quectel AT port found. Is this an indoor OTA NUC with the COTS UE?")


def find_qmi(explicit):
    if explicit != "auto":
        if not os.path.exists(explicit):
            raise SystemExit(f"QMI_DEV {explicit} does not exist")
        return explicit
    wdms = sorted(glob.glob("/dev/cdc-wdm*"))
    if not wdms:
        raise SystemExit("No /dev/cdc-wdm* QMI device found")
    return wdms[0]


def find_wwan(explicit):
    if explicit != "auto":
        return explicit
    names = sorted(
        n for n in os.listdir("/sys/class/net") if n.startswith("wwan")
    )
    if not names:
        raise SystemExit("No wwan interface found")
    return names[0]


def at_ok(dev, cmd, retries=3):
    last = ""
    for _ in range(retries):
        last = at_exchange(dev, cmd)
        print(f"AT> {cmd}\n{last}", flush=True)
        if re.search(r"\r\nOK\r\n", last):
            return last
        time.sleep(0.5)
    raise SystemExit(f"AT command failed: {cmd}\n{last}")


at_dev = find_at(at_opt)
qmi_dev = find_qmi(qmi_opt)
wwan = find_wwan(wwan_opt)
print(f"AT={at_dev} QMI={qmi_dev} WWAN={wwan}", flush=True)

at_ok(at_dev, "ATE0")
at_ok(at_dev, "AT+CFUN=1")
time.sleep(2)
at_ok(at_dev, 'AT+QNWPREFCFG="mode_pref",NR5G')
at_ok(at_dev, 'AT+QNWPREFCFG="nr5g_disable_mode",0')
at_ok(at_dev, f'AT+QNWPREFCFG="nr5g_band",{band}')
at_ok(at_dev, f'AT+CGDCONT=1,"IP","{apn}"')
at_ok(at_dev, f'AT+COPS=1,2,"{plmn}",{cops_act}')

deadline = time.time() + reg_timeout
registered = False
last_reg = ""
while time.time() < deadline:
    last_reg = at_exchange(at_dev, "AT+C5GREG?")
    print(last_reg, flush=True)
    if re.search(r"\+C5GREG: \d,[15]", last_reg):
        registered = True
        break
    time.sleep(5)

if not registered:
    print(at_exchange(at_dev, 'AT+QENG="servingcell"'), flush=True)
    raise SystemExit(
        f"COTS UE did not register on PLMN {plmn} within {reg_timeout}s. "
        "Is the X310 gNB up?"
    )

print(at_exchange(at_dev, "AT+CIMI"), flush=True)
print(at_exchange(at_dev, 'AT+QENG="servingcell"'), flush=True)
print(at_exchange(at_dev, "AT+C5GREG?"), flush=True)

raw = f"/sys/class/net/{wwan}/qmi/raw_ip"
if os.path.exists(raw):
    run(["ip", "link", "set", wwan, "down"], check=False)
    with open(raw, "w") as f:
        f.write("Y\n")
    run(["ip", "link", "set", wwan, "up"], check=False)

start = run(
    [
        "qmicli",
        "-d",
        qmi_dev,
        f"--wds-start-network=apn={apn},ip-type=4",
        "--client-no-release-cid",
    ],
    check=False,
)
print(start.stdout or "", start.stderr or "", flush=True)

settings = run(
    ["qmicli", "-d", qmi_dev, "--wds-get-current-settings"],
    check=False,
)
print(settings.stdout or "", settings.stderr or "", flush=True)

ipv4 = None
gateway = None
for line in (settings.stdout or "").splitlines():
    m = re.search(r"IPv4 address:\s*'?([0-9.]+)'?", line)
    if m:
        ipv4 = m.group(1)
    g = re.search(r"IPv4 gateway(?: address)?:\s*'?([0-9.]+)'?", line)
    if g:
        gateway = g.group(1)
if ipv4:
    run(["ip", "addr", "replace", f"{ipv4}/32", "dev", wwan], check=False)
    run(["ip", "link", "set", wwan, "up"], check=False)
    if gateway:
        run(
            ["ip", "route", "replace", "default", "via", gateway, "dev", wwan],
            check=False,
        )
    print(f"UE IP {ipv4} on {wwan} gw {gateway}", flush=True)
else:
    print("QMI did not report an IPv4 address; check APN/subscriber in Open5GS.", flush=True)

print("COTS UE attach sequence finished.", flush=True)
PY

echo "Logs: $LOG"
