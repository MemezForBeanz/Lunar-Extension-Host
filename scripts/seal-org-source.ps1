<#
.SYNOPSIS
  Makes an encrypted entry for SEALED in src\lua\core\lib\OrgSources.lua.
.DESCRIPTION
  Run it on a PC joined to the Active Directory domain whose PCs should be offered the
  pack on first start. Only PCs of that domain can open the entry. Paste the line it
  prints into SEALED. Keep the plain source out of this repository.
.EXAMPLE
  scripts\seal-org-source.ps1 -Id example -Source \\server\share\packs\example
#>
param([Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][string]$Source)
$ErrorActionPreference = "Stop"
$repo = Split-Path -Parent $PSScriptRoot
$tree = Join-Path $repo "vendor\luarocks-tree"
$env:LUA_PATH = "$tree\share\lua\5.1\?.lua;$tree\share\lua\5.1\?\init.lua;;"
$env:LUA_CPATH = "$tree\lib\lua\5.1\?.dll;;"
$env:LUNAR_SEAL_ID = $Id
$env:LUNAR_SEAL_SOURCE = $Source
Push-Location $repo
try { & (Join-Path $repo "vendor\luajit\bin\luajit.exe") scripts\seal_org_source.lua } finally { Pop-Location }
exit $LASTEXITCODE
