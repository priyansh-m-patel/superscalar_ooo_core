param($Vivado,$Build)
Ensure-Directory $Build
Push-Location $Build
try {
    Copy-Item "$root/tb/ref/iss_ref.h","$root/tb/ref/iss_ref.cpp","$root/tb/dpi/iss_dpi.cpp" . -Force
    Sim xsc @('--cppversion','14','iss_ref.cpp','iss_dpi.cpp') 'build.log'
    $files=@(Get-ChildItem "$root/rtl/*.sv" | ForEach-Object FullName)
    Sim xvlog (@('--sv','-d','ISS_DPI','-i',"$root/rtl",'-i',"$root/tb")+$files+@("$root/tb/tb_ooo.sv")) 'compile.log'
    Sim xelab @('tb_ooo','-debug','typical','-s','lockstep','--sv_lib','dpi','--sv_root','xsim.dir/work/xsc') 'elab.log'
    Tool "$bin/rv_asm.exe" @("$root/tb/tests/directed/memory.s",'--out','program.hex') 'asm.log'
    Set-Content data.hex '89abcdef' -Encoding ascii
    $n=@(Get-Content program.hex).Count
    $stop='{0:x8}' -f (4*($n-1))
    $params=@('lockstep')
    foreach($p in 'IMEM=program.hex','DMEM=data.hex',"IWORDS=$n",'DWORDS=1',"STOP_PC=$stop"){
        $params+=@('--testplusarg',$p)
    }
    Tool "$bin/iss_ref.exe" @('program.hex','--data','data.hex') 'iss.log'
    Sim xsim ($params+@('--testplusarg','CHECK_RESET','-R')) 'lockstep.log'
    PassMarker 'lockstep.log' 'DUT_DONE'
    & "$PSScriptRoot/diff_trace.ps1" -Dir $Build
    Ensure-Directory "$Build/negative"
    $negative=$params+@('--testplusarg','OUT=negative','--testplusarg','CORRUPT_DPI','--wdb','negative/failure.wdb','--tclbatch',"$root/tb/scripts/failure.tcl")
    try { Sim xsim $negative 'negative.log' }
    catch { if(!(Select-String 'negative.log' -Pattern 'Fatal: DPI mismatch seq=\s*2 ')){throw} }
    if(!(Select-String 'negative.log' -Pattern 'Fatal: DPI mismatch seq=\s*2 ') -or
       !(Test-Path 'negative/failure.wdb')) { throw 'DPI negative control or waveform capture failed' }
} finally { Pop-Location }
