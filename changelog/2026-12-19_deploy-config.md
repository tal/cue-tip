# Deploy config

- Added `.config/deploy.yml` for the `tal:deploy` skill: target `push`, channel `release`.
- `/deploy` fast-forwards `origin/release` to `main`, then follows `release.yml` for up to 100 minutes (the job's own limit is 90).
- Successful deploys get a `builds/push/release/<sha>` tag. CI still makes its own `v<MARKETING_VERSION>-build.<n>` tag and GitHub Release.

## Learned / corrected

- The `testflight` target doesn't fit: the app is not sandboxed and ships with Developer ID.
- The 2026-12-14 release workflow entry is out of date: all six secrets are now set, and `origin/release` exists at `83dcf58`, 11 commits behind `main`.
- `release.yml` has still never run, so the first deploy is its first real test.
