# Set up hog GitHub Action

Install [hog](https://posthog.com/cli), the PostHog command line, in a GitHub Actions job and put it on `PATH`.

Use it when the job doesn't install hog through a package manager.
A project with `hog` in its `package.json`, directly or through a PostHog build plugin, already has hog in the job.
That makes this action the way to run hog outside a Node project, such as in an iOS, Android, Flutter or Rust build.

The action downloads hog from releases.posthog.com, or from the GitHub release when that fails, and checks it against the `SHA256SUMS` of that version's GitHub release.
It keeps the archive in the GitHub Actions cache, by version and platform, and checks it again on every run.

## Inputs

| **Name**  | **Required** | **Description**                                                                                                                                                                                               |
| --------- | ------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `version` | No           | `1` (the default) installs the newest 1.x. A minor version such as `1.2` installs its newest patch, and an exact version such as `1.2.3` installs that one                                                    |
| `sha256`  | No           | Checksums of the hog archives the action may install, from the version's `SHA256SUMS`, separated by spaces, commas or newlines. List one per runner type, so a matrix can pin all of them                      |
| `cache`   | No           | `true` (the default) keeps the archive in the GitHub Actions cache. Set `false` to download it every time                                                                                                     |

## Outputs

| **Name**          | **Description**                                                                                      |
| ----------------- | ---------------------------------------------------------------------------------------------------- |
| `version`         | The hog version the action installed                                                                 |
| `hog-path`        | Path to the hog binary. Its folder is also on `PATH`, so later steps can run `hog`                    |
| `hog-worker-path` | Path to `hog-worker`, next to hog. hog starts it for error tracking files, so keep the two together  |
| `cache-hit`       | `true` when the archive came from the GitHub Actions cache                                           |

The action also sets `HOG_NO_UPDATE_CHECK=1` for later steps, because the workflow picks the hog version.

## Example usage

Upload source maps with the job's OIDC token, so no PostHog key is stored in GitHub.
The job needs `permissions: id-token: write`, and PostHog has to trust the repository once: run `hog ci setup --scope error_tracking:write` in the repository and approve the request.

```yaml
jobs:
  build:
    runs-on: ubuntu-24.04
    permissions:
      id-token: write # lets hog get an OIDC token for PostHog
      contents: read
    steps:
      - uses: actions/checkout@v6

      - uses: PostHog/setup-hog@v1

      - run: npm run build

      - run: hog error-tracking process dist
```

### Pin the exact binary

When what hog writes ships, such as the chunk IDs it injects into a bundle, pin the version and the checksum of each archive your runners use.
Copy the checksums from the `SHA256SUMS` of the [GitHub release](https://github.com/PostHog/hog/releases) (releases up to 1.2.1 are in the [monorepo](https://github.com/PostHog/posthog/releases?q=hog%2Fv&expanded=true)):

```yaml
- uses: PostHog/setup-hog@v1
  with:
    version: 1.0.0
    sha256: e31e92bb57fcc0b1fc748c360e797b03e5f1fc1c15a2279f27fb5bb104cea232 # hog-linux-x64.tar.gz
```

A new hog release then never changes a build on its own.

## Notes

- The action runs on Linux, macOS and Windows runners, on x64 or arm64, and in musl containers such as Alpine. It needs `bash` and `curl`, which GitHub-hosted runners include. An Alpine container needs `apk add bash curl libstdc++ libgcc` first: the musl build of hog links the C++ runtime.
- When hog 2 is out, `version: 1` keeps installing 1.x. Finding the newest 1.x then lists the release tags with `git`.
- Pin the action to a major version (`@v1`) to get fixes, or to a commit SHA to control updates yourself. Dependabot's `github-actions` updates move a SHA pin forward.
