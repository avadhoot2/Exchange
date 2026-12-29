#requires -Version 5.1
#requires -Modules Microsoft.Graph.Authentication
#requires -Modules Microsoft.Graph.Reports

<#
.SYNOPSIS
    Collects Microsoft 365 email activity using Microsoft Graph.

.DESCRIPTION
    Downloads Email Activity User Detail reports for:
        D30
        D90
        D180

    Creates:
        MailboxActivity_Current.csv
        MailboxActivity_History.csv
        CollectionStatus.csv
        Raw report CSV files
        Log file

.REQUIREMENTS
    Windows PowerShell 5.1 or PowerShell 7+
    Microsoft.Graph.Authentication
    Microsoft.Graph.Reports
    Microsoft Graph application permission: Reports.Read.All
    Certificate-based application authentication
#>

[CmdletBinding()]
param
(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$TenantId,

    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$ClientId,

    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$CertificateThumbprint,

    [Parameter(Mandatory = $false)]
    [ValidateNotNullOrEmpty()]
    [string]$OutputFolder = "C:\O365MailboxActivity",

    [Parameter(Mandatory = $false)]
    [ValidateRange(1, 3650)]
    [int]$HistoryRetentionDays = 730
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

# ===========================================================================
# Runtime variables
# ===========================================================================

$RunId = Get-Date -Format "yyyyMMdd_HHmmss"
$CollectionStartUtc = [datetime]::
$SnapshotDateUtc = $CollectionStartUtc.ToString("yyyy-MM-dd")

$RawFolder = Join-Path -Path $OutputFolder -ChildPath "Raw"
$LogFolder = Join-Path -Path $OutputFolder -ChildPath "Logs"
$TempFolder = Join-Path -Path $OutputFolder -ChildPath "Temp"

$CurrentFile = Join-Path -Path $OutputFolder -ChildPath "MailboxActivity_Current.csv"
$HistoryFile = Join-Path -Path $OutputFolder -ChildPath "MailboxActivity_History.csv"
$StatusFile = Join-Path -Path $OutputFolder -ChildPath "CollectionStatus.csv"
$LogFile = Join-Path -Path $LogFolder -ChildPath "MailboxActivity_$RunId.log"

$RunStatus = "Failed"
$FailureReason = $null

$D30RowCount = 0
$D90RowCount = 0
$D180RowCount = 0
$CurrentRowCount = 0

# ===========================================================================
# Create folders
# ===========================================================================

$Folders = @(
    $OutputFolder,
    $RawFolder,
    $LogFolder,
    $TempFolder
)

foreach ($Folder in $Folders)
{
    if (-not (Test-Path -LiteralPath $Folder))
    {
        New-Item `
            -Path $Folder `
            -ItemType Directory `
            -Force | Out-Null
    }
}

# ===========================================================================
# Functions
# ===========================================================================

function Write-Log
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory = $true)]
        [string]$Message,

        [Parameter(Mandatory = $false)]
        [ValidateSet("INFO", "WARNING", "ERROR")]
        [string]$Level = "INFO"
    )

    $LogLine = "{0} [{1}] {2}" -f `
        (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), `
        $Level, `
        $Message

    Write-Host $LogLine

    Add-Content `
        -LiteralPath $LogFile `
        -Value $LogLine `
        -Encoding UTF8
}

function Get-FirstPropertyValue
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory = $true)]
        [PSObject]$InputObject,

        [Parameter(Mandatory = $true)]
        [string[]]$PropertyNames
    )

    foreach ($PropertyName in $PropertyNames)
    {
        $Property = $InputObject.PSObject.Properties[$PropertyName]

        if ($null -ne $Property)
        {
            return $Property.Value
        }
    }

    return $null
}

function ConvertTo-NullableInt64
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [object]$Value
    )

    if ($null -eq $Value)
    {
        return $null
    }

    $TextValue = ([string]$Value).Trim()

    if ([string]::IsNullOrWhiteSpace($n $null
    }

    [int64]$ConvertedValue = 0

    $Parsed = [int64]::TryParse(
        $TextValue,
        [System.Globalization.NumberStyles]::Integer,
        [System.Globalization.CultureInfo]::InvariantCulture,
        [ref]$Value
    )

    if ($Parsed)
    {
        return $ConvertedValue
    }

    throw "Unable to convert '$TextValue' to Int64."
}

function ConvertTo-NullableDate
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [object]$Value
    )

    if ($null -eq $Value)
    {
        return $null
    }

    $TextValue = ([string]$Value).Trim()

    if ([string]::IsNullOrWhiteSpace($n $null
    }

    [datetime]$ConvertedDate = [datetime]::MinValue

    = [datetime]::TryParse(
        $TextValue,
       Globalization.CultureInfo]::InvariantCulture,
        [System.Globalization.DateTimeStyles]::AllowWhiteSpaces,
        [ref]$ConvertedDate
    )

    if ($Parsed)
    {
        return $ConvertedDate.Date
    }

    throw "Unable to convert '$TextValue' to DateTime."
}

function ConvertTo-NullableBoolean
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [object]$Value
    )

    if ($null -eq $Value)
    {
        return $null
    }

    $TextValue = ([string]$Value).Trim().ToLowerInvariant()

    if ([string]::IsNullOrWhiteSpace($n $null
    }

    switch ($TextValue)
    {
        "true"
        {
            return $true
        }

        "yes"
        {
            return $true
        }

        "1"
        {
            return $true
        }

        "false"
        {
            return $false
        }

        "no"
        {
            return $false
        }

        "0"
        {
            return $false
        }

        default
        {
            return $null
        }
    }
}

function Get-ObjectPropertyValue
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [object]$InputObject,

        [Parameter(Mandatory = $true)]
        [string]$PropertyName
    )

    if ($null -eq $InputObject)
    {
        return $null
    }

    $Property = $InputObject.PSObject.Properties[$PropertyName]

    if ($null -eq $Property)
    {
        return $null
    }

    return $Property.Value
}

function Get-GraphEmailActivityReport
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory = $true)]
        [ValidateSet("D30", "D90", "D180")]
        [string]$Period
    )

    $TemporaryFile = Join-Path `
        -Path $TempFolder `
        -ChildPath "EmailActivity_${Period}_$RunId.csv"

    $RawFile = Join-Path `
        -Path $RawFolder `
        -ChildPath "EmailActivity_${Period}_$RunId.csv"

    if (Test-Path -LiteralPath $TemporaryFile)
    {
        Remove-Item `
            -LiteralPath $TemporaryFile `
            -Force
    }

    Write-Log -Message "Downloading Graph Email Activity User Detail report for $Period."

    Get-MgReportEmailActivityUserDetail `
        -Period $Period `
        -OutFile $TemporaryFile

    if (-not (Test-Path -LiteralPath $TemporaryFile))
    {
        throw "Graph did not create the expected $Period report file."
    }

    $DownloadedFile = Get-Item -LiteralPath $TemporaryFile

    if ($DownloadedFile.Length -le 0)
    {
        throw "The downloaded $Period report is empty."
    }

    $Rows = @(Import-Csv -LiteralPath $TemporaryFile)

    if ($Rows.Count -eq 0)
    {
        throw "The downloaded $Period report contains no data rows."
    }

    $FirstRow = $Rows[0]
    $UpnColumnExists = $false

    if ($FirstRow.PSObject.Properties["User Principal Name"])
    {
        $UpnColumnExists = $true
    }

    if (-not $UpnColumnExists)
    {
        $ReturnedColumns = $FirstRow.PSObject.Properties.Name -join ", "

        throw "The User Principal Name column was not found in the $Period report. Returned columns: $ReturnedColumns"
    }

    Move-Item `
        -LiteralPath $TemporaryFile `
        -Destination $RawFile `
        -Force

    Write-Log -Message "Downloaded $Period report containing $($Rows.Count) rows."

    return [PSCustomObject]@{
        Period  = $Period
        RawFile = $RawFile
        Rows    = $Rows
    }
}

function Convert-ReportToLookup
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory = $true)]
        [object[]]$Rows,

        [Parameter(Mandatory = $true)]
        [ValidateSet("D30", "D90", "D180")]
        [string]$Period
    )

    $Lookup = @{}

    foreach ($Row in $Rows)
    {
        $UserPrincipalName = Get-FirstPropertyValue `
            -InputObject $Row `
            -PropertyNames @("User Principal Name")

        if ($null -eq $UserPrincipalName)
        {
            continue
        }

        $UserPrincipalName = ([string]$UserPrincipalName).Trim()

        if ([string]::
        {
            continue
        }

        $LookupKey = $UserPrincipalName.ToLowerInvariant()

        $SendCount = ConvertTo-NullableInt64 `
            -Value (
                Get-FirstPropertyValue `
                    -InputObject $Row `
                    -PropertyNames @("Send Count")
            )

        $ReceiveCount = ConvertTo-NullableInt64 `
            -Value (
                Get-FirstPropertyValue `
                    -InputObject $Row `
                    -PropertyNames @("Receive Count")
            )

        $ReadCount = ConvertTo-NullableInt64 `
            -Value (
                Get-FirstPropertyValue `
                    -InputObject $Row `
                    -PropertyNames @("Read Count")
            )

        $LastActivityDate = ConvertTo-NullableDate `
            -Value (
                Get-FirstPropertyValue `
                    -InputObject $Row `
                    -PropertyNames @("Last Activity Date")
            )

        $ReportRefreshDate = ConvertTo-NullableDate `
            -Value (
                Get-FirstPropertyValue `
                    -InputObject $Row `
                    -PropertyNames @("Report Refresh Date")
            )

        $DeletedDate = ConvertTo-NullableDate `
            -Value (
                Get-FirstPropertyValue `
                    -InputObject $Row `
                    -PropertyNames @("Deleted Date")
            )

        $IsDeleted = ConvertTo-NullableBoolean `
            -Value (
                Get-FirstPropertyValue `
                    -InputObject $Row `
                    -PropertyNames @("Is Deleted")
            )

        $DisplayName = Get-FirstPropertyValue `
            -InputObject $Row `
            -PropertyNames @("Display Name")

        $AssignedProducts = Get-FirstPropertyValue `
            -InputObject $Row `
            -PropertyNames @("Assigned Products")

        $HasSentActivity = $false

        if (($null -ne $SendCount) -and ($SendCount -gt 0))
        {
            $HasSentActivity = $true
        }

        $HasReceivedActivity = $false

        if (($null -ne $ReceiveCount) -and ($ReceiveCount -gt 0))
        {
            $HasReceivedActivity = $true
        }

        $Lookup[$LookupKey] = [PSCustomObject]@{
            UserPrincipalName       = $UserPrincipalName
            DisplayName             = $DisplayName
            IsDeleted               = $IsDeleted
            DeletedDate             = $DeletedDate
            LastActivityDate        = $LastActivityDate
            ReportRefreshDate       = $ReportRefreshDate
            AssignedProducts        = $AssignedProducts
            SendCount               = $SendCount
            ReceiveCount            = $ReceiveCount
            ReadCount               = $ReadCount
            HasSendActivity         = $HasSentActivity
            HasReceiveActivity      = $HasReceivedActivity
            HasSendReceiveActivity  = (
                $HasSentActivity -or $HasReceivedActivity
            )
            Period                  = $Period
        }
    }

    return $Lookup
}

function Get-LookupRecord
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory = $true)]
        [hashtable]$Lookup,

        [Parameter(Mandatory = $true)]
        [string]$Key
    )

    if ($Lookup.ContainsKey($Key))
    {
        return $Lookup[$Key]
    }

    return $null
}

function Get-FirstNonEmptyValue
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [object[]]$Values
    )

    foreach ($Value in $Values)
    {
        if ($null -eq $Value)
        {
            continue
        }

        if ($Value -is [string])
        {
            if ([string]::
            {
                continue
            }
        }

        return $Value
    }

    return $null
}

function Get-LatestDate
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [object[]]$Values
    )

    $ValidDates = @()

    foreach ($Value in $Values)
    {
        if ($null -ne $Value)
        {
            $ValidDates += [datetime]$Value
        }
    }

    if ($ValidDates.Count -eq 0)
    {
        return $null
    }

    return (
        $ValidDates |
            Sort-Object -Descending |
            Select-Object -First 1
    )
}

function Write-AtomicCsv
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [object[]]$InputObject,

        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    $TemporaryOutput = "$Path.$RunId.tmp"

    if (Test-Path -LiteralPath $TemporaryOutput)
    {
        Remove-Item `
            -LiteralPath $TemporaryOutput `
            -Force
    }

    $InputObject |
        Export-Csv `
            -LiteralPath $TemporaryOutput `
            -NoTypeInformation `
            -Encoding UTF8

    if (-not (Test-Path -LiteralPath $TemporaryOutput))
    {
        throw "Temporary output file was not created: $TemporaryOutput"
    }

    Move-Item `
        -LiteralPath $TemporaryOutput `
        -Destination $Path `
        -Force
}

# ===========================================================================
# Main processing
# ===========================================================================

try
{
    Write-Log -Message "Starting Microsoft 365 mailbox email activity collection."

    $RequiredModules = @(
        "Microsoft.Graph.Authentication",
        "Microsoft.Graph.Reports"
    )

    foreach ($RequiredModule in $RequiredModules)
    {
        if (-not (Get-Module -ListAvailable -Name $RequiredModule))
        {
            throw "Required PowerShell module is not installed: $RequiredModule"
        }
    }

    Import-Module Microsoft.Graph.Authentication -ErrorAction Stop
    Import-Module Microsoft.Graph.Reports -ErrorAction Stop

    Write-Log -Message "Connecting to Microsoft Graph using certificate authentication."

    Connect-MgGraph `
        -TenantId $TenantId `
        -ClientId $ClientId `
        -CertificateThumbprint $CertificateThumbprint `
        -NoWelcome

    $GraphContext = Get-MgContext

    if ($null -eq $GraphContext)
    {
        throw "Microsoft Graph connection context was not created."
    }

    Write-Log -Message "Successfully connected to Microsoft Graph."

    # Download reports

    $Report30 = Get-GraphEmailActivityReport -Period "D30"
    $Report90 = Get-GraphEmailActivityReport -Period "D90"
    $Report180 = Get-GraphEmailActivityReport -Period "D180"

    $D30RowCount = $Report30.Rows.Count
    $D90RowCount = $Report90.Rows.Count
    $D180RowCount = $Report180.Rows.Count

    # Convert each report to a lookup table

    $Lookup30 = Convert-ReportToLookup `
        -Rows $Report30.Rows `
        -Period "D30"

    $Lookup90 = Convert-ReportToLookup `
        -Rows $Report90.Rows `
        -Period "D90"

    $Lookup180 = Convert-ReportToLookup `
        -Rows $Report180.Rows `
        -Period "D180"

    # Combine all unique user principal names

    $AllKeys = @(
        $Lookup30.Keys
        $Lookup90.Keys
        $Lookup180.Keys
    ) |
        Sort-Object -Unique

    $CurrentData = @()

    foreach ($Key in $AllKeys)
    {
        $Data30 = Get-LookupRecord `
            -Lookup $Lookup30 `
            -Key $Key

        $Data90 = Get-LookupRecord `
            -Lookup $Lookup90 `
            -Key $Key

        $Data180 = Get-LookupRecord `
            -Lookup $Lookup180 `
            -Key $Key

        $PreferredRecord = Get-FirstNonEmptyValue `
            -Values @(
                $Data180,
                $Data90,
                $Data30
            )

        if ($null -eq $PreferredRecord)
        {
            continue
        }

        $DisplayName = Get-FirstNonEmptyValue `
            -Values @(
                (Get-ObjectPropertyValue -InputObject $Data180 -PropertyName "DisplayName"),
                (Get-ObjectPropertyValue -InputObject $Data90 -PropertyName "DisplayName"),
                (Get-ObjectPropertyValue -InputObject $Data30 -PropertyName "DisplayName")
            )

        $AssignedProducts = Get-FirstNonEmptyValue `
            -Values @(
                (Get-ObjectPropertyValue -InputObject $Data180 -PropertyName "AssignedProducts"),
                (Get-ObjectPropertyValue -InputObject $Data90 -PropertyName "AssignedProducts"),
                (Get-ObjectPropertyValue -InputObject $Data30 -PropertyName "AssignedProducts")
            )

        $IsDeleted = Get-FirstNonEmptyValue `
            -Values @(
                (Get-ObjectPropertyValue -InputObject $Data180 -PropertyName "IsDeleted"),
                (Get-ObjectPropertyValue -InputObject $Data90 -PropertyName "IsDeleted"),
                (Get-ObjectPropertyValue -InputObject $Data30 -PropertyName "IsDeleted")
            )

        $DeletedDate = Get-LatestDate `
            -Values @(
                (Get-ObjectPropertyValue -InputObject $Data180 -PropertyName "DeletedDate"),
                (Get-ObjectPropertyValue -InputObject $Data90 -PropertyName "DeletedDate"),
                (Get-ObjectPropertyValue -InputObject $Data30 -PropertyName "DeletedDate")
            )

        $LastActivityDate = Get-LatestDate `
            -Values @(
                (Get-ObjectPropertyValue -InputObject $Data180 -PropertyName "LastActivityDate"),
                (Get-ObjectPropertyValue -InputObject $Data90 -PropertyName "LastActivityDate"),
                (Get-ObjectPropertyValue -InputObject $Data30 -PropertyName "LastActivityDate")
            )

        $ReportRefreshDate = Get-LatestDate `
            -Values @(
                (Get-ObjectPropertyValue -InputObject $Data180 -PropertyName "ReportRefreshDate"),
                (Get-ObjectPropertyValue -InputObject $Data90 -PropertyName "ReportRefreshDate"),
                (Get-ObjectPropertyValue -InputObject $Data30 -PropertyName "ReportRefreshDate")
            )

        $Active30 = Get-ObjectPropertyValue `
            -InputObject $Data30 `
            -PropertyName "HasSendReceiveActivity"

        $Active90 = Get-ObjectPropertyValue `
            -InputObject $Data90 `
            -PropertyName "HasSendReceiveActivity"

        $Active180 = Get-ObjectPropertyValue `
            -InputObject $Data180 `
            -PropertyName "HasSendReceiveActivity"

        if ($Active30 -eq $true)
        {
            $ActivityBand = "0-30 days"
        }
        elseif ($Active90 -eq $true)
        {
            $ActivityBand = "31-90 days"
        }
        elseif ($Active180 -eq $true)
        {
            $ActivityBand = "91-180 days"
        }
        else
        {
            $ActivityBand = "No send/receive activity in 180 days"
        }

        $CurrentData += [PSCustomObject]@{
            SnapshotDateUtc       = $SnapshotDateUtc
            CollectedAtUtc        = $CollectionStartUtc.ToString("yyyy-MM-ddTHH:mm:ssZ")

            ReportRefreshDate     = if ($null -ne $ReportRefreshDate)
            {
                $ReportRefreshDate.ToString("yyyy-MM-dd")
            }
            else
            {
                $null
            }

            DisplayName           = $DisplayName
            UserPrincipalName     = $PreferredRecord.UserPrincipalName
            EmailAddress          = $PreferredRecord.UserPrincipalName
            AssignedProducts      = $AssignedProducts
            IsDeleted             = $IsDeleted

            DeletedDate           = if ($null -ne $DeletedDate)
            {
                $DeletedDate.ToString("yyyy-MM-dd")
            }
            else
            {
                $null
            }

            LastActivityDate      = if ($null -ne $LastActivityDate)
            {
                $LastActivityDate.ToString("yyyy-MM-dd")
            }
            else
            {
                $null
            }

            SendCount30           = Get-ObjectPropertyValue `
                                        -InputObject $Data30 `
                                        -PropertyName "SendCount"

            ReceiveCount30        = Get-ObjectPropertyValue `
                                        -InputObject $Data30 `
                                        -PropertyName "ReceiveCount"

            ReadCount30           = Get-ObjectPropertyValue `
                                        -InputObject $Data30 `
                                        -PropertyName "ReadCount"

            HasSent30             = Get-ObjectPropertyValue `
                                        -InputObject $Data30 `
                                        -PropertyName "HasSendActivity"

            HasReceived30         = Get-ObjectPropertyValue `
                                        -InputObject $Data30 `
                                        -PropertyName "HasReceiveActivity"

            ActiveSendReceive30   = $Active30

            SendCount90           = Get-ObjectPropertyValue `
                                        -InputObject $Data90 `
                                        -PropertyName "SendCount"

            ReceiveCount90        = Get-ObjectPropertyValue `
                                        -InputObject $Data90 `
                                        -PropertyName "ReceiveCount"

            ReadCount90           = Get-ObjectPropertyValue `
                                        -InputObject $Data90 `
                                        -PropertyName "ReadCount"

            HasSent90             = Get-ObjectPropertyValue `
                                        -InputObject $Data90 `
                                        -PropertyName "HasSendActivity"

            HasReceived90         = Get-ObjectPropertyValue `
                                        -InputObject $Data90 `
                                        -PropertyName "HasReceiveActivity"

            ActiveSendReceive90   = $Active90

            SendCount180          = Get-ObjectPropertyValue `
                                        -InputObject $Data180 `
                                        -PropertyName "SendCount"

            ReceiveCount180       = Get-ObjectPropertyValue `
                                        -InputObject $Data180 `
                                        -PropertyName "ReceiveCount"

            ReadCount180          = Get-ObjectPropertyValue `
                                        -InputObject $Data180 `
                                        -PropertyName "ReadCount"

            HasSent180            = Get-ObjectPropertyValue `
                                        -InputObject $Data180 `
                                        -PropertyName "HasSendActivity"

            HasReceived180        = Get-ObjectPropertyValue `
                                        -InputObject $Data180 `
                                        -PropertyName "HasReceiveActivity"

            ActiveSendReceive180  = $Active180

            ActivityBand          = $ActivityBand
        }
    }

    $CurrentData = @(
        $CurrentData |
            Sort-Object -Property UserPrincipalName
    )

    $CurrentRowCount = $CurrentData.Count

    if ($CurrentRowCount -eq 0)
    {
        throw "No mailbox activity records were generated."
    }

    Write-AtomicCsv `
        -InputObject $CurrentData `
        -Path $CurrentFile

    Write-Log -Message "Created current Power BI dataset with $CurrentRowCount rows."

    # =======================================================================
    # Historical dataset
    # =======================================================================

    $ExistingHistory = @()
    $HistoryCutoffDate = [datetime]::

    if (Test-Path -LiteralPath $HistoryFile)
    {
        $ImportedHistory = @(Import-Csv -LiteralPath $HistoryFile)

        foreach ($HistoryRow in $ImportedHistory)
        {
            [datetime]$HistoryDate = [datetime]::

            $HistoryDateParsed = [datetime]::
                [string]$HistoryRow.SnapshotDateUtc,
                [ref]$HistoryDate
            )

            if ($HistoryDateParsed)
            {
                if (
                    ($HistoryDate.Date -ge $HistoryCutoffDate) -and
                    ($HistoryRow.SnapshotDateUtc -ne $SnapshotDateUtc)
                )
                {
                    $ExistingHistory += $HistoryRow
                }
            }
        }
    }

    $UpdatedHistory = @(
        $ExistingHistory
        $CurrentData
    )

    Write-AtomicCsv `
        -InputObject $UpdatedHistory `
        -Path $HistoryFile

    Write-Log -Message "Updated historical dataset with $($UpdatedHistory.Count) total rows."

    $RunStatus = "Succeeded"

    Write-Log -Message "Microsoft 365 mailbox activity collection completed successfully."
}
catch
{
    $FailureReason = $_.Exception.Message

    Write-Log `
        -Level "ERROR" `
        -Message $FailureReason

    throw
}
finally
{
    $CollectionEndUtc = [datetime]::

    $StatusData = @(
        [PSCustomObject]@{
            RunId              = $RunId
            Status             = $RunStatus
            StartedAtUtc       = $CollectionStartUtc.ToString("yyyy-MM-ddTHH:mm:ssZ")
            CompletedAtUtc     = $CollectionEndUtc.ToString("yyyy-MM-ddTHH:mm:ssZ")
            D30Rows            = $D30RowCount
            D90Rows            = $D90RowCount
            D180Rows           = $D180RowCount
            CurrentDatasetRows = $CurrentRowCount
            FailureReason      = $FailureReason
            CurrentFile        = $CurrentFile
            HistoryFile        = $HistoryFile
            LogFile            = $LogFile
        }
    )

    try
    {
        Write-AtomicCsv `
            -InputObject $StatusData `
            -Path $StatusFile
    }
    catch
    {
        Write-Host "Unable to write collection status file: $($_.Exception.Message)"
    }

    Disconnect-MgGraph `
        -ErrorAction SilentlyContinue | Out-Null
}