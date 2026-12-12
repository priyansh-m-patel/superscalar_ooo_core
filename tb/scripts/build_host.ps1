param([string]$Out)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot/../..").Path
if (!$Out) { $Out = "$root/build/verify/bin" }
New-Item -Force -Type Directory $Out | Out-Null
$env:Path = "C:\msys64\ucrt64\bin;$env:Path"
$compiler = (Get-Command g++.exe -ErrorAction Stop).Source
Push-Location $Out
try {
    $sources = "$root/tb/ref"
    $options = '-std=c++14','-O2','-Wall','-Wextra','-Werror'
    foreach ($name in 'iss_ref','iss_main','rv_encode','rv_asm','rv_gen','iss_test') {
        $src = "$sources/$name.cpp"
        $obj = "$name.o"
        $inputs = @((Get-Item $src)) + @(Get-ChildItem "$sources/*.h") + @((Get-Item $PSCommandPath))
        if (!(Test-Path $obj) -or ($inputs | Where-Object LastWriteTimeUtc -gt (Get-Item $obj).LastWriteTimeUtc)) {
            & $compiler @options -c $src -o $obj
            if ($LASTEXITCODE) { throw "compile $name" }
        }
    }
    $targets = @{iss_ref='iss_main','iss_ref';rv_gen='rv_gen','rv_encode','iss_ref';rv_asm='rv_asm','rv_encode','iss_ref';iss_test='iss_test','iss_ref','rv_encode'}
    foreach ($target in $targets.Keys) {
        $objects = @($targets[$target] | ForEach-Object { "$_.o" })
        if (!(Test-Path "$target.exe") -or (Get-Item $objects | Where-Object LastWriteTimeUtc -gt (Get-Item "$target.exe").LastWriteTimeUtc)) {
            & $compiler @objects -static -o "$target.exe"
            if ($LASTEXITCODE) { throw "link $target" }
        }
    }
} finally { Pop-Location }
