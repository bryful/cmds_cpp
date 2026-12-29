param([Parameter(Mandatory=$true)][string]$Exe)
$ErrorActionPreference='Stop'
$root=Join-Path $PSScriptRoot ('rh-test-'+[guid]::NewGuid())
New-Item -ItemType Directory $root | Out-Null
$runner=Join-Path $root 'rh.exe'
Copy-Item -LiteralPath (Resolve-Path $Exe).Path -Destination $runner
$rules=Join-Path $root 'rh.lst'
function Assert($condition,$message) { if (!$condition) { throw $message } }
function Case($name) { $p=Join-Path $root $name; New-Item -ItemType Directory $p | Out-Null; return $p }
function File($p,$name,$content='keep') { [IO.File]::WriteAllText((Join-Path $p $name),$content) }
function Rules($text,$bom=$false) { [IO.File]::WriteAllText($rules,$text,[Text.UTF8Encoding]::new($bom)) }
# Windows PowerShell 5.1では、Stopのまま標準エラーを取り込むと例外になる。
function RunCaptured($p) { $ErrorActionPreference='Continue'; return (& $runner $p 2>&1 | ForEach-Object {"$_"}) -join "`n" }
try {
    Rules '(tag)' $true
    $p=Case 'basic'
    File $p '(tag)Ａ  Ｂ.ZIP' 'zip'
    File $p '(tag)Ｃ.txt' 'unsupported'
    New-Item -ItemType Directory (Join-Path $p '(tag)Ｄ') | Out-Null
    & $runner $p
    Assert ($LASTEXITCODE -eq 0) 'Basic rename failed'
    Assert ([IO.File]::ReadAllText((Join-Path $p 'A B.ZIP')) -eq 'zip') 'BOM/width/space rules failed'
    Assert (Test-Path (Join-Path $p 'D') -PathType Container) 'Directory rename failed'
    Assert (Test-Path (Join-Path $p '(tag)Ｃ.txt')) 'Unsupported extension changed'
    $output=& $runner $p
    Assert ($LASTEXITCODE -eq 0 -and ($output -join '') -match 'Renamed: 0') 'Unchanged names not recognized'

    $p=Case 'unicode'; $name='e'+[char]0x301+'.mp4'; File $p $name
    & $runner $p
    Assert ($LASTEXITCODE -eq 0 -and (Test-Path (Join-Path $p ([string][char]0xe9+'.mp4')))) 'NFC normalization failed'

    $p=Case 'collision'
    File $p 'A.zip' 'original'; File $p 'Ａ.zip' 'wide'; File $p 'A_1.zip' 'existing suffix'
    & $runner $p
    Assert ($LASTEXITCODE -eq 0) 'Collision rename failed'
    Assert ([IO.File]::ReadAllText((Join-Path $p 'A.zip')) -eq 'original') 'Original destination overwritten'
    Assert ([IO.File]::ReadAllText((Join-Path $p 'A_1.zip')) -eq 'existing suffix') 'Existing suffix overwritten'
    Assert ([IO.File]::ReadAllText((Join-Path $p 'A_2.zip')) -eq 'wide') 'Suffix allocation failed'

    $p=Case 'locked'; File $p 'Ａ.zip' 'locked'; File $p 'Ｂ.zip' 'continue'
    $lock=[IO.File]::Open((Join-Path $p 'Ａ.zip'),'Open','Read','None')
    try { & $runner $p; Assert ($LASTEXITCODE -ne 0) 'Locked source returned success' }
    finally { $lock.Dispose() }
    Assert (Test-Path (Join-Path $p 'Ａ.zip')) 'Locked source changed'
    Assert (Test-Path (Join-Path $p 'B.zip')) 'Rename did not continue after failure'

    $p=Case 'empty'; File $p '(tag).zip'
    & $runner $p
    Assert ($LASTEXITCODE -ne 0 -and (Test-Path (Join-Path $p '(tag).zip'))) 'Empty transformed name accepted'

    $p=Case 'invalid-rule'; File $p 'Ａ.zip'
    [IO.File]::WriteAllBytes($rules,[byte[]](255,254,255))
    & $runner $p
    Assert ($LASTEXITCODE -ne 0 -and (Test-Path (Join-Path $p 'Ａ.zip'))) 'Invalid UTF-8 accepted'
    Assert ([IO.File]::ReadAllBytes($rules)[0] -eq 255) 'Invalid rules overwritten'

    $p=Case 'path-launch'; File $p '(tag)Ａ.zip'; Rules '(tag)' $true
    $cwd=Case 'cwd'; $oldPath=$env:PATH
    Push-Location $cwd
    try {
        $env:PATH=$root+';'+$env:PATH
        & cmd.exe /d /c ('rh.exe "'+$p+'"')
        Assert ($LASTEXITCODE -eq 0) 'PATH launch failed'
    } finally { $env:PATH=$oldPath; Pop-Location }
    Assert (Test-Path (Join-Path $p 'A.zip')) 'PATH launch ignored adjacent rules'
    Assert (!(Test-Path (Join-Path $cwd 'rh.lst'))) 'Rules created in current directory'

    & $runner (Join-Path $p 'A.zip')
    Assert ($LASTEXITCODE -ne 0) 'File input accepted as directory'

    $p=Case 'default-rules'; Remove-Item -LiteralPath $rules; File $p '(成年コミック)Ａ.zip'
    & $runner $p
    Assert ($LASTEXITCODE -eq 0 -and (Test-Path (Join-Path $p 'A.zip')) -and (Test-Path $rules)) 'Default rules failed'
    Rules '(tag)'
    $p=Case 'nfd-text'
    $decomposed='e'+[char]0x301
    $composed=[string][char]0xe9
    File $p ('(tag)Ａ'+$decomposed+'.txt') 'text'
    & $runner $p
    Assert ($LASTEXITCODE -eq 0) 'Unsupported file normalization failed'
    Assert ([IO.File]::ReadAllText((Join-Path $p ('(tag)Ａ'+$composed+'.txt'))) -eq 'text') 'Unsupported file lost contents or had rename rules applied'

    $p=Case 'nfd-directory'
    $oldDir=Join-Path $p ('か'+[char]0x3099)
    New-Item -ItemType Directory $oldDir | Out-Null
    File $oldDir ($decomposed+'.txt') 'nested'
    & $runner $p
    $newDir=Join-Path $p ([string][char]0x304c)
    Assert ($LASTEXITCODE -eq 0 -and (Test-Path $newDir -PathType Container)) 'NFD directory not composed'
    $names=@(Get-ChildItem -LiteralPath $newDir | ForEach-Object {$_.Name})
    Assert ($names.Count -eq 1 -and [StringComparer]::Ordinal.Equals($names[0],$decomposed+'.txt')) 'Nested name changed recursively'

    $p=Case 'nfd-extension'
    File $p ('file.'+$decomposed) 'extension'
    File $p $decomposed 'no extension'
    & $runner $p
    Assert ($LASTEXITCODE -eq 0) 'Extension or extensionless normalization failed'
    Assert ([IO.File]::ReadAllText((Join-Path $p ('file.'+$composed))) -eq 'extension') 'Extension not normalized'
    Assert ([IO.File]::ReadAllText((Join-Path $p $composed)) -eq 'no extension') 'Extensionless file not normalized'

    $p=Case 'nfd-wave'
    File $p ('wave'+[char]0x301c+'.txt') 'wave'
    & $runner $p
    Assert ($LASTEXITCODE -eq 0 -and [IO.File]::ReadAllText((Join-Path $p ('wave'+[char]0xff5e+'.txt'))) -eq 'wave') 'Wave dash on unsupported file not normalized'

    $p=Case 'nfd-collision'
    File $p ($composed+'.txt') 'original'; File $p ($decomposed+'.txt') 'incoming'
    & $runner $p
    Assert ($LASTEXITCODE -eq 0) 'NFD collision failed'
    Assert ([IO.File]::ReadAllText((Join-Path $p ($composed+'.txt'))) -eq 'original') 'NFC destination overwritten'
    Assert ([IO.File]::ReadAllText((Join-Path $p ($composed+'_1.txt'))) -eq 'incoming') 'NFD source lost'
    $output=& $runner $p
    Assert ($LASTEXITCODE -eq 0 -and ($output -join '') -match 'Renamed: 0') 'Normalization not idempotent'
    $p=Case 'nfd-after-rules'
    File $p ('e(tag)'+[char]0x301+'.mp4') 'joined'
    & $runner $p
    Assert ($LASTEXITCODE -eq 0 -and [IO.File]::ReadAllText((Join-Path $p ($composed+'.mp4'))) -eq 'joined') 'Rule removal left decomposed Unicode'

    $p=Case 'invalid-unicode'
    File $p ('a'+[char]0xd83d+'.zip') 'broken'; File $p 'Ｚ.zip' 'continue'
    $output=RunCaptured $p
    Assert ($LASTEXITCODE -ne 0 -and $output -match 'Renamed: 1, unchanged: 0, failed: 1') 'Invalid Unicode name stopped processing'
    Assert (Test-Path (Join-Path $p 'Z.zip')) 'Rename did not continue after invalid Unicode name'

    # 末尾ドットの名前は通常のパスでは参照できず、属性取得に失敗する。
    $p=Case 'inspect-failure'
    [IO.File]::WriteAllText('\\?\'+(Join-Path $p 'trail.'),'keep'); File $p 'Ａ.zip' 'continue'
    $output=RunCaptured $p
    Assert ($LASTEXITCODE -ne 0 -and $output -match 'Renamed: 1, unchanged: 0, failed: 1' -and $output -match 'trail\.: Cannot inspect') 'Inspection failure stopped processing or was not reported'
    Assert (Test-Path (Join-Path $p 'A.zip')) 'Rename did not continue after inspection failure'

    $p=Case 'long-path'; $long='b'*240+'.zip'
    [IO.File]::WriteAllText('\\?\'+(Join-Path $p ('(tag)'+$long)),'long'); File $p 'Ａ.zip' 'continue'
    & $runner $p
    $code=$LASTEXITCODE
    Assert (Test-Path (Join-Path $p 'A.zip')) 'Long path stopped processing'
    # OSの長いパス設定が無効な環境では、項目単位の失敗になることだけを確認する。
    if ((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem').LongPathsEnabled -eq 1) {
        Assert ($code -eq 0 -and [IO.File]::ReadAllText('\\?\'+(Join-Path $p $long)) -eq 'long') 'Long path rename failed'
    } else { Assert ($code -ne 0) 'Long path failure returned success' }

    $p=Case 'width-rules'
    Rules ("（完全版）`n【広告】`nＡＢ１`n上"+[char]0x301c+"下`nか"+[char]0x3099+"`n")
    File $p '本1（完全版）.zip' '1'; File $p '【広告】本2.zip' '2'; File $p '本3AB1.zip' '3'
    File $p ('本4上'+[char]0xff5e+'下.zip') '4'; File $p ('本5'+[char]0x304c+'.zip') '5'
    & $runner $p
    Assert ($LASTEXITCODE -eq 0) 'Width rules failed'
    foreach ($i in 1..5) { Assert ([IO.File]::ReadAllText((Join-Path $p "本$i.zip")) -eq "$i") "Width rule $i not applied" }

    $p=Case 'space-rules'
    Rules "[tag]`n-- AA --`n== B  B ==`n"
    File $p '本1-- AA --.zip' '1'; File $p '本2--  AA   --.zip' '2'; File $p '本3--　 AA　--.zip' '3'
    File $p '本4-- [tag] AA --.zip' '4'; File $p '本5== B B ==.zip' '5'; File $p '本6== B  B ==.zip' '6'
    & $runner $p
    Assert ($LASTEXITCODE -eq 0) 'Space rules failed'
    foreach ($i in 1..6) { Assert ([IO.File]::ReadAllText((Join-Path $p "本$i.zip")) -eq "$i") "Space rule $i not applied" }

    $p=Case 'trailing-dot'; Rules '(tag)'
    File $p 'Vol...zip' 'same'; File $p '(tag)Ｗ...zip' 'dots'
    & $runner $p
    Assert ($LASTEXITCODE -eq 0) 'File stem ending with dot rejected'
    Assert ([IO.File]::ReadAllText((Join-Path $p 'Vol...zip')) -eq 'same') 'Unchanged trailing-dot file changed'
    Assert ([IO.File]::ReadAllText((Join-Path $p 'W...zip')) -eq 'dots') 'Trailing-dot file not renamed'
    New-Item -ItemType Directory (Join-Path $p 'Ｄ.(tag)') | Out-Null; File $p '(tag)..zip' 'only dot'
    $output=RunCaptured $p
    Assert ($LASTEXITCODE -ne 0 -and $output -match 'Renamed: 0, unchanged: 2, failed: 2') 'Invalid dot names accepted'
    Assert ((Test-Path (Join-Path $p 'Ｄ.(tag)')) -and (Test-Path (Join-Path $p '(tag)..zip'))) 'Invalid dot names changed'

    $p=Case 'nested-rules'; Rules "[]`na b`n"
    File $p '本1[[]].zip' '1'; File $p '本2[[[]][]].zip' '2'; File $p '本3a a b b.zip' '3'
    & $runner $p
    Assert ($LASTEXITCODE -eq 0) 'Nested rules failed'
    foreach ($i in 1..3) { Assert ([IO.File]::ReadAllText((Join-Path $p "本$i.zip")) -eq "$i") "Nested rule $i not applied" }
    Write-Output 'All 22 cases passed.'
} finally {
    if ([IO.Path]::GetDirectoryName($root) -eq $PSScriptRoot) { Remove-Item -LiteralPath ('\\?\'+$root) -Recurse -Force }
}
