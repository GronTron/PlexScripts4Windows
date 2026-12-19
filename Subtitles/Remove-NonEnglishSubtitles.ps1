#Requires -Version 5.1
<#
.SYNOPSIS
    Finds external subtitle files that are not in English (or another language you keep)
    and reports, quarantines or deletes them.

.DESCRIPTION
    How the language of each subtitle file is worked out, in order:

      1. Language tag after the video's name, the way Plex/Bazarr/Radarr name them:
             Movie (2010).mkv  ->  Movie (2010).en.srt         English  - keep
                                   Movie (2010).fr.forced.srt  French   - delete
                                   Movie (2010).pt-BR.srt      Portuguese - delete
      2. If no video has a matching name (e.g. a "Subs" folder: Subs\2_English.srt,
         Subs\Movie\5_French.srt), the last words of the file name are checked for a
         language name or 3-letter code.
      3. VobSub .idx files: the "id: en" lines inside the .idx (the matching .sub goes with it).
      4. Only with -DetectUntagged: untagged text subtitles (Movie.srt) are read, and the
         script checks the writing system (Cyrillic, Arabic, CJK...) and how many common
         English words they contain.

    Files whose language can't be determined are always KEPT. Files that contain English
    plus another language (e.g. "en.fr") are kept. Embedded subtitle tracks inside MKV/MP4
    files are not touched - this only handles separate subtitle files.

    With no removal switch the script only writes a report (CSV) - nothing is changed.

.PARAMETER Path
    One or more library folders.

.PARAMETER KeepLanguages
    Languages to keep, as names or codes. Default: English. Example: -KeepLanguages en,es

.PARAMETER DetectUntagged
    Read untagged text subtitles (.srt .ass .ssa .vtt .smi .sub) to guess the language.
    Only deletes when the result is clearly not English and KeepLanguages is English only.

.PARAMETER Action / QuarantinePath
    What to do with the files: Report (default, change nothing), RecycleBin, Quarantine (moves
    them to QuarantinePath) or Permanent. -RecycleBin, -PermanentDelete and -QuarantinePath on
    the command line still work.

    All settings are in the CONFIGURATION block at the top of the script. Anything left empty
    (library folders, Plex token) is found automatically, so the script runs with no input.
    $AskToConfirm = $true makes it ask you to type YES before removing anything.

.PARAMETER PlexUrl / PlexToken
    Ask Plex to rescan all libraries afterwards.

.EXAMPLE
    # Report only
    .\Remove-NonEnglishSubtitles.ps1 -Path 'D:\Media\Movies','D:\Media\TV'

.EXAMPLE
    # Dry run, then real run into a quarantine folder
    .\Remove-NonEnglishSubtitles.ps1 -Path 'D:\Media' -DetectUntagged -QuarantinePath 'D:\SubQuarantine' -WhatIf
    .\Remove-NonEnglishSubtitles.ps1 -Path 'D:\Media' -DetectUntagged -QuarantinePath 'D:\SubQuarantine'

.EXAMPLE
    # Keep English and Spanish, delete the rest permanently
    .\Remove-NonEnglishSubtitles.ps1 -Path '\\NAS\media' -KeepLanguages en,es -PermanentDelete
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    # ================= CONFIGURATION: change these for your server =================

    # Library folders to scan, e.g. @('D:\Media\Movies', 'D:\Media\TV').
    # Leave empty to scan the folders of your Plex movie and TV libraries.
    [Parameter(Position = 0)]
    [string[]]$Path          = @(),

    # Subtitle languages to keep, as names or codes, e.g. @('English', 'es').
    [string[]]$KeepLanguages = @('English'),

    # $true = also read untagged subtitles (Movie.srt) to guess their language.
    [switch]$DetectUntagged  = $false,

    # What to do with the subtitles that aren't in a kept language:
    #   Report      only write the report, change nothing (default)
    #   RecycleBin  Windows Recycle Bin (local drives only; files on network shares are skipped)
    #   Quarantine  move them to $QuarantinePath, keeping the folder structure (easy to undo)
    #   Permanent   delete immediately, no undo
    [ValidateSet('Report', 'RecycleBin', 'Quarantine', 'Permanent')]
    [string]$Action          = 'Report',

    # Folder the files are moved to when $Action = 'Quarantine', e.g. 'D:\SubQuarantine'.
    [string]$QuarantinePath  = '',

    # Where the report CSVs are written.
    [string]$OutputDir       = (Join-Path $PSScriptRoot 'Reports'),

    # Plex address and token. Leave the token empty to read it from the registry
    # (works when this runs on the Plex server as the Windows user that runs Plex).
    [string]$PlexUrl       = 'http://localhost:32400',
    [string]$PlexToken     = '',

    # Only remove the first N items, e.g. 20, to try it out on a few first. 0 = no limit.
    # Also works as -First 20 on the command line.
    [Alias('First')][int]$Limit = 0,

    # Ask you to type YES before changing anything. $false = run without stopping.
    [bool]$AskToConfirm    = $false,

    # ===============================================================================

    # Older command lines: same as -Action RecycleBin / -Action Permanent / -AskToConfirm $false.
    [switch]$RecycleBin,
    [switch]$PermanentDelete,
    [switch]$Force
)

$cmdlet = $PSCmdlet

# ---------------- Fill in settings left empty above ----------------
if (-not $PlexToken) {
    # Plex on Windows keeps the server's token in the registry of the user that runs it.
    $plexReg = Get-ItemProperty 'HKCU:\Software\Plex, Inc.\Plex Media Server' -ErrorAction SilentlyContinue
    if ($plexReg) { $PlexToken = [string]$plexReg.PlexOnlineToken }
}
function Get-PlexLibraryFolders([string[]]$Types) {
    # The folders of your Plex libraries of the given types (movie, show).
    if (-not $PlexToken) {
        throw "No library folders set and no Plex token found. Set `$Path (or `$PlexToken) at the top of $PSCommandPath."
    }
    try {
        # XML, not JSON: Plex JSON can hold both "guid" and "Guid", which Windows PowerShell can't parse.
        $sections = Invoke-RestMethod -UseBasicParsing `
            -Uri ($PlexUrl.TrimEnd('/') + '/library/sections?X-Plex-Token=' + [uri]::EscapeDataString($PlexToken))
        if ($sections -is [string]) { $sections = [xml]$sections }
    }
    catch {
        throw "No library folders set, and Plex at $PlexUrl couldn't be reached to look them up ($($_.Exception.Message)). Set `$Path at the top of $PSCommandPath."
    }
    $folders = @($sections.SelectNodes('/MediaContainer/Directory') | Where-Object { $Types -contains $_.GetAttribute('type') } |
        ForEach-Object { $_.SelectNodes('Location') } | ForEach-Object { $_.GetAttribute('path') } | Where-Object { $_ } | Sort-Object -Unique)
    if ($folders.Count -eq 0) { throw "Plex has no libraries of type $($Types -join '/'). Set `$Path at the top of $PSCommandPath." }
    Write-Host ("Library folders from Plex: {0}" -f ($folders -join ', '))
    return $folders
}
if (-not $Path -or $Path.Count -eq 0) { $Path = Get-PlexLibraryFolders @('movie', 'show') }

$mode = if ($Action -eq 'Report') { 'ReportOnly' } else { $Action }
if ($PSBoundParameters.ContainsKey('QuarantinePath') -and $QuarantinePath) { $mode = 'Quarantine' }
if ($RecycleBin)      { $mode = 'RecycleBin' }
if ($PermanentDelete) { $mode = 'Permanent' }
if ($mode -eq 'Quarantine' -and -not $QuarantinePath) {
    throw "Action is Quarantine but no quarantine folder is set. Set `$QuarantinePath at the top of $PSCommandPath."
}
$stamp  = Get-Date -Format 'yyyyMMdd_HHmmss'
$isWindowsOS = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT

# ============================================================================================
#  Languages
# ============================================================================================
# Name = tokens (ISO 639-1, 639-2/B, 639-2/T, English and native names, common release tags)
$languageTable = [ordered]@{
    'English'    = 'en eng english enu enus engb enau enca'
    'French'     = 'fr fre fra french francais vf vff vfq frca'
    'Spanish'    = 'es spa spanish espanol castellano latino esla esmx es419'
    'German'     = 'de ger deu german deutsch'
    'Italian'    = 'it ita italian italiano'
    'Portuguese' = 'pt por portuguese portugues brazilian ptbr pob pb ptpt'
    'Dutch'      = 'nl dut nld dutch nederlands flemish'
    'Swedish'    = 'sv swe swedish svenska'
    'Norwegian'  = 'no nor nob nno norwegian norsk'
    'Danish'     = 'da dan danish dansk'
    'Finnish'    = 'fi fin finnish suomi'
    'Icelandic'  = 'is ice isl icelandic'
    'Polish'     = 'pl pol polish polski'
    'Czech'      = 'cs cze ces czech cesky'
    'Slovak'     = 'sk slo slk slovak'
    'Hungarian'  = 'hu hun hungarian magyar'
    'Romanian'   = 'ro rum ron romanian'
    'Bulgarian'  = 'bg bul bulgarian'
    'Russian'    = 'ru rus russian'
    'Ukrainian'  = 'uk ukr ukrainian'
    'Serbian'    = 'sr srp scc serbian'
    'Croatian'   = 'hr hrv scr croatian hrvatski'
    'Bosnian'    = 'bs bos bosnian'
    'Slovenian'  = 'sl slv slovenian slovene'
    'Macedonian' = 'mk mac mkd macedonian'
    'Albanian'   = 'sq alb sqi albanian'
    'Greek'      = 'el gre ell greek'
    'Turkish'    = 'tr tur turkish turkce'
    'Arabic'     = 'ar ara arabic'
    'Hebrew'     = 'he heb hebrew iw'
    'Persian'    = 'fa per fas persian farsi'
    'Hindi'      = 'hin hindi'
    'Bengali'    = 'bn ben bengali'
    'Tamil'      = 'ta tam tamil'
    'Telugu'     = 'te tel telugu'
    'Malayalam'  = 'ml mal malayalam'
    'Kannada'    = 'kn kan kannada'
    'Marathi'    = 'mr mar marathi'
    'Urdu'       = 'ur urd urdu'
    'Thai'       = 'th tha thai'
    'Vietnamese' = 'vi vie vietnamese'
    'Indonesian' = 'id ind indonesian bahasa'
    'Malay'      = 'ms may msa malay'
    'Filipino'   = 'tl tgl fil tagalog filipino'
    'Chinese'    = 'zh chi zho chinese chs cht mandarin cantonese yue cmn hans hant zhcn zhtw zhhk'
    'Japanese'   = 'ja jpn japanese'
    'Korean'     = 'ko kor korean'
    'Estonian'   = 'et est estonian'
    'Latvian'    = 'lv lav latvian'
    'Lithuanian' = 'lt lit lithuanian'
    'Catalan'    = 'ca cat catalan'
    'Basque'     = 'eu baq eus basque'
    'Galician'   = 'gl glg galician'
    'Armenian'   = 'hy arm hye armenian'
    'Georgian'   = 'ka geo kat georgian'
    'Kazakh'     = 'kk kaz kazakh'
    'Afrikaans'  = 'af afr afrikaans'
    'Swahili'    = 'sw swa swahili'
    'Welsh'      = 'cy wel cym welsh'
    'Irish'      = 'ga gle irish'
}
# Note: "hi" is NOT mapped to Hindi - in subtitle names it almost always means "hearing impaired".

$tokenMap = @{}
foreach ($lang in $languageTable.Keys) {
    foreach ($tok in ($languageTable[$lang] -split ' ')) { $tokenMap[$tok] = $lang }
}

# When there is no matching video, the language must be guessed from arbitrary file-name words,
# so ignore 2-letter codes and 3-letter codes that are also common English words/tags.
$unsafeInFallback = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($t in 'per may fin dan tam mar lit ice cat arm geo wel pol est ben kan tel mal ind tha fil vie hun ger nor bos'.Split(' ')) {
    [void]$unsafeInFallback.Add($t)
}

# Distinctive English words (left out: words that are also common in other languages,
# e.g. "to" Polish/Czech, "die"/"was"/"will" German, "do" Portuguese, "come" Italian).
$englishWords = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($w in ("the you and it that of what this your have are with not don't i'm it's you're " +
                "she they there here just know all can be get like right yeah but if how why about " +
                "one think want out up now him his did got well would at from been were oh where " +
                "something going let's that's can't didn't we're there's").Split(' ', [StringSplitOptions]::RemoveEmptyEntries)) {
    [void]$englishWords.Add($w)
}

# Resolve -KeepLanguages to language names
$keep = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($k in $KeepLanguages) {
    $kk = ($k -replace '[^A-Za-z]', '').ToLowerInvariant()
    $name = $null
    if ($tokenMap.ContainsKey($kk)) { $name = $tokenMap[$kk] }
    else { foreach ($ln in $languageTable.Keys) { if ($ln -ieq $k) { $name = $ln } } }
    if (-not $name) { throw "Unknown language in -KeepLanguages: '$k'" }
    [void]$keep.Add($name)
}
$englishOnly = ($keep.Count -eq 1 -and $keep.Contains('English'))

$subExt = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($e in '.srt', '.ass', '.ssa', '.vtt', '.sub', '.idx', '.sup', '.smi') { [void]$subExt.Add($e) }
$textSubExt = '.srt', '.ass', '.ssa', '.vtt', '.smi', '.sub'
$videoExt = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($e in '.mkv', '.mp4', '.m4v', '.avi', '.mov', '.wmv', '.ts', '.m2ts', '.mts', '.mpg', '.mpeg',
               '.webm', '.flv', '.vob', '.divx', '.ogm') { [void]$videoExt.Add($e) }
$skipDirRx = '(?i)[\\/](?:@eaDir|#recycle|#snapshot|\$RECYCLE\.BIN|System Volume Information|\.Trash[^\\/]*)(?:[\\/]|$)'

# ============================================================================================
#  Helpers
# ============================================================================================

function Get-LanguagesFromTokens([string[]]$tokens, [bool]$fallback) {
    $found = New-Object System.Collections.Generic.List[string]
    foreach ($t in $tokens) {
        $k = $t.ToLowerInvariant()
        if (-not $k) { continue }
        if ($fallback -and ($k.Length -le 2 -or $script:unsafeInFallback.Contains($k))) { continue }
        if ($script:tokenMap.ContainsKey($k)) {
            $lang = $script:tokenMap[$k]
            if (-not $found.Contains($lang)) { $found.Add($lang) }
        }
    }
    return $found.ToArray()
}

function Split-Tokens([string]$s) {
    return @($s -split '[\s._\-()\[\]{},+]+' | Where-Object { $_ })
}

function Read-TextAuto([string]$p) {
    $b = [IO.File]::ReadAllBytes($p)
    if ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF) { return [Text.Encoding]::UTF8.GetString($b, 3, $b.Length - 3) }
    if ($b.Length -ge 2 -and $b[0] -eq 0xFF -and $b[1] -eq 0xFE) { return [Text.Encoding]::Unicode.GetString($b, 2, $b.Length - 2) }
    if ($b.Length -ge 2 -and $b[0] -eq 0xFE -and $b[1] -eq 0xFF) { return [Text.Encoding]::BigEndianUnicode.GetString($b, 2, $b.Length - 2) }
    try { return (New-Object System.Text.UTF8Encoding($false, $true)).GetString($b) }
    catch {
        try { return [Text.Encoding]::GetEncoding(1252).GetString($b) }
        catch { return [Text.Encoding]::GetEncoding(28591).GetString($b) }
    }
}

function Get-IdxLanguages([string]$p) {
    $langs = New-Object System.Collections.Generic.List[string]
    try {
        foreach ($line in [IO.File]::ReadLines($p)) {
            if ($line -match '^\s*id:\s*([A-Za-z]{2,3})\s*,') {
                $k = $Matches[1].ToLowerInvariant()
                if ($script:tokenMap.ContainsKey($k) -and -not $langs.Contains($script:tokenMap[$k])) { $langs.Add($script:tokenMap[$k]) }
            }
        }
    }
    catch { }
    return $langs.ToArray()
}

function Get-ContentLanguage([string]$p) {
    # Returns @{ Result = 'English' | 'NotEnglish' | 'Unknown'; Detail = '...' }
    try {
        $fi = Get-Item -LiteralPath $p -Force
        if ($fi.Length -eq 0 -or $fi.Length -gt 5MB) { return @{ Result = 'Unknown'; Detail = 'empty or too large to read' } }
        $text = Read-TextAuto $p
        if ($text.IndexOf([char]0) -ge 0) { return @{ Result = 'Unknown'; Detail = 'binary (image-based) subtitle' } }

        $ext = $fi.Extension.ToLowerInvariant()
        if ($ext -eq '.ass' -or $ext -eq '.ssa') {
            $text = (($text -split "`r?`n") | Where-Object { $_ -like 'Dialogue:*' } |
                     ForEach-Object { $parts = $_ -split ',', 10; if ($parts.Count -ge 10) { $parts[9] } }) -join "`n"
            $text = $text -replace '\\[Nnh]', ' '
        }
        $text = $text -replace '\{[^}]*\}', ' '
        $text = $text -replace '<[^>]*>', ' '
        $text = $text -replace '\d{1,2}:\d{2}:\d{2}[,.]\d{1,3}\s*-->[^\r\n]*', ' '
        $text = $text -replace '(?m)^\s*\d+\s*$', ' '

        $letters = [regex]::Matches($text, '\p{L}').Count
        if ($letters -lt 300) { return @{ Result = 'Unknown'; Detail = 'too little text' } }

        $scripts = @(
            @{ Name = 'Cyrillic';   Rx = '\p{IsCyrillic}' }
            @{ Name = 'Greek';      Rx = '\p{IsGreek}' }
            @{ Name = 'Arabic';     Rx = '\p{IsArabic}' }
            @{ Name = 'Hebrew';     Rx = '\p{IsHebrew}' }
            @{ Name = 'Thai';       Rx = '\p{IsThai}' }
            @{ Name = 'Devanagari'; Rx = '\p{IsDevanagari}' }
            @{ Name = 'Chinese/Japanese'; Rx = '[\p{IsCJKUnifiedIdeographs}\p{IsHiragana}\p{IsKatakana}]' }
            @{ Name = 'Korean';     Rx = '\p{IsHangulSyllables}' }
        )
        foreach ($s in $scripts) {
            $n = [regex]::Matches($text, $s.Rx).Count
            if ($n / $letters -gt 0.3) { return @{ Result = 'NotEnglish'; Detail = "$($s.Name) script" } }
        }

        $words = [regex]::Matches(($text.ToLowerInvariant() -replace '\u2019', ''''), "\p{L}+(?:'\p{L}+)?")
        if ($words.Count -lt 80) { return @{ Result = 'Unknown'; Detail = 'too few words' } }
        $hits = 0
        foreach ($w in $words) { if ($script:englishWords.Contains($w.Value)) { $hits++ } }
        $ratio = $hits / $words.Count
        $pct = '{0:P0} common English words' -f $ratio
        if ($ratio -ge 0.12) { return @{ Result = 'English';    Detail = $pct } }
        if ($ratio -le 0.03) { return @{ Result = 'NotEnglish'; Detail = $pct } }
        return @{ Result = 'Unknown'; Detail = $pct }
    }
    catch { return @{ Result = 'Unknown'; Detail = "could not read: $($_.Exception.Message)" } }
}

function Test-NetworkPath([string]$p) {
    if ($p -match '^[\\/]{2}') { return $true }
    try { return ([IO.DriveInfo]::new([IO.Path]::GetPathRoot($p)).DriveType -eq [IO.DriveType]::Network) }
    catch { return $false }
}

function Get-QuarantineDestination([string]$p) {
    $rel  = $p -replace '^\\\\\?\\', ''
    $rel  = $rel -replace '^([A-Za-z]):', '$1'
    $rel  = $rel -replace '^[\\/]+', ''
    $dest = [IO.Path]::Combine($script:QuarantinePath, $rel)
    if ([IO.File]::Exists($dest)) {
        $dest = [IO.Path]::Combine([IO.Path]::GetDirectoryName($dest),
            [IO.Path]::GetFileNameWithoutExtension($dest) + '_' + (Get-Date).Ticks + [IO.Path]::GetExtension($dest))
    }
    return $dest
}

# ============================================================================================
#  Scan and classify
# ============================================================================================

$roots = @()
foreach ($p in $Path) {
    if (-not (Test-Path -LiteralPath $p -PathType Container)) { throw "Folder not found: $p" }
    $roots += (Resolve-Path -LiteralPath $p).ProviderPath.TrimEnd('\', '/')
}
if ($mode -eq 'RecycleBin') {
    if (-not $isWindowsOS) { throw '-RecycleBin only works on Windows. Use -QuarantinePath instead.' }
    Add-Type -AssemblyName Microsoft.VisualBasic
}
if ($mode -eq 'Quarantine') {
    $QuarantinePath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($QuarantinePath).TrimEnd('\', '/')
}

$rows = New-Object System.Collections.Generic.List[object]
$seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$videoBaseCache = @{}

function Get-VideoBases([string]$dir) {
    if (-not $script:videoBaseCache.ContainsKey($dir)) {
        $bases = @(Get-ChildItem -LiteralPath $dir -File -Force -ErrorAction SilentlyContinue |
                   Where-Object { $script:videoExt.Contains($_.Extension) } |
                   ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_.Name) } |
                   Sort-Object { $_.Length } -Descending)
        $script:videoBaseCache[$dir] = $bases
    }
    return $script:videoBaseCache[$dir]
}

function Add-Row($File, [string]$Action, [string]$Language, [string]$Method, [string]$Reason) {
    $script:rows.Add([pscustomobject]@{
        Action    = $Action
        Language  = $Language
        Method    = $Method
        Reason    = $Reason
        Path      = $File.FullName
        SizeKB    = [Math]::Round($File.Length / 1KB, 1)
        SizeBytes = $File.Length
    })
}

foreach ($root in $roots) {
    Write-Host "Scanning $root ..."
    $subs = @(Get-ChildItem -LiteralPath $root -Recurse -File -Force -ErrorAction SilentlyContinue |
              Where-Object { $subExt.Contains($_.Extension) -and $_.FullName -notmatch $skipDirRx })
    $n = 0
    foreach ($f in $subs) {
        $n++
        if ($n % 200 -eq 0) { Write-Progress -Activity 'Checking subtitles' -Status "$n of $($subs.Count)" -PercentComplete (100 * $n / $subs.Count) }
        if (-not $seen.Add($f.FullName)) { continue }

        $ext  = $f.Extension.ToLowerInvariant()
        $name = [IO.Path]::GetFileNameWithoutExtension($f.Name)

        # A .sub with a matching .idx is VobSub - handled together with its .idx below.
        if ($ext -eq '.sub' -and (Test-Path -LiteralPath ([IO.Path]::ChangeExtension($f.FullName, '.idx')) -PathType Leaf)) { continue }

        # 1/2: language from the file name
        $langs  = @()
        $method = ''
        $match  = $null
        foreach ($vb in (Get-VideoBases $f.DirectoryName)) {
            if ($name -ieq $vb -or $name.StartsWith($vb + '.', [StringComparison]::OrdinalIgnoreCase)) { $match = $vb; break }
        }
        if ($match) {
            $remainder = $name.Substring($match.Length)
            $langs = @(Get-LanguagesFromTokens (Split-Tokens $remainder) $false)
            if ($langs.Count -gt 0) { $method = 'Tag after video name' }
        }
        else {
            $tokens = Split-Tokens $name
            $last = @($tokens | Select-Object -Last 3)
            $langs = @(Get-LanguagesFromTokens $last $true)
            if ($langs.Count -gt 0) { $method = 'Words in file name (no matching video)' }
        }

        # 3: VobSub header
        if ($langs.Count -eq 0 -and $ext -eq '.idx') {
            $langs = @(Get-IdxLanguages $f.FullName)
            if ($langs.Count -gt 0) { $method = '.idx header' }
        }

        # Not "$action": PowerShell ignores case, so that would be the $Action setting.
        $subAction = 'Keep'; $reason = ''; $langLabel = ($langs -join ', ')
        if ($langs.Count -gt 0) {
            $kept = @($langs | Where-Object { $keep.Contains($_) })
            if ($kept.Count -gt 0) { $reason = 'Language kept' }
            else { $subAction = 'Delete'; $reason = 'Not a kept language' }
        }
        elseif ($DetectUntagged -and ($textSubExt -contains $ext)) {
            $c = Get-ContentLanguage $f.FullName
            $method = 'Content check'
            switch ($c.Result) {
                'English' {
                    $langLabel = 'English (detected)'; $reason = $c.Detail
                }
                'NotEnglish' {
                    $langLabel = 'Not English (detected)'
                    if ($englishOnly) { $subAction = 'Delete'; $reason = $c.Detail }
                    else { $reason = "$($c.Detail) - kept because -KeepLanguages has more than English" }
                }
                default {
                    $langLabel = 'Unknown'; $reason = "Could not tell ($($c.Detail)) - kept"
                }
            }
        }
        else {
            $langLabel = 'Unknown'; $method = 'None'
            $reason = 'No language tag - kept'
            if (-not $DetectUntagged -and ($textSubExt -contains $ext)) { $reason += ' (use -DetectUntagged to check the text)' }
        }

        Add-Row $f $subAction $langLabel $method $reason
        if ($ext -eq '.idx') {
            $sub = [IO.Path]::ChangeExtension($f.FullName, '.sub')
            if (Test-Path -LiteralPath $sub -PathType Leaf) {
                $sf = Get-Item -LiteralPath $sub -Force
                [void]$seen.Add($sf.FullName)
                Add-Row $sf $subAction $langLabel $method 'Image data for the .idx above'
            }
        }
    }
    Write-Progress -Activity 'Checking subtitles' -Completed
}

# ============================================================================================
#  Report
# ============================================================================================
[void][IO.Directory]::CreateDirectory($OutputDir)
$reportPath = Join-Path $OutputDir "Subtitles_$stamp.csv"
$rows | Sort-Object Action, Language, Path | Export-Csv -LiteralPath $reportPath -NoTypeInformation -Encoding UTF8

$toDelete = @($rows | Where-Object { $_.Action -eq 'Delete' })
$delBytes = [long](($toDelete | Measure-Object SizeBytes -Sum).Sum)
Write-Host ''
Write-Host '================ Subtitle summary ================' -ForegroundColor Cyan
Write-Host ("Subtitle files : {0}" -f $rows.Count)
Write-Host ("Kept languages : {0}" -f (($keep | Sort-Object) -join ', '))
Write-Host ("To delete      : {0} files, {1:N1} MB" -f $toDelete.Count, ($delBytes / 1MB)) -ForegroundColor Green
$rows | Group-Object Language | Sort-Object Count -Descending | Select-Object -First 15 |
    ForEach-Object { Write-Host ("   {0,-28} {1,6}" -f $_.Name, $_.Count) }
Write-Host ("Report         : {0}" -f $reportPath)

if ($mode -eq 'ReportOnly') {
    Write-Host ''
    Write-Host "Report only - nothing changed. To remove them, set `$Action at the top of the script to RecycleBin, Quarantine or Permanent (try -WhatIf first)."
    return
}
if ($toDelete.Count -eq 0) { Write-Host 'Nothing to delete.'; return }
if ($Limit -gt 0 -and $toDelete.Count -gt $Limit) {
    Write-Host "`$Limit is $Limit, so only the first $Limit of $($toDelete.Count) subtitle files will be removed." -ForegroundColor Yellow
    $toDelete = @($toDelete | Select-Object -First $Limit)
}

$verb = switch ($mode) { 'Quarantine' { "Move to $QuarantinePath" } 'RecycleBin' { 'Send to Recycle Bin' } 'Permanent' { 'PERMANENTLY DELETE' } }
if ($AskToConfirm -and -not $WhatIfPreference -and -not $Force) {
    Write-Host ''
    $answer = Read-Host "$verb $($toDelete.Count) subtitle file(s)? Type YES to continue"
    if ($answer -cne 'YES') { Write-Host 'Cancelled. Nothing was changed.'; return }
}

# ============================================================================================
#  Remove
# ============================================================================================
$log = New-Object System.Collections.Generic.List[object]
$done = 0
if ($mode -eq 'Quarantine' -and -not $WhatIfPreference) { [void][IO.Directory]::CreateDirectory($QuarantinePath) }
try {
    foreach ($r in $toDelete) {
        if (-not (Test-Path -LiteralPath $r.Path -PathType Leaf)) { continue }
        if ($mode -eq 'RecycleBin' -and (Test-NetworkPath $r.Path)) {
            Write-Warning "Network path has no Recycle Bin, skipped (set `$Action = 'Quarantine'): $($r.Path)"
            $log.Add([pscustomobject]@{ Result = 'Skipped'; Path = $r.Path; Destination = ''; Detail = 'Network path' })
            continue
        }
        if (-not $cmdlet.ShouldProcess($r.Path, $verb)) { continue }
        try {
            $dest = ''
            switch ($mode) {
                'Quarantine' {
                    $dest = Get-QuarantineDestination $r.Path
                    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dest))
                    [IO.File]::Move($r.Path, $dest)
                    $res = 'Quarantined'
                }
                'RecycleBin' {
                    [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($r.Path,
                        [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
                        [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)
                    $res = 'RecycleBin'
                }
                'Permanent' {
                    Remove-Item -LiteralPath $r.Path -Force -ErrorAction Stop -WhatIf:$false -Confirm:$false
                    $res = 'Deleted'
                }
            }
            $done++
            $log.Add([pscustomobject]@{ Result = $res; Path = $r.Path; Destination = $dest; Detail = $r.Language })
        }
        catch {
            Write-Warning "Failed: $($r.Path) - $($_.Exception.Message)"
            $log.Add([pscustomobject]@{ Result = 'Failed'; Path = $r.Path; Destination = ''; Detail = $_.Exception.Message })
        }
    }
}
finally {
    if (-not $WhatIfPreference -and $log.Count -gt 0) {
        $logPath = Join-Path $OutputDir "Subtitles_${stamp}_actions.csv"
        $log | Export-Csv -LiteralPath $logPath -NoTypeInformation -Encoding UTF8
        Write-Host "Log: $logPath"
    }
}
Write-Host ("Done: {0} subtitle file(s) removed." -f $done) -ForegroundColor Green

if (-not $WhatIfPreference -and $done -gt 0 -and $PlexUrl -and $PlexToken) {
    try {
        Invoke-RestMethod -Method Get -Uri ($PlexUrl.TrimEnd('/') + '/library/sections/all/refresh?X-Plex-Token=' + [uri]::EscapeDataString($PlexToken)) | Out-Null
        Write-Host 'Plex: scan of all libraries started.'
    }
    catch { Write-Warning "Plex refresh failed: $($_.Exception.Message)" }
}
