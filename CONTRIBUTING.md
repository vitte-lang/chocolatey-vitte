# Contributing

Do not add package URLs, checksums, release versions, or compatibility claims
unless they come from the corresponding official artifact and completed tests.

Before proposing publication:

1. Provide a native Windows x86_64 validation report tied to the exact Vitte
   source revision.
2. Exercise installation, compilation, execution, upgrade, and uninstall on a
   clean Windows runner.
3. Verify that updates do not overwrite unowned or user-modified files.
4. Run `./scripts/sync-version.ps1 -Check` and `./scripts/test.ps1`.

Never commit a Chocolatey API key, code-signing key, or other credential.
