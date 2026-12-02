# Changelog

All notable changes to `tern-projects` will be documented in this file.

## [Unreleased]

### Added
- **Workspaces Clean up**: a group with unchanged workspaces (no source changes, no commits to save, no live agent) ends with **Clean up N unchanged workspaces**. It lists them for one confirmation, then removes each through the same agent and change checks as **Remove**; any it cannot remove are listed with the reason while the rest are removed, and leaving Workspaces stops it before the next removal. A commit the source does not have counts on any branch or tag, not only the checked-out one: such a workspace shows `N commits on other refs` instead of **No changes**, and **Remove** warns that removing it deletes them.
- **Sidebar position memory**: closing Projects with its shortcut remembers which side of its neighbor it sat on (left, right, above or below), and the next panel opens on that side instead of always on the left. Only a panel that lands beside its neighbor is narrowed to the sidebar width. The Projects shortcut on a focused panel also closes it right after a plugin reload, instead of first only refocusing it; Search and Settings still switch it.
- **Read-only chat preview**: **Preview** (dock button, actions menu, or `Space` in Projects) opens the selected OMP or Claude Code chat in a drawer over the lower part of the panel, as a chat view (your messages right, the agent's left), without starting the agent or adding a block to the layout. Thinking and tool output stay hidden, consecutive tool calls condense to one line, prompts you queued while the agent worked appear as your messages, an OMP session shows only the branch OMP resumes on (including one you returned to with a branch summary), and long chats show their newest part. The drawer follows the selection and keeps the selected row visible above it; `Esc`, `Space` on the shown chat, or its close button closes it. Settings and Workspaces hide the drawer.
- **Recents folder scope**: a **This folder** / **All** toggle beside Projects' Recents header narrows the 15 most recent chats to those started in the panel's folder, using the same matching as Search's Worktree scope (so a repository's subfolders count as one folder). **This folder** is the default; **All** shows the previous global list. Ignored source folders stay hidden from both scopes. The choice is remembered across panel reopen and plugin reload, a panel retargeted to another folder keeps that folder across reload, an empty folder shows its own empty state, a scope switch never shows the previous scope's chats, and the same scopes are reachable from Panel options (`Shift + F10`). Search and Workspaces are unchanged.
- **Optional OVNFS Workspaces**: a hidden-when-uninstalled tab for creating and forking checkouts, native Tern agent status, source-change and commit inspection, guarded apply previews and removal, branch preservation, and adding unassigned workspaces as projects. New chat follows the normal default-harness/picker flow in the checkout. Discovery includes official installer locations; Refresh picks up installation or removal without reopening. Workspace UI verified on Linux only; macOS and Windows have not been tested interactively.
- **Unassigned workspaces**: show existing checkouts grouped by source under **Not in a project**, including before the first Mine project exists. **Add as project** prefills the existing editable project form; source changes, commits, agents and safety guards also cover unassigned checkouts.
- **Pin in project**: a chat's menu adds **Pin in project** / **Unpin from project**. A chat pinned this way leads its project cards, its Discovered folder and Recents' **This folder** (newest pin first, even when it is older than the chats those lists show), marked with a pin there, and never joins the global **Pinned** list; Recents' **All** and Search keep plain recency. It is independent of **Pin**. Pins live in their own library table, so the library stays at schema version 3.
- **Rename chat**: a chat's menu adds **Rename…** (also `F2` on the selected chat). The new name shows wherever Projects lists the chat (project and folder cards, Pinned, Recents, Search, the dock and the preview drawer) and survives reindexing. Search finds the chat by its new name and still by its original title. Clearing the name, or **Use original name**, brings back the harness's own title; deleting the chat permanently drops its name. Names live only in Projects: chat files and the harness's own lists are untouched, and names sit in their own library table, so the library stays at schema version 3.
- **Fork mark**: a chat forked from another one shows a fork mark beside its age wherever Projects lists it. Its tooltip, the dock and the preview drawer say which chat it came from (`Forked from <name> · <date>`, using the source's name in Projects when it has one) or `Forked chat` when the source is not indexed; the source itself stays unmarked. Forks are read from OMP and Pi session headers (`/fork`, Tern's Fork, and branching into a new session file) and Codex's `forked_from_id`; Claude Code, Cursor and OpenCode keep no reliable record and are never marked. OMP subagent transcripts are not chats and are not marked. Fork sources sit in their own index table, so the index keeps schema version 1; an existing index fills them in on its next run.

### Changed
- **Chats open beside your terminal**: **Resume** and **New chat** (in Projects and Workspaces) open the chat as a split in the panel's tab, right of the terminal or agent the panel follows, instead of in a new tab. With no followed terminal or agent in the tab, the chat opens right of the panel.
- **Sidebar opens at its width**: a panel opened beside its neighbor appears straight at 56 columns (was a 44-column target) instead of opening at half the pane and then shrinking. It opens at its share of the pane it splits, worked out from the window width the previous panel reported; only the first panel in a window, or one after the window changes width, takes one correcting move. Before, the shrink subtracted a fixed amount from a placeholder width, so the panel landed at a different width in every window.
- **Workspaces list redesign**: projects and **Not in a project** source folders fold like Projects' cards (click, `Enter`, `←`/`→`; `←` on a workspace jumps to its group) and remember the choice; unassigned sources start folded, and a folded group shows its workspace count plus agents working or waiting and commits to save. Each workspace takes one line: unsaved commits first in the warning color, then source changes, or a dimmed **No changes**, with its age at the right (full counts and time in the tooltip), newest first. A single-folder project no longer repeats its path, and **New workspace** is the last row of its group. Agent rows show the agent's title with its state at the right. The header shows the OVNFS state as a dot with the workspace count. Right-clicking a workspace lists its actions.

### Fixed
- **No panel left alone in a tab**: when the last terminal, agent or other block in a tab is closed, parked or moved to another tab, its Projects panel closes too, so the tab goes away instead of holding only the panel. A panel you move into a tab of its own stays, and the side the next panel opens on is unchanged.
- **Click to place the caret**: the panel's text fields (search, project name, **Rename…** and the other dialogs) use Tern's native text editing, so a click places the caret and a drag or `Shift`+arrows selects. Before, the caret moved only with the keyboard.
- **Copy and paste in text fields**: `Ctrl+V` (`⌘V` on macOS) pastes into the panel's text fields, and `Ctrl+C` / `Ctrl+X` copy or cut a name that is selected whole, as **Rename…** opens with it. Before, only `Ctrl+Shift+V` pasted there and a whole-selected name could not be copied.
- **Dialog buttons**: **Cancel** sits at the dialog's far left and its action at the right; before, **Cancel** floated midway with a gap on its left. **Rename…** shows **Use original name** under the original name, so its footer no longer runs past the dialog's edge.
- **Panel folder follows the terminal**: the folder behind **New chat**, Recents' **This folder** and Search's **Worktree** / **Repository** scopes now follows the terminal or agent last focused in the panel's tab, as Tern's Files pane does. A `cd` there or a click on another terminal updates it in place without closing open dialogs or leaving the Recents page (a row menu for a chat from the old folder closes with its row); **Refresh** re-reads it. After a plugin reload, until you click a terminal, the panel follows the tab's focused or only terminal. Previously the panel kept the folder it was opened with until reopened.
- **Workspace mutation safety**: Enter honors Cancel and other focused dialog buttons; queued operations and save-then-remove recheck native agents against a successful current checkout listing at execution time. Resolve agent/checkout real paths and isolate Git repository-selection environment overrides in Git and OVNFS children.
- **Workspace roots and details**: show repository-wide capture/apply roots for curated subfolders and keep their checkouts visible. Count checkout commits against an empty base for unborn sources, retain fail-closed Git errors, and re-request details cancelled by tab changes.
- **Workspace navigation and results**: project creation started from Workspaces stays there on save or cancel, selects the expanded new project and regroups its checkouts. Use collision-free tree row keys and qualified selection IDs with scrolling, and persist acknowledgement of results finishing in an already shown agent tab.
- **Panel readability**: use English-only workspace labels and reserve space beside scrollbars so settings cards, list rows and dialog content do not sit underneath the thumb.
- **Workspace review safety**: count commits on surviving refs when checkout HEAD is unborn, retain agent guards for deleted checkout descendants, and take a final native agent snapshot after slow authorization (again after saving a branch). Routine library refreshes preserve dialogs and drafts. Missing project folders keep exact checkout associations with visible errors and retry resolution; loading/failed membership never offers unassigned actions. **Add as project** is selectable with arrows and Enter.
- **Unborn HEAD recovery**: show the retained refs and plain-English steps to switch/create a branch before saving. Save-then-remove refuses an unborn HEAD; explicit warned removal remains available. No custom non-HEAD ref preservation is attempted.
- **No flash after quick changes**: archiving, restoring, pinning or unpinning a chat, and other one-click changes, no longer flash a "Saving…" banner that pushed the whole list down and back; the banner now appears only when a change is still running after half a second, or at once when you hide its dialog.

## [0.2.14] — 2026-11-13

### Fixed
- **Remote chat launches**: start and resume chats through the host CLI in the originating panel's window and session, preserving ACP preferences. Link fallback receives a fresh authorization lifetime after CLI failure.

## [0.2.13] — 2026-11-12

### Added
- **Source-folder ignores**: Discovered folders offer a reversible **Ignore source folder…** action; Settings lists ignored paths with **Unignore**. Rules cover existing and future descendant/worktree chats consistently across projects, recents, pins, search, and archived browsing, before counts and pagination. Library schema v3 preserves rules across index rebuilds without changing transcripts, assignments, retained memberships, pins, or archive state.
- **Pull request checks**: GitHub Actions runs backend tests and Clippy correctness/suspicious-pattern checks on Linux, macOS (Intel), and Windows, compiles runtime Luau and enforces strict headers, and validates workflows and shell scripts. A stable **PR checks** status aggregates the results; fork runs require no secrets and use read-only permissions and pinned, verified tools.

### Changed
- **Library compatibility**: source-folder ignores upgrade library schema v1/v2 to v3. Older builds cannot open v3; they refuse it without overwriting data. Back up the library before upgrading if rollback is required.
- **Portable integration fixtures**: select Cursor storage by platform, JSON-escape Windows worktree paths, compare folder and repository roots without platform-specific spelling assumptions (including concurrent first-open checks), and generate synthetic Git metadata inside the temporary home for clean CI checkouts.

### Fixed
- **ACP resumes**: Codex and Claude Code Resume open Tern’s ACP interface when automatic ACP is enabled, while respecting each agent’s own-interface preference. Copied resume commands remain portable CLI commands.

## [0.2.12] — 2026-11-06

### Fixed
- **Rust toolchain discovery and builds**: honor Cargo installations selected through the host's `PATH` before checking Cargo home and common Unix installation locations, including Homebrew. Add the resolved Cargo directory to the build `PATH` across platforms so Cargo can find `rustc` and sibling tools, while preserving Apple's SDK/compiler overrides on macOS.
- Thanks to [@lumiarna](https://github.com/lumiarna) for their first contribution in [PR #1](https://github.com/thegeneralist01/tern-projects/pull/1).

## [0.2.11] — 2026-11-05

### Added
- **Native shortcut customization**: Projects Settings shows Tern’s actual global bindings, including user overrides, unbound commands, multiple shortcuts, and key sequences. **Edit in Tern** opens native Settings; copyable action IDs and **Open settings.json** cover unbound commands absent from Tern’s Keyboard page. Panel-only controls remain a separately labeled reference, with no second shortcut configuration.

## [0.2.10] — 2026-11-04

### Added
- **Update confirmation toast**: successful manual and automatic in-app updates show **Updated!** with the installed version, even if the Projects panel closes during reload. Failed or unconfirmed installations stay silent; acknowledged successes are not repeated on subsequent reloads.

### Fixed
- **Chats survive project folder changes**: existing indexed chats remain associated with their project when its source folders are changed or renamed, including archived chats and overlapping projects. Retained associations survive reindexing and apply to project-scoped search; explicit assignment choices still take precedence. Reusing the old path does not pull unrelated new chats into the project. Historical missing paths resolve through surviving parents, including macOS filesystem aliases. Original transcripts are unchanged.

## [0.2.9] — 2026-11-03

### Changed
- **Update checks every 6 hours**: automatic checks now run at startup when the last check is at least 6 hours old, then every 6 hours, instead of daily. With Automatic installation enabled, new releases arrive within about 6 hours.

## [0.2.8] — 2026-11-03

### Added
- **Automatic installation**: opt-in automatic updates under Settings → Plugin updates (off by default). When enabled alongside automatic checks, newly checked official versions install without manual review. Automatic installation attempts at most once per version without automatic retry on failure, defers while permanent chat deletion is active, and preserves manual review after a failed attempt.

## [0.2.7] — 2026-11-03

### Fixed
- **Stale update errors**: after a terminal update installs the version a failed in-app installation targeted (or newer), Settings shows the plugin as current instead of keeping the old installer error. Check failures and failures for versions still newer than the installation remain visible.

## [0.2.6] — 2026-11-03

### Fixed
- **In-app installer discovery**: resolve the Tern executable from the host's PATH or standard user-local CLI and macOS application locations before starting the approved installation. Updates no longer depend on the GUI host finding a bare `tern` command. Installation consent, deletion exclusion, disk verification, and the single-attempt policy are unchanged.
- Older installations that cannot launch the installer can bootstrap this fix with the README's manual update command from a terminal.

## [0.2.5] — 2026-11-03

### Fixed
- **macOS backend builds**: use the selected Apple SDK and compiler/linker together. An older linker inherited through `PATH` can otherwise fail on newer Command Line Tools SDK architecture entries even when Rust and Cargo are installed.
- **Build diagnostics**: surface compiler errors instead of leading progress/warning output, keep complete Cargo output in Tern's log, and distinguish SDK discovery, Cargo startup, and compilation failures.

## [0.2.4] — 2026-11-03

### Added
- **Plugin update checks**: checks the official stable manifest version at startup when due and every 24 hours, with a persistent opt-out, Check now, and available-update notice.
- **Consent-based installation**: Settings shows installed/latest versions, offers Cancel-first installation review, and always provides the README's manual command. Installation uses Tern's supported installer, verifies the resulting version from disk, recovers status after plugin reload, and never overwrites a linked checkout.
- **Deletion-safe updates**: the in-app installer and permanent chat deletion exclude one another, including deletion requests queued during an installation. Checks remain independent of the Rust backend.

### Fixed
- **OMP permanent deletion**: removes prompt history attributed to the selected session and verified owned dependents, while preserving other sessions and unattributed prompts. Unsupported schemas, trigger side effects, ambiguous identities, busy stores, and stale confirmations refuse before source removal; SQL statement failures roll back before unlinking transcripts.
- **Projects commands and New chat on Tern 0.9.5**: `Projects`, `Projects: Search` and `Projects: Settings` now open the panel, and **New chat** opens its tab. Tern 0.9.5's `cx.session:pane(id)` and `cx.layout:split(id, …)` can return nil for a live pane id, so the window now looks panes up through `cx.session:panes()` and opens the panel with `cx:new_block(…, "split")` when `split` finds no target.
- Thanks to [Florian Séran (@flosrn)](https://github.com/flosrn) for this fix, imported from [commit `abcdcdf`](https://github.com/flosrn/tern-projects/commit/abcdcdfc87f85868d38835e5d7fbaa0fb7b3648e).
- **Responsive New chat**: a configured default harness skips the full tool survey. Preparation shows progress and Cancel, with 15-second launch-plan and 65-second survey deadlines. Timed-out launch plans retain verified alternatives; failed surveys offer an explicit retry without enabling unverified tools.
- **Request lifecycle**: spawn failures reach callers, failing build callbacks no longer strand other requests, and cancelled or superseded launches cannot start queued processes or apply late results.
- **Launch authorization**: short-lived, pane- and payload-bound claims isolate concurrent launches, reject changed commands and replay, and preserve the focused local Projects-panel requirement. Cancel now works while a picker is open.
- **Windows paths**: launch plans, OMP overlays, saved project folders, and folder browsing use normal drive/UNC spellings instead of `\\?\` prefixes. Unsupported device paths and non-Unicode paths are preserved rather than silently redirected.
- Thanks to [Shengfu Zhao (@Zestful-ss)](https://github.com/Zestful-ss) for the [Windows launch fix](https://github.com/Zestful-ss/tern-projects/commit/adb7395f50fdd5331e015a8fecb7b1e76fdbd85c), [folder-storage fix](https://github.com/Zestful-ss/tern-projects/commit/7470c81b6dd21dfebc200dbfd4c7e77ba5619947), [New-chat improvements](https://github.com/Zestful-ss/tern-projects/commit/cca6635cb7081fc1c43e74ec39ab60d2c07cdcba), and [OMP history cleanup](https://github.com/Zestful-ss/tern-projects/commit/f70784911f20fb04e22a92e6c3bd5467ec6a4a6d). Original authorship is preserved; upstream safety and interaction corrections are recorded separately.

## [0.2.3] — 2026-10-16

### Added
- **Visual hierarchy**: title-case section headings (`Pinned`, `Projects`, `Folders`, `Recents`), aligned margins, and an inline `+` button on the Projects header for immediate project creation.
- **Multi-folder workspaces**: projects group multiple source folders with a designated **Primary** launch directory; automatic `--add-dir` flag passing for supported harnesses (OMP, Claude Code, Codex).
- **One-handed keyboard navigation**: 4-stop `Tab` view cycling (`My projects` ➔ `Discovered` ➔ `Search` ➔ `Settings`), `Shift+F10` options menu, keyboard-navigable archived pages (`Ctrl+P` / `Ctrl+N`), and `Esc` hide for in-flight mutations.
- **Inspectable dock**: dedicated branch indicators (`⎇ main`) that don't truncate when directory paths are long.
- **Safe operation lifecycle**: operation errors stay inside their active sheet; in-flight tasks can be dismissed (`Esc`) without cancelling background execution.

### Changed
- Overlay cards, dialogs, and menus now use solid backgrounds (`var(--card)`) to eliminate background bleed-through.
- Unified primary buttons to match native Tern sheet styling in both light and dark appearances.

### Fixed
- Serialized SQLite first-open initialization lock to eliminate database busy errors during concurrent first launches.
- Preserved nearby row selection when an active project, pin, or chat is archived, unpinned, or deleted.

---

## [0.2.2] — 2026-10-15

### Added
- **Automatic backend build**: compiles the Rust indexer in the background on first plugin load without manual steps.
- **Product rename**: clean migration from legacy `tern-sessions` namespace to `tern-projects`.

### Fixed
- Serialized index schema migration in a single SQLite transaction with lock re-checks to prevent startup races.

---

## [0.2.0] — 2026-10-15

### Added
- Curated **My Projects** view alongside automatic **Discovered** folder groups.
- Durable project metadata storage in `library.sqlite`, isolated from the disposable search cache.
- Fresh chat launching directly into installed agent CLIs (`omp`, `claude`, `codex`, `pi`, `opencode`, `cursor`).
- Global pinned chats and 15-chat recents list.
- Local chat archiving and verified native deletion across all 6 supported harnesses.
