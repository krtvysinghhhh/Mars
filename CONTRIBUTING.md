# Contributing

Mars is in active development.

## Before changing code

- Read the [README](README.md), [DEVELOPMENT.md](DEVELOPMENT.md), and [HANDOFF.md](HANDOFF.md).
- Keep changes small and verifiable. Do not include secrets, credentials, or personal data.
- Preserve existing local work and avoid destructive git operations.

## Verification

Run the repository checks relevant to your change:

```sh
sh scripts/verify.sh
```

For storage-only prototype checks on the legacy `main` snapshot, use `python3 tests/storage.py -v`.

## Pull requests

Include:

- the problem being solved,
- the branch/commit tested,
- exact commands run,
- results and known limitations.
