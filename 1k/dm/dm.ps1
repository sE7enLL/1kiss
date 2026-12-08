# need plan args to avoid powershell preprocess args unexpected behavior
$cc = $args[0]
$cflags = $args[1]

$IsWin = $IsWindows -or ("$env:OS" -eq 'Windows_NT')

echo "cflags=${cflags}"

# split the flags into an argument array (empty result = no extra flags); the old
# Invoke-Expression did the same job but a comma inside a flag ('-Wa,--noexecstack')
# is a parse error there, which made the whole string a single argument
$cflags = ("$cflags".Trim() -split '\s+') | Where-Object { $_ }

if($cc.EndsWith('cl.exe')) {
    # vs2019+ support: 
    &$cc /EP /Zc:preprocessor /PD $cflags (Join-Path $PSScriptRoot 'dm.c')
} else {
    Write-Host "dump command: <<$cc -E -dM $cflags ->>"
    echo ''| &$cc -E -dM $cflags -
}
