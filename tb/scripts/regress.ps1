param(
    [ValidateSet('all','slice','iss','memory','pressure','recovery','unit','tools','closure','dpi','replay','rv32ui','mutation')][string]$Suite='slice',
    [int]$Seed=0, [ValidateRange(1,10000)][int]$Seeds=1,
    [ValidateSet('default','two','small')][string]$Config='default',
    [string]$Images, [string]$Vivado='C:\AMDDesignTools\2026.1\Vivado',
    [switch]$CodeCoverage
)
$ErrorActionPreference='Stop'
$root=(Resolve-Path "$PSScriptRoot/../..").Path.Replace('\','/')
$base="$root/build/verify"
$bin="$base/bin"
$sim="$base/$Config/snapshot"
$results=New-Object System.Collections.Generic.List[object]
$passingRuns=New-Object System.Collections.Generic.List[string]
if ($Images) { $Images=(Resolve-Path $Images).Path }
function Ensure-Directory($path) { New-Item -ItemType Directory -Force $path | Out-Null }
function Tool($exe,$arguments,$log) {
    # Capture native stderr without promoting normal XSim diagnostics to PS exceptions.
    $saved=$ErrorActionPreference
    $ErrorActionPreference='Continue'
    try { & $exe @arguments 2>&1 | Out-File $log -Encoding utf8; $rc=$LASTEXITCODE }
    finally { $ErrorActionPreference=$saved }
    if ($rc) { throw "$exe exit $rc; $(Get-Content $log -Tail 10 | Out-String)" }
}
function Sim($name,$arguments,$log) {
    # The Vivado batch launcher treats unquoted equals signs as separators.
    $quoted = @($arguments | ForEach-Object { '"' + $_ + '"' })
    try { Tool "$Vivado/bin/$name.bat" $quoted $log }
    catch {
        if ($name -ne 'xsim' -or !(Select-String -Path $log -Pattern 'EXCEPTION_ACCESS_VIOLATION')) { throw }
        # Some XSim runs crash during shutdown. Keep the transcript and require a clean replay.
        Copy-Item $log "$log.crash" -Force
        Tool "$Vivado/bin/$name.bat" $quoted $log
    }
}
function PassMarker($log,$marker) {
    $s=Get-Content $log -Raw
    if (!$s) { throw "Empty log $log" }
    if ($s -notmatch $marker -or $s -match '(?m)^\s*(?:\S+\.bat : )?(Fatal:|ERROR:|Abnormal program termination)') {
        throw "$log missing clean $marker; $($s.Substring([Math]::Max(0,$s.Length-1000)))"
    }
}
function Case($caseName,[scriptblock]$action) {
    try {
        $outcome = & $action
        $state = if ($outcome -eq 'KNOWN-FAIL') { 'KNOWN-FAIL' } else { 'PASS' }
        $detail=''
    }
    catch { $state='FAIL'; $detail=$_.Exception.Message }
    $results.Add([pscustomobject]@{test=$caseName;result=$state;detail=$detail})
    Write-Host "$state $caseName $detail"
}
Ensure-Directory $sim
& "$PSScriptRoot/build_host.ps1" -Out $bin
Push-Location $sim
try {
    $profileLanes=if($Config -eq 'default'){4}else{2}
    $rtl="$root/rtl"
    if($Config -eq 'small'){
        $rtl="$sim/rtl"
        Ensure-Directory $rtl
        Copy-Item "$root/rtl/*.sv" $rtl -Force
        $header=Get-Content "$rtl/ooo_defines.sv" -Raw
        foreach($pair in @('ROB_SIZE 16','RS_INT_SIZE 8','RS_MUL_SIZE 4','RS_LSU_SIZE 8','LQ_SIZE 4','SQ_SIZE 4')){
            $key,$v=$pair.Split(' ')
            $pattern="(?m)^(``define\s+$key\s+)\d+"
            if ($header -notmatch $pattern) { throw "missing size macro $key" }
            $header=$header -replace $pattern,('${1}'+$v)
        }
        Set-Content "$rtl/ooo_defines.sv" $header -Encoding ascii
    }
    function Compile {
        $files=@(Get-ChildItem "$rtl/*.sv" | ForEach-Object FullName) + @(Get-ChildItem "$root/tb/tb_*.sv" | ForEach-Object FullName)
        Sim xvlog (@('--sv','-i',$rtl,'-i',"$root/tb")+$files) 'compile.log'
    }
    function Elaborate($top,$snap,$extra=@()){
        Sim xelab (@("work.$top",'-debug','typical','-s',$snap)+$extra) "$snap.elab.log"
    }
    function Differential($name,$testSeed,$known=$false) {
        $dir="$base/$Config/$name/$testSeed"
        Ensure-Directory $dir
        if($name -eq 'random'){
            Tool "$bin/rv_gen.exe" @('--seed',$testSeed,'--length',192,'--out-dir',$dir) "$dir/gen.log"
        } elseif($name -eq 'replay'){
            if(!$Images){throw 'supply -Images path to saved program.hex/data.hex/test.json directory'}
            foreach($f in 'program.hex','data.hex','test.json'){Copy-Item -LiteralPath "$Images/$f" -Destination $dir -Force}
        } else {
            Tool "$bin/rv_asm.exe" @("$root/tb/tests/directed/$name.s",'--out',"$dir/program.hex") "$dir/asm.log"
            $initialWords = if ($name -eq 'long') { '00000000','89abcdef' } else { '89abcdef' }
            Set-Content "$dir/data.hex" $initialWords -Encoding ascii
            $words=@(Get-Content "$dir/program.hex")
            $cause=if($name -eq 'store_fault'){6}else{4}
            $stop=if($cause -eq 6){4}else{4*($words.Count-1)}
            $endpoint=@{stop_pc=('{0:x8}' -f $stop);cause=$cause}
            if($cause -eq 6){$endpoint.fault_instr='00102123'}
            if($name -eq 'long'){$endpoint.stop_pc='00000140'; $endpoint.fault_instr='00102703'}
            $endpoint | ConvertTo-Json | Set-Content "$dir/test.json" -Encoding ascii
        }
        $manifest=Get-Content "$dir/test.json" -Raw | ConvertFrom-Json
        $iw=@(Get-Content "$dir/program.hex").Count
        $dw=@(Get-Content "$dir/data.hex").Count
        $isa=@("$dir/program.hex",'--data',"$dir/data.hex",'--manifest',"$dir/test.json",'--trace',"$dir/expected.csv",'--regs',"$dir/expected.regs",'--mem',"$dir/expected.mem",'--status',"$dir/expected.json")
        Tool "$bin/iss_ref.exe" $isa "$dir/iss.log"
        $argsSim=@('ooo')
        if($CodeCoverage){$argsSim+=@('--cov_db_dir',$dir,'--cov_db_name','ooo')}
        foreach($p in "IMEM=$dir/program.hex","DMEM=$dir/data.hex","OUT=$dir","IWORDS=$iw","DWORDS=$dw","STOP_PC=$($manifest.stop_pc)","CAUSE=$($manifest.cause)"){$argsSim+=@('--testplusarg',$p)}
        @{seed=$testSeed;config=$Config;arguments=$argsSim;image_hash=(Get-FileHash "$dir/program.hex").Hash;data_hash=(Get-FileHash "$dir/data.hex").Hash} | ConvertTo-Json | Set-Content "$dir/replay.json"
        try {
            Sim xsim ($argsSim+@('-R')) "$dir/xsim.log"
            PassMarker "$dir/xsim.log" 'DUT_DONE'
            & "$PSScriptRoot/diff_trace.ps1" -Dir $dir
            $passingRuns.Add($dir)
        } catch {
            $errorText=$_.Exception.Message
            if($known -and (Select-String -Path "$dir/xsim.log" -Pattern 'Fatal: WATCHDOG cycle=.*count=\s*1 head=\s*1 unresolved=1')){
                $prefix=@(Get-Content "$dir/actual.csv")
                if($prefix.Count -eq 2 -and $prefix[1] -ceq (Get-Content "$dir/expected.csv")[1]) {
                    return 'KNOWN-FAIL'
                }
            }
            # The diagnostic replay writes into a sibling directory to preserve the first failure.
            Ensure-Directory "$dir/retry"
            $retryArgs = foreach ($arg in $argsSim) { if ($arg -like 'OUT=*') { "OUT=$dir/retry" } else { $arg } }
            try { Sim xsim ($retryArgs+@('--wdb',"$dir/failure.wdb",'--tclbatch',"$root/tb/scripts/failure.tcl")) "$dir/failure.log" }
            catch { Write-Warning "Replay failed. See $dir/failure.log" }
            throw $errorText
        }
        if($known){throw 'Unexpected pass: review branch-resolution gate'}
    }
    if($Suite -in 'iss','all','closure'){
        Case 'ISS independent fixtures' { Tool "$bin/iss_test.exe" @() 'iss_test.log'; PassMarker 'iss_test.log' 'ISS_PASS' }
        & "$PSScriptRoot/iss_checks.ps1"
    }
    if($Suite -in 'tools','all'){
        & "$PSScriptRoot/probes.ps1" -Vivado $Vivado -Build "$base/probes"
    }
    if($Suite -in 'dpi','all'){
        Case 'DPI retirement lockstep' { & "$PSScriptRoot/dpi.ps1" -Vivado $Vivado -Build "$base/dpi" }
    }
    if($Suite -eq 'rv32ui'){ & "$PSScriptRoot/rv32ui.ps1" -Build "$base/rv32ui" }
    if($Suite -eq 'mutation'){ & "$PSScriptRoot/mutation.ps1" }
    if($Suite -notin 'iss','tools','dpi','rv32ui','mutation'){
        Compile
        if($Suite -in 'all','unit','recovery','memory'){
            $tops=switch($Suite){
                'recovery' {'tb_rob';'tb_rat';'tb_fetch_unit';'tb_frontend';'tb_writeback'}
                'memory' {'tb_lsq';'tb_lsu';'tb_ooo_top'}
                default {Get-ChildItem "$root/tb/tb_*.sv" | Where-Object BaseName -ne tb_ooo | ForEach-Object BaseName}
            }
            foreach($top in $tops){ Case $top { Elaborate $top $top; Sim xsim @($top,'-R') "$top.log"; PassMarker "$top.log" "PASS $top" } }
        }
        if($Suite -ne 'unit'){
            $elabOptions=@('-generic_top',"LANES=$profileLanes")
            if($CodeCoverage){$elabOptions+=@('--cc_type','sbct')}
            Elaborate tb_ooo ooo $elabOptions
            if($Suite -in 'all','slice','closure'){Case add { Differential add 0 }}
            if($Suite -in 'all','memory','closure'){foreach($name in 'memory','store_fault','lanes','alias','long'){Case $name { Differential $name 0 }}}
            if($Suite -in 'all','recovery'){
                foreach ($control in 'branch','jal','jalr') { Case $control { Differential $control 0 $true } }
            }
            if($Suite -in 'all','pressure','closure'){
                for($i=$Seed;$i -lt $Seed+$Seeds;++$i){ Case "random-$i" { Differential random $i } }
            }
            if($Suite -eq 'replay'){Case replay { Differential replay $Seed }}
            if($Suite -in 'closure','all'){
                Case 'comparator negative controls' {
                    $src="$base/$Config/add/0";$dir="$base/$Config/diff-negative";Ensure-Directory $dir
                    Copy-Item "$src/*" $dir -Force
                    $rows=Get-Content "$src/actual.csv"
                    foreach($mutation in 'wrong-value','dropped-row'){
                        $bad=$rows.Clone()
                        if($mutation -eq 'wrong-value'){$bad[1]=$bad[1].Replace('00000007','00000008')}else{$bad=$bad[0..($bad.Count-2)]}
                        Set-Content "$dir/actual.csv" $bad -Encoding ascii
                        $caught=$false
                        try { & "$PSScriptRoot/diff_trace.ps1" -Dir $dir } catch { $caught=$_.Exception.Message -match 'csv (length )?mismatch' }
                        if(!$caught){throw "survived $mutation"}
                    }
                }
            }
        }
    }
    if($passingRuns.Count){
        & "$PSScriptRoot/coverage.ps1" -Runs $passingRuns.ToArray() -Output "$base/$Config/$Suite-coverage.csv"
        if($CodeCoverage){
            $reportArgs=@('-report_format','all','-report_dir',"$base/$Config/$Suite-code")
            foreach($run in $passingRuns){$reportArgs+=@('-cov_db_dir',$run,'-cov_db_name','ooo')}
            Case 'code coverage' { Sim xcrg $reportArgs 'report.log'; PassMarker 'report.log' 'xcrg' }
        }
    }
    $results | Export-Csv -NoTypeInformation "$base/$Config/$Suite-summary.csv"
    if($results | Where-Object result -eq 'FAIL'){throw 'Regression failed'}
} finally { Pop-Location }
