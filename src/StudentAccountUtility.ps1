#requires -Version 5.1
#requires -Modules ActiveDirectory

<#
.SYNOPSIS
Graphical student account disable and move utility.

.DESCRIPTION
Runs under the current Windows user's credentials. Validation is mandatory before
production execution. The CSV SHA-256 hash is checked again immediately before
execution so a modified file cannot reuse an earlier validation result.
#>

[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
Import-Module ActiveDirectory -ErrorAction Stop

$script:AppVersion = '1.0.0'
$script:ValidatedBatch = $null
$script:LastResults = @()
$script:CurrentRunspace = $null
$script:CancellationRequested = $false

[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Student Account Lifecycle Utility" Height="760" Width="1180"
        MinHeight="650" MinWidth="980" WindowStartupLocation="CenterScreen">
    <Grid Margin="14">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <StackPanel Grid.Row="0" Margin="0,0,0,10">
            <TextBlock Text="Student Account Disable and Move Utility" FontSize="22" FontWeight="SemiBold"/>
            <TextBlock Text="Validate the source file, review all results, then explicitly enable production execution." Margin="0,4,0,0"/>
        </StackPanel>

        <Grid Grid.Row="1" Margin="0,0,0,10">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="150"/>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <Grid.RowDefinitions>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="Auto"/>
            </Grid.RowDefinitions>

            <TextBlock Grid.Row="0" Grid.Column="0" Text="CSV file" VerticalAlignment="Center" Margin="0,4"/>
            <TextBox x:Name="CsvPathBox" Grid.Row="0" Grid.Column="1" Margin="0,4,8,4"/>
            <Button x:Name="BrowseButton" Grid.Row="0" Grid.Column="2" Content="Browse..." Padding="18,5" Margin="0,4"/>

            <TextBlock Grid.Row="1" Grid.Column="0" Text="Student domain" VerticalAlignment="Center" Margin="0,4"/>
            <TextBox x:Name="DomainBox" Grid.Row="1" Grid.Column="1" Grid.ColumnSpan="2" Text="" IsReadOnly="False" Margin="0,4"/>

            <TextBlock Grid.Row="2" Grid.Column="0" Text="Target OU name" VerticalAlignment="Center" Margin="0,4"/>
            <TextBox x:Name="TargetOUBox" Grid.Row="2" Grid.Column="1" Grid.ColumnSpan="2" Text="" IsReadOnly="False" Margin="0,4"/>

            <TextBlock Grid.Row="3" Grid.Column="0" Text="Log directory" VerticalAlignment="Center" Margin="0,4"/>
            <TextBox x:Name="LogPathBox" Grid.Row="3" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,4"/>
        </Grid>

        <Grid Grid.Row="2" Margin="0,0,0,10">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <Button x:Name="ValidateButton" Grid.Column="0" Content="Validate File" Padding="20,7" Margin="0,0,8,0"/>
            <CheckBox x:Name="PreviewOnlyCheck" Grid.Column="1" Content="Preview only" IsChecked="True" VerticalAlignment="Center" Margin="8,0,18,0"/>
            <Button x:Name="ExecuteButton" Grid.Column="2" Content="Execute Changes" Padding="20,7" IsEnabled="False"/>
            <ProgressBar x:Name="ProgressBar" Grid.Column="3" Height="20" Minimum="0" Maximum="100" Margin="18,0,18,0" VerticalAlignment="Center"/>
            <Button x:Name="CancelButton" Grid.Column="4" Content="Cancel" Padding="16,7" IsEnabled="False"/>
        </Grid>

        <Grid Grid.Row="3">
            <Grid.RowDefinitions>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="*"/>
            </Grid.RowDefinitions>
            <TextBlock x:Name="SummaryText" Grid.Row="0" Text="No file has been validated." Margin="0,0,0,8" TextWrapping="Wrap"/>
            <DataGrid x:Name="ResultsGrid" Grid.Row="1" AutoGenerateColumns="True" IsReadOnly="True"
                      CanUserAddRows="False" CanUserDeleteRows="False" SelectionMode="Extended"
                      EnableRowVirtualization="True" EnableColumnVirtualization="True"/>
        </Grid>

        <Grid Grid.Row="4" Margin="0,10,0,0">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <TextBlock x:Name="StatusText" Grid.Column="0" Text="Ready" VerticalAlignment="Center" TextWrapping="Wrap"/>
            <Button x:Name="OpenLogButton" Grid.Column="1" Content="Open Results Log" Padding="14,5" Margin="8,0" IsEnabled="False"/>
            <Button x:Name="OpenFolderButton" Grid.Column="2" Content="Open Log Folder" Padding="14,5" IsEnabled="False"/>
        </Grid>
    </Grid>
</Window>
'@

$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [Windows.Markup.XamlReader]::Load($reader)

$CsvPathBox = $window.FindName('CsvPathBox')
$DomainBox = $window.FindName('DomainBox')
$TargetOUBox = $window.FindName('TargetOUBox')
$LogPathBox = $window.FindName('LogPathBox')
$BrowseButton = $window.FindName('BrowseButton')
$ValidateButton = $window.FindName('ValidateButton')
$PreviewOnlyCheck = $window.FindName('PreviewOnlyCheck')
$ExecuteButton = $window.FindName('ExecuteButton')
$CancelButton = $window.FindName('CancelButton')
$ProgressBar = $window.FindName('ProgressBar')
$SummaryText = $window.FindName('SummaryText')
$ResultsGrid = $window.FindName('ResultsGrid')
$StatusText = $window.FindName('StatusText')
$OpenLogButton = $window.FindName('OpenLogButton')
$OpenFolderButton = $window.FindName('OpenFolderButton')

$LogPathBox.Text = [Environment]::GetFolderPath('Desktop')

function Show-ErrorDialog {
    param([Parameter(Mandatory)][string]$Message)
    [System.Windows.MessageBox]::Show($window, $Message, 'Student Account Utility', 'OK', 'Error') | Out-Null
}

function Show-InfoDialog {
    param([Parameter(Mandatory)][string]$Message)
    [System.Windows.MessageBox]::Show($window, $Message, 'Student Account Utility', 'OK', 'Information') | Out-Null
}

function Set-BusyState {
    param([Parameter(Mandatory)][bool]$Busy)
    $BrowseButton.IsEnabled = -not $Busy
    $ValidateButton.IsEnabled = -not $Busy
    $CsvPathBox.IsReadOnly = $Busy
    $PreviewOnlyCheck.IsEnabled = -not $Busy
    $CancelButton.IsEnabled = $Busy
    if ($Busy) { $ExecuteButton.IsEnabled = $false }
}

function Reset-ValidationState {
    $script:ValidatedBatch = $null
    $ExecuteButton.IsEnabled = $false
    $SummaryText.Text = 'No valid current validation is available.'
}

function Get-TargetOU {
    param([string]$Domain, [string]$TargetOUName)
    $escapedOUName = $TargetOUName.Replace("'", "''")
    $targetOUs = @(Get-ADOrganizationalUnit -Server $Domain -Filter "Name -eq '$escapedOUName'" -Properties DistinguishedName)
    if ($targetOUs.Count -eq 0) { throw "No OU named '$TargetOUName' was found in domain '$Domain'." }
    if ($targetOUs.Count -gt 1) { throw "Multiple OUs named '$TargetOUName' were found. Use a unique target OU before release." }
    return $targetOUs[0].DistinguishedName
}

function Resolve-StudentADUser {
    param([string]$Identifier, [string]$Server)
    if ($Identifier -like '*@*') {
        $escapedIdentifier = $Identifier.Replace("'", "''")
        $matches = @(Get-ADUser -Server $Server -Filter "UserPrincipalName -eq '$escapedIdentifier'" -Properties Enabled,UserPrincipalName,DistinguishedName,SamAccountName -ErrorAction Stop)
        if ($matches.Count -eq 1) { return $matches[0] }
        if ($matches.Count -gt 1) { throw "Multiple AD users matched UPN '$Identifier'." }
        throw "No AD user matched UPN '$Identifier' in '$Server'."
    }
    try {
        return Get-ADUser -Identity $Identifier -Server $Server -Properties Enabled,UserPrincipalName,DistinguishedName,SamAccountName -ErrorAction Stop
    }
    catch {
        throw "No AD user matched '$Identifier' in '$Server'. $($_.Exception.Message)"
    }
}

function Export-ResultsLog {
    param([System.Collections.IEnumerable]$Data, [string]$Path)
    $Data | Export-Csv -LiteralPath $Path -NoTypeInformation -Force
}

function Invoke-Validation {
    param([string]$CsvPath, [string]$Domain, [string]$TargetOUName)

    if (-not (Test-Path -LiteralPath $CsvPath -PathType Leaf)) { throw 'Select a valid CSV file.' }
    if ([string]::IsNullOrWhiteSpace($Domain)) { throw 'Enter an Active Directory domain or server.' }
    if ([string]::IsNullOrWhiteSpace($TargetOUName)) { throw 'Enter the exact target OU name.' }
    if (-not (Test-Path -LiteralPath $LogPathBox.Text -PathType Container)) { throw 'Select a valid log directory.' }

    $targetOU = Get-TargetOU -Domain $Domain -TargetOUName $TargetOUName
    $rows = @(Import-Csv -LiteralPath $CsvPath)
    if ($rows.Count -eq 0) { throw 'The CSV contains no data rows.' }

    $firstColumn = @($rows[0].PSObject.Properties.Name)[0]
    if ([string]::IsNullOrWhiteSpace($firstColumn)) { throw 'Unable to determine the first CSV column.' }

    $rawIdentifiers = @($rows | ForEach-Object { [string]($_.$firstColumn) } | ForEach-Object { $_.Trim() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $identifiers = @($rawIdentifiers | Sort-Object -Unique)
    if ($identifiers.Count -eq 0) { throw "No account identifiers were found in column '$firstColumn'." }

    $results = [System.Collections.Generic.List[object]]::new()
    $validatedUsers = [System.Collections.Generic.List[object]]::new()

    for ($i = 0; $i -lt $identifiers.Count; $i++) {
        if ($script:CancellationRequested) { throw 'Validation cancelled by operator.' }
        $identifier = $identifiers[$i]
        $ProgressBar.Value = [math]::Round((($i + 1) / $identifiers.Count) * 100)
        $StatusText.Text = "Validating $($i + 1) of $($identifiers.Count): $identifier"
        $window.Dispatcher.Invoke([action]{}, 'Background')

        try {
            $user = Resolve-StudentADUser -Identifier $identifier -Server $Domain
            $validatedUsers.Add([pscustomobject]@{ Identifier = $identifier; User = $user })
            $results.Add([pscustomobject]@{
                Timestamp=Get-Date; InputIdentifier=$identifier; SamAccountName=$user.SamAccountName;
                UserPrincipalName=$user.UserPrincipalName; OriginalDN=$user.DistinguishedName; TargetOU=$targetOU;
                OriginalEnabled=$user.Enabled; DisableResult='Pending'; MoveResult='Pending'; FinalResult='Validated'; Error=''
            })
        }
        catch {
            $results.Add([pscustomobject]@{
                Timestamp=Get-Date; InputIdentifier=$identifier; SamAccountName=''; UserPrincipalName=''; OriginalDN='';
                TargetOU=$targetOU; OriginalEnabled=''; DisableResult='Not attempted'; MoveResult='Not attempted';
                FinalResult='Validation failed'; Error=$_.Exception.Message
            })
        }
    }

    $hash = (Get-FileHash -LiteralPath $CsvPath -Algorithm SHA256).Hash
    return [pscustomobject]@{
        CsvPath=$CsvPath; CsvHash=$hash; CsvColumn=$firstColumn; RawCount=$rawIdentifiers.Count;
        UniqueCount=$identifiers.Count; DuplicateCount=($rawIdentifiers.Count - $identifiers.Count);
        Domain=$Domain; TargetOU=$targetOU; ValidatedUsers=$validatedUsers; Results=$results;
        ValidationTime=Get-Date; Operator="$env:USERDOMAIN\$env:USERNAME"; Computer=$env:COMPUTERNAME
    }
}

function Invoke-Processing {
    param([Parameter(Mandatory)]$Batch, [Parameter(Mandatory)][bool]$PreviewOnly)

    $currentHash = (Get-FileHash -LiteralPath $Batch.CsvPath -Algorithm SHA256).Hash
    if ($currentHash -ne $Batch.CsvHash) { throw 'The CSV changed after validation. Validate the file again before execution.' }

    $timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $logPath = Join-Path $LogPathBox.Text "Account-Disable-Move-$timestamp.csv"
    $transcriptPath = Join-Path $LogPathBox.Text "Account-Disable-Move-$timestamp.txt"
    $transcriptStarted = $false

    try {
        Start-Transcript -Path $transcriptPath -Force | Out-Null
        $transcriptStarted = $true

        for ($i = 0; $i -lt $Batch.ValidatedUsers.Count; $i++) {
            if ($script:CancellationRequested) {
                for ($j = $i; $j -lt $Batch.Results.Count; $j++) {
                    $Batch.Results[$j].DisableResult = 'Cancelled'
                    $Batch.Results[$j].MoveResult = 'Cancelled'
                    $Batch.Results[$j].FinalResult = 'No change'
                    $Batch.Results[$j].Timestamp = Get-Date
                }
                break
            }

            $entry = $Batch.ValidatedUsers[$i]
            $user = $entry.User
            $result = $Batch.Results[$i]
            $ProgressBar.Value = [math]::Round((($i + 1) / $Batch.ValidatedUsers.Count) * 100)
            $StatusText.Text = "Processing $($i + 1) of $($Batch.ValidatedUsers.Count): $($user.SamAccountName)"
            $window.Dispatcher.Invoke([action]{}, 'Background')

            try {
                if ($PreviewOnly) {
                    $result.DisableResult = if ($user.Enabled) { 'Would disable' } else { 'Already disabled' }
                    $currentParentDN = ($user.DistinguishedName -split ',',2)[1]
                    $result.MoveResult = if ($currentParentDN -ieq $Batch.TargetOU) { 'Already in target OU' } else { 'Would move' }
                    $result.FinalResult = 'No change'
                }
                else {
                    if ($user.Enabled) {
                        Disable-ADAccount -Identity $user.DistinguishedName -Server $Batch.Domain -Confirm:$false
                        $result.DisableResult = 'Disabled'
                    }
                    else { $result.DisableResult = 'Already disabled' }

                    $currentParentDN = ($user.DistinguishedName -split ',',2)[1]
                    if ($currentParentDN -ieq $Batch.TargetOU) { $result.MoveResult = 'Already in target OU' }
                    else {
                        Move-ADObject -Identity $user.DistinguishedName -TargetPath $Batch.TargetOU -Server $Batch.Domain -Confirm:$false
                        $result.MoveResult = 'Moved'
                    }
                    $result.FinalResult = 'Successful'
                }
            }
            catch {
                $result.FinalResult = 'Failed'
                $result.Error = $_.Exception.Message
            }
            finally { $result.Timestamp = Get-Date }
        }

        Export-ResultsLog -Data $Batch.Results -Path $logPath
        return [pscustomobject]@{ LogPath=$logPath; TranscriptPath=$transcriptPath; Results=$Batch.Results }
    }
    finally {
        if ($transcriptStarted) { try { Stop-Transcript | Out-Null } catch {} }
    }
}

$BrowseButton.Add_Click({
    Add-Type -AssemblyName System.Windows.Forms
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Filter = 'CSV files (*.csv)|*.csv|All files (*.*)|*.*'
    $dialog.CheckFileExists = $true
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $CsvPathBox.Text = $dialog.FileName
        Reset-ValidationState
    }
})

$CsvPathBox.Add_TextChanged({ Reset-ValidationState })

$ValidateButton.Add_Click({
    try {
        $script:CancellationRequested = $false
        Set-BusyState -Busy $true
        $StatusText.Text = 'Starting validation...'
        $ProgressBar.Value = 0
        $batch = Invoke-Validation -CsvPath $CsvPathBox.Text -Domain $DomainBox.Text -TargetOUName $TargetOUBox.Text
        $script:ValidatedBatch = $batch
        $script:LastResults = $batch.Results
        $ResultsGrid.ItemsSource = @($batch.Results)

        $failures = @($batch.Results | Where-Object FinalResult -eq 'Validation failed').Count
        $alreadyDisabled = @($batch.Results | Where-Object OriginalEnabled -eq $false).Count
        $alreadyInOU = @($batch.Results | Where-Object { $_.OriginalDN -and (($_.OriginalDN -split ',',2)[1] -ieq $batch.TargetOU) }).Count

        $SummaryText.Text = "Rows: $($batch.RawCount) | Unique accounts: $($batch.UniqueCount) | Duplicates removed: $($batch.DuplicateCount) | Validation failures: $failures | Already disabled: $alreadyDisabled | Already in target OU: $alreadyInOU | Target: $($batch.TargetOU)"
        $StatusText.Text = if ($failures -eq 0) { 'Validation completed successfully.' } else { 'Validation completed with failures. No changes can be executed.' }
        $ExecuteButton.IsEnabled = ($failures -eq 0)
        $ProgressBar.Value = 100
    }
    catch {
        Reset-ValidationState
        $StatusText.Text = 'Validation failed.'
        Show-ErrorDialog $_.Exception.Message
    }
    finally { Set-BusyState -Busy $false; if ($script:ValidatedBatch) { $failures = @($script:ValidatedBatch.Results | Where-Object FinalResult -eq 'Validation failed').Count; $ExecuteButton.IsEnabled = ($failures -eq 0) } }
})

$ExecuteButton.Add_Click({
    try {
        if (-not $script:ValidatedBatch) { throw 'Validate the CSV before execution.' }
        $preview = [bool]$PreviewOnlyCheck.IsChecked

        if (-not $preview) {
            $expected = "DISABLE $($script:ValidatedBatch.UniqueCount) ACCOUNTS"
            $prompt = New-Object System.Windows.Window
            $prompt.Title = 'Production Confirmation'
            $prompt.Width = 560; $prompt.Height = 230; $prompt.WindowStartupLocation = 'CenterOwner'; $prompt.Owner = $window; $prompt.ResizeMode = 'NoResize'
            $panel = New-Object System.Windows.Controls.StackPanel; $panel.Margin = 18
            $text = New-Object System.Windows.Controls.TextBlock
            $text.Text = "This will disable and move $($script:ValidatedBatch.UniqueCount) Active Directory accounts.`n`nType exactly:`n$expected"
            $text.TextWrapping = 'Wrap'; $panel.Children.Add($text) | Out-Null
            $box = New-Object System.Windows.Controls.TextBox; $box.Margin = '0,12,0,12'; $panel.Children.Add($box) | Out-Null
            $buttons = New-Object System.Windows.Controls.StackPanel; $buttons.Orientation='Horizontal'; $buttons.HorizontalAlignment='Right'
            $ok = New-Object System.Windows.Controls.Button; $ok.Content='Proceed'; $ok.Padding='18,6'; $ok.Margin='0,0,8,0'; $ok.IsDefault=$true
            $cancel = New-Object System.Windows.Controls.Button; $cancel.Content='Cancel'; $cancel.Padding='18,6'; $cancel.IsCancel=$true
            $buttons.Children.Add($ok)|Out-Null; $buttons.Children.Add($cancel)|Out-Null; $panel.Children.Add($buttons)|Out-Null; $prompt.Content=$panel
            $confirmed = $false
            $ok.Add_Click({ if ($box.Text -ceq $expected) { $script:ConfirmedProduction=$true; $prompt.DialogResult=$true; $prompt.Close() } else { [System.Windows.MessageBox]::Show($prompt,'Confirmation text does not match.','Confirmation','OK','Warning')|Out-Null } })
            $script:ConfirmedProduction=$false
            $prompt.ShowDialog() | Out-Null
            if (-not $script:ConfirmedProduction) { return }
        }

        $script:CancellationRequested = $false
        Set-BusyState -Busy $true
        $ProgressBar.Value = 0
        $run = Invoke-Processing -Batch $script:ValidatedBatch -PreviewOnly $preview
        $script:LastResults = $run.Results
        $ResultsGrid.ItemsSource = $null
        $ResultsGrid.ItemsSource = @($run.Results)
        $script:LastLogPath = $run.LogPath
        $script:LastTranscriptPath = $run.TranscriptPath
        $OpenLogButton.IsEnabled = $true
        $OpenFolderButton.IsEnabled = $true

        $successful = @($run.Results | Where-Object FinalResult -eq 'Successful').Count
        $failed = @($run.Results | Where-Object FinalResult -eq 'Failed').Count
        $noChange = @($run.Results | Where-Object FinalResult -eq 'No change').Count
        $SummaryText.Text = "Successful: $successful | Failed: $failed | No change / preview / cancelled: $noChange | Results log: $($run.LogPath)"
        $StatusText.Text = if ($preview) { 'Preview completed. No directory changes were made.' } else { 'Production processing completed.' }
        $ProgressBar.Value = 100
        Show-InfoDialog $StatusText.Text
    }
    catch {
        $StatusText.Text = 'Processing failed.'
        Show-ErrorDialog $_.Exception.Message
    }
    finally {
        Set-BusyState -Busy $false
        if ($script:ValidatedBatch) { $ExecuteButton.IsEnabled = $true }
    }
})

$CancelButton.Add_Click({
    $script:CancellationRequested = $true
    $StatusText.Text = 'Cancellation requested. The current account operation will finish first.'
})

$OpenLogButton.Add_Click({ if ($script:LastLogPath -and (Test-Path $script:LastLogPath)) { Start-Process $script:LastLogPath } })
$OpenFolderButton.Add_Click({ if (Test-Path $LogPathBox.Text) { Start-Process explorer.exe $LogPathBox.Text } })

$window.Add_Closing({
    if ($CancelButton.IsEnabled) {
        $_.Cancel = $true
        Show-InfoDialog 'An operation is still running. Cancel it before closing the application.'
    }
})

$window.Title = "Student Account Lifecycle Utility $script:AppVersion"
$window.ShowDialog() | Out-Null
