param([Parameter(Mandatory)][string[]]$Runs, [Parameter(Mandatory)][string]$Output)
$ErrorActionPreference='Stop'
$bins=@{}
foreach ($dir in $Runs) {
    foreach ($row in Import-Csv "$dir/coverage.csv") {
        $bins[$row.bin]+=[long]$row.hits
    }
}
$bins.GetEnumerator() | Sort-Object Name |
    Select-Object @{n='bin';e={$_.Key}},@{n='hits';e={$_.Value}} |
    Export-Csv -NoTypeInformation $Output
