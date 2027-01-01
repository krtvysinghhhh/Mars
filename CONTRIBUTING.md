# Contributing

Mars is an early-stage project under active development.

## Before changing code

- Read [AGENTS.md](AGENTS.md), [README.md](README.md), [DEVELOPMENT.md](DEVELOPMENT.md), and [HANDOFF.md](HANDOFF.md).
- Base all new work on `main` (the canonical default branch). Use scoped branch prefixes: `feat/*`, `fix/*`, `platform/*`, `release/*`, or `integration/*`.
- Keep commits atomic and verifiable at logical engineering boundaries. Do not include secrets, credentials, or personal data.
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
