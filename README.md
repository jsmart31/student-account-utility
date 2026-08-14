# Student Account Utility

A generic Windows utility for validating, disabling, and moving student Active Directory accounts in bulk.

The repository includes a graphical WPF application and a command-line PowerShell alternative. It contains no organization-specific domains, OU names, branding, credentials, or infrastructure details.

## Safety features

- Preview mode is enabled by default.
- Every account must validate before production execution is enabled.
- Duplicate identifiers are removed.
- The CSV SHA-256 hash is rechecked immediately before processing.
- Production requires an exact typed confirmation.
- Results and transcript logs are retained for review.
- No credentials are embedded; operations use the current Windows security context.

These tools can disable and move directory accounts. Test in a non-production environment, use a dedicated test account, review delegated permissions, and verify the target OU before enabling production execution.

## Requirements

- Windows PowerShell 5.1
- RSAT Active Directory module
- Connectivity to the operator's Active Directory environment
- Delegated permission to read, disable, and move the intended accounts

## Graphical application

```powershell
powershell -ExecutionPolicy Bypass -File .\src\StudentAccountUtility.ps1
```

Enter the AD domain or server and the exact target OU name, select a CSV, and validate in preview mode first. Account identifiers are read from the CSV's first column.

## Command-line application

```powershell
.\scripts\StudentAccountUtility-CLI.ps1 \
  -CsvPath .\accounts.csv \
  -Domain ad.example.org \
  -TargetOUName "Disabled Accounts" \
  -WhatIf
```

Remove `-WhatIf` only after reviewing the preview and confirming the environment-specific values.

## Build the Windows executable

```powershell
powershell -ExecutionPolicy Bypass -File .\Build-Executable.ps1
```

The unsigned executable is written to `dist\StudentAccountUtility.exe`. Compiled executables are excluded from Git and should be distributed through GitHub Releases.

## License

MIT

