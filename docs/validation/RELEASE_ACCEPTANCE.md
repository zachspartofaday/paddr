# Release acceptance checklist

Automated tests cover simulated Triton reports, output-gate boundaries,
profile persistence, layout geometry, CLI parsing, release packaging scripts,
and the static website build. The checks below cannot be established in
headless or simulated runs and must be confirmed by the maintainer on Apple
silicon macOS 27+ with a physical Steam Controller 2 connected through its
wireless puck before publishing the next release or making `paddr.partofaday.ca`
live.

## 1. Runtime safety and physical controller cadence

- **Motionless physical hold (1 s state-expiry check):** Hold a mapped button
  zone, rear button, and grip completely still for at least 5 seconds. Confirm
  whether the physical puck continues delivering `0x42`/`0x45`/`0x47` state
  reports faster than once per second so the held key/button stays continuously
  pressed without unintended release, and confirm that powering off or
  unplugging the puck releases held outputs within ~1 second and switches
  status to waiting for controller.
- **Immediate output revocation:** Hold a mapped key/mouse button and drag
  continuously, then toggle **Enable output** off from both the configuration
  window and the menu bar. Confirm no extra press/drag slips through after
  disable and that both the window and menu bar report **Releasing** until
  cleanup finishes.
- **Pre-enable neutral gate:** Hold a pad, mapped rear button, or mapped grip
  while output is off, then turn **Enable output** on. Confirm nothing fires
  until every active control is released and fresh neutral input arrives.
- **Unplug, sleep/wake, and reconnect:** Unplug the puck mid-drag and across
  macOS sleep/wake. Confirm held buttons release cleanly, passive observation
  resumes on reconnect, and output waits for neutral before resuming.
- **Same-frame shared-binding handoff:** Bind the same key or `mouse-left` to
  two controls (for example, a pad zone and a rear button or grip), transfer
  the hold between them, and confirm continuous press/drag without a second
  press or dropped drag.

## 2. Pointer, scroll, zones, and sensors (#85, #101)

- **Pointer and scroll feel (#85):** Confirm slow pointer tracking, touch-tap
  stability, full-pad vs. center-tap tracking, and scroll swipe conservation
  feel natural in everyday macOS apps.
- **Gyro calibration and aiming (#101):** Enable gyro, run **Calibrate** from
  the hold-still prompt, confirm touching the activation grip during
  calibration requires release and retouch afterward, and verify tilt vs. turn
  horizontal aiming, holding angle, drift stability, and grip-held camera drag
  in a target game (such as World of Warcraft).
- **Read-only CLI dry-run:** With the puck connected and without granting extra
  permissions beyond normal usage, run `scripts/paddr.sh --dry-run` and confirm
  it reports the detected puck via IORegistry metadata without opening HID
  devices or interfering with a running Paddr session.

## 3. Window chrome, menus, conflict recovery, and accessibility (#82)

- **Opened toolbar profile menu:** Open the unified profile menu in the live
  configuration window and confirm the **Profile** heading, profile switching,
  checkmarks, and unavailable-command reason text render cleanly in light and
  dark appearance.
- **Permission transitions:** Revoke and re-grant **Input Monitoring** and
  **Accessibility** in System Settings while Paddr is running; confirm the
  setup checklist, status bar, and menu bar update accurately without leaving
  stuck keys.
- **Conflict recovery:** Modify `~/.config/Paddr/config.json` from another
  process while holding an unsaved draft, click **Save & Apply**, confirm
  **Export Draft…** saves a valid JSON copy via `NSSavePanel`, and confirm
  **Reload Profiles…** prompts before replacing the draft.
- **Live Mapping Lab:** With **Enable output** turned off, click **Try Draft…**
  (`⇧⌘T`), touch both pads, rear buttons, and grips, and tilt/turn for gyro.
  Confirm live touch positions, highlighted zones, simulated cursor/scroll, and
  action feed match your unsaved draft without posting events to macOS, update
  immediately as you edit controls, and close automatically when **Enable
  output** is turned on.
- **Assistive technologies (#82):** Walk the toolbar, setup checklist, pad mode
  pickers, zone map, rear buttons, grips, gyro calibration prompt, and bottom
  status bar with **VoiceOver**, **Full Keyboard Access**, **Increase
  Contrast**, **Reduce Transparency**, **Reduce Motion**, and large text sizes.

## 4. Product screenshots, signed release, and website alignment

- **Live screenshots (`docs/images/`):** Refresh `paddr-profile-overview.png`,
  `paddr-profile-overview-light.png`, `paddr-gyro-tuning.png`, and
  `paddr-auto-sized-tuning.png` from the permission-approved signed app with
  the controller connected, and update `docs/images/README.md` and `README.md`.
- **Signed release before hosting the website:** Build, Developer ID sign,
  notarize, verify (`scripts/verify-release.sh`), and publish the GitHub
  release containing the redesigned window **before** enabling
  `paddr.partofaday.ca`, so the website's **Download from GitHub Releases**
  button serves the window shown on the page.
