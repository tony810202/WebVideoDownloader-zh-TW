@echo off
setlocal
rem Keep the default console code page for Windows PowerShell Read-Host.
set "WEBVIDEO_SELF=%~f0"
powershell.exe -NoLogo -NoProfile -Command "$s = [IO.File]::ReadAllText($env:WEBVIDEO_SELF, [Text.Encoding]::UTF8); $p = [regex]::Split($s, '(?m)^#=== POWERSHELL ===\r?$' , 2); if ($p.Length -ne 2) { throw 'Missing script payload' }; & ([scriptblock]::Create($p[1]))"
set "WEBVIDEO_RC=%ERRORLEVEL%"
if not "%WEBVIDEO_RC%"=="0" pause
exit /b %WEBVIDEO_RC%
#=== POWERSHELL ===
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$toolDir = Join-Path $env:LOCALAPPDATA 'WebVideoDownloader'
$outDir = Join-Path $env:USERPROFILE 'Downloads\WebVideos'
$localYt = Join-Path $toolDir 'yt-dlp.exe'
$localFf = Join-Path $toolDir 'ffmpeg'
$null = New-Item -ItemType Directory -Path $toolDir,$outDir -Force

function Get-Download([string]$Url, [string]$Destination) {
    $partial = "$Destination.partial"
    try {
        $oldProgress = $ProgressPreference
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $partial
        Move-Item -LiteralPath $partial -Destination $Destination -Force
    } finally {
        $ProgressPreference = $oldProgress
        if (Test-Path -LiteralPath $partial) { Remove-Item -LiteralPath $partial -Force }
    }
}
function Get-FfmpegLocation {
    if ((Test-Path (Join-Path $localFf 'ffmpeg.exe')) -and (Test-Path (Join-Path $localFf 'ffprobe.exe'))) { return $localFf }
    if ((Get-Command ffmpeg.exe -CommandType Application -ErrorAction SilentlyContinue) -and (Get-Command ffprobe.exe -CommandType Application -ErrorAction SilentlyContinue)) { return 'PATH' }
    return $null
}
function Install-Ffmpeg {
    if ($env:PROCESSOR_ARCHITECTURE -notin @('AMD64','ARM64') -and $env:PROCESSOR_ARCHITEW6432 -notin @('AMD64','ARM64')) { throw '自動安裝 FFmpeg 需要支援 x64 的 Windows。' }
    $temp = Join-Path $toolDir ('ffmpeg-temp-' + [guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $temp
    try {
        $zip = Join-Path $temp 'ffmpeg.zip'
        Write-Host '正在下載 FFmpeg（檔案較大，請留意網路流量）...'
        Get-Download 'https://github.com/FFmpeg-Builds/FFmpeg-Builds/releases/download/latest/ffmpeg-master-latest-win64-gpl.zip' $zip
        Expand-Archive -LiteralPath $zip -DestinationPath (Join-Path $temp 'extract') -Force
        $ff = Get-ChildItem -LiteralPath (Join-Path $temp 'extract') -Filter ffmpeg.exe -File -Recurse | Select-Object -First 1
        if (-not $ff -or -not (Test-Path (Join-Path $ff.DirectoryName 'ffprobe.exe'))) { throw 'FFmpeg 壓縮檔缺少必要的執行檔。' }
        $null = New-Item -ItemType Directory -Path $localFf -Force
        Copy-Item -LiteralPath $ff.FullName,(Join-Path $ff.DirectoryName 'ffprobe.exe') -Destination $localFf -Force
    } finally { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host '======================================'
Write-Host '       網頁影片下載器 V6.3.2｜繁體中文・背景偵測與擋廣告版'
Write-Host '======================================'
try {
    if (-not (Test-Path -LiteralPath $localYt)) {
        $existing = Get-Command yt-dlp.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($existing) { $yt = $existing.Source }
        else {
            Write-Host '首次執行：正在從 GitHub 下載 yt-dlp...'
            $asset = 'yt-dlp.exe'
            if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { $asset = 'yt-dlp_arm64.exe' }
            elseif ($env:PROCESSOR_ARCHITECTURE -eq 'x86' -and -not $env:PROCESSOR_ARCHITEW6432) { $asset = 'yt-dlp_x86.exe' }
            Get-Download "https://github.com/yt-dlp/yt-dlp/releases/latest/download/$asset" $localYt
            $yt = $localYt
        }
    } else { $yt = $localYt }
    $ffLocation = Get-FfmpegLocation
    if (-not $ffLocation) {
        Write-Host '未偵測到 FFmpeg。自動寫入影片標題與來源網址需要此工具。' -ForegroundColor Yellow
        Write-Host '是否安裝 FFmpeg（檔案較大）？[Y/N，預設 Y（直接 Enter）]' -ForegroundColor Cyan
        $install = (Read-Host).Trim()
        if (-not $install -or $install -match '^(y|yes)$') {
            try { Install-Ffmpeg; $ffLocation = Get-FfmpegLocation }
            catch { Write-Warning "FFmpeg 安裝失敗，將使用基本模式：$($_.Exception.Message)" }
        }
    }
    Write-Host "影片儲存位置：$outDir"
    Write-Host '新版以網頁影片標題命名，保留網址識別碼；下載完成後自動寫入來源網址。'
    Write-Host '僅下載你有權保存的影片；不支援 DRM 解密。'
    function Test-WebUrl([string]$Value) {
        $parsed = $null
        return ([uri]::TryCreate($Value, [UriKind]::Absolute, [ref]$parsed) -and $parsed.Scheme -in @('http','https') -and $parsed.Host)
    }
    function Read-Clean([string]$Prompt) {
        Write-Host $Prompt -ForegroundColor Cyan
        return (Read-Host).Trim().Trim('"').Trim("'")
    }
    function Get-UrlKey([string]$Url) {
        # Hash the exact input URL to distinguish generic extractors with identical IDs.
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try {
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($Url)
            $hash = $sha.ComputeHash($bytes)
            return ([System.BitConverter]::ToString($hash).Replace('-', '').ToLowerInvariant().Substring(0, 16))
        } finally { $sha.Dispose() }
    }
    $queueRoot = Join-Path $toolDir 'Queue'
    # Keep this engine filename for compatibility with already-running V6 schedulers.
    $queueEngine = Join-Path $toolDir 'queue_engine_v6_0.ps1'
    $queueSource = @'
param([string]$Mode, [string]$Root, [string]$Engine, [string]$TaskId = '')
$ErrorActionPreference = 'Stop'
$utf8 = [Text.UTF8Encoding]::new($false)

function Read-JsonFile([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    for ($i = 0; $i -lt 5; $i++) {
        try { return (ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)) -ErrorAction Stop) }
        catch { Start-Sleep -Milliseconds 100 }
    }
    return $null
}
function Write-JsonFile([string]$Path, $Value) {
    $tmp = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    $bak = $tmp + '.bak'
    try {
        [IO.File]::WriteAllText($tmp, ($Value | ConvertTo-Json -Depth 10), $utf8)
        for ($i = 0; $i -lt 15; $i++) {
            try {
                if ([IO.File]::Exists($Path)) { [IO.File]::Replace($tmp, $Path, $bak) }
                else { [IO.File]::Move($tmp, $Path) }
                return
            } catch { if ($i -eq 14) { throw }; Start-Sleep -Milliseconds 150 }
        }
    } finally {
        Remove-Item -LiteralPath $tmp,$bak -Force -ErrorAction SilentlyContinue
    }
}
function Try-Lock([string]$Path) {
    try { return [IO.File]::Open($Path, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
    catch { return $null }
}
function Get-QueueJobs {
    foreach ($dir in @(Get-ChildItem -LiteralPath $Root -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^job-[a-f0-9]{16}$' })) {
        $job = Read-JsonFile (Join-Path $dir.FullName 'task.json')
        if (-not $job -or $dir.Name -ne ('job-' + $job.Id)) { continue }
        $status = Read-JsonFile (Join-Path $dir.FullName 'state.json')
        [pscustomobject]@{ Dir=$dir.FullName; Job=$job; State=$status }
    }
}
function Save-State([string]$Dir,[string]$Phase,[int]$Attempt,[string]$Message='', [int]$ChildId=0,[string]$ChildStart='', [string]$NextUtc='', [int]$ExitCode=-1) {
    Write-JsonFile (Join-Path $Dir 'state.json') @{
        Phase=$Phase; Attempt=$Attempt; UpdatedUtc=[datetime]::UtcNow.ToString('o'); Message=$Message;
        ChildId=$ChildId; ChildStart=$ChildStart; NextUtc=$NextUtc; ExitCode=$ExitCode
    }
}
function Is-ChildAlive($State) {
    if (-not $State -or -not $State.ChildId -or -not $State.ChildStart) { return $false }
    $p = $null
    try {
        $p = Get-Process -Id ([int]$State.ChildId) -ErrorAction Stop
        $expected = [datetimeoffset]::Parse([string]$State.ChildStart).UtcDateTime
        return (-not $p.HasExited -and [Math]::Abs(($p.StartTime.ToUniversalTime() - $expected).TotalSeconds) -lt 2)
    } catch { return $false }
    finally { if ($p) { $p.Dispose() } }
}
function Get-QueueConfig {
    $config = Read-JsonFile (Join-Path $Root 'config.json')
    $limit = 2
    $paused = $false
    if ($config) {
        $v = 0
        if ([int]::TryParse([string]$config.Limit,[ref]$v) -and $v -ge 1 -and $v -le 4) { $limit = $v }
        $paused = ($config.Paused -eq $true)
    }
    return [pscustomobject]@{Limit=$limit; Paused=$paused}
}
function Open-EngineProcess([string]$Kind, [string]$Id='') {
    # Never place a media URL or form credentials on the PowerShell command line.
    $pathEsc = $Engine.Replace("'","''")
    $rootEsc = $Root.Replace("'","''")
    if ($Kind -notin @('Scheduler','Worker') -or ($Id -and $Id -notmatch '^[a-f0-9]{16}$')) { throw 'Invalid engine invocation.' }
    $command = "& ([scriptblock]::Create([IO.File]::ReadAllText('$pathEsc',[Text.Encoding]::UTF8))) -Mode '$Kind' -Root '$rootEsc' -Engine '$pathEsc' -TaskId '$Id'"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    $p = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoLogo','-NoProfile','-NonInteractive','-EncodedCommand',$encoded) -WindowStyle Hidden -PassThru
    $p.Dispose()
}
function Quote-WindowsArg([string]$Value) {
    # Quote every argument using the Windows argv rules; Start-Process joins ArgumentList.
    return ('"' + ($Value -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"')
}
function Start-TrackedProcess([string]$FilePath, [string]$Arguments, [string]$StdoutPath, [string]$StderrPath) {
    # Use .NET directly instead of Start-Process with RedirectStandard*.
    # The original process handle is retained, and both pipes are drained concurrently.
    $run = @{ Process=$null; Started=$false; Handle=$null; OutFile=$null; ErrFile=$null; OutTask=$null; ErrTask=$null }
    try {
        $run.OutFile = [IO.FileStream]::new($StdoutPath,[IO.FileMode]::Create,[IO.FileAccess]::Write,[IO.FileShare]::ReadWrite,1,$true)
        $run.ErrFile = [IO.FileStream]::new($StderrPath,[IO.FileMode]::Create,[IO.FileAccess]::Write,[IO.FileShare]::ReadWrite,1,$true)
        $si = [Diagnostics.ProcessStartInfo]::new()
        $si.FileName = $FilePath
        $si.Arguments = $Arguments
        $si.UseShellExecute = $false
        $si.CreateNoWindow = $true
        $si.RedirectStandardOutput = $true
        $si.RedirectStandardError = $true
        $run.Process = [Diagnostics.Process]::new()
        $run.Process.StartInfo = $si
        $run.Started = $run.Process.Start()
        if (-not $run.Started) { throw 'Unable to start child process.' }
        $run.Handle = $run.Process.Handle
        $run.OutTask = $run.Process.StandardOutput.BaseStream.CopyToAsync($run.OutFile,4096)
        $run.ErrTask = $run.Process.StandardError.BaseStream.CopyToAsync($run.ErrFile,4096)
        return $run
    } catch {
        Close-TrackedProcess $run
        throw
    }
}
function Complete-TrackedProcess($Run) {
    $p = $Run.Process
    while (-not $p.WaitForExit(1000)) {
        if ($Run.OutTask.IsFaulted -or $Run.ErrTask.IsFaulted -or $Run.OutTask.IsCanceled -or $Run.ErrTask.IsCanceled) {
            throw 'Download log redirection failed (check disk space/permissions).'
        }
    }
    $p.WaitForExit()
    # Wait until output pipes have reached EOF before inspecting logs and recording exit status.
    [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($Run.OutTask,$Run.ErrTask))
    $Run.OutFile.Flush()
    $Run.ErrFile.Flush()
    $exitCode = $p.ExitCode
    if ($null -eq $exitCode) { throw 'Child exited but its actual exit code is unavailable.' }
    return [int]$exitCode
}
function Close-TrackedProcess($Run) {
    if (-not $Run) { return }
    # Only terminate our own process if exception cleanup is necessary; never delete partial media.
    try {
        if ($Run.Process -and $Run.Started -and -not $Run.Process.HasExited) {
            $Run.Process.Kill()
            $null = $Run.Process.WaitForExit(2000)
        }
    } catch {}
    try {
        $tasks = @($Run.OutTask,$Run.ErrTask | Where-Object { $null -ne $_ })
        if ($tasks.Count) { $null = [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]$tasks,2000) }
    } catch {}
    if ($Run.OutFile) { try { $Run.OutFile.Dispose() } catch {} }
    if ($Run.ErrFile) { try { $Run.ErrFile.Dispose() } catch {} }
    if ($Run.Process) { try { $Run.Process.Dispose() } catch {} }
}
function Get-ErrorTail([string]$Path) {
    try { return ((Get-Content -LiteralPath $Path -Encoding UTF8 -Tail 100 -ErrorAction Stop) -join "`n") }
    catch { return '' }
}
function Is-TransientFailure([string]$Log) {
    if ($Log -match '(?i)(HTTP Error (400|401|403|404|407|410|451)|DRM|unsupported URL|no video formats|sign in|login required|authentication|certificate verify|permission denied|access is denied|no space left|disk full|not enough space|requested format is not available|ffmpeg not found)') { return $false }
    return ($Log -match '(?i)(timed?\s*out|timeout|temporary failure|name resolution|getaddrinfo|DNS|name or service not known|network (is )?(unreachable|down)|no internet|connection (reset|aborted|refused|closed|lost|failed|broken|error)|remote end closed|incomplete\s*read|unexpected end of (file|data)|broken pipe|WinError (10050|10051|10053|10054|10060|10061|10065|11001|11004)|HTTP Error (408|425|429|5\d\d)|HTTP (408|425|429|5\d\d)|server disconnected|unable to connect|connectionerror|readerror|socket error|temporary unavailable|temporarily unavailable)')
}

# V6.3: record source URL and title in the actual container without re-encoding.
function Get-RecordedSource([string]$Url) {
    try {
        $u = [uri]$Url
        if (-not $u.IsAbsoluteUri -or $u.Scheme -notin @('http','https') -or -not $u.Host) { return '' }
        $b = [UriBuilder]::new($u)
        $b.UserName = ''; $b.Password = ''; $b.Fragment = ''
        # Do not embed signed media queries or common secret/session parameters in shareable files.
        if ($u.AbsolutePath -match '(?i)\.(m3u8?|mpd|mp4|mkv|webm|mov|m4v|ts)$') { $b.Query = '' }
        elseif ($u.Query) {
            $kept = @($u.Query.TrimStart('?').Split('&') | Where-Object {
                $k = [uri]::UnescapeDataString(($_ -split '=',2)[0])
                $k -notmatch '(?i)(?:^|[_-])(token|sig|signature|secret|password|auth|session|key|policy|expires|credential)(?:$|[_-])|^x-amz-|^x-goog-|^(?:access_token|accesstoken|authtoken|sessionid|apikey|jwt)$'
            })
            $b.Query = ($kept -join '&')
        }
        return $b.Uri.AbsoluteUri
    } catch { return '' }
}
function Get-MetadataTitle([string]$Value) {
    if (-not $Value) { return '' }
    $clean = ($Value -replace '[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]',' ' -replace '\s+',' ').Trim()
    # Do not mistake generic placeholders or challenge pages for a film title.
    if ($clean -match '(?i)^(?:NA|N/A|untitled|video|videos|index|home|loading(?:\.{1,3})?|just a moment(?:\.{1,3})?|access denied|forbidden|not found|page not found|attention required.*|checking your browser.*|verify (?:that )?you are human.*|404(?:\s.*)?|403(?:\s.*)?|影片|視頻|视频|首頁|首页|載入中|加载中|請稍候|请稍候|網頁不存在|網頁無法顯示)$') { return '' }
    if ($clean.Length -gt 1000) { return '' }
    return $clean
}
function Invoke-MetadataTool([string]$Exe,[string[]]$ToolArgs,[string]$LogPrefix) {
    $procRun = $null
    try {
        $argLine = @($ToolArgs | ForEach-Object { Quote-WindowsArg ([string]$_) }) -join ' '
        $procRun = Start-TrackedProcess $Exe $argLine ($LogPrefix + '.out') ($LogPrefix + '.err')
        return (Complete-TrackedProcess $procRun)
    } finally { if ($procRun) { Close-TrackedProcess $procRun } }
}
function Test-MediaTags([string]$Probe,[string]$Path,[string]$Title,[string]$Source,[string]$LogPrefix) {
    try {
        $code = Invoke-MetadataTool $Probe @('-v','error','-show_entries','format_tags=title,comment','-of','json',$Path) $LogPrefix
        if ($code -ne 0) { return $false }
        $info = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($LogPrefix + '.out',[Text.Encoding]::UTF8))
        return ([string]$info.format.tags.title -ceq $Title -and [string]$info.format.tags.comment -ceq $Source)
    } catch { return $false }
}
function Add-MediaSourceTags([string]$Ffmpeg,[string]$Ffprobe,[string]$Path,[string]$Title,[string]$Source,[string]$Dir) {
    $temp = ''
    $bak = ''
    try {
        if (-not $Ffmpeg -or -not $Ffprobe -or -not (Test-Path -LiteralPath $Ffmpeg -PathType Leaf) -or -not (Test-Path -LiteralPath $Ffprobe -PathType Leaf)) { throw 'FFmpeg or ffprobe unavailable.' }
        if (Test-MediaTags $Ffprobe $Path $Title $Source (Join-Path $Dir 'metadata-probe-before')) { return $true }
        $parent = [IO.Path]::GetDirectoryName($Path)
        $ext = [IO.Path]::GetExtension($Path)
        $token = [guid]::NewGuid().ToString('N')
        $temp = Join-Path $parent ('.wvmeta-' + $token + $ext)
        $bak = Join-Path $parent ('.wvmeta-' + $token + '.backup')
        # Native MP4 title/comment atoms (no movflags use_metadata_tags), and native tags for other containers.
        # Map every stream, use stream copy, and keep the original file until the new metadata has been read back.
        $ffargs = @('-hide_banner','-nostdin','-loglevel','error','-n','-i',$Path,'-map','0','-map_metadata','0','-map_chapters','0','-c','copy','-metadata',('title=' + $Title),'-metadata',('comment=' + $Source),$temp)
        $code = Invoke-MetadataTool $Ffmpeg $ffargs (Join-Path $Dir 'metadata-write')
        if ($code -ne 0 -or -not (Test-Path -LiteralPath $temp -PathType Leaf) -or (Get-Item -LiteralPath $temp).Length -le 0) { throw 'Metadata stream copy failed.' }
        if (-not (Test-MediaTags $Ffprobe $temp $Title $Source (Join-Path $Dir 'metadata-probe-after'))) { throw 'Container did not retain the requested title and comment.' }
        # Atomic replacement on supporting filesystems. Never delete the original before verification.
        [IO.File]::Replace($temp,$Path,$bak)
        Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue
        return $true
    } catch {
        try { Add-Content -LiteralPath (Join-Path $Dir 'metadata-errors.log') -Encoding UTF8 -Value (([datetime]::Now.ToString('s')) + ' ' + $_.Exception.Message) } catch {}
        # If the OS left a backup during a failed replacement, keep or restore it. Do not discard it.
        if ($bak -and [IO.File]::Exists($bak) -and -not [IO.File]::Exists($Path)) {
            try { [IO.File]::Move($bak,$Path) } catch {}
        }
        return $false
    } finally {
        if ($temp -and [IO.File]::Exists($temp)) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
}
function Write-SourceFallback([string]$Path,[string]$Title,[string]$Source) {
    # If a container does not accept tags (or the tools are missing), keep the original and use a small text note.
    $note = $Path + '.來源.txt'
    $stream = $null
    try {
        $noteText = "影片標題：$Title`r`n來源網站：$Source`r`n"
        if ([IO.File]::Exists($note)) { return ([IO.File]::ReadAllText($note,[Text.Encoding]::UTF8) -ceq $noteText) }
        $stream = [IO.File]::Open($note,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::Read)
        $bytes = [Text.Encoding]::UTF8.GetBytes($noteText)
        $stream.Write($bytes,0,$bytes.Length)
        return $true
    } catch { return $false }
    finally { if ($stream) { $stream.Dispose() } }
}
function Update-JobMediaMetadata($Job,[string]$Dir,[int]$Attempt,[int]$DownloadCode) {
    if ([int]$Job.MetadataVersion -ne 1) { return }
    $result = @{Tagged=0; NonMp4=0; Fallback=0; Errors=0; Recorded=0; UpdatedUtc=[datetime]::UtcNow.ToString('o')}
    $manifest = Join-Path $Dir 'finished-files.jsonl'
    try {
        $records = [System.Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
        $rootPath = [IO.Path]::GetFullPath([string]$Job.OutDir).TrimEnd([char[]]@('\','/'))
        if (Test-Path -LiteralPath $manifest -PathType Leaf) {
            foreach ($line in Get-Content -LiteralPath $manifest -Encoding UTF8) {
                if (-not $line) { continue }
                try {
                    $r = ConvertFrom-Json -InputObject $line -ErrorAction Stop
                    if (-not $r.path -or ([string]$r.path) -eq 'NA') { continue }
                    $full = [IO.Path]::GetFullPath([string]$r.path)
                    if (-not [IO.Path]::IsPathRooted([string]$r.path)) { $full = [IO.Path]::GetFullPath((Join-Path $rootPath ([string]$r.path))) }
                    if ([IO.Path]::GetDirectoryName($full).TrimEnd([char[]]@('\','/')) -ine $rootPath) { continue }
                    if ([IO.Path]::GetFileName($full) -notmatch ('\[' + [regex]::Escape([string]$Job.Id) + '\]\.(mp4|mkv|webm|mov|m4v|avi|ts|flv|mpg|mpeg|3gp|ogv|wmv)$')) { continue }
                    $records[$full] = $r
                } catch {}
            }
        }
        $result.Recorded = $records.Count
        if ($records.Count -gt 0) { Save-State $Dir 'Running' $Attempt 'Writing source metadata.' }
        $ffmpeg = [string]$Job.Ffmpeg; $ffprobe = [string]$Job.Ffprobe
        if (-not $ffmpeg -or -not $ffprobe -or -not (Test-Path -LiteralPath $ffmpeg -PathType Leaf) -or -not (Test-Path -LiteralPath $ffprobe -PathType Leaf)) {
            $local = Join-Path $env:LOCALAPPDATA 'WebVideoDownloader\ffmpeg'
            $localWrite = Join-Path $local 'ffmpeg.exe'; $localRead = Join-Path $local 'ffprobe.exe'
            if ((Test-Path -LiteralPath $localWrite -PathType Leaf) -and (Test-Path -LiteralPath $localRead -PathType Leaf)) {
                $ffmpeg = $localWrite; $ffprobe = $localRead
            } else {
                $ffmpeg = [string](Get-Command ffmpeg.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
                $ffprobe = [string](Get-Command ffprobe.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
            }
        }
        foreach ($entry in $records.GetEnumerator()) {
            $path = $entry.Key
            try {
                if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { $result.Errors++; continue }
                $file = Get-Item -LiteralPath $path
                if ($file.Length -le 0 -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $result.Errors++; continue }
                $record = $entry.Value
                $title = Get-MetadataTitle ([string]$Job.PageTitle)
                if (-not $title) { $title = Get-MetadataTitle ([string]$record.title) }
                if (-not $title) { $title = [IO.Path]::GetFileNameWithoutExtension($path) }
                $source = Get-RecordedSource ([string]$Job.SourcePage)
                if ($Job.Playlist) {
                    $specific = Get-RecordedSource ([string]$record.page)
                    if ($specific) { $source = $specific }
                }
                if (-not $source) { $source = Get-RecordedSource ([string]$record.page) }
                if (-not $source) { $result.Errors++; continue }
                if (Add-MediaSourceTags $ffmpeg $ffprobe $path $title $source $Dir) {
                    $result.Tagged++
                    if ([IO.Path]::GetExtension($path) -ine '.mp4') {
                        $result.NonMp4++
                        $null = Write-SourceFallback $path $title $source
                    }
                }
                else {
                    if (Write-SourceFallback $path $title $source) { $result.Fallback++ }
                    else { $result.Errors++ }
                }
            } catch {
                $result.Errors++
                try { Add-Content -LiteralPath (Join-Path $Dir 'metadata-errors.log') -Encoding UTF8 -Value $_.Exception.Message } catch {}
            }
        }
        if ($DownloadCode -eq 0 -and $records.Count -eq 0) { $result.Errors++ }
    } catch { $result.Errors++ }
    finally {
        try { Write-JsonFile (Join-Path $Dir 'metadata-result.json') $result } catch {}
    }
}

function Run-Worker {
    if ($TaskId -notmatch '^[a-f0-9]{16}$') { return }
    $dir = Join-Path $Root ('job-' + $TaskId)
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return }
    $lock = $null
    for ($i = 0; $i -lt 30 -and -not $lock; $i++) {
        $lock = Try-Lock (Join-Path $dir 'worker.lock')
        if (-not $lock) { Start-Sleep -Milliseconds 200 }
    }
    if (-not $lock) { return }
    $run = $null
    $child = $null
    $attempt = 0
    try {
        $job = Read-JsonFile (Join-Path $dir 'task.json')
        $status = Read-JsonFile (Join-Path $dir 'state.json')
        if (-not $job -or $job.Id -ne $TaskId -or (Is-ChildAlive $status)) { return }
        if ($status -and $status.Phase -in @('Completed','Failed')) { return }
        $attempt = 1 + [int]$status.Attempt
        Save-State $dir 'Running' $attempt 'Starting yt-dlp.'
        if (-not (Test-Path -LiteralPath ([string]$job.Yt) -PathType Leaf)) { throw 'yt-dlp executable not found. Reopen the downloader.' }
        $null = New-Item -ItemType Directory -Path ([string]$job.OutDir) -Force
        $stdout = Join-Path $dir 'stdout.log'
        $stderr = Join-Path $dir 'stderr.log'
        $arguments = @($job.Args | ForEach-Object { Quote-WindowsArg ([string]$_) }) -join ' '
        # The tracked .NET process keeps its handle and redirects both streams safely.
        $run = Start-TrackedProcess ([string]$job.Yt) $arguments $stdout $stderr
        $child = $run.Process
        if (-not $child.HasExited) {
            try {
                $childStart = $child.StartTime.ToUniversalTime().ToString('o')
                Save-State $dir 'Running' $attempt 'Downloading or processing.' $child.Id $childStart
            } catch { if (-not $child.HasExited) { throw } }
        }
        $rc = Complete-TrackedProcess $run
        Close-TrackedProcess $run
        $run = $null
        $child = $null
        # A download can succeed even if metadata writing fails. Keep the media and record the result separately.
        try { Update-JobMediaMetadata $job $dir $attempt $rc } catch {}
        if ($rc -eq 0) {
            Save-State $dir 'Completed' $attempt 'yt-dlp finished successfully (including existing completed file).' 0 '' '' $rc
        } else {
            $diagnostic = (Get-ErrorTail $stderr) + "`n" + (Get-ErrorTail $stdout)
            if (Is-TransientFailure $diagnostic) {
                $delay = [int][Math]::Min(300, 15 * [Math]::Pow(2,[Math]::Min(5,$attempt-1)))
                Save-State $dir 'RetryWait' $attempt 'Temporary network/server error; retry scheduled.' 0 '' ([datetime]::UtcNow.AddSeconds($delay).ToString('o')) $rc
            } else {
                Save-State $dir 'Failed' $attempt 'No confirmed transient error; inspect log or retry manually.' 0 '' '' $rc
            }
        }
    } catch {
        $errorMessage = $_.Exception.Message
        # Do not leave a pipe-blocked or duplicate child. Keep existing .part / .ytdl files.
        if ($run) { Close-TrackedProcess $run; $run = $null; $child = $null }
        try { Save-State $dir 'Failed' $attempt ('Worker failure: ' + $errorMessage) 0 '' '' -1 } catch {}
    } finally {
        if ($run) { Close-TrackedProcess $run }
        $lock.Dispose()
    }
}
function Run-Scheduler {
    $lock = Try-Lock (Join-Path $Root 'scheduler.lock')
    if (-not $lock) { return }
    $idleSince = $null
    try {
        while ($true) {
            $config = Get-QueueConfig
            $active = 0
            $runnable = @()
            $unfinished = 0
            foreach ($entry in @(Get-QueueJobs | Sort-Object { $_.Job.CreatedUtc })) {
                $st = $entry.State
                $phase = if ($st) { [string]$st.Phase } else { 'Pending' }
                $probe = Try-Lock (Join-Path $entry.Dir 'worker.lock')
                if (-not $probe) { $active++; $unfinished++; continue }
                $probe.Dispose()
                if (Is-ChildAlive $st) { $active++; $unfinished++; continue }
                if ($phase -in @('Completed','Failed')) { continue }
                $unfinished++
                if ($phase -eq 'Launching') {
                    try {
                        if (([datetime]::UtcNow - [datetimeoffset]::Parse([string]$st.UpdatedUtc).UtcDateTime).TotalSeconds -lt 25) { $active++; continue }
                    } catch {}
                }
                if ($phase -eq 'RetryWait') {
                    try { if ([datetimeoffset]::Parse([string]$st.NextUtc).UtcDateTime -gt [datetime]::UtcNow) { continue } } catch {}
                }
                # Pending, due retries, stale launching or interrupted running jobs.
                $runnable += $entry
            }
            if (-not $config.Paused) {
                foreach ($entry in $runnable) {
                    if ($active -ge $config.Limit) { break }
                    $gate = Try-Lock (Join-Path $entry.Dir 'worker.lock')
                    if (-not $gate) { continue }
                    try {
                        $latest = Read-JsonFile (Join-Path $entry.Dir 'state.json')
                        if ($latest -and $latest.Phase -in @('Completed','Failed')) { continue }
                        if (Is-ChildAlive $latest) { continue }
                        Save-State $entry.Dir 'Launching' ([int]$latest.Attempt) 'Waiting for background worker.'
                        try { Open-EngineProcess 'Worker' ([string]$entry.Job.Id); $active++ }
                        catch { Save-State $entry.Dir 'RetryWait' ([int]$latest.Attempt) 'Worker launch failed; retrying.' 0 '' ([datetime]::UtcNow.AddSeconds(30).ToString('o')) }
                    } finally { $gate.Dispose() }
                }
            }
            if ($unfinished -eq 0 -and $active -eq 0) {
                if (-not $idleSince) { $idleSince = [datetime]::UtcNow }
                elseif (([datetime]::UtcNow - $idleSince).TotalSeconds -ge 90) {
                    $stillPending = @((Get-QueueJobs) | Where-Object { -not $_.State -or $_.State.Phase -notin @('Completed','Failed') }).Count
                    if ($stillPending -eq 0) { break }; $idleSince = $null
                }
            } else { $idleSince = $null }
            Start-Sleep -Seconds 2
        }
    } catch {
        try { Add-Content -LiteralPath (Join-Path $Root 'scheduler.log') -Encoding UTF8 -Value (([datetime]::Now.ToString('s')) + ' ' + $_.Exception.Message) } catch {}
    } finally { $lock.Dispose() }
}
if ($Mode -eq 'Worker') { Run-Worker }
elseif ($Mode -eq 'Scheduler') { Run-Scheduler }
'@
    . ([scriptblock]::Create($queueSource)) -Mode 'UI' -Root $queueRoot -Engine $queueEngine
    function Initialize-Queue {
        # Engine source is embedded in the CMD; no extra installation or execution policy change.
        $null = New-Item -ItemType Directory -Path $queueRoot -Force
        $encoding = [Text.UTF8Encoding]::new($false)
        if (-not (Test-Path -LiteralPath $queueEngine -PathType Leaf) -or [IO.File]::ReadAllText($queueEngine,[Text.Encoding]::UTF8) -ne $queueSource) {
            $tmp = $queueEngine + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
            try {
                [IO.File]::WriteAllText($tmp,$queueSource,$encoding)
                if ([IO.File]::Exists($queueEngine)) {
                    $bak = $tmp + '.bak'
                    [IO.File]::Replace($tmp,$queueEngine,$bak)
                    Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue
                } else { [IO.File]::Move($tmp,$queueEngine) }
            } finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        }
    }
    function Start-Queue {
        # A single scheduler holds a file lock; redundant launches safely exit.
        try { Open-EngineProcess 'Scheduler' }
        catch { Write-Warning ('背景排程啟動失敗：' + $_.Exception.Message + '。工作已保存，重新開啟程式即可再試。') }
    }
    function Get-DisplayState($Status) {
        $name = if ($Status) { [string]$Status.Phase } else { 'Pending' }
        switch ($name) {
            'Pending' { return '排隊中' }
            'Launching' { return '準備下載' }
            'Running' { return '下載／合併中' }
            'RetryWait' { return '等候自動重試' }
            'Completed' { return '已完成' }
            'Failed' { return '失敗（可重新排隊）' }
            default { return $name }
        }
    }
    function Get-SafeJobLabel($Job) {
        try {
            $value = if ($Job.Referer) { [string]$Job.Referer } else { [string]$Job.Url }
            $u = [uri]$value
            $label = $u.Host + $u.AbsolutePath
            if ($label.Length -gt 85) { $label = $label.Substring(0,82) + '...' }
            return $label
        } catch { return [string]$Job.Id }
    }
    function Hide-PrivateUrls([string]$Value) {
        return ($Value -replace '(?i)https?://[^\s<>''"]+', '[網址已遮蔽]')
    }
    function Show-LegacyOutputCandidates($Entry) {
        # Legacy V6.0/V6.1 might record Failed/0 when the exit code was null.
        # A final-format file is only a candidate, not proof of complete/valid media.
        try {
            $suffix = '\[' + [regex]::Escape([string]$Entry.Job.Id) + '\]\.(mp4|mkv|webm|mov|m4v|avi|ts|flv|mpg|mpeg|3gp)$'
            $files = @(Get-ChildItem -LiteralPath ([string]$Entry.Job.OutDir) -File -ErrorAction Stop | Where-Object { $_.Name -match $suffix -and $_.Length -gt 0 } | Select-Object -First 3)
            if ($files.Count) {
                Write-Host '    已找到可能的成品（請先試播確認，不必急著重抓）：' -ForegroundColor Cyan
                foreach ($f in $files) { Write-Host ("      {0} ({1:N2} MiB)" -f $f.Name,($f.Length/1MB)) }
            } else { Write-Host '    尚未找到符合該網址識別碼的成品；可能仍須合併或續傳。' -ForegroundColor Yellow }
        } catch {}
    }
    function Test-DownloadProcess {
        # No network or actual media downloads. Test the exact same execution/logging path as the worker.
        $dir = Join-Path $queueRoot ('test-' + [guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $dir
        $success = $true
        try {
            foreach ($expected in @(0,7)) {
                $run = $null
                $stdout = Join-Path $dir ('stdout-' + $expected + '.log')
                $stderr = Join-Path $dir ('stderr-' + $expected + '.log')
                try {
                    $program = "[Console]::Out.WriteLine('STDOUT_OK'); [Console]::Error.WriteLine('STDERR_OK'); exit $expected"
                    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($program))
                    $argString = @(@('-NoLogo','-NoProfile','-NonInteractive','-EncodedCommand',$encoded) | ForEach-Object { Quote-WindowsArg $_ }) -join ' '
                    $run = Start-TrackedProcess (Join-Path $PSHOME 'powershell.exe') $argString $stdout $stderr
                    $actual = Complete-TrackedProcess $run
                    Close-TrackedProcess $run
                    $run = $null
                    $outOK = [IO.File]::ReadAllText($stdout) -match 'STDOUT_OK'
                    $errOK = [IO.File]::ReadAllText($stderr) -match 'STDERR_OK'
                    if ($actual -eq $expected -and $outOK -and $errOK) {
                        Write-Host ("通過：預期結束代碼 {0}，實際 {1}；stdout/stderr 均正常。" -f $expected,$actual) -ForegroundColor Green
                    } else {
                        $success=$false
                        Write-Warning ("未通過：預期 {0}；實際 {1}；stdout={2}；stderr={3}" -f $expected,$actual,$outOK,$errOK)
                    }
                } catch { $success=$false; Write-Warning ('背景程序測試錯誤：' + $_.Exception.Message) }
                finally { if ($run) { Close-TrackedProcess $run } }
            }
            if ($success) { Write-Host 'X 測試通過：程序回傳碼與下載紀錄管道可正常使用。' -ForegroundColor Green }
            else { Write-Warning 'X 測試未通過，請保留上方紀錄。' }
        } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }
    function Show-Queue {
        $conf = Get-QueueConfig
        $rows = @(Get-QueueJobs | Sort-Object { $_.Job.CreatedUtc } -Descending)
        Write-Host ''
        Write-Host ("===== 下載佇列　同時 {0} 部；排程 {1} =====" -f $conf.Limit, $(if ($conf.Paused) {'暫停'} else {'啟用'})) -ForegroundColor Cyan
        if ($rows.Count -eq 0) { Write-Host '目前沒有下載工作。'; return }
        foreach ($entry in $rows) {
            $st = $entry.State
            $phase = Get-DisplayState $st
            $attempt = if ($st) { [int]$st.Attempt } else { 0 }
            Write-Host ("[{0}] {1}（第 {2} 次） {3}" -f $entry.Job.Id,$phase,$attempt,(Get-SafeJobLabel $entry.Job))
            if ($entry.Job.PageTitle) { Write-Host ('    影片標題：' + [string]$entry.Job.PageTitle) -ForegroundColor DarkGray }
            if ($st -and $st.Phase -eq 'Running' -and $st.Message -eq 'Writing source metadata.') {
                Write-Host '    正在寫入影片標題及來源網址（不重新壓縮）…' -ForegroundColor Cyan
            }
            if ([int]$entry.Job.MetadataVersion -eq 1 -and $st -and $st.Phase -in @('Completed','Failed','RetryWait')) {
                $mr = Read-JsonFile (Join-Path $entry.Dir 'metadata-result.json')
                if ($mr) {
                    Write-Host ('    來源資訊：已寫入 {0} 部；以文字檔備援 {1} 部；未完成 {2} 部。' -f $mr.Tagged,$mr.Fallback,$mr.Errors) -ForegroundColor $(if ($mr.Fallback -or $mr.Errors) {'Yellow'} else {'Green'})
                    if ($mr.NonMp4) { Write-Host ('    其中 {0} 部非 MP4；Windows 詳細資料可能不顯示註解，另嘗試保存來源文字檔。' -f $mr.NonMp4) -ForegroundColor Yellow }
                } elseif ($st.Phase -eq 'Completed') {
                    Write-Host '    來源資訊尚未確認寫入（可能由舊版工作程序完成）。' -ForegroundColor Yellow
                }
            }
            if ($st -and $st.Phase -eq 'RetryWait' -and $st.NextUtc) {
                try { Write-Host ('    下次重試：' + [datetimeoffset]::Parse([string]$st.NextUtc).LocalDateTime.ToString('MM/dd HH:mm:ss')) -ForegroundColor Yellow } catch {}
            }
            if ($st -and $st.Phase -in @('Running','RetryWait','Failed','Completed')) {
                try {
                    $progress = @(Get-Content -LiteralPath (Join-Path $entry.Dir 'stdout.log') -Encoding UTF8 -Tail 35 -ErrorAction Stop | Where-Object { $_ -match '^\[download\]\s+\d+(?:\.\d+)?%\s' } | Select-Object -Last 1)
                    if ($progress.Count) { Write-Host ('    ' + $progress[0]) -ForegroundColor DarkGray }
                } catch {}
                if ($st.Phase -eq 'Failed') {
                    if ($null -eq $st.ExitCode -or [int]$st.ExitCode -eq -1) {
                        Write-Host '    結束代碼：未取得（程序或紀錄處理異常）' -ForegroundColor Yellow
                    } elseif ([int]$st.ExitCode -eq 0) {
                        Write-Host '    舊版狀態：失敗但代碼 0，可能是回傳碼遺失造成誤判。' -ForegroundColor Yellow
                        Show-LegacyOutputCandidates $entry
                    } else { Write-Host ("    實際結束代碼：{0}" -f $st.ExitCode) -ForegroundColor Yellow }
                    if ($st.Message) { Write-Host ('    工作狀態：' + (Hide-PrivateUrls ([string]$st.Message))) -ForegroundColor Yellow }
                    try {
                        $errors = @(Get-Content -LiteralPath (Join-Path $entry.Dir 'stderr.log') -Encoding UTF8 -Tail 30 -ErrorAction Stop | Where-Object { $_ -match '(?i)(ERROR:|Exception|failed|fatal)' } | Select-Object -Last 2)
                        foreach ($line in $errors) { Write-Host ('    ' + (Hide-PrivateUrls ([string]$line))) -ForegroundColor Yellow }
                    } catch {}
                }
            }
        }
        Write-Host '（輸入 J 可重新整理；R 可重排失敗的工作；L 可查看本機紀錄。）'
    }
    function Set-QueueLimit {
        $conf = Get-QueueConfig
        $entry = Read-Clean ("同時下載數量 1～4（目前 {0}；1 為依序下載；Enter 取消）" -f $conf.Limit)
        if (-not $entry) { return }
        $limit = 0
        if (-not [int]::TryParse($entry,[ref]$limit) -or $limit -lt 1 -or $limit -gt 4) { Write-Warning '請輸入 1～4。'; return }
        Write-JsonFile (Join-Path $queueRoot 'config.json') @{Limit=$limit; Paused=$conf.Paused}
        Write-Host ("已設定最多同時 {0} 部；不會中斷目前正在下載的影片。" -f $limit) -ForegroundColor Green
        Start-Queue
    }
    function Toggle-QueuePause {
        $conf = Get-QueueConfig
        $paused = -not $conf.Paused
        Write-JsonFile (Join-Path $queueRoot 'config.json') @{Limit=$conf.Limit; Paused=$paused}
        if ($paused) { Write-Host '已暫停啟動新工作（進行中的工作仍會繼續）。' -ForegroundColor Yellow }
        else { Write-Host '已恢復排程，未完成的工作會繼續。' -ForegroundColor Green; Start-Queue }
    }
    function Retry-QueueJob {
        $eligible = @(Get-QueueJobs | Where-Object { $_.State -and $_.State.Phase -in @('Failed','RetryWait','Completed') } | Sort-Object { $_.Job.CreatedUtc } -Descending)
        if (-not $eligible.Count) { Write-Host '目前沒有可重新排隊的工作。'; return }
        for ($i=0; $i -lt $eligible.Count; $i++) {
            Write-Host ("{0}. {1} {2} {3}" -f ($i+1),$eligible[$i].Job.Id,(Get-DisplayState $eligible[$i].State),(Get-SafeJobLabel $eligible[$i].Job))
        }
        $choice = Read-Clean '選擇工作編號（保留既有檔案/續傳資料；Enter 取消）'
        if (-not $choice) { return }
        $n=0
        if (-not [int]::TryParse($choice,[ref]$n) -or $n -lt 1 -or $n -gt $eligible.Count) { Write-Warning '無效編號。'; return }
        $item = $eligible[$n-1]
        $gate = Try-Lock (Join-Path $item.Dir 'worker.lock')
        if (-not $gate) { Write-Warning '工作正在執行，無須重複啟動。'; return }
        try {
            $now = Read-JsonFile (Join-Path $item.Dir 'state.json')
            if ((Is-ChildAlive $now) -or -not $now -or $now.Phase -notin @('Failed','RetryWait','Completed')) { Write-Warning '工作已開始或已重新排隊。'; return }
            Save-State $item.Dir 'Pending' ([int]$now.Attempt) 'Manually requeued; keep partial files.'
        } finally { $gate.Dispose() }
        Write-Host '已重新排隊，會沿用相同檔名與未完成資料。' -ForegroundColor Green
        Start-Queue
    }

    function Select-PageTitle($Info) {
        if (-not $Info) { return '' }
        $site = Get-MetadataTitle ([string]$Info.site)
        # Structured video data is strongest when there is exactly one video name; then social/page headings.
        foreach ($raw in @($Info.video,$Info.og,$Info.heading,$Info.twitter,$Info.title)) {
            $name = Get-MetadataTitle ([string]$raw)
            if (-not $name) { continue }
            if ($site) {
                if ($name -ieq $site) { continue }
                $name = ($name -replace ('(?i)\s*(?:\||｜|[-–—]|·|::|：)\s*' + [regex]::Escape($site) + '\s*$'),'').Trim()
                $name = ($name -replace ('(?i)^\s*' + [regex]::Escape($site) + '\s*(?:\||｜|[-–—]|·|::|：)\s*'),'').Trim()
            }
            $name = Get-MetadataTitle $name
            if ($name) { return $name }
        }
        return ''
    }
    function Get-FileTitle([string]$Title) {
        # The title is a literal filename prefix, never an executable or a path.
        $value = ($Title -replace '[<>:"/\\|?*\x00-\x1f\x7f]','_' -replace '\s+',' ').Trim([char[]]@(' ','.'))
        if (-not $value) { return '' }
        $sb = [Text.StringBuilder]::new()
        $length = 0
        $elements = [Globalization.StringInfo]::GetTextElementEnumerator($value)
        while ($elements.MoveNext()) {
            $part = $elements.GetTextElement()
            $bytes = [Text.Encoding]::UTF8.GetByteCount($part)
            if ($length + $bytes -gt 150) { break }
            $null = $sb.Append($part)
            $length += $bytes
        }
        return $sb.ToString().Trim([char[]]@(' ','.'))
    }
    function Get-HtmlPageTitle([string]$Url) {
        # Fallback for manual mode or a closed browser. Bounded HTML-only request, no stored browser cookies.
        if (-not (Test-WebUrl $Url) -or ([uri]$Url).AbsolutePath -match '(?i)\.(mp4|m3u8?|mpd|mkv|webm|mov|ts|m4v)$') { return '' }
        $response = $null; $stream = $null; $mem = $null
        try {
            $req = [Net.HttpWebRequest]::Create([uri]$Url)
            $req.Timeout = 8000; $req.ReadWriteTimeout = 3000; $req.MaximumAutomaticRedirections = 4
            $req.UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36'
            $req.AutomaticDecompression = [Net.DecompressionMethods]::GZip -bor [Net.DecompressionMethods]::Deflate
            $response = $req.GetResponse()
            if ([string]$response.ContentType -notmatch '(?i)text/html|application/xhtml\+xml') { return '' }
            $stream = $response.GetResponseStream()
            $mem = [IO.MemoryStream]::new()
            $buffer = [byte[]]::new(8192)
            $timer = [Diagnostics.Stopwatch]::StartNew()
            while ($mem.Length -lt 1048576 -and $timer.Elapsed.TotalSeconds -lt 8) {
                $n = $stream.Read($buffer,0,[int][Math]::Min($buffer.Length,1048576-$mem.Length))
                if ($n -le 0) { break }; $mem.Write($buffer,0,$n)
            }
            $bytes = $mem.ToArray()
            $enc = [Text.Encoding]::UTF8
            # Honor an explicit server or HTML charset (e.g. Shift_JIS).
            $charset = ''
            if ([string]$response.ContentType -match '(?i)charset\s*=\s*["'']?([\w.-]+)') { $charset = $Matches[1] }
            if (-not $charset) {
                $ascii = [Text.Encoding]::ASCII.GetString($bytes)
                if ($ascii -match '(?i)<meta\b[^>]*charset\s*=\s*["'']?([\w.-]+)') { $charset = $Matches[1] }
            }
            if ($charset) { try { $enc = [Text.Encoding]::GetEncoding($charset) } catch {} }
            $html = $enc.GetString($bytes)
            $info = @{og='';site='';heading='';twitter='';title='';video=''}
            foreach ($m in [regex]::Matches($html,'(?is)<meta\b(?:[^>"'']|"[^"]*"|''[^'']*'')*>')) {
                $attrs = @{}
                foreach ($a in [regex]::Matches($m.Value,'(?is)([\w:-]+)\s*=\s*(?:"([^"]*)"|''([^'']*)''|([^\s>]+))')) {
                    $v = if ($a.Groups[2].Success) { $a.Groups[2].Value } elseif ($a.Groups[3].Success) { $a.Groups[3].Value } else { $a.Groups[4].Value }
                    $attrs[$a.Groups[1].Value.ToLowerInvariant()] = [Net.WebUtility]::HtmlDecode($v)
                }
                $key = if ($attrs.property) { [string]$attrs.property } else { [string]$attrs.name }
                switch ($key.ToLowerInvariant()) {
                    'og:title' { if (-not $info.og) { $info.og = $attrs.content } }
                    'og:site_name' { if (-not $info.site) { $info.site = $attrs.content } }
                    'twitter:title' { if (-not $info.twitter) { $info.twitter = $attrs.content } }
                }
            }
            if ($html -match '(?is)<title\b[^>]*>(.*?)</title>') { $info.title = [Net.WebUtility]::HtmlDecode(($Matches[1] -replace '<[^>]+>',' ')) }
            if ($html -match '(?is)<h1\b[^>]*>(.*?)</h1>') { $info.heading = [Net.WebUtility]::HtmlDecode(($Matches[1] -replace '<[^>]+>',' ')) }
            return (Select-PageTitle $info)
        } catch { return '' }
        finally {
            if ($stream) { $stream.Dispose() }
            if ($mem) { $mem.Dispose() }
            if ($response) { $response.Dispose() }
        }
    }

    function Invoke-Video([string]$Url, [string]$Referer, [bool]$Playlist, [string]$PageTitle = '') {
        $urlKey = Get-UrlKey $Url
        $PageTitle = Get-MetadataTitle $PageTitle
        $namePrefix = '%(title).150B'
        if ($PageTitle -and -not $Playlist) {
            $literal = Get-FileTitle $PageTitle
            if ($literal) { $namePrefix = $literal.Replace('%','%%') }
            else { $PageTitle = '' }
        }
        $outputTemplate = $namePrefix + ' [%(id)s] [' + $urlKey + '].%(ext)s'
        $sourcePage = if ($Referer) { $Referer } else { $Url }
        $metadataFfmpeg = ''; $metadataFfprobe = ''
        if ($ffLocation -eq 'PATH') {
            $metadataFfmpeg = [string](Get-Command ffmpeg.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
            $metadataFfprobe = [string](Get-Command ffprobe.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
        } elseif ($ffLocation) {
            $metadataFfmpeg = Join-Path $ffLocation 'ffmpeg.exe'
            $metadataFfprobe = Join-Path $ffLocation 'ffprobe.exe'
        }
        $playlistFlag = if ($Playlist) { '--yes-playlist' } else { '--no-playlist' }
        # Preserve V5.3 format and naming; don't skip missing fragments or erase partial downloads.
        $opts = @('--ignore-config', $playlistFlag, '--windows-filenames', '--no-overwrites', '--continue', '--retries', '5', '--fragment-retries', '8', '--retry-sleep', 'http:5', '--retry-sleep', 'fragment:5', '--socket-timeout', '25', '--abort-on-unavailable-fragments', '--newline', '--progress-delta', '2', '--no-mtime', '--paths', $outDir, '--output', $outputTemplate)
        if ($ffLocation) {
            if ($ffLocation -ne 'PATH') { $opts += @('--ffmpeg-location', $ffLocation) }
            $opts += @('--format', 'bv*+ba/b', '--merge-output-format', 'mp4/mkv')
        } else { $opts += @('--format', 'b') }
        if ($Referer) { $opts += @('--referer', $Referer) }
        $dir = Join-Path $queueRoot ('job-' + $urlKey)
        $null = New-Item -ItemType Directory -Path $dir -Force
        $manifest = (Join-Path $dir 'finished-files.jsonl').Replace('%','%%')
        # JSON conversion avoids ambiguities with Chinese text, quotes, or newlines; one record per actual final file.
        $opts += @('--no-simulate','--no-quiet','--progress','--print-to-file','after_move:{"path":%(filepath)j,"title":%(title)j,"page":%(webpage_url)j}',$manifest)
        $opts += @('--', $Url)
        $gate = Try-Lock (Join-Path $dir 'worker.lock')
        if (-not $gate) {
            Write-Host ('同一網址已在下載中：' + $urlKey) -ForegroundColor Yellow
            return 0
        }
        try {
            $jobPath = Join-Path $dir 'task.json'
            $existing = Read-JsonFile $jobPath
            if ($existing) {
                if ([string]$existing.Url -cne $Url) { throw '網址識別碼衝突，未加入工作。' }
                $st = Read-JsonFile (Join-Path $dir 'state.json')
                Write-Host ('此網址已存在於佇列：' + $urlKey + '；' + (Get-DisplayState $st)) -ForegroundColor Yellow
                if ($st -and $st.Phase -in @('Failed','Completed')) { Write-Host '若需重新執行，請使用 R。' }
            } else {
                Write-JsonFile $jobPath @{
                    Id=$urlKey; Url=$Url; Referer=$Referer; Playlist=$Playlist; CreatedUtc=[datetime]::UtcNow.ToString('o');
                    Yt=[string]$yt; OutDir=$outDir; Args=@($opts)
                    MetadataVersion=1; SourcePage=$sourcePage; PageTitle=$PageTitle
                    Ffmpeg=$metadataFfmpeg; Ffprobe=$metadataFfprobe
                }
                Save-State $dir 'Pending' 0 'Queued for download.'
                if ($PageTitle) { Write-Host ('採用網頁標題：' + $PageTitle) -ForegroundColor Cyan }
                else { Write-Host '檔名將使用下載工具取得的影片標題；若查不到，會保留原有辨識名稱。' -ForegroundColor DarkGray }
                Write-Host ('已加入背景下載佇列：' + $urlKey + '，可以繼續加入其他影片。') -ForegroundColor Green
            }
        } catch {
            Write-Warning ('無法保存下載工作：' + $_.Exception.Message)
            return 1
        } finally { $gate.Dispose() }
        Start-Queue
        return 0
    }
    function Test-OrdinaryPage([string]$Url,[bool]$Playlist) {
        $script:ordinaryGeneric = $false
        # Short metadata probe only. Actual downloads always run in the background.
        if (([uri]$Url).AbsolutePath -match '\.(m3u8?|mpd|mp4|webm|mov|m4v)$') { return $true }
        Write-Host '正在快速檢查網頁是否支援一般下載（不下載影片）...' -ForegroundColor Cyan
        $listFlag = if ($Playlist) { '--yes-playlist' } else { '--no-playlist' }
        $probeArgs = @('--ignore-config', $listFlag, '--simulate', '--playlist-end','1','--socket-timeout','8','--retries','0','--extractor-retries','0','--no-warnings','--',$Url)
        $prev = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Continue'
            $output = @(& $yt @probeArgs 2>&1)
            $code = $LASTEXITCODE
        } finally { $ErrorActionPreference = $prev }
        $message = ($output | ForEach-Object { [string]$_ }) -join "`n"
        $script:ordinaryGeneric = ($message -match '(?im)^\[generic\]')
        if ($code -eq 0) { return $true }
        if ($message -match '(?i)(Unsupported URL|No suitable extractor|Unable to extract|No video formats|No video could be found|No video found|not supported)') {
            return $false
        }
        # A transient failure during probing must not prevent saving the requested task.
        Write-Host '暫時無法確認一般下載是否支援；先保存工作，讓背景下載程序處理。' -ForegroundColor Yellow
        return $true
    }

    # V5.3 browser logic follows.

    # Only this independent Edge profile may be used by D. The everyday user profile is never read or changed.
    $dEdgeProfile = Join-Path $toolDir 'D-Edge-uBlockLite'
    $dExtensionId = 'cimighlppcgcoapaliogpjjdehbnofhn'
    $dExtensionStore = 'https://microsoftedge.microsoft.com/addons/detail/ublock-origin-lite/cimighlppcgcoapaliogpjjdehbnofhn'
    $dExtensionDetails = 'edge://extensions/?id=' + $dExtensionId

    function Find-Browser {
        $folders = @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:LOCALAPPDATA) | Where-Object { $_ }
        foreach ($folder in $folders) {
            $candidate = Join-Path $folder 'Microsoft\Edge\Application\msedge.exe'
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
        }
        $app = Get-Command msedge.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($app) { return $app.Source }
        return $null
    }
    function Test-DProfileBusy([string]$Profile) {
        # Read process command lines only to find this exact, dedicated Edge data directory.
        # No normal browser process is closed or modified.
        try {
            foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name='msedge.exe'" -ErrorAction Stop)) {
                if ($p.CommandLine -and $p.CommandLine.IndexOf($Profile,[StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
            }
        } catch {}
        return $false
    }
    function Wait-DProfileClosed([string]$Profile,[int]$Seconds=12) {
        $watch = [Diagnostics.Stopwatch]::StartNew()
        while ($watch.Elapsed.TotalSeconds -lt $Seconds) {
            if (-not (Test-DProfileBusy $Profile)) {
                Start-Sleep -Milliseconds 700
                if (-not (Test-DProfileBusy $Profile)) { return $true }
            }
            Start-Sleep -Milliseconds 700
        }
        return (-not (Test-DProfileBusy $Profile))
    }
    function Get-DAdblockState([string]$Profile) {
        $extensionDir = Join-Path $Profile ('Default\Extensions\' + $dExtensionId)
        $installed = $false
        $versions = @()
        if (Test-Path -LiteralPath $extensionDir -PathType Container) {
            $versions = @(Get-ChildItem -LiteralPath $extensionDir -Directory -ErrorAction SilentlyContinue | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'manifest.json') -PathType Leaf } | Select-Object -ExpandProperty Name | Sort-Object)
            $installed = $versions.Count -gt 0
        }
        $known = $false
        $incognitoKnown = $false
        $incognito = $false
        $enabled = $true
        # Read only this extension's settings in the dedicated profile. Never edit Preferences or Secure Preferences.
        foreach ($file in @('Secure Preferences','Preferences')) {
            $path = Join-Path (Join-Path $Profile 'Default') $file
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }
            try {
                $data = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($path,[Text.Encoding]::UTF8)) -ErrorAction Stop
                $settings = $data.extensions.settings
                if (-not $settings) { continue }
                $prop = $settings.PSObject.Properties[$dExtensionId]
                if (-not $prop) { continue }
                $ext = $prop.Value
                $known = $true
                if ($ext.PSObject.Properties['incognito']) {
                    $incognitoKnown = $true
                    $incognito = ($ext.incognito -eq $true)
                }
                # Legacy Chromium state=1 means enabled; modern versions may omit state and use disable_reasons.
                if ($ext.PSObject.Properties['state'] -and $null -ne $ext.state -and [int]$ext.state -ne 1) { $enabled = $false }
                if ($ext.PSObject.Properties['disable_reasons']) {
                    foreach ($reason in @($ext.disable_reasons)) {
                        if ($null -ne $reason -and [string]$reason -ne '0' -and [string]$reason -ne '') { $enabled = $false }
                    }
                }
                # Prefer the protected settings when present rather than overriding them with an older copy.
                if ($incognitoKnown -or -not $enabled) { break }
            } catch {
                # Older PowerShell JSON readers may not parse all Edge settings; manual confirmation is available.
            }
        }
        $signature = ($versions -join ',')
        return [pscustomobject]@{Installed=$installed;Known=$known;IncognitoKnown=$incognitoKnown;Incognito=$incognito;Enabled=$enabled;VersionSignature=$signature}
    }
    function Test-DAdblockReady($Status,[string]$Profile) {
        if (-not $Status.Installed -or -not $Status.Enabled) { return $false }
        if ($Status.IncognitoKnown) { return [bool]$Status.Incognito }
        # If a version of Edge uses a different on-disk settings layout, accept an explicit user confirmation
        # only for the same installed extension version; never override a known disabled/denied permission.
        $marker = Read-JsonFile (Join-Path $Profile 'ubol-user-confirmed.json')
        return ($marker -and $marker.ExtensionId -eq $dExtensionId -and [string]$marker.VersionSignature -ceq [string]$Status.VersionSignature)
    }
    function Open-DAdblockSetup([string]$Browser,[string]$Profile,[string]$Url,[string]$Instruction) {
        if (Test-DProfileBusy $Profile) {
            Write-Warning '下載專用 Edge 仍在開啟中，請先手動關閉該視窗（平常使用的 Edge 不必關閉）。'
            Write-Host '關閉後按 Enter；輸入 Q 取消。' -ForegroundColor Cyan
            if ((Read-Host).Trim() -eq 'q') { return $false }
            if (-not (Wait-DProfileClosed $Profile)) { Write-Warning '下載專用 Edge 尚未關閉。'; return $false }
        }
        try {
            # Normal browsing is required for official extension installation and permission confirmation.
            # Explicit dedicated profile; no remote debugger in this configuration window.
            $argsList = @(('--user-data-dir="' + $Profile + '"'),'--profile-directory=Default','--no-first-run','--no-default-browser-check','--disable-sync','--disable-background-mode','--start-maximized','--new-window',$Url)
            Start-Process -FilePath $Browser -ArgumentList $argsList -WindowStyle Maximized
        } catch {
            Write-Warning ('無法開啟擴充功能設定：' + $_.Exception.Message)
            return $false
        }
        Write-Host $Instruction -ForegroundColor Cyan
        Write-Host '操作完成後，請關閉本次開啟的下載專用 Edge，回到此視窗按 Enter。輸入 Q 可取消。'
        if ((Read-Host).Trim() -eq 'q') { return $false }
        if (-not (Wait-DProfileClosed $Profile)) {
            Write-Warning '設定視窗還沒關閉，請先關閉下載專用 Edge，再按 Enter。'
            if ((Read-Host).Trim() -eq 'q') { return $false }
            if (-not (Wait-DProfileClosed $Profile)) { Write-Warning '設定尚未完成；請關閉專用 Edge 後再試。'; return $false }
        }
        return $true
    }
    function Initialize-DAdblock([string]$Browser,[string]$Profile,[bool]$ForceSettings=$false) {
        $null = New-Item -ItemType Directory -Path $Profile -Force
        if (Test-DProfileBusy $Profile) {
            Write-Warning '下載專用 Edge 仍在開啟中；請先關閉它，再按 Enter。平常使用的 Edge 不必關閉。'
            if ((Read-Host).Trim() -eq 'q') { return $false }
            if (-not (Wait-DProfileClosed $Profile)) { return $false }
        }
        $status = Get-DAdblockState $Profile
        if ((Test-DAdblockReady $status $Profile) -and -not $ForceSettings) {
            if ($status.IncognitoKnown) { Write-Host '已確認 uBlock Origin Lite 安裝及 InPrivate 許可，繼續原影片網頁。' -ForegroundColor Green }
            else { Write-Host 'uBlock Origin Lite 已安裝；沿用上次手動確認的 InPrivate 設定。' -ForegroundColor Green }
            return $true
        }
        if (-not $status.Installed) {
            Write-Host '首次使用 D：正在開啟 Microsoft Edge 官方擴充功能商店。' -ForegroundColor Cyan
            if (-not (Open-DAdblockSetup $Browser $Profile $dExtensionStore '請按「取得」，再按「新增擴充功能」，等待 uBlock Origin Lite 安裝完成。')) { return $false }
            $status = Get-DAdblockState $Profile
            if (-not $status.Installed) {
                Write-Warning '尚未確認 uBlock Origin Lite 安裝成功。為避免未擋廣告就繼續，本次 D 已暫停；請再次輸入 D 或 B。'
                return $false
            }
        }
        if ($ForceSettings -or -not (Test-DAdblockReady $status $Profile)) {
            # Edge intentionally requires the person to grant InPrivate permission manually.
            Write-Host '正在開啟 uBlock Origin Lite 的詳細設定。' -ForegroundColor Cyan
            if (-not (Open-DAdblockSetup $Browser $Profile $dExtensionDetails '請確認 uBlock Origin Lite 已開啟，勾選「允許在 InPrivate 中使用」（若未直接顯示詳細資料，先點選「詳細資料」）。')) { return $false }
            $status = Get-DAdblockState $Profile
        }
        if (-not $status.Installed -or -not $status.Enabled -or ($status.IncognitoKnown -and -not $status.Incognito)) {
            Write-Warning '尚未確認擴充功能已啟用並允許 InPrivate。請輸入 B 重新設定；本次 D 不會在未完成設定時繼續。'
            return $false
        }
        if (-not $status.IncognitoKnown) {
            Write-Host '目前 Edge 版本的許可設定無法自動讀取。請確認你已開啟擴充功能並勾選「允許在 InPrivate 中使用」。[Y/N]' -ForegroundColor Yellow
            if ((Read-Host).Trim() -notmatch '^(?i)y(?:es)?$') { return $false }
            Write-JsonFile (Join-Path $Profile 'ubol-user-confirmed.json') @{ExtensionId=$dExtensionId;VersionSignature=$status.VersionSignature}
        } else { Remove-Item -LiteralPath (Join-Path $Profile 'ubol-user-confirmed.json') -Force -ErrorAction SilentlyContinue }
        Write-Host 'uBlock Origin Lite 設定完成！之後使用相同專用 Edge，不必重複安裝。' -ForegroundColor Green
        return $true
    }
    function Invoke-DAdblockSettings {
        $browser = Find-Browser
        if (-not $browser) { Write-Warning '找不到 Microsoft Edge，請先安裝 Edge。'; return }
        $gate = Try-Lock (Join-Path $toolDir 'd-edge-profile.lock')
        if (-not $gate) { Write-Warning '另一個下載器正在使用下載專用 Edge，請稍後再試。'; return }
        try { $null = Initialize-DAdblock $browser $dEdgeProfile $true }
        catch { Write-Warning ('擴充功能設定未完成：' + $_.Exception.Message) }
        finally { $gate.Dispose() }
    }

    function Send-Cdp($State, [string]$Method, $Params = @{}, [string]$Session = '') {
        $State.Seq = [int]$State.Seq + 1
        $request = @{id = [int]$State.Seq; method = $Method; params = $Params}
        if ($Session) { $request.sessionId = $Session }
        $bytes = [Text.Encoding]::UTF8.GetBytes(($request | ConvertTo-Json -Compress -Depth 12))
        $segment = [System.ArraySegment[byte]]::new($bytes)
        $cancel = [Threading.CancellationTokenSource]::new(5000)
        try {
            # PowerShell may emit a VoidTaskResult from an async Task. Never mix it with the CDP ID.
            $null = $State.Socket.SendAsync($segment, [Net.WebSockets.WebSocketMessageType]::Text, $true, $cancel.Token).GetAwaiter().GetResult()
        } finally { $cancel.Dispose() }
        return [int]$State.Seq
    }

    function Read-Cdp($State) {
        # A timeout here is a polling interval, not a cancellation of the active WebSocket receive.
        if (-not $State.Pending) {
            $segment = [System.ArraySegment[byte]]::new($State.Buffer)
            $State.Pending = $State.Socket.ReceiveAsync($segment, [Threading.CancellationToken]::None)
        }
        if (-not $State.Pending.Wait(200)) { return $null }
        $part = $State.Pending.GetAwaiter().GetResult()
        $State.Pending = $null
        if ($part.MessageType -eq [Net.WebSockets.WebSocketMessageType]::Close) { throw '瀏覽器已關閉連線。' }
        $State.Stream.Write($State.Buffer, 0, $part.Count)
        if ($State.Stream.Length -gt 16777216) { throw '瀏覽器訊息過大，停止本次偵測。' }
        if (-not $part.EndOfMessage) { return $null }
        $json = [Text.Encoding]::UTF8.GetString($State.Stream.ToArray())
        $State.Stream.SetLength(0)
        $State.Stream.Position = 0
        try { return (ConvertFrom-Json -InputObject $json -ErrorAction Stop) } catch {
            $State.ParseErrors = [int]$State.ParseErrors + 1
            if ($State.ParseErrors -le 3) { Write-Warning ("CDP JSON 解析失敗（第 {0} 次），不顯示原始內容以保護網址。" -f $State.ParseErrors) }
            return $null
        }
    }

    function Get-IsolatedBrowserUri([string]$PortFile, [int]$ExpectedPort) {
        # The random browser UUID in this temporary profile proves which browser endpoint to use.
        if ($ExpectedPort -le 0 -or -not (Test-Path -LiteralPath $PortFile -PathType Leaf)) { return $null }
        try {
            $lines = @(Get-Content -LiteralPath $PortFile -TotalCount 2 -ErrorAction Stop)
            $actualPort = 0
            if ($lines.Count -ne 2 -or -not [int]::TryParse([string]$lines[0],[ref]$actualPort) -or $actualPort -ne $ExpectedPort) { return $null }
            $browserPath = ([string]$lines[1]).Trim()
            if ($browserPath -notmatch '^/devtools/browser/[a-f0-9-]+$') { return $null }
            return [uri]("ws://127.0.0.1:{0}{1}" -f $actualPort,$browserPath)
        } catch { return $null }
    }
    function Open-IsolatedBrowserControl([uri]$Endpoint) {
        if (-not $Endpoint -or $Endpoint.Scheme -ne 'ws' -or $Endpoint.Host -ne '127.0.0.1' -or $Endpoint.AbsolutePath -notmatch '^/devtools/browser/[a-f0-9-]+$') { return $null }
        $control = [Net.WebSockets.ClientWebSocket]::new()
        $timeout = [Threading.CancellationTokenSource]::new(3000)
        try {
            $null = $control.ConnectAsync($Endpoint,$timeout.Token).GetAwaiter().GetResult()
            return @{Socket=$control; Seq=0; Pending=$null; Buffer=[byte[]]::new(65536); Stream=[IO.MemoryStream]::new(); ParseErrors=0}
        } catch { $control.Dispose(); return $null }
        finally { $timeout.Dispose() }
    }
    function Wait-BrowserControlReply($Control, [int]$CommandId, [int]$Milliseconds=2500) {
        $watch = [Diagnostics.Stopwatch]::StartNew()
        while ($watch.ElapsedMilliseconds -lt $Milliseconds) {
            $message = Read-Cdp $Control
            if ($message -and $null -ne $message.id -and $message.id -eq $CommandId) {
                if ($message.error) { throw ([string]$message.error.message) }
                return $message
            }
        }
        return $null
    }
    function Maximize-IsolatedBrowser($Control, [string]$TargetId) {
        if (-not $Control -or -not $TargetId) { return }
        try {
            $id = Send-Cdp $Control 'Browser.getWindowForTarget' @{targetId=$TargetId}
            $reply = Wait-BrowserControlReply $Control $id
            if ($null -eq $reply -or $null -eq $reply.result.windowId) { return }
            if ($reply.result.bounds.windowState -eq 'maximized') { return }
            $id = Send-Cdp $Control 'Browser.setWindowBounds' @{windowId=[int]$reply.result.windowId; bounds=@{windowState='maximized'}}
            $null = Wait-BrowserControlReply $Control $id
        } catch {
            # The command-line start-maximized flag is still active; resizing must not interrupt download detection.
        }
    }
    function Dispose-BrowserControl($Control) {
        if (-not $Control) { return }
        try { $Control.Socket.Abort() } catch {}
        try { $Control.Socket.Dispose() } catch {}
        try { $Control.Stream.Dispose() } catch {}
    }
    function Close-IsolatedBrowser($Control, [uri]$Endpoint, $Process) {
        # Send Browser.close on the UUID-specific endpoint, not via a broad process-name kill.
        $closeSent = $false
        try {
            if ($Control -and $Control.Socket.State -ne [Net.WebSockets.WebSocketState]::Open) {
                Dispose-BrowserControl $Control
                $Control = $null
            }
            if (-not $Control -and $Endpoint) { $Control = Open-IsolatedBrowserControl $Endpoint }
            if ($Control) {
                try {
                    $null = Send-Cdp $Control 'Browser.close'
                    $closeSent = $true
                    # Give the browser time to process the command before disposing its socket.
                    Start-Sleep -Milliseconds 500
                } catch {}
            }
            if ($Process) {
                try {
                    if (-not $Process.HasExited) {
                        if ($closeSent) { $null = $Process.WaitForExit(3000) }
                        if (-not $Process.HasExited) {
                            $null = $Process.CloseMainWindow()
                            if (-not $Process.WaitForExit(2000) -and -not $Process.HasExited) {
                                # The dedicated profile persists so do not force-kill during preference writes.
                                Write-Warning '下載專用 Edge 尚未關閉，請手動關閉該視窗。'
                            }
                        }
                    }
                } catch {}
            }
        } finally {
            Dispose-BrowserControl $Control
            if ($Process) { $Process.Dispose() }
        }
    }

    function Get-MediaCandidate($Response, [string]$ResourceType) {
        if (-not $Response -or $Response.status -lt 200 -or $Response.status -ge 300) { return $null }
        $source = [string]$Response.url
        if (-not (Test-WebUrl $source)) { return $null }
        $address = [uri]$source
        $path = $address.AbsolutePath
        $mime = [string]$Response.mimeType
        if ($mime -match '^text/html') { return $null }
        if ($mime -match '^application/json' -and $path -notmatch '\.(m3u8?|mpd)$') { return $null }
        $kind = ''
        if ($path -match '\.m3u8?$' -or $mime -match 'mpegurl') { $kind = 'HLS' }
        elseif ($path -match '\.mpd$' -or $mime -match 'dash\+xml') { $kind = 'DASH' }
        elseif ($path -match '\.(mp4|webm|mov|m4v)$' -or $mime -match '^video/(mp4|webm|quicktime)') {
            # Exclude obvious fragmented media files, audio, or initialization data.
            if ($path -match '(?i)(?:^|/)(?:init|segment|chunk|frag|part)[_\-\d.]' -or $path -match '(?i)\.(m4s|ts)$') { return $null }
            if ($ResourceType -ne 'Media' -and $mime -notmatch '^video/' -and $path -notmatch '\.(mp4|webm|mov|m4v)$') { return $null }
            $kind = 'Video'
        } else { return $null }
        $score = 10
        if ($kind -eq 'HLS' -or $kind -eq 'DASH') {
            $score = 100
            if ($path -match '(?i)(?:^|/)(?:master|manifest|multivariant)(?:[_.-]|$)') { $score = 10000 }
            elseif ($path -match '(?i)(?:^|/)playlist[_.-]') { $score = 200 }
            if ($path -match '(?i)(?:^|[\/_-])(2160|1440|1080|720|540|480|360)p(?:[\/_\-.]|$)') { $score += [int]$Matches[1] }
        }
        # Group only obvious variants of the same stream; do not group unrelated direct files.
        $group = $address.Authority + $path
        if ($kind -eq 'HLS' -or $kind -eq 'DASH') {
            $groupPath = $path -replace '(?i)/(?:2160|1440|1080|720|540|480|360)p(?=/)', ''
            $groupPath = $groupPath -replace '(?i)/(?:master|manifest|multivariant|playlist|index|video)\.(?:m3u8?|mpd)$', '/'
            $group = $address.Authority + $groupPath
        }
        return [pscustomobject]@{ Url = $source; Kind = $kind; Score = $score; Group = $group; HostName = $address.Host; Path = $path }
    }

    function Select-MediaCandidate($Candidates) {
        $ranked = @($Candidates.Values | Sort-Object -Property @{Expression = 'Score'; Descending = $true}, @{Expression = 'Path'; Descending = $false})
        if ($ranked.Count -eq 0) { return $null }
        $groups = @($ranked | Group-Object -Property Group | ForEach-Object { $_.Group[0] } | Sort-Object -Property @{Expression = 'Score'; Descending = $true}, @{Expression = 'Path'; Descending = $false})
        if ($groups.Count -eq 1) {
            Write-Host ('已找到一組影片來源，自動選擇：' + $groups[0].Kind + ' ' + $groups[0].HostName + $groups[0].Path) -ForegroundColor Green
            return $groups[0].Url
        }
        Write-Host ''
        Write-Host '找到多組不同來源。可能為影片、預告或廣告，請選擇要下載的來源。' -ForegroundColor Yellow
        for ($i = 0; $i -lt $groups.Count; $i++) {
            $item = $groups[$i]
            Write-Host ("{0}. [{1}] {2}{3}" -f ($i+1), $item.Kind, $item.HostName, $item.Path)
        }
        while ($true) {
            $choice = Read-Clean '請輸入編號（直接按 Enter 取消，輸入 M 可回手動模式）'
            if (-not $choice -or $choice -eq 'm') { return $null }
            $number = 0
            if ([int]::TryParse($choice, [ref]$number) -and $number -ge 1 -and $number -le $groups.Count) { return $groups[$number-1].Url }
            Write-Warning '請輸入有效編號。'
        }
    }

    function Initialize-CdpTarget($State, $Message) {
        $session = [string]$Message.params.sessionId
        if (-not $session) { return }
        try {
            $null = Send-Cdp $State 'Network.enable' @{} $session
            $null = Send-Cdp $State 'Target.setAutoAttach' @{autoAttach=$true; waitForDebuggerOnStart=$true; flatten=$true} $session
        } finally {
            $null = Send-Cdp $State 'Runtime.runIfWaitingForDebugger' @{} $session
        }
    }


    function Get-BrowserPageTitle($State) {
        if (-not $State) { return '' }
        $js = @'
(function() {
  var val = function(sel, attr) { var n = document.querySelector(sel); return n ? String(attr ? n.getAttribute(attr) || '' : n.textContent || '').trim().slice(0,1000) : ''; };
  var names = new Set(), count = 0;
  function walk(v, depth) {
    if (!v || typeof v !== 'object' || depth > 12 || ++count > 2000) return;
    if (Array.isArray(v)) { v.forEach(function(x) { walk(x,depth+1); }); return; }
    var types = Array.isArray(v['@type']) ? v['@type'] : [v['@type']];
    if (types.some(function(x){return typeof x === 'string' && /(?:^|\/|#)VideoObject$/i.test(x);}) && typeof v.name === 'string') {
      var n = v.name.trim().slice(0,1000); if(n) names.add(n);
    }
    Object.keys(v).forEach(function(k){ if(typeof v[k] === 'object') walk(v[k],depth+1); });
  }
  Array.from(document.querySelectorAll('script[type="application/ld+json"]')).slice(0,25).forEach(function(n) {
    try { if(n.textContent.length < 500000) walk(JSON.parse(n.textContent),0); } catch(e){}
  });
  return {video:names.size===1?Array.from(names)[0]:'',og:val('meta[property="og:title"]','content'),site:val('meta[property="og:site_name"]','content'),heading:val('h1'),twitter:val('meta[name="twitter:title"]','content')||val('meta[property="twitter:title"]','content'),title:String(document.title||'').slice(0,1000)};
})()
'@
        try {
            $id = Send-Cdp $State 'Runtime.evaluate' @{expression=$js;returnByValue=$true}
            $watch = [Diagnostics.Stopwatch]::StartNew()
            while ($watch.ElapsedMilliseconds -lt 3500) {
                $msg = Read-Cdp $State
                if (-not $msg) { continue }
                if ($msg.method -eq 'Target.attachedToTarget') { Initialize-CdpTarget $State $msg; continue }
                if (-not $msg.sessionId -and $null -ne $msg.id -and $msg.id -eq $id) {
                    if ($msg.error -or $msg.result.exceptionDetails) { break }
                    return (Select-PageTitle $msg.result.result.value)
                }
            }
        } catch {}
        return ''
    }

    function Invoke-BrowserDownload([string]$PageUrl, [bool]$DiagnosticOnly = $false) {
        $browser = Find-Browser
        if (-not $browser) { Write-Warning '這一版 D 使用 Microsoft Edge，請先安裝 Edge；M 仍可手動下載。'; return $false }
        # Persistent private download profile keeps only the installed extension and its settings; no daily profile access.
        $browserProfile = $dEdgeProfile
        $profileGate = Try-Lock (Join-Path $toolDir 'd-edge-profile.lock')
        if (-not $profileGate) { Write-Warning '另一個下載器正在使用下載專用 Edge，請稍後再試。'; return $false }
        try {
            $null = New-Item -ItemType Directory -Path $browserProfile -Force
            if (-not $DiagnosticOnly) {
                if (-not (Initialize-DAdblock $browser $browserProfile)) { $profileGate.Dispose(); return $false }
            }
            if (Test-DProfileBusy $browserProfile) {
                Write-Warning '請先關閉下載專用 Edge，再重新執行 D 或 T。'
                $profileGate.Dispose(); return $false
            }
        } catch {
            Write-Warning ('擴充功能或瀏覽器準備失敗：' + $_.Exception.Message)
            $profileGate.Dispose(); return $false
        }
        $proc = $null
        $socket = $null
        $state = $null
        $browserControl = $null
        $browserEndpoint = $null
        $port = 0
        $portFile = Join-Path $browserProfile 'DevToolsActivePort'
        $candidates = [System.Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
        $stage = '啟動獨立瀏覽器'
        $responseCount = 0
        $frameCount = 0
        $mediaRejectCount = 0
        $ackCount = 0
        $ready = $false
        $navReady = $false
        $navError = $false
        $probeId = 0
        $probeOK = 0
        $probeSlow = 0
        $probeMissed = 0
        $focusAcknowledged = $false
        try {
            try {
                Write-Host '正在開啟獨立的無痕瀏覽器視窗，準備自動偵測影片...' -ForegroundColor Cyan
                Write-Host '瀏覽器：Microsoft Edge（InPrivate／下載專用設定檔；保留 uBlock Origin Lite，不同步日常帳號）'
                Write-Host '請在新視窗內確認影片真的開始播放，而不是只看到廣告或載入畫面。'
                # Remove only the stale local DevTools endpoint file after the dedicated profile is closed.
                Remove-Item -LiteralPath $portFile -Force -ErrorAction SilentlyContinue
                if (Test-Path -LiteralPath $portFile) { throw '無法清除上次的下載專用瀏覽器連線檔。' }
                # Chromium switches scoped to this dedicated process: limit occlusion, timer and renderer background throttling.
                # Keep normal window focus unchanged. The extension and the user's ordinary Edge settings are not modified.
                $argsList = @('--remote-debugging-port=0', '--remote-debugging-address=127.0.0.1', ('--user-data-dir="' + $browserProfile + '"'), '--profile-directory=Default', '--no-first-run', '--no-default-browser-check', '--disable-sync', '--disable-background-mode', '--inprivate', '--start-maximized', '--disable-background-timer-throttling', '--disable-renderer-backgrounding', '--disable-backgrounding-occluded-windows', '--disable-features=CalculateNativeWinOcclusion', '--new-window', 'about:blank')
                Write-Host '背景偵測模式已啟用；可以切換到其他程式，不需要一直觀看本視窗。' -ForegroundColor Green
                $proc = Start-Process -FilePath $browser -ArgumentList $argsList -WindowStyle Maximized -PassThru
                $stage = '等待 DevTools 連線埠'
                $timer = [Diagnostics.Stopwatch]::StartNew()
                while ($timer.Elapsed.TotalSeconds -lt 20) {
                  if (Test-Path -LiteralPath $portFile) {
                      $line = Get-Content -LiteralPath $portFile -TotalCount 1 -ErrorAction SilentlyContinue
                      if ($line -and [int]::TryParse([string]$line, [ref]$port) -and $port -gt 0) { break }
                  }
                  if ($proc.HasExited) { throw '獨立瀏覽器視窗未能開啟。' }
                  Start-Sleep -Milliseconds 250
                }
                if ($port -le 0) { throw '無法取得瀏覽器偵測連線。' }
                $stage = '搜尋瀏覽器分頁'
                $target = $null
                $timer.Restart()
                while ($timer.Elapsed.TotalSeconds -lt 10) {
                  try {
                      $targets = Invoke-RestMethod -Uri ("http://127.0.0.1:{0}/json/list" -f $port) -TimeoutSec 2
                      $pages = @($targets | Where-Object { $_.type -eq 'page' -and $_.webSocketDebuggerUrl })
                      $target = $pages | Where-Object { $_.url -eq 'about:blank' } | Select-Object -First 1
                      if (-not $target) {
                          # A private browser may show its private/new-tab page instead of about:blank.
                          $target = $pages | Where-Object { $_.url -match '^(?:edge|chrome)://(?:newtab|new-tab-page|inprivate|incognito)(?:[/?#]|$)' } | Select-Object -First 1
                      }
                      if ($target) { break }
                  } catch {}
                  Start-Sleep -Milliseconds 250
                }
                if (-not $target) { throw '無法找到獨立瀏覽器分頁。' }
                # Use a separate browser-level CDP socket so window commands never consume media events.
                $browserEndpoint = Get-IsolatedBrowserUri $portFile $port
                if ($browserEndpoint) {
                    $browserControl = Open-IsolatedBrowserControl $browserEndpoint
                    Maximize-IsolatedBrowser $browserControl ([string]$target.id)
                }
                $stage = '建立 WebSocket 連線'
                $wsUri = [uri]$target.webSocketDebuggerUrl
                if ($wsUri.Scheme -ne 'ws' -or $wsUri.Host -notin @('127.0.0.1','localhost','[::1]') -or $wsUri.Port -ne $port) { throw '瀏覽器回傳的連線不是本機偵測端點。' }
                $socket = [Net.WebSockets.ClientWebSocket]::new()
                $connect = [Threading.CancellationTokenSource]::new(10000)
                try { $null = $socket.ConnectAsync($wsUri, $connect.Token).GetAwaiter().GetResult() } finally { $connect.Dispose() }
                $state = @{Socket=$socket; Seq=0; Pending=$null; Buffer=[byte[]]::new(65536); Stream=[IO.MemoryStream]::new(); ParseErrors=0}
                Write-Host '已連線至獨立瀏覽器的 DevTools。' -ForegroundColor Green
                $stage = '送出 Network 與網頁導覽命令'
                $networkId = Send-Cdp $state 'Network.enable'
                if ($networkId -isnot [int]) { throw 'Network 命令識別碼不是單一整數。' }
                $attachId = Send-Cdp $state 'Target.setAutoAttach' @{autoAttach=$true; waitForDebuggerOnStart=$true; flatten=$true}
                if ($attachId -isnot [int]) { throw 'Target 命令識別碼不是單一整數。' }
                # Focus emulation does not steal Windows foreground focus. It is a supported, optional CDP command.
                $focusId = 0
                $focusAcknowledged = $false
                try { $focusId = Send-Cdp $state 'Emulation.setFocusEmulationEnabled' @{enabled=$true} }
                catch { Write-Warning '此 Edge 未能啟用頁面焦點模擬；仍會使用背景節流關閉設定。' }
                # Send in order on the same socket; do not make navigation depend on a prior ACK.
                $navId = Send-Cdp $state 'Page.navigate' @{url=$PageUrl}
                if ($navId -isnot [int]) { throw 'Page.navigate 命令識別碼不是單一整數。' }
                Write-Host ("已送出 Network.enable（ID {0}）及 Page.navigate（ID {1}），等待瀏覽器確認。" -f $networkId, $navId)
                $stage = '等待瀏覽器確認與偵測影片'
                $attached = $false
                $handshakeNotice = $false
                if ($DiagnosticOnly) {
                    Write-Host '背景測試：約 30 秒，請現在切換到其他程式或把專用 Edge 視窗遮住；不用一直觀看，不下載影片。' -ForegroundColor Cyan
                } else {
                    Write-Host '若影片未自行播放，仍需先按一下播放；之後可切換到其他程式。最多偵測 120 秒。' 
                }
                $timer.Restart()
                $lastNew = -1.0
                $firstNew = -1.0
                $lastNotice = 0
                $nextPlay = 5
                $nextProbe = 5.0
                $probeId = 0
                $probeSentAt = 0.0
                $probeOK = 0
                $probeSlow = 0
                $probeMissed = 0
                # This measures state only, and does not alter the site's visibility or fabricate user clicks.
                $stateProbe = "(function(){var v=Array.from(document.querySelectorAll('video'));return {ready:document.readyState,visible:document.visibilityState,focused:document.hasFocus(),videos:v.length,playing:v.filter(function(x){return !x.paused && !x.ended;}).length};})()"
                $timerProbe = "(function(){var t=performance.now();return new Promise(function(resolve){setTimeout(function(){resolve({ready:document.readyState,visible:document.visibilityState,focused:document.hasFocus(),timerMs:Math.round(performance.now()-t)});},1000);});})()"
                $playScript = "(function(){var a=Array.from(document.querySelectorAll('video')).filter(function(v){return v.getBoundingClientRect().width>0 && v.getBoundingClientRect().height>0});if(a.length===1 && a[0].paused){var p=a[0].play();if(p && p.catch){p.catch(function(){});}}return true;})()"
                $maxSeconds = if ($DiagnosticOnly) { 30 } else { 120 }
                while ($timer.Elapsed.TotalSeconds -lt $maxSeconds) {
                  $elapsed = $timer.Elapsed.TotalSeconds
                  if ($elapsed -ge 20 -and -not $handshakeNotice) {
                      $handshakeNotice = $true
                      if (-not $ready) { Write-Warning '尚未收到 Network.enable 確認。' }
                      if (-not $navReady) { Write-Warning '尚未收到 Page.navigate 確認。' }
                      if (-not $attached) { Write-Warning '尚未收到跨框架監聽確認。' }
                      if (-not $ready -and -not $navReady -and $ackCount -eq 0 -and $responseCount -eq 0) {
                          throw '20 秒內未收到任何 CDP 命令回應或網路事件。請保留本次診斷。'
                      }
                  }
                  # Keep T alive long enough to switch windows and receive background timer samples.
                  if ($DiagnosticOnly -and $elapsed -ge 25 -and $ready -and $navReady -and $responseCount -gt 0 -and $probeOK -ge 2 -and $probeId -eq 0) { break }
                  # Allow late-loading manifests/quality variants to arrive, but do not wait indefinitely.
                  # A direct MP4 alone may be a preroll; wait for a possible main manifest.
                  $hasManifest = @($candidates.Values | Where-Object { $_.Kind -in @('HLS','DASH') }).Count -gt 0
                  if ($firstNew -ge 0 -and $hasManifest -and $elapsed -ge 45 -and ($elapsed - $lastNew -ge 20)) { break }
                  if ($proc.HasExited) { break }
                  if (-not $DiagnosticOnly -and $navReady -and $elapsed -ge $nextPlay -and $candidates.Count -eq 0) {
                      # Late loading pages may not have a video element in the first 20 seconds.
                      # Repeat only the original safe single-visible-video play attempt, never click arbitrary elements.
                      try { $null = Send-Cdp $state 'Runtime.evaluate' @{expression=$playScript; returnByValue=$true} } catch {}
                      $nextPlay = $elapsed + $(if ($elapsed -lt 20) { 5 } else { 10 })
                  }
                  if ($probeId -gt 0 -and ($elapsed - $probeSentAt) -ge 8) {
                      $probeMissed++
                      $probeId = 0
                      if ($DiagnosticOnly) { Write-Warning '背景測試：網頁未在 8 秒內回覆計時檢查。' }
                  }
                  if ($navReady -and $probeId -eq 0 -and $elapsed -ge $nextProbe -and (-not $DiagnosticOnly -or $elapsed -le 22)) {
                      try {
                          if ($DiagnosticOnly) { $probeId = Send-Cdp $state 'Runtime.evaluate' @{expression=$timerProbe;returnByValue=$true;awaitPromise=$true} }
                          else { $probeId = Send-Cdp $state 'Runtime.evaluate' @{expression=$stateProbe;returnByValue=$true} }
                          $probeSentAt = $elapsed
                      } catch { $probeId = 0 }
                      $nextProbe = $elapsed + $(if ($DiagnosticOnly) { 8 } else { 15 })
                  }
                  if ($elapsed - $lastNotice -ge 15) {
                      Write-Host ("偵測中：{0} 秒，網路回應 {1} 個，候選來源 {2} 個，子框架 {3} 個。" -f [int]$elapsed, $responseCount, $candidates.Count, $frameCount)
                      $lastNotice = $elapsed
                  }
                  $msg = Read-Cdp $state
                  if (-not $msg) { continue }
                  if ($null -ne $msg.id) {
                      $ackCount++
                      if (-not $msg.sessionId -and $msg.id -eq $networkId) {
                          if ($msg.error) { Write-Warning ('Network.enable 失敗：' + $msg.error.message) }
                          else { $ready = $true; Write-Host 'Network 監聽已啟用（已收到確認）。' -ForegroundColor Green }
                      }
                      if (-not $msg.sessionId -and $msg.id -eq $attachId) {
                          $attached = $true
                          if ($msg.error) { Write-Warning ('跨框架監聽未啟用：' + $msg.error.message) }
                      }
                      if (-not $msg.sessionId -and $focusId -gt 0 -and $msg.id -eq $focusId) {
                          if ($msg.error) { Write-Warning '頁面焦點模擬未獲支援；其他背景設定仍有效。' }
                          else { $focusAcknowledged = $true; Write-Host '頁面焦點模擬已啟用（不會搶走其他視窗焦點）。' -ForegroundColor Green }
                      }
                      if (-not $msg.sessionId -and $msg.id -eq $navId) {
                          if ($msg.error -or $msg.result.errorText) { $navError = $true; throw ('無法正常開啟指定網頁：' + $msg.error.message + ' ' + $msg.result.errorText) }
                          $navReady = $true
                          Write-Host '已收到瀏覽器開啟指定網頁的確認。' -ForegroundColor Green
                      }
                      if (-not $msg.sessionId -and $probeId -gt 0 -and $msg.id -eq $probeId) {
                          $probeId = 0
                          $report = $msg.result.result.value
                          if ($msg.error -or $msg.result.exceptionDetails -or -not $report) {
                              $probeMissed++
                          } elseif ($DiagnosticOnly) {
                              if ($null -ne $report.timerMs -and [double]$report.timerMs -le 3500 -and $report.ready -in @('interactive','complete')) { $probeOK++ }
                              else { $probeSlow++ }
                              Write-Host ("背景測試：網頁 {0}，可見狀態 {1}，焦點 {2}，1 秒計時實際 {3} ms。" -f $report.ready,$report.visible,$report.focused,$report.timerMs) -ForegroundColor Cyan
                          } else {
                              $probeOK++
                              Write-Host ("頁面狀態：載入 {0}；可見 {1}；焦點 {2}；影片 {3} 個、播放中 {4} 個。" -f $report.ready,$report.visible,$report.focused,$report.videos,$report.playing) -ForegroundColor DarkGray
                          }
                      }
                  }
                  if ($msg.method -eq 'Target.attachedToTarget') {
                      $frameCount++
                      Initialize-CdpTarget $state $msg
                  }
                  if ($msg.error) {
                      Write-Warning ('瀏覽器命令回應錯誤（ID ' + $msg.id + '）：' + $msg.error.message)
                  }
                  if ($msg.method -ne 'Network.responseReceived') { continue }
                  $responseCount++
                  if ($DiagnosticOnly) { continue }
                  $media = Get-MediaCandidate $msg.params.response ([string]$msg.params.type)
                  if (-not $media -and ([string]$msg.params.response.url) -match '\.(m3u8?|mpd|mp4)(?:[?#]|$)') {
                      $mediaRejectCount++
                      if ($mediaRejectCount -le 5) {
                          Write-Host ('已略過媒體回應：HTTP ' + $msg.params.response.status + '；MIME ' + $msg.params.response.mimeType) -ForegroundColor Yellow
                      }
                  }
                  if ($media -and -not $candidates.ContainsKey($media.Url)) {
                      $candidates.Add($media.Url, $media)
                      $lastNew = $elapsed
                      if ($firstNew -lt 0) { $firstNew = $elapsed; Write-Host '已偵測到可能的影片來源，正在確認其他畫質與清單...' -ForegroundColor Green }
                  }
                }
            } catch {
                Write-Warning ('自動偵測失敗階段：' + $stage + '；原因：' + $_.Exception.Message)
            }
            $pageTitle = ''
            if (-not $DiagnosticOnly -and $candidates.Count -gt 0 -and $socket -and -not $navError) {
                $pageTitle = Get-BrowserPageTitle $state
            }
            # Stop media monitoring. Keep the isolated window open until source selection and queue handoff finish.
            if ($socket) {
                try { $socket.Abort(); $socket.Dispose() } catch {}
                $socket = $null
            }
            $parseErrors = if ($state) { $state.ParseErrors } else { 0 }
            Write-Host ("CDP 摘要：命令回應 {0}；Network 確認 {1}；導覽確認 {2}；JSON 解析錯誤 {3}" -f $ackCount, $ready, $navReady, $parseErrors)
            Write-Host ('偵測摘要：網路回應 ' + $responseCount + '；子框架 ' + $frameCount + '；候選 ' + $candidates.Count + '；略過媒體回應 ' + $mediaRejectCount)
            if ($DiagnosticOnly) {
                if ($probeId -gt 0) { $probeMissed++; $probeId = 0 }
                $networkOK = $ready -and $navReady -and -not $navError -and ($responseCount -gt 0)
                $ok = $networkOK -and ($probeOK -ge 2) -and ($probeSlow -eq 0) -and ($probeMissed -eq 0)
                Write-Host ("T 摘要：焦點模擬確認 {0}；計時正常 {1} 次；延遲 {2} 次；未回覆 {3} 次。" -f $focusAcknowledged,$probeOK,$probeSlow,$probeMissed)
                if ($ok) { Write-Host 'T 測試通過：測試網頁導覽、Network 監聽及背景計時均正常。' -ForegroundColor Green }
                elseif ($networkOK) { Write-Warning '網頁連線正常，但背景計時尚未確認正常；請保留 T 摘要。' }
                else { Write-Warning 'T 測試未通過，請提供上方 CDP 摘要與錯誤。' }
                return $ok
            }
            if ($candidates.Count -eq 0) {
                if ($responseCount -eq 0) { Write-Warning 'D01：未收到網路回應；請確認瀏覽器視窗與上方連線錯誤。' }
                else { Write-Warning 'D02：已收到網路回應，但沒有符合條件的影片來源。請確認新視窗內影片能正常播放。' }
                return $false
            }
            $media = Select-MediaCandidate $candidates
            if (-not $media) { return $false }
            Write-Host 'D 模式已找到來源，即將加入背景下載佇列。' -ForegroundColor Cyan
            if (-not $pageTitle) { $pageTitle = Get-HtmlPageTitle $PageUrl }
            try { $rc = Invoke-Video $media $PageUrl $false $pageTitle }
            catch { Write-Warning ('D03：已找到來源，但無法加入佇列：' + $_.Exception.Message); return $false }
            if ($rc -ne 0) { Write-Warning 'D03：已找到來源，但加入佇列失敗。' }
            else { Write-Host '工作已加入背景佇列，正在關閉本次無痕瀏覽器；下載會在背景繼續。' -ForegroundColor Green }
            return ($rc -eq 0)
        } finally {
            # End only the browser started by this script; never touch the user's regular browser.
            if ($socket) {
                try { $socket.Abort(); $socket.Dispose() } catch {}
            }
            if ($state -and $state.Stream) { $state.Stream.Dispose() }
            try {
                if (-not $browserEndpoint) { $browserEndpoint = Get-IsolatedBrowserUri $portFile $port }
                Close-IsolatedBrowser $browserControl $browserEndpoint $proc
            } catch {}
            # Keep this dedicated profile and its extension. Never wipe it on exit.
            $profileGate.Dispose()
        }
    }

    function Invoke-Automatic([string]$PageUrl) {
        if (-not $PageUrl) { $PageUrl = Read-Clean '請貼上原始影片網頁網址（Enter 取消）' }
        if (-not $PageUrl) { return }
        if (-not (Test-WebUrl $PageUrl)) { Write-Warning '請輸入完整的 http:// 或 https:// 網址。'; return }
        if (Invoke-BrowserDownload $PageUrl) { return }
        $retry = Read-Clean '是否改用 M 手動來源模式？[Y/N，預設 N]'
        if ($retry -match '^(y|yes)$') { Invoke-Direct $PageUrl }
    }

    function Show-DirectHelp {
        Write-Host ''
        Write-Host '======== 影片來源取得教學（HLS / M3U8）========' -ForegroundColor Cyan
        Write-Host '1. 使用 Chrome 或 Edge 開啟你有權下載的影片網頁。'
        Write-Host '2. 按 F12，選擇「網路 / Network」分頁，再選「全部 / All」。'
        Write-Host '3. 重新整理網頁，按下播放，讓播放器載入影片。'
        Write-Host '4. 在「篩選器 / Filter」輸入 m3u8。'
        Write-Host '   若沒有結果，再分別試 mp4 或 mpd。'
        Write-Host '5. 找到 playlist.m3u8 或其他 .m3u8 請求。'
        Write-Host '   若有 master.m3u8 等主清單，優先選主清單以取得可用畫質。'
        Write-Host '6. 在該請求按滑鼠右鍵，選「複製 / Copy」>「複製 URL / Copy URL」。'
        Write-Host '7. 回到本工具，使用 M 模式貼上完整的影片來源網址。'
        Write-Host '8. 再貼上原本瀏覽的影片網頁網址（選填），按 Enter 加入背景下載佇列。'
        Write-Host ''
        Write-Host '注意：000.ts、001.ts 等是影片片段，不需要逐一下載。' -ForegroundColor Yellow
        Write-Host '工具會依串流清單下載並合併可取得的片段，無需等影片播完。'
        Write-Host '不要貼上 blob: 網址；若來源已過期，請重新取得有效網址。'
        Write-Host '每個輸入網址有專屬識別碼，避免不同影片同名而被跳過。'
        Write-Host '相同網址及相同格式可續傳或跳過已完成檔案；網址改變時可能另存新檔。'
        Write-Host '下載中可繼續加入工作；J 查進度，C 設定同時下載數，R 手動重試。'
        Write-Host '工作和來源網址會保存於本機；若網址已過期，需重新取得來源。'
        Write-Host '舊版已下載的檔案不會被覆蓋、改名或刪除。'
        Write-Host 'D 取用已開啟網頁的影片標題；M 若提供原網頁，會嘗試取得網頁標題；一般網址優先採用影片擷取器或一般網頁標題。'
        Write-Host '新工作完成後，原始網頁網址會寫入影片註解欄位（MP4 通常可在內容 > 詳細資料 > 註解查看）。'
        Write-Host '來源網址會省略常見登入權杖、媒體網址的查詢參數及片段，避免分享時洩漏。'
        Write-Host '若格式、工具或檔案權限不支援寫入，保留原影片並嘗試另存 .來源.txt；非 MP4 也會嘗試另存此文字檔。J 可查看結果。'
        Write-Host '若網站拒絕存取或影片受到 DRM 保護，本工具不會繞過限制。'
        Write-Host '==============================================='
        Write-Host ''
    }
    function Show-Menu {
        Write-Host ''
        Write-Host '---------------- 功能選單 ----------------' -ForegroundColor Cyan
        Write-Host '直接貼網址：一般網頁影片下載（自動選擇可用畫質）'
        Write-Host 'D：自動偵測影片來源（Edge InPrivate，首次先安裝 uBlock Origin Lite）'
        Write-Host 'B：安裝／重新設定 D 專用瀏覽器的 uBlock Origin Lite'
        Write-Host 'M：手動影片來源下載（M3U8 / MP4 / MPD）'
        Write-Host 'H：查看自動及手動操作教學'
        Write-Host 'T：測試背景瀏覽與網頁連線（約 30 秒，不下載影片）'
        Write-Host 'X：測試背景程序結束代碼及紀錄（不下載影片）'
        Write-Host 'J：查看及重新整理下載佇列／進度'
        Write-Host 'C：設定同時下載數（1～4，預設 2）'
        Write-Host 'P：暫停／恢復啟動新工作（不停止目前下載）'
        Write-Host 'R：重新排隊失敗、等候重試或已完成的工作'
        Write-Host 'L：開啟本機下載工作紀錄資料夾'
        Write-Host 'O：開啟影片儲存資料夾'
        Write-Host 'U：更新 yt-dlp 下載工具'
        Write-Host 'Q：離開操作介面（背景下載繼續）'
        Write-Host '------------------------------------------'
        Write-Host '一般網頁若在快速檢查時不受支援，會切換 D 模式；M 為手動備援。' -ForegroundColor Yellow
        Write-Host '新下載：自動使用影片標題命名，完成後寫入來源網站（J 可查寫入結果）。' -ForegroundColor Green
    }
    function Invoke-Direct([string]$PageUrl) {
        Show-DirectHelp
        $media = Read-Clean '請貼上影片來源網址（直接按 Enter 取消）'
        if (-not $media) { return }
        if (-not (Test-WebUrl $media)) { Write-Warning '影片來源網址無效。'; return }
        if (-not $PageUrl) { $PageUrl = Read-Clean '原始影片網頁網址（選填，直接按 Enter 可略過）' }
        if ($PageUrl -and -not (Test-WebUrl $PageUrl)) { Write-Warning '原始網頁網址無效。'; return }
        $manualTitle = ''
        if ($PageUrl) { Write-Host '正在尋找原始網頁的影片標題…' -ForegroundColor Cyan; $manualTitle = Get-HtmlPageTitle $PageUrl }
        $rc = Invoke-Video $media $PageUrl $false $manualTitle
        if ($rc -ne 0) { Write-Warning '未能加入佇列。請檢查工作紀錄及資料夾權限。' }
    }
    Initialize-Queue
    Start-Queue
    Write-Host '背景佇列已啟用：重開工具會自動恢復未完成的工作，Q 不會主動停止正在下載的工作。' -ForegroundColor Green
    Write-Host ('工作與紀錄保存位置：' + $queueRoot)
    while ($true) {
        Show-Menu
        $inputUrl = Read-Clean '請貼上網頁網址，或輸入功能代號'
        if ($inputUrl -eq 'q') { Write-Host '背景工作會繼續；可重新開啟本工具查看進度。'; break }
        if (-not $inputUrl) { continue }
        if ($inputUrl -eq 'h') {
            Write-Host ''
            Write-Host '======== 自動偵測教學（D）========' -ForegroundColor Cyan
            Write-Host '1. 輸入 D，貼上原始影片網頁網址。'
            Write-Host '2. 首次 D 會先開啟 Edge 官方商店。按「取得」及「新增擴充功能」，關閉設定視窗，再按 Enter。'
            Write-Host '   接著開啟詳細設定，勾選「允許在 InPrivate 中使用」，關閉後按 Enter；本次原始網址會自動繼續。'
            Write-Host '   之後直接以最大化的 Edge InPrivate 開啟原網頁，若影片未自動播放，按一下播放。'
            Write-Host '   V6.3.2 會停用下載專用視窗的部分背景節流，支援切換其他程式；若網站仍暫停，請不要最小化視窗。'
            Write-Host '   T 可測試背景瀏覽：執行後切到其他程式 30 秒，再看測試結果。'
            Write-Host '3. 自動辨識已載入的 M3U8 / MPD / MP4 來源；最多偵測 120 秒，無須按 F12。'
            Write-Host '4. 只有一組來源就會加入背景佇列；多組來源時請依編號選擇。'
            Write-Host '   加入佇列後自動關閉本次獨立瀏覽器；實際下載在背景繼續，J 可查詢。'
            Write-Host '5. 若自動偵測失敗，可先輸入 T 測試瀏覽器連線，再使用 M 手動模式。'
            Write-Host '   請保留 CDP 摘要、D01 / D02 / D03 與 ERROR 訊息。'
            Write-Host 'D 使用獨立且長期保存的 Edge 設定檔，以保留 uBlock Origin Lite；影片瀏覽維持 InPrivate，不修改日常瀏覽器。'
            Write-Host '不會讀取日常 Edge 的登入資料或 Cookie，部分需登入的網站可能無法下載。'
            Write-Host '若安裝失敗、擴充功能停用或需調整擋廣告設定，輸入 B。擋廣告功能無法保證攔截所有廣告。'
            Write-Host ''
            Write-Host '======== 背景佇列及續傳 ========' -ForegroundColor Cyan
            Write-Host 'J 查看工作；C 設為 1 就是依序下載，設 2～4 可以同時下載。'
            Write-Host 'P 暫停或恢復啟動新工作，已開始的工作不受影響。'
            Write-Host '網路或伺服器出現明確暫時性錯誤時，15～300 秒後自動再試，且保留部分檔案。'
            Write-Host '永久性或不明錯誤會列為失敗，使用 R 重排；L 查看詳細紀錄。'
            Write-Host 'X 可測試背景程序真實回傳碼（0 與 7）。J 將顯示失敗原因；舊版失敗/0 請先確認成品。'
            Write-Host 'Q 離開操作介面不會停止背景下載，重開工具後會恢復已保存的未完成工作。'
            Write-Host 'V6.3.2 延續 V6.3 的網頁命名與來源寫入，不變更舊工作現有檔名及續傳資料。'
            Write-Host '同一網址續傳需伺服器與格式支援，請勿刪除 .part、.ytdl 或片段資料。'
            Write-Host '舊版未完成工作：請用相同來源網址、相同格式加入一次，嘗試從既有部分檔案續傳。'
            Write-Host '臨時串流網址過期、網站不支援續傳、直播或解析格式改變時，可能需重新取得來源或重頭下載。'
            Write-Host '為了恢復任務，來源網址及下載紀錄會儲存在本機，不應分享包含私人權杖的紀錄。'
            Show-DirectHelp
            continue
        }
        if ($inputUrl -eq 'j') { Start-Queue; Show-Queue; continue }
        if ($inputUrl -eq 'c') { Set-QueueLimit; continue }
        if ($inputUrl -eq 'p') { Toggle-QueuePause; continue }
        if ($inputUrl -eq 'r') { Retry-QueueJob; continue }
        if ($inputUrl -eq 'l') { Start-Process explorer.exe -ArgumentList ('"' + $queueRoot + '"'); continue }
        if ($inputUrl -eq 'o') { Start-Process explorer.exe -ArgumentList ('"' + $outDir + '"'); continue }
        if ($inputUrl -eq 'u') {
            $queueBusy = @((Get-QueueJobs) | Where-Object { -not $_.State -or $_.State.Phase -notin @('Completed','Failed') }).Count -gt 0
            if ($queueBusy) { Write-Warning '有未完成的下載工作，請等這批工作結束後再更新 yt-dlp。'; continue }
            if ($yt -eq $localYt) { & $yt --ignore-config --update; Write-Host "更新結束，代碼：$LASTEXITCODE" }
            else { Write-Host '目前使用系統既有的 yt-dlp，請透過原本的安裝方式更新。' }
            continue
        }
        if ($inputUrl -eq 'x') { Test-DownloadProcess; continue }
        if ($inputUrl -eq 't') { $null = Invoke-BrowserDownload 'https://example.com/' $true; continue }
        if ($inputUrl -eq 'b') { Invoke-DAdblockSettings; continue }
        if ($inputUrl -eq 'd') { Invoke-Automatic ''; continue }
        if ($inputUrl -eq 'm') { Invoke-Direct ''; continue }
        if (-not (Test-WebUrl $inputUrl)) { Write-Warning '請輸入完整的 http:// 或 https:// 網址。'; continue }
        $mode = Read-Clean '下載模式：1 單一影片（預設）；2 整個影片播放清單 [1/2]'
        $playlist = $mode -eq '2'
        if (Test-OrdinaryPage $inputUrl $playlist) {
            $ordinaryTitle = ''
            if ($script:ordinaryGeneric -and -not $playlist) { $ordinaryTitle = Get-HtmlPageTitle $inputUrl }
            $null = Invoke-Video $inputUrl '' $playlist $ordinaryTitle
        } elseif ($playlist) {
            $retry = Read-Clean '目前網頁不支援一般播放清單下載。是否偵測目前單一影片？[Y/N，預設 N]'
            if ($retry -match '^(y|yes)$') { Invoke-Automatic $inputUrl }
        } else {
            Write-Host '一般網頁不受支援，切換自動偵測模式（不必重貼網址）。' -ForegroundColor Yellow
            Invoke-Automatic $inputUrl
        }
    }
} catch {
    Write-Host "執行失敗：$($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
