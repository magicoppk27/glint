# Glint — notes for Claude Code

Native macOS screenshot / annotation / clipboard app. SwiftUI + AppKit, ScreenCaptureKit, Vision.
Goal of this file: "clone my glint repo, build and install it" should work in one request.

## Facts
- Bundle ID: `app.glint.mac` (it used to be `app.glint.Glint` — don't go back: a stale TCC record for the old ID caused a permission loop).
- Version: `CFBundleShortVersionString` in `Resources/Info.plist`. Minimum macOS 14 (`LSMinimumSystemVersion`).
- **Apple silicon (arm64) only. Never add Intel or universal builds.** `build.sh` and `make-dmg.sh` fail if `lipo -archs` isn't exactly `arm64`.
- Permissions: **Screen Recording** (all captures, Zoom Lens), **Accessibility** (scrolling auto-scroll, clipboard auto-paste) and **Input Monitoring** (Show Keystrokes only; with Accessibility granted macOS already reports it as allowed). `GLINT_PERMCHECK` prints all three.
- Owner: GitHub `magicoppk27`. Git author for this repo (local config): Rodrigo Furtado <magicoppk@gmail.com>.

## Build
- `./build.sh` → `build/Glint.app`; `./build.sh --install` also copies it to /Applications. `CONFIG=debug` for a debug build.
- Toolchain: Xcode **Command Line Tools only** (no full Xcode, no Homebrew on the original Mac). The macOS 27 SDK's SwiftUI `@State`/`@Observable` are macros whose plugin ships only with full Xcode, so:
  - `build.sh` picks the newest `MacOSX26.*.sdk` in CommandLineTools if present.
  - If only a 27+ SDK exists, either install full Xcode or avoid macro-based SwiftUI APIs (the code already uses `ObservableObject` / `@Published` / `@ObservedObject` / `@StateObject` and plain `@State` only where the 26 SDK compiles it — keep new code macro-free).
- Tests are debug env flags on the built binary, e.g. `GLINT_STITCH_TEST=<dir>` (scroll stitching, pixel-exact), add `GLINT_STITCH_H=1` for horizontal, `GLINT_HOTKEY_TEST=1`, `GLINT_SNAPSHOT=<dir> GLINT_SAMPLE=<png>` (renders windows/export to PNG).
- Presenting tools: `open -W -n --env GLINT_PRESENT_TEST=/tmp/p --stdout /tmp/p.txt /Applications/Glint.app; grep -E "FAIL|PASS" /tmp/p.txt`
  checks halo, hotkey press+release (posts ⌃⌥⇧⌘J — letter key to the HID tap; F-keys didn't fire Carbon hotkeys), Zoom Lens
  (crop math, frames, self-exclusion, tap/hold), Draw on Screen (real mouse events into the canvas, then a real capture) and
  keystrokes (log logic; events handed to the overlay, never posted), and writes snapshots to the folder.
- Performance probe (release build, launched via LaunchServices so capture permission applies):
  `open -W -n --env GLINT_PERF=1 --stdout /tmp/perf.txt /Applications/Glint.app; cat /tmp/perf.txt`
  prints main-thread ms for copy, PNG encode, sound, the whole after-capture path, one editor frame
  (5K image, 1500×950 window) and freezing every display. Note: it uses the clipboard — save/restore it.
- `GLINT_WINSHOT=1` with `GLINT_SNAPSHOT`/`GLINT_SAMPLE` also captures the live editor window with real
  pixels (shows GPU layer shadows that `cacheDisplay` snapshots miss).
- Permission check that matters: launch through LaunchServices so Glint (not the shell) is the responsible process:
  `open -W -n --env GLINT_PERMCHECK=1 --stdout /tmp/p.txt /Applications/Glint.app; cat /tmp/p.txt`

## Signing (why permissions survive rebuilds)
- Ad-hoc signing makes TCC identify the app by cdhash, so every rebuild loses Screen Recording. Glint is signed with a stable self-signed identity **"Glint Local Signing"** (SHA-1 `33F6828E026F3F2C3CC3F0E687908745DEBEB38A`).
- `scripts/setup-signing.sh` creates (once) / re-adds / unlocks it in `.signing/signing.keychain-db` (password in `.signing/keychain-password`, chmod 600; no auto-lock), adds that keychain to the user search list (handles paths with spaces — the list also contains other projects' keychains, e.g. "Screen Cursor", Dictate), and prints the SHA-1. `build.sh` signs with `codesign --keychain … --sign <sha1>`; override with `SIGN_IDENTITY` (`-` = ad-hoc).
- Verify: `codesign -dr - /Applications/Glint.app` must show `certificate leaf = H"33f6…"`, not `cdhash H…`. To prove grants survive, install a build with a **different CDHash** (e.g. `CONFIG=debug ./build.sh --install`) and run the permission check — identical rebuilds can be byte-for-byte the same and prove nothing.
- **`.signing/` is gitignored and must be backed up separately.** On a new Mac: copy the backup into the clone before building. Without it a new certificate is created and every user must grant permissions again once (on an ad-hoc → cert switch, reset the old grant with `tccutil reset ScreenCapture app.glint.mac`).

## Distribute
- `scripts/make-dmg.sh` → `dist/Glint-<version>-arm64.dmg` (+ `.sha256`) with the app, an /Applications link and "How to Install.txt". Not notarized; optional, **untested** notarization path via `SIGN_IDENTITY="Developer ID Application: …" NOTARY_PROFILE=…`.
- `scripts/release.sh` (clean tree + new version required) → GitHub release `v<version>` with fixed asset names `Glint-arm64.dmg` and `Glint-arm64.dmg.sha256`, so `…/releases/latest/download/Glint-arm64.dmg` is always the newest.
- `scripts/web-install.sh` is the `curl … | bash` installer: checks arm64 + macOS 14, downloads with curl (no quarantine), verifies SHA-256, installs to /Applications (or ~/Applications), strips quarantine, `codesign --verify --strict`, opens Glint.
- Release downloads only work without login while the repo is **public**.
- GitHub CLI: `~/.local/bin/gh` (logged in as magicoppk27 on the original Mac). If missing: download the official arm64 release from github.com/cli/cli and verify its SHA-256 (no Homebrew).

## Performance rules (from the BAMA performance skill, measured on 5K captures)
- Nothing slow on the main thread after a capture: the shutter is `AudioServicesPlaySystemSound` off-main
  (NSSound.play blocked 150+ ms), the clipboard gets a promised PNG/TIFF (`ImagePasteProvider`) encoded in the
  background and resolved on quit, and saving reserves the file name then encodes/writes in the background.
  After-capture main-thread time: ~340 ms → ~0.3 ms.
- Displays are frozen in parallel (task group).
- Selection overlay: the frozen picture is a layer's contents; mouse moves redraw only the screen under the pointer.
- Editor: draws a copy of the screenshot pre-scaled to display size, and the picture's drop shadow is a GPU layer
  shadow with an explicit path. One frame: 18.4 ms → ~3 ms.
- Clipboard history timer: 0.5 s, tolerance 0.1, `RunLoop.main` `.common` mode; skips ConcealedType, TransientType,
  AutoGeneratedType and `com.agilebits.onepassword`.

## Presenting tools (merged from Screen Pointer, Oct 2026)
- `Presenting.swift`: `PresentFeature` (halo, keys, lens, draw), `Presenter` (on/off state; halo + keys remembered in `presentingOn`),
  menu/Home/Settings views. Hotkeys are `HotkeyAction.present(_)` / `.presentOff` (⌃⌥C/K/D/M/X) in `HotkeyStore`.
- `HotKeyCenter` delivers key **release** too (`register(..., onRelease:)`) for hold-to-peek. `HotkeyStore` owns Carbon ids 1–99;
  the lens's temporary keys (⌃⌥=, ⌃⌥−, esc) use 200–202, so a store re-apply never drops them.
- Overlays (halo, keystrokes, lens, draw toolbar) are `GlintChrome` panels → never in Glint captures. The draw surface is **not**
  chrome on purpose, so captures show drawings. Draw level is screenSaver−1, below the capture overlay.
- Draw on Screen: one `DrawPanel` + `EditorModel` per display (`ScreenDraw.surfaces`); tool/color/size synced across
  them (`styleChanged`), toolbar bound to the surface that last became key and moved to its screen; Clear All clears
  every screen, undo is per screen; a lost display drops only its surface. `GLINT_DRAW_CLICK_TEST=1` posts a real drag,
  `GLINT_DRAW_KEY_TEST=1` presses the real shortcut.
- Draw on Screen reuses the editor: `EditorModel(screenPixels:scale:)` (1×1 transparent base, `screenSize`, `onScreen`,
  `tools = screenTools`), `CanvasView` with zoom 1/scale and origin 0, no window drag, no layer shadow; `Renderer` skips the base.
  Background alpha 0.01 so clicks don't pass through. Box + Step is one undo step (same as the editor).
- Zoom Lens: `SCStream` of the display under the mouse at 60 fps, IOSurface → layer, crop with `contentsRect` (y=0 bottom).
  Excludes chrome only (editor windows and drawings are magnified); waits until its own window is listed in shareable content,
  plus `sharingType = .none`. Stream runs only while the lens shows.
- Timers run only while needed (halo idle check stops once dimmed, keystroke prune stops when empty): halo + keystrokes on,
  mouse still ≈ 8 context switches/s.
- Screen Pointer (local.screenpointer.ScreenPointer) uses the same ⌃⌥ defaults — quit it, or both apps fight over the keys.

## Themes (Glass.swift)
- `GlassLook` (classic, liquid, glint, clear) in UserDefaults `glassLook`; default `GlassLook.standard` = clear; macOS < 26 always classic.
  Clear Glass = macOS 27 menu look: the whole window is an `NSGlassEffectView` (window made non-opaque by `WindowOpacity`),
  controls on it are flat `.primary` fills (`controlSurface`, `tileSurface`, `cardFill`), no glass on glass; `panelSurface`
  gives standalone panels (draw toolbar) light system glass; `hiddenInClearGlass()` drops tints, dot grid and glows.
- `GLINT_DESIGN_LOOKS=clear` limits a `GLINT_DESIGN` run to some looks. On macOS 27 the first direct screen capture shows
  a "bypass the system private window picker" prompt that the user must Allow.
  Surfaces go through `controlSurface`, `overlaySurface`, `tileSurface`, `glassGroup`, `PillButtonStyle` and
  `WindowBackdrop` (behind-window blur for the glass looks) — don't add `.regularMaterial` backgrounds directly.
- Pickers: Home `ThemeButton`, `ThemeMenu` in the menu bar extra and View menu, Settings → Appearance (`LookCard`).
- Settings (`SettingsWindow.swift`): panes General, Appearance, Presenting, Shortcuts, Permissions, About; layout
  `settingsLayout` = tabs | sidebar; last pane in `settingsPane`. Permissions pane rechecks every 1.5 s while open.
- Real-pixel design review: `open -W -n --env GLINT_DESIGN=/tmp/d /Applications/Glint.app` saves Home, editor, draw
  toolbar, toast (each look, light/dark) and Settings (both layouts), plus Window-mode captures and inactive editor
  shots. Glass only shows in real screen captures. `GLINT_SETTINGS_SHOT=/tmp/s` opens the real Settings window (current
  layout), captures it active and inactive and prints its title-bar view tree.
- Clear Glass title bar: the `NSGlassEffectView` lives in the window frame under the title bar (`WindowGlass`), the
  Settings sidebar material is hidden (`SidebarMaterial`), and `ButtonWell` puts a faint pill behind the window buttons.
  Without these the buttons, toolbar tabs and title vanish, and inactive (gray) buttons disappear on light glass.
  The glass is added a run-loop turn after the window is set up, and the title bar is moved back above the content
  if a see-through window came up with it underneath (seen on the editor after an Area capture: the canvas took the
  close button's clicks).
- `GLINT_CLOSE_TEST=1` clicks the real close button of Home, editor and Settings (plain, Glint in the background,
  after a click inside); `GLINT_CLOSE_TEST=capture` does Screen and Area captures and closes each editor. A Settings
  window in the Sidebar layout needs two clicks to close while Glint is in the background, in every look (system).

## Gotchas already solved
- Scrolling capture builds its filter after the dashed frame and control bar are on screen and listed (a filter can only
  exclude existing windows); otherwise both land in the picture and the bar breaks the stitch. `GLINT_SCROLL_TEST=<dir>`
  (through `open`, needs Accessibility, hands off the mouse) checks this on a real scrolling window.
- Area capture is drag-only; Window mode picks windows. Captures include Glint's own windows; transient helpers are tagged `GlintChrome.id` and excluded.
- The editor canvas spans the transparent title bar, so it drags the window itself (`performDrag`).
- Editor Copy copies and closes silently; captures remain in Recent captures.
