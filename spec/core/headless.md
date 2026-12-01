> Part of the loomworks core specification -- see [`README.md`](README.md) for the index and the section-range table.
> The section numbers below are the ORIGINAL global numbers from the core spec; they are NOT local to this file and do NOT restart at 1.

## 16. Headless / Standalone Execution

The system runs in two execution environments: the **interactive editor
host** and a **non-interactive (headless) host**. All contracts in §1–§15
hold in both, except those explicitly scoped to the editor — UI ([loomworks.nvim `spec/plugin.md` Part II (UI)](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#part-ii-ui)),
Neovim commands ([loomworks.nvim `spec/plugin.md` §14](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#14-neovim-commands)), LSP integration ([loomworks.nvim `spec/plugin.md` §9](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#9-lsp-integration)), auto-load ([loomworks.nvim `spec/plugin.md` §13](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#13-auto-load)), and live
file-tracking reconciliation (§2.5). A headless host performs a bounded
subset of behavior: resolve a profile and run its build / clean / test
tasks to completion, reporting a process exit status.

### 16.1 Runtime-host neutrality

The behavioral contract is independent of the host that provides the Lua
and asynchronous runtime. Any host supplying the required primitives — a
structured filesystem, process spawning, an asynchronous I/O event loop,
and JSON encoding/decoding that distinguishes object, array, and null
(including the empty-object vs empty-array distinction, §1.9) — MUST
produce identical results. State serialized by one host MUST be readable,
with identical meaning, by any other host.

### 16.2 Source of truth without the working copy

A headless invocation MUST be able to resolve any **published** profile to
its build commands from the published snapshot (§2.1) plus the cache (§2.3)
alone, with no working copy (§2.2) present. Publishing (§2.4) therefore
MUST emit a snapshot self-sufficient for this resolution. When a working
copy is present it MAY be read as input. A **build** (§16.4) MUST NOT create
or modify it — build invocations are non-mutating so CI runs stay
reproducible; an explicit **management** operation MAY write it (§16.9).

### 16.3 Explicit profile selection

The active profile is working-copy state (§4.2) and is not assumed in a
headless invocation. The profile to operate on MUST be selected explicitly
by the caller. Absent an explicit selection, a non-interactive build-shaped
invocation (build, clean, test, run, reset, …) is **always** an error — even when
the workspace has exactly one profile, and regardless of the working copy's
active profile: it never uses the active profile and never infers one. The
error lists the available profiles and points at the invoked verb's named form
(e.g. `lw test <profile>`; a unique substring is accepted, below) and at read-only introspection (§16.18) for
deterministic selection in scripts. An interactive invocation MAY fall back to
the active profile, then to the sole profile; the read-only listing / show
verbs and the profile fill-value management verbs keep their own no-argument
defaults (below, §16.9, §16.18).

A profile MAY be named by a **truncated tool selector** — a prefix of a tool
key that omits trailing detail, such as a compiler family plus major version
(`ninja-clang-18`) or a toolchain family plus major version without its
edition (`msvc-17`). A CI matrix can therefore name a toolchain without
pinning either the exact patch version or the specific edition installed on a
given runner image.

Matching is **anchored at segment boundaries**: the selector must be followed
in the candidate key by a version separator or a segment separator, so a
truncated selector never resolves a different segment (a `…-1` selector
matches neither `…-18` nor `msvc-17`). It is a prefix, not a substring —
`msvc-17` does not match `ninja-msvc-17-…`. Among candidates the highest
matching version wins; when candidates carry no distinguishing version (two
editions of the same toolchain) the choice MUST still be deterministic and
independent of enumeration order. When a selector matches more than one
**profile** the invocation is an ambiguity error, never an arbitrary pick.

A profile MAY also be selected by a **stable positional number**. Every
profile listing assigns each profile a number from a fixed ordering — the
profiles sorted ascending by key, numbered 1..N — so a profile's number is the
same in every listing and does not depend on the active profile or on display
order. Wherever a command takes a profile, a bare integer operand is accepted
in place of the key and resolves to the profile at that position; an
out-of-range number is an error naming the valid range. Profile keys are never
bare integers, so name and number selection never collide. Numbers are an
**interactive convenience only** — the ordering is recomputed each run and a
number may shift when profiles are added or removed. Scripts and CI MUST use
keys, and read-only machine introspection (§16.18) resolves keys exclusively
and never accepts a number.

This named-selection procedure — number, then exact key, then unique
boundary substring, with an ambiguity always an error — applies **uniformly**
to every verb that takes a profile operand (build, clean, test, run, and the
management verbs select / show / remove / target). What differs per verb is
only the **no-argument** fallback (§16.9/§16.18): a build-shaped invocation
refuses without an explicit profile, while read-only listing and show default
to the active profile. As surface conveniences that widen accepted input
without changing behavior, item-creating verbs accept `create` and `add`
interchangeably (and removal accepts `rm`, with `target unset` an alias of
`target clear`); launch management (show / remove / set) accepts the §16.17
target addressing — a single `[<project>:]<name>` operand and/or
`--project` / `--launch` flags — in addition to the two-positional
`<project> <name>` form; and a configuration set may be created with positional
`<project> <config>` pairs as well as `project=config` tokens.

### 16.4 Cache-cold vs cache-warm

Build-unit readiness derives from the cache (§3.1). For a build unit with
no valid cache entry, a headless invocation MUST perform the full readiness
sequence — tool detection (§3.3) then configure (§5.2) — before build. For
a unit with a valid cache entry it MAY build directly. Tool identity
resolves from live detection when available, otherwise from cached tool
data (§1.5, §2.3); resolution MUST succeed from cache alone when detection
has not run.

**Why a configure runs.** Whenever a headless build (re)configures a unit it
reports, on one line before the configure's output, why and how: the build
gate's reason — `first configure`, `configure record missing (existing build
directory)` (§5.1), `previous configure failed`, `forced
(--reconfigure)`, a staleness reason (§5.1: `configure record from an older
lw`, `options changed (<names> added|changed|removed)`, `module configuration
changed`, `configuration environment changed`, `compiler launcher changed`),
`project files changed`, or `build directory missing` — prefixed with the
module's classification (§8.1 `reconfigure`): `configure: <reason>` for a
first configure (or when the module does not say), `full reconfigure
(<mechanism>): <reason>`, or `reconfigure (in place): <reason>`. For example
`full reconfigure (--fresh): configure record from an older lw`. The editor
logs the same line.

**The command line.** Every configure and build step — headless or from the
editor — writes its full command line and working directory to the workspace
log at info level; asked to (*Verbose*, below), the runner also prints them
under the step's header. A step whose command is a wrapper shows
the command the wrapper runs (§8.1 `display_cmd`), not the wrapper. Arguments
are quoted for readability, and data in them is rendered like any other
(§16.7). The workspace log (`.lw/workspace.log`) is appended to by every host
and never truncated; past 1 MB it is rotated to `workspace.log.1`, keeping one
old file.

**Verbose.** `-v` / `--verbose` is an option of the build, run, test and clean
commands, given among the command's own arguments (before the command, `-v`
asks for the version); on a run or a test it also applies to the dependency
build. With it the runner prints, under each step's header and on the stream
that header is written to (§16.17 *Output streams*), every command it runs for
that step:

- each configure, build and clean command as `    $ <command>`, followed by
  `    (in <working directory>)`;
- a clean's removal of a directory as `    remove <directory>`;
- each test runner and test program invocation (§16.16), in the same
  `$` / `(in …)` form;
- each deploy step (§8) as `    copy <source> -> <destination>`, or
  `    up to date <destination>` when it is skipped as fresh;
- each device command of remote execution (§18), including the program
  invocation run on the device;
- the environment overrides a step adds, as `    env: <NAME>=<value> …` —
  never the inherited environment. A value that extends the inherited one
  shows only what was added, with the inherited part written as `$NAME`
  (e.g. `env: PATH=C:\gcc\bin;$PATH`), and a variable whose value equals the
  inherited one is not shown.

Commands are formatted as for the workspace log (above). Verbose changes only
what is printed, never what runs; without it none of these lines appear.

**Forced full reconfigure.** `lw build --reconfigure` configures every unit of
the profile before building, whether or not the gate would, forcing each
module's **full** reconfigure (§5.1 *Forced full reconfigure*) — for a build
tree whose configure state the user no longer trusts. Its reason reads
`forced (--reconfigure)` (`first configure` for a never-configured unit). It
is transient (nothing is recorded that makes a later build reconfigure again).

**Failure after a cache-compatibility finding.** The post-configure scan (§5.1,
§8 `cache_compat_scan`) is advisory and never gates the build. When a build
step then fails for a unit whose recorded scan has an `"error"` finding (the
applied launcher fails those compiles), the runner's closing failure message
gains one line pointing back at it. The recorded scan is the one refreshed after
that build step (§8 `cache_compat_stamp`): when the build tool re-ran the
generator during the step and the compile data changed, the finding is re-scanned
first — reported before the closing line — so a flag the build just introduced is
named and one it just removed is not, e.g. `build failed — 1870 compiles use
/Zi, which sccache will fail (see the scan finding above; lw health; lw help
cache)`.

**Build arguments and targets.** A build MAY carry a **build request**: a
list of **targets** to build instead of the default set (`lw build <profile>
--target <name>`, repeatable) and a list of raw **build-tool arguments**
(`lw build <profile> -- <args>`). Both apply to the build steps only — never
to a configure — and reach the module as its build request (§8.1), which puts
them on the native build command before any wrapping, so they take effect
exactly as if typed on that command (e.g. cmake `--build <dir> --target <t>
<args>`, meson `compile -C <dir> <t> <args>`), whatever toolchain environment
the build runs in. An argument the build's wrapper cannot pass through
faithfully is refused with the reason, never dropped. A project whose module
does not support target selection makes a `--target` build an error, as does
forwarding arguments to a module that neither accepts them nor runs a command
they could be appended to (§8.1).

**Naming a build target.** A `--target` operand takes exactly the form
`lw target` lists (§16.18, `<project>:<target>`), or the bare target name.
`<project>:<target>` is **project-qualified** only when `<project>` names one
of the profile's projects (a module's own target syntax may contain `:`);
otherwise the whole operand is a bare name. Every operand is resolved to the
projects that build it before anything runs (no configure, no build tool),
using the profile's projects' **known target lists**:

- a qualified operand selects that project;
- a bare name present in exactly one project's known list selects that
  project; present in several, it is refused as ambiguous before anything
  runs, listing the qualified candidates (`<project>:<target>`);
- a bare name in no known list — a target the module does not introspect
  (e.g. a cmake custom/utility target, or a build-system target such as
  `install`), one of a project whose list is not known yet, or a misspelling —
  is given to every project of the profile, and their build tool decides.

When a `--target` build fails, the closing message names each requested target
the failing project's (then-known) list lacks, with close matches from the
profile's projects in the qualified form. A project's target list is
**known** when its build is configured on this machine and needs no configure
now (§5.2; a configure can change its targets), and the module introspects
targets (§8). The build tool receives the **bare** target name, in each
selected project's build directory; a project no operand selects is neither
configured nor built by that invocation. The same project-qualification rule
(a prefix counts only when it names one of the profile's projects) applies to
every target operand: `lw run` (§16.17), `lw test --target` (§16.16) and
`lw target set`. A build routed through the workspace daemon (§19.15) resolves
its operands identically — the resolution is part of the shared build plan.

A build is additionally gated by the output-artifact conflict rule (§16.28):
a unit whose build would overwrite an artifact currently owned by another
built unit is refused unless the caller forces it.

### 16.5 Toolchain provisioning boundary

A headless host detects toolchains present on the system; it does not
install them. Provisioning build tools is outside the system's contract,
except SDK-provided toolchains (§10).

### 16.6 Non-invasiveness

A headless build is read-only toward project sources and toward the working
copy. Only the cache and build directories are written, under the safety
rules of §2.3 and §5.3. This contract does not itself serialize cross-process
concurrent access to a shared build directory; a host MAY add advisory
exclusion. loomworks does: configure/build/clean/reset (§16.30) hold a
**per-build-directory advisory lockfile** — an `O_EXCL` create (atomic across
processes) of `<dir>.loomworks-lock` beside the directory's §4.6 identity (its
resolved real path, so every spelling of one folder finds the same lockfile,
before and after configure creates the directory) with an
mtime heartbeat so a crashed holder's lock goes stale and is reclaimed. The
editor and the CLI share this lock, so neither operates on a directory the other
holds — in particular a reset (§16.30) cannot remove a directory the other is
building, and a build cannot enter a directory a reset is removing. Acquisition
is **fail-fast** (the loser reports the holder and declines rather than waiting).
The lockfile holds the common lock record of §19.5
([formats.md](../formats.md) §6.1; its operation is rewritten from `configure`
to `build` as the holder moves between steps), and the holder
heartbeats its mtime. A **dead** holder's lock (same host, no process with that
id and start time) is reclaimed at once, and the interrupted step's state is
recovered (§19.5 step 5); a lock on another host, or one whose record has no
start time (an older version), is reclaimed after the heartbeat window as
before. A same-host holder that is **alive but stale** is **hung** and is **not**
reclaimed automatically (it could resume and write): the refusal names it with
the recovery command, and `--break-locks` on the command recovers it (§19.5).
`lw unlock <profile> | <build dir> | --all` removes a lock whose holder is gone
(dead, or stale where it cannot be checked), recovering its state as on any
reclaim, and refuses a live or hung holder's lock naming it (exit 1);
`lw unlock --force …` removes the record whatever the holder's state, without
stopping it, after warning that it may still be running and writing. A build
directory argument is a path (it contains a separator), relative to the
workspace root or absolute, and must lie under the root both as spelled and
by its §4.6 identity (its resolved real path under the root's, so a junction
or symlink to a folder outside the workspace is refused, naming the resolved
lockfile for removal by hand); only the lockfile `<dir>.loomworks-lock`
beside that identity, a regular file, is removed. Compatibility with versions
before this identity rule: [formats.md](../formats.md) §10. The CLI also releases
its build locks on interrupt as well as on normal exit, so an interrupted
(Ctrl-C'd) build does not leave a lock for the stale-reclaim window. An
**interrupt** is any of: SIGINT (Ctrl-C), SIGTERM, SIGHUP (a terminal hangup)
and, on Windows, CTRL_BREAK_EVENT and CTRL_CLOSE_EVENT (the console window
closed) — each takes the same cleanup path and exits 130.

The state files themselves are shared under the concurrent-writer rules of
§2.7, which every host follows: a headless build that records its result in the
build cache merges with whatever the editor (or another CLI) wrote there
meanwhile instead of overwriting it, and the editor merges the CLI's build
records the same way when it saves inside its reconciliation window. A
headless working-copy mutation (`lw project …`, `lw profile …`, …) whose save
finds the working copy changed on disk since the command read it writes
nothing and exits **1** with `lw: the working copy … changed on disk …` — the
command is re-run, not merged. A working copy or build cache whose schema is
newer than the running version (§2.7) refuses the command with the update
message and is left unchanged.

### 16.7 Reporting

Success or failure is reported via process exit status; task output streams
to standard output and standard error. No editor UI is required or
produced.

A step or launched program that a **signal** ended (on POSIX: the
out-of-memory killer, `kill -9` on the build tool) has **failed**, whatever
exit code the platform reports for it: its status is the conventional
128 + the signal number (137 for SIGKILL), its failure line names the signal
(`build failed (killed by signal 9 (SIGKILL)): <step>`), and it is never
recorded as configured or built. A step the runner itself stopped (a
cancelled daemon build, §19.15) is still reported as stopped. Platforms
without such signals report the exit code unchanged.

Text the runner prints on its own behalf — status, health, profile,
configuration and tool listings, diagnostics — routinely includes **data**
read from the workspace files, the cache, the health cache or tool probes
(names, paths, versions, option values), which a cloned repository controls.
Such data MUST NOT reach the terminal as control sequences: every control
character except tab and line feed is rendered visibly (e.g. escape as `^[`),
so data can never move the cursor, rewrite the screen, set the window title or
clipboard, or forge hyperlinks. The runner's own coloring (*Highlighting*,
below) is unaffected. Output relayed verbatim from a build tool or launched
program is that program's own output and is passed through unchanged.

**Step headers.** Each step of a build, clean or test — configure, build,
clean, a test runner or test program — is announced on one line of the form
`==> [<kind>] <name>`, where `<kind>` names the step (`configure`, `build`,
`clean`, `test`) and `<name>` the unit, runner or program it applies to. The
lines around the headers — the invocation's lead line (e.g.
`building profile: <profile>`), the configure reason (§16.4), outcome lines
(e.g. `BUILD OK: <profile>`, a test step's `passed`) — are informative in
their wording.

**Highlighting.** Every line the runner prints on its own behalf has a
**role**: the invocation's lead line, a step header, a configure reason
(§16.4), a printed command (§16.4 *Verbose*), a success outcome, a failure,
a warning, or **plain** — an informative line that fits no other role (e.g. a
`JUnit: <path>` report location, a summary line, a note), which is never
colored. The runner colors its lines by role, never by matching their
text, so the phases of a run stand out from the tool output between them.
Whether it colors is decided by the global option `--color=auto|always|never`
(`--no-color` is short for `--color=never`), default `auto`:

- `auto` colors a line only when the stream it is written to is a terminal —
  standard output and standard error are tested separately, and on Windows the
  runner enables escape-sequence processing on that stream's handle — and
  never while the `NO_COLOR` environment variable is set to a non-empty
  value (an empty `NO_COLOR` counts as unset). The `CI` variable plays no
  part.
- `always` colors regardless of the terminal test and of `NO_COLOR` (for log
  viewers that render escape sequences); `never` does not color.

The option governs all of the runner's own coloring (status, health and other
listings included). It never applies to output relayed from a build tool or
launched program, and the runner never adds or changes variables in a child's
environment to influence its coloring (a changed configure environment would
itself trigger a reconfigure, §5.1) — except under the live status line
(below), which pipes the step's output and so restores the color the tool
would have shown on the terminal. Without color, every line's text is
exactly what it is with color, minus the escape sequences. *Informative:* a
step header's `==>` is bold cyan and the rest bold; reasons and commands are
dim; success is green, failure red, a warning yellow.
The output of the host operations that never redirect (§16.23) — reporting
the host version and self-update — is printed by the invoked host and is never
colored.
A workspace load's warnings and errors are the runner's own lines, with the
warning or failure role, on standard error: every command that uses the
workspace prints them, in-process (which loads it each time) and through the
daemon (§19.13 "Load warnings") alike. *(Step 6b-α: before it, some of them
reached the in-process output uncolored, as Neovim's own notification
lines, and a warm daemon's requests did not print them.)*

**Live status line.** While `lw build`, `clean`, `test` or `run` runs
configure, build or clean steps (a test's or run's dependency build included;
a test runner or program step keeps its plain header in-process), the runner keeps a **status line** on the terminal's bottom row,
in reverse video: the step's kind, `<profile> › <name>`, the step's position
(`step <i>/<n>`, when the run has more than one step), the tool's progress when
the runner recognises it, the step's elapsed time and, from the second step,
the run's total time (e.g. ` BUILD  dev › app  step 2/3  [143/512]  0:41
(total 1:05) `). When the line is too wide for the terminal, the total, the
step position, the elapsed time and the progress are dropped in that order,
then the name is shortened with `…`; it never wraps. The step's output scrolls
above it.

- *Brackets.* The step header (*Step headers*) is replaced by a highlighted
  start line (` ▶ BUILD  dev › app  step 2/3 `); the detail lines after it are
  unchanged. When the step ends, the status line is replaced by an end line —
  `✓` or `✗`, the kind, the name, the final progress and the elapsed time
  (` ✓ BUILD  dev › app  [7/7]  0:03 `) — that scrolls up with the output.
  A run's program gets the start line only (` ▶ RUN  dev › app `, then its
  argv and working directory as plain lines, in place of the `running …`
  line, §16.17): it is attached to the terminal, so there is no status line
  while it runs and no end line.
- *Tool output.* The step's standard output and error are piped through the
  runner instead of inherited, and pass through unchanged — every line, escape
  sequences included — never shown in the status line. Lines the runner
  recognises only feed the progress: ninja's `[<n>/<m>]` (also under
  `cmake --build` and meson) and make's `[ <p>%]`. Since the tool sees a pipe,
  the runner sets `CLICOLOR_FORCE=1` and `FORCE_COLOR=1` in the step's
  environment when the line is colored (below), so tools that honour them keep
  their color; ninja then prints every `[n/m]` line instead of one updating
  line. These variables are never part of the configure environment (§5.1).
- *When.* Only when standard output and standard error are both terminals (on
  Windows with escape-sequence processing enabled), `TERM` is not `dumb`, the
  `LW_STICKY` environment variable is not `0`, and the global option
  `--no-sticky` is not given; never when the status lines go to standard error
  (§16.17 *Output streams*). Otherwise nothing changes: the step inherits the
  terminal and the output is byte-identical to the output without this feature.
  The line is never written to a file, a machine-readable payload or the
  workspace log.
- *Color.* The badge takes the kind's hue (the end line green or red) when
  the runner colors (*Highlighting*); with `NO_COLOR` or `--color=never` the
  lines are reverse video only and no color variable is set.
- *Exit.* The line is removed and the cursor restored before the command
  exits, including on an interrupt (§16.6) or an error.
- *Daemon mode.* The client draws the same lines from the task stream (§19.15):
  a step header starts a step, its output feeds it, the next header or the
  task's end finishes it. The protocol carries no step count, so the lines
  have no `step <i>/<n>` and no total time there, and the daemon adds no color
  variable (§19.15).

Every command documents itself: `lw help <command>` and, equivalently,
`--help` / `-h` anywhere among a command's own arguments (never after the `--`
that hands the rest to a build tool or program) print that command's help and
exit 0 — the flag is never read as an operand such as a profile name. This
holds for the host-level commands too (version reporting, self-update,
installation, pin management): asking for their help never performs them.
A release executable answers every help request from its own embedded code
(§16.11): help is complete for every command, needs nothing acquired, and
never fetches anything.

**Unknown options.** An option (a token starting with `-`, other than a lone
`-`) that the command does not know is a **usage error** (exit 2): it names the
option and points at `lw help <command>`, and nothing runs — a mistyped option
never falls through to a build or a launch. The global options (non-interactive
control, create intent, source selection, pin bypass, color — `--color`,
`--no-color`, *Highlighting* above — and `--no-sticky`, *Live status line*
above) are known to every
command, and are recognised before the command and among its own arguments,
up to the first `--` — never after it. After a launch configuration's command,
when one is added, every token is the program's, verbatim, including lw's own
options (`--env`, `--working-dir`, `--description`), a global option or a `--`.
lw's options go before the command; only a `--` before the command ends lw's
options there. A
target-backed add (`--from-target <target>`) has no command token: until its
first `--`, tokens are lw's options. An unknown option, or a bare token, is a
usage error (exit 2) with a hint to put the program's arguments after `--`; that
`--` is not kept, and every token after it is the program's, verbatim. When a launch configuration's arguments are edited and
on the set-value commands (a configuration parameter, a project variable's
default, a profile fill, a setting), a global option before `--` is lw's own
and `--` is the escape: every token after it is an argument or the value,
verbatim. When a global option taken that way selects a development source that
is not configured, the error adds a hint to put the token after `--`. A
`--help` / `-h` is help only within the same bound. The check stops at `--`: what follows belongs to a program or native
tool and is passed through untouched. It also stops where a command's grammar
hands the rest of the line to someone else or takes a value that may itself
start with `-`: the program arguments after a launch configuration's command,
and a set-value operand (a configuration parameter's value, a project
variable's default, a profile fill). The host-level commands (version
reporting, self-update, installation, pin management) keep their own parsing.
When a launch configuration's arguments are edited, bare tokens before `--` and
every token after it are the new arguments; an unknown option before `--` is a
usage error (exit 2) and nothing is changed — an argument starting with `-`
goes after `--`.

**Option values.** An lw option that takes a value accepts it as the next token
or joined with `=` (`--working-dir=build`, `--env=PORT=8080`; the split is at
the first `=`). A value is required: a valued option that is the last token, or
is followed by `--` or by another token starting with `--`, is a usage error
(exit 2) and nothing changes; a value that itself starts with `--` is given with
`=`. An empty value is written `""` (or `--opt=`), and on a launch edit it clears
that field: `--working-dir ""` on `set` is the same as `--clear-working-dir`, and
`--description ""` on `set` clears the description. On `add`, `--working-dir ""`
stores no working directory. On `describe`, `-m ""` clears the description (§16.35).
`--command ""` and `--from-target ""` are usage errors, since a launch
configuration needs one of them. Any other empty value is a usage error (exit 2):
`lw run --cwd= app` changes nothing. An option that holds one
value is a usage error (exit 2), and nothing changes, when it is given twice.
This covers `--working-dir`, including the alias pair `--cwd` / `--working-dir`,
and `--working-dir` given together with `--clear-working-dir`. It also covers
`--command` and `--from-target`, which are one choice, so giving both is a usage
error. Repeatable options (`--env`, `--unset-env`, `--description`, `-m`,
`--prefix`, `--target`, `--log`) may be given more than once. A usage error (an
unknown, repeated or misplaced option, a missing or malformed value, an empty
value where none clears, or a missing operand when lw cannot ask) exits 2; an
error about the workspace's state, such as no unambiguous default, exits 1.

**Unknown commands.** A command name the runner does not know is likewise a
**usage error** (exit 2) that names it and points at the command index
(`lw help`). An option in the command position — a first token starting with
`-` that is neither a global option nor one of the help / version spellings — is
reported as an **unknown option** in the same form, never as an unknown command.
Both are decided from the command name alone, **before** workspace resolution:
outside a workspace a mistyped command reports the typo, never a missing
workspace, and nothing is read or written. When the name is close to a known
command (an edit distance of at most 2, at most 1 for names under 4
characters: a typo or a plural), the error adds up to three nearest names:
`` unknown command 'targets' — did you mean 'target'? — run `lw help` ``;
with no near name it is unchanged. A help request on an unknown command
(`lw <unknown> --help`) still prints the general usage and exits 0, as above.

**Host-level output is ASCII.** The output of the repo launchers (§16.22), the
host-level commands (version reporting, self-update, installation, pin
management) and redirect notices (§16.23) uses ASCII only (e.g. `-`, `->`,
`...`, `|`): some of it is printed before the runner sets the console's output
encoding, and it is the output most often captured into CI logs and consoles
with a legacy code page. Data it relays (paths, versions) is printed as-is.
Other output, printed after the runner sets a UTF-8 console output encoding on
Windows, is not bound by this rule.
A sub-command's help (`lw help <command> <sub-command>`, or `--help` after the
sub-command) prints only that sub-command's part of the command's help, with a
pointer to the whole; a sub-command the help does not document falls back to
the whole command's help. User-facing help is self-contained: it never cites
specification sections.

This applies to the host's own commands as well: pin management's help
(`lw help bootstrap`) is organised by sub-command — the status page, `install`,
`upgrade` — so `lw help bootstrap install` and `lw bootstrap install --help`
print only the `install` part with a pointer to the whole. The removed `update` (§16.24) has no help
topic. Asking for help of a writing sub-command never performs it.

### 16.8 Host-determined module availability

The set of modules available to a host is determined by that host. A build
unit whose module is unavailable in the current host is reported and
skipped; consistent with §8.0, its declaration is preserved and does not
invalidate the workspace or other units. A management host MAY extend its
available set by acquiring modules (§16.20).

### 16.9 Builds are read-only; management may author

A **build** (§16.4) is read-only toward configuration: it never creates or
modifies projects, configurations, configuration sets, or profiles. This is
what keeps CI runs non-mutating and lets the headless host coexist with the
editor.

An **explicit management** operation MAY author — bootstrap a workspace,
select the active profile, or (where supported) create/edit items — but only
when the caller invokes it directly; it is never part of a build. Management
writes follow the same working-copy model as the editor (§2.4): they land in
the working copy (§2.2), and the published snapshot (§2.1) changes only on an
explicit publish. A read-only / CI invocation runs no management operation.

Selecting the **active profile** (§4.2) is such a management operation, and it
needs no interactive terminal when the profile is named: the name resolves by
the §16.3 named-selection procedure and the selection is written to the working
copy. A companion form **clears** the selection (no active profile). Selecting
the profile that is already active, or clearing when none is active, writes
nothing and says so (`(unchanged)`). Only an *unnamed* selection — an
interactive picker — requires a terminal; non-interactively it is an error that
names the scriptable forms.

Configuration editing addresses a configuration's fields by a **dotted param
grammar** (`get`/`set`/`unset`): a bare field (`inherits`, `languages`, a
module field), a keyed namespace (`options.<KEY>`, `variables.<NAME>`,
`env.<NAME>` for the configuration environment, §1.3.3), and — for a
compiler-family override (§1.3.1) — the three-segment
`overrides.<family>.<name>` for a variable, or the four-segment
`overrides.<family>.env.<NAME>` for an environment variable, where
`family ∈ {clang, gcc, msvc}` (clang-cl counts as clang). A dotted param outside
these namespaces (e.g. `foo.bar`) is **rejected** with an error listing the
valid forms rather than stored as a literal dotted field name; module fields
are bare names. A reserved compiler-driver name in `env.<NAME>` or
`overrides.<family>.env.<NAME>` (invariant 13, matched case-insensitively —
§1.3.3) is **refused** by the same validation the editor applies: `set` exits 1
and writes nothing (the runtime strip-with-warning applies only to a
hand-edited file). Setting `env.PATH` (any case) succeeds but prints a warning
on stderr, naming the full param that was set, that it replaces the tool's
PATH (§1.3.3). An env name that matches an existing entry ignoring case
replaces that entry, keeping the new spelling, and says so (§1.3.3). A `cache`
value (`variables.cache`, `overrides.<family>.cache`, or a profile fill) outside
the valid policies is refused with the valid values listed (§1.3.2). `set` writes the value; an empty value or `unset` clears it,
pruning an emptied family and an emptied override block. A malformed shape
(`overrides` alone, or `overrides.<family>` without a name) and an unknown
family are rejected at parse time; naming a variable not declared in the
project's `variables` is rejected by the same validation the editor applies
(§1.3.1). A `set`/`unset` that changes nothing — `unset` of a param that
is not set, or `set` to the value it already has — writes nothing, says so
(`… is not set` / `(unchanged)`) and exits 0; the same holds for clearing a
profile fill value that is not set, or setting one to the value it already
has. A reminder to publish is printed only after
an edit that **changed** a configuration reaching the published snapshot
(§2.4 effective intent) — and, likewise, after creating a configuration only
when it would reach the published snapshot. "Reaching the published snapshot"
requires a `loomworks.json` to exist: in a local-only workspace (no
`loomworks.json` yet) no edit prints the `lw publish` reminder, for every
management edit (set, describe, rename, map). `get` returns the resolved string for the full path, or the
sub-dict for `env`, `overrides`, `overrides.<family>` and
`overrides.<family>.env`. `show` lists the configuration's `env` alongside its
`options`.

A management host MAY also **rename** an item in place — a project (by key), a
user configuration (by `(project, configuration)`), or a configuration set (by
name). A rename is atomic and propagates to every item that references the old
name (configuration-set mappings, profile mappings, and derived profile keys),
so the model stays consistent without a rebuild; an invalid or colliding new
name is rejected by the same validation the editor applies. Renaming a
configuration is confined to **user** configurations — a module-generated or
preset variant has no user-owned name to change. A rename carries every field
the configuration declares, including its description (§1.10), never a fixed
subset.

A management host MAY also **rename a launch configuration** in place, addressed
by `(project, old, new)`. The operation is the atomic rename of §8.7: the whole
launch table moves, including `deploy`, `device`, `device_log`, `debug`,
`description` and unknown fields, and every profile's default-target
descriptor that names it follows. The same refusals apply: an invalid or
colliding new name, or an unknown old name. When the new name is also the name
of one of the project's build targets, the rename succeeds with a warning on
stderr (`lw run <name>` then needs `--launch` / `--target`, §16.17). The
targets are those of the project's configured builds, scanned on demand as
`lw target` does. When none is configured yet, the check cannot be made and a
note on stderr says so.

A management host MAY also **edit saved test targets** (§1.3.4). The edit is
**profile-addressed** (defaulting to the active profile, like setting a
default target, §16.17), because a name is validated against the profile's
configured build targets and its projects' launch configurations:

- **List** shows, per project of the profile, the effective list in order:
  each entry's name, its occurrence index where the name repeats, its args
  and its `working_dir` as written, its resolved kind (`launch` / `target`)
  where known, and the list's source. A level that declares none names the add form (§16.38).
- **Add** appends one or more entries, one per name, resolved as named
  targets are (§16.16: `project:name` qualification, the ambiguity errors
  between projects), except that a name may also be a launch configuration
  of the project, with the launch configuration preferred (§1.3.4). Each is
  stored **unqualified** on its own project's list. A name that is neither
  an executable target nor a launch configuration of its project is refused
  with the project's executables and launch configurations listed. When the
  project is not configured here and the name is not a launch configuration,
  targets are unknown: the add is refused, naming the build that configures
  it, unless an explicit unchecked option is given, which stores the name
  with a warning. Forwarded arguments (after `--`) become the args of every
  entry added in that call, stored unexpanded. A working-directory option
  (`--working-dir <dir>`, with `--cwd` as an alias, as on the launch edits)
  gives every entry added in that call that `working_dir`, stored
  unexpanded; such an entry is written in the table form, and an entry
  without one in its short form (§1.3.4 "Persistence"). Adding a name that is already
  in the list **appends another entry** (§1.3.4 "Duplicates"); it never
  replaces or refuses, and the edit reports the new entry's occurrence index.
- **Remove** drops **every** entry with each named name. An occurrence option
  removes only the entry with that occurrence index (as the listing shows it)
  of a single named name; an index with no such entry is refused, listing
  that name's entries. **Clear** removes the declaration at a level (so it
  inherits again). An option sets the level to an explicit empty list
  instead.
- **Write level.** By default an edit writes to the configuration the profile
  maps for the entry's project when that is a **user** configuration, and
  otherwise to the project-wide list. An option names a user configuration of
  that project instead, and another the project-wide level. The edit always
  prints where it wrote and which profiles map that configuration (e.g.
  `saved on App/Tests (used by Release:ninja-clang-19, Debug:ninja-clang-19)`).
- **Materialise on inherit.** Because the nearest list replaces the whole
  chain (§1.3.4), an add or remove at a level that currently **inherits** its
  list first copies the inherited list onto that level, then applies the
  edit, and says so (`copied 8 inherited entries from Tests`).
- The no-op and publish-reminder rules of configuration editing (above) apply:
  removing an absent name writes nothing, says so and exits 0. An add always
  writes.

The dotted configuration grammar (above) does not edit `tests`: `set` / `unset`
of a `tests` param is rejected, naming the saved-test-target edit. A
configuration's and a project's show views display the effective list with its
source. A project's view always shows the project's row, with `none project-wide`
and the add hint when it has none, and shows a configuration's `tests` line only
when that configuration's effective list is non-empty or invalid.

`lw project show` without a name shows the workspace's project when it has exactly one. With several, it lists the projects and the `lw project show <name>` form, and exits 2 (usage). With none, it says so and exits 2.

A management host MAY also **set, replace or clear the description** (§1.10) of
a project, a user configuration, a configuration set, a profile or a launch
configuration (§16.35).

A management host MAY also **declare or remove a project variable** (§1.3.1),
addressed by `(project, variable)`. Declaring accepts a `type` (`string` or
`path`, defaulting to `string`) and an OPTIONAL `default`; when the default is
omitted the variable is declared **blank** — it has a type but no value, the
profile-fill case (below). Declaring is create-or-update (it upserts the
type/default of an existing declaration); an invalid type, or a name that
collides with a built-in (§1.3.1), is rejected by the same validation the
editor applies. Removing drops the declaration together with any configuration
overrides of it. This is the non-interactive path that bootstraps a variable so
the override (`variables.<name>` above) and profile-fill (below) operations —
both of which require the variable to already be declared — become usable.

A management host MAY also **set or clear a profile's fill value** for a blank
project variable (§1.3.1), addressed by `(profile, project, variable)` and
defaulting to the active profile when no profile is named. `set` writes the
value into the working copy (§2.2) under that profile; the mirror operation
clears it. Naming a variable not declared in the project's `variables`, or a
profile that does not exist, is rejected. These fill values are per-machine
working-copy state and are never published (§2.4). Filling a profile's blank
variables this way is the non-interactive path through the build gate (§5):
under `--no-input` a build refuses while any blank remains, naming the
variable and profile to fill.

### 16.10 Toolchains outside the search paths

*(Reserved. Section numbers §16.11+ are referenced throughout, so this number
is retained rather than reused.)*

A build machine whose toolchain is not on the host's search paths makes that
installation usable by **declaring it** (§10.1) — the declaration is validated,
identified, and produces a toolchain like any detected one, so the profile pins
it and selection (§16.3) applies unchanged.

A per-invocation override that satisfied a profile's pin from a bare executable
path was considered and **deliberately rejected**: probing an executable yields
its own identity, but not the surrounding facts a module needs to build with it
(a build-system generator, for instance). Reconstructing those would mean either
inferring them from the pinned key — keys are opaque identifiers and are never
parsed (§1.5.2) — or silently assuming a default that is wrong for some
toolchains. Declaration avoids this because the provider *constructs* the
toolchain rather than guessing at it.

The runner declares an installation either from a supplied path or, with none,
from the provider's detected installations (§10.1) — never prompting when it
cannot prompt: several candidates are then an error that lists each as the
explicit with-path declaration. It also lists every provider's detected
installations on request, read-only and outside a workspace.

### 16.11 Release executables and code resolution

A release is distributed as one **release executable** per supported
platform. A release executable contains all the code that runs for it: its
behavior depends on no other file being present, and nothing outside it is
code that runs on its behalf, except modules acquired by the user (§16.20).
Its content hash therefore identifies everything it runs. A release
executable carries its release's version identity and the trusted release
public key (§16.12).

**Supported platforms.** A platform is an operating system and architecture;
its release executable is named by its **asset identity**:

| Platform | Asset | Published since |
|---|---|---|
| Linux x86_64 | `lw-linux-x86_64` | every release |
| macOS arm64 | `lw-macos-arm64` | every release |
| Windows x86_64 | `lw-windows-x86_64.exe` | every release |
| Linux arm64 | `lw-linux-arm64` | 0.2.0-beta.5 |
| macOS x86_64 | `lw-macos-x86_64` | 0.2.0-beta.5 |

(If that release slips, the change that adds these platforms updates the
version here.)

Availability is **per release**: a platform's executable exists from the
release that first published it, and the table records, for each asset, the
release that first published it ("since"). The host carries this table
embedded. Everything in the host that reads a release's assets — authoring or
checking a pin (§16.24, provider #4), a global host's pinned fetch
(§16.22–16.23), self-update (§16.13) — considers only the assets **that
release** publishes: an older release is complete without the newer
platforms' assets, and a pin of it is not reported as missing them. A pin of a
release that does publish a platform but lacks that platform's hash is still
an error.

"Since" only selects the message: a host on a platform that the selected
release predates reports that plainly ("release `<version>` has no lw build
for `<os>-<arch>`") rather than as a hash or integrity failure. The run still
stops, and nothing is installed or run without the hash for its own asset,
taken from the signed `SHA256SUMS` or the pin.

A platform with no release executable at all stops with "no lw build for
`<os>-<arch>`" and the list of supported platforms — in the host (self-update,
pinned fetch) and in both launchers alike — never with a different platform's
asset. Windows arm64 is such a platform: no prebuilt runtime exists for it to
build a release executable from. It may later be served by the Windows x86_64
executable under the operating system's emulation, once that has been
verified to run there; that would be a fixed, declared mapping in this table,
never a fallback guess.

An implementation MAY offer a development facility that runs other code than
the embedded one (for the reference implementation: a development source
directory, `--dev` / `LOOMWORKS_LUA`). It is used only on an explicit caller
opt-in, is never selected by a release's own data, a repository or another
tool, and is not part of any contract with other tools. A release executable
without that opt-in runs its embedded code and nothing else.

### 16.12 Release integrity

A release executable MUST NOT run unless its content hash equals either a
hash pinned by its caller (a repository pin, §16.21, or a tool's own pin) or
the entry for that asset in the release's `SHA256SUMS`, whose detached
signature verifies with the trusted key carried by the running executable,
and which names that release's version-bearing descriptor asset
(`lw-<version>-descriptor.json`) so that another release's genuine list
cannot be replayed. Integrity MUST NOT depend on transport security. The
component that verifies is part of the executable that downloads, never of
the one downloaded.

The trusted key carried by the host is the **production release public key in
every build**, including a host built from a working tree: the committed
source embeds it (a public key is not secret), so a development build verifies
official releases exactly as a release build does and can author or update a
pin (§16.24) or self-update against them. A test suite that verifies
test-signed artifacts supplies its test key **explicitly** (a parameter, or a
host fused for the test with that key); no environment value, setting or
repository content can change the key a host trusts. The release build
asserts that the key it embeds is the committed production key, so the
source and the released hosts cannot drift. A signature that does not verify
is reported as such, naming the key the host trusts (a short fingerprint) and
whether that is the production key, and suggesting the likely causes (a
corrupt or non-official artifact; a mirror serving other files) — never only
"does not verify".

**Release cut.** A release is cut in two stages. The build stage builds every
asset of `vX` from a build commit C into an unpublished draft release (no tag,
C recorded as its target). Pushing an annotated tag `vX` on exactly C never
rebuilds: it publishes the draft (the one draft named `vX`; none or several
fail) only when `SHA256SUMS.sig` verifies with the committed release key,
every asset `SHA256SUMS` lists is present and matches it, every asset a
release must carry (an executable for each platform whose first release is
that release or an earlier one, §16.11) is listed, and the descriptor (§16.41) names `X` as a
release. Any failure, or no draft, publishes nothing. `lw` is released from
its own repository and depends on no client: a program that pins `lw` (the
editor plugin, [loomworks.nvim `spec/plugin.md` §19.16](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#1916-the-editor-as-a-client)
"Plugin pin") pins only a published release, so a release never waits for it.

### 16.13 Acquisition and activation

Acquiring a release — an initial install, a self-update, a pinned version —
is acquiring its release executable for this platform, verified (§16.12)
before it is made executable under its final name. Activation of an installed
executable MUST be atomic and MUST NOT disturb a running invocation; a failed
or partial acquisition leaves the previous executable intact. Executables the
host downloads, other than the installed one, live in a machine-local cache
addressed by content hash, never inside a repository, and are re-verified
before each run. Acquisition and activation are management
operations (§16.9): they are never performed as part of a build (§16.4), so
a read-only or CI invocation neither fetches nor replaces an executable. An
un-pinned acquisition resolves its target release through the active **update
channel** (§16.29).

### 16.14 Host/bundle compatibility

*Retired.* While loomworks still publishes a release bundle for hosts
released before self-contained executables (until a cutover announced in
the CHANGELOG), that bundle and its signed manifest keep their old meaning
for those hosts only; a self-contained executable ignores both. While the
transition lasts, a release's `SHA256SUMS` also keeps the bundle's entry,
because hosts released before self-contained executables bind the list to
the target release by that entry.

### 16.15 Host acquisition integrity

The host cannot verify itself — the component that checks a signature (§16.12)
is inside the host. A host binary's integrity is therefore established
out-of-band: it is obtained and checked against a hash published through a
trusted channel *before* its first execution, and only a matching binary is
run. Installation is that binary placing itself where it can be invoked; it is
not part of the release-integrity check of §16.12 and MUST NOT be assumed to
have verified the running binary. Once trusted this way, the host verifies every
release executable it acquires afterwards (§16.12–16.13).

Installation never silently replaces a **different** host already at the
install location. When the location holds a binary whose content differs from
the running one, installation first describes it — as far as that is knowable
without executing it: whether it is a development build or which release it
is, its size, and its modification time — and asks for confirmation. An
explicit assume-yes flag skips the question; a non-interactive invocation
without it refuses, with a non-zero status, and leaves the existing binary
untouched. A binary identical to the running one is reported as already
installed. A dry run reports the replacement without asking or changing
anything. A later replacement of an installed host (§16.32) is verified
by the already-trusted running host against the signed hash list below, before
the new binary is ever executed.

The published hash list is itself **signed** with the release key (§16.12), and
the acquisition procedure verifies that signature before trusting any hash in
it. This makes the trust anchor the long-lived public key rather than a
per-release digest, so the documented acquisition commands are stable across
releases — a procedure that must be edited for every release invites being
copied stale, or "repaired" by dropping the check. The verifying public key
MUST therefore reach the user through a channel that is not the release
artifacts themselves (e.g. embedded in the documentation).

This establishes provenance, not omnipotence: where the signing key is held by
the same platform that serves the artifacts, a compromise of that platform
defeats both. An acquisition procedure MAY additionally offer verification
anchored outside the project's own infrastructure (e.g. a public transparency
log), which is the stronger check where available.

### 16.16 Headless test runs

A headless **test** invocation resolves a profile and ensures it is configured
and built (§16.4) — **skipping the build of any unit whose native batch runner
rebuilds its own targets (§8.9.2), since that build would be redundant** —
unless the invocation skips the build (below) — then
runs each buildable unit's tests through the native batch runner
(`run_command_all`, §8.9.2) — not the editor's structured per-test path.
Configuration is still ensured for every unit: a self-rebuilding runner assumes
an already-configured build directory, not an unconfigured one. Each runner's process exit
status is authoritative; the invocation's exit status is success iff the build
succeeded and every runner reported success. A unit whose module exposes no
batch runner contributes no tests; a profile with no test runners at all is
reported as such, not a failure. Like a build (§16.4), a test run is read-only
toward configuration (§16.9).

**Runs that execute no test.** A run whose runners all succeed but execute
no test is not reported as a pass. A test case counts as **executed** when it
passed, failed or errored, not when it was skipped or disabled. Each step's
count of executed cases is taken from its results file:

- A batch step is counted from the results file its runner reports
  (`results_out`, module interface `run_command_all`), for example ctest's
  JUnit with CMake 3.21 or later, or meson's `testlog.junit.xml`. A runner
  that reports none, or a file that is missing, unreadable or older than the
  step after the step ends, leaves the count **unknown**. The step is then
  judged on its exit status alone, as above, with no warning (a missing
  file is not a failure for a batch step, since its exit status is
  authoritative). An unknown count is never taken as zero.
- An executable step that is judged on parsed results (§18.6) is counted from
  them. A missing results file it requested fails it, as in §18.6. A step
  judged on its exit status only has an unknown count.

A step that executed none reports `no tests ran` in its outcome line and its
summary line instead of `passed`. When no step failed and every step's count
is known and zero, the run **executed no test**:

- A **narrowed** run is one with forwarded arguments (`-- <args>`) or
  named test executables (`--target`). It is a failure: after the summary
  it prints `NO TESTS RAN: <profile> (<n> step[s])`, or
  `(<n> executable[s])` for named targets, and exits 1 with the error
  `no tests ran (the forwarded arguments matched no tests)`, or for named
  targets `no tests ran (the named executables ran no test case)`.
- Any other run prints the same `NO TESTS RAN: …` line, as a warning, in
  place of `TESTS OK`, and exits 0. An example is a ctest directory with no
  registered tests.

A plan with no test step at all is still reported as
`no tests to run for profile '<p>'`, with exit 0.

A headless test invocation MAY forward caller-supplied arguments to the native
batch runner (e.g. a parallelism knob), and MAY request machine-readable
(JUnit XML) results written to a caller-specified location — a single file per
invocation, or one file per unit (a label suffix distinguishing them) when a
profile runs several. The runner maps both to its native mechanism; a runner
that cannot emit JUnit reports that without failing the run.

With `-v` / `--verbose` (§16.4 *Verbose*) a test invocation prints, under each
test step's header, the runner or test program command line it runs and its
working directory, as well as the commands of its dependency build.

A headless test invocation MAY instead name one or more **test
executables** (build targets). Each named target is built (unless the build is skipped, below), then run directly —
not through the native batch runner — with its framework's machine-readable
results option (§8.9), writing the results file to the workspace's
`.lw/tmp/` (§16.40) and removing it once read, and its outcome is judged per §18.6 (exit status, parsed
failures, missing results, crash reports). A named target runs in its
**project directory**, the default working directory of a build target
(§8.7). A **per-invocation working-directory override** — the same option a
run takes for its override (§16.17, §8.7: `--cwd <dir>`, with
`--working-dir` as an alias) — runs every named target of the invocation in
that directory instead; it is absolute or workspace-root-relative and
variable-expanded in each target's launch context, so `${target_dir}` (§8.7)
names each target's own artifact directory. The override applies only to
named targets: on an invocation that names none it is a usage error, and on
a named target that runs on a device it is a usage error (exit 2), as for a run (the
device working directory comes from the `device` block, §18.9). "Runs on a
device" covers both a foreign build target (§18.1) and a module-declared
device launch target (§11.4); the check is made before anything is built or run. A named target that is **foreign**
(§18.1) runs on a device (§18.5–§18.6; device selection §18.3) and its results
file is pulled back; a host-runnable one runs locally. Caller-forwarded
arguments go to each named executable. A JUnit request writes the parsed
results (one file per executable when several run). Naming targets never runs
the batch runner, and a batch-runner invocation never executes a foreign
artifact on the host (§15 invariant 19): a profile whose kit is foreign and
names no targets reports that its registered tests cannot run on this host
(until the module can express them for a device, §18.6) instead of running them.

**Skipping the build.** A headless test invocation MAY skip its build
(`--no-build`) and run against what the profile's build directories already
hold. It then configures, builds and deploys nothing: neither the profile
build above nor a `launch` entry's deploy steps (as a run's `--no-build`
skips its dependency build and deploy, §16.17). It applies to every form
that runs steps — the full plan, the saved-only and discovered-only
selectors, and named targets. Everything else is unchanged: the plan, the
step order, the forwarded-argument and device-option checks, the JUnit
labels, and the exit status (success iff every step succeeded; there is no
build to fail). The plan report (below) never builds, so the option has no
effect there.

- **Self-rebuilding runners.** A batch step whose runner rebuilds its own
  targets (`run_command_all_rebuilds`, §8.9.2) is given the runner's
  no-rebuild option (`opts.no_rebuild`, e.g. `meson test --no-rebuild`). A
  runner confirms it in the command it returns; a module whose rebuilding
  runner has no such option does not confirm it and so cannot honour the
  request: its batch step is refused before any step runs, naming the
  unit. Such a runner is never left to rebuild silently.
- **What must already exist.** Before the first step executes, alongside
  the missing-entry check below, the invocation checks every unit it would
  run: each unit with a batch step or an executable step must be configured
  on this machine (§17.8); each named target, `target` entry and
  target-backed `launch` entry must have an artifact that exists. Each
  failing unit or program gets one line naming it (a project, an entry label
  with its occurrence index, or a `--target` name). A unit configured here
  whose build targets cannot be read (its build directory is missing or
  unreadable) is reported as such, not as unconfigured. The invocation then
  fails with exit 1 and runs no step; the error ends with the two ways
  forward: `lw build <profile>` first, or run without `--no-build`. An
  unconfigured unit is never configured or built implicitly. A command-type
  `launch` entry needs neither check.
- **Stale builds are noted, not refused.** Before the steps run, a unit
  whose recorded state shows its build output may not match the current
  configuration gets one note on standard error naming the project and the
  reason, and the run continues. A unit qualifies when its configuration
  changed since it was configured (§5.1), its project files changed, its
  build directory is missing, or its last build failed. Only recorded state
  is used: never a source scan or a build-tool up-to-date query.
- **Locks.** The build-directory locks are held across the checks and the
  test steps — named targets included, which without the option hold them
  only for their build — so a concurrent build cannot change what runs.

**Saved test targets.** A unit whose configuration has a non-empty saved list
(§1.3.4) runs those entries **as well as** its native batch runner. The
**plan** of a test invocation is an ordered list of steps:

- Units in the profile's project order. Within a unit, its **batch step**
  (the native runner, when the module has one) first, then one
  **executable step** per saved entry, in list order — a name listed twice
  gives two steps. A `target` entry runs on the named-target route above
  (built with the profile, run directly, judged per §18.6, on a device when
  foreign), in the entry's working directory (§1.3.4 "Working directory":
  its `working_dir`, else the project directory). A `launch` entry runs as
  below. When a step runs on a device, an entry's `working_dir` does not
  apply (§1.3.4) and the step's announcement notes that it was not used.
- The build covers the whole profile, as for named targets. A unit with an
  executable step in the plan is built even when its batch runner rebuilds
  its own targets (the skip above applies only to units with batch steps
  alone). When the build is skipped, nothing is built (below).
- Every step runs even when an earlier one failed. The invocation succeeds iff
  the build succeeded and every step succeeded. Each step announces itself
  before it runs (`<project>: <runner>` / `<project>: <name>`, followed by
  ` #<occurrence index>` — a space, then `#` — on every occurrence of a name
  that repeats in its list, the first included, e.g. `App: RenderTests #1`,
  `App: RenderTests #2`), and after the last step a summary prints one line
  per step with its outcome, labelled the same way. A failed step's line, both
  when it finishes and in the summary, gives its failure reasons, then its
  per-case counts when it has per-case results (passed always,
  skipped/disabled when non-zero), then `: ` and the failing test names in
  result order. At most 10 names are listed; any beyond that are replaced by
  `, and K more`.
- A saved executable that the batch runner also registers runs in both steps:
  the batch runner is opaque, so the plan does not de-duplicate it (the
  `--saved` / `--discovered` selectors below avoid it).

**Launch entries.** A `launch` entry runs its launch configuration through
the run chain of §16.17, without its terminal attachment: the profile build
(above) stands in for the run's dependency build, then — unless the build is
skipped — the launch's **deploy** steps run (§8.8.4) — a failed deploy fails the step without
running the program — then the program runs with the launch's resolved
environment, in the entry's `working_dir` when it has one, else the launch's
resolved working directory (§1.3.4 "Working directory", §8.7). A target-backed launch whose
artifact is **foreign** runs on a device exactly as a foreign run does
(§16.17, §18.5, with the launch's `device` block, §18.9) and is judged per
§18.6. A command-type launch is never probed (§18.1) and runs on the host,
also on a foreign profile. A launch whose run would be refused (§16.17,
§18.1) fails its step with that message.

**Results option.** This rule is about the executable steps of **saved
entries**. Such a step adds the framework's machine-readable results option
(§8.9) only when its program is a **build target's artifact** — a `target`
entry, or a target-backed `launch` entry — that the module's framework helper
identifies as a framework (e.g. gtest) test executable. Then the step is
judged on the parsed results as well (§18.6). Otherwise the step is judged on
its **exit status only**, and its summary line says it has no per-case
results; a JUnit request writes one test case for such a step, failed iff the
exit status is non-zero. An invocation that names targets (above) is
unchanged by this rule: each named target gets the results option when its
framework helper recognises it, as before.

**Missing entries fail before anything runs.** Every saved entry in the plan
is resolved after the build and **before the first step executes** (§1.3.4
"Resolution"). A missing entry fails the invocation (exit 1) without running
any step; the error names the entry (with its occurrence index when the name
repeats), its declaring level (`App/Tests`, or the project for the
project-wide list), the project's executables and launch configurations, and
the edit that removes it. Nothing is skipped silently.

**Per-entry and forwarded arguments.** An executable step's command line is
the program, its results option (when added, above), a `launch` entry's own
launch arguments (expanded as in §8.7), the entry's args (§1.3.4: expanded,
and from the working copy only, §17.6), then caller-forwarded arguments.
Forwarded arguments are accepted only when every step of the plan is of
**one kind** — all batch steps, or all executable steps. A mixed plan with
forwarded arguments is refused before the build (a runner's arguments and a
test program's differ), naming the saved-only and discovered-only selectors
and the named-target form. A profile with no saved lists therefore forwards
arguments to its batch runners exactly as before.

**JUnit with a mixed plan.** A JUnit request writes one file when the plan has
exactly one step; otherwise one file per step, the label suffix applying
across all steps (not per kind). A batch step keeps its unit label and an
executable step its entry name; when two steps would get the same label, the
executable step's label is qualified with its project, and then, when the
name repeats in its list, with its occurrence index (`<project>:<name>#<k>`,
no spaces).

**Foreign profiles.** The batch step of a unit whose kit is foreign is not
run (invariant 19). When that unit also has saved entries, its batch step
is dropped from the plan with a note on standard error naming the project and
platform, and its saved entries run as above (a build target's artifact on a
device). A foreign unit with **no** planned saved entries contributes no step;
it is never skipped silently — when the plan still holds other steps, a note
on standard error names the project and says its tests cannot run on this
host (with the platform). The rest of the note says why it has no executable
step: under the discovered-only selector, only that its discovered tests
cannot run here (its saved entries, if any, were not selected); when its
saved entries exist but are unsupported by its module (§1.3.4
Applicability), that they are unsupported; only when it truly has no saved
entries does the note say so and point at saving entries
(`lw test-target add`) to run its executables on a device.
When the plan would then hold no step at all — no saved lists, or
the discovered-only selector — the invocation is refused as above. Device
options are accepted when the plan has at least one executable step, and are
a usage error otherwise.

**Plan report.** A test invocation MAY instead **report its plan** without
configuring, building or running anything — a read-only operation (§16.9).
The selectors above shape the reported plan. Per unit it shows:

- the batch step: the runner, and — when the unit is configured here — the
  discovered test count, through the runner's read-only listing;
- each saved entry: its name, its occurrence index where the name repeats,
  its args and its `working_dir` as written and — where the variables
  resolve — expanded (marked *local only* where the shared layer's values
  would be stripped, §17.6), the
  list's source ("own", "inherited from `<configuration>`", "project-wide"),
  its **resolved kind** (`launch` or `target`; a name that is both is
  reported as `launch`, noting the same-named build target), and a
  resolution state — `ok` (program known), `not built`, `missing` (§1.3.4),
  or `unknown` (not a launch configuration and the unit is not configured
  here, so targets are unknown; the kind is then unknown too);
- for a foreign unit, that its batch step will be dropped.

It has a machine-readable form (§16.18 conventions), in which every entry
carries its name, occurrence index, kind (or null when unknown), args as
written, args expanded (or null), `working_dir` as written (or null when the
entry has none) and expanded (or null when it has none or a reference in it
is unresolved, e.g. `${target_dir}` before the unit is configured, §8.7),
source and state. A `launch` entry also carries `also_target`: true when an
executable build target of the same name exists in the unit as well — the
target the entry does **not** run, since the launch wins (§1.3.4
"Resolution"); the field is absent otherwise, including while targets are
unknown. An empty plan names the
edit that saves a test target (§16.38).

### 16.17 Headless launch (run)

A headless **run** invocation resolves a profile (§16.3) and a **launch
target**, then runs the editor's launch chain (§8.6, "Build flow"): build the
target and its dependencies (§16.4), execute **deploy** steps (§8), and launch.
The launch target is resolved **before** anything is built (see "Order"
below), so a run that has nothing to launch fails without building.
The launched process's exit status is the invocation's exit status. It runs
**attached to the invoking terminal** — inherited standard input/output/error,
and (on Windows) not hidden — so its output streams live, it can read input,
and a GUI window appears, exactly like launching the binary directly. The
build, clean, and test steps send their tool output to standard output and
error the same way (§16.7); a host able to attach them to the terminal streams
it live, so progress-aware tools (e.g. ninja) see a real terminal (unless the
live status line pipes them, §16.7), while a host
that can only capture emits the same output once the step exits. The run
differs in being the user's own program — interactive and (where applicable)
windowed. The run is read-only toward configuration (§16.9) and, like the
editor's non-debug launch, excludes debugger attachment and module device
targets (§11; both deferred). A run that cannot launch anything on a profile
that offers module device targets says so: its refusal (no such target, no
default target set) lists the profile's device targets (`<project>:<id>`) as
launchable from the editor only, and a named operand that is one of them is
refused as a module device target, not as an unknown name. A run naming no
target whose stored default target (set from the editor) is a module device
target is refused the same way, naming that default as launchable from the
editor only — known from the stored default alone, so before anything is
configured or built (*Order*, below). A build target whose artifact is
**foreign** (§18.1) is run on a device instead of the host: the chain becomes
build → deploy → stage → execute (§18.4–§18.5), the device is resolved per
§18.3 (a device option selects it for this invocation), forwarded arguments
reach the device program verbatim, output streams to the invoking terminal, and
the device program's exit status is the invocation's exit status (a lost status
is a transport failure with its own non-zero status and message). Standard
input is not forwarded. When no device runner serves the artifact's platform
the run is refused (§18.1) — never executed locally.

**Launch target selection.** The launch target is one of:

- the profile's **default target** (§8.6) when none is named;
- a **named target** — either a **build target** (its executable artifact,
  resolved via the module) or a **command launch configuration** (§8.7).

A configuration pins exactly one configuration per project, so a target
reference needs no configuration qualifier; it resolves within the profile.
Project qualification (`project:target`) disambiguates a bare name that is
present in more than one project. A bare name matching **both** a build target
and a command launch configuration is an error until qualified. Selection is
explicit throughout: with no named target and no default set, the invocation
errors — even when a single launchable target is in scope; the system never
guesses. The stored default is known without configuring (§8.6, "Default
target storage"), so this error comes before anything is configured or built
(*Order*, below), and it names both fixes: name a target
(`<profile> <target>`), or set the profile's default target (below).

**Order.** A run naming no target whose profile has no default target set is
refused first, before step 1: nothing is configured, built or deployed. Unless
the dependency build is skipped (a host option, below), a run proceeds in this
order:

1. **configure** the profile's projects that are not configured yet (§16.4) —
   configuring is what enumerates their build targets; nothing is built;
2. **resolve** the launch target against the configured tree, as above — the
   named target, else the default target. When none resolves (no such
   target, an ambiguous name) the run fails here, **before any build**, with
   the same message and hints;
3. **build** the resolved target and its dependencies only: its project's
   build restricted to that build target through the module's target
   selection (§16.4 `--target`), plus the whole build of each project it
   depends on (§8.6), directly or transitively, that is in the profile. A project whose module cannot
   build a single target builds whole; a command launch configuration
   names no build target, so its run builds the whole profile;
4. **deploy** and **launch**.

A build target is known once its project is configured, so a named target
resolves at step 2. A target added to the build files since its project was
last configured is not known yet: when a **named** target matches nothing in
an already-configured tree, the run re-runs the configure step of the
target's project once — the project the name is scoped to (`--project`,
`<project>:<name>`), else every project of the profile, less those step 1
just configured — the module's normal configure step, no wipe (not the full
reconfigure of `lw build --reconfigure`, §16.4), then resolves again; only
then does it fail, with the same message and the targets it knows. A run
naming no target is never reconfigured. This retry is `lw run`'s and the
daemon's `prepare_run` with the default `profile` build scope; an editor
launch's `target` build scope (API.md §9.3) runs no configure step and
resolves the target once. A name that configuring cannot turn into a
launchable build target — a project key of the profile, or the id of a module
device target the profile offers (bare, or `<project>:<id>` / `--project`
scoped) — is refused at step 2 without this re-run. A target a module only
reports after a build is not guessed: the run fails at step 2, naming the targets it does know
(§16.3).

A run the workspace daemon does not take prints its not-routed line only
once it gets past these refusals (daemon.md §19 "Routing", "When the line is
printed").

**Positional grammar.** Before any `--`, a run takes zero, one, or two
positional operands. What a single operand names depends on whether the
invocation is interactive (§16.3):

- **none** — the resolved profile's default target. In an interactive host the
  profile is resolved per §16.3 (the active profile, or the sole one). A
  non-interactive invocation never resolves a profile implicitly — not even
  the sole one (§16.3) — so it is an error that names both explicit forms,
  `<profile>` (its default target) and `<profile> <target>`.
- **one**, interactive: `<target>` — the named target on the resolved profile
  (§16.3). The operand is a target, never a profile selector; run a different
  profile's target with the two-operand form, or select that profile first
  (§16.9).
- **one**, non-interactive: `<profile>` — the named profile's default target.
  The profile matches as for a build (§16.3; a unique substring works). A
  profile with no default target is refused as for a bare run — before
  anything is configured or built (*Order*, above).
- **two** `<profile> <target>` — the named target on the named profile, in
  either mode.

Operand count and the interactivity of the invocation alone distinguish the
forms; a single operand is never matched against both profiles and targets.

**Argument forwarding.** Positional arguments after a `--` separator are
forwarded verbatim to the launched program (a command configuration's own
declared arguments precede them). The separator is required to pass arguments,
so the optional operands are never ambiguous with program arguments.

**Launch prefix.** A run MAY interpose a **prefix command** before the resolved launch command: the launched process becomes `<prefix tokens> <resolved command> <arguments>`, executed in the launch's resolved working directory and environment (§8.6) with the same terminal attachment as an unprefixed run (above). The prefix is a host-level wrapper the system does **not** interpret, so it serves any external launcher — a memory checker, tracer, profiler, timing tool, or an interactive debugger invoked on the program (e.g. `valgrind`, `gdb --args`). It is therefore distinct from debugger *attachment* orchestrated by the system (deferred, above): the system execs the wrapper unaware of its purpose. Running the wrapper **inside** the resolved working directory and environment is the point — a caller cannot reproduce it by wrapping the run invocation itself, which would wrap the resolver, not the program. A prefix is **multiple tokens** (e.g. `valgrind --leak-check=full`); it is supplied as an option, so it consumes neither the positional operands nor the forwarded arguments, and a host defines how the tokens are given (a tokenized string and/or a repeatable option). The launched process's exit status remains the invocation's exit status. A prefix on a **device target** or a **foreign** build target is an error — a local wrapper does not apply to on-device execution.

**Command inspection.** A run MAY resolve the launch **without executing it**, reporting the fully-resolved invocation instead: the command and its arguments (a command configuration's declared arguments and any forwarded arguments included), the working directory, and the environment overrides the launch contributes — not the inherited environment. This is a read-only report (§16.9), for inspection or for a caller that drives execution itself. A build target's command is known only once its artifact is (§16.18); an unresolved artifact is reported as unresolved, never guessed (§16.3). **Output streams.** The dependency build's output (and the runner's own status lines) goes to standard output, as for a plain build (§16.7) — except when standard output carries a machine-readable payload (the inspection report below, in either format), where it goes to standard error so the payload stays parseable. The launched program's output is its own and is never redirected. With `-v` / `--verbose` (§16.4 *Verbose*) a run prints the commands of its dependency build, its deploy steps and, for a foreign target, its device commands, on the same stream as the status lines. Because the working directory and environment are reported rather than applied, a caller that reconstructs the invocation is responsible for reproducing them — the prefix mechanism (above) is the faithful way to run under a wrapper. Whether the dependency build (§16.4) precedes the report or is skipped is a host option. A host MAY also offer a **dry run**: the same report, but the run never builds, deploys or executes anything — it implies skipping the dependency build. A build target whose artifact path is known but whose program does not exist yet (never built) is still reported, with a note on the diagnostic stream that it is not built; this is not a failure. A foreign target's report needs the built files for its staging manifest, so an unbuilt one is reported as unbuilt (§16.3). For a foreign target the report names the device-side invocation instead — device, staged program path, arguments, working directory, library directories and device environment — plus the staging manifest; nothing is staged or executed.

**Shared code paths.** Resolution, dependency build, deploy, and the launch
command/spec are the same seams the editor drives; the headless runner differs
only in executing the resolved spec directly rather than through the editor's
task runner (§16.1). Through the workspace daemon (§19.15, Run) the same seams
run in the daemon up to the resolved spec, and the invoking client executes
it, with the attachment, exit status and output rules above unchanged.

**Setting the default target** is a management operation (§16.9): it selects,
per profile, the default build target and writes it to the working copy
(§8.6, "Default target storage"). No target is ever named "default" — the
default is a property of the profile, not a reserved target name.

### 16.18 Headless introspection

A headless invocation MAY **query** read-only facts about a resolved profile
(§16.3) as deterministic, machine-readable output for scripting — most usefully
a project's **build directory**, so a CI job can locate build artifacts without
reconstructing the layout. A query performs no build and no management writes
(§16.9); the build directory it reports is the same deterministic path a build
would use, known once the profile pins a toolchain, so the query is valid before
any build has run. Introspection is scoped to a `(profile, project)` pair, since
a build directory is a per-project coordinate; the reported facts a caller MAY
request include the build directory, the pinned configuration, the last known
build state, the resolved toolchain, and the **resolved compiler cache** — the
launcher core resolved from the effective `cache` policy (§1.3.2), or that no
cache is in effect. The compiler-cache fact reports the resolved launcher name
and whether it is currently present; it never spawns the cache tool.

Introspection MAY also **list a resolved profile's launchable targets** — the
runnable things a launch (§16.17) can name: each project's **command launch
configurations** (§8.7) and its **build targets** (their executable artifacts).
Listing is read-only and performs no build. A command launch configuration is
always enumerable from configuration, but a build target is known only once its
project is **configured** (its artifacts are read from the build tree), so the
listing is complete only for the profile's configured projects and MAY be empty
or partial otherwise; the operation reports that the list is incomplete — and
which project must be configured to complete it — rather than guessing the
missing targets (§16.3). The listing marks the profile's **default target**
(§16.17) among the results. It also lists the profile's **module device
targets** (§11: each project's device targets for the configuration the
profile maps it to) as a separate group marked launchable from the editor only
— a run excludes them (§16.17); a machine-readable listing, where a host has
one, carries them with a kind that tells them apart. Because it neither builds
nor writes, the listing MAY
resolve the **active profile** as its default even in a non-interactive host,
unlike the operations that build or manage state (§16.3, §16.9).

Introspection MAY also present a **single-profile detailed view** — the human
overview (below) narrowed to one resolved profile and only the items it
references: its **configuration set** and that set's project→configuration
mappings, and for each project the set maps its configuration, resolved
toolchain and last known build state; the profile's **toolchains**; its
**resolved compiler cache** (the launcher in effect, or that caching is off /
unavailable / not enabled automatically for an MSVC-style compiler, §1.3.2 —
the latter pointing at the compiler-cache help topic, §16.31); and its
**launchable targets** with the default marked, incomplete when a project is not
yet configured, exactly as the target listing above. Its **diagnostics** are
scoped to the profile — those concerning the profile itself, its configuration
set, and the configurations and projects that set maps — rather than the whole
workspace's set. A profile that leaves a **blank** declared variable unfilled
(§1.3.1) surfaces here (and in the overview below) as a profile-scoped
build-blocking diagnostic naming the variable, and fails `--check`. The profile defaults to the **active profile** when none is
named, like the operations that resolve a default profile; naming a profile that
does not exist, or omitting one with no active profile, is an error that names
the problem. Being read-only, this view MAY resolve the active profile even in a
non-interactive host (§16.9).

The human status overview is likewise read-only — it runs no build and authors
no project or build-system files (§16.9), though it MAY refresh its own internal
advisory caches under `.lw/` (the suggestion cache of §16.31, whose passive
tier is computed lazily on first display). When no workspace resolves
here (§1.1) it points the user at how to start one, with each suggested command
on its own line, followed by a pointer to the command index (`lw help`); the
health report's lead (§16.31), which reuses the start-one hint, does not repeat
that pointer. When a workspace does resolve, the overview MAY present the
active profile's launchable targets, marking its default target and — when the
list is incomplete because a project is not yet configured — pointing the user
at how to configure it. When the invocation sits in a linked git worktree whose main
checkout holds a workspace, the hint offers to **pull** that config into the
current worktree (§16.25) as well as to initialise a fresh workspace here; when
the main checkout has no workspace — or the invocation is not in a linked
worktree — it offers only to initialise one. Detecting the parent worktree is a
best-effort, time-bounded hint: it never fails the report, and a slow or absent
git only adds a small bounded delay. A git that does not answer within the bound
is reported as having timed out (pointing at the git-required command that checks
with a longer bound), never as git being unavailable or as "not a linked worktree".

When the workspace's repository has linked worktrees, the overview lists them in
a short worktrees section: each worktree's path, branch (or detached/bare), the
main and current markers, and whether loomworks is initialised there, as the
worktree listing (§16.26) reports them, capped like the other sections with a
pointer to the full listing. With no linked worktrees the section is omitted.
When git is missing or times out the section is omitted; the overview does not
fail.

A workspace can resolve in a linked worktree from the committed published
snapshot alone, with no working copy and therefore no profiles (§16.25). When
the overview finds **no profiles** and the invocation sits in a linked git
worktree whose main checkout holds a **working copy**, the no-profiles hint
offers to **pull** (§16.25) before offering to create a profile. The test is the
working copy's presence only — the overview never reads, parses or verifies the
main checkout's files (pull does, §16.25, and reports "nothing to pull" when
there is nothing). The detection is the same best-effort, time-bounded one as
above and runs only in the no-profiles case, so a workspace with profiles never
runs it.

The overview ends with a **command footer**: one line naming the common
everyday commands (building, running, testing, cleaning, resetting, health,
pulling, creating a worktree, publishing), then the pointer to the full command
index and to per-command help. The footer is fixed text — it does not vary with
the workspace's state — and fits an 80-column terminal. It is what makes the
everyday commands discoverable without first reading help (§16.38).

When the workspace resolved only by continuing the upward root search past a
git submodule (§1.1) — the invocation sits inside a submodule of the
superproject that holds the workspace — the overview says so in one dim line
under its title, naming the superproject root and the submodule the
invocation came from, so an operation that acts on the superproject's build
is not a surprise. Every other operation resolves the same root silently.

The overview MAY also surface the workspace's **diagnostics** — the same set
the interactive host presents — as a top section shown only when non-empty,
with each per-item warning or error also shown inline under the profile,
configuration set, or project it concerns. A `--check` flag makes the
invocation report a non-zero exit status when any diagnostic is present (for
CI); without it the overview always exits successfully, since it neither builds
nor manages state (§16.9). `--check` never changes what is rendered — only the
exit status. When **no workspace** resolves, `--check` reports a non-zero exit
status too (a gate run outside a workspace is a misconfigured job), rendering
the same no-workspace page.

The overview and the single-profile view report the profile's **compiler cache**
alongside its toolchain: the resolved launcher, or that caching is off /
unavailable / not enabled automatically (`auto` on an MSVC-style compiler,
§1.3.2 — rendered `auto (off for MSVC-style)` with a pointer to the
compiler-cache help topic, §16.31), mirroring the editor's `Cache:` row
([loomworks.nvim `spec/plugin.md` Part II](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#part-ii-ui)). Cache **usage
statistics** (hit rate, size) are **off by default** — reading them spawns the
cache tool, a cost the read-only overview must not pay implicitly — and are shown
only under an explicit `--cache-stats` flag, which runs the tool's own stats
query for the profile's resolved launcher and folds the result into the report.
When no launcher is resolved, `--cache-stats` reports that there is nothing to
query rather than erroring; with **no active profile** (or an active profile
without a C/C++ project) it prints a one-line reason instead of nothing.

Each row of the overview's **profile list** carries the profile's **build
state** in parentheses after the profile name (`*1 Dev (built)`), so a user or
script can see that a build or clean took effect. The row has no separate
configuration-set column: a profile's name is always its configuration set's
name, followed by `:<tools>` when it has tools (§1.6 "Profile key format"), so
the set is already visible (the row only displays the name, never parses it).
The label is the interactive host's aggregate profile status (`spec/ui.md` §1.5
`{status_label}`) — the same vocabulary and the same aggregation over the
profile's configuration units, never a separate one: a single word when every
unit agrees (`built`, `configured`, `unconfigured`, `unknown`, `empty` for a
profile with no projects), otherwise the per-state counts (`1 built, 1
unconfigured`, `1 building`, `2/2 cleaning`), written verbatim (`(1 built, 1
unconfigured)`), aligned in one column after the names. On a terminal
where the overview is colored (stdout a tty, `NO_COLOR` unset) the
parenthesized state takes the color of the host's highlight for that label:
built green, configured (and mixed counts) blue, unconfigured and unknown dim,
running yellow, failed and cleaning red; elsewhere it is plain. The state is
the last persisted one (the build cache, §2), read fresh by each invocation; while the
workspace daemon runs a task (§19.6 "Running tasks"), the profiles and units
that task resolves to show it running (`building`, `configuring`, `cleaning`,
and `deleting` for a reset, §16.30),
exactly as the interactive host shows a task it observes in the daemon
([loomworks.nvim `spec/plugin.md` §19.16](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#1916-the-editor-as-a-client)). An operation another process runs **in-process** (no daemon) is not
visible to the overview; its result shows once it persists.

The overview shows the workspace runtime's `Runtime` line and, when the
workspace daemon is running tasks, one line per task (operation, profile,
origin, elapsed, percent) — §19.6. Asking the daemon is bounded, never
launches it, and never fails or changes the overview: a failed query is one
line.

After the `Trust` line, an `Old state` line names the files an earlier release
left in `.nvim/` that lw no longer uses (§16.44 *Leftovers*), when there are
any, and, while `.nvim/build/` is one of them and a profile is unconfigured,
that the first build of such a profile is a full rebuild; it is advisory and
never changes the exit status.

The overview also renders the **suggestions** count line ([loomworks.nvim `spec/plugin.md` Part II](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#part-ii-ui) §1.1) when
the suggestion framework has findings — a one-line advisory pointing at
`lw health` (§16.31). Suggestions are advisory: they never change the overview's
exit status and are independent of `--check`.

### 16.19 Convention migration

Recommended shapes for the workspace files change over time while older
shapes remain valid to read — the data model MUST keep resolving what it
resolved before. A management host (§16.9) therefore offers an explicit
**migration** operation that rewrites the workspace files from a still-valid
older shape into the current recommended one, changing form and never
meaning: a migrated workspace resolves to the same projects, configurations,
options and build types as before.

Migration is a set of named rules, each able to report what it would change
without changing it. The operation MUST:

- **Report before it writes.** Every rewrite is shown as its before and after,
  attributed to the rule that produced it. A non-interactive invocation
  requires explicit consent (§16.9 — it is a management write, never part of
  a build).
- **Refuse where it cannot preserve meaning.** A case a rule cannot rewrite
  without risking a change in behaviour is reported and left alone, never
  guessed at. Examples: a declared value with no equivalent to migrate onto,
  or a rewrite that would reorder an inheritance chain and so change which
  value wins.
- **Be idempotent.** Running it on an already-migrated workspace changes
  nothing and reports nothing pending.
- **Offer a check mode** that reports pending migrations and signals, through
  its exit status, whether any remain — so a project can keep its files from
  drifting back without granting write access.

Because the published snapshot is regenerated from the working copy (§2.4), a
migration that changes published items rewrites that snapshot wholesale rather
than patching it in place.

### 16.20 Module acquisition

Per §16.8 the set of modules available to a host is host-determined. A
**management host** (§16.9) MAY extend that set by acquiring additional module
implementations from a **curated index** — a listing, published through a
trusted channel, of the modules available for acquisition and, for each, where
to obtain it and the content hash of that artifact.

Acquisition is a management operation (§16.9), never part of a build: it is
performed only on direct invocation, and a read-only / CI build neither
triggers nor requires it.

The operation MUST:

- **Verify by pinned hash.** The acquired artifact is checked against the
  content hash the index records for it before any of it is installed; a
  mismatch aborts the acquisition and installs nothing. The trust anchor is the
  index, obtained through a trusted channel, and not the artifact host —
  mirroring §16.12/§16.15, where provenance is anchored to something other than
  the served artifact itself.
- **Enforce the interface-version gate at acquisition time.** A module package
  declares the plugin-interface version it implements (§8.0); the index records
  that version so an incompatible package is refused *before* download, with a
  message distinguishing "update the host" from "the module has no compatible
  release yet." This is the same strict-equality rule the host applies when
  loading a module (§8.0), applied earlier so the failure is not deferred to
  first build.
- **Install out-of-band of the release executable.** An acquired module is
  placed in a per-user module location that the host resolves in addition to
  its built-in modules but that is separate from the release executable
  (§16.11), so that acquiring, updating, or removing a module never touches the
  executable or its integrity (§16.12–16.13), and a host self-update never
  disturbs acquired modules. A module package contributes its module
  implementation and any providers it brings (SDK providers, progress parsers,
  and the like); all become resolvable to the host together, exactly as if the
  host had shipped them.
- **Support update and removal.** A module may be updated to the version the
  index currently records, or removed. A bulk update skips any module the index
  lists as incompatible with the running host, reporting it rather than failing
  the whole operation — one stale module does not block the rest.

Acquisition applies to the standalone host. In an editor host, modules arrive
through the editor's own plugin mechanism (§16.8); the index is informational
there.

### 16.21 Repo-local launcher and version pin

A repository MAY commit a **launcher and version pin** so that contributors and
CI run a fixed, verified host without a prior global install. Three files at the
repository root carry this: a POSIX launcher, a Windows launcher, and a **pin**.
A launcher caches the host binary it downloads under a cache directory inside
the repository that is ignored by version control, so nothing fetched is ever
committed. Everything the **host** caches for a pinned run — the release
executable a redirect runs (§16.23) — lives in the machine-local executable
cache (§16.13), never inside the repository (§16.22).

A repository MAY instead commit **the pin alone** (**pin-only**, §16.24). The pin
then takes effect only through a globally-installed host, whose redirect
(§16.23) runs the pinned release for workspace operations; contributors and CI
need a global install, but nothing executable is committed. The pin's content,
verification and escapes are the same in both forms.

The launchers are committed with fixed line endings and the POSIX launcher
with its executable bit: the POSIX launcher and the pin use LF, the Windows
launcher uses CRLF, recorded as the repository's own line-ending attributes so
every checkout on every platform gets them regardless of the user's line-ending
configuration (§16.24). Which launcher to use depends on the shell, not the
operating system: a POSIX shell — including the Unix-style shells on Windows
(Git Bash, MSYS2, Cygwin) — runs the POSIX launcher by relative path
(`./lw.sh`), which selects the Windows host binary there; the native Windows
command interpreters run the Windows launcher by explicit relative path
(`.\lw.cmd`), since a bare launcher name can resolve to a same-named file
elsewhere on the search path. Help and authoring output always show the
relative form.

The pin's content — a release version and content hashes, never a location —
is [formats.md](../formats.md) §9.

### 16.22 Launcher behavior and pinned context

A launcher selects the host-binary asset for the current operating system and
architecture, reads the pinned version and that asset's hash, and — unless the
binary is already cached — downloads it from the fixed origin for the pinned
version (§16.23), verifies its hash
against the pin, and executes it, forwarding all arguments unchanged. A platform
for which the pin names no binary is an error, never a fetch of another
platform's asset. A launcher reports that the pin has no hash for `<asset>`;
a host names the release that lacks the build (§16.11). Hash verification
against the pinned hash is **mandatory and unconditional**. Transport (TLS) verification of the download MAY be relaxed —
for an intercepting proxy — precisely because integrity does not rest on the
transport (§16.12) but on the independent, mandatory hash check; relaxing the
hash check is never permitted. A launcher MAY additionally run a stronger
provenance check when that tooling is present, and MUST degrade gracefully —
with a note, not a failure — when it is absent.

**Download behavior (both launchers, identically).** A download is **quiet
and bounded**:

- before fetching, the launcher prints exactly one line naming the pinned
  version, the asset, and the pin it read (e.g. `lw: fetching pinned lw 0.1.35
  (lw-linux-x86_64) for /home/me/repo/lw.pin...`), so a user can tell which pin and which
  launcher ran; the downloader's own progress display is suppressed (it renders
  as noise in CI logs and some consoles), while its error messages are kept.
  A run that finds the binary already cached and verified prints nothing of its
  own — the launcher adds no output to an ordinary run;
- a failed transfer is **retried**: at most three attempts, with an increasing
  delay between them (on the order of 1 s, then 2 s), each attempt starting
  from an empty file; a definitive client error (an HTTP 4xx other than 408 and
  429) MAY end the attempts early, matching the rule the host applies to its
  own acquisition downloads. The hash check applies to the final
  file exactly as before — a retry never relaxes it. A local-path mirror is a
  copy and is not retried;
- after all attempts fail, one line names the URL and that the attempts were
  exhausted, and the launcher exits non-zero with nothing left in the cache.

The host's own downloads (acquisition, self-update, the redirect, pin
management) already retry transient failures with backoff and
are unchanged; the health update check keeps its bounded, no-retry probe
(§16.31).

**Interrupts.** An interrupt (§16.6) while the host runs is the host's to
handle: it reaches the host, which cleans up and exits 130, and the launcher
then exits with the host's status — it adds no prompt, no output and no wait of
its own. In particular the Windows launcher MUST NOT leave the command
interpreter asking whether to terminate the batch job after a Ctrl-C or
Ctrl-Break (it clears the interpreter's pending interrupt once the host has
exited), so the console returns at once and a calling script sees status 130.

**Rewritten while it runs.** Pin management may rewrite the Windows launcher
while that launcher is running it (`.\lw.cmd bootstrap install` / `upgrade`).
The command interpreter reads a batch file's next line from disk, at its old
byte offset, only after the current line finishes, so the launcher MUST run the
host and exit with the host's status on **one** line (parsed whole before it
runs): nothing after the host's run is read from the file again. A launcher of
an earlier generation does not: it reads its next line from the **new** file,
at the offset just past its own run line. The template therefore begins with
a **landing zone**: its first line jumps to the real start, and the lines that
follow are labels made only of colons (ignored from any byte on), spanning
every byte offset at which a known earlier generation resumes, with a margin
of at least 1024 bytes past the largest, and ending in a line that exits with
the status the host returned. An earlier generation rewritten while it runs
thus lands in the zone and ends with the host's status, printing nothing; the
generation catalogue records each one's resume offset, and a template change
MUST keep the zone covering them all. Only unknown content (replaced under
`--force`) can still read anything else (§16.24 *Install* says what the report
adds). That line calls a batch label (`... & call :status & call exit /b ...`), and
cmd looks the label up in the file as it is on disk then, i.e. the rewritten
one: every `lw.cmd` template MUST therefore keep the `:status` label, or the
running launcher prints "The system cannot find the batch label specified"
and exits 1 after the host finishes.

The launcher's cache directory holds only artifacts it can re-fetch: the
cached host binaries (one per pinned version and asset) and a marker naming
the last one fetched. Older cached binaries are pruned only by an explicit pin
management `install` or `upgrade` (§16.24), never by the launcher itself.

In pinned context, a self-contained executable whose own release version
equals the pinned version runs its embedded code; one whose version differs
refuses with an error and never redirects again. A pin naming a release older
than the first self-contained release (from 0.1.32 on; an earlier one is
refused, below) is honored as before by that release's own executable (which
provisions its bundle); the redirecting host provisions nothing for it but the
executable.
The trust anchor is the **committed pin hash** checked against an artifact
fetched from the fixed origin (§16.23). A pinned run leaves the machine-global
installation (§16.13) untouched.

A pinned host MUST NOT execute or load anything it did not fetch and verify
itself: in particular it never trusts code found **inside the repository**
(such as an "already extracted" bundle or a binary under the repository's
cache directory) because it exists — a cloned repository can ship arbitrary
files there. That is why the executables the host downloads live outside the
repository (§16.13). The repository-local bundle location used by early
releases is never read. A redirect (§16.23) never targets a pinned release
whose host still reads that location (releases before 0.1.32): the
redirecting host refuses it, naming the pinned version and the command that
moves the pin to a supported release (§16.24), and it never deletes
repository content.

**Self-identification.** A launcher tells the host it runs which launcher it
is, in an environment value set only for that process (`LOOMWORKS_LAUNCHER`,
`lw.sh` or `lw.cmd`, beside the pinned-context marker; also on the
development override path), so the host spells the commands it prints in that
launcher's form (§16.24 "Invoked form"). The host removes the value from its own
environment once read, so nothing it starts inherits it. A launcher that does not
set it (an earlier generation) is still honoured, with the `./lw.sh` form.

**Host-internal values.** The pinned-context marker and the workspace root
of a forwarding environment (§16.23) are read once, at startup, by the host
they are forwarded to, which then removes them from its own environment, as
it does `LOOMWORKS_LAUNCHER`: nothing it starts inherits them, and the
environment a client sends with a request (§19) never carries them. A host
that starts a daemon or forwards again passes them explicitly. So an `lw`
that a build, run or test step runs starts outside the pinned context and
resolves its own workspace and pin.

**No install folder.** A host keeps no code outside its executable, so there
is nothing to install beside it: the executables it downloads live in the
machine-local executable cache (§16.13, §16.40), and `LOOMWORKS_INSTALL_DIR`
is not read. A program that runs its own lw (the editor plugin, [loomworks.nvim `spec/plugin.md` §19.16](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#1916-the-editor-as-a-client)) keeps
that executable where it chooses; what that lw downloads, the record of which
release's notes were last shown (§16.37), and the **shared runtime state** —
the trust store (§17), the daemons' runtime directory, sockets, identity and
logs (§19), device locks (§18), acquired modules (§16.20), host settings —
stay in the per-user data and configuration directories for every lw on the
machine, whoever runs it, so a plugin-run lw and a user's own lw see one
trust store, one executable cache and one workspace daemon.
*Transitional (§16.14):* a pinned release from before self-contained
executables provisions its own bundle, into the location that release chose
(honouring `LOOMWORKS_INSTALL_DIR` when that release knows it and the value
is in its environment); the redirecting host neither sets the value nor
prunes what that release writes outside the per-user data directory.

A launcher fetches and execs only the release executable, so it depends on
nothing beyond a system downloader and a hash tool.
The native Windows launcher invokes the operating system's own tools by their
absolute system location, never by a bare name resolved through the search path,
so a same-named tool from another toolset placed earlier on the path (as in a
Unix-style shell environment) cannot change its behavior.

### 16.23 Global pin-aware redirect

A globally-installed host, invoked for a **workspace operation** (build, run,
test, configure, clean, reset — every command the CLI routes to the workspace
daemon, §19.15 — and the `daemon` sub-commands that **start a workspace
daemon**: `daemon run`, in every form including the editor's `--stdio` one, and
`daemon restart`) inside a repository that carries a pin, MUST honor the
pin. It resolves the pinned version from the workspace root — the same root
discovery that locates the workspace files (§2). When the pinned version equals
the running host's own release version it runs the operation **in-process**: no
download and no redirect (the fast path). When they differ it MUST acquire and
verify the pinned release executable (§16.13) and **re-exec** it with the same
arguments, so the operation runs under exactly the pinned release. The one exception is the color options (§16.7
*Highlighting*): the host drops `--color=…` and `--no-color` from the arguments
it forwards to a pinned host that predates those options, and forwards them
unchanged otherwise. It never turns them into an environment variable. Where the re-exec is a child process rather
than a replacement of the process, it MUST behave as a replacement would: the
redirecting host shares its standard streams with the pinned host, waits for it
and exits with its status (128 + the signal number when a signal ended it). It
never acts on an interrupt (§16.6) itself — the pinned host handles it and
cleans up, and the redirecting host neither dies nor exits before the pinned
host has finished; an interrupt addressed to the redirecting host alone (a
POSIX signal sent to its process only) is forwarded to the pinned host.

The forwarding environment carries only the pinned-context marker (the pinned
version, which also stops any further redirect) and the workspace root; it
names no code location. The fast path compares the pin with the running
executable's embedded release version.

**A pin older than the command.** Some redirected commands are newer than
version pins: `reset` (first released in 0.1.27), `daemon run` and `daemon
restart` (0.1.43-beta.5) and the `--stdio` form of `daemon run`
(0.1.43-beta.15). A pin naming a release before the one that introduced the
command MUST NOT be redirected to for it — that host would only fail with an
unknown command. Instead the invoked host does not redirect and leaves the
workspace daemon to the pinned release (as for a command it runs itself,
below): a `daemon run` or `daemon restart` refuses with one line on standard
error naming the pinned version and the release that introduced the command,
and exits 1 without starting anything (the editor then works without a daemon,
[loomworks.nvim `spec/plugin.md` §19.16](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#1916-the-editor-as-a-client)); `reset` runs as the invoked host, without the workspace daemon, after
one such line.

**A pin older than the state layout.** Releases before 0.2.0-beta.7 keep
workspace state in `.nvim/` (§16.44) and never read `.lw/`. In a repository
whose pin names such a release, a command the invoked host would run itself
(a configuration or profile edit, `lw init`, `lw pull`, the recovery
commands `lw trust`, `lw nuke` and `lw unlock`, and likewise a read-only
command that loads the workspace, such as `lw status` or `lw health`) MUST
NOT load, migrate or create workspace state: before any state is read it
refuses with one line on standard error and exits 1 — "lw: this repo pins
lw `<version>`, which keeps its state in .nvim/; this lw keeps it in .lw/,
which the pinned lw does not read — to use the pinned lw run
`./lw.sh <command>` (`.\lw.cmd <command>` from cmd/PowerShell); to move the
pin run `lw bootstrap upgrade` (`--no-pin` runs this lw anyway)", the
commands spelled in the form that invoked the host (§16.24). Only the
launchers present at the pin root are named; with neither, the first way
out reads "to use the pinned lw `<version>` run this command with it".
Nothing is written, and `.nvim/` is not migrated: the pinned release keeps
working on it. Nor does the host write the workspace's runtime log or run
housekeeping on the workspace (§16.40) for such a command, and shell
completion offers no workspace candidates and prints nothing. `lw cleanup`
(§16.40) lists and removes only what lw left outside the workspace there,
with one line saying the workspace's files are left to the pinned lw. `lw worktree
add` (§16.27) creates the worktree but does not seed it: in place of the
pull it prints one line naming the pinned launcher's `pull` and
`lw bootstrap upgrade`, and succeeds. Host and management operations, which
load no workspace (above), run as usual, `lw bootstrap upgrade` included. The escapes below (no-pin flag,
environment override, development facility, an ignored pin) clear the pin and with it the
refusal; a pin of 0.2.0-beta.7 or later, and a pin naming the invoked host's
own version, are unaffected. `lw reset --state` (§16.30) runs under such a
pin too: it is the one command that deletes the pinned release's `.nvim/`
state, and only its derived caches (§16.44 *Deletion*). Before redirecting a
workspace operation to such
a release, a host that finds `<root>/.lw/user.json` (a working copy of a newer
lw, which the pinned release ignores) adds one line on standard error saying
so and naming `lw bootstrap upgrade` as the way to use it — unless the
outgrown-state line below applies, which replaces it.

**State the pinned release cannot read.** A pinned release can only say what
it knew when it was released: its refusal of a newer file names neither
`lw pin ignore` nor `lw reset --state`. So before redirecting a workspace
operation, the redirecting host checks the files the pinned release will
read — the working copy and the build cache, under the legacy names of
§16.44 for a release before 0.2.0-beta.7 and under `.lw/` otherwise. When a
file's `_meta.version` ([formats.md](../formats.md) §1.3) is newer than the
schema that release reads (the host carries each file's schema per release;
a pinned release newer than the host is not checked), it prints one line on
standard error and then redirects as usual (the pinned release then refuses
with its own message):

```
lw: .nvim/loomworks.cache.json was written by lw 0.1.49+dev (schema 9), newer than the pinned lw 0.1.43 reads (schema 8), so it will refuse it — to run this lw here: lw pin ignore; to move the pin: lw bootstrap upgrade; to discard the build cache (builds are kept): lw reset --state
```

**Moving to an older lw.** Moving between versions is normally forward; a
move back to an older lw is allowed and may lose data. An older lw rewrites
the working copy from what it knows and drops settings it does not
([three-file-model §2.7](three-file-model.md) "Same schema, newer writer"),
and its state may be incompatible. No backup or conversion is made; the host
warns, without asking for confirmation, when it moves the effective lw to an
older one: a pin switch landing on an older lw (§16.24), and a redirect to a
pinned release older than the

working copy's last writer (its `_meta.written_by`, so the warning stops once
the pinned release has saved it). One line on standard error:

```
lw: moving this checkout to the older lw 0.1.43 (from 0.2.0+dev): it may drop settings it does not know when it saves .lw/user.json, and may refuse state a newer lw wrote (lw reset --state discards the build cache)
```

For the working copy the line names no reset (§16.30 never deletes it). The

commands are spelled in the invoked form (§16.24). Nothing is read beyond
each file's `_meta`, and nothing is written. A launcher run (`./lw.sh`,
`.\lw.cmd`) execs the pinned release directly and prints only that release's
own message.

**One daemon per pinned workspace.** Whoever starts it — the editor, which
launches `lw daemon run` with the binary it selected ([loomworks.nvim `spec/plugin.md` §19.16](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#1916-the-editor-as-a-client)), a CLI command, a
`daemon restart` — the daemon of a pinned workspace is the pinned release. For
`daemon run` the workspace is the one its `--root` names (the daemon runs from
the per-user state directory, §19.10) — for a `daemon` command its `--root`
decides which pin applies even when a launcher passed the user's directory
(which may lie in another, nested pinned root) — and the redirect carries that
root across the exec; the redirecting host that stays alive as the pinned
daemon's parent is not itself a daemon, and the process scan (§19.6.1) never
lists it or kills it as one; its one-line notice goes to standard error, since a daemon's
standard output may be its protocol stream. A command the invoked host runs
itself in such a repository (a configuration edit, a profile selection) leaves
the workspace daemon to the pinned release: in daemon mode its ensure step
(§19.10) neither launches, stops nor retires one — the command runs without the
daemon, silently (a line in the runtime log) — so a global lw and the pinned
lw never replace each other's daemon in turn (§19.9). The daemon's control
sub-commands — `daemon status`, `list`, `stop`, `kill` — speak the frozen
control subset to a daemon of any version (§19.8) and run as the invoked host.

Redirection applies only to workspace operations. **Host and management
operations** — reporting the host version (also its descriptor, §16.41),
the release query (§16.42), self-update, install, and pin management (§16.24: the status page, `install`
and `upgrade`) — MUST NOT redirect; they always run as the invoked (global)
host, so that, for example, updating the pin is never carried out by the old
pinned version. Redirection MUST be guarded against recursion: once a host runs
as the pinned version it never redirects again (the pinned-context marker
carried across the exec, above).

The redirect has explicit **escapes**, all caller-owned: a *no-pin* flag runs
the invoked host with no redirect; an environment override naming a host binary
runs that binary and bypasses the pin entirely (the development / test-at-head
path); the development facility (§16.11) likewise bypasses; and an
**ignored pin** (below) is the no-pin flag made persistent for one checkout.
The first
redirect or acquisition of an invocation emits a one-line notice rather than
stalling silently.

**Ignored pin (`.lw/local`).** A user who works in a pinned repository with
another lw — a newer release, or a development or self-built one whose
version means nothing — can have lw ignore the pin **in that checkout only**:
`lw pin ignore` (§16.24) writes `<pin root>/.lw/local` holding `pin = ignore`
([formats.md](../formats.md) §11), and `lw pin follow` deletes it. The file
lies inside `.lw/`, so it is never committed (§16.44 *Self-ignore*); its
absence means **follow the pin**, so deleting `.lw/` restores following.
There is no machine-wide or per-user form and no environment value.

- **Who reads it.** A host reads it at the pin root before the redirect
  decision, together with the other escapes. An ignored pin makes every
  command run as the invoked host, exactly as the no-pin flag would: no
  redirect, no "pin older than the command" or "pin older than the state
  layout" refusal, and the ensure step manages the workspace daemon as in a
  repository without a pin (the foreign-pin rule above does not apply). A
  host in pinned context (the pinned-context marker, §16.22) never reads it:
  the launchers exec the pinned release, which runs itself. A release that
  predates the file ignores it and follows the pin. A file that does not
  parse, names an unknown value, or is not a regular file (`lstat`) means
  follow, with one warning line on standard error.
- **The editor runs the user's lw.** The editor launches the daemon through
  the `--stdio` relay form of `daemon run` (every variant, `--no-launch`
  included) from the binary it selected — possibly its own managed copy
  ([loomworks.nvim `spec/plugin.md` §19.16](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#1916-the-editor-as-a-client)) — while the shell runs the user's
  lw. So that both run one binary, a host invoked in the relay form with the
  pin ignored **forwards** to the `lw` on the search path instead of running
  itself; the editor reads nothing and needs no change for it:
  1. It looks for `lw` on the search path the way the editor does: absolute
     entries only, in order, never the current directory; on Windows the file
     `lw.exe` only.
  2. When there is none, it runs itself, and its `welcome` says so (§19.8
     `relay.pin`).
  3. When the one found is **this executable** — the same resolved path, the
     executable identity of §19.9, so a link or a differently cased name is
     the same file — it runs itself.
  4. Otherwise it runs that `lw` in its place under the child-process rules
     of the redirect above (shared streams, its exit status, interrupts left
     to it), with the same arguments preceded by the no-pin flag and the
     forwarding environment carrying only the workspace root (no
     pinned-context marker). The no-pin flag makes the target run itself
     whatever its release, one that predates `.lw/local` included, and stops
     any further forward: the chain is at most one hop. A target that cannot
     be started is an error naming it (exit 1); a target too old for the
     relay form fails as that release does, and the editor reports it.

  Only the relay form forwards; every other command runs as the invoked
  host. The `LOOMWORKS_LW` override (an escape, above) disables the forward,
  so a binary named through it runs as is.
- **Visibility.** `lw status` shows a `Pin` line under `Runtime` (§19.6),
  `lw health` reports it (§16.31 provider #4), `lw bootstrap` shows it on its
  pin line, and a relay tells its client (§19.8 `relay.pin`):
  `pin ignored: pinned 0.1.43, running /usr/local/bin/lw 0.2.0+dev`, with
  `(no lw on the search path)` added when a relay found none. The path and
  version are those of the lw that runs.
- **Switching** retires a daemon of the previous effective build (§16.24,
  §19.9 "Pin mode switch").
- **State.** While the pin is ignored, the running lw may write state the
  pinned release cannot read (a newer build-cache schema). That is never
  resolved automatically: following the pin again, the pinned release refuses
  the file with the remedies of
  [three-file-model §2.7](three-file-model.md) "Reading a newer file", and
  `lw reset --state` (§16.30) discards the derived caches when asked.

The rule is the same when a launcher runs the host (pinned context, §16.22):
`./lw.sh bootstrap …` (and the removed `./lw.sh update`'s pointer) are management
operations of the pinned host itself — dispatched before any redirect decision
(§16.24).

The following invariants are normative:

- **Fixed origin.** The download origin is fixed in the host, overridable only
  by a user-set environment value or host configuration, never by repository
  content. A specific version's default origin is chosen by the version alone:
  a version beginning `0.0.` or `0.1.` (pre-releases included) is fetched from
  samienne/loomworks.nvim, every other version from samienne/loomworks. A
  version is never retried at the other repository. A user override is one
  mirror for all versions. Releases in both repositories are signed with the
  same release key; the rule selects a location, never a trust anchor.
- **Version-and-hash pin, never a location.** A repository cannot redirect the
  fetch; it can only name a version and the hashes the fetched artifacts must
  match.
- **Mandatory hash match.** Verification of every fetched artifact against its
  pinned hash is unconditional — never waived, including when transport
  verification is relaxed for a proxy (§16.22). An artifact whose hash does not
  match the pin aborts the operation and is discarded.
- **Never execute repository scripts.** The global host MUST NOT execute a
  repository-provided launcher script. It resolves the pin **declaratively** and
  runs the official binary it fetched and verified itself; auto-running a
  repo-provided script would be an arbitrary-code-execution vector.
- **Nothing executed from the repository tree.** The release executable a
  redirect runs is the one the host fetched and verified into the machine-local
  executable cache (§16.13) — never a same-named file shipped inside the
  repository, whatever its hash.
- **Bounded residual risk.** A malicious pin can at worst force acquisition of an
  authentic but **older / downgraded** official release; it cannot introduce
  unofficial code, because every fetched artifact must match a hash the host
  obtained from the fixed origin. Provenance anchored outside the project's
  infrastructure (§16.15) applied at redirect time is possible future hardening.

### 16.24 Pin management: status, install, upgrade

Pin management is one host command, **bootstrap**, with a read-only default and
one writing sub-command:

| Invocation | What it does |
|---|---|
| `lw bootstrap [--json] [--check]` | **Status page**: reports the pin, the launchers and the repository metadata, then what the user can do. Writes nothing. |
| `lw bootstrap install [--version <x.y.z> \| --latest [--channel <name>]] [--pin-only] [--force]` | **Converge**: brings the repository from any start state to a correct pin (and, unless `--pin-only`, launchers) plus metadata. First install, repair and version bump are all this one command. |
| `lw bootstrap upgrade [--channel <name>] [--pin-only] [--force]` | Alias of `lw bootstrap install --latest …`. |

All of them are **management operations** (§16.9): they never redirect
(§16.23) and run as whichever host is invoked. They need nothing beyond the
invoked executable, and they work
outside a loomworks workspace and outside a version-controlled tree; only the
version-control checks and steps below need a git work tree. An unknown
sub-command, a positional operand, or an install-only flag (`--version`,
`--latest`, `--channel`, `--pin-only`, `--force`) given to the status page is a
**usage error** (exit 2) that writes nothing and names the intended form (e.g.
"`lw bootstrap` only reports; to pin a release run `lw bootstrap install
--version 0.1.36`"). `--version` together with `--latest` is likewise a usage
error.

**Pin mode: `lw pin`.** A second host command reports and switches whether
this checkout follows its pin (§16.23 "Ignored pin"):

| Invocation | What it does |
|---|---|
| `lw pin` | Reports the pin root, the pinned version, the mode (`follow` or `ignore`) and, ignored, the lw that runs (path and version). Writes nothing. |
| `lw pin ignore` | Writes `<pin root>/.lw/local` with `pin = ignore` (creating `.lw/` and its self-ignore file, §16.44), then applies the switch below. |
| `lw pin follow` | Deletes `<pin root>/.lw/local` (a regular file, `lstat`; anything else there is refused, naming it), then applies the switch. Without the file it reports "already following" and succeeds. |

`lw pin` is a management operation like `bootstrap`: it never redirects,
loads no workspace and needs no daemon. Without a pin, `lw pin ignore`
refuses ("no lw.pin here — nothing to ignore", exit 1) and writes nothing.
The file is written atomically (a temporary file in `.lw/` renamed over it).
**The switch:** when the effective build of a workspace operation changes —
the pinned release against the invoked lw, equal when the pin names the
invoked lw's own version — and a workspace daemon of the previous build runs,
`lw pin` retires it as §19.9 "Pin mode switch" specifies; otherwise it does
nothing more. A switch whose new effective lw is older than the previous one
(typically `lw pin follow` landing on an older pinned release) prints the
warning of §16.23 "Moving to an older lw"; it asks for no confirmation. Each invocation prints one line of what changed, e.g. `lw: pin
ignored here — this checkout now runs /usr/local/bin/lw 0.2.0+dev (pinned
0.1.43); lw pin follow undoes it`.

**Which directory.** Every form first looks for an existing pin by the upward
pin-root discovery of the redirect (§16.23), seeded from the launcher-passed
root or the current directory. When one is found, that **pin root** is the
directory reported and written. When none is found, the **target directory** is
the start directory itself (where `lw bootstrap` has always written). When the
target lies inside a git work tree but is not its top level, the status page
says so on its directory line ("not the repository root `<top>`"), and an
install that creates a pin there says so in its report, since a pin below the
top is only found from inside that subdirectory.

**Invoked form.** Every command lw prints for pin management — on the status
page, in a report, a remedy, a usage error or the removed-`update` pointer — is
spelled in the form that was invoked. A repo launcher **names itself** to the
host it runs (§16.22), so run through `lw.sh` the commands read `./lw.sh …` and
run through `lw.cmd` they read `.\lw.cmd …`; a pinned context whose launcher did
not name itself (a launcher written by an earlier release) prints the `./lw.sh`
form with `.\lw.cmd …` noted for cmd/PowerShell; otherwise the global form
(`lw bootstrap install`). The invoked host is the one whose launcher generation
a write produces (below), so a remedy is always a command that takes effect from
where the user stands.

**Checks: one source of truth.** The status page and the launcher provider of
`lw health` (§16.31 provider #4) evaluate **the same checks**, implemented once
and producing the same findings with the same wording and the same remedies;
they differ only in presentation (health prefixes each item `launcher:` and
lists it among its other suggestions; the status page groups them under its own
headings). The checks are those listed under provider #4 — pin parse and hash
coverage, launcher presence and generation, committed state, the POSIX
launcher's index mode, effective and committed line-ending attributes, committed
and checked-out line endings, the committed ignore rule, stale cached binaries —
scoped by the repository's **launcher mode** (below). **Committed** always means
the content of the last commit: a file that is untracked, staged but never
committed, or modified relative to it is not committed, and a rule counts only
when it is in the committed content of a tracked file of the repository.

**Launcher mode.** A pin root is in one of three modes, inferred from the files
(nothing records the mode):

- **launchers** — the pin with one or both launchers beside it: every check
  applies, and a missing launcher is actionable (a half-installed pair);
- **pin-only** — the pin with **neither** launcher: absent launchers are
  intended, not a finding. Only the checks that concern the pin apply — pin
  parse and hash coverage, the pin (and the attributes file) committed, the
  pin's `text eol=lf` attribute, its committed and checked-out line endings, and
  stale cached binaries (left over from launchers that were removed). The exec bit, the Windows launcher's
  rule and the launcher-cache ignore rule are not checked (nothing uses them);
- **none** — no pin found.

#### Status page (`lw bootstrap`)

A read-only report, ASCII (§16.7), in three parts.

1. **State.** One labelled line each: the directory (the pin root, or the target
   directory with "no lw.pin"); the pin (`lw.pin -> lw <version>` and its hash
   coverage, or "none", or why it cannot be read); the **release** line — the
   newest release on the resolved update channel (§16.29) compared with the
   pinned version (or, with no pin, the version an install would pin): "`<newest>`
   is available on the `<channel>` channel" when it is newer; "`<pinned>` is the
   newest on the `<channel>` channel" when they are equal; and, when the pin is
   **ahead** of the channel (typically a prerelease pinned while following
   stable), "pinned prerelease `<pinned>`; newest stable: `<newest>`" (or "pinned
   `<pinned>`; newest `<channel>`: `<newest>`" for a non-prerelease), followed by
   the newest unstable release when it is newer than the pin ("; newest
   unstable: `<u>`", with the command to take it) — never a claim that the pin is
   the channel's newest; the launcher mode and
   each launcher's generation state (current / written by lw `<releases>` / not
   a launcher lw wrote / missing); and — inside a git work tree with git
   available — the index mode, the committed and checked-out line endings, the
   effective attributes and the ignore rule, each only as far as the mode
   applies (the committed state names the files not committed yet). The release
   line is the only network operation (two probes when the pin is ahead: the
   channel's newest and the newest unstable): it uses the health
   update check's bounded, no-retry probe (§16.31 provider #2: 5 s connect,
   10 s total, never an executable download) and on failure reads "not checked -
   <reason>" (the first line of the failure, "offline" under `--offline`).
   When the channel publishes no release at all (stable before its first
   stable release: no `SHA256SUMS`, §16.29) that is an answer, not a failure:
   the line reads "no stable release yet - only pre-releases are published"
   and names the commands that select the unstable channel (the status page
   itself takes no `--channel`): `lw bootstrap upgrade --channel unstable` to
   pin the newest pre-release, or `lw settings set channel unstable` to follow
   pre-releases; under a release-url override it is the
   resolver's reason naming the override. Nothing is cached. A
   development-build host performs it too (to offer `--latest`).
2. **Findings.** The checks' items, actionable first (`*`), then informational
   (`-`), as in the health report (§16.31), each with its detail and, for an
   actionable one, its exact fix command. When there are none, one line affirms
   the healthy state (the same affirmation health prints).
3. **What you can do.** A short list of commands, each with a one-line reason,
   tailored to the state; the first line is the most useful action:
   - **no pin** → `lw bootstrap install` "pin this repo to lw `<host version>`
     and add lw.sh / lw.cmd" (a development-build host instead leads with
     `lw bootstrap install --latest` naming the newest release); then
     `--pin-only` "pin without launcher scripts (contributors and CI then need a
     global lw)"; `--version <x.y.z>` "pin a different release"; `lw help
     bootstrap`;
   - **pin-only** → `lw bootstrap install` "add lw.sh / lw.cmd so contributors
     and CI need no global lw"; a pin-scoped finding's fix is `lw bootstrap
     install --pin-only` (plain `install` would also add the launchers);
   - **a finding** → its exact fix command first (usually `lw bootstrap
     install`, which keeps the pin; `install --force` to restore a launcher that
     is not one lw wrote; the renormalize command for committed line endings);
   - **files not committed** → one `git add <files> && git commit` naming every
     file a finding says is not committed (lw never commits);
   - **a newer release** → `lw bootstrap upgrade` "move the pin to `<newest>`",
     plus, when the invoked host is older than `<newest>` and launchers are in
     use, "then run `… bootstrap install` once more to take `<newest>`'s
     launchers" (see *Upgrading through the launcher*);
   - **a pin from before 0.2.0-beta.7** (state still in `.nvim/`, §16.23) →
     `lw bootstrap upgrade` "moves this repo to lw 0.2 and its state to .lw/",
     even when the channel followed has nothing newer than the pin (then with
     `--channel unstable` while that channel has no 0.2 release); an upgrade
     action already offered to 0.2.0-beta.7 or later carries the same reason
     instead;
   - **healthy and current** → `lw bootstrap install --version <x.y.z>` "pin a
     different release" and `lw help bootstrap`.

   For **one release after this change** the block ends with the migration note
   "`lw bootstrap` only reports now; `lw bootstrap install` writes the files"
   whenever the mode is **none** (the user most likely expected the old writing
   behaviour).

**Exit status.** The status page exits **0** whatever it finds (like `lw status`
and `lw health`, §16.18/§16.31). With **`--check`** it exits **1** when there is
no pin or there is any **actionable** finding, else 0 — for a CI step that
guards the committed launcher files. What counts: a pin that cannot be read or
lacks a hash; a missing launcher (outside pin-only), a launcher generation with
a breaking defect, or a launcher that is **not one lw wrote** (local edits:
restore it with `install --force`, or keep the edits and do not guard with
`--check`); pin, launcher or metadata files **not committed** (untracked,
staged only, or modified); line-ending rules missing or not committed; wrong
committed or checked-out line endings; the POSIX launcher not executable in the
index; the launcher cache not ignored by a committed rule. What never counts:
informational findings (an older launcher generation with only cosmetic
differences, stale cached binaries), an available newer release, a pin ahead of
the channel, and a failed release check. `--check` never changes what is
printed. Usage errors exit 2.

**Machine-readable output.** `--json` prints one document instead of the page,
following the health document's conventions (§16.33: sorted object keys at every
depth, arrays in their defined order, versioned by `schema`, the same exit rules
as the text form): `{ schema, root, repo_top?, mode, invoked, launcher?, pin?,
launchers, update?, findings[], actions[], summary }` — `mode` is `launchers` |
`pin-only` | `none`; `invoked` is `launcher` | `global`, and `launcher` names it
(`lw.sh` | `lw.cmd`) when it named itself; `pin` is `{ version, file,
missing_hashes[] }` (absent with no pin; `{ file, error }` when unreadable);
`launchers` maps `lw.sh` and `lw.cmd` to `{ present, generation, releases? }`
with `generation` `current` | `known` | `unknown` | `absent`; `update` is the
health `update` shape `{ status, channel, current, newest?, detail? }` (`current`
being the pinned version, or the one an install would pin) with `status`
`available` | `current` | `ahead` (the pin is newer than the channel's newest) |
`unknown`, plus `newest_unstable` when the pin is ahead and the unstable channel
was probed, and `reason` `no-release` when `unknown` because the channel
publishes no release; each finding is the
health suggestion shape `{ kind, title, detail?, remedy? }` without the
`launcher:` prefix; each action is `{ command, why }` in displayed order; and
`summary` is `{ actionable }`.

#### Install (`lw bootstrap install`)

One **idempotent converge** operation. From any start state — nothing, a pin
only, stale or hand-edited launchers, broken or missing metadata, a pin with a
missing hash — it brings the repository to the correct state, and a second run
changes nothing.

**Version selection:**

- **`--version <x.y.z>`** pins that release;
- **`--latest`** pins the newest release on the resolved update channel — the
  same resolution as the status page's release line (§16.29: `--channel` for
  this run > the environment > the `channel` setting > stable; a release-URL
  override supersedes the channel). It **never moves the pin backwards**: when
  the pin is already newer than the channel's newest (a pre-release pinned while
  following stable), the pin is kept and the report says so and names
  `--version` for an intentional downgrade. The report always starts by naming
  what it resolved ("newest unstable release: `<version>`"), so a run that
  changes nothing still says what the channel offers;
- **neither, with a pin** → the **pinned version** is kept. Plain `install` in a
  pinned repository therefore only repairs; it never bumps, whatever host runs
  it. `--version` / `--latest` are the only ways to move a pin;
- **neither, no pin** → the running host's release version; a development build
  has none and refuses, naming `--version <x.y.z>` and `--latest`.

The selected release's per-artifact hashes come from its **signed** hash list
(§16.15). The pin carries a hash for every host asset **that release**
publishes (§16.11 "Supported platforms"), and requires no other: pinning an
older release never fails for want of a platform added after it. The list's
signature is verified before any hash is trusted, so the pin's committed
hashes are anchored to the release key at authoring time; fetching it
also validates that the release is fetchable **before** anything is written, so
a bad version fails cleanly with the repository untouched. A pinned run
(§16.22–16.23) then trusts the committed pin hash directly, since the pin has itself
reached the runner through the repository. The version a network lookup names
(`--latest`) only selects which signed hash list is fetched: it passes the
safe-version rule before use and is never trusted for integrity.

**Writes**, in order: the pin (rewritten whenever its content or line endings
differ from what the release gives — it is never "kept"); the two launchers
(below), unless `--pin-only`; the repository metadata (below); the prune of the
launcher cache (below).

**`--pin-only`.** Writes or refreshes only the pin and the metadata that
concerns it — the pin's `text eol=lf` attribute — and prunes the launcher cache.
It writes no launcher, adds no ignore rule, and stages nothing (the exec bit
concerns the POSIX launcher only). Launchers **already present** are left
exactly as they are — neither deleted nor refreshed — and the report says so in
one line ("kept lw.sh, lw.cmd as they are (--pin-only); `lw bootstrap install`
refreshes them"); pin management never deletes a launcher. Existing launchers
keep working across a pin bump, since they read the version and hashes from the
pin (a launcher generation with a known breaking defect is still reported by the
checks, which apply in full because the mode is then **launchers**). A later
plain `lw bootstrap install` adds or refreshes the launchers and their metadata,
keeping the pin.

**How a pin-only repository runs.** Without committed launchers, the pin takes
effect through a globally-installed host's redirect (§16.23): a global `lw`
running a workspace operation (build, run, test, configure, clean) in the
repository fetches, verifies and runs exactly the pinned release, or runs in
process when it already is that release. Users therefore need a global `lw`
(`lw help install`) — CI included, which must install one before its first `lw`
step; nothing else about the pin changes (the same hashes, the same
verification, the same `--no-pin` / override escapes). The pin does not govern
the **editor plugin**, which runs the plugin version installed in the editor;
editor delegation to a pinned release is not part of this contract. Pin-only
suits repositories whose contributors already have `lw` installed and that do not
want scripts in their root; launchers remain the choice for zero-install CI.

**Launcher generations and user edits.** The host knows the exact content of
every launcher it or an earlier release has written (a catalogue of launcher
**generations**, compared after normalizing line endings, each noting the
defects it is known to have). Before overwriting a launcher, install classifies
the file on disk: identical to what it would write → left alone and not reported
as refreshed; a known earlier generation → replaced; **not a known generation**
(edited by hand, or written by a newer host) → **not** overwritten: install
completes the rest of its work, reports the launcher as kept, and names
`--force`, which replaces it. A missing launcher (outside `--pin-only`) is
written.

A defect may apply only to some pins: every launcher generation before the
version-dependent origin fetches every version from samienne/loomworks.nvim,
which breaks only a pin of 0.2 or later. For a pin below 0.2 that defect is not
reported, and a generation with no other defect yields no finding.

A launcher generation that does not select a platform's asset breaks that
platform. When a release adds a platform (§16.11), every earlier generation is
recorded with that defect as **breaking** ("does not select the lw build for
`<os>-<arch>`; that platform stops with 'no lw build'"), regardless of the
platform the check runs on: a committed launcher serves every contributor's
and CI's machine, so the finding is reported everywhere, prompting `lw
bootstrap upgrade`.

**Repository metadata.** Install, on every run, makes sure the repository will
carry the files correctly, each step idempotent and append-only toward files the
user also edits. With `--pin-only` only the pin's attribute rule applies (above).

- **Ignore rule.** The launcher cache directory (`.lw/cache/`, or
  `.nvim/cache/` for launchers of an earlier generation or a pin below 0.2.0,
  §16.44) must be ignored **by the repository's own ignore rules**; for
  `.lw/cache/` the self-ignore file `.lw/.gitignore` counts as such a rule and
  nothing is appended (§16.44). When version control can answer which rule
  ignores a path, a rule in a committed ignore file of the repository that
  already covers the cache directory (for example one ignoring the whole
  workspace-state directory) satisfies this and nothing is appended; a match
  that comes only from the user's personal or repository-local, uncommitted
  exclude rules does **not** count, since teammates and CI do not have them, and
  neither does a matching line of the repository's own ignore file that is not
  in its committed content (untracked, staged only, or modified) — that one is
  reported as not committed, and nothing is appended either, since the rule is
  already there and committing it is what is missing. Otherwise — or when
  version control is unavailable and no line of the root ignore file names the
  cache directory or an ancestor of it — the cache directory is appended to the
  root ignore file, creating it if absent. Existing content is never rewritten
  or reordered.
- **Line-ending attributes.** The root attributes file must give the POSIX
  launcher and the pin `text eol=lf` and the Windows launcher `text eol=crlf`
  (§16.21). The check uses the **effective** attributes when version control can
  report them (so an equivalent rule already present, e.g. a pattern covering
  the files, suffices), else the presence of the exact lines. Only the missing
  rules are added: when the file already names some of the launcher files, the
  missing rule lines go right after the last of those lines, with no comment
  header of their own (the repository's own comment already introduces them);
  otherwise they are appended at the end under one header comment, creating the
  file if absent. Later lines of a file take precedence over earlier ones, so a
  rule added there wins over an earlier contrary line; existing content is never
  rewritten. A contrary rule the operation cannot override from there (a
  repository-local, uncommitted attributes file) is reported, not edited.
- **Line endings of the files it edits.** Every line added to the ignore or
  attributes file uses that file's existing line ending (CR LF when it already
  has CR LF lines, else LF), so an edit never leaves a file with mixed endings;
  a file being created uses what version control would check it out with (CR LF
  under an automatic CR LF conversion setting, else LF).
- **Executable bit.** Inside a version-controlled working tree, the POSIX
  launcher must be recorded as executable (mode `100755`). On a platform or
  checkout that does not track the bit through the file system (Windows), the
  bit exists only in the index, so: an untracked launcher is added to the index
  with the executable mode, and a tracked one recorded without it has its index
  mode set. This is the **only** staging install performs, and it is reported;
  the pin, the Windows launcher and the attribute/ignore files are left for the
  user to stage and commit. Outside version control, and on file systems that
  carry the bit, the file mode is set directly.

**Reporting.** Install reports what it changed and nothing else:

- a run that changes nothing reports `lw.pin already at <version> - no
  changes`; an unchanged pin in a run that changed something else reads
  `lw.pin kept at <version>` — the same words whichever host runs it;
- a moved pin reports `lw.pin: <old> -> <new>`, a first pin `wrote lw.pin:
  version <version>`; a pin moved to a **newer** release that carries release
  notes (§16.37) adds one line naming the command, in the invoked form, that
  shows what changed across the move (`what's new: ./lw.sh release-notes
  --since <old>`) — a pointer, not the notes: the host has not acquired the new
  release's executable, and pin management never fetches more than it needs;
- the pin line always states that the release's signed hash list was verified,
  as one flat clause (`; hashes from the signed SHA256SUMS, signature
  verified`); report lines never nest parentheses;
- each launcher is reported as written when it was absent, as refreshed only
  when its content changed, naming the generation it replaced the same way
  everywhere (`replaced the launcher written by lw <releases>`, the release
  range being that file's own), and as kept (naming `--force`) when it was not a
  known generation; `--pin-only` with launchers present reports the one
  "kept … as they are" line above;
- each metadata step reports only an action it took (rule appended, executable
  bit staged) or a problem it could not fix;
- each pruned binary is named with its version, file name and size
  (`removed old pinned lw 0.1.36 (lw-0.1.36-lw-windows-x86_64.exe, 5.5 MB) from
  .lw/cache`);
- a run that **created** the pin or a launcher closes with how to run the
  launchers (`./lw.sh <cmd>`, `.\lw.cmd <cmd>`) — or, for `--pin-only`, that a
  global `lw` honours the pin — and how to check it later (the status page);
- a run that wrote or changed files ends with the commit hint naming exactly
  those files (`Commit them: git add lw.pin .gitattributes && git commit`);
  install never commits;
- when the host was invoked through `lw.cmd` and replaced it with unknown
  content under `--force` (a known earlier generation resumes in the landing
  zone, §16.22 *Rewritten while it runs*), the report's **last** line is `note: lw.cmd is replaced while it runs;
  cmd may print an error after this - the files are correct`: the interpreter
  running the old launcher may print an error (and a non-zero status) after
  the host exits, which this precedes.

**Exit status.** 0 when the repository reached the target state (a launcher kept
for lack of `--force` still counts: everything else converged and the report
says what to do); 1 when the release cannot be resolved, fetched or verified, or
a write fails; 2 for a usage error.

**Pruning the launcher cache.** After a successful run (including a run that
changed nothing, so a binary that was in use by the previous run is collected
later), install removes cached host binaries of **other** versions from the
launcher cache directory of that repository. Deletion is confined as follows:
the directory is exactly `<pin root>/<cache dir>`, resolved and checked to lie
under the pin root with a separator-bounded prefix comparison; only **regular
files directly in it** (never a directory, never a symbolic link or junction,
never recursion) whose name is exactly a cached-binary name — the cache's
prefix, a version that passes the safe-version rule (§16.23), and a known
host-binary asset name — are candidates; the binary for the pin's version is
never a candidate, nor is the running executable or the executable of a live
workspace daemon (§16.40). A failure to remove one (e.g. a binary
still executing on Windows) is skipped silently and retried by the next run;
pruning never fails the operation. This prune is part of the explicit install
request and touches only that repository's launcher cache: legacy
repository-local bundle directories (§16.22) and the machine-local executable
cache (§16.13), which other repositories share, are not pruned by install.

**Pruning of cached executables.** Release executables in the machine-local
cache (§16.13) are pruned only
on explicit request, past an age threshold since last use (every run through
the cache marks it used; a running daemon marks its own executable at least
daily), and never when it is the current pin's, the running executable, or the
executable of a live workspace daemon (§16.40). Leftover code
directories of releases before self-contained executables are reported by
health (§16.31) and removed only by an explicit legacy cleanup
(`lw cleanup --legacy`, §16.40).

**Upgrading through the launcher.** Pin management is a host command, so it runs
on whichever host is invoked. Run through the repository's launcher
(`./lw.sh bootstrap upgrade`) it runs as the **currently pinned** release — the
path that needs no global install, and the one that works when the global host
is a development build. That host moves the pin but can only write **its own**
launcher generation — a known limitation that is kept: a host cannot know the
templates of a release newer than itself. When the target release is newer than
the host running the operation and launchers are in use, the report says the
launchers were written by `<running version>` and that running `./lw.sh
bootstrap install` once more (now executing the new release, and keeping the
pin) refreshes them — a run that is otherwise a no-op. From a host below 0.1.51
to a target of 0.2 or later one more run is not enough (the launchers it wrote
still run an older generation's path, and a host below 0.1.51 cannot fetch a
0.2 release by `--version`): the user runs `… bootstrap upgrade` **again**. Such
a host runs its own 0.1.x code, so its report still suggests a single `…
bootstrap install`; the README's upgrade steps say to run upgrade a second
time. A global host of 0.2 or
later does the whole move in one run. A global host (release or
development build, §16.12) can equally install or upgrade the pin directly,
writing its own generation.

#### Removed `lw update`

`lw update` was the pin-bump command before `lw bootstrap`'s sub-commands; it
was kept from 0.1.37 through 0.1.42 as a deprecated alias of `lw bootstrap
install --latest` and is now **removed**. It is an unknown command, with one
difference from any other unknown command: the host answers it itself — before
any redirect, without a workspace, and also when it
carries `--help` / `-h` — with one line on standard error naming both commands
it is likely to have meant, then exits 2 (a usage error) having changed
nothing:

```
lw: unknown command 'update' - to move lw.pin to the newest release run `lw bootstrap upgrade`; to update lw itself run `lw self-update`
```

The `bootstrap upgrade` command is in the invoked form (`./lw.sh bootstrap
upgrade` through `lw.sh`); `lw self-update` is always the global form. The
nvim-hosted fallback CLI answers the same way. It is not offered by shell
completion and has no help topic. A host older than this change still runs its
own deprecated alias.

**Plain `lw bootstrap` changes meaning.** Before this change `lw bootstrap`
wrote the pin and launchers; now it is the read-only status page. A user who
expects the old behaviour sees the state (no pin) and a "What you can do" block
led by `lw bootstrap install`, plus the one-release migration note above; a
script passing the old flags (`lw bootstrap --version X`, `--force`) gets the
usage error (exit 2) naming `lw bootstrap install`, so it fails loudly instead
of silently writing nothing. Both changes are called out in the release notes
and in the README's launcher section.

### 16.25 Working-copy pull across checkouts

The working copy (§2.2) is machine-local and version-control-ignored, so a fresh
checkout — most commonly a linked git worktree — starts with no working copy and
therefore no profiles, configuration sets, or projects to build. A **management
operation** (§16.9) MAY **pull** another checkout's working config into the
current one, so a new checkout inherits a ready-to-build configuration without
re-authoring it.

Pull is a management write (§16.9): it authors the current working copy only,
never the published snapshot (§2.4) and never any build or cache state (§2.3).
It is never part of a build. It reads the source's working copy only when that
file carries a valid machine signature, and merges only into a target working
copy that is valid or absent; the result is signed (§17.5) — a pull never turns
an untrusted file into a signed one.

**Source resolution.** The source is another checkout directory. Absent an
explicit source, the operation resolves the **main worktree** of the current git
worktree — the same read-only, time-bounded detection the status hint uses
(§16.18). Resolution is explicit and never guessed (§16.3): if no source is
given and the current directory is not a linked worktree, the operation errors
and asks for an explicit source; a source that resolves to the current checkout
itself is refused; and a source that holds no working copy is reported as having
nothing to pull.

**What is pulled.** The source's shared configuration items: its projects (with
their configurations, launch configurations, deploy steps, and variables), its
configuration sets, its profiles, its declared toolchains (§10.1), its per-profile
default targets, and its workspace-level integration settings (debugger-adapter
and language-server option maps). When the source's working config is internally
consistent, every cross-reference a pulled item makes (a configuration set to its
projects and configurations, a profile to its set) resolves against the pulled
result. Pull propagates configuration but does not itself validate references — a
source that already contains a dangling reference produces one in the target too.

**What is excluded.** Three pieces of working-copy state are **per-checkout** and
never pulled — the target keeps its own: the **active-profile selection** (§4.2),
the **workspace name** (each checkout keeps its own identity — pulling it would
silently alias one checkout as another), and any **per-machine device selection**
(§12), which is the same category of local choice as the active profile. Build and
cache state (§2.3) is not part of the working copy and so is never involved.

**Merge semantics.** The pull is a **non-destructive, item-level union in which
the source wins on collision**: an item present only in the current checkout is
preserved; an item present in both is replaced by the source's version; an item
present only in the source is added. This is deliberately the opposite winner
from the published-snapshot fold (§2.4), where the working copy wins so external
changes never clobber local edits — here the caller is explicitly asking for the
source's configuration. The workspace-level integration settings are the one
exception to whole-item replacement: they are **unioned key by key** (source wins
per key), so pulling one debugger adapter or one language-server option keeps the
target's sibling entries rather than dropping them. When the current checkout has
no working copy at all, the pull creates one from the source's config in full.

Pull writes the working copy through the same atomic, non-clobbering path as any
other management write (§2.3), and reports what it added, updated, and kept. It
MAY offer a **preview** mode that reports the same plan without writing.

### 16.26 Worktree listing

Because a working copy is machine-local and per-checkout (§2.2, §16.25),
configuration commonly lives in one checkout while a sibling git worktree has
none. A host MAY **list the worktrees** of the current git repository so the
user can see, before pulling (§16.25), which checkouts already hold a workspace.
The listing is read-only: it inspects no build or cache state and authors
nothing.

For each worktree the listing reports its path, its checked-out branch (or that
it is a detached HEAD or a bare entry), which entry is the repository's **main
worktree** and which is the **current** one, and whether loomworks is
**initialised** there — the same presence test used elsewhere: a workspace is
present when the published snapshot (§2.4) or the working copy (§2.2) exists at
that checkout. The set of worktrees and their order come from the same
read-only, time-bounded git detection the status hint and pull use (§16.18,
§16.25); the main worktree is the first entry.

Unlike the status hint — which treats git as a best-effort convenience and
degrades silently when it is absent (§16.18) — worktree listing is **inherently
git-based** and therefore reports an explicit error, with a non-zero status,
when git is unavailable or the current directory is not within a git repository,
rather than producing an empty or misleading list (§16.3). A request for a
sub-operation the host does not recognise is likewise an explicit error, not a
silent fall-through to the listing.

### 16.27 Worktree creation

Because a fresh checkout starts with no working copy (§16.25), the two steps a
user takes to begin work in a sibling worktree — create the git worktree, then
pull the existing configuration into it — are a single common motion. A host MAY
offer a **worktree-creation operation** that performs both: it creates a git
worktree for a named branch and then, by default, pulls the main checkout's
working config (§16.25) into the new worktree so it is immediately buildable.

**Placement.** The new worktree is created under the repository's **main
worktree** — the same first-entry detection listing and pull use (§16.26,
§16.25) — so the operation works when invoked from any worktree and the result
always registers under the main repository. The branch identifier is reflected
into the worktree's location in full, so a hierarchically-named branch produces
a correspondingly nested directory rather than a flattened one.

**Branch handling.** When the named branch does not yet exist it is created —
from an explicit start point if given, otherwise from the main worktree's
current commit — and the created branch carries the full name as given, never a
truncated or last-segment form. When the branch already exists it is checked out
into the new worktree; a branch already checked out in another worktree is a git
constraint the operation surfaces as an explicit error (§16.3) rather than
working around.

**Git-required and non-destructive.** Like listing (§16.26) the operation is
inherently git-based: an absent git or a non-repository directory is an explicit
error with a non-zero status. It is a mutation but never a deletion (§2.3, §16.9)
— it creates a worktree and authors the new checkout's working copy, and it MUST
NOT overwrite or remove existing files: a target location that already exists is
refused rather than clobbered.

**Auto-pull is best-effort over a committed worktree.** The pull step follows
§16.25 exactly (source-wins, non-destructive, item-level, excluding the
per-checkout state). A main checkout that holds no working copy is simply
"nothing to pull" and not a failure. If the worktree is created but the pull
then fails, the worktree is **kept** — undoing it would be a deletion — and the
operation reports the partial success (worktree created, pull to be re-run by
hand via §16.25) with a non-zero status so the incomplete state is visible. A
mode that **skips the pull** and creates the worktree alone MAY be offered.
In a repository that pins a release before the `.lw/` state layout the pull
is skipped with one line (§16.23, *A pin older than the state layout*).

### 16.28 Output-artifact conflicts

Two config units **conflict** when their **resolved artifact sets** (§5.9 — the
absolute on-disk artifacts a configured unit produces, reported by the module's
`resolve_artifacts` capability, §8.4) overlap on at least one path. This is
distinct from the shared-build-directory lock (§16.6): that serializes
*concurrent* operations on *one* build directory, whereas a conflict is
*sequential* clobbering of a *shared output path* by units in *different* build
directories — the case where two profiles differ only by toolchain yet a
hardcoded output location makes them emit the same binary.

A headless **build** of unit U is **refused** when building U would overwrite an
artifact currently owned by another **built** (fresh) unit V — i.e. U and V
conflict and V is in the `built` state. The refusal is a precondition failure
(§16.7): non-zero exit, and a message naming the conflicting **profile** and the
shared artifact **path**, and stating that `--force` overwrites it (marking V
**overwritten**/stale, §5.9). Consistent with every other build-precondition
refusal (§16.9 blank-variable gate, §16.6 lock loser), the exit status is **1**.

The refusal is **self-limiting**: forcing the build transitions V to
overwritten/stale, so V no longer counts as a fresh `built` owner (§5.9) and a
subsequent build of U no longer conflicts — a user is blocked at most once per
switch back to a still-fresh conflicting profile.

`--force` overrides the refusal for that invocation only — it is **transient**,
never recorded as an acknowledgement that the two units may share output. It
does not weaken any other gate.

Conflict detection is **unknown-until-configured**: a unit's artifact set is
known only once it is configured (§16.18 mirrors this for target listing). A
unit that is not yet configured has no known artifacts and so is never the V
that blocks a build, and never the U that is blocked — the system reports what
it knows and never guesses an artifact path (§16.3). A module that reports no
artifacts (`resolve_artifacts` absent or empty — e.g. the shell module, which
has no targets) contributes nothing to the index, so its units are never in a
conflict; this is graceful degradation, not a special case (§8.4).

Under `--no-input` the refusal is **never a prompt**: the build simply
declines with exit 1, exactly as the blank-variable gate does (§16.9). Forcing
in a non-interactive run is possible only by passing `--force` explicitly. In an
interactive editor host the same conflict is surfaced through a confirmation
dialog rather than this flag (see [loomworks.nvim `spec/plugin.md` Part II](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#part-ii-ui) §1.5, §1.8).

### 16.29 Update channels

The release an un-pinned acquisition (§16.13) targets is resolved from an **update channel** — a
named track of releases the host self-update follows. The system defines two:

- **stable** (default) — the newest **full release**, excluding pre-releases.
- **unstable** — the newest release **including pre-releases**, for testing
  ahead of a stable cut.

A channel governs only *which* release an un-pinned acquisition (§16.13)
resolves to; it changes nothing about *how* that release is trusted. Every
channel's releases are acquired through the identical integrity check (§16.12,
§16.15): the signed hash list MUST verify and the executable's hash MUST match
its entry, on unstable exactly as on stable. "unstable" denotes release
maturity, never reduced verification — an unverified or hash-mismatched
executable MUST NOT run regardless of channel.

Channel selection is a host concern with precedence: an explicit per-invocation
override, then host configuration, then the default (stable). Selecting a
channel **on self-update** (§16.32) also **saves** it into the host
configuration — the same setting the settings command writes — and says so, so
later self-updates and the version report follow it; re-selecting the saved
channel says it is already set, and an unknown channel is a usage error that
saves nothing. The channel is saved only once the self-update **completes** —
the executable was replaced, is already the target, or is left in place by
design (no downgrade, a pinned or development host); a self-update that fails
(the channel's release cannot be resolved, obtained or verified, or the
replacement fails) saves nothing, leaves the saved channel as it was and says
the channel was not changed, so a user is never recorded on a channel the
update did not reach. The environment override (`LOOMWORKS_CHANNEL`) still overrides
the saved channel for any run where it is set; when it differs from the channel
just saved, self-update notes that. Other operations that take a channel for
one resolution (pin management's newest-release pin, §16.24) do not save it.
Because self-update never downgrades unless forced (§16.32), switching back to
`stable` while a newer pre-release is installed leaves that pre-release
installed until a newer release reaches the channel; self-update says which
version stays installed and why. The saving
behaviour is the running executable's: a host older than the release that introduced
it applies the selection to that run only — so the first self-update from such a
host, which itself runs on the old host, does not save the channel; selecting it
again once the newer host is in place (or setting it through the settings
command) saves it. A pin (§16.21) is
independent of and takes precedence over channel resolution: a pinned
invocation acquires exactly the pinned version+hash and consults no channel. An
explicit release-source location override (a mirror) likewise supersedes
channel resolution, which applies only to the default origin. On this release
line both channels resolve the newest release in samienne/loomworks.nvim, so
channel resolution never leaves 0.1.x; a release of 0.2 or later is reached
only through an explicit version or a pin (§16.21, §16.23). When such an
override supersedes an explicitly-requested **non-default** channel, self-update
MUST warn that the channel was ignored — the supersede is by design, but it MUST
NOT be silent, or a user who selected a channel will believe it took effect. (A
default-channel selection under an override is no conflict and warns nothing.)

When the default origin publishes **no full release** yet, stable resolution
MUST fail with an error that says no stable release was found at the origin and
names how to select the unstable channel — never a bare transfer error. The
error names the channel setting (`lw settings set channel unstable`), the one
selection every caller accepts (`lw health` and the `lw bootstrap` status page
take no `--channel`); a command that takes `--channel` adds its own form
(`lw self-update --channel unstable`; `lw bootstrap install --latest` /
`upgrade` name `lw bootstrap upgrade --channel unstable`). "No release"
means the origin's signed hash list does not exist (not found); any other
failure (offline, server error, a list that does not verify) is reported as it
occurred. A release-source override that publishes no release is reported as
having none, without the channel hint, since the channel does not govern it.

A pre-release version orders **below** its corresponding full release: version
comparison used for replacement and "already newest" (§16.32) MUST treat a
pre-release as older than the release it precedes — so following stable never
selects a pre-release over its release.

### 16.30 Headless reset

A headless **reset** hard-resets build state: it removes a profile's build
directories from disk (a full recursive delete, not the build system's own
artifact clean of §16.1) and returns the affected units to the **unconfigured**
state (§3), so the next build (§16.4) reconfigures from nothing. It is the
headless equivalent of the editor's per-profile delete, minus removing the
profile: the profile, its configuration set, and its toolchain pins are left
intact and buildable — only cached build state is discarded. Reset is therefore
distinct from clean (§16.1), which keeps the configuration and only removes
artifacts.

Scope is a single profile (resolved per §16.3), or — with an explicit
all-scope flag — every build directory the workspace knows, across all
profiles and including **orphaned** directories (cached build state no profile
references any longer). A profile with no configured build directory resets
nothing and succeeds.

Reset obeys the same directory-safety rules as every other deletion path: a
build directory is removed only when it lies within the workspace root, and a
directory still referenced by another unit not part of the reset is **retained**
on disk (its state cleared for the reset units only) rather than deleted out
from under the reference. Reset is exclusive, acquiring the per-build-directory
lock (§16.6) for its directories so it cannot race a concurrent build. A removed
build directory's module-owned LSP database is removed with it, under the rules
of §4.6 *Owned LSP database cleanup* (after the directory is confirmed gone; kept
for a retained directory); its removal failing is a warning, not a reset
failure. The nuke (`lw nuke`) likewise removes each module's whole owned-database
area (§4.6).

Because reset destroys build state that a build would otherwise reuse, it
**requires confirmation**. An interactive host prints the directories that will
be removed and prompts before acting; a confirmation flag skips the prompt. In a
non-interactive host (§16.3) the confirmation flag is **mandatory** — without it
reset refuses with a message naming the flag, rather than deleting unprompted.
This is the destructive-management posture of §16.9: it authors nothing in the
working copy, but it does discard cache and on-disk state, so it never proceeds
silently. Once it holds its locks and before removing anything, reset plans
again and compares with what it listed: a directory that appeared or vanished
in between (another process's build that finished and released before the
locks were taken) makes it refuse — `the build directories to reset changed
since they were listed — run lw reset again`, exit 1, nothing removed — so it
never removes a directory the user was not shown. A targeted directory the
deletion would refuse (outside the workspace root, §4.6 validation) is never
listed as removed: the listing names it as not removed, and only its cached
state is cleared. Reset reports success only after confirming the targeted directories
are **actually gone from disk** — the removal completing is not by itself
proof (a directory can briefly persist after deletion, or a removal can fail), so
a directory that is still present once the removal settles is reported as a
failure rather than reported as removed. On success the removed directories are
reported and the exit status is **0**; on any failure the reason is reported and
the exit status is non-zero.

**Through the workspace daemon.** *(§19.19 step 5d.)* In
`runtime-mode daemon` the CLI's reset runs in the workspace daemon (§19.15
"Reset"): the same plan, listing, confirmation, locks, deletion, verification,
lines and exit codes as above. The daemon never prompts: it returns the
listing, the client asks, and the confirmed request carries a token of the
listed plan, so a reset whose directories changed between the listing and the
answer refuses instead of removing directories the user was not shown. The
editor and `lw status` show the running reset like any task the daemon runs
([loomworks.nvim `spec/plugin.md` §19.16](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#1916-the-editor-as-a-client), §16.18).

**State reset (`lw reset --state [--builds] [-y]`).** A workspace whose
derived state cannot be loaded — typically a build cache of a newer schema
(three-file-model §2.7) under a pinned or older lw — cannot be reset by
profile, since resolving profiles loads that state. `--state` resets the
**derived caches** without loading the workspace:

- It is a **recovery command** like `lw nuke`: never redirected (§16.23),
  never routed to the daemon (§19.15), and it parses neither the working copy
  nor the build cache, whatever their schema. `--state` with a profile or
  `--all` is a usage error (exit 2).
- **What it deletes** is an allowlist of exact names, never a pattern over
  `.lw/`: the build cache and the health cache — `.lw/cache.json` and
  `.lw/health.json`, or, under a followed pin of a release before
  0.2.0-beta.7 (§16.23), `.nvim/loomworks.cache.json` and
  `.nvim/loomworks.health.json` (§16.44 *Deletion*). Each only as a regular
  file (`lstat`) directly in a state directory that is a real directory of
  the root; anything else is listed as not removed.
- **What it keeps** it lists too: the working copy (`user.json` and its
  backups), `.lw/local`, `lw.pin`, `loomworks.json`, the build directories
  (unless `--builds`), the trust store, logs and daemon files.
- **Listing and confirmation** as for reset above: `Will delete:` then `Will
  keep:`, one path per line; an interactive host prompts, `-y`/`--yes` skips
  the prompt, and a non-interactive host without it refuses, naming the
  flag. Nothing to delete reports so and succeeds.
- **Locks and the daemon.** It takes the workspace operation lock (§19.3)
  and the file-save lock of the build cache. A workspace daemon would rewrite
  the cache from memory, so an idle one is stopped first (§19.11) and a busy
  one makes the reset refuse, naming it (a daemon of any version, through the
  frozen control subset). A commit journal (`txn.json`) present makes it
  refuse, naming the file: an interrupted commit is completed by the next
  load of the lw that wrote it.
- **After it**, the next load starts from an empty build cache: every unit is
  unconfigured, and a build directory a profile still computes is configured
  again in place by the next build; the health cache is recomputed.
- **`--builds`** also deletes the build state exactly as `lw nuke` does
  (§19.3: `.lw/build/` under every build lock, and each module's owned
  database area), listed per profile — each profile's build directory as
  computed from the working copy without the cache, then the other
  directories under `.lw/build/` — or, when the working copy cannot be read,
  per directory under `.lw/build/`. Under a followed pin of a release before
  0.2.0-beta.7 `--builds` is refused: those build trees are the pinned
  release's (its own `nuke`).
- **`lw nuke`** is an alias of `lw reset --state --builds`: same flags,
  listing, locks and exit codes, and refused under such a pin as before
  (§16.23).

**Concurrent editor.** Reset is designed to run while an editor host is live on
the same workspace, and coexistence rests on the same three-file/cache
reconciliation and the same per-build-directory lock the rest of the system
uses — reset introduces no private channel:

- *In-progress editor build.* A build/configure/clean holds the cross-process
  build-directory lock (§16.6) for its directory. Reset acquires the **same**
  lock for every directory it would touch **before** removing anything, and
  acquisition is fail-fast: if the editor is mid-build on any target directory,
  reset removes nothing and exits non-zero, naming the holder — it can never
  rm a directory a build is using. Conversely, once reset holds the lock, the
  editor's build of that directory fails to acquire and declines, so neither
  side deletes or writes a directory the other is operating on. Before the
  build locks, reset takes the workspace operation lock (§19.3), so it never
  interleaves with a publish, import, rename or another reset or nuke.
- *Reload to unconfigured.* Reset's cache rewrite is an ordinary external change
  to the cache file; the editor's file reconciliation observes it and remerges,
  so the reset units surface as `unconfigured` without any manual reload. No
  build state survives the reset for the editor to act on.
- *Mid-deletion crash-safety window.* Reset marks the cache `unknown` **before**
  removing a directory and clears the entry only after the removal succeeds
  (§4.6). An editor that reconciles inside that window reads `unknown` for a
  directory that is vanishing; the missing-directory downgrade (§3.1 rule 7)
  **exempts** `unknown`/`deleting`, so the editor does not reset such a unit to
  `unconfigured`, and a build against an `unknown` unit stays blocked — the
  editor cannot race the deletion. This exemption is keyed on the on-disk cache
  state, so it holds across processes, not only within the deleting one.
- *Post-reset stale in-memory state.* Between reset finishing and the editor's
  next reconciliation, the editor may still hold an in-memory `built`/`configured`
  unit pointing at a now-deleted directory. The build gate re-checks directory
  presence with a **live** stat (§3.1 rule 7), so a build initiated in that
  window is forced to reconfigure into a fresh directory rather than run the
  build tool against a deleted one.
- *Owned LSP database.* The active profile's build directory holds the
  compilation database (e.g. `compile_commands.json`) an LSP server consumes
  ([loomworks.nvim `spec/plugin.md` §9](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#9-lsp-integration)). Removing it degrades gracefully: database resolution treats an absent
  file as "no database" rather than pointing the server at a missing path, and
  the next configure regenerates it, at which point the server reattaches. No
  server restart is required of reset itself.

### 16.31 Headless health and suggestions

A headless **health** report lists the workspace's **suggestions** in full — the
detail behind the compact `N suggestions` line that the status overview (§16.18)
and the editor status page ([loomworks.nvim `spec/plugin.md` Part II](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#part-ii-ui) §1.1) show. Health is read-only: it
performs no build and authors nothing (§16.9).

Suggestions come from an **extensible suggestion-provider framework**. A provider
inspects the resolved workspace and returns zero or more items, each a
`{ title, detail, remedy }` triple: `title` is the one-line summary, `detail`
explains why it fires, and `remedy` is the concrete action the user can take.
Providers are advisory only — an item never gates a build, never fails
`--check` (§16.18), and is distinct from a **diagnostic** (a structural problem
that does gate operations). The framework is the general surface; individual
providers ship independently, and the health report aggregates whatever providers
are registered. Each provider declares, when it registers, the report **area**
its items belong to (§16.36); a health run narrowed to some areas runs only
their providers.

**Actionable vs informational items.** An item is one of two **kinds**. An
**actionable** item is a nag: something the user can act on, carrying a `remedy`.
An **informational** item affirms a healthy state (for example, that a compiler
cache is in use) and carries no remedy. Both appear in the full health report, but
only actionable items contribute to the compact `N suggestions` count (§16.18,
[loomworks.nvim `spec/plugin.md` Part II](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#part-ii-ui) §1.1) — an affirmative note never inflates the nag total. The report
lists the actionable items first and then the informational ones — grouped
into one section per area (§16.36) — which it renders distinctly — a different bullet, as positive status rather than a
warning — so the bullets a reader counts as suggestions match the count even
without color. The text report is **ASCII** — `*` for an actionable item, `-`
for an informational one, `+` / `x` / `-` / `?` for an inventory entry that is
found / missing and required / missing / unknown, and no typographic dashes or
arrows — because it is read in consoles whose code page renders anything else
as garbage. Item text shared with the editor keeps its own characters there;
only the terminal report folds them. The machine-readable document carries the
item text unchanged.

**Provider #1 — compiler cache.** When the workspace has one or more C/C++
projects (a project whose module reports the caching-relevant language), the
provider gives a **one-line verdict** — a title and, for an actionable item, a
short remedy; the explanations (why `auto` is off for MSVC-style compilers, how
to opt in, the debug-information adjustment and the post-configure scan, tool
configuration through the environment, the not-applied cases, per-platform
install commands, reconfigure behavior) live in a **help topic** the items point
at (`lw help cache`, also reachable as `lw help sccache` / `lw help ccache`).
Health must **never claim a cache is in use** when the build would not use it.

With an **active profile** that has a C/C++ configuration, the item reflects
**that profile's resolved cache status** — the same resolution its `Cache` row
shows (§16.18), so the health report never contradicts the status overview:

- its effective policy is `off` → nothing (the user opted out for that
  configuration, as below);
- its C/C++ configuration is one the module **cannot apply** a launcher to (§8
  `cache_launcher_applicable` returned `false`) → an **informational** item,
  "Compiler cache not applied (`<reason>`) — lw help cache", whether or not a
  launcher is installed (installing one would not help);
- its launcher **resolved** → **informational** "Compiler cache: using `<tool>`";
  when the recorded compatibility scan found compiles that launcher will FAIL
  for the profile's units, the affirmation is qualified in the same line
  ("… — but it will fail N compiles (lw help cache)") so it never reads as
  contradicting the finding reported next to it;
- its policy names a launcher explicitly (`cache=<tool>`) that is **not found**
  → **actionable** "`cache=<tool>` set but `<tool>` not found" (remedy: install
  it — `lw help cache`), never a "using" item for some other launcher;
- a compiler cache is present but the configuration uses an **MSVC-style**
  compiler under `auto` (§1.3.2: no launcher) → **informational** "`<tool>`
  available — not enabled for MSVC-style (lw help cache)";
- otherwise → **actionable** "No compiler cache found", whose remedy names the
  platform-customary launcher (`sccache` on Windows, `ccache` on Linux/macOS —
  an install recommendation only, not the `auto` preference, §1.3.2) and, for an
  MSVC-style compiler, that it must then be opted into.

With **no active profile**, every profile that has a C/C++ project is evaluated
through the same resolver (its own `Cache` status):

- every such profile resolves `off` → nothing;
- some profile resolves a launcher → **informational** "Compiler cache: using
  `<tool>` (`<profiles>`)", naming the profiles that would use it — qualified
  the same way ("… — but it will fail N compiles (lw help cache)") when the
  recorded scan found compiles that launcher will fail in those profiles' units;
- otherwise, a profile's explicit `cache=<tool>` is not found → the
  **actionable** not-found item, naming the profile;
- otherwise, a launcher is present on the toolchain path → **informational**
  "`<tool>` available — not enabled (lw help cache)" (with "for MSVC-style" when
  a profile is MSVC-style under `auto`); with no profiles at all, "`<tool>`
  available (lw help cache)";
- otherwise → the **actionable** install item as above.

A **cache-compatibility finding** recorded by the post-configure scan (§5.1, §8
`cache_compat_scan`) for a unit of the active profile — or, with **no active
profile**, of any profile (consistent with the no-active-profile evaluation
above; a unit shared by several profiles is reported once) — gives an
**actionable** item per affected configuration: `title` states that the applied launcher will
fail (severity `"error"`) or cannot cache (severity `"warning"`) some compiles,
`detail` lists the affected groups (target or directory) with the offending
option and unit counts (a pervasive finding collapsed to one line, §8), and
`remedy` is one line naming both ways out — switch those compiles to a
cache-compatible option (module specs; for a pervasive finding, remove the
directory-wide option) or turn caching off with the command for the mechanism
that enabled it (`lw profile set <profile> <project> cache off` for a profile
fill, `lw config set <project> <configuration> overrides.<family>.cache off` for
a compiler-family override, `… variables.cache off` for a configuration
variable, §8) — and the help topic. A scan that
was **skipped** for lack of compile-command data yields an **informational**
item saying the check was skipped for that configuration (detail: why), so a
clean report is never mistaken for a verified one. The findings reported are
those of the build's **current** compile data, not merely of the last
configure: the build tool may re-run the generator itself (e.g. after a
build-system file edit) and add or remove the offending option without any
configure, so before reporting, a recorded result whose module stamp of the
scanned data changed is **re-scanned** (§8 `cache_compat_stamp`) — locally, from
the existing post-configure metadata, spawning nothing. This refresh is in
memory: health never writes the build-state cache (the next build's result
recording persists the refreshed result).

The provider is silent (neither affirms nor nags) when the workspace has no C/C++
project, or when every C/C++ project has pinned `cache` to `off`, since the user
has opted out. It reads only already-resolved workspace state and the
toolchain-path index; like the rest of introspection it does **not** spawn the
cache tool. Cache usage statistics remain behind the explicit `--cache-stats` flag
of the status overview (§16.18), not the health report.

This provider is **workspace-scoped** — it needs a resolved workspace and
contributes nothing without one (below).

**Passive vs on-demand providers.** A provider is one of two kinds. A **passive**
provider is side-effect-free and cheap — it reads resolved state only, never
spawns a tool and never touches the network (the one local read beyond resolved
state is the cache-compatibility re-scan above, of existing post-configure
metadata, and only when its stamp changed — which also invalidates the cached
tier, so it happens once per change) — and so contributes to *both* the
frequently-rendered `N suggestions` count (§16.18, [loomworks.nvim `spec/plugin.md` Part II](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#part-ii-ui) §1.1) and the
full health report. An **on-demand** provider is permitted a network call or
other expensive/one-shot check; it runs **only** when health is explicitly
invoked and is deliberately excluded from the passive count. This split is a
hard requirement: a passive status render MUST NOT perform network I/O. Provider
#1 (compiler cache) is passive; the update-availability provider below is
on-demand.

**Cached two-tier model.** Because passive detection is no longer free — even a
passive provider may probe the toolchain path, and the provider set grows over
time — the suggestion results are cached so the frequently-rendered
`N suggestions` count does not repeat the work on every render. The cache is a
small workspace-local file, separate from and independent of the build-state
cache (its own schema, versioned on its own): it is an internal advisory cache
under the workspace's `.lw/` directory, never a project or build-system file,
so "health authors nothing" (§16.9) continues to hold. It records two tiers:

- a **local tier** — the results of the passive (workspace-scoped, local-detection)
  providers — stored with the time they were computed and an **invalidation key**:
  a cheap fingerprint of the inputs those providers read (the projects and their
  cache policy, the resolved tool selection, the platform, the recorded
  post-configure cache-compatibility results, and — for each unit with such a
  result — the module's **current** stamp of the data that scan read (§8
  `cache_compat_stamp`; one stat or directory listing per cache-enabled unit,
  never a decode), so a generator re-run by the build tool invalidates the tier
  and the passive count never keeps a stale finding). The key is taken from the
  results **as recorded** before the providers run, so an in-memory refresh a
  provider makes (and does not persist) does not invalidate the tier again in
  the next process. When the fingerprint changes, the local tier is stale;
- a **network tier** — the results of the on-demand (network-backed) providers
  (except **report-only** ones, whose items are shown by the health run that
  computed them and never stored — provider #3 below) — stored with the time they were computed and a **running-version key** (the
  running executable's release identity (§16.32) and the effective update
  channel, both read locally). It has **no time-to-live**:
  it is only ever written by a health run and only ever read by a passive
  collect, which shows it for information however old. Items recorded under a
  different running-version key (e.g. before a self-update) describe a release
  that is no longer running and are stale regardless of age.

A third, **inventory** tier holds the environment inventory's probe results; it
is written only by a health run and read, never recomputed, by a passive collect
(§16.33).

The two refresh tiers, over that one cache, are:

- **Passive collect** (the `N suggestions` count of §16.18 and [loomworks.nvim `spec/plugin.md` Part II](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#part-ii-ui) §1.1,
  and the editor status page) reads the cache. If the local tier is absent or its
  invalidation key no longer matches the current inputs, it **recomputes the
  passive providers**, rewrites the local tier, and uses the fresh result — a
  lazy, compute-on-first-use that stays cheap on every subsequent render. It
  **never** computes the network tier: it includes whatever network-tier items
  the cache already holds for the current running-version key (informational,
  however old — so a finding surfaced by a prior health run is still reflected in
  the count; items recorded for another running version are dropped) but performs
  no network I/O.
  This preserves the hard invariant that a passive render never touches the
  network.
- **On-demand health** (`lw health`) is the full refresh and **never reads the
  cache**: every run recomputes the local tier, re-runs the on-demand providers
  (the network tier — back-to-back health runs each make the update check) and
  re-probes the inventory (§16.33), and reports exactly what it just computed.
  The cache is the health run's **output**, not its input: inside a workspace
  it then writes, for the passive consumers, every tier it computed
  **completely** — all three for an unnarrowed run; a run narrowed to some
  areas leaves the tiers it did not compute as they were, and the relevant
  scope writes a partial inventory tier that records what it probed
  (§16.36). There is no flag to force a refresh — every health run is one.

**First run and resilience.** With no cache present, a passive collect computes
only the local tier (never the network); a health run computes everything, as
always. The
cache is advisory and self-healing: a missing, corrupt, or older-schema cache is
treated as empty and recomputed — it never raises an error and never blocks a
render or a health run. Writes are atomic. A passive collect outside a workspace
(no `.lw/` to key against) simply runs the passive providers directly without
caching, and a health run outside a workspace runs its workspace-independent
providers directly and **persists nothing anywhere** — no workspace cache and no
per-user cache; the next run checks again. No background or
asynchronous network refresh is implied — the network tier is refreshed strictly
on an explicit `lw health`.

**Provider #2 — update availability (on-demand).** When the host is running a
versioned release (an executable with a comparable version — not a development
build or the development facility, and not the in-editor plugin, none of which self-updates through the
CLI), this provider resolves the newest release available on the **resolved
update channel** (§16.29) and, when that is strictly newer than the running
version, suggests updating. Its `title` is "Update available", its `detail` is
`<current> → <newest> on the <channel> channel`, and its `remedy` points at the
self-update command — except in a **pinned** context (a repository version pin,
§16.21–16.24: the pinned-context marker is set), where the pin owns the version and self-update would not
change it; there the remedy points at the pin-management upgrade (`lw bootstrap
upgrade`, in the invoked form, §16.24), which moves the pin to the newest release
on the same resolved channel this provider compared against. Version comparison is the same semver-aware ordering used
for replacement (§16.29), so a pre-release never reads as "newer" than the full
release it precedes.

*Transitional (§16.14).* When the running code is the transitional bundle under
a host released before self-contained executables, the same check also covers
that **host binary**, which can be left stale while the bundle is current (an
unwritable install location, a bundle-only update, or a host from before host
self-update existed). A self-contained executable is its own release, so this
check reports nothing for it. Against the same newest release, and
upgrade-only by the same rule host self-update applies (§16.32):

- a host that self-update **would replace** — its embedded release version is
  strictly older than the newest, or it is a release host with no embedded
  version — gets an **actionable** item "lw binary `<running>` is older than
  `<newest>`" (`<running>` reads "(unknown release)" for an unversioned release
  host), remedy: run the self-update command (with the help-topic pointer);
- a host from **before host self-update** (whose bootstrap cannot replace itself)
  gets an **actionable** item "lw binary predates self-update — reinstall once
  (see README)", remedy: reinstall the host once as the installation
  instructions describe;
- a **development build** (the same predicate self-update and the version report
  use, §16.32), a **pinned** host (the pin owns its version, §16.24), or a host at
  or newer than the newest release → no host item.

When the bundle is also stale (transitional), one "Update available" item suffices — the
self-update it points at replaces a self-updating host too — except for a host
from before host self-update, whose item is still reported. Reading the host's
release identity is local and network-free; only the newest-release resolution
above touches the network, so the host check shares this provider's on-demand
tier and its failure handling (below).

Resolving the newest version is a **network** operation (the releases API for
`unstable`, otherwise a lightweight read of the channel's version pointer to learn
the version it names — never an executable download, and this availability probe
applies no integrity verification; a real self-update still verifies signature +
hash per §16.12). Because it is network-backed it is on-demand: it never runs on
the passive `N suggestions` count. An unknown channel or an already-current
version yields *no* suggestion and no error output. The network-derived version
is validated before it is displayed and is never interpolated into a URL or path.

**Time budget and offline behaviour.** The health check's fetch is bounded: a
connect timeout of 5 s, 10 s for the whole transfer, and **no retry** — so a
blackholed network (captive portal, half-up VPN, a dropping firewall) costs
`lw health` at most ~10 s instead of the transport's minutes-long default wait.
(Install and self-update keep the default transport behaviour — no time limit,
transient failures retried, §16.12 — since there the download is the operation
the user asked for.) A local-path / mirror source (§16.29) is a file read and is
unaffected. When the check **fails** (offline, server unreachable, HTTP/API
error, malformed answer), health emits one **informational** item "update check
skipped — offline or release server unreachable", its `detail` the first line of
the failure reason — never an error, never counted, so the report does not read
as "up to date" when nothing was checked. A channel that publishes no release
at all (stable before its first stable release, §16.29) is an answer, not a
failure: the informational item reads "no stable release yet — only
pre-releases are published" ("no release at the release-url override" under an
override), its `detail` the resolver's reason kept whole (not shortened like a
failure's, since the advice ends it), which names the channel setting; the
`update` JSON object is `status` `unknown` with `reason`
`no-release`. Like every network-tier item it is
written to the cache (the health run's fresh result replaces the previous one,
successful or not); the passive count still excludes it (informational).

**Channel override surfaced.** When a release-source location override (a mirror
— `LOOMWORKS_RELEASE_URL` or the `release-url` setting) is in effect *and* a
non-default channel is configured, health reports that the override **supersedes**
the channel (§16.29): the configured channel is effectively ignored, updates
come from the override. This item is network-free (it reads only the resolved
override + channel) but is surfaced in the health view rather than the passive
count. It is the health-view counterpart of the inline self-update warning for
the same state; both derive from the identical override/channel resolution
rather than duplicating it.

**Provider #3 — git submodule drift (on-demand, report-only).** When the
workspace root lies inside a git repository whose top level has a submodule
declaration file (`.gitmodules`), health reports how that repository's
submodules — recursively, nested ones included — stand against what the
repository records. Located by walking up from the workspace root to the
nearest repository marker (a `.git` directory or file) and checking for the
declaration file there, both plain file checks: with no repository, no
declaration file or no `git` executable the provider is silent and spawns
nothing. It is **workspace-scoped**. It reports, per submodule:

- **checkout vs recorded commit** — the commit checked out in the submodule
  against the commit its parent records (the parent's index, as git's own
  submodule status compares): *match*, *ahead* / *behind* by N commits,
  *diverged* (N ahead, M behind), *unrelated* (no common history), *recorded
  commit not present locally* (never fetched), *not initialized*, or
  *conflicted* (an unmerged gitlink);
- **recorded commit vs the tracked branch as last fetched** — for an
  initialized submodule, the recorded commit against the remote-tracking ref of
  the branch it tracks: the declaration file's `branch` for that submodule
  (`.` meaning the parent's current branch), else the remote's default branch
  as last recorded locally (the submodule's `origin/HEAD`). It uses **local refs
  only — never a fetch**, so it is as fresh as the last fetch; a submodule with
  no such ref is not compared. A pin behind reads "N behind origin/<branch>";
  a pin not contained in the branch reads as ahead / diverged (someone may be
  unable to fetch it);
- **reachability of uninitialized submodules' remotes** — the URL an
  initialization would clone (the parent's configured URL for that submodule,
  else the declared one; a relative URL — `./…`, `../…` — resolved against the
  parent repository's `origin` URL, or its working directory when it has none,
  by git's rules) is probed with a remote HEAD query. This is the provider's
  one network operation and is bounded: at most 16 distinct network URLs (and
  64 local-path ones, which are local queries), deduplicated, all network
  probes running **concurrently** under one **10 s** timeout (a real ssh round
  trip to a distant forge was measured at ~4.6 s, so a 5 s budget misreported
  answering remotes), with credential and terminal prompts disabled. Only a
  **definitive** failure (the remote or transport answered with an error)
  marks a URL *unreachable*; a probe that times out leaves it **not
  verified** — a slow network is never reported as a missing remote. A URL
  beginning with `-` is never passed to git (reported as not checked), nor is
  one beyond the caps. Only an explicit health run probes.

Cost: one recursive submodule status query, one index lookup per parent of a
differing checkout (the recorded commits), plus — concurrently, bounded — one
ahead/behind count per differing checkout, one per initialized submodule with
a remote-tracking ref, and the reachability probes; every spawn has a timeout,
so a hung git reads as unknown and never stalls the report. Every git query
runs without optional locks (it never refreshes or rewrites the repository's
index). Everything is local file reads and local git queries except the
network reachability probes. When the status query itself fails or times out,
one informational item says the submodules could not be checked.

Every item is **informational** — never counted in `N suggestions`, never
gating: a checkout ahead of its pin is ordinary work in progress, a pin behind
its branch is often deliberate, and an optional submodule may be left
uninitialized on purpose. Items are terse and grouped, one per kind of finding,
naming the first few submodules and a "+N" for the rest, and pointing at the
verbose report:

- "submodules: N checked out off their recorded commit (<path> 2 behind, …)";
- "submodules: N pins behind their tracked branch (<path> 5 behind
  origin/dev, …)" (ahead / diverged pins included under the same heading);
- "submodules: N not initialized, M nested (…)";
- "submodules: N remotes unreachable (…)";
- "submodules: N remotes did not answer within 10 s — not verified (…)";
- with none of the above: "submodules: N in sync with their recorded commits".

An item's per-submodule detail (one line each, plus the remedy — `git submodule
update --init --recursive` to restore the recorded commits and initialize
missing ones, or `git add <path>` in the parent to record the checked-out
commit) is shown only by the verbose report and carried by the machine-readable
document; the help topic (`lw help submodules`) explains the states. The
provider is **report-only**: its items are not written to the health cache
(nothing passive displays an informational item, and a stored copy would never
be invalidated), and — spawning processes — it never runs on the passive
`N suggestions` path.

**Provider #4 — repo launcher and pin (on-demand, report-only).** When a
version pin (§16.21) is found — by the same upward pin-root discovery the
redirect uses (§16.23), from the workspace root or, outside a workspace, the
current directory — health checks that the launcher files will work for every
contributor and CI runner. It **reports and never fixes**: every remedy is a
command the user runs, usually the **repair** — `lw bootstrap install`, which
keeps the pin (§16.24; `lw bootstrap install --pin-only` in a pin-only
repository) — spelled in the invoked form (§16.24: the launcher form when health
itself runs through a launcher, else the global form). It is **pin-scoped**: it
runs whenever a pin root is found, with or without a workspace, and is silent
when none is. With the pin ignored (§16.23) it adds one informational item,
`launcher: pin ignored: pinned 0.1.43, running /usr/local/bin/lw 0.2.0+dev —
lw pin follow to follow it again`; a `.lw/local` that is tracked by git is
actionable (`git rm --cached .lw/local`), since the setting is per checkout.

These checks are **shared with the pin-management status page** (`lw
bootstrap`, §16.24): one implementation produces the findings, their wording
and remedies for both; health adds the `launcher:` prefix. Checks are scoped by
the **launcher mode** (§16.24): in a **pin-only** repository (the pin with
neither launcher) the absent launchers are intended and not reported, and only
the pin-scoped checks run — the pin, its committed state, its attribute, its
committed and checked-out line endings, stale cached binaries.

File checks (local reads, no process spawned):

- **pin** — it parses, its version is safe, and it carries a hash for every
  release-executable asset the pinned release publishes (§16.11 "Supported
  platforms"; an asset first published after that release is not expected);
  a missing hash is **actionable** ("lw.pin
  has no hash for `<asset>`": that platform cannot run the launcher). While the
  transition lasts, a pin without the bundle entry gets an **informational**
  item: hosts released before self-contained executables cannot follow it;
- **launchers present** — both launchers exist beside the pin; with exactly one
  present the missing one is **actionable** (with neither, the repository is
  pin-only, above);
- **launcher generation** — each launcher is classified against the catalogue of
  launcher generations (§16.24): the running host's own generation → fine; an
  earlier generation with a known **defect** that breaks runs (e.g. the Windows
  launcher that resolved system tools through the search path, §16.22) →
  **actionable**, naming the defect in a few words; an earlier generation whose
  known differences are only cosmetic or robustness (no retry, noisy progress)
  → **informational** ("lw.cmd is the launcher written by lw `<releases>`,
  older than this lw's: …; refresh it with …"; the defective case reads "…
  written by lw `<releases>`: `<defect>`"); **not a known
  generation** → **actionable** ("lw.cmd differs from every launcher lw wrote
  (local edits?)", remedy: if the edits are not intended, `lw bootstrap install
  --force` restores the generated launcher), since other contributors and CI run
  whatever it does. A generation newer than the running host is reported as not
  recognized, never as defective. A defect may apply only to some pins: every
  launcher generation before the version-dependent origin fetches every version
  from samienne/loomworks.nvim, which breaks only a pin of 0.2 or later. For a
  pin below 0.2 that defect is not reported, and a generation with no other
  defect yields no finding.

Version-control checks, only when the pin root is inside a git working tree
and `git` is available (else silently skipped). A few local queries, each under
a timeout, run without optional locks (never refreshing the index):

- **committed** — the pin, the launchers and the metadata files pin management
  writes (the root ignore and attributes files; in a pin-only repository the pin
  and the attributes file) are committed: one **actionable** item names each
  one that is untracked, staged but never committed, modified or deleted
  relative to the last commit ("not committed yet: lw.pin (modified), lw.sh
  (staged, new), .gitignore (untracked)"; remedy: `git add <files> && git
  commit`);
- **executable bit** — the POSIX launcher's **index** mode is `100755`; `100644`
  is **actionable** ("lw.sh is not executable in git — CI on Linux/macOS cannot
  run it"; remedy: the repair, or `git update-index --chmod=+x lw.sh`, then
  commit);
- **line-ending attributes** — the effective attributes give the POSIX launcher
  and the pin `text eol=lf` and the Windows launcher `text eol=crlf`; a missing
  or contrary rule is **actionable** (remedy: the repair); and the rules that
  are effective come from **committed** content — the attributes as the last
  commit's tree gives them — else **actionable** ("line-ending rules for … are
  not committed yet (.gitattributes)"; remedy: commit it). With no commit yet
  every rule is uncommitted; a git too old to evaluate attributes from a commit
  skips this part;
- **committed line endings** — the index copy of each file is LF-only (a text
  file stored with CR LF or mixed endings will be checked out wrongly on some
  platform) → otherwise **actionable** (remedy: `git add --renormalize lw.sh
  lw.cmd lw.pin` once the attributes are in place, then commit); and the
  working copy has the ending its launcher needs (POSIX launcher and pin LF,
  Windows launcher CRLF) → otherwise **actionable** ("lw.sh has CRLF line
  endings in this checkout — sh will fail"; remedy: re-checkout the file once
  the attributes are in place);
- **ignore rule** — the launcher cache directory (§16.44) is ignored by a
  committed rule of the repository, or, for `.lw/cache/`, by the self-ignore
  file. A committed rule means the matching line is in the committed content of a
  tracked ignore file inside the work tree, not only in a personal or
  repository-local exclude, and not only in an untracked, staged or modified
  ignore file (the same test pin management applies, §16.24); otherwise
  **actionable** — "`.lw/cache/` is ignored only by an uncommitted rule in
  `<file>`" (remedy: commit it), or "… ignored only by an uncommitted or
  personal rule (your global gitignore or .git/info/exclude) — others will see
  downloaded binaries as untracked", or "… is not ignored".

When every check passes, one **informational** line affirms it ("launcher: lw
`<version>` pinned; lw.sh / lw.cmd current, modes and line endings ok"; in a
pin-only repository "launcher: lw `<version>` pinned (pin only, no launchers);
lw.pin line endings ok"). Stale cached binaries in the launcher cache are
**informational** ("N old pinned binaries in .lw/cache (`<size>`) — removed by
the next lw bootstrap install").

Items follow the report's conventions: one terse line each under a
`launcher:` prefix, grouped, the detail and remedies in the verbose report and
the machine-readable document, the explanation in a help topic (`lw help
launcher`, also reachable as `lw help pin`). Being **report-only** (it spawns
processes and reads files outside resolved state), it never runs on the passive
`N suggestions` path and writes nothing to the health cache; its actionable
items are listed with the report's other actionable items but, like provider
#3's, never reach the passive count.

**Provider #5 — legacy code directories (on-demand, report-only).** When the
per-user data directory is lw's (§16.40 "Housekeeping") and holds legacy code
directories (§16.40 "Legacy code directories"), health reports one
**informational** item in the `lw` area: "N code directories of releases
before self-contained executables in `<data>` — `lw cleanup --legacy` lists
them", its `detail` the count of each form and how many are past the 30-day
threshold. It recognises entries exactly as `lw cleanup --legacy` does,
reads only `<data>` and `<data>/pinned` one level deep (never sizing a tree),
removes nothing, and is silent when there are none. It is
workspace-independent, never runs on the passive `N suggestions` path and
writes nothing to the health cache.

**Health runs without a workspace.** A provider is either **workspace-scoped**
(it inspects the resolved workspace — e.g. the compiler-cache provider) or
**workspace-independent** (it ignores the workspace — the update-availability and
channel-override providers, which concern the running `lw` release itself). When
health is invoked outside a configured workspace, the workspace-independent
providers still run and report; the workspace-scoped ones simply contribute
nothing. So `lw health` in a plain directory still surfaces an available update or
a channel override — it does not fall silent merely because no workspace is
loaded. The report leads with the same worktree/init hint the status overview
shows (§16.18) so the absence of project-scoped items is explained. Outside a
workspace plain `lw health` reports only the `lw` and `launcher` areas and
probes no toolchain, SDK or editor declaration; the machine inventory is
`lw health --all` (§16.36). A refused working copy (§17.4) is reported as an
actionable item and health continues as outside a workspace (§16.36).

**Builds are unaffected and need no new flags.** A headless build honors the same
`cache` policy resolution and launcher staleness as the editor (§1.3.2, §5): the
launcher is resolved from policy, applied by the module, and reconfigured on
change through the ordinary build gate. No build-time flag turns caching on or
off — that decision lives entirely in the `cache` policy variable.

### 16.32 Host self-update

Self-update replaces the installed release executable with the target
release's (latest of the channel, or an exact `--version`), verified per
§16.12; there is no separate bundle step and no capability version. A
development build (no embedded release version) is never replaced. The
version report names the release version and "self-contained", or "dev
build".

A release executable carries its release's **version identity**, fixed into it
when it is built; a development build carries none. The version-reporting host
operation reports the release version (marked as a pre-release when it is one,
e.g. `0.1.40-beta.1 (prerelease)`) and "self-contained", or "dev build", and the
channel (§16.29). In
pinned context (§16.22) the **pin**, not the channel setting, decides what runs,
so the report shows the pinned version, marked as a prerelease when it is one,
and the pin file it runs under (`pinned: 0.1.36-beta.1 (prerelease) by
<root>/lw.pin`) instead of the channel; a user who invoked a launcher can so
confirm which pin and which binary answered. The environment inventory's entry
for the running release (§16.33) likewise reads "pinned by lw.pin" (plus
"prerelease"). The report
is ASCII (§16.7). A host with no release version never reports a guessed
version: it reports that it is a development build, and is never replaced
(above).

The replacement follows these rules. A *no-host* flag, accepted by earlier
releases, is a usage error (exit 2) stating that self-update replaces only the
executable. (A host released before self-contained executables updates by its
own procedure: it acquires the transitional bundle, §16.14, and then replaces
itself with the target release's executable, which is from then on the
installed host.)

- **Target release.** The target is the channel's newest release (§16.29) or the
  exact `--version`, from the default origin or the user's origin override
  (§16.23 *Fixed origin*).
- **Only when newer, unless forced.** The executable is replaced only when the
  target release's version is strictly newer than the running one's, under the
  same pre-release-aware ordering the channels use (§16.29): a pre-release orders
  below its release. A target equal to the running version leaves it as it is
  (already current); an **older** target — e.g. after switching from the
  `unstable` to the `stable` channel — is skipped with a note and never
  downgrades. An explicit force flag replaces it with an equal or older target
  too, whether that target came from the channel or from `--version`.
- **Verified before swap.** The replacement binary is the platform's host
  asset (§16.22 asset selection), verified against the **signed** release hash
  list (§16.15): the list's signature MUST verify against the key carried by
  the running host, and the downloaded binary's hash MUST match its entry.
  A valid signature proves only that the list is *some* release's; the list
  MUST also be bound to the **target** release by naming that release's own
  version-bearing descriptor asset (§16.12), so a genuine older release's list —
  and its older executable — can never be replayed
  for a newer target. A list without that entry is an integrity failure.
  This check is mandatory and unconditional — relaxing transport verification
  (§16.22) never relaxes it — and it completes **before** the installed binary
  is touched. A release whose hash list does not verify, is not the target's,
  or does not name this platform's asset, is never installed. When the
  host's embedded platform table (§16.11 "Supported platforms") says the
  target predates this platform's first release, the message says so instead
  of reporting an integrity failure; nothing is installed either way.
- **Atomic, never half-written.** The verified binary is staged next to the
  installed one and moved into place in a single step. Where the platform
  forbids replacing a running executable but permits renaming it, the running
  binary is first renamed aside and the new one moved into its place; the
  renamed-aside binary is removed, best-effort and silently, by a later
  invocation. Any failure at any step leaves the original binary installed and
  runnable — a rename-aside is rolled back.
- **Unwritable install location.** When the host's location cannot be written
  (a system directory, a package-managed install), self-update fails with a
  non-zero exit status, naming the release asset and how to replace it
  manually. A failure to *obtain* the replacement (unreachable origin, a mirror
  without the executable asset) and an **integrity** failure (hash list
  signature, a list that is not the target release's, or executable hash
  mismatch) are likewise errors with a non-zero exit status.
- **Only a globally-installed release host replaces itself.** A host running
  from a repository's pinned-launcher cache or in pinned context (§16.21–16.23)
  never replaces itself — its version is owned by the pin. A development build or
  a host using the development facility (§16.11) likewise never replaces itself.
  In these cases self-update changes nothing and says why.

Host replacement is a management operation (§16.9): it happens only on an
explicit self-update, never as part of a build or any workspace operation.
A host left stale — by an unwritable location, or because it predates host
self-update — is reported by the health update check (§16.31), which applies
these same replacement rules to decide whether to flag it.

### 16.33 Environment inventory

The health report (§16.31) also answers "is this machine ready?": an
**environment inventory** of every external thing loomworks knows how to use,
each reported **found** (with its version and location when known), **missing**,
or **unknown** (the probe failed or timed out — never guessed either way). Like
the rest of health it is read-only and authors nothing (§16.9): it installs
nothing and changes no selection. The whole inventory is the **full** scope
(`lw health --all`); plain `lw health` probes and lists only what the
workspace makes relevant, and either can be narrowed to areas (§16.36).

**Contributors.** Core owns no knowledge of particular tools. The inventory is
the union of **declarations** from:

- **modules** — the build-system executables and toolchain installations they
  use (§8.4 `health_inventory`);
- **language-server integrations** ([loomworks.nvim `spec/plugin.md` §9.3](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#9-lsp-integration)) and **debug-adapter integrations**
  (§8.9.6) — the servers and adapters they can drive, located through the
  filesystem and the executable search path only (never an editor-only registry
  API), so the report is the same in both hosts. Because an editor integration
  may need editor-only facilities at load, its declaration lives in a
  host-neutral **inventory companion** ([loomworks.nvim `spec/plugin.md` §9.3](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#9-lsp-integration)) that both hosts discover;
- **SDK providers** — their detected installations (§10.1 `detect_all`) and any
  extra items they declare (§10.1 `health_inventory`);
- **core itself** — the running `lw` release (the facts the version report
  shows, §16.32), the compiler-cache launchers it resolves (§1.3.2), and the
  **plugin registry**: every module, SDK provider and integration found on the
  runtime path with its interface version, including any **rejected** one
  (interface-version mismatch or load failure, §8.0) with the reason.

A **declaration** is `{ id, category, label, probe }`, built by a hook that
receives a context carrying the host platform, an executable-search-path lookup,
an asynchronous process runner, and the workspace when there is one (so an SDK
declaration can enumerate the installations profiles pin). `id` is an opaque, stable
string; declarations with the same `id` describe the same thing (two modules
that use the same executable declare the same id) and are **probed once**.
`category` is one of a fixed, core-owned set that also fixes the report order:
*build tools*, *compilers*, *compiler caches*, *language servers*, *debug
adapters*, *SDKs*, *plugins*, *lw*; an unrecognized category renders under
*other*. Each category maps to a report **area** (§16.36). A declaration may
also carry, optionally, an `area` (overriding the mapping) and `languages` (it
is then relevant only in a workspace with one of those languages, §16.36). `probe(ctx, done)` resolves to one or more **results** — an enumerating
declaration (every installed toolchain, every SDK installation) yields one
result per installation found, or a single `missing` result. A result is
`{ id, label, status = "found"|"missing"|"unknown", version?, path?, detail?,
hint? }`, where `hint` is a one-line, platform-appropriate install remedy or a
help-topic pointer — never a paragraph. A probe may spawn a version query or an
installation locator; probes run **concurrently**, each under a timeout, and a
probe that errors or times out yields `unknown` and never fails the report.

**Required vs other.** Inside a workspace the results are split into **Required
by this workspace** and **Other**, with nothing new for the user to declare:

- each module answers, for a project, its resolved tool and the configuration
  the profile maps, the inventory ids that project needs (§8.4
  `health_requirements`); a requirement may name the **enumerating declaration**
  that would have produced its result (`via`), so a requirement whose
  enumeration was inconclusive reads as unknown, never as missing; and it may
  name **alternatives** — other ids that satisfy it equally (e.g. a copy of the
  executable that the build's own environment provides): when its own id is not
  found, the first alternative that is found is the required entry instead (the
  report shows what the build will actually use), and only when none is found
  does the requirement read as missing under its own id;
- a profile that pins an SDK installation requires it (§10.4);
- a project whose module type is not loaded (missing or rejected) requires that
  module — its plugin-registry entry.

A workspace with no profiles at all scopes its requirements to every project
(with no tool), so a module's own executable is still required.

The requirement scope follows the compiler-cache provider (§16.31): the **active
profile's** projects and tools, or — with **no active profile** — the union over
**every profile**, each requirement naming the profiles and projects that need
it. What non-active profiles need is not *required* but is still **relevant**
(§16.36): relevance is evaluated over every profile. Compiler-cache launchers
are never listed as required here — whether a
missing launcher is actionable is decided by the compiler-cache provider alone,
so it is never reported twice. Language servers and debug adapters are never
required either, in either host: no headless operation uses them, and an editor
without them still builds.

Only a **missing required** result is **actionable**: it becomes a suggestion
whose `title` is "`<label>` not found — needed by `<profile/project>`" and whose
`remedy` is the result's `hint`, and it counts toward `N suggestions` (§16.18,
[loomworks.nvim `spec/plugin.md` Part II](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#part-ii-ui) §1.1). Every other result — found, missing but not required,
unknown — is informational and never counted.

**Cost and caching.** Probing is expensive, so it happens **only on an explicit
health run**, which always re-probes (a health run never reads the cache back,
§16.31). Its results are stored in the health cache (§16.31) as a third tier
beside the local and network tiers:

- an **inventory tier** — the raw results (status, version, path; *not* the
  required split, which depends on the workspace), the declaration ids that
  were probed, the time they were computed, and an **environment key**: a
  digest of the normalized executable search path, the executable-extension
  list (Windows), the platform, the registered contributors (every discovered
  module, SDK provider and inventory companion, with its interface version or
  rejection), core's plugin-interface versions and an inventory key version
  (bumped when core's declaration ids or result recording change), plus the SDK
  installations the workspace's profiles pin (the one workspace-dependent
  declaration input). Computing the key spawns nothing and probes nothing: it
  reads in-process values and the contributor listing a workspace load already
  performs, plus at most one file-existence check.

  The key is **host-neutral**: the editor and the CLI on the same machine, with
  the same plugins, produce the same key, so the editor's count includes what an
  `lw health` recorded. Nothing identifying the running host takes part — not
  the location of the loomworks code nor its release version (an editor running
  from a plugin checkout has no release version; the contributor listing and
  interface versions stand in for it). The search path is normalized before
  digesting: entries split on the platform separator, unquoted, separators
  unified and case folded where the filesystem is case-insensitive, trailing
  separators and empty entries dropped, duplicates collapsed to their **first**
  occurrence — **order is kept**, since it decides which executable is found.
  Directories the editor injects into its own search path are removed: the
  editor-side package manager's executable directory under the editor's data
  directory (the same install location the language-server and debug-adapter
  declarations read, derived identically in both hosts), wherever it appears —
  its installs are listed from their own install tree instead — and, on Windows, a **last** entry holding the
  editor's executable (Neovim appends its own directory at startup; an entry
  the user placed earlier is kept, and an appended duplicate of it is already
  collapsed). A genuinely different search path — a directory added, removed or
  reordered — yields a different key.

The tier is added without a health-cache schema bump: a cache written before it
existed simply has no inventory tier (the inventory then counts nothing until
the next health run), and an older reader ignores it.

A relevant-scope health run (§16.36) writes a **partial** tier: the results of
the declarations it probed and the list of **contributors** it probed (a tier
without that list was written by a full probe). A requirement of a contributor
the tier did not probe reads as **not checked** — neither missing nor counted.
The partial tier came with a bump of the inventory key version, so neither
reader trusts a tier recorded under the other meaning.

A passive collect (§16.31) **never probes**. When the cached inventory tier's
environment key matches, it derives the required split afresh from the current
workspace — a pure evaluation of `health_requirements` and the profiles, no
spawn — and adds the missing-required items to the count. When the key does not
match, or no inventory tier exists yet, the inventory contributes **nothing** to
the count: a result recorded for another environment is not trusted and is not
recomputed. So installing a tool into a directory already on the search path is
picked up by the next health run, not by the passive count — the same rule the
compiler-cache provider follows (§16.31). There is **no time-to-live**: the
nag names its own re-check (`lw health`), and a TTL would make the count change
with nothing having changed. The cache is **per workspace** (the search path and
the SDK declarations can differ per workspace shell); outside a workspace nothing
is cached (as for the local tier, §16.31) and every health run probes live.

**Budget.** A health run's inventory costs its slowest probe, not the sum
(probes run concurrently): the target is a couple of seconds on a typical
machine, with the per-probe timeout (a few seconds) as the ceiling. The passive
path's added cost is one digest of in-process strings plus the pure requirement
evaluation.

**Rendering.** *(The layout below is superseded by the area sections of
§16.36: the Required / Other split becomes, per area, required and relevant
entries first and — in the full scope only — a compacted "not used here"
line; the line format and marks are unchanged.)* Terse, one line per result:
a status mark — `✓` found, `✗`
missing and required, `–` missing and not required, `?` unknown — the label,
version, and location — or, for a missing result, its `hint`. Inside a workspace the
actionable suggestions come first (§16.31), then **Required by this workspace**
(one line per item, naming what needs it — compacted so the line never wraps:
a single name as is, one profile's several projects as that profile with a
project count, several profiles or projects as their count with as many names
as fit a short budget and a "+N" for the rest; the verbose flag and the JSON
carry every name), then **Other**, compacted to one line
per category (found items with versions, missing ones marked), then one `lw`
line. Outside a workspace there is no split: after the init hint (§16.31) every
category is listed one line per item. A verbose flag expands **Other** to one
line per item with locations.

**Machine-readable output.** A JSON flag prints one document instead of the
report: `{ schema, workspace?, suggestions[], inventory[], summary, update?,
submodules? }` — `workspace` is
`{ name, root }` when there is one, each suggestion is `{ kind, title, detail?,
remedy? }` (the full health list, actionable and informational), and each
inventory entry is a result plus `category`, `required` (boolean) and
`required_by` (profile/project names, never compacted); `hint` is carried only by an entry that is
not found (a found item's install remedy is noise). `summary` counts
`{ required_missing, actionable, found, missing, unknown }` — the missing
required entries, the actionable suggestions, and the inventory entries by
status — so a script need not recount. `update` is the update check's outcome
(§16.31): `{ status, channel, current, newest?, detail? }` with `status`
`available` (a newer release exists), `current` (up to date) or `unknown` (the
check failed — `detail` says why); it is absent when the check does not apply
(a development build, the development facility, or an unknown channel). `submodules` is the
submodule provider's report (§16.31), absent when it does not apply (no
repository, no declaration file, no `git`): `{ root, entries[], error? }`, `root` the
repository's top level and each entry `{ path, name?, nested, state,
recorded?, checked_out?, ahead?, behind?, tracking?, url?, reach?, reachable? }` —
`path` relative to `root`, `state` one of `match`, `ahead`, `behind`,
`diverged`, `unrelated`, `missing-commit`, `uninitialized`, `conflict`,
`unknown`; `tracking` `{ ref, ahead, behind }` compares the recorded commit
with the tracked branch's remote-tracking ref; `url` is the resolved URL of an
uninitialized entry, `reach` its probe outcome (`reachable`, `unreachable`,
`no-answer`, `not-checked`) and `reachable` a boolean present only for a
definitive answer; `error` is set when the status query failed. Informational
only — it never affects `summary`. Object keys are emitted in
sorted order at every depth and arrays in their defined order (inventory: category
order, then declaration order), so the same data prints byte-identically — stable
for scripts and CI diffs. It carries the same data as the text report, is
versioned by `schema`, and exits 0 like the report — health never fails. The
document follows the run's scope and area selection and carries, additively
under the same `schema`, `scope`, `areas?`, `hidden?`, each suggestion's
`area` and each inventory entry's `area`, `relevant` and `used_by?`
(§16.36); `summary` counts what the document holds. There
is no check mode that exits non-zero on a missing required item in this version
(suggestions are advisory, §16.31); CI can test `required && status ==
"missing"` in the JSON (or `summary.required_missing`).

**Editor.** The editor status page's count reads the same cache, so it reflects
missing required items once a health run has recorded them. An editor-native
health rendering of the inventory is deferred (the probes are host-neutral, so
it can later render the same results).

**Out of scope for this version:** minimum-version requirements (a found tool
that is too old reads as found); installing or repairing anything; editor-only
registry lookups; a per-user cross-workspace cache; a non-zero check mode; an
editor-native health rendering; probing on any path other than an explicit
health run.

### 16.34 Device commands

The standalone host exposes devices and remote execution for scripting and
CI. All device commands resolve runners from the SDKs in scope: the resolved
profile's SDK when a profile resolves, otherwise every declared SDK whose
provider supplies a device runner.

- **List** (`lw device list [--json]`) — the attached devices each runner
  reports: serial, state, runner id, display name (the runner's
  `describe_device` result when it offers one, §18.2, else its listing's name,
  else the serial), and whether the serial is a profile's persisted device. Read-only; exits 0 with an empty list when
  nothing is attached, non-zero only when no runner is available.
- **Device block** (`lw project set <project> device.stage|device.archive
  <glob>…`, `device.working_dir <dir>`, `device.env.<NAME> <value>`; `lw project
  unset <project> device[.<field>[.<NAME>]]`) — edit the project's device block
  (§18.9) in the working copy, a management operation (§16.9). A glob list
  replaces the previous one; the result is validated like a loaded block and a
  denied environment variable (§17.9) is refused.
- **Select** (`lw device select <serial> [profile]`) — persist the serial as
  the profile's device (§1.8), a management operation writing the working copy
  (§16.9). `--clear` removes it.
- **Named test executables** — `lw test [profile] --target <t> [--target <t>…]
  [--junit <file>] [-- <args>]` runs the named executables per §16.16 (on a
  device when foreign); `<args>` go to each executable (e.g. a test filter).
- **Per-invocation selection** — `run` and `test` accept `--device <serial>`
  (§18.3 rule 1). It is never persisted.
- **Staging control** — `run` and `test` accept `--fresh` (re-stage every
  file, ignoring the sync record, §18.4). `lw device clean [--device <serial>]`
  removes this workspace's staging root from the device (§18.12), then the
  runner's staging base when that left it empty (an empty-directory removal
  only), and clears the host's sync record for that device and workspace,
  saying so.
- **Timeouts** — `run` and `test` accept `--timeout <seconds>` for the device
  program (§18.8). `--query-timeout <seconds>` and `--transfer-timeout
  <seconds>` override the transport timeouts for this invocation (over the
  runner's and core's defaults, §18.8).
- **Log options** — `run` and `test` accept `--log <key>=<value>`, repeatable,
  forwarded verbatim to the device runner over the project's and the launch
  configuration's `device_log` tables (§18.13). The host knows no option names; the runner
  rejects unknown keys or values with an error before anything is staged.
- **Run folder** — each remote run saves `output.log` (the program's output,
  unfiltered; a single combined stream when the connector merges standard
  error), `device.log` (the runner log stream as kept by the runner), pulled
  result files and crash reports under `<build dir>/.device-runs/`; the ten
  newest per ConfigUnit are kept (§18.5).
- **Lock** — device operations wait for the device lock (§18.7);
  `--no-wait` fails fast instead, naming the holder. `lw unlock --device
  <serial>` clears a device lock immediately. `LOOMWORKS_DEVICE_LOCK_DIR`
  relocates the lock directory (§18.7).

Resolution is non-interactive in every host that cannot prompt: ambiguity is an
error listing the candidates and the option that resolves it.

Example (illustrative names):

```
$ lw device list
SERIAL              STATE   RUNNER  NAME
FMR0225108000951    online  ohos    Mate 60 Pro   (device for Debug:ohos-openharmony-arm64-v8a)

$ lw run Debug:ohos-openharmony-arm64-v8a SceneAPITestRunner -- --gtest_filter=Scene.*
lw: building SceneAPITestRunner … done
lw: staging on FMR0225108000951: 3 changed files (1.2 MB), 51 MB archive unchanged
[==========] Running 12 tests from 1 test suite.
…
[  PASSED  ] 12 tests.
$ echo $?
0
```

### 16.35 Descriptions

Every describable item (§1.10) has one **describe** operation. It reads the
description by default, and writes it when given text or asked to clear.
Writing is a management operation (§16.9). It never runs during a build, and it
lands in the working copy under the working-copy model (§2.4).

**Command shape.** `describe` is a sub-command of each item's command group, so
it takes the same operand as that group's other sub-commands:

```
lw project   describe <project>          [<text> | -m <para>... | -F <file> | -F - | - | -e | --clear]
lw config    describe <project> <config> [same]
lw configset describe <set>              [same]
lw profile   describe <profile>          [same]
lw launch    describe <project> <name>   [same]
```

- `lw launch describe` takes the launch as `<project> <name>` or as
  `--project <p> --launch <n>`. The single-operand `[<project>:]<name>` form
  that `launch show` / `set` / `remove` accept is **not** accepted here: a
  following `<text>` operand would be ambiguous with it.

- `<profile>` resolves like every profile operand (§16.3: list number, exact
  key, unique substring). It is **required**. `describe` never defaults to the
  active profile, so a description cannot land on the wrong profile by accident.
- `lw config set <project> <config> description <text>` and
  `lw config unset <project> <config> description` are accepted as well.
  `description` is a generic field of the configuration param grammar (§16.9),
  so they behave exactly like `describe` with `<text>` and `--clear`.
- Item-creating verbs (`project add`, `config add`, `configset create`,
  `profile create`) accept `-m <para>` (repeatable) to create the item already
  described.
- `lw launch add` and `lw launch set` take the description as
  `--description <para>` (repeatable, joined like `-m`). On `set` it replaces
  the whole description. Neither takes `-m`. Everything after a
  launch's command operand is the program's own arguments, where `-m` is
  common (`python -m http.server`), so `-m` there would change what runs.

**Reading.** With no text source and no `--clear`, `describe` prints the full
description (summary, blank line, body) and exits 0. An item without a
description prints nothing on stdout and says `<kind> '<name>' has no
description` on stderr, and also exits 0. A generated configuration prints its
read-only default description (§1.10) and marks it as coming from the project
files. Reading is read-only and allowed in a non-interactive host. `--json`
prints the item as an object instead:

```
{ "kind": "profile", "name": "Debug:ninja-gcc-12",
  "description": "…full text…", "summary": "…", "source": "workspace" }
```

`description` and `summary` are `null` when there is none. `source` is
`"workspace"`, or `"project-files"` for a generated configuration's default.
JSON strings carry the text exactly (JSON-escaped), so scripts get the stored
bytes, not the terminal rendering.

**Text sources for writing.** They follow git, and exactly one is allowed:

| Source | Meaning |
|--|--|
| `<text>` | The whole description, one operand. Newlines inside it (shell quoting) are kept |
| `-m <para>` | Repeatable. Each `-m` is one paragraph, and paragraphs are joined by a blank line. The first `-m` is therefore the summary |
| `-F <file>` | Read the description from a file |
| `-F -`, or a lone `-` operand | Read the description from standard input, to EOF |
| `-e`, `--edit` | Open an editor (below) |
| `--clear` | Remove the description |

Combining two sources, or `--clear` with a source, is a usage error. `-e` may be
combined with `-m`, `-F` or `<text>`, which then pre-fill the editor, as in git.
In every `describe`, `--` ends lw's options: the token after it is the `<text>`
operand, even when it starts with `-`.

**Editor.** `-e` opens `$VISUAL`, then `$EDITOR`, on a temporary file in the
workspace's `.lw/tmp/` (§16.40), removed afterwards. The file
is pre-filled with the current description (or the pre-fill), followed by
comment lines starting with `#` that name the item and explain the format. On
save, the `#` lines are removed (the stored text is never commented) and the
result is normalised (§1.10). If the editor exits non-zero, the edit is aborted
and nothing is written. If neither variable is set, the command is an error that
names the scriptable forms. In a non-interactive host (§16.3: `--no-input`,
`LW_NO_INPUT`, `CI`, or stdin not a terminal), `-e` is an error that names the
scriptable forms. `-m`, `-F`, `<text>` and `--clear` work non-interactively.
Reading standard input with `-F -` is data, not a prompt, so it is allowed under
`--no-input`.

**Writing.**

- The text is normalised (§1.10). If the result is empty, the description is
  **removed**: `""`, `-m ""`, empty stdin and an editor saved empty all clear it,
  exactly like `--clear`. A write that changes nothing writes nothing and says so
  (`(unchanged)` / `… has no description`), then exits 0 (§16.9).
- A description containing a control character other than LF and TAB, or longer
  than 4096 bytes, is refused. It exits 1 and writes nothing.
- A generated configuration is refused, with a pointer to
  `lw config add <project> <name> <generated-config>` (§1.10).
- Describing a `shared` item materialises it (§2.4, implicit cascade on use).
  The publish reminder is printed only when a `loomworks.json` exists and the
  change reaches it, as for every other edit (§16.9). A local-only workspace
  never shows it.

**Display in one-line views.** Every listing and status row that names a
describable item shows its **summary**, dimmed on a colour terminal. This covers
the status overview's profile, configuration set and project rows (§16.18),
`lw profile list`, `lw project list`, `lw config list` and
`lw configset list`. Every such row follows **one layout rule**:

1. identity and fixed-width columns first;
2. then the summary;
3. then any **open-ended list**, which takes the truncation. Examples of such
   a list are a set's project→configuration mappings and a project's
   configuration names.

The summary is fitted as follows:

- **Rows with an open-ended tail** (`lw configset list`, and the status
  overview's configuration-set and project rows):
  - The summaries form one column, as wide as the longest summary shown and
    **at most 36 columns**. Rows without a description leave it blank, so the
    lists after it stay aligned.
  - On a terminal, the list is cut with `…` to the width that remains.
  - When fewer than 16 columns would remain for the summary column, the
    summaries move onto continuation lines beneath their rows, indented and
    capped at 60 columns. The list then stays on the row.
  - When standard output is not a terminal, a listing that prints its
    open-ended list in full (`lw configset list`, and `lw launch list`'s
    `RUNS`) prints the summaries in full too: the column is as wide as the
    longest summary, with no cap and no `…`. The status overview's rows, whose
    lists stay cut, keep the 36-column cap.
- **Rows without an open-ended tail** (`lw project list`, `lw config list`,
  `lw profile list`, the status overview's profile rows):
  - The summary ends the row. Its width is the terminal width (§16.18, the
    same source as other fitted columns) minus the row's other columns and a
    two-column gap, and **at most 60 columns**. When standard output is not a
    terminal, the cap alone applies.
  - When fewer than 16 columns remain, the summary moves onto a continuation
    line beneath the row, indented and capped at 60 columns.
  - A listing whose rows already span two lines (`lw profile list`) puts it at
    the end of the first line.
- **Truncation.** The summary, and the open-ended list it precedes, are
  measured and cut in **display columns** (code points, with wide characters
  counted as two), never bytes. A cut ends in `…`. A summary is never dropped
  silently.

**Launch configurations and targets in one-line views.**
- `lw launch list` follows the layout rule above. `PROJECT` and `NAME` are the
  identity columns, then a `DESCRIPTION` column (the summary column; the header
  appears only when some launch has a description), then `RUNS`.
  - `RUNS` is the open-ended tail: `target:<t>` or the command, then the args.
    On a terminal it is cut with `…` to the remaining width, instead of today's
    fixed 46 bytes. When stdout is not a terminal it is printed in full, and
    so is the `DESCRIPTION` summary (no 36-column cap).
  - The full args are always in `lw launch show`.
- `lw target list` rows (`* <project>:<name> (launch|exe)`) and the status
  overview's and `lw profile show`'s Targets rows end in a bounded kind label,
  so a launch's summary ends the row, fitted as above (at most 60 columns). A
  build target (`exe`) has no description.
- Messages that list candidates, such as an ambiguous `lw run` operand, keep
  their `project:name (kind)` form without summaries.

**Display in detail views.** `lw project show`, `lw config show`,
`lw configset show`, `lw profile show` and `lw launch show` print the **full** description, one
output line per description line, indented under a `description` label. It comes
right after the item's header or identity lines, and a detail view never
truncates it. `lw profile show` also shows its configuration set's summary on
the configuration-set line. `lw config show` no longer lists a description as a
module field. All output follows §16.7 and §17.11.

`lw profile query` is unchanged: its fields are per `(profile, project)` build
facts, and a description is neither per-project nor a build fact. Scripts read
descriptions with `describe --json`. For a launch configuration,
`lw launch describe … --json` reports `"kind": "launch"`, `"project"`, `"name"`,
`"description"`, `"summary"` and `"source": "workspace"`.

`lw launch show <project> <name> --json` prints the launch configuration as one
object, for scripts that need to tell launches apart:
- `project`, `name` and `kind` (`"target"` or `"command"`);
- `target` or `command`, `args` (an array, never joined), `working_dir`, `env`;
- `deploy`, `device`, `device_log` and `debug` when set;
- `description` and `summary` (`null` when absent).

Values are as declared, not expanded. Its human form lists `description` first,
then the fields it prints today, then `deploy`, `device` and `debug`, which it
did not show before.

Example:

```
$ lw profile describe dev-clang -m "Clang debug build with ASan" \
      -m "Use this one for the nightly sanitizer run; needs clang >= 18."
profile 'Debug:ninja-clang-18.1.0' described
`lw publish` to update the shared loomworks.json.   (only when it reaches loomworks.json)

$ lw profile list
* 1  Debug:ninja-clang-18.1.0   Clang debug build with ASan
       set=Debug tools=[ninja-clang-18.1.0]
  2  Release:ninja-gcc-12       Optimised build used for release packagi…
       set=Release tools=[ninja-gcc-12]

$ lw configset list
  Debug              Clang debug, ASan on CI     App→Debug, Lib→Debug
  Release            What CI ships               App→Release, Lib→Release, Tools→R…

$ lw launch describe MyEditor schema-test -m "Editor with the scene JSON schema test data"
launch configuration 'MyEditor:schema-test' described

$ lw launch list
Launch configs — pass PROJECT and NAME to `lw launch show|set`:

  PROJECT     NAME         DESCRIPTION                          RUNS
  MyEditor  editor       Plain editor                         target:MyEditor
  MyEditor  schema-test  Editor with the scene JSON schema t…  target:MyEditor --use-scene-json-sc…
  MyEditor  theme-demo   Theme showcase scene                 target:MyEditor --theme demo

$ lw launch rename MyEditor schema-test scene-schema
renamed launch configuration 'MyEditor:schema-test' -> 'MyEditor:scene-schema'
  default target updated in profiles: Debug:msvc-17, Release:msvc-17

$ lw target
* MyEditor:editor (launch)        Plain editor
  MyEditor:scene-schema (launch)  Editor with the scene JSON schema test data
  MyEditor:MyEditor (exe)

$ lw profile describe 1 --clear
profile 'Debug:ninja-clang-18.1.0': description removed
```

### 16.36 Health scope and areas

*(Proposed — amends §16.31 and §16.33.)* A health run has a **scope** and an
optional **area selection**. Plain `lw health` reports only what concerns the
current workspace (the **relevant** scope); `lw health --all` reports every
check (the **full** scope — the report §16.31 and §16.33 describe), with the
workspace-relevant items still marked. Either scope can be narrowed to one or
more **areas**.

**Areas.** Every health item — a suggestion (§16.31) or an inventory result
(§16.33) — belongs to exactly one **area**, from a fixed, core-owned set that
also fixes the report order:

| Area | Contents |
|--|--|
| `lw` | the running `lw` release and host binary, the update check, the channel override, the plugin registry (inventory categories *lw*, *plugins*) |
| `workspace` | the workspace's own state: a refused working copy (below) and any future workspace-level provider |
| `toolchains` | build-system executables and compilers (inventory categories *build tools*, *compilers*) |
| `cache` | compiler caches: the compiler-cache and cache-compatibility providers (§16.31) and the *compiler caches* inventory category |
| `sdks` | SDK installations (inventory category *SDKs*) |
| `editor` | language servers and debug adapters (inventory categories *language servers*, *debug adapters*) — used only by the editor |
| `launcher` | the repo launcher and pin checks (§16.31 provider #4) |
| `submodules` | the submodule drift report (§16.31 provider #3) |

An inventory result's area follows from its declaration's `category` by the
table above, unless the declaration names an `area` itself (§8.4); an
unrecognized category or area renders under a trailing `other` area. The
inventory `category` keeps its meaning (§16.33): a finer grouping *within* an
area, shown as the label column of the area's lines. A suggestion provider
declares its area when it registers (an item may override it); a provider
registered without one runs under every selection and renders under `other`.
The area names are CLI surface: adding an area is additive, renaming or
removing one is not.

**Relevance.** Relevance is computed over the **whole workspace** — every
profile, not only the active one (with no profiles, every project) — so that
switching the active profile never turns a needed item irrelevant. The
active-profile scope of *required* (§16.33) is unchanged. A **contributor**
(§16.33) is relevant when it is:

- a **module** that some project of the workspace has as its type (a project
  whose module is not loaded makes that module's plugin-registry entry
  relevant, as its requirement already does, §16.33);
- an **SDK provider** of which some profile pins an installation;
- a **language-server inventory companion** whose server some module of the
  workspace names in its `lsp_servers` (§8.4) — or, when none of the
  workspace's modules declares `lsp_servers`, whose declared `languages`
  ([loomworks.nvim `spec/plugin.md` §9.3](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#9-lsp-integration)) intersect the **workspace languages**: the effective languages (§1)
  of every configuration of every project;
- a **debug-adapter inventory companion** whose declared `languages`
  intersect the workspace languages;
- **core** — its `lw` and plugin-registry declarations always; its
  compiler-cache launcher declarations when the workspace has a project whose
  module reports the caching-relevant language (the compiler-cache provider's
  own predicate, §16.31); its SDK-provider declaration under the SDK-provider
  rule above.

A declaration that carries `languages` (§8.4) is relevant only when they also
intersect the workspace languages, whatever its contributor.

An inventory **result** is relevant when it is **required under the whole
workspace** (the §16.33 requirement evaluation over every profile, an
alternative that binds included); or it comes from a declaration relevant as a
whole — the `lw` entry, a matched companion's results, the compiler-cache
launchers; or it is a plugin-registry entry that the workspace uses or that is
**rejected** (a rejected plugin is a problem of the installation, reported
wherever `lw` runs). Every other result of a relevant declaration is
**hidden**: an installation an enumerating declaration found that no profile
uses (another compiler, another toolchain installation, an SDK installation
detected but not pinned), a loaded plugin the workspace does not use.

Every **suggestion** a provider emits is relevant: providers are self-scoping
— they return nothing when their subject is absent (no project with the
caching-relevant language, no pin, no submodule declaration file, no
workspace). A **missing required** item is therefore always relevant: the
relevant scope never hides an actionable item that the full scope shows,
except through an area selection that excludes its area.

**Selection syntax.** `lw health [<area>...] [--all] [--verbose] [--json]`.
Areas are positional, in any order, deduplicated; with none given, every area
is selected. An unknown area is a usage error naming the valid ones — the one
case in which `lw health` exits non-zero, because nothing was checked. Shell
completion offers the areas not yet given plus the flags; `lw help health`
lists the areas, one line each.

**What runs.** Scope and selection decide what is computed, not only what is
printed:

- **skipped** (never probed, never run): in the relevant scope, every
  declaration of a contributor that is not relevant — an unused module's
  executables, the installation enumeration of an SDK provider nothing pins, a
  companion for a server or language the workspace does not use, the
  compiler-cache launchers in a workspace without the caching-relevant
  language; under an area selection, every provider and declaration outside
  the selected areas — so `lw health launcher` makes no network request and
  probes nothing;
- **hidden** (run, not shown): the non-relevant results of a relevant
  enumerating declaration — the scan that finds the compiler a profile uses
  finds the others too; they are counted, not listed;
- **always run** when their area is selected: the local providers (cheap and
  self-scoping), the update check and the channel override (they concern the
  running release, which every workspace uses), and the launcher and submodule
  providers when their subject exists.

Declarations are still **built** for every contributor — building is cheap by
contract (§8.4: no spawn, no scan) — so the hidden count includes the skipped
ones.

**Hidden count.** Without `--all`, the report ends with one line counting what
the relevant scope left out, per area in area order: "N other checks not
relevant here (<area> n, …) — lw health --all" (with the area selection
repeated in the pointer when one was given). A skipped declaration counts
once; a hidden result counts once. The line is omitted when nothing was left
out.

**Outside a workspace** — and with a refused working copy, below — nothing is
relevant but `lw` itself. Plain `lw health` then reports, after the worktree
hint (§16.31), the `lw` area (the running release, the update check, the
channel override, rejected plugins) and the `launcher` area when a pin is
found from the current directory. It probes **no** toolchain, SDK or editor
declaration and ends with "Machine inventory not checked outside a workspace
— lw health --all lists toolchains, compiler caches, SDKs and editor tools."
`lw health --all` outside a workspace is the full machine inventory (§16.33,
no required split), grouped by area. Nothing is cached in either case
(§16.31).

**Refused working copy.** When the workspace's working copy is refused
(§17.4), health does not stop at the refusal the way a workspace-requiring
command does: it reports an **actionable** `workspace` item — title "working
copy not trusted (.lw/user.json <not signed by this machine |
modified outside loomworks>)", remedy "review and trust it: lw trust (or
discard it: lw trust --discard; lw help trust)" — and continues as outside a workspace (nothing of the refused file is read,
§17.4; nothing is cached). A trusted workspace has no `workspace` item.

**Rendering.** The report is, in order:

1. the heading (workspace name and root) or the worktree hint;
2. the **actionable** items of every selected area, each ending with its area
   in brackets (`* No compiler cache found  [cache]`) — still first and still
   the only `*` bullets, so they match the `N suggestions` count (§16.31);
3. one **section per selected area**, in area order, headed by the area name,
   holding that area's informational items (`-`) and then its inventory lines.
   An area with nothing to show is omitted, except that an explicitly selected
   area prints "nothing to report". The loaded plugins the workspace uses
   are one line ("plugins + N loaded (<names>)"); a rejected or missing one
   gets its own line. The `lw` section always starts with the
   release line. Required entries come first; a relevant entry that only
   non-active profiles need is marked like a non-required one (`+`, `-`, `?`)
   and names them ("- other profiles: asan"); `x` stays reserved for missing
   **required**;
4. in the full scope, each area's non-relevant entries follow its relevant
   ones, compacted to one line per inventory category under "not used here"
   (`--verbose` lists them one per line with locations), so relevance stays
   visible in `--all`;
5. the hidden-count line (relevant scope only).

**Exit status.** Unchanged: `lw health` exits 0 whatever it finds (§16.31,
§16.33); only a usage error exits non-zero. There is still no check mode. A
hidden item contributes to no count — not the `summary`, not the passive
`N suggestions` count; should a check mode be added later, it considers the
shown items only.

**Machine-readable output.** `--json` follows the same scope and selection as
the text report. Its document gains, additively and without a `schema` bump
(§16.33):

- `scope` — `"relevant"` or `"all"`;
- `areas` — the selected area names, present only when a selection was given;
- on every suggestion, `area`; on every inventory entry, `area`, `relevant`
  (boolean) and — for a relevant entry that only non-active profiles need —
  `used_by` (those profiles/projects, never compacted);
- `hidden` — `{ <area>: count }`, the hidden-count line's figures, present
  only in the relevant scope and only when something was left out.

`summary` counts what is **in the document** (so a script need not recount
what it received). `summary.required_missing` is the same in both scopes,
since a missing required entry is always relevant — unless an area selection
excludes its area. A consumer that needs every entry uses `--all --json`.

**Caching.** A health run still never reads the health cache (§16.31). A tier
is written only when this run computed it **completely**, and is otherwise
left as it was:

- the **local tier** when the `cache` area was selected (its providers ran);
- the **network tier** when the `lw` area was selected (the update check ran);
- the **inventory tier** when no area selection was given — the full scope
  writes every result, as before; the relevant scope writes the results of
  the relevant declarations together with the **contributors it probed**. An
  area-selected run writes no inventory tier.

A passive collect evaluating a partial inventory tier (§16.33) reads a
requirement whose contributor that tier did not probe as **not checked** —
neither missing nor counted — so a project added since the last health run,
of a module nothing probed, never produces a false "not found"; the next
`lw health` probes it (it is relevant then). A tier with no contributor list
was written by a full probe. The inventory key version (§16.33) is bumped with
this change, so a tier recorded under the old meaning is not trusted by a new
reader, nor a partial tier by an old one (it then counts nothing until the
next health run).

**Plugin contract.** The relevance inputs are optional, static and additive: a
declaration's `area` and `languages` (§8.4), a module's `lsp_servers` (§8.4),
an inventory companion's `languages` ([loomworks.nvim `spec/plugin.md` §9.3](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#9-lsp-integration)). A plugin that declares none keeps
working — its module declarations are relevant whenever the module is used; a
companion without `languages` that no module names is shown only in the full
scope. None of them bumps `api_versions` (§8.0). Modules and SDK providers
contribute to health only through declarations and requirements; the
suggestion-provider registration (§16.31) is core-internal and not a plugin
contract.

**Editor.** The editor has no health rendering of its own (§16.33); its status
page's count reads the cache through the passive collect (§16.31,
[loomworks.nvim `spec/plugin.md` Part II](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#part-ii-ui) §1.1), which this section changes only through the not-checked
rule above. Scope and area selection are CLI concerns; the providers and the
relevance evaluation are host-neutral, so a future editor rendering applies
the same rules.

```
Example — a cmake workspace on Windows: profiles `dev` (active; Ninja + MSVC,
projects app and lib) and `asan` (Ninja + clang-cl); a version pin and three
submodules; meson, typescript and shell modules, an SDK provider and a
js-debug companion installed but unused.

$ lw health
loomworks health - myapp  (C:\src\myapp)

* No compiler cache found                                           [cache]
  install sccache, then opt in for MSVC-style compilers (lw help cache)

lw
  lw 0.1.39  C:\Users\me\.local\bin\lw.exe
  - update check skipped - offline or release server unreachable
toolchains
  build tools  + cmake 3.30.2             C:\Program Files\CMake\bin\cmake.exe  - dev (2 projects)
               + ninja 1.12.1             C:\tools\ninja.exe  - dev (2 projects)
  compilers    + MSVC 14.40 (VS 2022)     C:\Program Files\Microsoft Visual Studio\2022\Community  - dev (2 projects)
               + clang-cl 18.1.8          C:\Program Files\LLVM\bin\clang-cl.exe  - other profiles: asan
cache
  compiler caches  - sccache   not found (lw help cache)
                   - ccache    not found (lw help cache)
editor
  language servers  + clangd 18.1.8       C:\Program Files\LLVM\bin\clangd.exe
                    - qmlls               not found (install Qt's qmlls, or set type_config.qmlls)
  debug adapters    + codelldb 1.10.0     (Mason)
                    - cppdbg              not found (:MasonInstall cpptools)
launcher
  - launcher: lw 0.1.39 pinned; lw.sh / lw.cmd current, modes and line endings ok
submodules
  - submodules: 3 in sync with their recorded commits

14 other checks not relevant here (lw 5, toolchains 7, sdks 1, editor 1) - lw health --all

$ lw health --all
  (the same sections, each followed by what the workspace does not use:)
lw
  lw 0.1.39  C:\Users\me\.local\bin\lw.exe
  - update check skipped - offline or release server unreachable
  plugins  + 3 used here - not used here: + 5 loaded
toolchains
  ...the relevant lines above...
  not used here:
  build tools  - make - - meson - + node 20.11.1 - + npm 10.2.4
  compilers    + gcc 13.2.0 - + clang 18.1.8 - + MSVC 14.29 (VS 2019)
sdks
  not used here:
  SDKs  + HarmonyOS SDK 5.0.0
editor
  ...the relevant lines above...
  not used here:
  debug adapters  - js-debug

$ lw health toolchains
loomworks health - myapp  (C:\src\myapp)

toolchains
  build tools  + cmake 3.30.2             C:\Program Files\CMake\bin\cmake.exe  - dev (2 projects)
               + ninja 1.12.1             C:\tools\ninja.exe  - dev (2 projects)
  compilers    + MSVC 14.40 (VS 2022)     C:\Program Files\Microsoft Visual Studio\2022\Community  - dev (2 projects)
               + clang-cl 18.1.8          C:\Program Files\LLVM\bin\clang-cl.exe  - other profiles: asan

7 other checks not relevant here (toolchains 7) - lw health toolchains --all

$ cd C:\tmp
$ lw health
loomworks - no workspace here.

  lw init    start a workspace here

* Update available                                                  [lw]
  0.1.39 -> 0.1.40 on the stable channel
  lw self-update

lw
  lw 0.1.39  C:\Users\me\.local\bin\lw.exe

Machine inventory not checked outside a workspace - lw health --all lists
toolchains, compiler caches, SDKs and editor tools.
```

### 16.37 Release notes

*(Proposed.)* Every release carries its own **release notes** — a
human-written account of what changed, per version — and the runner shows
them **offline**, from the release it is running. They reach the user two
ways: on request (the release-notes command) and once on the first
interactive run after an update the user was not told about (the **upgrade
notice**). Neither ever prompts, fetches anything, or changes an exit status.

**Source of truth.** The notes are one file at the root of the source tree,
`CHANGELOG.md`, newest first: an optional **Unreleased** entry, then one entry
per **full release**. A pre-release has no entry of its own: its changes are
the Unreleased entry of the tree it was cut from, and they become the next full
release's entry when that release is cut (*Release pipeline*, below). The file
is written for people — it renders as ordinary Markdown — but is held to a
strict grammar so that the runner, the release pipeline and the test suite read
it identically:

- anything before the first entry heading (title, introduction, comments) is
  preamble and is ignored;
- an entry starts at a level-2 heading: `## Unreleased` (at most one, and only
  as the first entry) or `## <version> - <YYYY-MM-DD>`, where `<version>` is a
  full release version (no pre-release suffix);
- an entry opens with a **summary** — one short paragraph saying what the
  release is about in a sentence or two (required for a released entry);
- then **sections**, each a level-3 heading from a fixed set, at most once per
  entry, in this order: `Breaking`, `Upgrade notes`, `Added`, `Changed`,
  `Fixed`, `Security`, `Removed`;
- a section holds **items**, each a `- ` bullet whose continuation lines are
  indented by two spaces. An item is one change, ending in the number of the
  change request that delivered it when there is one (`(#79)`);
- the text is ASCII only (host-level code prints it, §16.7), has no control
  characters, and uses Markdown only for `code spans`;
- released entries are in strictly descending version order; no version
  appears twice.

The test suite validates the file against this grammar, so a malformed entry
fails the change that introduces it, not the release. `Breaking` and
`Upgrade notes` are what a reader must act on; the short forms below surface
them, while the other sections appear in the full notes only.

**Baking.** Every release executable embeds the notes file verbatim, covered by
its content hash (§16.12) — so the notes a user reads are exactly the verified
release's, and showing them needs no network. (The transitional bundle, §16.14,
carries the same file for older hosts.) The whole history is carried (tens of
kilobytes at most); nothing is truncated. The development facility (§16.11)
reads the file from its working tree. A build that carries no notes file
reports that release notes are not available in this build, exit 1. The reader
and the renderer are pure functions over the file's text — no filesystem,
process or editor access — so one implementation serves the release-notes
command and the upgrade notice.

**Visible entries.** The version whose notes are current is the running
executable's embedded release version (§16.11; in pinned context, the
pinned release). A development source has none. The entries **visible** to a
run are:

- running a full release `R`: the released entries with version `<= R`;
- running a pre-release of `R` (e.g. `R-beta.2`): the released entries with
  version `<= R` (which may already include `R`'s own entry), preceded by a
  non-empty Unreleased entry presented under the running pre-release's version;
- a development source: every entry, a non-empty Unreleased entry first.

**Command.** `lw release-notes [<version> | --since <version> | --all | -n <N>]
[--json]` prints release notes. It needs no workspace and works outside one.

| Form | Shows |
|--|--|
| (none) | the three newest visible entries |
| `<version>` | exactly that entry (a leading `v` is accepted) |
| `--since <version>` | every visible entry newer than `<version>` — what changed after it |
| `--all` | every visible entry |
| `-n <N>` | the `N` newest visible entries (`N >= 1`) |

At most one selection form may be given; a second one, a malformed version, or
`N < 1` is a usage error (exit 2). A `<version>` without an entry is an error
(exit 1) that points at `--all`. `--since` a version at or above the newest
visible entry prints that nothing is newer, exit 0. The default is stateless —
the same output on every machine running the same release; "what changed since
I last looked" is the upgrade notice's job, and `--since` spells it
explicitly. When visible entries older than those shown exist, a last line says
how many and how to see them (`lw release-notes --all`).

Rendering follows §16.7: notes are printed as text, never as control
sequences. On a terminal they are wrapped to the terminal width (at most 100
columns) and use the runner's usual coloring; when standard output is not a
terminal nothing is wrapped, colored or cut — each item is one line, in full —
so the output can be piped or captured. `--json` prints one document instead:

```json
{
  "schema": 1,
  "running": "0.1.40",
  "entries": [
    {
      "version": "0.1.40",
      "date": "2026-09-30",
      "unreleased": false,
      "summary": "...",
      "sections": [ { "name": "Added", "items": ["...", "..."] } ]
    }
  ],
  "more": 11
}
```

`running` is null for a development source. An Unreleased entry has `version`
set to the running pre-release's version (null for a development source),
`date` null and `unreleased` true. `more` counts visible entries not shown.
An item's text is its lines joined by single spaces, Markdown as written.

The command documents itself (`lw help release-notes`, §16.7), follows the
unknown-option rule (§16.7), and its completion offers its options and the
versions the notes know.

**Last-seen version.** The runner remembers, per user, the newest release whose
notes the user has been pointed at — the **last-seen version**, kept in the
per-user data directory. It is only ever raised, never lowered, and it is
recorded when the release-notes command prints notes as text and when the
upgrade notice is shown. Failing to read or write it is silent.

**Upgrade notice.** A command run by the installed release executable — acquired
by self-update or installation, not pinned (§16.21) — whose running version is
newer than the last-seen version prints **one line** to standard error before
the command's own output, then records the running version as seen:

```
lw: updated 0.1.39 -> 0.1.40 - see what's new: lw release-notes --since 0.1.39
```

The notice is shown only when standard error is a terminal and the run is
interactive (§16.3's non-interactive switches); a redirected, captured or
non-interactive run shows nothing and records nothing, so the notice waits for
the next interactive run. The release-notes command (which records instead),
help, completion, and the host commands never show it. It never changes the
command's output or exit status. With no last-seen version recorded yet (an
installation that predates the notice), the newest older release directory left
by an earlier installation stands in for it (transitional, §16.14); with neither,
the running version is
recorded without a notice — a first installation has nothing to announce. A
pinned run never shows the notice: the pin chose that version, and pin
upgrades point at the notes themselves (§16.24).

The notice is silenced — nothing printed,
nothing recorded — by the `release-notes` setting set to `off`, or by the
`LOOMWORKS_RELEASE_NOTES` environment variable set to `off`, `0` or `false`
(which takes precedence over the setting). The release-notes command is never
silenced.

**Old hosts** (transitional, §16.14). Under a host released before
self-contained executables, the transitional bundle provides the command and
the notice.

**Release pipeline.** Each change adds its items to the Unreleased entry.
Cutting a **full release** renames Unreleased to that release's heading
(`## <version> - <date>`), gives it its summary, and leaves an empty
`## Unreleased` above it. The release pipeline enforces this before anything
is published: a full-release tag whose version has no entry, whose entry lacks
a summary or items, or whose tree still has items under Unreleased, fails the
release with a message that names the file, what is missing, and the exact
heading to add. A **pre-release** tag needs no entry of its own; when its
Unreleased entry is empty the pipeline warns but does not fail. The release's
published description is generated from the same text: the release's entry for
a full release; for a pre-release, its Unreleased entry, or a line saying that
none was written.

**Modules and SDK providers.** These notes cover the core release only.
Separately distributed modules and SDK providers (§16.20) keep their own; the
grammar and reader are reusable for a per-module notes file, but the runner
does not show module notes yet.

### 16.38 Discoverability

Every **everyday** operation of the runner is discoverable from the runner's
own inline output — the status overview, usage errors, the line an operation
prints when it finishes, and empty listings — without first reading help.
Everyday means the path from an empty directory to a first build and its daily
use: initialising a workspace, adding a project, mapping a configuration set,
creating, selecting and removing a profile, building, running, testing,
cleaning, resetting, health, pulling and creating a worktree, publishing, and
describing an item. **Advanced** options (wrappers, machine-readable output,
transport timeouts, disambiguation flags, …) MAY be reachable only through
help. The rules:

- **The overview carries the index.** The status overview's command footer
  (§16.18) names the everyday commands; outside a workspace it points at the
  command index (§16.18).
- **Next step.** An operation that creates or initialises an item and leaves
  the user one step short of building ends by naming the next step's command:
  initialising a workspace names adding a project; adding a project or a
  configuration names mapping it into a configuration set and how to list the
  configurations to map; creating a configuration set names creating a profile
  from it; creating a profile names building it and making it the active
  profile (unless it was activated). Where an operand must be chosen from a
  listing (a toolchain, a configuration), the hint names the listing command.
- **Empty states.** An empty listing or an empty overview section names the
  command that fills it, as in the previous rule. An empty saved-test-target
  listing and an empty test plan report (§16.16) name the saved-test-target
  add (§16.9).
- **No dead ends.** A hint names only a command that acts on its subject as
  printed. A hint about a profile that is not the active one names that
  profile explicitly rather than an operand-less form that would act on the
  active one. After a profile is removed, its build directories are no longer
  any profile's; the hint names the reset that also covers such directories
  (§16.30) and says that it resets every profile.
- **Descriptions.** The single-profile view (§16.18) of a profile with no
  description offers the describe operation (§16.35) once, as a hint line.
- **Quiet where output is consumed.** Hints are secondary guidance, rendered
  as the overview renders its hints (dim on a terminal). They never appear in
  machine-readable output (`--json`, queries, `--print`), and the completion
  line of a build, test or run carries none — those are read by CI and scripts,
  and the overview's footer already names them.
- **The help index is complete.** The command index (`lw help`) lists every
  command (the host-level ones included) with every sub-command it accepts,
  and lists the topics that are not commands. Every option a command accepts is
  documented in that command's help topic, its short spelling included; only a
  pure alias of a documented command or sub-command, an option accepted
  solely for compatibility as a no-op, and a hidden test-only option its own
  section keeps out of `--help` (`lw daemon run --private`, §19.10 "Tests"),
  MAY stay undocumented. A usage error that
  lists a command's sub-commands lists all of them.

### 16.39 Configuration export and import

The working copy (§2.2) is machine-local and signed for one machine (§17.3), so
it cannot be copied to another computer, and a working-copy pull (§16.25) reads
only a source signed on the same machine. **Export** and **import** carry a
workspace's configuration to another machine in the one portable form the
system already has: the published-snapshot format (§2.1).

#### Export

Export is **read-only**: it prints the workspace's configuration in the
published-snapshot format and writes no workspace file. It never changes an
item's intent (§2.4), the published baseline, the working copy, the build cache
or any signature. It is not part of a build and needs no toolchain detection.

**What is exported.** Export runs the **same serializer** a publish (§2.4
Saving) runs, over a different item set:

- **Full export** (the default) serializes the workspace as if **every** item
  carried the intent `local+shared`. Every project, configuration, configuration
  set and profile in the workspace is included, whatever its intent: `local`
  items, `local+shared` items, and `shared` (reference-only) items that live only
  in the published snapshot. It is the complete configuration the workspace
  works with, not only the part shared with collaborators.
- **Published export** (an explicit flag) serializes exactly the effective-intent
  closure (§2.4) — byte for byte what a publish would write now. It is a preview
  of a publish that writes nothing.
- An option to **leave out profiles** restricts either form to configuration
  sets and projects, the portable unit (§2.4). A configuration set that a left-out
  profile alone would have pulled in by the closure rule stays out of a
  published export too.

The serializer's own rules apply unchanged, so whatever the published snapshot
never carries is never exported:

- **Machine-local working-copy state** is excluded: the active-profile
  selection (§4.2), per-profile device selections (§12), profile fill values for
  blank variables (§1.3.1), declared toolchain installations (§10), language-server
  option overrides, debugger-adapter mappings, and the intent map. The workspace
  name is included when set, as on publish (§2.2).
- **Module-generated configurations** (that the user has not overridden) and
  **source-missing** configuration stubs are excluded; generated configurations
  are produced again by the receiving machine's module.
- **Projects known only from the build cache** (orphaned, §3) are excluded.
- **Projects of an unknown or rejected type** (§8.0) are included verbatim, like
  any other project.
- **Program-bearing fields** (§17.6) are included. That includes values held
  back from the model because they came from the published snapshot: they are
  written back at their place exactly as a publish does (§17.6).
- **Descriptions** (§1.10), launch configurations, deploy steps, variables and
  device blocks are part of their items and are exported with them.
- Items flagged **removed upstream** (§2.4) are included. They are the user's
  items whatever upstream did.

**Format.** The output is the deterministic encoding of §2 (sorted keys,
two-space indentation, trailing line feed). A full export of a workspace whose
items all have intent `local+shared` is byte-identical to the file a publish
writes. There is one exception: a DEL character or a C1 control character in a
string is written as a JSON `\u` escape. The decoded value is the same, but no
such byte ever reaches a terminal raw (§16.7). The output never carries a
signature.

**Destination.** By default the JSON goes to **standard output**. Standard
output then carries only the JSON, so redirecting it produces a file a reader
can parse. An output option writes it to a named file instead (`-` names
standard output). The file is written atomically. An existing file is replaced,
and its parent directory must already exist. Export **refuses**, writing
nothing, to write to the workspace's own published snapshot. It also refuses any
path inside the workspace's `.lw/` directory. The comparison is on resolved
paths with a separator boundary (§15 invariant 3's prefix rule). Writing the
published snapshot is what publish is for, with its baseline update (§2.4). A
`.lw/` file is machine-signed state (§17.3) that an export must never
overwrite.

**Reporting.** Export reports what it exported in one line: the item counts,
and how many program settings (§17.6) the output carries. With a program
setting present, the line adds that importing (below) is how they come into
effect on the receiving machine. When the output goes to standard output, this
line goes to standard error. When it goes to a file, the line goes to standard
output and names the file. An empty result is not an error: export prints it
(an object with an empty `projects` table) and the report says there was
nothing to export.

#### Import

Import is an **explicit management write** (§16.9). It **replaces** the
workspace's working configuration with the content of an export (any file in
the published-snapshot format; `-` reads standard input). It is never part of a
build.

**What is replaced and what is kept.** The working copy's projects,
configuration sets (with their descriptions), profiles (with their default
targets) become exactly the imported ones. An item absent
from the import leaves the working copy. Import does not merge (contrast pull,
§16.25). The machine-local state that an export never carries is **kept**,
because the file cannot carry it back:

- declared toolchain installations, language-server option overrides and
  debugger-adapter mappings stay as they are;
- the active-profile selection, device selections and profile fill values stay
  for every profile whose key the import still contains;
- they are dropped for profiles that the import removes.

**The workspace name** is kept: the workspace's current name, wherever it comes
from (the working copy, the published snapshot, or the directory), stays as
it is, and an import that keeps it does not pin a name that was the
directory's into the working copy. A **take-name** flag adopts the export's
name instead (an export without a name leaves the current one). The summary
names the outcome: when the names are equal, that the name is unchanged; when
they differ and the name is kept, the kept name, the export's name, and the
flag that would adopt it; with the flag, the old and new name.

When the active profile is dropped, the workspace has no active profile
afterwards, and the report says so.

A current working copy that is **refused** (§17.4: not signed by this machine,
or its signature does not match) holds no machine-local state that import may
keep: an untrusted file is never read. Import then replaces it **unread**:
nothing of it is carried over (no active profile, device selections, fill
values, toolchain installations, language-server options or debugger-adapter
mappings), and its content is used for nothing else either. The backup below
is still taken, so the file stays recoverable byte for byte.

**Intent of imported items.** Import publishes nothing and leaves the published
snapshot untouched. An item's identity is its project key, `(project,
configuration)` name, set name or profile key. Each imported item receives:

- its **current intent**, when the current working copy already holds an item
  of the same identity (with intent `local` or `local+shared`). Intent is
  sticky (§2.4), and an import does not change what the user chose to share;
- otherwise the intent the item would get on a first load of this workspace:
  `local+shared` when the current published snapshot holds an item of the same
  identity, `local` otherwise.

These rules hold for profiles too. A round trip on one machine (export, then
import of that export into the same workspace) therefore keeps every intent.
On another machine, whose working copy does not hold the items, the presence
rule applies. A publish right after an import never removes a published item
that the import carries, unless the item's kept intent was already `local`:
items already published are updated to the imported content (shown as
modified, §2.4), and new items stay private until published by name. Published
items absent from the import are no longer in the working copy. They remain
visible as `shared` reference-only items, and use materializes them again (§2.4
implicit cascade). A refused working copy (above) holds no items, so the
presence rule applies to every item. The global create-intent options override
both rules:

- the share option makes every imported item `local+shared` except profiles,
  which keep the rules above (§2.4 profile exception). The next publish then
  writes the imported configuration as the shared one.
- the private option makes every imported item `local`.

Whenever the published snapshot exists and the next publish after the import
would remove items from it (with the private option, every published item the
import carries), the summary says how many and names them. Without a published
snapshot, or when nothing would be removed, it says nothing about publishing.

**Validation first.** Before anything is written, the input is decoded and
loaded **in memory** through the same path a workspace load uses. That covers
the published-snapshot validation, the per-configuration merge with the current
published snapshot (§2.4), and deserialization into the model (§1). Any error
the load would report as fatal is fatal to the import, and the import then
changes nothing. Warnings the load would give, such as a project directory that
does not exist on this checkout or an unknown project type, are printed and do
not stop the import. A **working copy** (it carries the working-copy version
marker or a signature member) is refused with a message. It is not an export:
on the same machine, pull carries it (§16.25), and on another machine the source
must export it.

**Trust.** Import writes the content into the signed working copy (§17.5), so
the program settings in it are honoured from then on (§17.6). That is why
importing is an **explicit act of trust** in the content, made with the same
review that trusting a working copy uses (§17.4). Before writing, import prints:

- a **summary** of what changes. Nothing an import resets or changes goes
  unmentioned:
  - per item kind, the count before and after with the names added, removed
    and changed;
  - the workspace name: unchanged, kept while the export names another (with
    the flag that would adopt it), or changed by the take-name flag;
  - every **intent change** of an item the workspace already has, with its
    kind, name, and old and new intent (for example under the private option,
    or a reference-only item that becomes `local+shared`);
  - the **active profile**, once: kept, cleared and why (the import does not
    contain it, or the working copy is replaced unread), or — when none was
    active before — that it stays none. The program-settings review below
    does not repeat it. After an import with no active profile,
    the hint to select one does not suggest that one was lost unless the import
    cleared it;
  - the device selections and fill values dropped with the profiles that the
    import removes;
  - when the current working copy is refused, that it is replaced unread with
    its backup kept, and that none of its machine-local settings is carried
    over;
  - the published items that will remain only as reference-only items, and the
    items the next publish would remove from the published snapshot (above);
  - the configurations whose build directories no profile will use any longer;
- the **program settings** in the imported content, in the review format of
  §17.4. Those that the current working copy does not already hold with the
  same value are marked as new.

Import then asks for confirmation. A confirmation flag skips the prompt. A
**preview** flag prints the same summary and review, writes nothing — no
`.lw/` file, the build cache included (an unsigned one is left as it is,
§17.4) — and exits 0. Without the confirmation flag, import refuses in three cases: in a
non-interactive host (§16.3), when its input is standard input (there is no
terminal left to answer on), and when the answer is not yes. A refusal changes
nothing, names the flag, and exits 1.

A **refused** current working copy (§17.4) does not stop an import: the preview
always works, and a confirmed import replaces the file unread (above). Its
content is never read, never shown and never signed; the review compares the
imported program settings with nothing, so all of them are marked as new. Import
into a workspace with **no** working copy is allowed and creates one. Any other
reason the workspace cannot be loaded (a refused build cache, a file with a newer
schema, a working copy that is signed but structurally invalid) still refuses
the import with that reason's own message. Import needs a workspace, as every
workspace command does (§1.1). Outside one, it names workspace initialization.

**Backup.** Before replacing an existing working copy, import keeps a byte-exact
copy of it next to it, named with the import's local time:
`.lw/user.json.<YYYYMMDD-HHMMSS>.bak`. The signature does not bind
the file's name or the workspace root (§17.3), so copying the backup back over
the working copy restores it on this machine. The report names the backup and
gives that copy as the way to undo. If the backup cannot be written, the import
stops before changing anything. Import never deletes or prunes these backups.

**Writing.** The new working copy is written through the same atomic, signed,
stale-guarded path as every management write (§2.3, §2.7, §17.5). For a working
copy replaced unread, the bytes import found on disk are its baseline for the
stale guard: the import is refused if that file changed after import looked at
it. Until the import writes, nothing else in the command may save the working
copy over the unread file. Import touches **no build
state**: the build cache, build directories and their locks are left as they
are. A configuration that keeps its `(project, configuration)` identity keeps its
build directory and state. Whether its next build reconfigures follows the
normal staleness rules (§16.4). A build directory that no remaining profile
uses becomes orphaned build state, exactly as after removing a profile. The
report then names the reset that also covers such directories (§16.30) and
says that it resets every profile (§16.38). Import deletes nothing.

**Concurrent editor.** An editor host that is live on the workspace picks the
new working copy up like any other external change to it (§2.4 External
changes). The file is signed by this machine, so the change is merged, not
refused. An import is a working-copy save like any other (§2.7). If the working
copy changed on disk after import read it, for example because the editor saved
while the review was on screen, the import is **refused** before its backup is
taken. Nothing is written, the working copy is reloaded, and the refusal asks
for the import to be run again.

**Report.** After writing, import reports the imported counts, the backup's
path, and the resulting active profile. When the import changed an item that
reaches the published snapshot (§2.4 effective intent), it also names publish.

#### Transfer without import

An export is also a valid published snapshot. Saving it as the receiving
checkout's published-snapshot file is enough for a machine to read it: the
working copy folds it in as an external change (§2.4), and its items appear as
`shared` items that use materializes. This path changes a file that is usually
committed. The receiving machine also **ignores** the program settings in it
(§17.6) until they are copied into its working copy. Import is the documented
transfer. This path is the fallback for a lw that has no import.

#### Discoverability

Export and import are not everyday operations (§16.38). They are documented in
the command index and in their own help topics. Inline hints point at them in
three places:

- the help for publish names export as the way to see what a publish would
  write, or to carry the configuration to another machine;
- the help for pull names export and import for another machine;
- a pull whose source working copy is not signed by this machine, which is the
  usual sign that it was copied from elsewhere, adds that line too.

### 16.40 Per-user state outside the workspace

*Status: implemented — the moves into the workspace (#121); housekeeping,
`lw cleanup` and the host's last-use update (#122).*

What a workspace's own operations produce lives **inside the workspace**, under
`<root>/.lw/`. Outside the workspace, `lw` keeps only the per-user state
listed in this section. Every item is **bounded**, and every transient item an
interrupted process can leave behind (a crash, a kill, a power loss) is
**self-healing**: the next `lw` run removes it (housekeeping, below), and
`lw cleanup` removes it on request. No other location outside the workspace is
written, and nothing outside the names listed here is ever removed.

**Locations.**

- `<data>`: the per-user data directory, `%LOCALAPPDATA%\loomworks` on
  Windows, else `$XDG_DATA_HOME/loomworks` or `~/.local/share/loomworks`.
  `LOOMWORKS_DATA_DIR` overrides it.
- `<config>`: `%APPDATA%\loomworks`, else `$XDG_CONFIG_HOME/loomworks` or
  `~/.config/loomworks`.
- `<cache>`: the tool cache directory, `%LOCALAPPDATA%\loomworks\cache` on
  Windows, else `$XDG_CACHE_HOME/loomworks` or `~/.cache/loomworks`.
- `<run>`: the POSIX per-user socket directories of §19.7.
- `<tmp>`: the operating system's temporary directory (`%TEMP%` on Windows).
- `<exe>`: the installed `lw` binary.

**Kept.** Each item is bounded as stated. Housekeeping never removes one,
except where the last column says so.

| Item | Bound | Removed by |
|---|---|---|
| `<config>/config.json` | one file | the user (`lw settings`) |
| `<data>/trust.key` | one key (§17.2) | never |
| `<cache>/tools.json` | one file; one entry per module type (§16.43) | rewritten by a tool scan |
| `<data>/release-notes-seen` | one line (§16.37) | never |
| `<data>/modules/<name>/` | the installed modules (§16.20) | module removal |
| `<data>/exe/<sha256>/lw` (`lw.exe` on Windows) | the cached release executables (§16.13, §16.23), one per content hash | `lw cleanup --all`, once unused for 30 days |
| `<data>/daemon/` | an empty directory, the daemon's working directory (§19.10) | never |
| `<data>/device-locks/<serial>.lock` | one per device, while an operation on it runs (§18.7) | its holder; housekeeping once the holder is provably gone |
| `<data>/device-locks/<serial>.leftover` | one per device with a program left running on it (§18.7) | the run that stops the program; never housekeeping |
| `<run>/<hash>.sock` | one per running daemon (§19.7) | the daemon; housekeeping once stale |
| `<data>/.housekeeping` | one empty stamp file | never |
| `<exe>` | the binary | the user |

**Transient.** These exist only while an operation runs. One that is still
there afterwards was left by an interrupted process: a **leftover**. A
leftover is removed once it is older than the age given, by modification time
(a time in the future counts as recent).

| Leftover | Made by | Removed when older than |
|---|---|---|
| `<data>/exe/<sha256>.<pid>.<nonce>.dl` | acquiring a cached executable (§16.13) | 24 hours |
| `<data>/.dl-<ver>.zip`, `<data>/.stage-<ver>/`, `<data>/pinned/.dl-<sha256>-<ver>.zip`, `<data>/pinned/.stage-<sha256>-<ver>/`, `<data>/pinned/lw-<ver>-<asset>.dl` | bundle provisioning by a release before self-contained executables | 24 hours |
| `<data>/.trash-<nonce>/`, `<data>/pinned/.trash-<nonce>/` | `lw cleanup --legacy` (below) | any age |
| `<data>/modules/.dl-<name>.zip`, `<data>/modules/.stage-<name>/` | module installation (§16.20) | 24 hours |
| `<data>/release-notes-seen.tmp`, `<data>/release-notes-seen.tmp<digits>` | recording the seen release (§16.37) | 24 hours |
| `<data>/device-locks/<serial>.leftover.tmp.<pid>`, `<data>/device-locks/<serial>.lock.reclaim.<nonce>` | device-lock writes and reclaims (§18.7, §19.5) | 24 hours |
| `<cache>/tools.json.<pid>.<nonce>.tmp` *(from step 5r)* | writing the tool cache (§16.43) | 24 hours |
| `<tmp>/lw_vcvars_<arch>_<16 hex digits>.bat` (Windows) | the MSVC environment probe | 1 hour |
| `<run>/<hash>.sock.reclaim.<nonce>` | removing a stale socket (below) | 1 hour |
| `<exe>.new` | host self-update (§16.32) | 24 hours |
| `<exe>.old` (Windows) | host self-update (§16.32) | any age (it cannot be removed while it still runs) |

`<exe>.new` and `<exe>.old` are looked for only beside a running release
executable: not in the editor, and not beside a runtime that runs a source
tree through the development facility (§16.11).
`<exe>.old` only on Windows: elsewhere the binary is replaced in one rename,
and an `<exe>.old` is the user's own (a rollback copy, say) and stays.

**Legacy locations.** Earlier versions kept the following outside the
workspace. This version keeps them inside it (below), and removes what earlier
versions left behind:

| Leftover | Removed |
|---|---|
| `<data>/daemon/logs/<16 hex digits>.log`, `<data>/daemon/logs/<16 hex digits>.log.1` | by housekeeping when unmodified for 30 days; by `lw cleanup` at any age |
| `<root>/.nvim/loomworks.daemon.lock`, `<root>/.nvim/loomworks.daemon.json` | as a reclaimer would (§19.5): the lock once its holder is dead, the handle once it names a gone process of this host and no live holder has the lock (§19.6 "Legacy files") |
| `<root>/.nvim/loomworks.daemon.log`, `<root>/.nvim/loomworks.daemon.log.1` | while the legacy lock is absent or its holder is dead: by housekeeping when unmodified for 30 days; by `lw cleanup` at any age |
| `<tmp>/lw-test-<hex>.xml` | when older than 24 hours |
| `<tmp>/lw-describe-<hex>.txt` | when older than 7 days |

These are exact regular files directly in a `.nvim` that is a real directory of the root; another slot's `loomworks.daemon-<S>.*` files, and every other file of `.nvim/`, are never among them (§16.44 *Deletion*).

**Legacy code directories.** Releases before self-contained executables kept
their code in directories outside the executable. A self-contained host never
writes or runs them; while a repository pins such a release, that release
still provisions them (§16.22). They are reported by health (§16.31) and
removed only by `lw cleanup --legacy` (below), never by housekeeping:

| Leftover | Removed |
|---|---|
| `<data>/lua-<ver>/` | by `lw cleanup --legacy`, once unused for 30 days |
| `<data>/pinned/<sha256>/lua-<ver>/`, `<data>/pinned/lw-<ver>-<asset>` | by `lw cleanup --legacy`, once unused for 30 days |

A `lua-<ver>` entry is one only when it is a real directory (`lstat`) holding
a real `loomworks/` directory with a regular file `loomworks/cli.lua`; a
pinned host binary only when it is a regular file. Their use is read from
their modification time (below); nothing marks a `<data>/lua-<ver>/`, so its
age is that of its installation.

**Inside the workspace.** The runtime log is `<root>/.lw/daemon-<S>.log`,
with one rotated predecessor (§19.10). The results file of a named test
executable (§16.16) is `<root>/.lw/tmp/lw-test-<hex>.xml`, and the editor
buffer of a description (§16.35) is `<root>/.lw/tmp/lw-describe-<hex>.txt`.
`.lw/tmp/` is created when first needed (`.lw/` only when the workspace
root exists; the root itself is never created). Each file is removed after
use. A leftover there is removed by housekeeping and by `lw cleanup` run in
that workspace, after 24 hours (results) or 7 days (editor buffers). If
`.lw/tmp/` cannot be created, the file is made in `<tmp>` under the same
name, where a leftover is a legacy-location leftover.

The runtime log is written only while it is lw's own: a regular file that is
empty or starts with a runtime-log line, appended to through a descriptor
checked to be the file `lstat` saw. A file at its name that is not (one a
repository ships in `.lw/`, say) is never written, rotated or removed, and
an existing `.log.1` that is not lw's stops rotation (nothing more is
written). The lines lost that way are only diagnostics; rewriting a file the
repository owns would not be.

**Last use of a cached executable.** Every run of an executable through the
cache (a redirect, §16.23) sets the modification time of its
`<data>/exe/<sha256>/` directory to the current time, and so does a command-line
run whose running executable resolves to one; a running workspace daemon
does so for its own at least once a day (§16.24). Otherwise the time of
acquisition stands in for the last use, and a pruned executable that is still
needed is acquired again (downloaded and verified, §16.13) on its next use.
*Transitional:* a release before self-contained executables, run pinned,
still marks its own `<data>/pinned/` entries when it runs; nothing marks a
`<data>/lua-<ver>/`.

#### Housekeeping

A command-line invocation removes leftovers at the start of its run:

- **When.** In every command that resolves a workspace root (found or not),
  except `daemon` and `cleanup`, at most once per 24 hours per user. The stamp
  file `<data>/.housekeeping` records the last pass. A run claims the pass by
  setting the stamp's modification time before it starts. Two processes that
  claim at once both run the pass, which is safe: every removal tolerates a
  concurrent remover. The editor host never runs it, and neither does a run
  with `LOOMWORKS_NO_HOUSEKEEPING=1` (the test suites set it).
- **Only lw's data directory.** `<data>` (and everything below it) is read
  only when it shows it is lw's: it holds the machine key, the stamp, a
  cached executable `exe/<sha256>/lw` (`lw.exe` on Windows) as a regular
  file, `pinned/`, or a release `lua-<ver>/loomworks/cli.lua` of an earlier
  lw. A data directory without one (`LOOMWORKS_DATA_DIR` pointed at a home
  directory, say) is never scanned, and no stamp is written into it.
- **What.** Exactly the leftovers in the tables above whose age has passed,
  and the leftovers in the current workspace's `.lw/tmp/`. Never a cached
  executable (only `lw cleanup --all` prunes them), never a legacy code
  directory (only `lw cleanup --legacy`), and never a legacy runtime log
  modified within 30 days.
- **Bounded.** It reads only the fixed directories above, one level deep. It
  never walks a tree, except a leftover directory it removes. It stops
  reading `<tmp>` after 10,000 entries. Its socket tests wait about a second
  in all, at most.
- **Silent.** It never prints, never prompts, never changes the exit status
  and never stops the command. Every error is swallowed. When the run is in a
  workspace and the pass removed something or failed to, it writes one line
  to the runtime log (§19.10).
- **In the release.** It is part of the release executable's code (§16.11).
  *Transitional (§16.14):* the bundle still published for older hosts carries
  the same code, so those hosts run it too, and it needs no host interface
  newer than the oldest host in use; on such a host the missing last-use
  update makes pruning earlier, never unsafe.

#### `lw cleanup`

```
lw cleanup [--dry-run | --yes] [--all] [--legacy] [--pinned-older-than <duration>]
```

Lists what `lw` left outside the workspace and, on request, removes it. It
needs no workspace, never loads one, never starts the daemon and never
prompts.

- **A dry run is the default** (`--dry-run` makes it explicit). It lists each
  item it would remove: a short kind, the path, the size (for a directory, the
  sum of its files) and the age. Then the total, and that `--yes` removes
  them. With nothing to remove it says so. Exit 0.
- `--yes` (`-y`) removes them and reports each removal. An item that cannot
  be removed (in use, permission) is named with the reason, and the command
  then exits 1. `--dry-run` together with `--yes` is a usage error (exit 2).
- The **default set** is the housekeeping set, whatever the stamp says, plus
  every legacy runtime log whatever its age: this version never writes the
  old location, so whatever is there is a leftover, and a dry run lists it
  before anything is removed. (Housekeeping, which removes without asking,
  keeps the 30-day age: a repository pinning a release older than this rule
  still writes there.) In a repository that pins a release before the `.lw/`
  layout (§16.23) the workspace's own files (its `.lw/tmp/` leftovers and the
  legacy daemon files in `.nvim/`) are the pinned release's and are neither
  listed nor removed; a line says so.
- `--all` adds the **cached executables unused for 30 days**
  (`<data>/exe/<sha256>/`) — only those — and counts the cached executables
  it keeps. With nothing to remove and no `--all`, the command says what
  `--all` would add.
- `--legacy` adds the **legacy code directories unused for 30 days**
  (`<data>/lua-<ver>/`, `<data>/pinned/<sha256>/lua-<ver>/`,
  `<data>/pinned/lw-<ver>-<asset>`; "Legacy code directories" above) — only
  those — and counts the ones it keeps. Without it, a run that finds any says
  what `--legacy` would add.
- `--pinned-older-than <duration>` sets that 30-day threshold, for `--all`
  and `--legacy` alike, and implies the cached-executable part of `--all`. A
  duration is a whole number of seconds, or a whole number with `s`, `m`, `h`
  or `d` (`90d`, `12h`). An invalid duration is a usage error.
- A `--yes` run also sets the housekeeping stamp.

A cached executable or legacy code directory is **never** pruned when it is

- of the version that the nearest `lw.pin` above the current directory pins
  (whatever its hash), or the executable whose hash that pin names;
- the running executable, or a directory the running process loaded code
  from;
- the executable of a running workspace daemon of this user: every daemon
  the process scan of §19.6.1 finds, by the resolved executable path the
  operating system reports for it. When the scan fails, or a daemon's
  executable path cannot be read, no cached executable and no legacy pinned
  host binary is pruned;
- used within the threshold (by modification time; a time in the future
  counts as recent).

Each candidate is examined again (`lstat`, its name and its markers) just
before it is removed. A cached executable is removed only when its
`<sha256>/` directory is a real directory holding nothing but the regular
file `lw` (`lw.exe` on Windows): that file is unlinked, then the directory is
removed with `rmdir`. Anything else in the directory, or a failed unlink (on
Windows a running executable cannot be unlinked), skips the item. A legacy
code directory is removed by first renaming it, in one step, to
`.trash-<nonce>` — `<data>/pinned/.trash-<nonce>` for a pinned one,
`<data>/.trash-<nonce>` for a `<data>/lua-<ver>/`. A rename that fails (on
Windows: a file in it is in use) skips the item. Then the renamed tree is
removed. A `<data>/pinned/<sha256>/` directory left empty is removed with
`rmdir`. A legacy pinned host binary is unlinked (on Windows a running one
cannot be, and is skipped). Nothing is removed by following a link.

#### Removal safety

Every removal by housekeeping and `lw cleanup` follows these rules:

1. **Exact names.** An entry is a candidate only when its whole name matches
   its pattern above. Versions are release versions: three dot-separated
   numbers and an optional pre-release or build tail (`0.1.40`,
   `0.1.40-beta.1`), and safe versions (§16.22);
   `<sha256>` is 64 lowercase hex digits, `<name>` is a valid module name
   (§16.20), `<arch>` is a known `vcvarsall` architecture, nonces and hashes
   are hex digits of the stated length, and `<pid>` is digits. A near miss is
   never touched.
2. **Fixed parents.** A candidate is a direct child of one of the fixed
   directories: `<data>`, `<data>/exe`, `<data>/exe/<sha256>`,
   `<data>/pinned`, `<data>/pinned/<sha256>`,
   `<data>/modules`, `<data>/device-locks` (in its default location only),
   `<data>/daemon/logs`, `<tmp>`, the directory of `<exe>`, a `<run>`
   directory, and `<root>/.lw/tmp`. The directory must be a real directory
   (`lstat`: not a symbolic link or junction), and its resolved path must be
   the resolved location expected; below `<data>`, it must lie under the
   resolved `<data>` with a separator boundary.
3. **No links.** Entries are examined with `lstat`. A candidate name that is
   a symbolic link or junction is never touched, nor followed. A file
   candidate must be a regular file, a directory candidate a directory, a
   socket candidate a socket. Inside a leftover directory being removed, links
   are removed as links, never followed. Removing a hard link removes only
   that name; a read-only file is made writable for its removal only when it
   has no other link (the attribute belongs to the file, not the name). In a
   shared temporary directory (POSIX) only the user's own files are
   candidates.
4. **Age before removal.** A leftover is removed only past its age. Nothing
   younger is touched.
5. **Never in use.** A device lock is removed only when its holder is
   provably gone (same host, no process with its id and start time, §19.5)
   and it records no running program (§18.7), and only by the nonce-checked
   reclaim of §19.5. A socket is removed only when it lies in a per-user
   directory of §19.7 (a real directory owned by the user, mode `0700`), is a
   socket owned by the user, is older than an hour and **refuses a
   connection**. A socket named for a workspace whose daemon is running (by a
   process scan, §19.6.1) is never connected to, nor is any when the scan
   fails or finds a daemon whose workspace it cannot tell. A socket is first
   moved aside; if what was moved is not the file tested (same device, inode
   and modification time; a daemon bound the name meanwhile), it is put back,
   and if the name is taken again already it is left where it was moved,
   never unlinked. Cached executables and legacy code directories follow the
rules above.
6. **Never anything else.** The kept items, `.leftover` files, the
   `<data>/daemon/` directory, and anything not listed here are never removed.

### 16.41 Binary descriptor

`lw version --json` prints the **binary descriptor**: what this lw implements,
for a program that has to decide whether it can use a binary before starting a
daemon with it (the editor's quick pre-check, [loomworks.nvim `spec/plugin.md` §19.16](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#1916-the-editor-as-a-client); authoritative is
`Root.describe` after connecting, [API.md](../protocol/API.md) §3). It is a host command (§16.23: it
never redirects), needs no workspace and starts no daemon. It describes the
code this invocation runs (§16.11): the executable's embedded code, or the
source the development facility runs. *Transitional (§16.14):* a host from
before self-contained executables that has no bundle installed has none to
describe and exits non-zero. Plain `lw version` is unchanged: one line of
text.

The descriptor describes the binary invoked, never what a redirect command
(§16.23) would run in a pinned repository: a caller that launches `daemon run`
in a repository pinned to another release learns that release's capabilities
only from the handshake after the launch (§19.9, [loomworks.nvim `spec/plugin.md` §19.16](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#1916-the-editor-as-a-client)).

The descriptor is the binary half of `Root.describe`, with the same field
shapes and without a session:

| Field | Content |
|---|---|
| `descriptor` | the descriptor format version (1); fields are only ever added |
| `binary` | `lw_version` (the release version, or a development build's fingerprint, §19.9), `impl`, `dev` |
| `transport` | the transport range, `min` (`protocol_min`) .. `max` (`protocol`) (§19.8) |
| `schemas` | the working-copy (`user`) and `cache` schema versions it reads and writes (§19.9) |
| `objects` | the core objects a daemon of this binary mounts, each interface with its versions, its `same_build` / `internal` / `deprecated` flags, and per version the sha256 of its schema document (`schema_digest`) — computed from the same registry a daemon mounts, never listed by hand |
| `root_methods` | the methods of `loomworks.Root/1` |

Interfaces a module mounts depend on the workspace and are not part of it. The
document's schema is `spec/protocol/meta/descriptor.schema.json`. The output is
canonical — keys sorted, two-space indent — so equal descriptors are equal
bytes.

**Published with each release.** The release publishes the descriptor of the
release as the asset `lw-<version>-descriptor.json`, listed in the signed
`SHA256SUMS` (§16.15) like every other asset. It is produced by the release
itself — the released executable running `lw version --json`
— and the release fails unless it names that release (not a development
build). A program that pins a release can so learn what it implements before
downloading its binary.

### 16.42 Release query

`lw release query [--channel stable|unstable] [--json]` resolves an update
channel (§16.29) to a **verified** release: its version, the SHA-256 of every
host asset and its descriptor (§16.41). It is how a program that runs a
verified `lw` (the editor's managed `lw`, [loomworks.nvim `spec/plugin.md` §19.16](https://github.com/samienne/loomworks.nvim/blob/master/spec/plugin.md#1916-the-editor-as-a-client) "Channel upgrades") learns
which release a channel offers and what that release implements before it
downloads anything. It is a host command (§16.23): it never redirects, needs
no workspace, starts no daemon and writes nothing to disk — it neither saves
the channel (unlike self-update, §16.29) nor installs, caches or provisions
anything.

Steps:
1. Resolve the channel by the §16.29 precedence (`--channel`, then
   `LOOMWORKS_CHANNEL`, then the host configuration, then stable).
2. Resolve the newest release on that channel, with the §16.29 ordering (a
   pre-release ranks below its release).
3. Fetch the release's `SHA256SUMS` and its signature and verify the
   signature with the key embedded in the host (§16.15).
4. Fetch the release's `lw-<version>-descriptor.json` (§16.41) and verify its
   SHA-256 against the signed sums.

The release source follows §16.29: the fixed origin, or the user-set
release-source override (environment or host configuration; a local
directory, `file://` or a mirror). An override supersedes the channel; the
result then says so (`channel_ignored`), and the plain output warns as
self-update does. Every fetch is bounded (`--timeout <seconds>` overrides
the overall limit).

**Output.** With `--json`, one canonical JSON document (keys sorted,
two-space indent):

| Field | Content |
|---|---|
| `query` | the output format version (1); fields are only ever added |
| `channel` | the channel resolved in step 1 |
| `channel_ignored` | `true` when a release-source override superseded it |
| `source` | `origin` or `override` |
| `version` | the release version resolved in step 2 |
| `prerelease` | whether that version is a pre-release |
| `assets` | the published host assets, each mapped to its SHA-256 from the verified sums |
| `descriptor` | the release's descriptor document (§16.41), hash-verified |

Without `--json` it prints the channel, the version and whether it is a
pre-release, one line each.

**Failures.** No network or no release on the channel, a signature that does
not verify, a descriptor or sums whose hash does not match, a release with no
descriptor asset (a release older than §16.41: "release predates the
descriptor") and a version that is not a valid release version each exit
non-zero with one line on standard error, and print nothing on standard
output. Verification is never relaxed: the transport relaxation of §16.22 does
not waive the signature or a hash.

### 16.43 Machine-level tool cache

*Status: implemented, step 5r part C (§19.11 "Warm restarts";
`loomworks.tool_cache`). Before it, an entry was served whenever the cache
covered the needed module types, with no fingerprint.*

Detecting toolchains (§3.3) probes compilers and installations and takes
seconds, so `lw` keeps the last result per **module type** in the
machine-level tool cache `<cache>/tools.json` (§16.40). Toolchains are a
machine fact, not a workspace one: the file is shared by every workspace, by
the in-process CLI and by every workspace daemon (§19), and by older `lw`
releases on the same machine. It holds no build directories and is never a
source of a deletion.

**Entries.** Besides the fields every release reads (`version`, `timestamp`,
the covered module types and their tools), the file holds one entry per
module type: `{ tools, timestamp, fp }` — the detected tools, when that
type's detection finished, and the **fingerprint** of its inputs. The cache
`version` stays `1`: an older release ignores the extra fields and keeps
reading and writing the fields it knows, and a writer of this release keeps
those fields up to date as well, so releases sharing the file never treat
each other's writes as a miss. (Bumping the version would make each release
rewrite the file for itself on every run.) The implementation verifies that
the oldest supported release reads a file written this way and that this
release reads a file an older one rewrote (no per-type entry, or a stale
one: a miss for that type).

**Fingerprint.** A module type's fingerprint covers, and only covers:
- the identity of the `lw` that detected it, including its `lw_version` (a
  development build's identity includes its source hash);
- the normalized executable search path (the entries, in order, as the
  environment inventory normalizes them, §16.33), `PATHEXT` on Windows, and
  the platform;
- the module id and the module interface version (§8.0);
- the modification time of each search-path directory (absent when it does
  not exist), so a compiler newly installed into a directory already on the
  search path changes it.

There is no module hook: core computes the fingerprint without module
knowledge. Project files are not an input — detection does not read them;
what a workspace contributes is only the set of module types it needs.

**Reuse.** A load that detects tools reuses each needed module type whose
entry's fingerprint matches the current inputs and detects only the others
(a mismatching, missing or unreadable entry is a miss for that type). There
is no time-to-live. `lw tools` detects every type and rewrites every entry.
The same check applies in both hosts — the in-process CLI and the workspace
daemon read the file through one function — so a changed search path or an
upgraded `lw` re-detects in either. A command that never detects (one that
does not wait for tools, `lw tools --cached`) serves the cached entries as
today, whatever their fingerprint. A module type whose module is not loaded
(missing or rejected, §8.0) is neither reused nor written, so installing the
module later detects it.

**Writing.** Each module type is written as soon as its detection finishes:
the file is re-read, that type's entry (and the shared fields) replaced, and
the result written to a uniquely named temporary file beside it
(`tools.json.<pid>.<nonce>.tmp`) that is renamed over `tools.json` — no
backup copy, and outside any workspace transaction (§19.4). A type whose
detection had not finished when the process stopped or abandoned the work is
not written. A process killed mid-write leaves at most the temporary file
(a leftover, §16.40), never a torn `tools.json`; an unreadable file is
treated as empty and rewritten.

**Limits.** The file has no lock: two writers that read before either
renames can lose one update (last writer wins), which costs only a later
re-detection of that type. On Windows, a rename blocked by another process
(a reader, an antivirus scan) is retried briefly and then given up, losing
only that cache write. Not covered by the fingerprint — and so needing
`lw tools` — is a toolchain change that touches no search-path directory
(an installation found through a registry or installer query rather than
the search path, or an upgrade in place that keeps the directory's
modification time), and a module plugin upgraded without a change of its
interface version.

### 16.44 Workspace state directory `.lw/`

*Status: implemented in 0.2.0. Releases before 0.2.0 keep the
same state in `<root>/.nvim/` under the names of the **Legacy name** column
below.*

Everything `lw` keeps for one workspace lives in **`<root>/.lw/`**. The
repository-root files — `loomworks.json` (§2), `lw.pin`, `lw.sh` and `lw.cmd`
(§16.21) — stay at the root. From 0.2.0 on `.nvim/` holds nothing of lw's,
and the editor plugin keeps no files of its own there either, so `.nvim/` is
left to the editor and to whatever else a repository puts in it.

**Layout.** Names inside `.lw/` carry no `loomworks.` prefix: the directory
already says whose they are. The syntax of the normative files is
[formats.md](../formats.md) §1.1.

| `.lw/…` | What | Legacy name (`.nvim/…`) |
|--|--|--|
| `user.json` | working copy (§2.2) | `loomworks.user.json` |
| `user.json.<YYYYMMDD-HHMMSS>.bak` | import backup (§16.39) | `loomworks.user.json.<…>.bak` |
| `cache.json` | build cache (§2.3) | `loomworks.cache.json` |
| `health.json` | health and suggestion cache (§16.31) | `loomworks.health.json` |
| `txn.json`, `<file>.txn-<hex>` | commit journal and its staged files (§2.7) | `loomworks.txn.json`, … |
| `<file>.lock` | file-save lock (F) of `user.json` and `cache.json` | `loomworks.user.json.lock`, … |
| `op.lock` | workspace operation lock (O, §19.3) | `loomworks.op.lock` |
| `daemon-<S>.json`, `.lock`, `.log`, `.log.1` | daemon handle, runtime lock, runtime log (§19) | `loomworks.daemon-<S>.*` |
| `workspace.log`, `workspace.log.1` | workspace log (§16.7) | `loomworks.log`, `loomworks.log.1` |
| `build/`, `build.nuke-<hex>` | default build directories (§8 `resolve_build_dir`) and a nuke in progress (§19.3) | `build/`, `build.nuke-<hex>` |
| `cache/` | launcher cache (§16.22) and module-owned areas such as the language-server database (§4.6) | `cache/` |
| `tmp/` | per-run files (§16.40) | `tmp/` |
| `migrated.json` | migration marker, or the native marker of a workspace `lw init` created (below) | — |
| `local` | per-checkout pin mode, `pin = ignore` (§16.23 "Ignored pin", [formats.md](../formats.md) §11) | — |
| `.gitignore` | the self-ignore file (below) | — |

Per-run files that a test unit writes inside a **build directory** move the
same way: `<build dir>/.lw/` replaces `<build dir>/.nvim/`. These are the
test-result files — `gtest_results.xml` and the saved-target results
`saved_<…>_results.xml` — and any other per-run file a test unit keeps there;
files an earlier release left in `<build dir>/.nvim/` are neither read nor
removed.

A workspace marker (§1.1) is `loomworks.json`, `.lw/user.json`, or — so that
a workspace of an earlier release is found and migrated —
`.nvim/loomworks.user.json`.

**Self-ignore.** Whenever `lw` or a launcher creates `.lw/`, and whenever `lw`
finds `.lw/` without one, it writes `.lw/.gitignore` holding a comment line
and the single pattern `*`. Git then ignores the whole directory, that file
included, on every checkout where `.lw/` exists, without a line in the
repository's own ignore files. An existing `.lw/.gitignore` is never
rewritten. A repository may still ignore `.lw/` itself; `lw` never adds a
line for `.lw/` to the repository's ignore files (§16.24 *Ignore rule*).

**Launchers.** The 0.2.0 launcher generation caches the pinned binary in
`.lw/cache/` for a pin of 0.2.0 or later and in `.nvim/cache/` for a pin
below 0.2.0 — the same version split as its download origin (§16.22) — so a
release before 0.2.0 still finds its own binary where it expects it.
Launchers written by earlier releases are committed files in users'
repositories and keep working unchanged: they cache in `.nvim/cache/`, and a
0.2.0+ host they run treats that location as a launcher cache as well (it
never self-updates, or suggests as an installation, a binary in either). The
**launcher cache** that pin management and health check (§16.24, §16.31
provider #4) is the one the launchers present use for the pin: `.lw/cache/`
for the current generation with a 0.2.0+ pin, `.nvim/cache/` otherwise.
With mixed generations (one launcher regenerated, the other not) each
launcher caches where its own generation does, so the binary may be in both;
the launcher cache checked is then `.nvim/cache/` (its ignore rule must be
committed, and it is not pruned), until `lw bootstrap install` makes both
current. Only
`.lw/cache/` is pruned; old binaries in `.nvim/cache/` are reported as
informational, to be removed by hand (*Deletion*, below). For `.lw/cache/` the ignore check is satisfied by the self-ignore
file as well as by a committed rule, since every checkout's launcher writes
that file before it downloads anything. `lw bootstrap install` replaces
launchers of a known earlier generation as before (§16.24); after that
`.nvim/cache/` is no longer a launcher cache and is not pruned (*Deletion*,
below): the status page reports its leftover binaries as informational, to be
removed by hand.

**Migration from `.nvim/`.** The first 0.2.0+ host that loads a workspace
whose `.lw/` holds neither a working copy nor a marker, and whose `.nvim/`
holds a working copy (a regular file, `lstat`), migrates it before reading
any state. `lw init` in such a workspace migrates (or refuses) the same way
first and then reports the workspace as existing — it never creates a fresh
working copy beside the legacy one. A command that loads no workspace
(`lw bootstrap`, `lw help`) migrates nothing. In a repository that pins a release before
0.2.0-beta.7 the host neither migrates nor loads: the command is refused
(§16.23, *A pin older than the state layout*).

1. **Older lw at work.** If a legacy runtime lock
   (`.nvim/loomworks.daemon-<S>.lock` of any slot, or the pre-slot
   `.nvim/loomworks.daemon.lock`) or the legacy operation lock
   `.nvim/loomworks.op.lock` has a live or hung holder (§6.1 of
   [formats.md](../formats.md)), nothing is migrated and the command fails,
   naming the holder: "lw: lw `<version>` (pid N on HOST) is using this
   workspace's .nvim/ state — stop it or let it finish, then retry". A live
   legacy daemon is not stopped automatically; `lw daemon stop` stops one of
   this slot (the pre-slot lock or `.nvim/loomworks.daemon-<S>.lock`) as it
   stops a daemon of an earlier lw (§19.6 *Legacy files*); another slot's is
   stopped by its own user.
2. **Exclusion.** The host takes `.lw/op.lock` and then the legacy
   `.nvim/loomworks.op.lock` (an older lw honours the legacy one for every
   multi-file operation), and re-checks the condition under them. A second
   0.2.0+ process finds `.lw/op.lock` held, waits as for any operation, and
   then finds the migration done.
3. **Interrupted legacy commit.** A legacy journal `.nvim/loomworks.txn.json`
   is left to the older lw that wrote it: nothing is copied and the command
   fails — "lw: an older lw left an unfinished commit in .nvim/
   (.nvim/loomworks.txn.json) — run that older lw once in this workspace so it
   completes it, then retry".
4. **Copy.** The legacy working copy is copied **byte for byte** to a
   temporary name in `.lw/` (`user.json.migrate-<hex>`), flushed, its SHA-256
   compared with that of the bytes read, and given the name `user.json` only
   if that name is still absent (an atomic create-if-absent, as for lock files,
   formats.md §6.1). Where hard links are unavailable the final name is
   created exclusively and written instead — not atomic — and its bytes are
   verified again. The signature binds neither the path nor the workspace
   root (formats.md §2.2), so the copy is valid, unsigned or invalid exactly
   as the original was, and the ordinary trust handling (§17.4) applies to it
   in `.lw/`.
5. **Commit point.** The marker `.lw/migrated.json` (formats.md §10) is
   written atomically, last. Until it exists the migration has not happened.
6. **Report.** One line, which says that the upgrade costs a full rebuild
   (*Build directories*, below): "lw: this workspace's state is now in .lw/
   (working copy copied from .nvim/, which is left as it was for older lw
   versions). Builds now go to .lw/build/: the old build directories in
   .nvim/build/ are not reused, so the first build of each profile
   reconfigures and rebuilds it from scratch".

Only the working copy is migrated. The build cache, health cache, backups,
logs, locks, daemon files, `tmp/`, `cache/` and `build/` are not: caches and
logs are rebuilt, and build directories start fresh under `.lw/build/`
(below). A build directory outside `.nvim/build/` (a module's own location,
§8) keeps its tree: with no build-cache entry it reads as unconfigured and
reconfigures into the existing directory (§17.4).

**Crash safety.** Each step leaves a state the next run recognizes. Before
step 4 completes, `.lw/` holds at most locks and a temporary copy, which is a
leftover removed by its exact name (by the next run, or, when its removal
failed after the copy, by any later load once the marker exists: a run makes
temporary copies only before the marker and removes its own before writing
it). Between steps 4 and 5, `.lw/user.json` exists without a marker: the next
run, under the locks of step 2, finishes only when that file is
byte-identical (SHA-256) to the legacy working copy, writing the marker with
that hash as `source_sha256`. Otherwise — most often a workspace whose `.lw/`
an earlier beta created (no native marker: nothing was migrated) and where an lw before
0.2.0 then wrote `.nvim/`; else a partial file of the non-atomic fallback, an
older lw that saved in between, or a file put there by hand, which nothing
tells apart — it never copies over it and the command fails: "lw: both
.lw/user.json and .nvim/loomworks.user.json hold this workspace's state and
they differ, with no .lw/migrated.json to tell which is current. Usually an
lw older than 0.2.0 (run directly, or through an lw.pin, lw.sh or lw.cmd of
such a release) wrote .nvim/ after .lw/ was created; else a copy from .nvim/
was interrupted, or .lw/user.json was put there by hand. lw 0.2.0 and later
use only .lw/. To keep .lw/user.json, delete .nvim/loomworks.user.json (or
copy .lw/user.json over it) and retry; to take the older state, move
.lw/user.json out of .lw/ and retry: lw copies .nvim/loomworks.user.json
anew. Then run only lw 0.2.0 or later here (move an older lw.pin to 0.2.0 or
later) so .nvim/ is not written again". A marker path that exists but is not a
regular file (`lstat`) stops the command: "lw: .lw/migrated.json is not a
regular file — remove it, then retry".

There is no migration command: migration only ever runs automatically, as
above. Where it cannot proceed, the command fails with an error that says
what to do — normally to stop the older lw it names and retry (step 1).

**After migration.** A 0.2.0+ host reads and writes only `.lw/`. The legacy
`.nvim/` stays exactly as it was, so a repository whose pin moves back to a
release before 0.2.0 finds its state there. When such a release has changed
`.nvim/loomworks.user.json` since the migration (its SHA-256 no longer equals
the marker's `source_sha256`), a 0.2.0+ host still uses `.lw/`, and health
reports it as actionable, with the manual way out as its fix:
"`.nvim/loomworks.user.json` changed after it was copied to `.lw/` (an older
lw ran here); lw 0.2.0 and later keep using `.lw/user.json`. To take the
older copy instead, stop the older lw, move `.lw/user.json` and
`.lw/migrated.json` out of `.lw/`, and run lw again: it copies
`.nvim/loomworks.user.json` anew". lw itself never replaces or removes
`.lw/user.json` or the marker for this.

A workspace created by 0.2.0+ (`lw init`) has no `.nvim/` state. Its `lw
init` writes the marker as a **native marker** (`"native": true`, formats.md
§10) into the fresh `.lw/`, before the working copy and never over an
existing marker path; nothing is migrated. The marker then means what a
migration marker means: `.lw/` is authoritative and no copy is ever made. A
release before 0.2.0 that later runs there knows only `.nvim/` and creates its
own `.nvim/loomworks.user.json`; a 0.2.0+ host still uses `.lw/` and health
reports it as actionable, with the same manual way out:
"`.nvim/loomworks.user.json` was written by an older lw after this workspace
was created in `.lw/` by lw 0.2.0 or later; lw 0.2.0 and later keep using
`.lw/user.json`. To take the older copy instead, stop the older lw, move
`.lw/user.json` and `.lw/migrated.json` out of `.lw/`, and run lw again: it
copies `.nvim/loomworks.user.json` anew". A workspace created by an earlier
0.2.0 beta has no marker: there, a legacy working copy an older lw writes
beside `.lw/user.json` is taken for an interrupted copy (*Crash safety*) and
the command fails as described there. A working-copy pull or worktree seed (§16.25) reads the source
checkout's `.lw/user.json`, or, while the source is not migrated, its legacy
working copy, without migrating the source; the target is always written in
`.lw/`.

**Build directories.** The default build directory is
`{workspace_root}/.lw/build/{project}/{config}` (§8). Build trees under
`.nvim/build/` are neither moved — a configured CMake or Meson tree records
its absolute location and cannot be relocated — nor deleted, since a pin moved
back to a release before 0.2.0 still uses them. The first build of a
configuration after migration configures and builds it afresh under
`.lw/build/`. `lw nuke` removes `.lw/build/` only (§19.3).

**Leftovers.** The files an earlier release left in `.nvim/` that lw no
longer uses are the **leftovers**: the directories `build/`,
`build.nuke-<hex>/` and `tmp/`, and the regular files named `loomworks.*`
(the legacy names of the layout above), each directly in a `.nvim` that is a
real directory (`lstat`). `.nvim/cache/` is never one: launchers of an earlier
generation may still cache there (*Launchers*, above). lw never deletes them
(*Deletion*, below); it nags. `lw status` (§16.18) shows an `Old state` line
and health an informational item (beside the divergence above), both reading
"`.nvim/ holds files lw 0.2.0 and later no longer use: build/,
loomworks.cache.json, loomworks.user.json (+N more) — delete them by hand
once no older lw is pinned here`": at most three names, directories first,
then a count of the rest (the verbose health report lists them all). While
`build/` is among them and a profile has a configuration unit that is not
configured, the status line adds "`; its build/ is not reused: the first
build of each unconfigured profile reconfigures and rebuilds it from
scratch`" (*Build directories*, above). The line disappears once they are
gone.

**Deletion.** No 0.2.0+ host deletes anything under `.nvim/`, with exactly two
exceptions: the stale pre-slot daemon files of §16.40 *Legacy locations*, and
`lw reset --state` under a followed pin of a release before 0.2.0-beta.7
(§16.30) deleting the derived caches `loomworks.cache.json` and
`loomworks.health.json` on request, each by their exact names, under the
rules stated there (a regular file directly in a
`.nvim` that is a real directory of the root, `lstat`, never through a link
or junction, paths compared separator-bounded as in §15 invariant 3). In
particular the legacy working copy and its backups, the legacy build and
health caches (but for that reset), the slot daemon files
, `.nvim/build/`, `.nvim/cache/` and
`.nvim/tmp/` are never removed by lw; nor is a temporary migration copy left
in `.nvim/` (none is made there). Every deletion scope that named `.nvim/`
before 0.2.0 — nuke and its `build.nuke-<hex>` leftover, housekeeping's
`tmp/`, the owned language-server database area, the launcher-cache prune,
`lw trust --discard` — names `.lw/` instead, under the same rules, and needs
the deletion-safety review again when implemented. The temporary copy of
step 4 is removed only as a regular file named exactly
`user.json.migrate-<hex>` directly in `.lw/`.
