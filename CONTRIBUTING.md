# Contributing

Mars is an early-stage project under active development.

## Before changing code

- Read [AGENTS.md](AGENTS.md), the [README](README.md), and the [development guide](docs/development.md).
- Base all new work on `main` (the canonical default branch). Use scoped branch prefixes: `feat/*`, `fix/*`, `platform/*`, `release/*`, or `integration/*`.
- Use lowercase paths unless tooling or discovery requires conventional casing.
  Use an intermediate `git mv` for case changes and update every caller.
- Extend the existing guides under `docs/`. Keep root documentation minimal.
  Leave diagnostics outside tracked paths and omit session handoffs and completion reports.
- Document shipped behavior, cover changes with tests and use concise, atomic commits.
  Preserve compatibility, attribution and security boundaries. Justify new dependencies
  and abstractions with a concrete need.
- Keep changes small and verifiable. Do not include secrets, credentials, or personal data.
- Preserve existing local work and commit history; prefer normal merge commits or fast-forward integration into `main` rather than squash merges or history rewrites.

## Verification

Run the repository checks relevant to your change:

```sh
sh scripts/verify.sh
```

For the `main` storage prototype:

```sh
python3 tests/storage.py -v
python3 tests/storage.py bench
```

For native changes also run `sh scripts/mac.sh` on macOS.

## Pull requests

Include:

- the problem being solved,
- the branch/commit tested,
- exact commands run,
- results and known limitations.
