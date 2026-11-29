# Security

## Sensitive Data Policy

Do not commit credentials, tokens, private keys, certificates, production database dumps, or personal data.

Do not commit any `.env*` file. The repository ships no `.env` template: the app reads no environment variables at build or run time, and there are no credentials to configure.

Before pushing, run:

```sh
git diff --cached
git status
```

The repository also installs a local pre-commit hook that blocks common secret patterns in staged files.
