# Optional checkout and native Windows cross-compiler; everything stays under build/verify.
$ErrorActionPreference='Stop'
$dest=Join-Path (Resolve-Path "$PSScriptRoot/../..") 'build/verify/external'
New-Item -Force -Type Directory $dest | Out-Null
$pin='61d7d4863db26c864aeeb84c8381b614b762085e'
if(!(Test-Path "$dest/riscv-tests/.git")){
    git init "$dest/riscv-tests"
    git -C "$dest/riscv-tests" fetch --depth=1 https://github.com/riscv-software-src/riscv-tests.git $pin
    if($LASTEXITCODE){throw 'upstream fetch failed'}
    git -C "$dest/riscv-tests" checkout --detach FETCH_HEAD
}
if((git -C "$dest/riscv-tests" rev-parse HEAD) -ne $pin){throw 'unexpected upstream revision'}
$name='xpack-riscv-none-elf-gcc-15.2.0-1-win32-x64.zip'
$url="https://github.com/xpack-dev-tools/riscv-none-elf-gcc-xpack/releases/download/v15.2.0-1/$name"
if(!(Test-Path "$dest/$name")){
    curl.exe -fLsS --retry 3 -o "$dest/$name" $url
    if($LASTEXITCODE){throw 'archive download failed'}
}
$sha='85EF714DACD273B1DADF4AF4892774520AC01915BFA6DA816A56E7E41591E09E'
if((Get-FileHash "$dest/$name").Hash -ne $sha){throw 'unexpected archive hash'}
tar.exe -xf "$dest/$name" -C $dest
if($LASTEXITCODE){throw 'archive extraction failed'}
