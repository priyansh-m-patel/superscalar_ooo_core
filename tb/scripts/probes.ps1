param($Vivado,$Build)
Ensure-Directory $Build
Push-Location $Build
try {
    $probe="$PSScriptRoot/../probes"
    Copy-Item "$probe/*" . -Force
    $gcc='C:\msys64\ucrt64\bin\g++.exe'
    Tool $gcc @('--version') 'host-version.log'
    '#include <iostream>', 'int main(){std::cout << "HELLO_RV32\n";}' | Set-Content hello.cpp -Encoding ascii
    Tool $gcc @('-std=c++14','-static','hello.cpp','-o','hello.exe') 'hello-build.log'
    Tool '.\hello.exe' @() 'hello.log'
    PassMarker 'hello.log' '^HELLO_RV32\s*$'
    foreach($p in 'sva','cov','rnd','dpi'){
        Case "probe-$p" {
            Sim xvlog @('--sv',"$p.sv") "$p.compile.log"
            $extra=@()
            if($p -eq 'dpi'){
                Sim xsc @('dpi.c') 'dpi.build.log'
                $extra=@('--sv_lib','dpi','--sv_root','xsim.dir/work/xsc')
            }
            Sim xelab (@($p,'-s',$p)+$extra) "$p.elab.log"
            Sim xsim @($p,'-R') "$p.run.log"
            PassMarker "$p.run.log" ($p.ToUpper()+'_PASS')
        }
    }
    Case 'probe-SVA-negative' {
        try { Sim xsim @('sva','--testplusarg','BAD','-R') 'bad.log' } catch {}
        if(!(Select-String 'bad.log' -Pattern 'Fatal: SVA_TRIP')){throw 'negative property survived'}
    }
    Sim xelab @('sva','-s','ccprobe','--cc_type','sbct','--cov_db_dir','covdb','--cov_db_name','ccprobe') 'cc.elab.log'
    Sim xsim @('ccprobe','-R') 'cc.run.log'
    try { Sim xcrg @('-cov_db_dir','covdb','-cov_db_name','ccprobe','-report_format','text','-report_dir','report') 'coverage.log' }
    catch { if(!(Select-String 'coverage.log' -Pattern 'PRO license')){throw} }
    if(Select-String 'coverage.log' -Pattern 'PRO license'){
        $results.Add([pscustomobject]@{test='xcrg';result='UNAVAILABLE';detail='BASIC licence'})
    } elseif(!(Get-ChildItem report -File -Recurse)){throw 'empty code coverage report'}
} finally { Pop-Location }
