# Contributing

## Release a new version

- Change the version in `VERSION` (for example `1.0.1`) in the same pull request as your change.
- Merge the pull request into `main`.
- The release workflow posts in the client libraries approvals channel and waits on the `Release` environment.
  A member of `@PostHog/client-libraries-approvers` or `@PostHog/team-client-libraries` who didn't push the change approves it.
- The workflow then creates the `v1.0.1` tag and its GitHub release, and moves the `v1` tag to it.

A push to `main` that keeps `VERSION` unchanged releases nothing.

Tags can't be changed by hand:

- A ruleset blocks creating, moving and deleting `v*` tags for everyone but the releaser app, whose key only the `Release` environment holds.
- Immutable releases lock each release's tag once the release is published.

## Update hog

A hog release needs no release of the action: `version: 1` finds it, and callers that pin pick it themselves.
Raise `HOG_VERSION` and the checksums in `.github/workflows/test.yml` to test the action against a new hog.

## Test outside GitHub Actions

`setup.sh` reads what `action.yml` passes it, plus `RUNNER_TEMP`, `GITHUB_OUTPUT`, `GITHUB_PATH` and `GITHUB_ENV`:

```sh
export RUNNER_TEMP=$(mktemp -d) GITHUB_OUTPUT=$(mktemp) GITHUB_PATH=$(mktemp) GITHUB_ENV=$(mktemp)
INPUT_VERSION=1 bash setup.sh resolve
cat "$GITHUB_OUTPUT"
HOG_VERSION=1.0.0 HOG_FILE=hog-darwin-arm64.tar.gz HOG_ARCHIVE_DIR="$RUNNER_TEMP/setup-hog/1.0.0" bash setup.sh install
```
