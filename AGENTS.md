# AGENTS.md

The Docker image, host launchers, and in-container tools that run isolated, long-lived Claude Code
sessions. Bash, `make`, and Docker, with no runtime dependencies: `package.json` is only a task
runner, and the repository ships no package. `README.md` is the operator documentation.

## Build and test

Run `mise install` once, for the `shellcheck` and `hadolint` that the lint step needs (pinned in
`mise.toml`), and `pnpm install --frozen-lockfile` once, for the dash gate (the one
devDependency). pnpm is the version `packageManager` pins; Node 22.14 or later.

```sh
pnpm lint      # bash -n, shellcheck -S warning, hadolint, then the dash gate
pnpm test      # every unit suite in parallel, no Docker
make build     # build the image for the host and load it (Docker)
make smoke     # build the image, then run test/smoke.sh against it (Docker)
```

## The gate

Run `make gate-quick` from the repository root before you push: `make lint`, then the dash gate
(`pnpm exec cosyte-no-emdash`) over every tracked file, then `test/run-all.sh`. A failing step stops
it. CI's `ci` job runs the same target, and its `no-emdash` job runs the dash gate again. CI's
`no-emdash-messages` job reads the pull request title, body, and commit messages and reports without
blocking, so check them first with `pnpm exec cosyte-no-emdash --stdin "PR text"`. CI's `smoke` job
runs on every pull request; when one touches an image path (`scripts/smoke-needed.sh` decides), it
builds the image and runs `test/smoke.sh`, so wait for it as well. A change to `.github/workflows/`
also passes `actionlint`.

## Rules

- Explanation of how something works belongs in `docs-content/`, the pages docs.cosyte.com
  publishes. `docs/` holds the operator documentation by topic, and the unit suites read it.
  `docs-content/` holds the same material arranged for the site: intro, installation, quickstart,
  how-to guides, explanation, reference, troubleshooting, and the testing and performance pages,
  with `docs-content/sidebars.json` listing each page once. A change to what a reader of `docs/`
  sees goes into the matching `docs-content/` page in the same pull request.
- No em or en dash in any file, commit, or pull request text, and a brace or an angle bracket
  outside code is written in code, since the site compiles each page as MDX.
- Never weaken a container's security default: the non-root user, `--cap-drop ALL` and
  `no-new-privileges`, the network and egress settings, and read-only mounts. Every session on a
  host runs in this image, so a weakened default reaches all of them.
- This repository is public. Use placeholder names only (`me/x`, `myproj`, `acme/*`, "the
  owner"): never a person, a private repository, a host, an email address, a LAN address, or an
  internal work-item ID. Real patient data and real credentials never enter a file, a fixture, a
  log, or an issue.

## Contributing

Work on a branch and open a pull request against `main`. The title is `type(scope): description`,
where the type is one of feat, fix, docs, chore, ci, build, refactor, test, perf, revert, or
style, and the scope is required; a squash merge makes the title the commit on `main`. The body
has four headings in this order: What, Why, Proof, and Choices. Proof lists each check you ran
with its result, and Choices lists every decision nobody asked for, or says "None." A new
launcher flag or `CLAUDE_*` or `GIT_*` variable gets its docs in the same pull request.
[CONTRIBUTING.md](./CONTRIBUTING.md) covers issues, the smoke test, and the conventions that
bite here.
