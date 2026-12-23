# Vitte Chocolatey package

Official packaging source for distributing Vitte through Chocolatey Community
Repository.

## Status: package not available

The package ID `vitte` was queried from the public Chocolatey v2 API on
2026-12-23 and returned no package entries. This repository is a candidate
packaging source only; **no `.nupkg` has been built or published**.

The upstream project currently has no validated native Windows compiler
payload. The latest upstream release is prerelease `Experimental_Version` and
contains only a macOS ARM64 installer. Its Windows installer documentation
states that `vittec.exe` is absent, the driver is Bash/POSIX-based, and no
end-to-end PE/COFF toolchain has been validated. Therefore these commands are
not yet available and must not be advertised as working:

```powershell
choco install vitte
vitte --version
vittec --version
vitte doctor
```

The candidate package's install script deliberately fails closed. No payload,
QBE executable, installer URL, or checksum is fabricated. The GitHub Actions
workflows validate metadata and guardrails only; a green metadata check is not
evidence of native Windows compiler support.

## Version mapping

The source version is read from the upstream `VERSION` file. Chocolatey/NuGet
package versions permit at most four numeric components. The current upstream
release is the stable `1.0_12.2026_3` release; its source version maps to
`4.0.12.20260004`.
The numeric major component identifies the source-version format, the final
numeric component is offset so NuGet cannot collapse a trailing zero, and
five-part source versions use a year-banded revision encoding (revisions below
10000) that remains increasing across year rollovers. Source SemVer prerelease
labels and upstream release tags use separate UTF-8 hex namespaces, preserving
case and preventing label/tag collisions.
Version-format transitions and stable retags without a source version bump
fail closed rather than risk a Chocolatey downgrade or collision. A four-part
custom version may advance to its five-part revision format only when the
resulting Chocolatey version is strictly greater. Unsupported or out-of-range
versions fail. The original source version, tag, commit, and prerelease flag remain in
[`SOURCES/upstream.lock`](SOURCES/upstream.lock).

Chocolatey installs into `%ProgramFiles%\Vitte\Chocolatey`, separate from the
manual installer's default directory. It verifies the resulting uninstall
registration before claiming ownership and refuses to remove a registration
that points outside the Chocolatey install directory.

Run the consistency check on PowerShell 7:

```powershell
./scripts/sync-version.ps1 -Check
./scripts/test.ps1
```

## Release gate

Publishing is blocked until a Windows x86_64 release provides a real PE/COFF
compiler and a validation report tied to the exact upstream commit. The report
must record successful QBE assembly, object generation, linking, execution,
runtime, external-call, installer, upgrade, and uninstall tests. The resulting
`.nupkg` must then pass install, compile/run, upgrade, and uninstall tests on a
clean Windows host. The release installer must be hosted over HTTPS with its
actual SHA-256.

Only after that evidence exists may a package be built and tested on Windows
runners. The publishing workflow accepts only the package and report artifact
from a successful `native-validation.yml` run on protected `main`; manually
provided paths or reports are rejected. That trusted workflow does not exist
yet, so the publishing workflow currently cannot publish a package. The
`CHOCO_API_KEY` must be an environment secret in `chocolatey-publishing`,
restricted to `main`.

The upstream sync workflow also needs an environment secret `SYNC_PR_TOKEN`
in `upstream-sync`, restricted to `main`, with repository `contents:write`
and `pull-requests:write` permissions. It uses this token so the generated
sync PR triggers the normal CI checks. Windows 10, Windows 11, Windows
Server, ARM64, and Chocolatey Community installation are not currently
declared supported or tested.

See [`CHOCOLATEY_REPORT.md`](CHOCOLATEY_REPORT.md) for verified state and
blockers.
