param([Parameter(Mandatory)][string]$Dir)
$ErrorActionPreference = 'Stop'
$meta = @(Import-Csv "$Dir/lanes.csv")
$problems = New-Object System.Collections.Generic.List[string]
foreach ($ext in 'csv','regs','mem') {
    $expected = [IO.File]::ReadAllLines("$Dir/expected.$ext")
    $actual = [IO.File]::ReadAllLines("$Dir/actual.$ext")
    $common = [Math]::Min($expected.Length,$actual.Length)
    for ($i=0; $i -lt $common; ++$i) {
        if ($expected[$i] -cne $actual[$i]) {
            $where = "index $i"
            if ($ext -eq 'csv' -and $i -gt 0) {
                $lane=$meta[$i-1]
                $where="seq=$($i-1) cycle=$($lane.cycle) lane=$($lane.lane) tag=$($lane.tag)"
                $start=[Math]::Max(0,$i-3)
                $end=[Math]::Min($actual.Length-1,$i+3)
                $actual[$start..$end] | Set-Content "$Dir/divergence.txt" -Encoding ascii
            }
            $problems.Add("$ext mismatch at $where expected $($expected[$i]) actual $($actual[$i])")
            break
        }
    }
    if ($expected.Length -ne $actual.Length) {
        $problems.Add("$ext length mismatch at line $common after cycle=$($meta[-1].cycle) expected $($expected.Length) actual $($actual.Length)")
    }
}
$expected = Get-Content "$Dir/expected.json" -Raw | ConvertFrom-Json
$actual = Get-Content "$Dir/actual.json" -Raw | ConvertFrom-Json
foreach ($field in 'reason','pc','instr','cause','retired_count') {
    if ($expected.$field -cne $actual.$field) { $problems.Add("terminal $field expected $($expected.$field) actual $($actual.$field)") }
}
if ($meta.Count -ne $actual.retired_count) { $problems.Add('lane record count mismatch') }
if ($problems.Count) { throw ($problems -join [Environment]::NewLine) }
