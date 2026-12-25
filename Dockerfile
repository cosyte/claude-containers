# syntax=docker/dockerfile:1

# Both FROM lines are literal tags pinned by digest, not built from ARGs:
# Dependabot (.github/dependabot.yml) rewrites a literal FROM line and cannot
# rewrite one built from a variable (dependabot-core#2057). To bump by hand,
# edit the tag and digest here; the Makefile refuses NODE_VERSION/UV_VERSION.

# Throwaway stage: just re-exports the uv/uvx binaries (BuildKit forbids
# variable expansion directly in COPY --from=, so it goes through a stage).
FROM ghcr.io/astral-sh/uv:0.13.7@sha256:96f40d3904aad8d0bd010539001d36c8e2188b981e1334471a90c4a1d93bb490 AS uv

# --- Base image ---------------------------------------------------------------
#
# trixie (Debian 13), not bookworm (12), and the reason is glibc. Bookworm ships
# 2.36; trixie ships 2.41. Anything a session needs to run as a prebuilt Linux
# binary sets a floor here, and the first one to bite was the OrcaSlicer
# AppImage, whose binaries want GLIBC_2.38 -- on bookworm it will not load at
# all, so a CAD project could design a part in here and never slice it. Upstream
# ships no older build, and an AppImage bundles its libraries but not its libc.
#
# Node 24 ("Krypton") is the active LTS. A literal tag and digest rather than
# an ARG: Dependabot bumps the digest (and minor tags) here, never the major.
FROM node:24-trixie-slim@sha256:0820eaa85e07d0490446dd01d14707e17e6108a36988cf374899cd057eb3812d

# --- Build-time configuration -------------------------------------------------
# CLAUDE_CODE_VERSION: pinned npm version. Minimum 2.1.295, the managed
# requiredMinimumVersion (entrypoint §7a): the build refuses an older one (GUARD 1 below).
#
# 2.1.302 (published to npm 2026-10-16) is verified to support the exact launch this
# image makes: `claude --dangerously-skip-permissions --remote-control <name>`
# (bin/claude-session): with both flags accepted TOGETHER and no interlock between
# them (checked on a TTY as the unprivileged user, with a signed-out config dir: it
# parses and starts). That combination is the reason this ARG is pinned at all;
# re-verify it on any future bump (test/cli-version-unit.sh asserts the pin is
# consistent; the live --remote-control handshake is checked by hand on a host).
#
# NO MODEL CHANGE IN THE 2.1.302 BUMP: `opus` still resolves to Opus 5.5
# (`claude-opus-5-5`, 1M context), the target since 2.1.280, which moved the fleet off
# Opus 5 (the target since CLI 2.1.219). Pin CLAUDE_MODEL=claude-opus-5 on a container
# that must stay on Opus 5. `sonnet` (Sonnet 5.5 from 2.1.284) and `haiku` (Haiku 5.5
# from 2.1.293) are unchanged too: no alias moved between 2.1.293 and 2.1.302.
#
# WHY THE FLOOR EXISTS: the managed settings (entrypoint §7a) set requiredMinimumVersion
# 2.1.295, and a session on an older CLI exits at startup. §7d updates the CLI to npm's
# latest at every start, but DISABLE_AUTOUPDATER=1 skips that and an unreachable registry
# leaves the baked CLI in place, so an image baked below 2.1.295 could start no session at
# all. The >=2.1.295 floor below makes that image impossible to build; it stays a floor,
# not an equality, and it moves with MANAGED_MIN_VERSION in §7a (test/cli-version-unit.sh
# keeps the two equal). It also clears the older Opus 4.8 floor:
# the `opus` alias resolves to the LATEST Opus, and below CLI 2.1.154 it meant Opus 4.7.
#
# UPDATED AT EVERY START: entrypoint §7d installs npm's latest into /opt/claude-code before
# any session runs (DISABLE_AUTOUPDATER=1 skips it), and §7a's managed settings refuse a CLI
# older than requiredMinimumVersion 2.1.295. This ARG is the version the image bakes and
# falls back to when the registry cannot be reached at start.
#
# AUTO-UPDATER NOW ON BY DEFAULT (since the 2.1.258 bump): DISABLE_AUTOUPDATER=1 was
# removed from this image's ENV (below), the baked settings.json `env`
# (entrypoint.sh §8b), AND the root-owned managed-settings.json §7a composes (added by
# a separate, later PR #48: see that section's own "env.DISABLE_AUTOUPDATER is
# deliberately NOT here" note), so a running container's Claude Code binary can now
# self-update past this pin at every layer. That reverses the previous
# pinned/reproducible-build posture on purpose; an operator who needs a container to
# stay on exactly CLAUDE_CODE_VERSION must set DISABLE_AUTOUPDATER=1 themselves (env, a
# mounted settings.json, see §8b's "everything baked is overridable at runtime" note,
# or, to make it non-overridable fleet-wide, their own file at §7a's managed path).
# Relevant given that:
#   - 2.1.243: native auto-update download is now zstd-compressed (~75MB vs ~340MB on
#     Linux x64), so the self-update this now performs is much cheaper.
#   - 2.1.246: fixed background sessions failing to open with EACCES when another
#     Claude Code process on the same host was mid-self-update: relevant since a
#     container can run more than one `claude` process (RC session + subagents).
#   - 2.1.257: fixed background sessions left running an older binary piling up
#     across auto-updates instead of being retired.
#   - 2.1.288: fixed the npm auto-updater reporting success when only the placeholder
#     `claude` stub was installed. This image's self-update always leaves that stub
#     (ignore-scripts skips the postinstall) and bin/claude-launcher repairs it on the
#     next launch; watch the first auto-update on this pin for an updater that now
#     reports the stub as a failure.
#
# Landed between 2.1.293 and 2.1.302, and relevant to this image (from the upstream
# CHANGELOG.md; none of them needs a script change here: the debug-log lines the RC
# watchdog matches, the usage-limit wording the usage watchdog matches, the
# sessions/<pid>.json keys claude-sessions reads and the trust keys it seeds are all
# still in the 2.1.302 binary, and `--permission-mode default` still parses):
#   - 2.1.300: fixed Remote Control sessions being marked stopped while still running
#     on a computer serving several sessions at once: a container with CLAUDE_SESSIONS.
#   - 2.1.300: fixed `claude remote-control` servers giving up on renewing their
#     connection after a brief sign-in error; they now retry.
#   - 2.1.300: removed `--sandbox` and `--no-sandbox` from `claude remote-control`
#     (either now exits with an error). Nothing in this image passes them.
#   - 2.1.300: local transcripts also record each request's system prompt, tools and
#     parameters, so a per-container config volume grows faster than before.
#   - 2.1.299: idle compaction: a conversation over 200K tokens left idle about 54
#     minutes is compacted before its prompt cache expires. Long-lived sessions here
#     idle often, so this spends usage while nobody is typing; `"idleCompaction": false`
#     in settings.json turns it off (this image does not set it).
#   - 2.1.299: fixed memory growth under heavy debug logging (`--debug-file`), which
#     every Remote Control session here runs with for the RC watchdog.
#   - 2.1.299: fixed resuming a conversation from before `/clear` reattaching to the
#     Remote Control session of the conversation after it.
#   - 2.1.296: fixed skills synced from claude.ai never finishing their install, and
#     downloading again at every sync, when several sessions share a config directory:
#     every multi-session container.
#   - 2.1.301: fixed sign-outs after a short command such as `claude plugin list`
#     exited in the middle of a token refresh. On the shared credentials volume a
#     sign-out is every container's, and claude-kit runs `claude plugin` at boot.
#   - 2.1.302: fixed `claude plugin` and other subcommands exiting before a queued
#     settings write finished (claude-kit's `marketplace add` and `plugin install`).
#   - 2.1.302: `claude remote-control --help` prints its usage signed out, so the
#     subcommand's options are checkable in a container again (docs/architecture.md).
#   - 2.1.302: fork subagents are on by default in `claude -p` (claude-autopilot).
#
# Landed between 2.1.280 and 2.1.293, and relevant to this image (from the upstream
# CHANGELOG.md; none of them needs a script change here):
#   - 2.1.293: fixed `claude logs`, `stop`, `kill`, `rm` and `claude daemon status`,
#     `stop`, `uninstall` sometimes signing the login out when it had expired or was
#     about to. On a shared credentials volume that is every container's login, so
#     tooling that drives background sessions needs at least this version.
#   - 2.1.281: `claude --bg` in a directory that has not passed the workspace trust
#     prompt now asks for trust, or EXITS when not run interactively. Nothing in this
#     image runs `--bg`; a tool that does must seed
#     `projects["<dir>"].hasTrustDialogAccepted` in `$CLAUDE_CONFIG_DIR/.claude.json`
#     first, as `claude-sessions prepare` does for interactive sessions.
#   - 2.1.290 and 2.1.293: background sessions no longer run in bypass mode without the
#     bypass consent, and consent kept only in `.claude/settings.local.json` or a
#     `--settings` file is not read for them (`claude agents` now asks first). This image
#     writes the consent (`skipDangerousModePermissionPrompt`) at user scope and in the
#     managed file (entrypoint.sh §8b and §7a), neither of which is one of those.
#   - 2.1.281: a recursive `rm` whose target is only command-substitution output (such as
#     `rm -rf "$(pwd)"`) now asks even under --dangerously-skip-permissions, and the
#     dangerous-`rm` prompt in that mode now waits 2 minutes and then denies the command,
#     so an unattended session keeps going instead of blocking on it.
#   - 2.1.285 and 2.1.288: background Bash commands in unattended runs (`-p`, so
#     claude-autopilot) stop at their timeout (default 30 min, max 2 h); interactive
#     sessions have no limit.
#   - 2.1.290: fixed first launch asking to pick a login method again when a credentials
#     file is already in the config directory (this image's entrypoint puts one there).
#   - 2.1.284 and 2.1.293: Sonnet 5.5 and Haiku 5.5 become the `sonnet` and `haiku`
#     targets (see above); `opus` is unchanged.
#
# Landed between 2.1.258 and 2.1.280, and relevant to this image:
#   - 2.1.271: fixed `--resume` dropping the 1M context window when the resumed
#     session's model family differs from the configured default (hits the RC
#     watchdog's `--continue` respawn across the 2.1.280 bump's Opus 5 -> 5.5 change).
#   - 2.1.271: Remote Control leaves fewer empty claude.ai sessions when setup fails
#     on a flaky network.
#   - 2.1.273: fixed a subshell hiding a dangerous `rm` from bypass mode's checks.
#   - 2.1.277: fixed failed auto-updates leaving large staged downloads behind in
#     `~/.cache/claude/staging`, and RC session bookkeeping failing on a malformed
#     `~/.claude.json` placeholder record.
#   - 2.1.280: Opus 5.5 becomes the default Opus (see above); fixed resuming a
#     session with unfinished background agents starting a model turn on its own.
#
# Landed between 2.1.241 and 2.1.258, and relevant to this image:
#   - 2.1.243: fixed cross-session messaging (SendMessage/ListAgents) silently
#     disabling itself inside user namespaces and rootless containers after the
#     2.1.232 socket-directory hardening: directly hits this repo's containers.
#   - 2.1.243: fixed `claude remote-control` exiting and stranding attached RC
#     sessions when the server drops its environment mid-session (now recovers), and
#     fixed RC sessions served by `claude remote-control` sometimes getting stuck
#     after a stop/restart.
#   - 2.1.246: fixed the background retention sweep deleting git worktrees under
#     `.claude/worktrees/` that a user created themselves, when a stale
#     background-session record pointed at them: this repo's primary parallelism
#     path (worktree-isolated subagents, since the worker broker was retired) creates
#     exactly those worktrees.
#   - 2.1.248: fixed backgrounded worktree sessions losing their checkout; the
#     background session now holds the worktree's lock for as long as it runs.
#   - 2.1.251: fixed background sessions and their subagents being unable to edit
#     files inside a git worktree they themselves created with `git worktree add`:
#     same worktree-isolated-subagent path as above.
#   - 2.1.251: fixed TUI lag with many parallel subagents (per-second progress ticks
#     now replace their predecessor instead of piling up in the transcript).
#   - 2.1.257: fixed dismissing the Remote Control consent prompt (Esc, or `n` at
#     `claude remote-control`) counting as consent, letting the next request connect
#     unasked.
#   - 2.1.257: fixed `--resume` listing a backgrounded conversation twice and
#     `--continue` reopening its stalled pre-background copy. Directly relevant: the
#     RC watchdog (`claude-rc-watchdog`, PR #36) respawns dead panes with
#     `claude-session --continue` (docs/troubleshooting.md).
#   - 2.1.257: changed `defaultMode: "bypassPermissions"` in a PROJECT-scope
#     `.claude/settings.json`/`.claude/settings.local.json` to be ignored, like
#     `"auto"`. Does NOT affect this image: the baked default is written to the
#     USER-scope `$CLAUDE_CONFIG_DIR/settings.json` (entrypoint.sh §8b), not a
#     project-scope file under /workspace.
#   - 2.1.258: fixed remote and scheduled sessions failing with "user messages must
#     have non-empty content" after a re-sent permission approval could not be
#     applied: RC-relevant, the reason to move to 2.1.258 rather than stop at 2.1.257.
#
# Landed between 2.1.220 and 2.1.241, still relevant:
#   - 2.1.224: removed the 200-subagent spawn cap entirely (the concurrency-20 /
#     nesting-depth-3 limits from 2.1.212-2.1.219 remain). Loosens a ceiling this
#     repo's worktree-isolated-subagent parallelism path (since the worker broker was retired)
#     could otherwise hit on a large fan-out.
#   - 2.1.232: fixed Remote Control sessions appearing as new claude.ai sessions on
#     resume, and fixed RC sessions going unreachable to new clients while idle: both
#     upstream fixes for the exact RC-flakiness family entrypoint.sh's watchdog
#     (`claude-rc-watchdog`, PR #36) works around from the outside. Keep the watchdog:
#     it covers OAuth-credential expiry, a different trigger than either of these.
#   - 2.1.234: fixed `--dangerously-skip-permissions` mode not persisting on restart.
#     Directly relevant here: the RC watchdog respawns the tmux pane with
#     `claude-session --continue` on a confirmed-dead link (docs/troubleshooting.md),
#     and this bug could have silently dropped that respawned pane back into a
#     prompting permission mode instead of bypassPermissions.
#   - 2.1.222: Remote Control auto-start can no longer be enabled by repo-level
#     settings, only user scope: harmless here, this image's baked settings.json sets
#     it at user scope.
#   - 2.1.227: fixed feature flags (GrowthBook) evaluating without subscription tier on
#     an expired login: a contributing cause of `tengu_ccr_bridge` misfiring, tangential
#     to the "never disable telemetry" invariant in the skill/README.
#   - 2.1.238: fixed unbounded memory growth in long interactive sessions: relevant
#     given this image's CLAUDE_MEM_LIMIT hard memory cap (OOM instead of a graceful
#     GC used to be the failure mode this papered over).
#
# Landed between 2.1.207 and 2.1.220, still relevant:
#   - 2.1.211: parallel sessions no longer all log out simultaneously on wake, and
#     2.1.214 fixed feature flags going stale after a token rotation. Both are upstream
#     fixes for the exact fleet-wide auth/Remote-Control failure mode this repo worked
#     around in entrypoint.sh's reconcile guard + watchdog (PR #36). Keep the guard:
#     it covers the OAuth-credential expiry, which is a different trigger.
#   - 2.1.216: worktree-isolated subagents no longer redirect git at the shared
#     checkout. This repo replaced the retired worker broker with subagents in git
#     worktrees, so that bug hit our primary parallelism path directly.
#   - 2.1.212/2.1.217/2.1.219: subagent limits moved repeatedly, a per-session spawn
#     cap (200), then a concurrency cap (20) with nesting OFF by default, then nesting
#     re-enabled to depth 3. Anything that fans out subagents should not assume the
#     2.1.207 behavior.
#   - 2.1.214: `docker` daemon-redirect flags now prompt for permission. Harmless here:
#     sessions run bypassPermissions and have no Docker daemon to redirect.
#
# Carried forward from the 2.1.145 -> 2.1.207 bump, still accounted for here:
#   - 2.1.197: Sonnet 5 became Claude Code's OWN default model. Harmless for us only
#     because entrypoint.sh always exports CLAUDE_MODEL (default `opus`) and both
#     claude-session and claude-autopilot pass `--model` explicitly. Do not remove
#     that default without re-reading this note.
#   - 2.1.200: the `default` permission mode was renamed `Manual`; `--help` on 2.1.207 now
#     lists only acceptEdits/auto/bypassPermissions/manual/dontAsk/plan. The choice set IS
#     enforced (a bogus value is rejected), but `--permission-mode default` was verified to
#     still be ACCEPTED against the built 2.1.207 image, so existing .env files that set
#     CLAUDE_PERMISSION_MODE=default keep working. It is undocumented upstream now, so the
#     README steers operators to `manual`. Re-check this on the next bump: if `default` is
#     ever dropped, claude-session/claude-autopilot pass it straight through and the main
#     tmux pane would die on an invalid-choice refusal.
#   - 2.1.198: Remote Control is disabled when ANTHROPIC_BASE_URL points at a
#     non-Anthropic host. This image never sets it (and §1 refuses API-key auth).
ARG CLAUDE_CODE_VERSION=2.1.302
# PNPM_VERSION: pnpm baked into the image, an exact version for reproducible
# builds (the Makefile default matches; still overridable with --build-arg).
# 10.34.5 is the version the repos these sessions work on pin in `packageManager`.
# pnpm does not switch to a repo's pin here (manage-package-manager-versions=false,
# below), so the baked version is the one that writes their lockfiles: it must be
# theirs, not a newer major.
ARG PNPM_VERSION=10.34.5
ARG CLAUDE_USER=claude
ARG CLAUDE_UID=1000
ARG CLAUDE_GID=1000

ENV DEBIAN_FRONTEND=noninteractive

# --- System packages ----------------------------------------------------------
# build-essential/python are kept in the final image on purpose (spec requires
# them for in-container builds), which is why a separate builder stage would not
# meaningfully shrink the result: see docs/architecture.md.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        ca-certificates curl wget gnupg \
        git openssh-server tmux \
        ripgrep fzf jq gettext-base \
        build-essential python3 python3-venv python3-pip \
        iptables socat \
        gosu less nano vim-tiny procps; \
    # GitHub CLI from the official apt repo
    mkdir -p -m 755 /etc/apt/keyrings; \
    curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
        -o /etc/apt/keyrings/githubcli-archive-keyring.gpg; \
    chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg; \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list; \
    apt-get update; \
    apt-get install -y --no-install-recommends gh; \
    apt-get clean; \
    rm -rf /var/lib/apt/lists/*

# --- Everyday CLIs and Python modules -----------------------------------------
# What sessions reached for most and did not find (a scan of session transcripts):
#   file bc unzip zip xxd sqlite3 rsync      the tools themselves
#   poppler-utils                            pdftotext, pdfinfo
#   bsdextrautils                            column (and hexdump)
#   iproute2 bind9-dnsutils psmisc           ss/ip, dig, fuser
#   python3-yaml python3-pil python3-pypdf   `import yaml, PIL, pypdf` in system python3
#   python3-numpy                            `import numpy` in system python3
# What the gates of the repos developed in here need and no rootless installer gives them:
#   ffmpeg                                   ffmpeg, ffprobe (audio and video tests)
#   librsvg2-bin                             rsvg-convert (SVG diagrams)
#   fontconfig fonts-dejavu-core             a font for the JDK's AWT and screenshot tests
#   libasound2t64                            ALSA, which audio programs link
#   bubblewrap                               bwrap (a gate that sandboxes its own tests)
# yq is a pinned binary below, next to mise and just.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        file bc unzip zip xxd sqlite3 rsync \
        poppler-utils bsdextrautils \
        iproute2 bind9-dnsutils psmisc \
        python3-yaml python3-pil python3-pypdf python3-numpy \
        ffmpeg librsvg2-bin fontconfig fonts-dejavu-core libasound2t64 bubblewrap; \
    apt-get clean; \
    rm -rf /var/lib/apt/lists/*

# --- GL / EGL userspace (every variant) ---------------------------------------
# A --gpu session gets the NVIDIA driver's own user libraries (libcuda, libEGL_nvidia,
# libGLX_nvidia, OptiX, the Vulkan ICD, nvidia-smi) injected by CDI at container
# creation, matched to the host driver. What CDI does NOT bring is the vendor-neutral
# side those libraries plug into, so it is baked here, in EVERY variant: a GPU session
# must be able to start on any image, and a CPU-only one still needs GL to render a
# preview in software. Never add an NVIDIA driver library here: a copy in the image
# would drift from the host driver and shadow the one CDI mounts.
#   libglvnd0 libegl1 libgl1 libopengl0 libglx0
#       glvnd, the GL/EGL dispatch layer. It reads /usr/share/glvnd/egl_vendor.d and picks
#       NVIDIA (10_nvidia.json, mounted by CDI) when the GPU is attached, else Mesa. OCP
#       (build123d) and VTK hard-link libGL.so.1, Blender links libGL and libOpenGL.
#   libegl-mesa0 libgl1-mesa-dri libglx-mesa0 libosmesa6
#       Mesa llvmpipe, the software renderer: the CPU fallback for EGL/GLX (EEVEE, VTK)
#       and the only renderer a session without the GPU has. libosmesa6 serves VTK's
#       OSMesa window. (glvnd's libegl1/libglx0 pull the Mesa vendor packages anyway.)
#   libx11-6 libxext6 libxi6 libxrender1 libxfixes3 libxxf86vm1 libxkbcommon0 libsm6 libice6
#       the X client libraries Blender's official Linux build links against even when it
#       runs headless (`-b`; it then renders offscreen through EGL, with no X server).
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        libglvnd0 libegl1 libgl1 libopengl0 libglx0 \
        libegl-mesa0 libgl1-mesa-dri libglx-mesa0 libosmesa6 \
        libx11-6 libxext6 libxi6 libxrender1 libxfixes3 libxxf86vm1 libxkbcommon0 libsm6 libice6; \
    apt-get clean; \
    rm -rf /var/lib/apt/lists/*; \
    test -f /usr/share/glvnd/egl_vendor.d/50_mesa.json

# --- Rootless podman (every variant; used only by a --containers session) --------------
# A session launched with --containers runs rootless podman as the agent user, and the docker
# CLI and compose drive it through `podman system service` (DOCKER_HOST, entrypoint §2d). The
# packages are inert in any other session: Docker's default seccomp profile refuses the
# user-namespace syscalls podman needs, so `podman` there fails at its first unshare.
#   podman crun conmon            the engine, its OCI runtime and its monitor
#   netavark aardvark-dns nftables  container networks and their name resolution
#   passt                         pasta, the rootless network (needs /dev/net/tun)
#   catatonit                     the init `podman run --init` uses
#   docker-cli docker-compose     `docker build`, `docker compose up` against podman's API
# No uidmap: its setuid newuidmap/newgidmap gain nothing under no-new-privileges, and
# /usr/local/bin carries the uid-map helper's client under those names instead (below).
# hadolint ignore=DL3008
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        podman crun conmon netavark aardvark-dns nftables passt catatonit \
        docker-cli docker-compose; \
    apt-get clean; \
    rm -rf /var/lib/apt/lists/*; \
    for b in newuidmap newgidmap; do [ ! -e "/usr/bin/$b" ] || chmod u-s,g-s "/usr/bin/$b"; done; \
    podman --version; docker compose version
# No systemd in a session (containers.conf); short names resolve on Docker Hub (registries.conf).
COPY containers/containers.conf /etc/containers/containers.conf.d/50-claude-session.conf
COPY containers/registries.conf /etc/containers/registries.conf.d/50-claude-session.conf
# The uid-map helper (root, started by §2d) and its client on PATH as newuidmap/newgidmap.
# podman refuses a newuidmap with neither the setuid bit nor a setuid file capability. The
# client is a script, and the kernel ignores setuid on scripts: the bit only passes the check.
COPY --chmod=755 containers/uidmap-helper.py /usr/local/lib/claude/containers/uidmap-helper
COPY --chmod=4755 containers/newidmap-client.py /usr/local/bin/newuidmap
COPY --chmod=4755 containers/newidmap-client.py /usr/local/bin/newgidmap

# --- uv / uvx (multi-arch via the official distroless image) ------------------
COPY --from=uv /uv /uvx /usr/local/bin/

# --- Claude Code (npm global, NOT the native installer) -----------------------
# The native installer has historically done an aggressive startup filesystem scan
# that OOM'd containers, so this stays on the npm package.
#
# SELF-UPDATABLE PREFIX: the CLI lives in its OWN npm prefix, /opt/claude-code, owned
# by the claude user, not in root's /usr/local. Sessions run as `claude`, and the
# auto-updater's "global" method runs `npm install -g` as that user: under root-owned
# /usr/local every attempt died with "Insufficient permissions to install update".
# /usr/local/etc/npmrc points npm's global prefix here (set at the END of this file,
# after the root `npm install -g` layers for pnpm/chrome-devtools-mcp, which stay in
# /usr/local), so the updater installs into a tree it can write.
#
# /usr/local/bin/claude is NOT npm's bin link but bin/claude-launcher (root-owned): the
# claude user's ~/.npmrc has ignore-scripts=true, so a self-update skips the package's
# postinstall and leaves bin/claude.exe as a 500-byte stub that only prints "claude
# native binary not installed". The launcher re-runs that postinstall (under a lock)
# when it finds the stub, then execs the real binary. It sits before
# /opt/claude-code/bin on the agent's PATH (root's PATH has no /opt/claude-code at all),
# and every caller in this image resolves `claude` by name. A root caller is handed to the
# agent user first: root never runs the CLI out of the agent's prefix.
RUN set -eu; \
    # --- GUARD 1: the effective version must clear the managed minimum -------------
    # This is NOT hygiene. The managed requiredMinimumVersion (entrypoint §7a,
    # MANAGED_MIN_VERSION) makes every session on an older CLI exit at startup, and the
    # baked CLI is what the sessions run whenever the start-time update (§7d) cannot run:
    # DISABLE_AUTOUPDATER=1, or the registry out of reach. Below the floor such an image
    # starts no session at all. (The floor also clears Opus 4.8's 2.1.154: below that,
    # `--model opus`, this image's default, silently meant Opus 4.7.)
    #
    # The floor lives HERE, in the Dockerfile, because it is the ONLY choke point every
    # build path passes through (`make build`, `docker compose build`, a compose-gen'd
    # stack, a raw `docker build`). In particular the Makefile does `-include .env` BEFORE
    # `CLAUDE_CODE_VERSION ?= …`, so an operator's gitignored `.env`, which README tells
    # them to create from .env.example, and which on an existing host may still name an old
    # version: OVERRIDES the repo's bumped default and is forwarded here as --build-arg.
    # Without this guard that host keeps building the old CLI, every session on it exits at
    # startup, and every test stays green (the unit suite is static and never sees .env).
    # Fail loudly instead.
    CLI_FLOOR=2.1.295; \
    # Format-check FIRST: `sort -V` ranks non-numeric strings (`latest`, `abc`, `v2.1.1`)
    # ABOVE the floor, so it would fail OPEN on them. That is a plausible operator mistake,
    # not a theoretical one: an old .env.example invited `latest` for UV_VERSION and
    # PNPM_VERSION. Reject anything that is not a plain dotted-numeric version, so the
    # failure names the real problem instead of misfiring later.
    case "${CLAUDE_CODE_VERSION}" in \
        ''|*[!0-9.]*|.*|*.) \
            echo "ERROR: CLAUDE_CODE_VERSION='${CLAUDE_CODE_VERSION}' is not a dotted-numeric version." >&2; \
            echo "       Pin an exact version (e.g. 2.1.220): 'latest' is NOT supported here:" >&2; \
            echo "       the image must be reproducible, and a floating tag cannot be floor-checked." >&2; \
            exit 1 ;; \
    esac; \
    if [ "$(printf '%s\n%s\n' "$CLI_FLOOR" "${CLAUDE_CODE_VERSION}" | sort -V | head -1)" != "$CLI_FLOOR" ]; then \
        echo "ERROR: CLAUDE_CODE_VERSION=${CLAUDE_CODE_VERSION} is below the floor ($CLI_FLOOR)." >&2; \
        echo "       $CLI_FLOOR is the managed requiredMinimumVersion: a session on an older CLI exits" >&2; \
        echo "       at startup, so this image would start none whenever the start-time update cannot run." >&2; \
        echo "       Most likely cause: a stale .env pinning an old CLAUDE_CODE_VERSION." >&2; \
        echo "       The Makefile's '-include .env' beats its own default AND the Dockerfile ARG." >&2; \
        echo "       Fix: update (or delete) CLAUDE_CODE_VERSION in your .env, then rebuild." >&2; \
        exit 1; \
    fi; \
    npm install -g @anthropic-ai/claude-code@${CLAUDE_CODE_VERSION} --prefix /opt/claude-code; \
    npm cache clean --force; \
    chown -R ${CLAUDE_UID}:${CLAUDE_GID} /opt/claude-code; \
    # --- GUARD 2: the installed binary really IS the pinned version ---------------
    # Without this the pin is decorative: a RUN that resolved `@latest`, or an npm that
    # served something else, would go unnoticed (the old line ran `claude --version` but
    # compared it to nothing).
    installed="$(/opt/claude-code/bin/claude --version | awk '{print $1}')"; \
    if [ "$installed" != "${CLAUDE_CODE_VERSION}" ]; then \
        echo "ERROR: pinned CLAUDE_CODE_VERSION=${CLAUDE_CODE_VERSION} but the installed CLI reports '$installed'." >&2; \
        exit 1; \
    fi; \
    echo "Claude Code $installed installed (>= $CLI_FLOOR, the managed requiredMinimumVersion)"

# Bake pnpm + yarn at build time (registry reachable here) so JS dev servers
# never need a runtime corepack/registry fetch for the package-manager binary
# itself, that download is a 10s-timeout failure point in locked-down/flaky
# container networks. `manage-package-manager-versions=false` stops pnpm from
# trying to self-switch to a repo's pinned `packageManager` version at runtime
# (which would re-introduce the same fetch); the baked pnpm is used instead.
# yarn 1.x already ships in the base image; only pnpm needs baking.
RUN npm install -g pnpm@${PNPM_VERSION} \
    && npm cache clean --force \
    && printf 'manage-package-manager-versions=false\n' > /usr/local/etc/npmrc \
    && pnpm --version && yarn --version
# `manage-package-manager-versions=false` (pnpm setting; also via env so it
# holds for any user) stops pnpm self-switching to a repo's pinned
# `packageManager` version at runtime, which would re-trigger a registry fetch.
ENV COREPACK_ENABLE_DOWNLOAD_PROMPT=0 \
    npm_config_manage_package_manager_versions=false

# --- mise: rootless polyglot toolchain + CLI-binary provisioning -------
# Bake `mise` so a session can provision language toolchains and prebuilt CLIs
# as UID 1000 with NO root:
#   mise use node@22 / python@3.12 / go@1.23 / rust      (language toolchains)
#   mise use aqua:owner/tool | github:owner/tool         (arbitrary prebuilt CLIs)
# `pipx:` CLIs reuse the baked `uv` automatically, mise's `pipx.uvx` defaults
# true whenever `uv` is on PATH (it is, baked above). System `.so` libraries are
# NOT in scope for mise (the curated worker-apt tier that used to close that gap was
# retired along with the worker broker it was scoped to).
#
# Pinned + checksummed IN-REPO: this repo's whole thesis is supply-chain
# containment, so mise is NOT installed by piping a remotely-served `mise.run`
# script into a shell. Instead we download the pinned release binary straight
# from GitHub releases (github.com is already on the egress allowlist) and
# verify its SHA256 against a digest hardcoded here BEFORE installing: a
# tampered/served-wrong binary fails the build. Reproducible, not "latest".
# Bump: change MISE_VERSION and BOTH digests together, from the release's
# published SHASUMS256.txt (the `-linux-x64` / `-linux-arm64` raw-binary rows).
ARG MISE_VERSION=v2026.7.5
ARG MISE_SHA256_AMD64=5f7ab76afdf0780d12edeaa67e908094e9ccf7924cfe203e415c1cfb87bbf778
ARG MISE_SHA256_ARM64=41fcf744050bfa27f9871e2151ac6f44b5ce2741424b3d5282b92becc71e6bc4
RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
      amd64) misearch=x64;   sha="${MISE_SHA256_AMD64}" ;; \
      arm64) misearch=arm64; sha="${MISE_SHA256_ARM64}" ;; \
      *) echo "mise: unsupported arch '$arch'" >&2; exit 1 ;; \
    esac; \
    curl -fsSL \
      "https://github.com/jdx/mise/releases/download/${MISE_VERSION}/mise-${MISE_VERSION}-linux-${misearch}" \
      -o /tmp/mise; \
    echo "${sha}  /tmp/mise" | sha256sum -c -; \
    install -m 0755 /tmp/mise /usr/local/bin/mise; \
    rm -f /tmp/mise; \
    mise --version

# --- just: command runner ------------------------------------------------
# Bake `just` (https://github.com/casey/just) so every session has a task
# runner available with no per-container provisioning step.
#
# Pinned + checksummed IN-REPO, same rationale as mise above: no piping a
# remote install script into a shell. Download the pinned release tarball
# straight from GitHub releases and verify its SHA256 against a digest
# hardcoded here BEFORE installing: a tampered/served-wrong tarball fails
# the build. Reproducible, not "latest".
# Bump: change JUST_VERSION and BOTH digests together, from the release's
# published SHA256SUMS (the `x86_64-unknown-linux-musl` / `aarch64-unknown-linux-musl` rows).
ARG JUST_VERSION=1.58.0
ARG JUST_SHA256_AMD64=4a5cc2f53e6f0f8c59092a6cc38291eb729d46a7dd95d3ae582008881b84931d
ARG JUST_SHA256_ARM64=748237128c4c40cbdabc65e841d05ceba13cc23a91eaba395495894c1d9764df
RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
      amd64) justarch=x86_64;  sha="${JUST_SHA256_AMD64}" ;; \
      arm64) justarch=aarch64; sha="${JUST_SHA256_ARM64}" ;; \
      *) echo "just: unsupported arch '$arch'" >&2; exit 1 ;; \
    esac; \
    curl -fsSL \
      "https://github.com/casey/just/releases/download/${JUST_VERSION}/just-${JUST_VERSION}-${justarch}-unknown-linux-musl.tar.gz" \
      -o /tmp/just.tar.gz; \
    echo "${sha}  /tmp/just.tar.gz" | sha256sum -c -; \
    tar -xzf /tmp/just.tar.gz -C /tmp just; \
    install -m 0755 /tmp/just /usr/local/bin/just; \
    rm -f /tmp/just.tar.gz /tmp/just; \
    just --version

# --- yq: YAML/JSON/TOML processor ----------------------------------------
# Pinned + checksummed IN-REPO, same rationale as mise and just above.
# Bump: change YQ_VERSION and BOTH digests together, from the release's
# published `checksums` file (the SHA-256 column, per `checksums_hashes_order`).
ARG YQ_VERSION=v4.54.1
ARG YQ_SHA256_AMD64=8e34fc298390875de416e6a4afcb8cabeceb25d9aa8506c1a2f9353cf702ea5f
ARG YQ_SHA256_ARM64=189088da0c6429ec5178dfaab1a114805f6cab0b61b165ab236efedf1d57a71b
RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
      amd64) sha="${YQ_SHA256_AMD64}" ;; \
      arm64) sha="${YQ_SHA256_ARM64}" ;; \
      *) echo "yq: unsupported arch '$arch'" >&2; exit 1 ;; \
    esac; \
    curl -fsSL \
      "https://github.com/mikefarah/yq/releases/download/${YQ_VERSION}/yq_linux_${arch}" \
      -o /tmp/yq; \
    echo "${sha}  /tmp/yq" | sha256sum -c -; \
    install -m 0755 /tmp/yq /usr/local/bin/yq; \
    rm -f /tmp/yq; \
    yq --version

# --- Shared, persistent tool cache -----------------------------------
# One shared /cache tree holds mise's install store + the language package-manager
# caches, so a toolchain/CLI provisioned once is reused across container restarts
# AND across parallel workers (the ENV block below points MISE_DATA_DIR + CARGO_HOME
# + GOPATH/GOMODCACHE + the npm/uv/pip caches here). claude-launch / claude-compose-gen
# mount a SHARED named volume (default `claude-cache`) at /cache; because every
# container runs THIS image (same OS/arch), mise's cross-machine store caveat does not
# apply, so the install store is safe to share.
#
# Baked here, owned by the claude user, so the design is FAIL-SAFE by construction:
#   - Volume mounted  → docker seeds the fresh named volume from these dirs (ownership
#     preserved), and all workers share it.
#   - No volume       → /cache is just this image-layer dir: provisioning still works,
#     writes land in the container's own layer (per-container, ephemeral): a missing
#     cache never errors a launch, it only forgoes the cross-container hit.
# Version SELECTION stays per-container (mise reads /workspace/mise.toml, a per-container
# mount), so the shared store is read-mostly: installs are content-addressed by version
# and each tool (mise/cargo/go/npm) locks its own writes: concurrent workers append to
# the shared store without corrupting each other. The re-fetchable download sub-caches
# are what claude-disk-gc --cache trims when the volume exceeds CLAUDE_CACHE_MAX_MIB;
# the installed toolchains are kept.
RUN set -eux; \
    mkdir -p /cache/mise /cache/cargo /cache/go/pkg/mod /cache/go/bin \
             /cache/npm /cache/uv /cache/pip /cache/blender; \
    chown -R ${CLAUDE_UID}:${CLAUDE_GID} /cache

# --- Private per-container state -------------------------------------
# /cache above is SHARED by every container on the host (same UID), so it holds tool caches
# only. A database, a key or a token goes in /state: each container's own claude-state-<name>
# volume, mounted by claude-launch / claude-compose-gen into that container alone
# (CLAUDE_STATE_DIR). Baked owned by the agent user, mode 700, so Docker seeds a fresh volume
# with that owner and mode; entrypoint.sh 2c re-asserts both on every boot.
RUN install -d -o ${CLAUDE_UID} -g ${CLAUDE_GID} -m 700 /state

# --- Optional: headless Chromium + chrome-devtools-mcp (frontend debugging) --
# Build with `--build-arg WITH_BROWSER=1` (or `make build-browser`) to bake a
# headless Chromium and the official Chrome DevTools MCP server. A session on
# this variant AUTO-ENABLES the chrome-devtools MCP: no second flag needed:
# the entrypoint (§10b) detects the baked binaries on PATH and registers it, so
# the agent can drive, inspect, and debug any frontend (navigate, evaluate,
# console, network, Lighthouse, screenshots, perf traces, heap snapshots: 55+
# tools). `CLAUDE_BROWSER=1`/`--browser` still force it (and fail loud on a lean
# image); `CLAUDE_BROWSER=0`/`--no-browser` opts out. Default is OFF: the lean
# image is unchanged unless you opt in. ~200 MB delta when on.
ARG WITH_BROWSER=0
# Pin to the latest verified release. Bump via the build arg.
# NOTE: must be >=1.0, §10b passes --chromeArg=--no-sandbox, and 0.x has no
# --chromeArg option. yargs SILENTLY IGNORES unknown flags, so on 0.x the
# sandbox flag vanished and every Chrome launch died with "No usable sandbox!",
# surfacing to the agent as "Target closed" on the first tool call. The
# --help assertion below fails the build if the pin ever regresses.
ARG CHROME_DEVTOOLS_MCP_VERSION=1.6.0
RUN set -eux; \
    if [ "$WITH_BROWSER" = "1" ]; then \
        apt-get update; \
        # Debian's `chromium` package is multi-arch (amd64+arm64) and pulls in
        # every headless lib (nss, fontconfig, dbus, etc.) we'd otherwise have
        # to enumerate. The smaller `chromium-driver` (chromedriver) is not
        # needed: chrome-devtools-mcp drives Chrome via CDP directly.
        apt-get install -y --no-install-recommends chromium fonts-liberation; \
        apt-get clean; \
        rm -rf /var/lib/apt/lists/*; \
        npm install -g "chrome-devtools-mcp@${CHROME_DEVTOOLS_MCP_VERSION}"; \
        npm cache clean --force; \
        chromium --version; \
        chrome-devtools-mcp --help >/dev/null; \
        # Assert the pinned MCP actually SUPPORTS --chromeArg. Without this the
        # failure is invisible at build time (yargs drops unknown flags without
        # complaint) and only shows up as a dead browser at agent runtime.
        if ! chrome-devtools-mcp --help 2>&1 | grep -q -- '--chromeArg'; then \
            echo "FATAL: chrome-devtools-mcp@${CHROME_DEVTOOLS_MCP_VERSION} has no --chromeArg option;" >&2; \
            echo "       entrypoint.sh §10b needs it to pass --no-sandbox. Pin >=1.0." >&2; \
            exit 1; \
        fi; \
    else \
        echo "WITH_BROWSER=0: skipping Chromium + chrome-devtools-mcp"; \
    fi
# Image-capability label: bin/claude-launch reads this to fail early (loud,
# actionable) if --browser is requested against a non-browser image. (The
# in-container entrypoint can't read its own image labels, so it auto-detects
# the variant by probing the baked binaries on PATH instead.)
LABEL claude.browser="${WITH_BROWSER}"

# --- Non-root user ------------------------------------------------------------
# The entrypoint starts as root (sshd, volume chown) then drops to this user
# for the Claude Code process via gosu.
# The node:*-slim base ships a `node` user/group at 1000:1000, so reuse
# (rename) whatever owns the requested UID/GID rather than failing on collision.
RUN set -eux; \
    if getent group "${CLAUDE_GID}" >/dev/null; then \
        groupmod -n "${CLAUDE_USER}" "$(getent group ${CLAUDE_GID} | cut -d: -f1)"; \
    else \
        groupadd -g "${CLAUDE_GID}" "${CLAUDE_USER}"; \
    fi; \
    if getent passwd "${CLAUDE_UID}" >/dev/null; then \
        old="$(getent passwd ${CLAUDE_UID} | cut -d: -f1)"; \
        usermod -l "${CLAUDE_USER}" -d /home/${CLAUDE_USER} -m \
                -s /bin/bash -g "${CLAUDE_GID}" "$old"; \
    else \
        useradd -m -u "${CLAUDE_UID}" -g "${CLAUDE_GID}" -s /bin/bash "${CLAUDE_USER}"; \
    fi; \
    # .local/share/containers: a --containers session mounts its image store here, and a
    # volume mounted on a missing path would leave its parents root-owned.
    mkdir -p /home/${CLAUDE_USER}/.ssh /home/${CLAUDE_USER}/.claude /workspace \
             /home/${CLAUDE_USER}/.local/share/containers \
             /etc/ssh/host-keys /opt/claude-config /run/sshd; \
    chown -R ${CLAUDE_UID}:${CLAUDE_GID} /home/${CLAUDE_USER} /workspace; \
    chmod 700 /home/${CLAUDE_USER}/.ssh

# --- Key inputs ---------------------------------------------------------------
# The host bind-mounts authorized_keys and the git key into /etc/claude. A bind mount keeps
# the host file's owner, which on a single-user host is the agent's own UID, so the file's mode
# protects nothing: this directory does. Root-owned and mode 700 from the image on, so the
# agent can open neither file even before the entrypoint (§4) re-asserts it; root reads both.
RUN install -d -o root -g root -m 700 /etc/claude

# --- sshd config --------------------------------------------------------------
COPY sshd_config /etc/ssh/sshd_config
# RevokedKeys (sshd_config): the entrypoint writes the git key's public half here at every boot.
# Baked empty so sshd never starts without it: an unreadable RevokedKeys refuses every key.
RUN install -o root -g root -m 644 /dev/null /etc/ssh/revoked_keys

# --- Baked-in Claude config + entrypoint --------------------------------------
# Root's, readable by all and writable by root only (the chmod below, whatever the build
# context's modes): the entrypoint copies it into the agent's config dir at every start, so a
# file or symlink the agent could leave here would be copied as root.
COPY claude-config/ /opt/claude-config/
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
# Its numbered sections, sourced in order by entrypoint.sh (root's, read-only to everyone else).
COPY --chmod=644 entrypoint.d/*.sh /usr/local/lib/claude/entrypoint.d/
COPY bin/claude-launcher /usr/local/bin/claude
COPY bin/claude-session /usr/local/bin/claude-session
# The tmux server's start, and the shell of its panes: a stray SIGTERM does not end the server.
COPY --chmod=755 bin/claude-tmux /usr/local/bin/claude-tmux
COPY --chmod=755 bin/pane-shell.pl /usr/local/bin/claude-pane-shell
COPY bin/claude-dev /usr/local/bin/claude-dev
COPY bin/claude-autopilot /usr/local/bin/claude-autopilot
COPY bin/claude-enqueue /usr/local/bin/claude-enqueue
COPY bin/claude-scm-observer /usr/local/bin/claude-scm-observer
COPY bin/claude-egress-firewall /usr/local/bin/claude-egress-firewall
COPY bin/claude-secret-guard /usr/local/bin/claude-secret-guard
COPY bin/claude-rc-watchdog /usr/local/bin/claude-rc-watchdog
COPY bin/claude-usage-watchdog /usr/local/bin/claude-usage-watchdog
COPY bin/claude-session-id /usr/local/bin/claude-session-id
COPY bin/claude-sessions /usr/local/bin/claude-sessions
# Frees the /scratch folders of gone sessions; claude-sessions' supervise loop runs it.
COPY bin/claude-scratch-reap /usr/local/bin/claude-scratch-reap
# Ends the agent's processes orphaned to PID 1 for over CLAUDE_ORPHAN_MAX_AGE (entrypoint §12h).
COPY bin/claude-orphan-reaper /usr/local/bin/claude-orphan-reaper
# Installs a kit (a plugin marketplace from a git URL, its plugins, an optional start command)
# declared by CLAUDE_EXTRA_MARKETPLACES / CLAUDE_EXTRA_PLUGINS / CLAUDE_EXTRA_START_CMD.
COPY bin/claude-kit /usr/local/bin/claude-kit
COPY bin/claude-healthcheck /usr/local/bin/claude-healthcheck
# The GPU guard (--gpu sessions; says "off" elsewhere) and the pinned Blender installer.
# `blender` on PATH runs the build claude-blender-install put in the shared /cache, or says
# how to install it. Wrapped rather than symlinked so the message names the fix.
COPY bin/claude-gpu /usr/local/bin/claude-gpu
COPY bin/claude-blender-install /usr/local/bin/claude-blender-install
# Heavy builds take turns container-wide (CLAUDE_BUILD_SLOTS slots, flock in $CLAUDE_STATE_DIR).
COPY bin/claude-build-slot /usr/local/bin/claude-build-slot
RUN printf '%s\n' \
      '#!/usr/bin/env bash' \
      '# blender: runs the pinned Blender that claude-blender-install put in the shared cache.' \
      'bin="${CLAUDE_BLENDER_ROOT:-/cache/blender}/current/blender"' \
      '[[ -x "$bin" ]] || { echo "blender: not installed yet. Run claude-blender-install (pinned, checksum-verified, into the shared /cache)." >&2; exit 127; }' \
      'exec "$bin" "$@"' \
      > /usr/local/bin/blender \
    && chmod 755 /usr/local/bin/blender
# _common.sh rides along because claude-disk-gc sources it.
COPY bin/_common.sh /usr/local/bin/_common.sh
# Storage/disk safety: claude-disk-gc is a standalone maintenance tool (docker system +
# builder prune, plus the shared-cache trim): run it manually or on your own
# cron/timer; no entrypoint path auto-starts it.
COPY bin/claude-disk-gc /usr/local/bin/claude-disk-gc
# Dependency manifest linter: warns on unpinned/`latest` specs in a repo's
# mise.toml / package.json (or refuses under --strict), so an agent-committed manifest
# stays reproducibly pinned. Advisory by default; never blocks a session.
COPY bin/claude-deps-check /usr/local/bin/claude-deps-check
# Writes the "This container" section of the session's managed memory at every start (§7c).
COPY bin/claude-container-facts /usr/local/bin/claude-container-facts
# nproc ahead of /usr/bin: the cgroup quota, since GNU nproc prints OMP_NUM_THREADS (the
# per-process thread cap §12 sets) and agents read that as the CPU count.
COPY --chmod=755 bin/nproc /usr/local/bin/nproc
# This container's view of the shared mise shims, rebuilt at every start (§9b) and after a
# `mise use`: see the PATH note in the ENV block.
COPY bin/claude-mise-shims /usr/local/bin/claude-mise-shims
# Read-only probes of what GH_TOKEN can do on each repo (§12f, /run/claude/gh-check.txt).
COPY bin/claude-gh-check /usr/local/bin/claude-gh-check
# claude-reaper and claude-controller were REMOVED: the reaper pruned a spool
# only the retired broker ever wrote to, and the controller had collapsed to a
# pass-through to claude-autopilot.
COPY bash_profile /home/${CLAUDE_USER}/.bash_profile
RUN chmod +x /usr/local/bin/entrypoint.sh /usr/local/bin/claude /usr/local/bin/claude-session \
        /usr/local/bin/claude-dev /usr/local/bin/claude-autopilot \
        /usr/local/bin/claude-enqueue /usr/local/bin/claude-scm-observer \
        /usr/local/bin/claude-egress-firewall \
        /usr/local/bin/claude-secret-guard \
        /usr/local/bin/claude-rc-watchdog \
        /usr/local/bin/claude-usage-watchdog \
        /usr/local/bin/claude-session-id \
        /usr/local/bin/claude-sessions \
        /usr/local/bin/claude-scratch-reap \
        /usr/local/bin/claude-kit \
        /usr/local/bin/claude-healthcheck \
        /usr/local/bin/claude-gpu \
        /usr/local/bin/claude-blender-install \
        /usr/local/bin/claude-build-slot \
        /usr/local/bin/claude-disk-gc \
        /usr/local/bin/claude-deps-check \
        /usr/local/bin/claude-container-facts \
        /usr/local/bin/claude-mise-shims \
        /usr/local/bin/claude-gh-check \
    && chown -R root:root /opt/claude-config && chmod -R u=rwX,go=rX /opt/claude-config \
    && chown ${CLAUDE_UID}:${CLAUDE_GID} /home/${CLAUDE_USER}/.bash_profile

# mise interactive activation: APPEND to the user's stock ~/.bashrc
# (from /etc/skel via `useradd -m`) rather than overwriting it, so Debian's
# interactive aliases / history control / colored prompt survive for humans who
# SSH in to debug. A non-interactive shell already `return`s early in the stock
# file, and the guard below makes the snippet a no-op on its own too. Agent /
# non-interactive shells never source this: they resolve mise tools via the
# shims dir baked onto PATH (see the ENV block). bash_profile sources ~/.bashrc,
# so login shells reach it. `>>` create-or-append is correct whether or not the
# base image shipped a stock ~/.bashrc.
RUN printf '%s\n' \
      '' \
      '# mise: activate for INTERACTIVE shells only. Agent / non-interactive' \
      '# shells use the shims dir baked onto PATH (see the Dockerfile ENV), not this.' \
      '[[ $- == *i* ]] || return' \
      '# Shared tool cache: re-export the cache dirs so a fresh SSH shell that' \
      '# did NOT inherit the Dockerfile ENV (e.g. a non-tmux fallback shell) still' \
      "# activates mise against the SHARED store, not the home default. Agent shells get" \
      '# these from the Dockerfile ENV; this keeps interactive shells consistent.' \
      'export MISE_DATA_DIR="${MISE_DATA_DIR:-/cache/mise}"' \
      'export CARGO_HOME="${CARGO_HOME:-/cache/cargo}"' \
      'export GOPATH="${GOPATH:-/cache/go}"' \
      'export GOMODCACHE="${GOMODCACHE:-/cache/go/pkg/mod}"' \
      'export npm_config_cache="${npm_config_cache:-/cache/npm}"' \
      'export UV_CACHE_DIR="${UV_CACHE_DIR:-/cache/uv}"' \
      'export PIP_CACHE_DIR="${PIP_CACHE_DIR:-/cache/pip}"' \
      'command -v mise >/dev/null 2>&1 && eval "$(mise activate bash)"' \
      >> /home/${CLAUDE_USER}/.bashrc \
    && chown ${CLAUDE_UID}:${CLAUDE_GID} /home/${CLAUDE_USER}/.bashrc

# --- Reproducible manifest + install-script hardening ------------------
# Two supply-chain hardenings for AGENT-initiated installs, both baked into the
# `claude` USER's config so the BUILD (root, above) is untouched: the pinned
# `npm install -g` layers ran before this and as root, so a tampered dependency's
# lifecycle script can't fire during image build either way.
#
# 1. ignore-scripts=true in ~/.npmrc: npm/pnpm/yarn(1.x) all read it, so an
#    agent-run `npm i` / `pnpm i` in /workspace does NOT execute a dependency's
#    pre/post-install lifecycle scripts (the Nx/Shai-Hulud weaponized-package
#    vector). This is NECESSARY BUT NOT SUFFICIENT: documented bypasses remain
#    (git-dependency `.npmrc` git-binary override runs even under ignore-scripts,
#    PackageGate GHSA-wr8v-3jqh-9x36; native `binding.gyp`/node-gyp builds still
#    compile; pnpm lockfile-integrity gaps for HTTP/git tarball deps: CVE-2025-69263).
#    The residual is contained by the egress containment (curated egress + creds-unreachable-during-
#    fetch), not by this flag alone. See docs/package-provisioning-security.md.
#    ESCAPE HATCH (npm-native, no flag): a repo that genuinely needs install
#    scripts commits its own /workspace/.npmrc with `ignore-scripts=false`: a
#    project-level .npmrc overrides the user one, an explicit per-repo opt-in.
# 2. mise lockfile=true in the global mise config: makes a committed
#    /workspace/mise.lock authoritative: `mise install`/`use` records + reuses the
#    exact locked tool versions, so a pinned lock reinstalls identical versions
#    (from the shared cache) deterministically. Global config is always
#    trusted (it is mise's own, not a repo config), so it does not widen the
#    /workspace-only config-trust decision from the mise provisioner.
RUN set -eux; \
    printf 'ignore-scripts=true\n' > /home/${CLAUDE_USER}/.npmrc; \
    mkdir -p /home/${CLAUDE_USER}/.config/mise; \
    printf '[settings]\nlockfile = true\n' > /home/${CLAUDE_USER}/.config/mise/config.toml; \
    chown -R ${CLAUDE_UID}:${CLAUDE_GID} /home/${CLAUDE_USER}/.npmrc /home/${CLAUDE_USER}/.config

# --- Environment --------------------------------------------------------------
# Do NOT set DISABLE_TELEMETRY / DO_NOT_TRACK / CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC:
# they short-circuit Claude Code's GrowthBook feature-flag fetch, so the
# `tengu_ccr_bridge` gate falls back to its `false` default and Remote Control
# reports "not yet enabled for your account": even on an eligible account.
# Remote Control is the whole point of this image, so telemetry stays on.
# DISABLE_AUTOUPDATER is unrelated to the flag fetch. It is intentionally NOT set
# here (see the AUTO-UPDATER NOW ON BY DEFAULT note above the CLAUDE_CODE_VERSION
# ARG): auto-update is on by default, and an operator who wants a container to
# stay pinned must set DISABLE_AUTOUPDATER=1 themselves.
#
# mise + shared tool cache:
#  - MISE_DATA_DIR + CARGO_HOME/GOPATH/GOMODCACHE + npm/uv/pip caches point at the
#    shared /cache tree, so a toolchain/CLI installed by one container is a
#    cache hit for the next and for parallel workers. With no cache volume mounted
#    /cache is a plain image-layer dir → per-container installs (fail-safe).
#  - PATH is root's: system directories only. The image has no USER line, so the
#    entrypoint, everything it starts as root, the HEALTHCHECK and a plain `docker exec`
#    all run as root with it, and none of them may resolve a command from a directory the
#    agent can write (/state, the agent's home, /cache, /opt/claude-code).
#  - CLAUDE_AGENT_PATH is the agent's PATH, handed to every process that runs as the
#    agent (entrypoint.sh asclaude, so the tmux server, its panes, the watchdogs and the
#    sessions supervisor). It is root's PATH with these around it, `${PATH}` being the base
#    image's here: lead with THIS container's view of the mise shims (/state/mise-shims, or
#    ~/.local/share/claude-mise-shims without CLAUDE_STATE_DIR), which claude-mise-shims
#    fills with links to the shared shims of the tools that resolve here, so NON-interactive /
#    agent shells (`bash -c "…"`, the Claude Code process) resolve mise-installed tools
#    with no shell activation. The shared /cache/mise/shims holds a shim for every tool any
#    container installed, and one with no version set here answers `command -v` and then
#    fails, so it is NOT on PATH: a tool with no version reads "command not found". Also
#    prepend cargo/go bin so `cargo install` / `go install` CLIs resolve, then
#    /opt/claude-code/bin (the claude-owned npm prefix), and end with ~/.local/bin so a CLI
#    installed with `uv tool install` resolves by name; last, so nothing installed there
#    shadows a system or mise tool. Interactive shells get full `mise activate` via
#    ~/.bashrc (which re-exports these dirs, see the bashrc block). The dirs need
#    not be populated yet: mise creates + fills them (as UID 1000) on first `mise use`.
#    A `docker exec -u claude` starts with the system PATH; run a tool from these dirs
#    through the session (claude-attach) or `sh -c 'PATH=$CLAUDE_AGENT_PATH exec <tool>'`.
#  - MISE_TRUSTED_CONFIG_PATHS: auto-trust a `mise.toml` ONLY under /workspace
#    (the repo the agent is working on), a DELIBERATE, scoped supply-chain trade,
#    NOT a blanket "/", so the agent's own repo toolchain auto-applies while
#    any config outside /workspace still refuses to auto-run. See
#    docs/toolchain-provisioning.md and docs/shared-tool-cache.md.
#  - VTK_DEFAULT_OPENGL_WINDOW: VTK (and PyVista, build123d previews) renders offscreen
#    through EGL, which picks the NVIDIA driver on a --gpu session and Mesa llvmpipe
#    otherwise. Without it VTK first tries X, warns that there is no display, and only
#    then falls back to EGL.
ENV CLAUDE_USER=${CLAUDE_USER} \
    LANG=C.UTF-8 \
    VTK_DEFAULT_OPENGL_WINDOW=vtkEGLRenderWindow \
    CLAUDE_CONFIG_DIR=/home/${CLAUDE_USER}/.claude \
    CLAUDE_RC_DEBUG_LOG=/tmp/claude-rc-debug.log \
    NODE_NO_WARNINGS=1 \
    MISE_TRUSTED_CONFIG_PATHS=/workspace \
    MISE_DATA_DIR=/cache/mise \
    CARGO_HOME=/cache/cargo \
    GOPATH=/cache/go \
    GOMODCACHE=/cache/go/pkg/mod \
    npm_config_cache=/cache/npm \
    UV_CACHE_DIR=/cache/uv \
    PIP_CACHE_DIR=/cache/pip \
    CLAUDE_AGENT_PATH=/state/mise-shims:/home/${CLAUDE_USER}/.local/share/claude-mise-shims:/cache/cargo/bin:/cache/go/bin:${PATH}:/opt/claude-code/bin:/home/${CLAUDE_USER}/.local/bin
# Root's PATH (the first PATH note above), its own instruction so `${PATH}` in CLAUDE_AGENT_PATH
# is plainly the base image's.
ENV PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# Global npm prefix -> the claude-owned /opt/claude-code (see the Claude Code install
# section): what lets the auto-updater, and any agent `npm i -g`, write without root.
# Set only here, after every root `npm install -g` layer. It goes in the global npmrc,
# not ENV, so an SSH shell that did not inherit the Dockerfile ENV still resolves it.
RUN printf 'prefix=/opt/claude-code\n' >> /usr/local/etc/npmrc

EXPOSE 22

# Healthcheck: liveness (sshd, tmux, the `claude --remote-control` process)
# plus Remote Control link state read from the RC debug log, so a silently
# dropped RC link shows as `unhealthy` in `docker ps` / `claude-list`, not
# just an outright crash. The RC watchdog handles recovery; this is the
# sensor. start-period covers the git clone + first Claude launch.
HEALTHCHECK --interval=60s --timeout=15s --start-period=120s --retries=3 \
    CMD ["/usr/local/bin/claude-healthcheck"]

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]

# --- Provenance labels --------------------------------------------------------
# Which commit and CLI this image was built from, so a reader (claude-list, the
# rebuild script) can tell an image that is behind main. The Makefile and the
# compose-gen build args pass them; a bare `docker build` leaves them `unknown`,
# and an older image has none at all: readers show `unknown`, never fail. Last
# in the file on purpose: a new commit changes only these metadata lines, so
# every cached layer above stays a cache hit.
ARG GIT_COMMIT=unknown
ARG GIT_DIRTY=unknown
ARG BUILD_DATE=unknown
LABEL org.opencontainers.image.revision="${GIT_COMMIT}" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      claude.dirty="${GIT_DIRTY}" \
      claude.cli-version="${CLAUDE_CODE_VERSION}"
