# Security

## Sensitive Data Policy

Do not commit credentials, tokens, private keys, certificates, production database dumps, or personal data.

Do not commit any `.env*` file. The repository ships no `.env` template: there are no credentials to configure, and running the app needs no environment variables. (Tests may point the app at a scratch App Group through the test-only `DEVPULSE_APP_GROUP_*` overrides; see `docs/test-signing-modes.md`.)

Before pushing, run:

```sh
git diff --cached
git status
```

The repository also installs a local pre-commit hook that blocks common secret patterns in staged files.
