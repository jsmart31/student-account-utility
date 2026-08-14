#requires -Version 5.1
#requires -Modules ActiveDirectory

# Script: StudentAccountUtility-CLI.ps1
# Version: 1.0.0

<#
.SYNOPSIS
Bulk-disables student Active Directory accounts from a CSV and moves them to
an operator-specified organizational unit.

.DESCRIPTION
- Reads account identifiers from the first column of the CSV.
- Supports sAMAccountName, UPN, Distinguished Name, GUID, or SID.
- Validates all accounts before making any changes.
- Supports -WhatIf for a non-destructive preview.
- Displays progress during validation and processing.
- Writes both a transcript and a detailed CSV results log to the current user's Desktop.
- Continues processing if an individual account fails after validation.

.EXAMPLE
.\StudentAccountUtility-CLI.ps1 -WhatIf

.EXAMPLE
.\StudentAccountUtility-CLI.ps1
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
    [Parameter(Mandatory)]
    [string]$CsvPath,

    [Parameter(Mandatory)]
    [string]$Domain,

    [Parameter(Mandatory)]
    [string]$TargetOUName
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module ActiveDirectory -ErrorAction Stop

$timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$desktop = [Environment]::GetFolderPath('Desktop')
$logPath = Join-Path $desktop "Account-Disable-Move-$timestamp.csv"
$transcriptPath = Join-Path $desktop "Account-Disable-Move-$timestamp.txt"

$transcriptStarted = $false

function Export-ResultsLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IEnumerable]$Data,

        [Parameter(Mandatory)]
        [string]$Path
    )

    $Data | Export-Csv `
        -LiteralPath $Path `
        -NoTypeInformation `
        -Force `
        -WhatIf:$false
}

try {
    # Logging must still occur during a WhatIf run.
    Start-Transcript `
        -Path $transcriptPath `
        -Force `
        -WhatIf:$false | Out-Null

    $transcriptStarted = $true

    Write-Host ''
    Write-Host 'Student Account Disable and Move Process'
    Write-Host '----------------------------------------'
    Write-Host "Domain:      $Domain"
    Write-Host "CSV:         $CsvPath"
    Write-Host "Results log: $logPath"
    Write-Host "Transcript:  $transcriptPath"
    Write-Host ''

    # Locate the target OU by exact name and require a single match.
    $escapedOUName = $TargetOUName.Replace("'", "''")
    $targetOUs = @(
        Get-ADOrganizationalUnit `
            -Server $Domain `
            -Filter "Name -eq '$escapedOUName'" `
            -Properties DistinguishedName
    )

    if ($targetOUs.Count -eq 0) {
        throw "No OU named '$TargetOUName' was found in domain '$Domain'."
    }

    if ($targetOUs.Count -gt 1) {
        $ouList = $targetOUs.DistinguishedName -join [Environment]::NewLine
        throw "Multiple OUs named '$TargetOUName' were found. Update the script to use a unique target OU:`n$ouList"
    }

    $targetOU = $targetOUs[0].DistinguishedName

    Write-Host "Target OU:   $targetOU"
    Write-Host ''

    # Import the CSV and identify the first column dynamically.
    $rows = @(Import-Csv -LiteralPath $CsvPath)

    if ($rows.Count -eq 0) {
        throw 'The CSV contains no data rows.'
    }

    $firstColumn = @($rows[0].PSObject.Properties.Name)[0]

    if ([string]::IsNullOrWhiteSpace($firstColumn)) {
        throw 'Unable to determine the first CSV column.'
    }

    # Normalize and deduplicate identifiers.
    $identifiers = @(
        $rows |
            ForEach-Object { [string]($_.$firstColumn) } |
            ForEach-Object { $_.Trim() } |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
            Sort-Object -Unique
    )

    if ($identifiers.Count -eq 0) {
        throw "No account identifiers were found in column '$firstColumn'."
    }

    Write-Host "CSV column:  $firstColumn"
    Write-Host "Accounts:    $($identifiers.Count)"
    Write-Host ''

    function Resolve-StudentADUser {
        [CmdletBinding()]
        param(
            [Parameter(Mandatory)]
            [string]$Identifier,

            [Parameter(Mandatory)]
            [string]$Server
        )

        # UPN values are queried directly to avoid a failed -Identity lookup first.
        if ($Identifier -like '*@*') {
            $escapedIdentifier = $Identifier.Replace("'", "''")

            $userMatches = @(
                Get-ADUser `
                    -Server $Server `
                    -Filter "UserPrincipalName -eq '$escapedIdentifier'" `
                    -Properties Enabled, UserPrincipalName, DistinguishedName, SamAccountName `
                    -ErrorAction Stop
            )

            if ($userMatches.Count -eq 1) {
                return $userMatches[0]
            }

            if ($userMatches.Count -gt 1) {
                throw "Multiple AD users matched UPN '$Identifier'."
            }

            throw "No AD user matched UPN '$Identifier' in '$Server'."
        }

        # Direct lookup supports DN, GUID, SID, and sAMAccountName.
        try {
            return Get-ADUser `
                -Identity $Identifier `
                -Server $Server `
                -Properties Enabled, UserPrincipalName, DistinguishedName, SamAccountName `
                -ErrorAction Stop
        }
        catch {
            throw "No AD user matched '$Identifier' in '$Server'. $($_.Exception.Message)"
        }
    }

    $validatedUsers = [System.Collections.Generic.List[object]]::new()
    $results = [System.Collections.Generic.List[object]]::new()

    Write-Host 'Validating all accounts before making changes...'

    for ($index = 0; $index -lt $identifiers.Count; $index++) {
        $identifier = $identifiers[$index]
        $percent = [math]::Round((($index + 1) / $identifiers.Count) * 100)

        Write-Progress `
            -Activity 'Validating student accounts' `
            -Status "$($index + 1) of $($identifiers.Count): $identifier" `
            -PercentComplete $percent

        if ($index -eq 0 -or (($index + 1) % 50) -eq 0) {
            Write-Host "Validating $($index + 1) of $($identifiers.Count) accounts..."
        }

        try {
            $user = Resolve-StudentADUser -Identifier $identifier -Server $Domain

            $validatedUsers.Add([PSCustomObject]@{
                Identifier = $identifier
                User       = $user
            })

            $results.Add([PSCustomObject]@{
                Timestamp         = Get-Date
                InputIdentifier   = $identifier
                SamAccountName    = $user.SamAccountName
                UserPrincipalName = $user.UserPrincipalName
                OriginalDN        = $user.DistinguishedName
                TargetOU          = $targetOU
                OriginalEnabled   = $user.Enabled
                DisableResult     = 'Pending'
                MoveResult        = 'Pending'
                FinalResult       = 'Validated'
                Error             = ''
            })
        }
        catch {
            $results.Add([PSCustomObject]@{
                Timestamp         = Get-Date
                InputIdentifier   = $identifier
                SamAccountName    = ''
                UserPrincipalName = ''
                OriginalDN        = ''
                TargetOU          = $targetOU
                OriginalEnabled   = ''
                DisableResult     = 'Not attempted'
                MoveResult        = 'Not attempted'
                FinalResult       = 'Validation failed'
                Error             = $_.Exception.Message
            })
        }
    }

    Write-Progress -Activity 'Validating student accounts' -Completed

    $validationFailures = @(
        $results | Where-Object { $_.FinalResult -eq 'Validation failed' }
    )

    if ($validationFailures.Count -gt 0) {
        Export-ResultsLog -Data $results -Path $logPath

        Write-Warning "$($validationFailures.Count) account(s) failed validation."
        Write-Warning 'No accounts were changed.'
        Write-Host "Review the results log: $logPath"

        exit 1
    }

    Write-Host ''
    Write-Host 'Validation Summary'
    Write-Host '------------------'
    Write-Host "Accounts validated: $($validatedUsers.Count)"
    Write-Host "Target OU:          $targetOU"
    Write-Host "Mode:               $(if ($WhatIfPreference) { 'WHATIF: no changes' } else { 'PRODUCTION' })"
    Write-Host ''

    if (-not $WhatIfPreference) {
        $confirmation = Read-Host "Type PROCEED to disable and move all $($validatedUsers.Count) accounts"

        if ($confirmation -cne 'PROCEED') {
            Write-Warning 'Operation cancelled. No accounts were changed.'

            foreach ($result in $results) {
                $result.DisableResult = 'Cancelled'
                $result.MoveResult = 'Cancelled'
                $result.FinalResult = 'No change'
                $result.Timestamp = Get-Date
            }

            Export-ResultsLog -Data $results -Path $logPath
            exit 0
        }
    }

    # Processing pass.
    for ($index = 0; $index -lt $validatedUsers.Count; $index++) {
        $entry = $validatedUsers[$index]
        $user = $entry.User
        $result = $results[$index]
        $percent = [math]::Round((($index + 1) / $validatedUsers.Count) * 100)

        Write-Progress `
            -Activity 'Disabling and moving student accounts' `
            -Status "$($index + 1) of $($validatedUsers.Count): $($user.SamAccountName)" `
            -PercentComplete $percent

        if ($index -eq 0 -or (($index + 1) % 50) -eq 0) {
            Write-Host "Processing $($index + 1) of $($validatedUsers.Count) accounts..."
        }

        try {
            if ($PSCmdlet.ShouldProcess(
                "$($user.SamAccountName) [$($user.DistinguishedName)]",
                "Disable account and move to '$targetOU'"
            )) {
                if ($user.Enabled) {
                    Disable-ADAccount `
                        -Identity $user.DistinguishedName `
                        -Server $Domain `
                        -Confirm:$false

                    $result.DisableResult = 'Disabled'
                }
                else {
                    $result.DisableResult = 'Already disabled'
                }

                $currentParentDN = ($user.DistinguishedName -split ',', 2)[1]

                if ($currentParentDN -ieq $targetOU) {
                    $result.MoveResult = 'Already in target OU'
                }
                else {
                    Move-ADObject `
                        -Identity $user.DistinguishedName `
                        -TargetPath $targetOU `
                        -Server $Domain `
                        -Confirm:$false

                    $result.MoveResult = 'Moved'
                }

                $result.FinalResult = 'Successful'
            }
            else {
                $result.DisableResult = 'WhatIf / skipped'
                $result.MoveResult = 'WhatIf / skipped'
                $result.FinalResult = 'No change'
            }
        }
        catch {
            $result.FinalResult = 'Failed'
            $result.Error = $_.Exception.Message
        }
        finally {
            $result.Timestamp = Get-Date
        }
    }

    Write-Progress -Activity 'Disabling and moving student accounts' -Completed

    Export-ResultsLog -Data $results -Path $logPath

    $successful = @($results | Where-Object { $_.FinalResult -eq 'Successful' }).Count
    $failed = @($results | Where-Object { $_.FinalResult -eq 'Failed' }).Count
    $noChange = @($results | Where-Object { $_.FinalResult -eq 'No change' }).Count
    $alreadyDisabled = @($results | Where-Object { $_.DisableResult -eq 'Already disabled' }).Count
    $alreadyInOU = @($results | Where-Object { $_.MoveResult -eq 'Already in target OU' }).Count

    Write-Host ''
    Write-Host 'Final Summary'
    Write-Host '-------------'
    Write-Host "Successful:             $successful"
    Write-Host "Failed:                 $failed"
    Write-Host "No change / WhatIf:     $noChange"
    Write-Host "Already disabled:       $alreadyDisabled"
    Write-Host "Already in target OU:   $alreadyInOU"
    Write-Host "Results log:            $logPath"
    Write-Host "Transcript:             $transcriptPath"
    Write-Host ''

    if ($failed -gt 0) {
        exit 2
    }
}
finally {
    if ($transcriptStarted) {
        try {
            Stop-Transcript -WhatIf:$false | Out-Null
        }
        catch {
            # Do not mask the original error if transcript shutdown fails.
        }
    }
}
