# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.8.0] - 2026-12-25

### Added

- **Sessions in the Rex terminal work like those in tmux**, side by side: they are listed, the jump key selects their tab and brings Rex to the front, and a reply you are already looking at doesn't open the notch. A session closed in tmux and resumed in Rex, or the other way round, stays one row. The jump needs Remote Control in Rex's settings; without it, it only brings Rex to the front.
- Each row in the sessions overview says whether the session runs in `rex` or `tmux`, which is where a jump goes.
- Background-agent rows open in a new Rex tab when Rex is in front, or when no tmux client is open.
- `blip doctor` checks for tmux or Rex, not only tmux.

### Fixed

- A `claude` started from another folder than `~/.local/bin`, such as a wrapper, was missing from the list until it sent its first event, and then dropped again.
- With the notch closed, the jump key goes to the pane of the last session. It used to look for its folder, which several sessions can share.
- Jumping to a background agent that is already open in a `claude attach` view goes to that view instead of opening another one.

## [0.7.1] - 2026-12-24

### Fixed

- **`blip install` and `blip uninstall` made `~/.claude/settings.json` readable by other accounts on the Mac.** The file now keeps the permissions it had, and a new one is private. If you installed an earlier version, check with `ls -l ~/.claude/settings.json` and run `chmod 600 ~/.claude/settings.json` if it isn't `-rw-------`.
- The settings file is replaced in one step and only once it is safely on disk, so a crash or power loss can't leave it missing or half written. If it is a symlink, blip changes the file behind it instead of replacing the link.
- The hook log, the debug log of hook input and the tmux statusline file in `/tmp` are now private too, and blip no longer writes through a link another account may have put there.

## [0.7.0] - 2026-12-24

### Added

- **A new pet**, redrawn from scratch in finer pixels: 42 animations made of 930 drawings, with a face, moods and props. Every mood has its own way in and out, so the pet puts its laptop away instead of jumping to the next pose. CPU use stays where 0.6.1 brought it.
  - **What Claude is doing:** thinking after a prompt, typing, minding three little screens when several sessions work, a sign when Claude needs you, a celebration when a turn finishes, reading along while a reply is open, a trophy party every 50K tokens, a wave when a session opens.
  - **In between:** it strolls through the notch, plays one of 15 idle routines, and falls asleep after 10 quiet minutes.
- **API errors show.** When one ends a turn, the pet sits at a dead laptop for 30 seconds or until the session goes on, and the session stops counting as working. This uses Claude Code's `StopFailure` hook. `blip install` adds it to an existing setup and leaves the other hooks alone.
- With Reduce Motion on, the pet stands still.

### Changed

- While you read a reply, the pet reads along even if other sessions are working. The badge still counts them.

## [0.6.1] - 2026-12-24

### Changed

- **Far less CPU.** With 6 working sessions blip and the programs it starts went from about 28% of a core to 1%, and under heavy use from 84% to 2%:
  - Token counting reads only what a transcript gained since the last turn. It used to reread the whole file after every turn, about 19 seconds of CPU for a 1.7 GB transcript.
  - Sessions are found by asking the kernel about the tmux TTYs only, instead of running `ps` over every process every 3 seconds.
  - Each pet pose is drawn once and shown by a plain layer, instead of laying out the whole notch on every frame. The pet also stops while the notch can't be seen.
  - Tool calls no longer redraw the closed notch, and a repo name is looked up once per folder.
- The 50K-token celebration counts from when blip first sees a session, so a restart no longer celebrates old work.

### Fixed

- An unnamed session started in a subfolder of a repo was listed as `..` instead of the repo name.

## [0.6.0] - 2026-12-24

### Added

- **Session names in the overview.** Rows, preview headers and carousel cards show the name you gave the session with `claude --name` or `/rename`, so several sessions in one repo can be told apart. A `/rename` shows up within 3 seconds. Sessions without a chosen name keep the repo name. Names come from `<config dir>/sessions/<pid>.json` in `~/.claude` and any `~/.claude-*` config dir.
- `⌃⌥⇧ D switch screen` in the overview footer when more than one screen is connected.

### Changed

- **Working sessions sort first**, then idle ones, each by most recent activity. While the overview is open a row only moves when its session starts or stops working, and the focus stays on its session.
- Working/idle follows the status Claude Code reports for the session when there is one, and falls back to the transcript and hook signals.
- `⌃⌥⇧ D` always moves the notch to a different screen. It used to stop on settings that changed nothing, or that hid the notch on Macs without a notched display.
- The `claude rc` window no longer gets a row.

### Fixed

- After a restart, sessions sharing a repo could all read as working because one of them was.
- `/clear` no longer leaves the old session behind as a second row.
- Jumping to a pane that had closed did nothing: tmux reports success for a missing pane, so the fallback never ran.

## [0.5.1] - 2026-05-17

### Added

- **Nested-invocation suppression.** When a parent hook script (e.g. a PreToolUse judge) spawns `claude -p` as an LLM sub-agent, every hook event the child fires used to surface in the notch, write the tmux statusline, register a phantom session in the roster, and play the full per-event sound bank. Pollution was audible/visible 5+ times per spawn. New convention: the parent script exports `BLIP_HOOK_SOURCE=<name>` before invoking `claude`; the child inherits it; BlipHooks short-circuits the bridge forward, statusline write, heartbeat, AskUserQuestion picker, and ExitPlanMode peek for the whole sub-run. A single bip plays on the child's `SessionStart` and `Stop` to bookend the sub-run (file: `~/Library/Sounds/blip-bip/bip.wav`, missing-file silent fallback). Future hooks just need to export the same env var to inherit the suppression — no BlipHooks change required.

## [0.5.0] - 2026-05-12

### Added

- **Roster-aware sessions overview.** The overview now reads `~/.claude/daemon/roster.json` every reconcile tick and surfaces every `claude agents` bg session — including idle ones that haven't fired a hook in blip's lifetime. Previously a bg session only appeared in blip after its first prompt cycle, so freshly-dispatched workers and long-idle ones stayed invisible.
- **Bg session jump via `claude attach`.** Pressing ⌃⌥ Enter on a bg row opens a fresh tmux window running `claude attach <short-id>` and switches the tmux client to it. The window self-destructs on detach (`←`), so attach views are ephemeral and never accumulate. The claude binary is resolved to an absolute path (`~/.local/bin/claude` → `/opt/homebrew/bin/claude` → `/usr/local/bin/claude`) so the launchd-spawned BlipApp's `tmux new-window` command actually finds it — `/bin/sh` (tmux's default exec shell) doesn't source the user's login profile and lacks `~/.local/bin` on PATH.
- **PaneId-based tmux jump.** Tmux-anchored rows resolve their target via `tmux display-message -t %paneId -p '#{session_name}:#{window_index}.#{pane_index}'` instead of the legacy `@cwd` pane-variable lookup. The `claude agents` dashboard window and any freshly-opened session jump cleanly without needing the `c:<repo>` window-name convention.
- **Label priority chain.** Display tags resolve as: agents-supplied session name from `~/.claude/jobs/<short>/state.json` → enclosing git repo basename via `git rev-parse --git-common-dir` (so worktrees resolve to the parent repo, not the worktree directory) → cwd basename. Falls back to a cwd-basename suffix on residual conflicts when two entries land on the same tag.
- **Transcript-mtime fast path for "working" detection.** If a session's JSONL was written in the last 15s and no Stop hook landed in the last 5s, the row reads `working` regardless of the hook flag. Catches bg sessions blip joined mid-turn (synthesized from the roster) and interactive sessions where the `UserPromptSubmit` hook fired before blip restarted. The 5s post-Stop guard prevents brief "working" flashes during Claude's session-summary metadata writes after a turn ends.

### Changed

- **Status simplified to working / idle.** Dropped the `done` label. Registry presence already implies alive (reconcile evicts dead entries), so calling alive-but-idle sessions `done` was misleading — interactive sessions sitting between prompts kept reading as finished.
- **`claude agents` dashboard filtered from the overview.** The dashboard is a control surface for bg sessions, not a session itself; the bg sessions it manages now appear individually via the roster sync. The dashboard pane is detected by argv (`ClaudePaneScan.Role.agentView` when the first non-flag positional after the binary is `agents`).
- **Roster is authoritative for bg liveness.** Hook-only entries (`tmuxPane == nil`) are evicted on the next 3s tick if their sessionId isn't in `roster.json`. The previous 5-minute "recent activity" grace window let one-shot `claude -p ...` runs, Task() subagents, and `Ctrl+X`'d sessions squat in the overview after the user thought they were done.

### Fixed

- **Subagent ghost rows.** Child claude processes spawned via Task() inherit the parent's `TMUX_PANE` env var, so their Stop hooks land in blip carrying the parent's pane id but the subdir's cwd. blip used to surface them as separate rows tagged with the subdir's basename (e.g. `aurelia` from a `.../anima/apps/web/public/aurelia` subagent invocation). Now reconcile evicts entries whose recorded cwd doesn't match the live pane's current path — the pane's `pane_current_path` is anchored to the parent's launch dir while claude runs foreground, so the mismatch is a reliable "this row is a child, not the actual occupant" signal.
- **Prewarmed spare daemons no longer surface.** Workers with `dispatch.source == "spare"` hold a sessionId slot in roster.json but aren't user-dispatched sessions; they previously appeared as mysterious `Documents`-style rows tied to wherever the supervisor was launched from.
- **Bg jump routes correctly from `.preview` and `.stack` states.** Auto-surfaced preview rows used to fall through to the legacy cwd-matching jump, which would land in an unrelated interactive pane that happened to share the bg session's cwd. The bg-attach + paneId routing is now uniform across `.sessions`, `.preview`, `.stack`, and `.peek` — `AppModel.currentJumpEntry()` resolves the focused entry per state and `JumpCoordinator` applies the same routing chain everywhere.
- **`Documents` phantom from the agents dashboard removed.** Initially the dashboard pane was rendered as a `Documents` row (cwd basename of `~/Documents`); the `agents` label override later mapped it to `agents`, but the row was still double-counting. Filtering at the scanner removes it entirely.

## [0.4.4] - 2026-04-22

### Fixed

- Pet sprite rendered with a visible lego-grid of seams between every cell on the body. `PetFrameView`'s Canvas drew each cell as its own `context.fill(Path(cellRect), …)` call; with cell size at `28 / 12 ≈ 2.33pt` the edges never landed on physical pixel boundaries, so Core Graphics anti-aliased every adjacent cell boundary against the transparent background, leaving a faint darker seam around each cell. Fix: batch all same-color cells into one compound `Path` per color (keyed by character via the existing `fill(for:)` palette helper) and do a single fill per color. Interior cell-to-cell boundaries now live inside a single connected region and stop showing as seams. Glyph overlays (closed-eye dash, thought-bubble dot, `?` accent, keyboard key highlight, skate wheel) still draw in a second pass so they composite on top of their filled backgrounds.

### Changed

- Typing poses (`typingA`, `typingB`, `typingSip`, `typingThink`) redrawn so both hands are 2-cell blocks with clear vertical alternation. Previously one hand was a full body-extension and the other a single 1-cell tip — the tip read as a disconnected pixel, not a hand. Now each frame shows one hand extended onto the keyboard (striking) and the other floating as a 2-cell hand above (raised), with the hands trading rows between A and B (upper hand row 3 ↔ row 4, lower hand row 6 ↔ row 5) so the tap rhythm reads as true two-finger typing. Sip and think frames follow the same convention — no more floating 1-cell mugs or mid-air arm tips.

## [0.4.3] - 2026-04-22

### Fixed

- `blip doctor` and `blip status` reported "App is running: no" even when blip was alive — both commands only consulted `~/Library/Application Support/blip/blip.pid`, which is written by the direct-spawn code path but not by the LaunchAgent (the normal case since 0.4.0). Added `LaunchAgent.runningPid()` that parses `launchctl print gui/<uid>/com.elpabl0.blip` for the live pid, and made both commands prefer it before falling back to the pid file. Also swapped the dead `blipv.im/troubleshooting` URL printed at the end of `blip doctor` for the real `github.com/alkautsarf/blip#troubleshooting` anchor.

## [0.4.2] - 2026-04-21

### Fixed

- `blip install` recorded the hook binary at its versioned brew cellar path (`/opt/homebrew/Cellar/blip/HEAD-<sha>/bin/BlipHooks`), so the next `brew upgrade` left Claude Code trying to exec a deleted file — every hook event failed with "No such file or directory" and nothing (notch, sounds, overview) worked until `blip uninstall && blip install` was run manually. Two fixes in one: (1) added `ExecutableLookup.stableSibling(_:)` that prefers the brew-stable `/opt/homebrew/bin/<name>` symlink over the cellar path when the resolved binary lives under a Cellar/, so freshly-registered hooks now use a path that survives cellar rotations; (2) `blip install` is no longer blindly idempotent — if the manifest's recorded hook path no longer exists or differs from what we'd freshly resolve, it auto-reinstalls. Covers both existing-stale-state and future-upgrade scenarios.

## [0.4.1] - 2026-04-21

### Fixed

- Sessions overview silently lost every non-hook-sourced session when `ps -eo pid,tty,command` output grew past macOS's ~64KB pipe buffer. Both `ClaudePaneScan.runCommand` and `TmuxShell.run` called `Process.waitUntilExit()` **before** draining the child's stdout, so a full buffer meant the subprocess blocked on write and the parent hung on the wait — the scan task never returned and the registry stayed empty of tmux-seeded entries. On a busy system (multiple Claude sessions × bun plugin workers) this triggered at ~83KB. Fixed by draining stdout via `readDataToEndOfFile` first (which returns when the child closes stdout on exit) and calling `waitUntilExit` after. Latent since the scanner was introduced; newly surfaced as plugin footprints grew

## [0.4.0] - 2026-04-21

### Changed

- **Distribution**: blip now ships as a proper `.app` bundle at `~/Applications/Blip.app` instead of a raw Mach-O in `/opt/homebrew/bin/`. The bundle has a stable `CFBundleIdentifier=com.elpabl0.blip` and is ad-hoc signed with an explicit designated requirement `identifier "com.elpabl0.blip"`. macOS TCC keys grants by the DR, so the Accessibility permission now persists forever across `brew upgrade` — grant once on first install, never again. Previously every brew upgrade moved the binary to a new cellar path (`HEAD-<sha>/bin/BlipApp`) and changed its cdhash, which TCC treated as a completely new app.
- **`blip install`** now does full setup: assembles/refreshes the bundle, wires Claude Code hooks (existing), writes `~/Library/LaunchAgents/com.elpabl0.blip.plist` pointing inside the bundle, and `launchctl bootstrap`s the service so blip auto-starts on login and respawns on crash. Single command replaces the previous `blip install` + manual `launchctl load`.
- **`blip uninstall`** now tears down the bundle + LaunchAgent in addition to the hooks (best-effort, continues through each step even on partial failure).
- **`blip start` / `stop` / `restart`** prefer launchctl when the LaunchAgent is loaded, falling back to direct spawn/PID-kill only for dev workflows without the agent.
- New `BlipSetup bundle-refresh` subcommand — called from the brew formula's `post_install` hook to rebuild the bundle from the freshly-compiled binary and re-sign with the stable DR. If the LaunchAgent is loaded, also kickstarts the service so the running process picks up the new binary automatically.

### Migration

After upgrading to 0.4.0: `blip install` once, grant Accessibility to **Blip.app** when macOS prompts, then remove the stale "BlipApp" rows from System Settings → Privacy & Security → Accessibility. Future upgrades are zero-touch for permissions.

## [0.3.4] - 2026-04-21

### Fixed

- Notch overlay was eating mouse clicks across a 900×300pt strip at the top of the display — the panel is sized oversized to let SwiftUI morph between states without resizing, but `ignoresMouseEvents = false` meant the transparent padding intercepted menu-bar icon clicks and window close buttons that fell within its bounds. Flipped to `ignoresMouseEvents = true`; blip is entirely hotkey-driven so no interactive surface is lost

## [0.3.3] - 2026-04-21

### Fixed

- Focus-aware suppression silently failed when BlipApp was auto-started via LaunchAgent — launchd spawns processes with a bare `PATH=/usr/bin:/bin:/usr/sbin:/sbin`, so `env tmux …` couldn't find tmux at `/opt/homebrew/bin/tmux`, `TmuxShell.run` threw, and `isPaneFocused` returned false for every query. `TmuxShell.run` now prepends `/opt/homebrew/bin:/usr/local/bin` to the subprocess PATH so tmux resolves regardless of whether blip was started by launchctl or a shell

## [0.3.2] - 2026-04-21

### Fixed

- Focus-aware suppression silently broke whenever a second terminal tab attached to the same tmux session — `TerminalFocusDetector.isPaneFocused` treated `session_attached` as a boolean but tmux emits it as a client count, so every row reported `2` and the filter rejected the match. Relaxed the check to `!= "0"` (any attached client) so the detector correctly suppresses Stop events for the pane you're actually looking at, regardless of how many clients are parked on the session

## [0.3.1] - 2026-04-20

### Changed

- Phase-based idle choreography — each 20s script window now runs through `[0, 0.4)` universal rest → `[0.4, 1.2)` script-specific intro bridge → `[1.2, 18.0)` body → `[18.0, 18.8)` outro bridge → `[18.8, 20)` universal rest. Every script boundary lands with the pet at `.idle` pose, x=0, so walking↔stationary transitions no longer teleport (e.g. skate → meditate now reads as "rolling → hops off board → stands → sits down → lotus")
- Per-script intro/outro bridge poses — encoded as an `IdleScript.bridges` property (mirrors the `isStationary` pattern) so pose mapping is colocated with each case: wave↔idleWavePrep, skate ends in idleSit (hops off), headphone ends in idleScratch (removes earcups), meditate wraps idleSit (sits down / stands up), etc.
- Walk traversal synced to the script window — every walking script completes one home→edge→home round trip within the 16.8s body phase, then rests at home until outro. `walkSpeed` default 30 → 45 and `edgeDwell` 3.5 → 2.0 so the round trip fits comfortably
- Walk speed auto-clamps up on wide-pill displays so the round trip always ends ≥0.5s before the outro boundary — prevents the teleport that would otherwise occur if the pet was mid-walk when the outro pinned it home
- Pack-up beat extended to cover the full settle window — pet holds `idleSit` for 0.7s then `idle` for the remainder, keeping pose in sync with the x=0 position pin during settle so mid-script activity frames don't show while the pet is stuck at home
- Shared blink/look micro-beats now fire only for walking scripts — stationary scripts (meditate, workout, boxing) skip them so the trance isn't broken by an errant blink

## [0.3.0] - 2026-04-20

### Added

- Fullscreen-aware notch hiding — `FullscreenMonitor` observes active-space changes and uses `CGWindowListCopyWindowInfo` to detect any app in fullscreen on the target display; panel `orderOut` during, `orderFrontRegardless` on exit. Per-display (fullscreen on laptop with notch on main display = no hide)
- Passive-surface auto-dismiss — peek / preview / stack states now dismiss automatically after 12s OR instantly when the user focuses the originating tmux pane (two-layer check: terminal frontmost + pane active). Expand / question / sessions remain pinned until manual dismiss
- Two-hand typing animation — upper + lower arms alternate strikes on the laptop keyboard at 6 Hz; matches the rhythm a human reader associates with real typing
- Post-typing "pack up" pose — pet holds `idleSit` for 0.7s after `anySessionWorking` flips false, then extends into the full idle rest. Reads as "stood up from the desk" instead of an instant pose swap
- Laptop exit animation — slides down, fades out, scales to 55% over 1.0s when the session ends (replaces the previous hard disappearance)
- 5 new creative idle scripts — skateboarding (full sprite with board + rolling wheels), headphones walk (earcups + head bopping between open/closed eyes), workout (bicep curls at 2 Hz), meditation (lotus pose with drifting ॐ at 0.4 Hz breathing), boxing (alternating jabs at 3 Hz). Added alongside the original 5 (wave, stretch, drowsy, curious, dance)
- Shuffled-deck script rotation — each 200s round plays all 10 idle scripts in a randomized order, with anti-repeat ensuring the same script never plays back-to-back across round boundaries. Deterministic per-round seed keeps the rotation testable
- Stationary edge-pinning — workout / meditate / boxing scripts keep the pet at the pill's leading edge (walkRange suppressed) so it's never hidden behind the hardware-notch cutout
- Walk cycle reset + fade-in on idle entry — pet starts every walking cycle from the home position (phase A, facing right, no mid-cycle teleports) and fades in over 0.55s after a 0.35s delay that masks the SwiftUI layout morph
- Settle pause — pet stands still at home for 1.5s after entering walking mode before the traversal starts (reads as "stood up, gathering bearings")
- New sprite characters — `W` (skateboard wood), `w` (wheel — rendered as dark circle), `D` (dumbbell metal), `H` (headphones), enabling the creative activity poses
- Expand-mode typography overhaul — H2 headings now have a Claude-orange accent bar on the left; real size hierarchy (body 15pt, H3 +2, H2 +5 bold, H1 +8 bold) with `-0.3pt` tracking; 1.45x line-spacing for comfortable long reads; inline code pills (subtle gray background instead of universal orange); language-tagged fenced code blocks with left-border accent; blockquotes get matching left-border treatment; refined `‣` bullets at dim white instead of loud orange; per-paragraph top margins so headings get real section breaks
- Notification `tmux_pane` plumbing — `NotificationEvent` now carries the originating pane; `BlipHooks` injects `$TMUX_PANE`; `apply(notification:)` threads it to `recordSessionStart` so the synthetic scan entry is replaced rather than duplicated

### Fixed

- CWD encoding bug — `transcriptPath` / `latestTranscriptPath` now replace both `/` AND `.` with `-` (Claude Code encodes both characters this way). Previously any project with a dot in its path (`blip.vim`, `site.com`) had transcript lookups silently fail → `isActivelyWorking` fell through → pet showed idle while working
- Duplicate session rows in overview — `apply(notification:)` now passes `tmuxPane` to `recordSessionStart`, so `replaceSynthetic` correctly drops the scan placeholder instead of leaving real-entry + synthetic-entry coexisting
- Pet "teleport on idle entry" — every walking cycle now resets relative to `walkStart` (not absolute `Date.now`); opt out of the body-level `.animation(transitionAnimation, value: model.state)` via `.transaction { $0.animation = nil }` on Pet so the matchedGeometryEffect doesn't animate position changes across headers
- Pet "sliding in from outside the notch" on subsequent preview dismissals — matched-geometry-effect now uses `properties: .size` (not the default `.frame`) so position differences between opened/closed headers snap instead of animating; opacity fade hides any residual transition
- Post-Stop "pet types again" bug — removed the experimental transcript-mtime fast path that fired on Claude's post-Stop metadata writes; hooks are authoritative again

### Changed

- Idle variety — rewrote `resolveIdlePose` from single-path metronome to 10-script rotation with shared micro-beats (blink, look) woven in
- Script-selection model — `IdleScript` enum replaces stringly-typed int switch; stationary-check now lives on the enum case itself (`isStationary`) so reordering cases can't silently break edge-pinning
- Pet rendering opt-out — pet view uses `.transaction { $0.animation = nil }` to opt out of ambient state-change springs that were animating cross-header position changes as a big slide
- Pet + Laptop HStack spacing now `-6` so the pet's arm tip visually overlaps the Laptop's keyboard deck
- Passive-focus polling now routes through `TerminalFocusDetector.shouldSuppress` (single source of truth for the 2-layer focus check)

### Performance

- Shuffled-deck cache — `IdleScript.currentScript` memoizes by round number (200s); was re-shuffling on every 6Hz render (~120 array allocations/sec), now at most once per round
- Precomputed header levels — expand-mode paragraph rendering precomputes `paragraphHeaderLevel` for all paragraphs once per render instead of calling it inside the `ForEach` (was re-splitting each paragraph's first line on every SwiftUI invalidation)

## [0.2.0] - 2026-04-20

### Added

- Sessions overview (`⌃⌥ L`) — pull-UI list of every live Claude session with working/idle status, navigable with `J/K` and `Enter` to jump
- Focus-aware notch suppression — `Stop` events are skipped when the user is already viewing the originating tmux pane (terminal frontmost + pane active on an attached client); other-session events still surface
- PID-based session reconciler — periodic tmux+ps scan seeds pre-existing Claude panes, auto-evicts entries whose process has exited
- Transcript-mtime activity signal — working state derived from `~/.claude/projects/<cwd>/<session>.jsonl` mtime + pid liveness rather than fragile hook flags; 10-minute ceiling catches silent user-cancels
- `PreToolUse` heartbeat — keeps `lastPing` fresh across long tool-heavy turns (best-effort; skipped silently when unavailable, e.g. in bypassPermissions mode)
- Cross-session pet typing — pet stays in `typing` pose whenever any session is working, even while the notch shows another session's preview
- Pet dwell intervals — pet pauses ~3.5s at each edge of its walk range instead of pacing continuously
- `personalName` config — defaults the stop fallback message to `"{personalName}, your turn"`; set via `blip config set personalName <name>`
- Laptop sprite beside pet in both closed and opened headers whenever any session is working
- `SessionStart` hook registration — new sessions appear in the overview without waiting for the first prompt

### Changed

- Dismiss hotkey: `⌃⌥ X` primary (`⌃⌥ Esc` still works as non-letter fallback); avoids macOS dead-key letters (A/C/E/I/N/O/U) that get swallowed by the input method
- Typing animation rate bumped 3 Hz → 6 Hz for snappier tap feel; 10s cycle with sip + thought-bubble beats
- Unified animation curves (`Motion.surface` / `content` / `carousel` / `resize`) for cohesive Apple-style transitions
- `jumpDismiss` no longer removes still-working sessions from the registry, so pet keeps typing when you jump mid-turn
- Sessions overview labels simplified to `working` / `idle` / `done` (no seconds suffix)
- `apply(notification:)` no longer marks sessions as working — notifications mean "Claude is waiting on the human", not generating

### Fixed

- `Notification` events no longer falsely flip working=true (was a major source of phantom typing)
- Duplicate session rows from scan-placeholder + hook entries for the same tmux pane
- Suppressed-Stop leaving `state = .working` stuck when user was in the originating pane
- Pet briefly idle during silent thinking gaps — activity window widened and falls through to hook state when transcript is quiet

## [0.1.1] - 2026-04-20

### Changed

- Dedupe executable sibling resolution into shared `BlipCore.ExecutableLookup`
- Dedupe `composeSessionTag` across `AppModel` and `SessionRegistry`
- Extract `measuringHeight(into:)` ViewModifier (3 call sites)
- Cache `ISO8601DateFormatter`, `JSONDecoder`, and `JSONEncoder` on hot paths
- Lowercase `blip` binary on Homebrew install (formula fix)

### Removed

- Unused `handleExitPlanMode` and `formatAnswer` functions in BlipHooks
- Dead `fakeOptions` alias in AppModel

## [0.1.0] - 2026-04-20

### Added

- Initial public release
- Live preview of Claude's last reply with markdown rendering (bold, italic, code, headers, bullets, quotes, fenced blocks, tables)
- Expand toggle (⌃⌥ Space) for truncated replies
- Jump-to-tmux (⌃⌥ Enter) using pane `@cwd` / window name lookup
- `AskUserQuestion` picker intercepted at the hook layer — pick from the notch with ⌃⌥ 1–N
- Plan mode + permission prompts surface as calm notch peeks
- Multi-session carousel with page dots when 2+ sessions finish within a 30-second window
- Animated walking pet (idle / working / face-content / celebrate)
- Byte-perfect install/uninstall of `~/.claude/settings.json` via manifest-backed absorbs
- Configurable via `blip config` (display, logLevel, menuBarEnabled, stopFallbackMessage)
- Homebrew install via `alkautsarf/tap` (head-only strategy)

[0.8.0]: https://github.com/alkautsarf/blip/releases/tag/v0.8.0
[0.7.1]: https://github.com/alkautsarf/blip/releases/tag/v0.7.1
[0.7.0]: https://github.com/alkautsarf/blip/releases/tag/v0.7.0
[0.6.1]: https://github.com/alkautsarf/blip/releases/tag/v0.6.1
[0.6.0]: https://github.com/alkautsarf/blip/releases/tag/v0.6.0
[0.5.1]: https://github.com/alkautsarf/blip/releases/tag/v0.5.1
[0.5.0]: https://github.com/alkautsarf/blip/releases/tag/v0.5.0
[0.4.4]: https://github.com/alkautsarf/blip/releases/tag/v0.4.4
[0.4.3]: https://github.com/alkautsarf/blip/releases/tag/v0.4.3
[0.4.2]: https://github.com/alkautsarf/blip/releases/tag/v0.4.2
[0.4.1]: https://github.com/alkautsarf/blip/releases/tag/v0.4.1
[0.4.0]: https://github.com/alkautsarf/blip/releases/tag/v0.4.0
[0.3.4]: https://github.com/alkautsarf/blip/releases/tag/v0.3.4
[0.3.3]: https://github.com/alkautsarf/blip/releases/tag/v0.3.3
[0.3.2]: https://github.com/alkautsarf/blip/releases/tag/v0.3.2
[0.3.1]: https://github.com/alkautsarf/blip/releases/tag/v0.3.1
[0.3.0]: https://github.com/alkautsarf/blip/releases/tag/v0.3.0
[0.2.0]: https://github.com/alkautsarf/blip/releases/tag/v0.2.0
[0.1.1]: https://github.com/alkautsarf/blip/releases/tag/v0.1.1
[0.1.0]: https://github.com/alkautsarf/blip/releases/tag/v0.1.0
