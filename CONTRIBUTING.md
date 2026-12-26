# Contributing

Mars is an early-stage project under active development.

## Before changing code

- Read the [README](README.md), [DEVELOPMENT.md](DEVELOPMENT.md), and [HANDOFF.md](HANDOFF.md).
- Base feature work on [`dev/headless-core`](https://github.com/krtvysinghhhh/Mars/tree/dev/headless-core) unless the change is specifically for the `main` landing page or docs.
- Keep changes small and verifiable. Do not include secrets, credentials, or personal data.
- Preserve existing local work and avoid destructive git operations.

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
