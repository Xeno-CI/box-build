# box build

Run the iOS step of your GitHub Actions workflow on a XenoBox Mac. No API key, no GitHub App, no runner to register:
GitHub's OIDC token proves which repository, workflow and ref the run comes from, and box checks it against the
repositories connected to your GitHub organization, and the organization pays. Personal repositories are not supported. Linux jobs stay as they are; only the Mac (iOS) step runs on box.

## Set up

```sh
box login
box ci connect OWNER/NAME
box ci init
```

`box ci init` writes `.github/workflows/box.yml` with the app folder, workspace, scheme and Xcode version it finds.
Or add the step yourself:

```yaml
permissions:
  contents: read
  id-token: write

concurrency:
  group: box-${{ github.workflow }}-${{ github.ref }}
  cancel-in-progress: true

jobs:
  ios:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: Xeno-CI/box-build@v1
        with:
          account: YOUR_ORG
          command: test
```

## Versions

`@v1` is a moving tag that only gets backward-compatible changes; pin a full commit SHA (`Xeno-CI/box-build@<sha>`) if you want an exact build. Each release pins one box CLI version and checks its sha256 before running it.

## Inputs

| input | default | |
|---|---|---|
| `account` | | Your GitHub organization's login. The organization that owns the repository pays. |
| `command` | `test` | `test` or `build` on a simulator, or `ship` to TestFlight. |
| `path` | `.` | The app folder. |
| `workspace` | | The `.xcworkspace` or `.xcodeproj`. |
| `scheme` | | The Xcode scheme. |
| `xcode` | | The Xcode version. |
| `wait` | `true` | `false` only submits the job, and the step fails so a submission never reads as a pass. |

## What it does

- Pull requests build and test on a simulator only. Signing material, TestFlight and secrets are refused for a
  pull request run; `ship` works from a push, tag, schedule or manual run. Pull requests from forks get no OIDC token,
  so they cannot use your account.
- Only the files that changed since the last run are uploaded, and dependency caches (SwiftPM, CocoaPods,
  DerivedData, node_modules) stay on the Mac for the repository.
- A new push cancels the previous run through `concurrency`. Each run's Mac seconds and cost are in the job summary.
- A failed build shows its first error line as an annotation. Logs and outputs stay with the box job, not in GitHub's
  artifact storage: the job summary names the job, and `box results <job>` fetches them.
  A job that fails on box's side is run once more and is not charged.
