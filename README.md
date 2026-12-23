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
package versions permit at most four numeric components, so the current
`1.0_12.2026_3` source version maps to candidate package version
`1.12.2026.3`. The original source version remains recorded in
[`SOURCES/upstream.lock`](SOURCES/upstream.lock) and is never replaced by the
normalized package version.

Run the consistency check on PowerShell 7:

```powershell
./scripts/sync-version.ps1 -Check
./scripts/test.ps1
```

## Release gate

Publishing is blocked until a Windows x86_64 release provides a real PE/COFF
compiler and a validation report tied to the exact upstream commit. The report
must record successful QBE assembly, object generation, linking, execution,
runtime, external-call, installer, upgrade, and uninstall tests. The release
installer must be hosted over HTTPS with its actual SHA-256.

Only after that evidence exists may a package be built and tested on Windows
runners, then published using a protected `CHOCO_API_KEY` secret. Windows 10,
Windows 11, Windows Server, ARM64, and Chocolatey Community installation are
not currently declared supported or tested.

See [`CHOCOLATEY_REPORT.md`](CHOCOLATEY_REPORT.md) for verified state and
blockers.
