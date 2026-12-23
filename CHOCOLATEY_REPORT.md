# Chocolatey distribution status

**Status: not publishable; no Chocolatey package has been built or published.**

## Repository and pull request

- Public repository: <https://github.com/vitte-lang/chocolatey-vitte>
- Default branch: `main`; the packaging work is in review on PR #1:
  <https://github.com/vitte-lang/chocolatey-vitte/pull/1>
- PR branch: `feat/initial-chocolatey-package-review`
- Sourcery reported 21 findings. This revision addresses the identified
  publishing, synchronization, versioning, install rollback, uninstall,
  idempotency, and regression-test issues. The updated revision still needs
  Windows CI and a fresh review.
- GitHub requires one approval from someone other than the PR author
  `vitte-lang`; the author cannot approve their own PR.

## Upstream release and version

- Upstream: <https://github.com/vitte-lang/vitte>
- Latest published release tag: `Experimental_Version` (prerelease)
- `VERSION` at that tag: `1.0_12.2026`
- Tag commit: `3f30f0801eaca3e48a928e0c216569d2d307e610`
- The current upstream `main` may have a different `VERSION`; packaging is
  pinned to the release tag and commit, not the moving branch.
- Collision-resistant NuGet/Chocolatey candidate version:
  `3.0.12.2027-upstream.4578706572696d656e74616c5f56657273696f6e`
- The mapping preserves source-format identity, avoids NuGet trailing-zero
  normalization collisions, and keeps the release tag's prerelease status.

## Package and Windows status

- Candidate `.nupkg`: none.
- Public Chocolatey package ID `vitte`: not published or installable.
- Upstream release assets: no native Windows installer.
- No validated `vitte.exe`, `vittec.exe`, QBE `amd64_win` pipeline, PE/COFF
  assembler/linker flow, or Windows runtime is available.
- Windows compiler, package installation, compile/run, upgrade, rollback,
  uninstall, and Chocolatey public installation have **not** been validated.
- The package install script fails closed when release metadata is absent.
- No Windows platform or architecture is declared supported.

## PR and CI checks

The existing green checks on the previous PR head validated PowerShell
metadata and fail-closed behavior only. They did not build or install Vitte.
The fixes in this report require the PR's Windows Server 2022 and 2025
PowerShell 5.1/7 workflows to pass before they can be considered validated.
Local checks run on macOS: `actionlint`, nuspec XML parsing, and
`git diff --check`; PowerShell is unavailable locally.

## Review findings addressed in this revision

- Publication now requires a successful, main-branch
  `.github/workflows/native-validation.yml` run and downloads its package and
  report artifact by run ID; caller-selected paths alone are not evidence.
- The publisher checks the run provenance, source/tag/prerelease/version,
  package SHA-256, native compiler checks, and package install/compile-run/
  upgrade/uninstall checks. It verifies the public package hash and handles an
  exact duplicate idempotently; a differing hash fails.
- Publishing and synchronization secrets are environment-scoped to `main`.
  The environment branch policies are configured and administrator bypass is
  disabled. Secret values still require manual setup.
- Version sync requires paired tag/commit metadata, preserves prerelease
  status, rejects colliding/out-of-range mappings, updates lock/nuspec with
  rollback, succeeds on unchanged metadata, and checks for stale releases.
- Scheduled sync uses a stable branch and updates an existing PR, while a
  repository-scoped `SYNC_PR_TOKEN` is required so generated PRs trigger CI.
- Install validation compares versions exactly, ownership markers are written
  transactionally, upgrade rollback snapshots files and registry entries, and
  uninstall handles reboot-pending and already-removed states.
- Regression tests now exercise the real missing-manifest build and install
  refusal paths, source-version collisions/prereleases, no-op sync, and
  rejection of caller-supplied publication evidence without trusted run
  provenance.

## Manual GitHub configuration still required

In **Settings → Environments**:

- Add `CHOCO_API_KEY` to `chocolatey-publishing` only after a trusted native
  validation workflow exists and passes. Do not configure it as a
  repository-wide secret.
- Add `SYNC_PR_TOKEN` to `upstream-sync` with repository-only contents and
  pull-request write permissions so generated sync PRs receive normal CI.

Neither secret value is present in the repository or was created by this
work. The publishing environment cannot deploy from a branch other than
`main`, and the protected `main` branch still requires an independent PR
approval.

## Remaining blockers

1. Port and validate the upstream Vitte compiler and runtime natively on
   Windows without WSL.
2. Produce a real x86_64 Windows installer, QBE/assembler/linker toolchain, and
   clean-host end-to-end compiler evidence.
3. Implement the trusted native-validation workflow that produces the
   run-bound package and report artifact. The publish workflow is intentionally
   unable to publish until that workflow exists.
4. Run and pass the revised Windows CI, address any new Sourcery findings, and
   obtain an independent approval for PR #1.
5. Only then configure the Chocolatey key, publish, and verify
   `choco install vitte -y` from a clean Windows machine.

No Chocolatey install or publication command is advertised as working.
