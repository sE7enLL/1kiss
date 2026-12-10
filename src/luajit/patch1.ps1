$lib_src = $args[0]
$ver = $args[1]

# LuaJIT 的 debug 路径短名由 LUA_IDSIZE 控制（默认 60）。
# 这里在 fetch 之后、build 之前把它改大；脚本是幂等的，重复构建不会失败。
$luaconf = Join-Path $lib_src 'src/luaconf.h'
if (!(Test-Path $luaconf -PathType Leaf)) {
    throw "luajit patch: cannot find $luaconf"
}

$idsize = if ($env:LUAJIT_IDSIZE) { $env:LUAJIT_IDSIZE } else { '512' }
if ($idsize -notmatch '^\d+$' -or [int]$idsize -lt 60) {
    throw "luajit patch: LUAJIT_IDSIZE must be an integer >= 60, got '$idsize'"
}

$content = Get-Content -Raw $luaconf
$pattern = '(?m)^(#define\s+LUA_IDSIZE\s+)(\d+)(\s*/\*[^\r\n]*\*/\s*)$'
if ($content -notmatch $pattern) {
    throw "luajit patch: LUA_IDSIZE definition not found in $luaconf; check upstream luaconf.h format"
}

$current = $Matches[2]
if ($current -eq $idsize) {
    Write-Host "luajit patch: LUA_IDSIZE already $idsize (ver=$ver)"
    return
}

$replacement = '${1}' + $idsize + '${3}'
$newContent = [regex]::Replace($content, $pattern, $replacement)
[System.IO.File]::WriteAllText($luaconf, $newContent, [System.Text.Encoding]::ASCII)
Write-Host "luajit patch: LUA_IDSIZE $current -> $idsize (ver=$ver)"
