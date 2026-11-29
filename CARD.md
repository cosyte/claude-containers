# claude-containers card

For agents in sibling repos: what this repo offers, how to hand it work, and what it does not do.
The Docker image, launchers and session tools that run isolated Claude Code sessions.

## Offers

- The image: `Dockerfile` + `entrypoint.sh` (boot path: a loader, sections in `entrypoint.d/`); `make build`.
- Host CLIs in `bin/`: `claude-launch` (one container), `claude-compose-gen` (a stack from a
  scenario `.conf`), `claude-list`, `claude-attach`, `claude-stop`, `claude-rm`, `claude-logs`,
  `claude-account-login`, `claude-disk-gc`.
- In-container tools in `bin/`: `claude-sessions` (several sessions per container),
  `claude-kit` (installs a plugin marketplace at boot), `claude-gpu` + `claude-blender-install`
  (GPU guard), `claude-build-slot` (heavy builds take turns container-wide), `claude-deps-check`
  (pin linter), `claude-autopilot` + `claude-enqueue` (unattended mode, its queue),
  `claude-egress-firewall`, `claude-secret-guard`.
- Baked-in config every session gets: `claude-config/` (global `CLAUDE.md`, `CLAUDE.gpu.md`,
  `settings.json`, `skills/`, `commands/`, `mcp/`, `plugins/`).
- Operator docs: `README.md` (load-bearing) and `docs/*.md`.

## Hand it work

Make the change directly: a branch, a pull request against `main` with a title
`type(scope): description`, and a squash merge once its checks pass (`smoke` included when it
builds). The ruleset names the checks a merge waits for:
`gh api repos/cosyte/claude-containers/rules/branches/main`.

The pull request body has four headings, in this order:

- **What**: the exact behavior, flag, variable, or file, with its name and default, and which of
  image, `entrypoint.sh`, `bin/<tool>`, `claude-config/`, docs it touches.
- **Why**: the problem, in one or two lines, and what happens to existing containers and `.env`
  files (a removed flag must refuse).
- **Proof**: each check run and its result, including the unit suite (`test/<area>-unit.sh`) that
  covers the change.
- **Choices**: every decision nobody asked for, or "None."

## Interfaces

- Session spec `NAME [key=value ...]` (`CLAUDE_SESSIONS`, `--session`): `docs/sessions.md`.
- Kit hook `CLAUDE_EXTRA_MARKETPLACES` / `_PLUGINS` / `_START_CMD`: `docs/kits.md`.
- Environment variables: `docs/environment-variables.md`, the most-used in `README.md`, every one in
  `.env.example`.
- Scenario `.conf` format (one generator flag per line): `scenarios/example.conf.example`.
- Claude Code version pin: `Makefile` `CLAUDE_CODE_VERSION` and its other declarations, kept equal
  by `test/cli-version-unit.sh`.
- Baked global `CLAUDE.md` content contract: `test/pkg-install-guide-unit.sh`.
- Gate: `make gate-quick` per change, `make gate-full` the same (CI's `ci` job runs it);
  `make smoke` locally.

## Not here

- Goal programs, task queues and planning tools: an outside kit, installed through the kit hook.
  Ask that kit's repo.
- Project code, deployment scenario `.conf` files and stack `.env` files: the owner's deployment
  repos, never this public one.
- Reusable library code: the shared-code repo, not this one (bash + make + Docker, no deps).
