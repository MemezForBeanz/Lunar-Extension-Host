--- Windows transport and detached handoff for organization packs.
local cjson = require("cjson")
local lfs = require("lfs")
local mime = require("mime")
local OrgProfile = require("core.lib.OrgProfile")
local PackUpdate = require("core.lib.PackUpdate")
local platform = require("core.platform")
local win = require("core.platform.win32")

local M = {}
local serial = 0

-- Script is bundled with Lunar. Parameters (including URLs and paths) are data
-- on stdin. The same ZIP reader lists the entries and writes their contents.
M.SCRIPT = [=[
$ErrorActionPreference = 'Stop'
$env:PSModulePath = Join-Path $PSHOME 'Modules'
$utf8 = [Text.UTF8Encoding]::new($false)
[Console]::InputEncoding = $utf8
[Console]::OutputEncoding = $utf8
function Send($data, [bool]$ok = $true, [string]$summary = '') {
    [Console]::WriteLine((ConvertTo-Json -Compress -Depth 5 -InputObject @{
        v=1; type='result'; ok=$ok; data=$data; summary=$summary
    }))
}
function Copy-Bounded($source, $target, [long]$limit) {
    $buffer = New-Object byte[] 65536
    $total = 0L
    while (($n = $source.Read($buffer, 0, $buffer.Length)) -gt 0) {
        $total += $n
        if ($total -gt $limit) { throw 'The published file exceeds its size limit' }
        $target.Write($buffer, 0, $n)
    }
    return $total
}
$inputStream = $null
$zipStream = $null
$zip = $null
$client = $null
$response = $null
$remote = $false
try {
    $p = ConvertFrom-Json -InputObject ([Console]::In.ReadToEnd())
    if ($p.op -in @('manifest','download')) {
        $remote = $true
        if ($p.location.StartsWith('\\')) {
            $inputStream = [IO.File]::OpenRead($p.location)
        } else {
            $uri = [Uri]$p.location
            if ($uri.Scheme -ne 'https' -or $uri.UserInfo) { throw 'The pack source must use HTTPS' }
            Add-Type -AssemblyName System.Net.Http
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            $handler = [Net.Http.HttpClientHandler]::new()
            $handler.AllowAutoRedirect = $false
            $client = [Net.Http.HttpClient]::new($handler)
            $client.DefaultRequestHeaders.UserAgent.ParseAdd('Lunar-Pack-Updater')
            $response = $client.GetAsync($uri, [Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
            if ([int]$response.StatusCode -in @(401,403)) { throw [UnauthorizedAccessException]::new('Access denied by the HTTPS source') }
            [void]$response.EnsureSuccessStatusCode()
            $inputStream = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
        }
        $remote = $false
    }
    if ($p.op -eq 'manifest') {
        $buffer = [IO.MemoryStream]::new()
        [void](Copy-Bounded $inputStream $buffer $p.limit)
        Send @{body=[Convert]::ToBase64String($buffer.ToArray())}
        exit 0
    }
    if ($p.op -in @('download','verify')) {
        if ($p.op -eq 'verify') { $inputStream = [IO.File]::OpenRead($p.staged) }
        $output = [IO.File]::Open($p.archive, 'CreateNew', 'Write', 'None')
        try { $received = Copy-Bounded $inputStream $output $p.size } finally { $output.Dispose() }
        if ($received -ne $p.size) { throw 'Pack size does not match pack.json' }
    }
    $zipStream = [IO.File]::OpenRead($p.archive)
    if ($p.op -ne 'extract') {
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $digest = [BitConverter]::ToString($sha.ComputeHash($zipStream)).Replace('-', '') }
        finally { $sha.Dispose() }
        if ($digest -ne $p.sha256) { throw 'Pack SHA-256 does not match pack.json' }
        $zipStream.Position = 0
    }
    Add-Type -AssemblyName System.IO.Compression
    $zip = [IO.Compression.ZipArchive]::new($zipStream, 'Read')
    if ($p.op -eq 'download') {
        $entry = $zip.GetEntry('profile.json')
        if (!$entry -or $entry.Length -gt $p.profileLimit) { throw 'Missing or oversized profile.json in the pack' }
        $buffer = [IO.MemoryStream]::new()
        $stream = $entry.Open()
        try { [void](Copy-Bounded $stream $buffer $p.profileLimit) } finally { $stream.Dispose() }
        Send @{body=[Convert]::ToBase64String($buffer.ToArray())}
    } elseif ($p.op -eq 'verify') {
        if ($zip.Entries.Count -gt $p.entryLimit) { throw 'Too many entries in the pack ZIP' }
        if (![IO.Compression.ZipArchiveEntry].GetProperty('ExternalAttributes')) { throw 'ZIP attributes are unavailable' }
        $entries = @(foreach ($entry in $zip.Entries) {
            if ($entry.FullName.Length -gt 512) { throw 'A ZIP entry name is too long' }
            @{ name=$entry.FullName; folded=$entry.FullName.ToUpperInvariant(); size=$entry.Length; attrs=$entry.ExternalAttributes }
        })
        Send @{entries=$entries}
    } elseif ($p.op -eq 'extract') {
        # The parent already checked every entry in this protected copy. Only
        # create ordinary files/directories and inherit the staging folder ACL.
        foreach ($entry in $zip.Entries) {
            $path = [IO.Path]::Combine($p.dir, $entry.FullName.Replace('/', '\'))
            if ($entry.FullName.EndsWith('/')) {
                [void][IO.Directory]::CreateDirectory($path)
            } else {
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
                $output = [IO.File]::Open($path, 'CreateNew', 'Write', 'None')
                try {
                    $stream = $entry.Open()
                    try { $received = Copy-Bounded $stream $output $entry.Length } finally { $stream.Dispose() }
                    if ($received -ne $entry.Length) { throw 'ZIP entry size does not match the listing' }
                } finally { $output.Dispose() }
            }
        }
        Send @{}
    } else { throw 'Unknown pack operation' }
} catch {
    $e = $_.Exception
    $denied = $false
    while ($e) {
        if ($e -is [UnauthorizedAccessException] -or (($e.HResult -band 65535) -in @(5,65,86,1219,1326))) { $denied = $true }
        $e = $e.InnerException
    }
    $code = if ($remote -and $denied) { 'access_denied' } else { 'io' }
    Send @{code=$code} $false $_.Exception.Message
    exit 1
} finally {
    if ($zip) { $zip.Dispose() } elseif ($zipStream) { $zipStream.Dispose() }
    if ($inputStream) { $inputStream.Dispose() }
    if ($response) { $response.Dispose() }
    if ($client) { $client.Dispose() }
}
]=]

local function powershell(script)
	local system = win.system_binaries_dir()
	if not system then return nil, "Windows system directory is unavailable" end
	return { system .. "\\WindowsPowerShell\\v1.0\\powershell.exe", "-NoLogo", "-NoProfile", "-NonInteractive",
		"-EncodedCommand", win.encode_powershell(script) }, system
end

--- ProcessJob options that run the bundled transport script on one request.
-- @tparam table plan the request (`op` = `manifest`, `download`, `verify` or `extract`).
-- @tparam number timeout seconds before the job is stopped.
-- @tparam function done called as `done(data)` or `done(nil, reason, code)`.
-- @treturn[1] table job options for `ProcessJob.start` or `host:startJob`.
-- @treturn[2] nil
-- @treturn[2] string why PowerShell could not be located.
function M.job_options(plan, timeout, done)
	local argv, cwd = powershell(M.SCRIPT)
	if not argv then return nil, cwd end
	return { argv = argv, cwd = cwd, stdin = cjson.encode(plan), timeout = timeout, max_line = 16 * 1024 * 1024,
		background = true, -- the first check runs while the window is opening
		on_exit = function(res)
			local data = res.result and res.result.data
			if res.status == "ok" and type(data) == "table" then return done(data) end
			done(nil, res.summary or "Could not read the pack source",
				res.timed_out and "timeout" or (type(data) == "table" and data.code or nil))
		end }
end

--- Read `pack.json` from a parsed source, size-limited.
-- @tparam table opts `{ host }`, the host that runs the job.
-- @tparam table folder a source from `PackSource.parse`.
-- @tparam function done called as `done(body)` or `done(nil, reason, code)`.
-- @return the started job, or nil and an error.
function M.read_manifest(opts, folder, done)
	local job, err = M.job_options({ op = "manifest", limit = PackUpdate.MAX_MANIFEST,
		location = folder.location .. folder.separator .. "pack.json" }, 15, function(data, reason, code)
		if not data then return done(nil, reason, code) end
		local body = type(data.body) == "string" and mime.unb64(data.body)
		if not body then return done(nil, "Empty or invalid pack.json") end
		done(body)
	end)
	if not job then return nil, err end
	job.activity = false
	return opts.host:startJob(job)
end

--- Whether a path is an absolute local drive path with no device names, streams or
-- trailing dots, so it can be handed to the elevated helper.
-- @tparam string path the path to check.
-- @treturn boolean
function M.local_path(path)
	if type(path) ~= "string" or #path > 1024 or not path:match("^%a:\\[^\\]")
		or path:sub(3):find('[/:*?"<>|%c]') or path:find("\\\\", 1, true) then return false end
	for part in path:sub(4):gmatch("[^\\]+") do
		if part:match("[%. ]$") or PackUpdate.device_name(part) then return false end
	end
	return true
end

--- Delete a staged pack and its private cache folder.
-- @tparam table staged `{ path }` from `stage`.
function M.discard(staged)
	os.remove(staged.path)
	lfs.rmdir(platform.path:dirname(staged.path))
end

--- Download a pack into the local update cache, checking its size, SHA-256 and the
-- version in its profile.json against the manifest.
-- @tparam table opts `{ host }`.
-- @tparam table folder a source from `PackSource.parse`.
-- @tparam table manifest a manifest from `PackUpdate.validate_manifest`.
-- @tparam function done called as `done(staged)` (`{ path, name }`) or `done(nil, reason, code)`.
-- @return the started job, or nil and an error.
function M.stage(opts, folder, manifest, done)
	local cache = platform.path:join(platform.cache_dir(), "updates", "packs")
	if not M.local_path(cache) then return nil, "The pack cache must be a local Windows folder" end
	local ok, err = platform.mkdirs(cache)
	if not ok then return nil, err end
	serial = serial + 1
	local dir = platform.path:join(cache, string.format("%d-%d-%d", LUNAR_PID or 0, os.time(), serial))
	ok, err = lfs.mkdir(dir)
	if not ok then return nil, err end
	local staged = { path = platform.path:join(dir, "pack.zip") }
	local function finish(data, reason, code)
		local body = data and type(data.body) == "string" and mime.unb64(data.body)
		local read, profile = pcall(cjson.decode, body or "")
		if read then
			profile, reason = OrgProfile.validate(profile, dir, { dir_name = manifest.id, fs = { exists = function() return false end } })
			if profile and profile.version == manifest.version then
				staged.name = profile.name:gsub("%c", " ")
				return done(staged)
			end
			reason = reason or "profile.json version does not match pack.json"
		end
		M.discard(staged)
		done(nil, reason or "Invalid profile.json in the pack", code)
	end
	local job, why = M.job_options({ op = "download", location = folder.location .. folder.separator .. manifest.file,
		archive = staged.path, sha256 = manifest.sha256, size = manifest.size, profileLimit = PackUpdate.MAX_PROFILE }, 300, finish)
	if job then
		job.activity = { title = "Download organization pack", cancel = true }
		job, why = opts.host:startJob(job)
	end
	if not job then M.discard(staged) end
	return job, why
end

--- Sign in to a UNC source's server through `--org-pack-login`.
-- @tparam table opts `{ host }`.
-- @tparam table folder a UNC source from `PackSource.parse`.
-- @tparam string user account name.
-- @tparam string password password, sent on stdin only.
-- @tparam function done called as `done(ok, summary)`.
-- @return the started job, or nil and an error.
function M.connect(opts, folder, user, password, done)
	return opts.host:startJob({ argv = { LUNAR_EXE_PATH, "--org-pack-login" }, timeout = 25,
		stdin = cjson.encode({ source = folder.location, user = user, password = password }),
		activity = { title = "Connect to " .. folder.server, cancel = true },
		on_exit = function(res) done(res.status == "ok", res.summary) end })
end

local function ps_path(value)
	return "[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('" .. mime.b64(value) .. "'))"
end

local function protected_executable(exe)
	if not M.local_path(exe) then return nil end
	while not exe:match("^%a:\\$") do
		if not platform.admin_only(exe) then return nil end
		local parent = platform.path:dirname(exe)
		if parent == exe then return nil end
		exe = parent
	end
	return true
end

--- Hand a staged pack to a detached relauncher: it waits for Lunar to exit, runs
-- `--apply-org-pack` elevated, deletes the staged zip and starts Lunar again.
-- Refused unless Lunar runs from an administrator-protected folder.
-- @tparam table result the check result with a first install's `install_origin`.
-- @tparam table staged `{ path }` from `stage`.
-- @treturn[1] boolean true when the relauncher started.
-- @treturn[2] nil
-- @treturn[2] string why it could not start.
function M.launch(result, staged)
	local exe, pid = LUNAR_EXE_PATH, tonumber(LUNAR_PID)
	if win.shell_blocked() then return nil, "Restart is disabled in this session" end
	if not pid or pid < 1 or not protected_executable(exe) then
		return nil, "Install Lunar in an administrator-protected folder to install organization packs"
	end
	if not M.local_path(staged.path) then return nil, "Invalid staged pack path" end
	local manifest, err = PackUpdate.validate_manifest(result.manifest)
	if not manifest then return nil, err end
	manifest.version = string.format("%.0f", manifest.version)
	local payload = mime.b64(cjson.encode({ manifest = manifest, archive = staged.path,
		bootstrap = result.bootstrap, source = result.source, install_origin = result.install_origin }))
	local script = table.concat({
		"$ErrorActionPreference = 'Stop'",
		"$env:PSModulePath = Join-Path $PSHOME 'Modules'",
		"$exe = " .. ps_path(exe),
		"$archive = " .. ps_path(staged.path),
		"$app = Get-Process -Id " .. tostring(pid) .. " -ErrorAction SilentlyContinue",
		"if ($app -and !$app.WaitForExit(30000)) { exit 1 }",
		"try { Start-Process -FilePath $exe -ArgumentList '--apply-org-pack','" .. payload .. "' -Verb RunAs -Wait -WindowStyle Hidden -WorkingDirectory $PSHOME }",
		"finally {",
		"  try { [IO.File]::Delete($archive) } catch {}",
		"  try { [IO.Directory]::Delete([IO.Path]::GetDirectoryName($archive)) } catch {}",
		"  Start-Process -FilePath $exe -WorkingDirectory ([IO.Path]::GetDirectoryName($exe))",
		"}",
	}, "\n")
	local argv, cwd = powershell(script)
	if not argv then return nil, cwd end
	if not require("core.lib.Updater").safe_path(argv[1]) then return nil, "Unsafe Windows PowerShell path" end
	argv[1] = '"' .. argv[1] .. '"'
	return require("subprocess").start_detached('"' .. table.concat(argv, " ") .. '"', cwd)
end

return M
