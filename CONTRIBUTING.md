# Contributing to claude-containers

The org-wide guide applies here: https://github.com/cosyte/.github/blob/main/CONTRIBUTING.md. This
file adds only what is specific to claude-containers. This repo is bash, `make`, and Docker, not a
published package, so where the two differ, follow this file: the org guide's pnpm pipeline and its
changeset step do not apply here, and the gate below replaces them.

The most useful contributions are a reproduction, a host and runtime combination we have not
tried, or a narrow fix. Read [SECURITY.md](./SECURITY.md) before filing anything security-shaped:
several plausible reports are documented non-goals, and vulnerabilities go through private
reporting rather than an issue.

## Filing an issue

1. Include your host OS, `docker version`, and `runc --version`; a surprising number of failures
   here are host-runtime issues.
2. Include the exact `claude-launch` or `claude-compose-gen` command, the relevant env vars, and
   `docker logs <container>` around the failure.
3. **Redact before pasting.** Logs from this stack can contain tokens, OAuth credentials, and repo
   contents. `GH_TOKEN`, `.credentials.json`, and SSH key material must never appear in an issue.
4. Say which mode you were in: interactive, autopilot, queue, or SCM observer. They fail
   differently.

## Opening a pull request

1. **Run the gates locally before pushing:**
   ```bash
   pnpm install --frozen-lockfile   # once: the dash gate, the one devDependency
   pnpm lint      # make lint (bash -n, shellcheck -S warning, hadolint; `mise install` once) plus the no-em-dash check
   pnpm test      # every unit suite, in parallel (no Docker required); TEST_JOBS caps it
   ```
   Both must be clean. CI's `ci` and `no-emdash` jobs run the same.
2. The image smoke test (`test/smoke.sh`) builds the image and exercises a real container. CI's
   `smoke` job runs it when a PR touches the Dockerfile, `entrypoint.sh`, `entrypoint.d/`,
   `sshd_config`, `bash_profile`, `bin/`, `claude-config/`, `scripts/`, `containers/`,
   `test/smoke.sh`, the Makefile, `docker-compose.yml`, `.dockerignore`, or `ci.yml`, on every
   push to `main`, on the nightly run (05:29 UTC), and on a manual run (`gh workflow run ci.yml`). The job runs on
   every PR, so the `smoke` check always reports: its first step,
   `scripts/smoke-needed.sh`, decides from the PR's diff, and on any other PR the build and test
   steps are skipped and the job passes without building the image. A full smoke takes about 3
   minutes with a warm layer cache, 8 cold, and the parts that need a GPU, routable IPv6, or a
   firewall report SKIP on a hosted runner.
   `make smoke` locally stays optional.
3. Update the docs in the same PR. `README.md` is **load-bearing operator documentation**: if a
   command in it fails on a fresh clone, that is a bug.

## What this repo is made of

Bash, `make`, and Docker. It ships no package and has **zero runtime
dependencies**: `package.json` exists only so CI and the unit suites have a
task runner. Do not add a dependency without a strong reason.

- `bin/`: the operator CLIs (`claude-launch`, `claude-compose-gen`,
  `claude-autopilot`, `claude-disk-gc`, …), sharing `bin/_common.sh`.
  A flag both `claude-launch` and `claude-compose-gen` take is one row of
  `shared_flag_row` there (parsed and validated once, the same message in both tools);
  `test/flags-unit.sh` holds them to it.
- `entrypoint.sh` and `entrypoint.d/`: the container boot path, in numbered sections.
  Most behavior lives here. `entrypoint.sh` is the loader: it sources `entrypoint.d/NN[x]-name.sh`
  in number order (the files are listed in `docs/architecture.md`); the sections not yet
  moved there are still inline below its loop. `test/lib/entrypoint.sh` gives a suite a
  section's file (`ep_section 7a`), the whole boot path in run order (`ep_boot`), or the
  section numbers the loader announces (`ep_order`, which `test/smoke.sh` expects in the boot
  log, so a new section needs no list edited).
- `test/*.sh`: Docker-free unit suites, one per area. `pnpm test` is `test/run-all.sh`: it runs
  `test/unit.sh` and every `test/*-unit.sh` (a glob, so a new suite needs no list edited) in
  parallel and prints a PASS/FAIL summary with seconds. CI runs the same suites.
- `docs/`: architecture, provisioning, security, troubleshooting.

## Conventions that bite

- **Do not quote values in `.env`.** The file is read both by bash `source` and
  by `docker --env-file`; the latter keeps quotes literally, so a quoted value
  arrives with the quotes attached.
- **A removed flag must refuse, not silently no-op.** When something is deleted,
  the old flag stays as an error that names where it went. A silent no-op turns
  an operator's explicit request into nothing.
- **Fail closed on safety, fail open on connectivity.** The credential guards
  refuse to boot rather than run degraded. Egress lockdown does
  the opposite on purpose: it logs loudly and leaves egress unrestricted rather
  than bricking a session.
- **Never add a log line carrying workspace or prompt content** to debug a
  failure. Assume anything logged may be read by someone who should not see the
  repo.
- **The Claude Code version pin is declared in several places and a unit suite
  enforces that they agree** (`test/cli-version-unit.sh`). Bump them together,
  and note that bumping it changes which *model* the `opus` alias resolves to,
  not just which CLI ships.

## License

By contributing you agree your contribution is licensed under the
[MIT License](./LICENSE) that covers this project.
