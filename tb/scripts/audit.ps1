# Recheck saved runs, including campaigns split across invocations.
param([int]$First=0,[int]$Seeds=100)
$ErrorActionPreference='Stop'
$base=(Resolve-Path "$PSScriptRoot/../../build/verify").Path
foreach($config in 'default','two','small') {
    $results=foreach($seed in $First..($First+$Seeds-1)){
        $dir="$base/$config/random/$seed"
        $replay=Get-Content "$dir/replay.json" -Raw | ConvertFrom-Json
        if($replay.seed -ne $seed -or $replay.config -ne $config -or
           (Get-FileHash "$dir/program.hex").Hash -ne $replay.image_hash -or
           (Get-FileHash "$dir/data.hex").Hash -ne $replay.data_hash) {throw "image mismatch in $dir"}
        $log=Get-Content "$dir/xsim.log" -Raw
        if($log -match 'Fatal:|ERROR:|Abnormal program termination' -or $log -notmatch 'DUT_DONE count=(\d+) cycles=(\d+)'){
            throw "incomplete simulation in $dir"
        }
        $count=[int]$Matches[1]
        $cycles=[int]$Matches[2]
        & "$PSScriptRoot/diff_trace.ps1" -Dir $dir
        if($count -ne (Get-Content "$dir/expected.json" -Raw | ConvertFrom-Json).retired_count){throw "count mismatch in $dir"}
        [pscustomobject]@{config=$config;seed=$seed;retired=$count;cycles=$cycles;result='PASS'}
    }
    $results | Export-Csv -NoTypeInformation "$base/$config/audit-summary.csv"
    Write-Host "$config $($results.Count) passing seeds, $(($results | Measure-Object retired -Sum).Sum) instructions"
}
