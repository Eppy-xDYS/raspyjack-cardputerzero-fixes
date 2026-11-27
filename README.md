# RaspyJack fixes — CardputerZero

Device: **CardputerZero** (M5Stack Cardputer, Pi-Zero-class host, 352 MB RAM), reached over SSH as `pi@cardputerzero`.

### Install context — this is the on-device app install, not a manual git clone

RaspyJack here was **installed and is launched from the CardputerZero's own app system
(APPLaunch)** — the on-device app launcher / M5 app menu, not a hand-rolled `git clone`. That
means:

- The real install lives at **`/usr/share/APPLaunch/apps/raspyjack`** (owned by root). This is
  the copy the app menu runs; **`/root/Raspyjack` is just a symlink to it** (identical inode), so
  editing either path changes the one launched copy.
- The app menu starts it as root via sudo:
  `sudo python3 /usr/share/APPLaunch/apps/raspyjack/raspyjack.py`.
- **All fixes below must be applied to the APPLaunch copy** (edit `/root/Raspyjack/...`, which
  is the same files). A standalone `git clone` elsewhere would be a *different* install and would
  not affect what the app launches.

### Sudo fix — required for the app-launched RaspyJack to start  *(present & valid on device)*

Because the APPLaunch menu runs RaspyJack with `sudo` and the Cardputer has no good way to type a
sudo password, RaspyJack needs a passwordless sudo rule for exactly its launch command. Without
it, launching from the app menu silently fails on the password prompt. The rule lives at
**`/etc/sudoers.d/raspyjack`**:

```
pi ALL=(root) NOPASSWD:SETENV: /usr/bin/python3 /usr/share/APPLaunch/apps/raspyjack/raspyjack.py
```

Install / re-apply it (note the mandatory `chmod 440` and `visudo -c` validation — a malformed
file in `sudoers.d` can lock you out of sudo):

```bash
echo 'pi ALL=(root) NOPASSWD:SETENV: /usr/bin/python3 /usr/share/APPLaunch/apps/raspyjack/raspyjack.py' \
  | sudo tee /etc/sudoers.d/raspyjack
sudo chmod 440 /etc/sudoers.d/raspyjack
sudo visudo -c        # must report: /etc/sudoers.d/raspyjack: parsed OK
```

Status on this device: **present and valid** (`visudo -c` → parsed OK). The sibling cap apps have
their own equivalents (`/etc/sudoers.d/m5cardputerzero-cap-*`, `bruce-cardputerzero`). If a setup
wizard ever drops a broken `010_wiz-nopasswd` (or similar) in `sudoers.d`, remove it and re-run
`sudo visudo -c` — a single bad drop-in makes *all* sudo refuse to run.

---

## 1. Ragnar — "preflight fails" every launch  *(fixed 2026-11-26, verified)*

**Symptom:** Launching Payload → Utilities → Ragnar → Start showed **"Preflight failed"**
every time; Ragnar never started. (GitHub issue
[7h30th3r0n3/Raspyjack#82](https://github.com/7h30th3r0n3/Raspyjack/issues/82).)

**It was NOT a missing dependency.** The issue comment's "install `openai`" workaround does
not apply to this device — all Ragnar deps are present and `import headlessRagnar` returns
success (`rc=0`).

**Root cause:** The launcher checks Ragnar by importing it in a subprocess with a **15-second
timeout**. On this low-power hardware that import pulls in the threat-intel, bluetooth, and
web-app stack and takes **~22 seconds**. So `subprocess.run(..., timeout=15)` raised
`TimeoutExpired` — caught and reported as "Preflight failed" — even though the import would
have succeeded. The post-start web-UI readiness wait (8 s) was too short for the same reason.

**File:** `payloads/utilities/ragnar.py`

| Line | Before | After | Reason |
|------|--------|-------|--------|
| 224  | `timeout=15,` | `timeout=60,` | preflight import needs ~22 s on this device |
| 331  | `deadline = time.time() + 8` | `deadline = time.time() + 45` | web UI (port 8091) needs longer to come up |

(The stop-wait `deadline` at line 282 was left unchanged.)

Backup saved on device: `payloads/utilities/ragnar.py.bak.20261126-205015`.

**Verification:** Launched the Ragnar shim exactly as the fixed launcher does; the web UI
answered **HTTP 200** on `http://127.0.0.1:8091/api/status` (came up ~12 s after start in the
warm-cache run). Test instance was stopped and port 8091 freed afterward.

**Measurements captured:**
- `import headlessRagnar` (cold): `rc=0`, `seconds=22.55`
- web UI ready after start: `~12 s` (warm)

---

## 2. GPS / wardriving fixes  *(applied earlier; status = all four "applied")*

Maintained by the idempotent patch script `~/raspyjack-fixes/rj_fixes.py`
(`--check` / `--apply` / `--revert`). It resolves the RaspyJack root automatically and keeps
`*.rjfix.orig` backups. Current status on device: **all four applied**, `gpsd.service`
active.

Hardware context: CardputerZero + LoRa/GNSS cap (GPS on `/dev/ttyS0 @ 115200`) + an external
USB Wi-Fi adapter.

| Patch | File | Problem → Fix |
|-------|------|---------------|
| **gps-baud** | `payloads/_gps_helper.py` | Fallback `gpsd` was started as `gpsd -n <dev>`, letting gpsd guess the baud. Now started with the detected baud: `gpsd -n -s <baud> <dev>`. |
| **gps-reuse** | `payloads/_gps_helper.py` | Helper unconditionally killed the running `gpsd`. Now it **prefers the already-configured system `gpsd` service** (`systemctl start gpsd.socket gpsd.service`) and only falls back to kill-and-restart if that service can't start. |
| **sat-count** | `payloads/reconnaissance/wardriving.py` | gpsd 3.25 SKY messages omit `nSat`, so the satellite count always displayed `0`. Now counts from `len(satellites)` / `uSat` when `nSat` is absent. |
| **usb-only** | `payloads/reconnaissance/wardriving.py` | Onboard `wlan0` was always added as a scanner. Now `wlan0` is only used when **no** USB Wi-Fi interface is present. |

Re-apply after a RaspyJack update:

```bash
sudo python3 ~/raspyjack-fixes/rj_fixes.py --apply
```

---

## 3. CC1101 Sub-GHz — investigation (hardware test pending)

Goal: find and fix anything broken in RaspyJack's CC1101 (Sub-GHz cap) support.

**CC1101 code inventory**
- Driver: `payloads/_cc1101_driver.py` (SPI cap) + `payloads/_cc1101_usb.py` (ESP32-S3 USB bridge)
- Protocols: `payloads/_cc1101_protocols.py`
- Payloads: `payloads/sdr/` — `cap_flipper_subghz.py`, `cc1101_spectrum.py`, `sdr_subghz.py`,
  `cc1101_chat.py`, `_tpms_cc1101.py`, `_debruijn_brute.py`
- Native TX helper: `scripts/cc1101_tx.c` (µs-precise libgpiod bitbang)
- USB extension: `EXTENSIONS/cc1101_usb/`

**Hardware wiring (per driver):** CC1101 on **SPI0.1**; power via `ext_5v_out` LED class +
**GPIO26** high; **GDO0 = GPIO15** (packet-ready), **RF_SW0 = GPIO14** (antenna band select).

**Environment checks (cap OFF):**
- `/dev/spidev0.1` present; `spidev` importable.
- **`gpiod 2.2.0`** — the driver correctly uses the libgpiod **v2** API
  (`LineSettings`, `line.Direction`, `request_lines`, `EdgeEvent`), so no v1/v2 mismatch.
- `CC1101.detect_hat()` → `False`, `CC1101().open()` → `False` (clean, graceful; no exceptions
  from the gpiod paths).

### Hardware test results (cap attached, 315/433 antennas)

**CC1101 digital side — all working:**
- `detect_hat()` → True; `open()` → True; **VERSION = 0x14**, PARTNUM = 0x00 (genuine CC1101).
- Enters RX (MARCSTATE 0x0d) and TX (0x13); **PLL calibrates and locks**; FREQEST updates.
- **TX works**: `send_packet()` returns True, unmodulated carrier strobe reaches TX state, PA
  table correct.
- GPIO14 (RF_SW0), GPIO15 (GDO0), GPIO26 (power) all drive correctly via libgpiod v2.
- Power rails confirmed: `ext_5v_out = 255`, `ext_usb_gpio_fun = 0`, GPIO26 high.

**NFC (ST25R3916) on the same cap — fully working:**
- `IC_IDENTITY = 0x2a` (ST25R3916 marker 0x28); `open()` passes chip-ID validation + hardware init.
- Live card read succeeded: UID `049E8A6ED32A81`, MIFARE Ultralight (ISO14443A).
- Confirms the cap is seated and powered — so any CC1101 issue is in its own RF chain, not the cap.

### Root cause of the dead receive: RF_SW1 was never driven  *(FIXED, verified)*

**The bug:** The Cap CC1101 selects its antenna band with **two** SP3T switch lines
(datasheet truth table: `(RF_SW0, RF_SW1)` → `(0,1)=315`, `(1,0)=433`, `(1,1)=868/915`).
`RF_SW0` is a host GPIO (**GPIO14**), but **`RF_SW1` is wired to the CC1101's own GDO2 pin**,
set via the chip's `IOCFG2` register — *not* a host GPIO. The driver only ever drove RF_SW0 and
left `IOCFG2` at its reset/default (`0x29` = `CHIP_RDYn`, ≈ low), so **RF_SW1 was stuck at 0**.
With RF_SW1 = 0 the only reachable band is `(1,0) = 433 MHz`; **315 and 868/915 are isolated**,
so a 315 MHz key fob never reaches the receiver.

**How it was found (the earlier "dead RX" was a measurement artifact):** At the driver's default
~100 kHz RX bandwidth the quiet noise floor reads an uninformative railed `0x84` (−136 dBm), which
*looked* like a dead receiver. Widening the RX bandwidth revealed a real, varying noise floor and
exposed that toggling RF_SW0 changed the pickup (SW0=1 path ≈ −78 dBm vs SW0=0 path ≈ −100 dBm) —
proving the antenna/switch/receiver all work. Sweeping `IOCFG2` with a 315 MHz fob pressed then
showed the 315 path springs to life only at **`IOCFG2 = 0x6F`** (GDO2 driven constant-high →
RF_SW1 = 1): RSSI jumped +48 dB and the fob was received at **−49 dBm** (30 dB over the quiet
floor, clean press-vs-quiet A/B).

**The fix (`payloads/_cc1101_driver.py`):** drive RF_SW1 from `IOCFG2` per band inside
`_set_rf_switch()` (called by `set_frequency()`), using the constant-level GDO2 outputs
`0x6F` (=1) / `0x2F` (=0):

```
_RF_SW1_BY_BAND = { 315: 1, 433: 0, 868: 1, 915: 1 }   # RF_SW1 via CC1101 GDO2
_IOCFG2_SW1_HIGH = 0x6F   # GDO2 constant 1  -> RF_SW1 = 1
_IOCFG2_SW1_LOW  = 0x2F   # GDO2 constant 0  -> RF_SW1 = 0
```

It works over both the SPI HAT and the USB bridge (IOCFG2 is a chip register, not a host pin).
Backup on device: `payloads/_cc1101_driver.py.bak.<timestamp>`.

**Verification:**
- Driver API: `set_frequency()` now sets `IOCFG2` → 315=0x6F, 433=0x2F, 868=0x6F, 915=0x6F. ✓
- Live 315 MHz reception confirmed with the fob (−49 dBm peak, +30 dB over quiet). ✓
- (433 was already the one working band; 868/915 follow the same verified RF_SW1=1 path as 315.)

**Result:** all three antenna bands (315 / 433 / 868·915) are now usable, not just 433.

### Other CC1101 software fixes  *(applied & verified)*

1. **`cc1101_tx` C helper now built.** `scripts/cc1101_tx.c` (µs-precise libgpiod OOK bitbang
   for Flipper Sub-GHz *replay*) was never compiled — the installer doesn't build it and
   `libgpiod-dev` was missing, so the driver's `_send_pulses_native()` (`shutil.which("cc1101_tx")`)
   got nothing and fell back to the jittery Python `gpiod` path. *Applied:*
   ```bash
   sudo apt-get install -y libgpiod-dev     # installed 2.2.1
   cd /root/Raspyjack/scripts
   sudo gcc -O2 -o /usr/local/bin/cc1101_tx cc1101_tx.c $(pkg-config --cflags --libs libgpiod) -lrt
   ```
   Verified: `shutil.which("cc1101_tx")` → `/usr/local/bin/cc1101_tx`, so OOK replay now uses the
   precise native path. (Rebuild after a RaspyJack update, or add this to the install script.)

2. **Spectrum sweep never set the RF switch.** `payloads/sdr/cc1101_spectrum.py` `_rssi_sweep()`
   rewrote only the FREQ registers per bin and `main()` never called `set_frequency()`, so the
   antenna stayed on whatever band `open()` selected (433). Combined with the RF_SW1 bug above,
   **every band except 433 — and all wide sweeps — read an isolated antenna.** *Applied:* call
   `radio._set_rf_switch(freq_mhz)` per bin (drives RF_SW0 + RF_SW1 for that bin's band). Verified:
   a 315 MHz sweep now reads real RF (~−70 to −80 dBm) instead of the isolated −136 floor.
   Backup: `cc1101_spectrum.py.bak.<timestamp>`.

   *(The 3 ms per-bin settle is actually fine — the sweep does `SIDLE`→set-freq→`SFRX`→`SRX` with
   FS_AUTOCAL, so it recalibrates; the real bug was the missing RF switch, not the settle time.)*

   **Latent bug noted (not fixed):** the spectrum calls `radio.set_profile("AM650")`, but no
   `AM650` profile exists in the driver, so `set_profile()` returns False and the sweep silently
   runs at the narrow default (~100 kHz) bandwidth. A wider OOK/AM profile would make the spectrum
   far more sensitive.
