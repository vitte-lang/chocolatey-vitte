# Chocolatey distribution status

**Status: blocked; no Chocolatey package has been built or published.**

## GitHub repository and review

- Public repository: <https://github.com/vitte-lang/chocolatey-vitte>
- Default branch: `main` (bootstrap baseline only; packaging remains in review).
- Bootstrap commit: `65f0bb5`.
- Requested packaging commit: `7f29061`.
- Draft PR: <https://github.com/vitte-lang/chocolatey-vitte/pull/1>
- `main` requires a pull request, one approval, resolved conversations, and
  the Windows 2022 metadata plus Windows 2022/2025 gate checks. Force pushes
  and deletion are disabled.
- Current PR checks validate metadata/refusal gates only; they do not compile
  or install Vitte on Windows.

## CI results

On packaging commit `7f29061`:

- Metadata/build-gate workflow: **passed** on Windows Server 2022.
- Gate-test workflow: **passed** on Windows Server 2022 and 2025, including
  Windows PowerShell 5.1 and PowerShell 7.
- These checks cover nuspec/version consistency, PowerShell syntax, and
  refusal when native Windows evidence is absent. They did **not** build a
  `.nupkg`, run the Vitte compiler, or test install/upgrade/uninstall.

## Version and source

- Upstream: `https://github.com/vitte-lang/vitte`
- Current upstream `VERSION`: `1.0_12.2026_3`
- Candidate NuGet/Chocolatey version: `1.12.2026.3`
- Upstream source revision: `36a0470df426c839be6ea84b3c3306a521e30b48`
- Upstream release: `Experimental_Version` (prerelease)
- Upstream release assets observed: one macOS ARM64 `.pkg`; no Windows installer.
- Candidate `.nupkg`: none.
- Installer SHA-256: not applicable; no Windows installer exists.

## Windows validation

| Target | Result |
|---|---|
| Windows 10 x86_64 | Not tested; native compiler unsupported |
| Windows 11 x86_64 | Not tested; native compiler unsupported |
| Windows Server 2019/2022/2025 x86_64 | No compiler or package installation tested |
| Windows ARM64 | Unsupported/unvalidated; no native Vitte target |
| Chocolatey install/upgrade/uninstall | Not run; no published package |

The upstream installer documentation records POSIX-only compiler/driver
dependencies, no `vittec.exe`, and no validated PE/COFF toolchain. The local
environment used for this packaging setup is macOS and has no `pwsh`, `choco`,
NSIS, Wine, or MinGW cross-compiler. Windows Actions checks, when run, validate
only metadata and the refusal gates; they do not certify Vitte on Windows.

## Dependency and package status

- Runtime/compiler dependencies: undetermined until a complete native Windows
  toolchain is validated. QBE's `amd64_win` backend alone is insufficient.
- Chocolatey package ID availability: public API query returned HTTP 200 and
  zero matching entries on 2026-12-23.
- Community package URL: `https://community.chocolatey.org/packages/vitte`
  is not verified as an accepted or installable package.
- Package signatures, publication, moderation, and public installation:
  not performed.

## Blockers

1. Port the compiler driver and POSIX-dependent sources to a native Windows
   host.
2. Validate QBE `amd64_win`, assembler output, PE/COFF object generation,
   linker, runtime ABI, imports, and execution on a real Windows x86_64 runner.
3. Produce and test the installer and Chocolatey lifecycle, including
   upgrade/uninstall and preservation of user data.
4. Generate the installer checksum from the actual artifact and publish only
   after clean-machine Windows tests succeed.
5. Configure a protected Chocolatey API-key secret and pass Community
   Repository moderation.

No Windows installation commands are published as working. No changes were
made to the upstream website or `VITTE_BOOK.md`, because the native package is
not available and the compiler checkout contains unrelated local changes.
