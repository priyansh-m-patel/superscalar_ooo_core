# Each mutation starts from the checked-out sources and a fresh work library.
$workspace="$base/mutants"
Ensure-Directory $workspace
function Replace-Once($file,$before,$after) {
    $source=[IO.File]::ReadAllText($file)
    if(!$source.Contains($before) -or $source.IndexOf($before) -ne $source.LastIndexOf($before)){
        throw "mutation requires one exact source match in $file"
    }
    [IO.File]::WriteAllText($file,$source.Replace($before,$after))
}
function Test-Mutant($id,$module,$before,$after,$bench,$diagnostic) {
    Case $id {
        $path="$workspace/$id"
        Ensure-Directory "$path/rtl"
        Copy-Item "$root/rtl/*.sv" "$path/rtl" -Force
        Push-Location $path
        try {
            Replace-Once "$path/rtl/$module.sv" $before $after
            $files=@(Get-ChildItem "$path/rtl/*.sv" | ForEach-Object FullName)
            Sim xvlog (@('--sv','-i',"$path/rtl")+$files+@("$root/tb/$bench.sv")) 'compile.log'
            Elaborate $bench mutant
            try { Sim xsim @('mutant','-R') 'result.log' }
            catch { if (!(Select-String -Path result.log -Pattern "Fatal: ($diagnostic)")) {throw} }
            if(!(Select-String -Path result.log -Pattern "Fatal: ($diagnostic)")){
                throw "Expected checker did not detect $id. See $path/result.log"
            }
        } finally { Pop-Location }
    }
}
Case 'jalr-mask' {
    $dir="$workspace/jalr-mask"
    Ensure-Directory $dir
    Copy-Item "$root/tb/ref/iss_ref.cpp" $dir -Force
    Replace-Once "$dir/iss_ref.cpp" '(a + imm) & ~1u' '(a + imm)'
    Tool 'C:/msys64/ucrt64/bin/g++.exe' @('-std=c++14','-static',"-I$root/tb/ref","$dir/iss_ref.cpp","$bin/iss_test.o","$bin/rv_encode.o",'-o',"$dir/mutant.exe") "$dir/build.log"
    try { Tool "$dir/mutant.exe" @() "$dir/result.log" } catch {
        if(!(Select-String -Path "$dir/result.log" -Pattern 'jalr alias')){throw}
    }
    if(!(Select-String -Path "$dir/result.log" -Pattern 'jalr alias')){throw 'unmasked JALR survived'}
}
Test-Mutant redirect rob '!mispredict[0] && lane_rdy[1]' 'lane_rdy[1]' tb_rob 'redirect prefix'
Test-Mutant oldest lsq 'age(entries[s].tag) > age(entries[youngest].tag)' 'age(entries[s].tag) < age(entries[youngest].tag)' tb_lsq 'Unexpected CDB'
Test-Mutant partial lsq '(entries[youngest].mask & entries[l].mask) == entries[l].mask' 'overlap' tb_lsq 'Unexpected CDB'
Test-Mutant replay lsq 'entries[l].state == LOAD_WAIT && !blocked' 'entries[l].state == LOAD_WAIT && !blocked && overlap' tb_lsq 'Timeout waiting for tag'
Test-Mutant denied lsq "held_message == '0 || cdb_ready" "1'b1" tb_lsq 'Unexpected CDB|Timeout waiting for tag'
Test-Mutant x0 decoder "if (rd == 5'b0)" "if (1'b0)" tb_decode_stage 'Decode'
Test-Mutant stalled rat 'if (dispatch_fire) begin' "if (1'b1) begin" tb_rat 'Sparse allocation'
# Re-run the unmodified checkers. A broken baseline invalidates mutation results.
Case 'baseline-iss' { Tool "$bin/iss_test.exe" @() "$workspace/baseline-iss.log" }
Push-Location $workspace
try {
    $rtl="$root/rtl"
    Compile
    foreach($bench in 'tb_lsq','tb_rob','tb_decode_stage','tb_rat'){
        Case "baseline-$bench" {
            Elaborate $bench $bench
            Sim xsim @($bench,'-R') "$bench.log"
            PassMarker "$bench.log" "PASS $bench"
        }
    }
} finally { Pop-Location }
