# Contributing

Mars is an early-stage project under active development.

## Before changing code

- Read the [README](README.md) and the active development branch documentation.
- Base feature work on [`dev/headless-core`](https://github.com/krtvysinghhhh/Mars/tree/dev/headless-core) unless the change is specifically for the `main` landing-page/docs.
- Keep changes small and verifiable. Do not include secrets, credentials, or personal data.

## Verification

For the `main` storage prototype:

```sh
python3 tests/storage.py -v
python3 tests/storage.py bench
```

For the development branch, run the checks documented in that branch (`sh scripts/verify.sh`).

## Pull requests

Include:

- the problem being solved,
- the branch/commit tested,
- exact commands run,
- results and any known limitations.
