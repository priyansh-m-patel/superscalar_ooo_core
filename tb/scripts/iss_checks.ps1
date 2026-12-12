# Exercise the CLI without relying on RTL or a cross-compiler.
$work="$base/$Config/iss-checks"
Ensure-Directory $work
Push-Location $work
try {
    Case 'assembler and CLI contract' {
        Tool "$bin/rv_asm.exe" @("$root/tb/tests/directed/add.s",'--out','program.hex') 'asm.log'
        if(((Get-Content program.hex) -join ',') -cne '00700093,00300113,002081b3,00102003'){
            throw 'incorrect ADD image'
        }
        Tool "$bin/iss_ref.exe" @('program.hex','--max-insns',3) 'ref.log'
        $rows=@(Import-Csv expected.csv)
        if($rows.Count -ne 3 -or $rows[2].rd_value -cne '0000000a'){throw 'incorrect ADD trace'}
        & "$bin/iss_ref.exe" program.hex --max-insns 2
        if($LASTEXITCODE -ne 1 -or (Get-Content expected.json -Raw | ConvertFrom-Json).reason -ne 'LIMIT'){
            throw 'instruction bound ignored'
        }
        foreach($bad in '123','zzzzzzzz','000000000','1234567x'){
            Set-Content invalid.hex $bad -Encoding ascii
            $caught=$false
            try { Tool "$bin/iss_ref.exe" @('invalid.hex') 'invalid.log' }
            catch { $caught=$_.Exception.Message -match 'exit 2;' }
            if(!$caught){throw "malformed input accepted: $bad"}
        }
    }
    Case 'generator termination and deterministic replay' {
        $options=@('--seed',73,'--branch-pct',35,'--length',512,'--footprint',16384,
                   '--dep-distance',5,'--waw-pct',40,'--alias-pct',30,'--memory-pct',60)
        foreach($iteration in 1,2){
            Tool "$bin/rv_gen.exe" $options 'gen.log'
            Tool "$bin/iss_ref.exe" @('program.hex','--data','data.hex','--manifest','test.json','--max-insns',512) 'gen-ref.log'
            $digest=(Get-FileHash program.hex,data.hex,expected.csv,expected.regs,expected.mem | ForEach-Object Hash) -join ''
            if($iteration -eq 2 -and $digest -ne $previous){throw 'non-deterministic replay'}
            $previous=$digest
        }
        $count=(Get-Content expected.json -Raw | ConvertFrom-Json).retired_count
        if($count -ge 512 -or $count -lt 256){throw 'unexpected forward control flow'}
    }
} finally { Pop-Location }
