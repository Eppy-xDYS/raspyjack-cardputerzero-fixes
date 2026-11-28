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

### Launcher WiFi fix — launcher Settings → WiFi couldn't scan/connect  *(fixed 2026-11-27, verified)*

**Symptom:** WiFi couldn't be controlled from the launcher's (`M5CardputerZero-APPLaunch`)
Settings menu; the only working WiFi control was RaspyJack's own LCD **Settings** submenu.

**Root cause:** The launcher runs as user **`pi`** and drives WiFi through **`nmcli`**. polkit
answered `auth` (interactive password) for `network-control`, `wifi.scan`,
`settings.modify.system` and `no` for `enable-disable-wifi` — and the launcher has no way to show a
password prompt, so every call failed (`nmcli device wifi rescan` →
`wifi.scan request failed: not authorized`). The stock
`/usr/share/polkit-1/rules.d/org.freedesktop.NetworkManager.rules` only grants
`settings.modify.system`, and only to `subject.local && subject.active` — but the launcher runs
under pi's systemd user manager with **no seat**, so it never matches. RaspyJack works because it
runs as root (no polkit check).

**Fix:** `/etc/polkit-1/rules.d/50-cardputer-wifi.rules` (root:root, 644), scoped to user `pi`
and only the four actions the launcher needs:

```js
polkit.addRule(function(action, subject) {
    var allowed = [
        "org.freedesktop.NetworkManager.network-control",
        "org.freedesktop.NetworkManager.wifi.scan",
        "org.freedesktop.NetworkManager.settings.modify.system",
        "org.freedesktop.NetworkManager.enable-disable-wifi"
    ];
    if (subject.user == "pi" && allowed.indexOf(action.id) >= 0) {
        return polkit.Result.YES;
    }
});
```

polkit (v126) loads it automatically — no reboot. **Verified:** `nmcli general permissions` as
`pi` now shows `yes` for all four, `nmcli device wifi rescan` / `wifi list` succeed, and WiFi
control from the launcher's own Settings → WiFi screen is confirmed working on the device.
*Trade-off:* any process running as `pi` can now change WiFi without a password (small on this
single-user device, where `pi` already has sudo).

### WiFi power saving off — keep it off across reconnects  *(applied 2026-11-28, verified)*

WiFi power saving makes the link sleep between packets, which shows up as laggy SSH, a sluggish
RaspyJack web UI and dropped connections. It kept coming back on, so it's now handled by
[`scripts/wifi_powersave_off.sh`](scripts/wifi_powersave_off.sh) (on the device:
`~/raspyjack-fixes/wifi_powersave_off.sh`), which is safe to run repeatedly:

```bash
~/raspyjack-fixes/wifi_powersave_off.sh            # status only, no changes
sudo ~/raspyjack-fixes/wifi_powersave_off.sh --apply
```

`--apply`:
1. NetworkManager global default `wifi.powersave = 2` (disable) in
   `/etc/NetworkManager/conf.d/wifi-powersave-off.conf`.
2. Sets `802-11-wireless.powersave = 2` on **every** saved WiFi connection (previously only
   `CXNK010FE08E` had it; the rest used the global default).
3. Installs a dispatcher hook, `/etc/NetworkManager/dispatcher.d/99-wifi-powersave-off`, that
   runs `iw dev <wlan> set power_save off` whenever a wlan interface comes up, so reconnects and
   launcher WiFi toggles can't turn it back on.
4. Turns power saving off immediately. It never restarts NetworkManager or reconnects, so SSH stays up.

**Verified:** all 19 saved networks show `disable`; `iw dev wlan0 get power_save` → `off`; forcing
`wlan0` power save **on** and firing the hook flipped it back to **off**; the
`NetworkManager-dispatcher` service is enabled. Not yet tested across a reboot. Note: `wlan1`
(USB adapter) doesn't support power-save changes at all (`Operation not supported`), so there is
nothing to change on it.

---

## 1. Ragnar — freezes on start / "Preflight failed"  *(fixed 2026-11-27, verified; upstreamed as PR #117)*

**Symptom:** Launching Payload → Utilities → Ragnar and pressing **Start** either **froze the
LCD UI** (screen stuck, not even KEY3 responding) or showed **"Preflight failed"** and never
started. Exiting and re-entering sometimes showed Ragnar already running. (GitHub issue
[7h30th3r0n3/Raspyjack#82](https://github.com/7h30th3r0n3/Raspyjack/issues/82).)

**It was NOT a missing dependency.** The issue comment's "install `openai`" workaround does
not apply to this device — all Ragnar deps are present and `import headlessRagnar` returns
success (`rc=0`).

**Two root causes:**

1. **Start ran on the UI thread.** `_start_ragnar()` was called directly from the UI loop,
   which blocks while the backend boots. With nothing redrawing, the screen looks frozen and
   won't even respond to KEY3. The backend is launched with `start_new_session=True`, so it
   keeps running — hence "exit, re-enter, and it's running."

2. **The "preflight" check was the thing failing.** Before starting, the launcher ran
   `import headlessRagnar` in a subprocess under a timeout to test importability. But on this
   stack that import is **not** a cheap check — it boots Ragnar's *entire* web engine (DB,
   ThreatIntelligence, Bluetooth, background threads, and it binds the port). Measured
   **~46 s cold** on this device (heavier than the ~22 s first measured), so it overran even a
   60 s timeout on a busy device and was reported as "Preflight failed" — and it left a
   half-started instance behind that could then collide with the real start.

**Fix (`payloads/utilities/ragnar.py`) — supersedes the earlier timeout-only patch:**

- **Non-blocking start.** Controls-page actions (start/stop, etc.) now run on a daemon worker
  thread; the UI loop keeps rendering a live `Start Ragnar...` status with the spinner and picks
  up the result when done. No more frozen screen, and KEY3 always works.
- **Removed `_preflight_ragnar()` and its call.** The real start already captures import/runtime
  errors in the Ragnar log, so the redundant, side-effectful boot-and-discard is gone (this also
  roughly halves startup time).
- **Lenient post-start wait.** Detect a genuine early crash via `proc.poll()` and surface the log
  line; otherwise, if the process is still alive after the window, report `starting` instead of a
  false `Start failed`. The UI keeps polling `/api/status` and shows `API: OK` once it's up.
  Window widened to **90 s** to match real cold-boot time.
- **Background polling thread (fixes the navigation lag).** The UI loop used to make every
  `/api/*` call itself — `/api/status` every 2 s *and* a synchronous fetch of the current page's
  data on every page switch (the WiFi page made two). Each call blocks up to its 3 s timeout, so
  with the engine busy, switching screens and scrolling lagged for seconds. Now a daemon thread
  owns all polling and publishes into a shared snapshot; the UI loop only reads it, renders, and
  handles buttons, so input is instant. Same endpoints/cadence (status ~2 s, current-page detail
  ~3 s) plus an `Event` for an immediate refresh on page change/action — no extra device/engine
  load. The thread is stopped via an `Event` on exit.

> **The earlier fix is superseded.** Just bumping `timeout=15→60` and `deadline +8→+45` made the
> freeze *last longer* (the blocking call was still on the UI thread) and preflight could still
> time out. Those preflight lines no longer exist in the file.

Backups saved on device: `payloads/utilities/ragnar.py.bak.<timestamp>` (one per install).

**Verification:** Installed the new launcher and started the Ragnar shim exactly as it does;
`/api/status` returned **HTTP 200 after ~78 s** (cold) with **no preflight failure**, the start
screen showed a live spinner instead of freezing, and **screen switching / scrolling were
immediate** (previously multi-second).

**Measurements captured:**
- `import headlessRagnar` (cold, as root): `rc=0`, `seconds≈46`
- web UI ready after start: `~78 s` (cold)
- navigation after fix: instant (was multi-second per page switch)
- Upstream PR: [7h30th3r0n3/Raspyjack#117](https://github.com/7h30th3r0n3/Raspyjack/pull/117)

### 1b. WiFi page field mismatches + too-tight API timeout  *(fixed 2026-11-27, verified)*

Same file (`payloads/utilities/ragnar.py`), found by comparing what the LCD's API client reads
to what the live Ragnar API actually returns (`curl` against `http://127.0.0.1:8091`):

- **WiFi page always said "Not connected"** even when connected. `/api/wifi/status` reports
  connection under `wifi_connected` / `network_connected` / `interface_connected`, with
  `connected_ssid` / `current_ssid` and `ip_address`. The code read plain `connected` / `ssid` /
  `ip`, which that endpoint never returns, so `bool(data.get("connected"))` was always `False`.
  *Fix:* `_fetch_wifi_status()` reads the real keys with fallbacks. Verified live →
  `connected=True, ssid=NETGEAR31, ip=192.168.1.20, iface=wlan0`.
- **WiFi network list always empty** ("No networks scanned"). `/api/wifi/networks` returns scan
  results under `available` (and saved ones under `known`), **not** a `networks` key, so
  `data.get("networks", [])` was always `[]`. *Fix:* `_fetch_wifi_networks()` reads
  `available`/`known`, lenient on per-entry fields (`signal`/`rssi`, `security`/`encryption`).
- **`_api_json` timeout was 3 s**, but `/api/status` normally needs ~3–3.5 s (it runs a
  `sync_all_counts()` measured at 3.55 s), so status fetches failed and the state line flapped.
  *Fix:* widened to **8 s** — safe now that all polling is off the UI thread.

**Backend note (not a client bug):** Ragnar's web server is single-threaded, so while automation
is actively scanning (`orchestrator_status = NetworkScanner`), `/api/status` can block for
**10–17 s** (measured: 1.1 s / 2.1 s / 10.7 s / 17.8 s across consecutive calls). No client
timeout fully beats that; the background poller just retries and the UI shows the last snapshot
until a call gets through. Both the LCD and the web UI lag during scan bursts for this reason.

### 1c. Controls-page actions — ARP Sweep + Deep Scan  *(fixed 2026-11-27, verified)*

Verified the Controls-page actions against the live API (automation paused so it responds):

- **Start/Stop orchestrator, Network Scan, Vuln Scan** → all return `200` with `success`+`message`;
  the LCD's success check already handles them. ✓
- **ARP Sweep was always reported "Action failed"** though it worked. `/api/scan/arp-localnet`
  runs **synchronously (~14 s)** — over the API timeout — and replies with `{"success": "True"}`
  (a *string*) and no `message`, so the UI's `success is True` test also failed. *Fix:* give it a
  30 s timeout (new `_api_json(timeout=...)` arg; it runs on the action worker thread, not the UI)
  and accept a `"true"`-string success. Verified: 13.8 s, `count=5`, UI reports success.
- **Deep Scan could never work** from the Controls page: it POSTs `/api/scan/deep` with no target,
  and the endpoint requires one (`{"message": "IP address is required"}`, HTTP 400). *Fix:* removed
  the dead control item. (Per-target deep scan would belong on the Attacks page.)
- **Overview counts** (`target_count` / `port_count` / `vulnerability_count`) are present in
  `/api/status` and read correctly — no bug (observed 8 / 7 / 143).

**WiFi interfaces / external adapter:** on this device only the onboard **`wlan0`** is present
(connected to NETGEAR31); `lsusb` shows no USB Wi-Fi and Ragnar reports a single interface. A
live scan returned 4 networks under `available`, confirming the 1b network-list fix end to end. If
an external USB adapter is attached it appears as `wlan1` and Ragnar can scan on it — the
per-interface behaviour was not exercised here because the adapter was not plugged in.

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

## 3. CC1101 Sub-GHz — RF_SW1 fix unlocks 315 / 868·915 MHz  *(fixed 2026-11-26, verified; upstreamed as PR #116)*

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

---

## 4. Performance / memory tuning — Ragnar OOM under automation  *(applied 2026-11-27, verified)*

**Symptom:** With Ragnar automation running, the engine (`raspyjack_headless.py`) periodically
**died under memory pressure** on this 512 MB board. The log showed the resource monitor hitting
`Memory usage at 85.9% (critical) - BLOCKING new operations` and the process vanishing, mid
`orchestrator` cycle while spawning `nmap` / `arp-scan`.

**Why it OOMs here but stock Bjorn runs fine on a Pi Zero:**
- **This is a heavy fork, not stock Bjorn.** The engine boots a full modern stack on import —
  `webapp_modern` (a ~328 KB dashboard), `ThreatIntelligence`, `BluetoothManager`, gamification
  (8 heavy modules). The import alone takes ~46 s. Stock Bjorn is a lean orchestrator + e-ink UI.
- **The board was configured like a desktop Pi.** It is a 512 MB board but **`gpu_mem=128`** was
  reserving 128 MB for the GPU (`vcgencmd get_mem` → `gpu=128M arm=384M`), leaving only ~352 MB
  usable — *less* than a headless Bjorn Pi Zero W. It also boots to **`graphical.target`** and runs
  a desktop (`wf-panel-pi` / Wayfire) plus `caddy`, so idle free RAM was only ~87 MB.
- Ragnar's own `resource_monitor` then blocks/aborts work at 85 %, so scan subprocesses tip it over.

**Fix applied — reclaim GPU RAM:**
- `/boot/firmware/config.txt`: lower `gpu_mem` from **128** (backup `config.txt.bak.<ts>`), then reboot.
- **⚠️ Do NOT use `gpu_mem=16` — it disables the camera.** At `gpu_mem ≤ 16` the Pi firmware boots the
  cut-down `start_cd.elf`, which omits the camera/ISP/VCHI services: the `bcm2835-isp` media device
  never appears and libcamera/picamera2 report *"No camera number 0 found"* (dmesg: `bcm2835_mmal_vchiq:
  Failed to open VCHI service connection (status=-22)`). The IMX219 camera (used by **GlitchCam**) then
  fails to launch. **Any value above 16 loads the full firmware and keeps the camera.**
- **Use `gpu_mem=64`** — keeps the camera and still frees ~64 MB (`gpu=64M arm=448M`; usable ~352 → ~414 MB).
  Fall back to `gpu_mem=128` (the original) if 64 ever misbehaves.
- **Regression note:** an earlier pass set `gpu_mem=16` (freed more — usable 352 → 462 MB) but it
  **broke the IMX219 camera** and was reverted. Do not use 16, or anything that drops VCHI /
  `bcm2835_isp` / `vc_sm_cma`.
- **HDMI is unaffected either way:** the board uses the KMS driver (`dtoverlay=vc4-kms-v3d,cma-64`),
  which takes display memory from CMA, not the legacy `gpu_mem` split.

**Already in place (no action needed):** zram swap (`/dev/zram0`, 352 MB, lz4) **plus** a 4 GB file
swap (`/var/swap.raspyjack`). RaspyJack starts from **systemd** units
(`raspyjack-device`, `raspyjack-webui`, `raspyjack-caddy-autoconfig`), *not* the desktop session.

**Also applied — boot to console (no desktop):**
- `sudo systemctl set-default multi-user.target` + `systemctl isolate multi-user.target` to drop the
  Wayfire/desktop stack (this device is driven entirely over SSH/CLI). RaspyJack is unaffected — it
  runs via systemd, not the desktop session — and HDMI still works, showing a text console login
  instead of the desktop (reversible with `set-default graphical.target`).
- Result: dropping the desktop freed another ~44 MB of idle RAM. (The one-time **234 MB** idle-free
  reading was taken at the now-reverted `gpu_mem=16`; at the camera-safe `gpu_mem=64` expect roughly
  48 MB less — still well above the original ~87 MB.) `systemctl isolate` tears down the SSH session it
  runs in, so run it as a detached unit or just reboot — the `set-default` makes it stick either way.

**Further levers (not applied — optional):**
- **Disable unused services** (`cups`, `cups-browsed`, `triggerhappy`, `ModemManager`) — minor wins.
- **Run Ragnar with automation off** and scan manually if OOMs persist, since the auto pipeline's
  concurrent scan subprocesses are what spike memory.
