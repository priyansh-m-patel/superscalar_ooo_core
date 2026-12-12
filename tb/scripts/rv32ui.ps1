param($Build)
$extern="$base/external"
$upstream="$extern/riscv-tests"
$cc="$extern/xpack-riscv-none-elf-gcc-15.2.0-1/bin/riscv-none-elf"
$envdir="$root/tb/tests/rv32ui"
if(!(Test-Path "$cc-gcc.exe") -or !(Test-Path "$upstream/isa/rv32ui/add.S")){
    throw "Run tb/scripts/install_rv32ui.ps1 to install the pinned optional assets"
}
function Words($path,$offset){
    $words=New-Object System.Collections.Generic.List[string]
    if(Test-Path $path){
        $bytes=[IO.File]::ReadAllBytes($path)
        if($bytes.Length){
            for($i=0;$i -lt $offset;$i+=4){$words.Add('00000000')}
            for($i=0;$i -lt $bytes.Length;$i+=4){
                $word=New-Object byte[] 4
                [Array]::Copy($bytes,$i,$word,0,[Math]::Min(4,$bytes.Length-$i))
                $words.Add(('{0:x8}' -f [BitConverter]::ToUInt32($word,0)))
            }
        }
    }
    return $words
}
foreach($file in Get-ChildItem "$upstream/isa/rv32ui/*.S"){
    $name=$file.BaseName
    if($name -in 'fence_i','ma_data'){
        $results.Add([pscustomobject]@{test=$name;result='SKIP';detail='Outside aligned RV32I split-ROM profile'})
        continue
    }
    Case "rv32ui-$name" {
        $dir="$Build/$name"; Ensure-Directory $dir
        Push-Location $dir
        try {
            Tool "$cc-gcc.exe" @('-march=rv32i','-mabi=ilp32','-nostdlib','-nostartfiles','-mno-relax',"-I$envdir","-I$upstream/isa/macros/scalar","-T$envdir/map.ld",$file.FullName,'-o','test.elf') 'link.log'
            Tool "$cc-objdump.exe" @('-d','test.elf') 'disasm.log'
            Tool "$cc-objcopy.exe" @('-O','binary','-j','.text','test.elf','text.bin') 'text.log'
            Tool "$cc-objcopy.exe" @('-O','binary','-j','.data','test.elf','data.bin') 'data.log'
            [IO.File]::WriteAllLines("$dir/program.hex",[string[]]@(Words "$dir/text.bin" 0))
            [IO.File]::WriteAllLines("$dir/data.hex",[string[]]@(Words "$dir/data.bin" 4096))
            Tool "$cc-nm.exe" @('test.elf') 'symbols.log'
            $line=Select-String '^([0-9a-f]{8}) T golden_pass$' -Path 'symbols.log'
            if(!$line){throw 'missing independent pass endpoint'}
            $stop=$line.Matches[0].Groups[1].Value
            @{stop_pc=$stop;cause=4}|ConvertTo-Json|Set-Content test.json -Encoding ascii
            Tool "$bin/iss_ref.exe" @('program.hex','--data','data.hex','--manifest','test.json') 'iss.log'
            if((Get-Content expected.regs)[10] -ne '00000001'){throw 'missing pass signature'}
        } finally {Pop-Location}
    }
}
