param(
  [ValidateSet('apply','remove')][string]$Mode = 'apply',
  [string]$GameRoot = '',
  [switch]$NoPrompt
)
# 건담무쌍 스페셜 (ガンダム無双 Special, PS2 SLPM-66940) 한글패치 적용/제거 스크립트 (Windows PowerShell 5.1 이상)
# 본 한글패치는 개인이 제작한 비공식·비상업적 팬 한글패치입니다. / by Yonggary6425
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$cfg = Get-Content -LiteralPath (Join-Path $here 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$XD = Join-Path $here 'xdelta3.exe'
$TMP = $null

function Say([string]$m, [string]$c = 'Gray') { Write-Host $m -ForegroundColor $c }
function Sha([string]$p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLowerInvariant() }
function CleanupTmp { if ($TMP -and (Test-Path -LiteralPath $TMP)) { Remove-Item -LiteralPath $TMP -Recurse -Force -ErrorAction SilentlyContinue } }
function NewTmp([string]$base) {
  $script:TMP = Join-Path $base ('_hanpatch_tmp_' + $cfg.titleId)
  if (Test-Path -LiteralPath $TMP) { Remove-Item -LiteralPath $TMP -Recurse -Force }
  New-Item -ItemType Directory -Force -Path $TMP | Out-Null
}
function NeedSpace([string]$path, [int64]$bytes) {
  $drive = New-Object System.IO.DriveInfo ([System.IO.Path]::GetPathRoot([System.IO.Path]::GetFullPath($path)))
  if ($drive.AvailableFreeSpace -lt $bytes) { throw ('디스크 여유 공간이 부족합니다. 필요: 약 ' + [Math]::Round($bytes / 1GB, 1) + 'GB (' + $drive.Name + ')') }
}
# 원본 + 차이(xdelta) -> 한글판 파일, 해시 확인
function XdApply([string]$src, [object]$f, [string]$out) {
  if (-not (Test-Path -LiteralPath $XD)) { throw 'xdelta3.exe가 없습니다. 압축을 다시 풀어 주세요.' }
  $delta = Join-Path $here ('delta\' + $f.delta)
  $o = & $XD -d -f -B 1073741824 -s $src $delta $out 2>&1
  if ($LASTEXITCODE -ne 0) { throw ('원본 데이터가 달라 한글 데이터를 만들 수 없습니다(xdelta): ' + $f.dst + ' ' + ($o -join ' ')) }
  if ((Get-Item -LiteralPath $out).Length -ne [int64]$f.size -or (Sha $out) -ne $f.sha256) { throw ('만든 파일이 한글판과 다릅니다: ' + $f.dst) }
}
function IsGameRoot([string]$p) { return ($p -and (Test-Path -LiteralPath (Join-Path $p 'LINKDATA.BNS')) -and (Test-Path -LiteralPath (Join-Path $p 'SYSTEM.CNF'))) }
function IsIso([string]$p) { return ($p -and $p.ToLowerInvariant().EndsWith('.iso') -and (Test-Path -LiteralPath $p -PathType Leaf)) }
function ResolveTarget([string]$g) {
  $g = $g.Trim().Trim('"').TrimEnd('\')
  if (IsIso $g) { return $g }
  if (IsGameRoot $g) { return $g }
  return $null
}
function FindGameRoot {
  if ($GameRoot) {
    $r = ResolveTarget $GameRoot
    if ($r) { return $r }
    throw "ISO 파일이나 게임 폴더가 아닙니다: $GameRoot`n(.iso 파일 또는 SYSTEM.CNF·LINKDATA.BNS가 들어 있는 폴더를 지정하세요)"
  }
  $p = Split-Path -Parent (Split-Path -Parent $here)
  for ($k = 0; $k -lt 3 -and $p; $k++) { if (IsGameRoot $p) { return $p }; $p = Split-Path -Parent $p }
  if ($NoPrompt) { throw 'ISO 파일이나 게임 폴더를 찾지 못했습니다.' }
  Say ''
  Say 'ISO 파일(또는 게임 폴더)을 이 창에 끌어다 놓고 Enter를 누르세요.' 'Yellow'
  $in = Read-Host '(그냥 Enter를 누르면 파일 선택 창이 뜹니다)'
  if ($in.Trim()) { $r = ResolveTarget $in; if ($r) { return $r }; throw "ISO 파일이나 게임 폴더가 아닙니다: $in" }
  try {
    Add-Type -AssemblyName System.Windows.Forms
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = $cfg.name + ' ISO 파일을 선택하세요.'; $dlg.Filter = 'ISO 파일 (*.iso)|*.iso'
    if ($dlg.ShowDialog() -eq 'OK' -and (IsIso $dlg.FileName)) { return $dlg.FileName }
  } catch { }
  throw 'ISO 파일을 찾지 못했습니다. .iso 파일을 지정하세요.'
}

# ================================================================ ISO
function U32LE([byte[]]$b, [int]$o) { return [uint32]([BitConverter]::ToUInt32($b, $o)) }
function Both32([uint32]$v) { $le = [BitConverter]::GetBytes($v); $be = [BitConverter]::GetBytes($v); [Array]::Reverse($be); return ,([byte[]]($le + $be)) }
function ReadAt($fs, [int64]$pos, [int]$n) { $b = New-Object byte[] $n; $fs.Position = $pos; $got = 0; while ($got -lt $n) { $r = $fs.Read($b, $got, $n - $got); if ($r -le 0) { throw 'ISO 파일이 손상되었습니다(길이 부족).' }; $got += $r }; return ,$b }
function WriteAt($fs, [int64]$pos, [byte[]]$b) { $fs.Position = $pos; $fs.Write($b, 0, $b.Length) }
function CopyRange($src, $dst, [int64]$from, [int64]$len, [int64]$to) {
  $buf = New-Object byte[] (16MB); $src.Position = $from; $dst.Position = $to; $left = $len
  while ($left -gt 0) { $n = $src.Read($buf, 0, [int][Math]::Min([int64]$buf.Length, [int64]$left)); if ($n -le 0) { throw 'ISO를 읽을 수 없습니다.' }; $dst.Write($buf, 0, $n); $left -= $n }
}
function ReadTree($fs) {
  $pvd = ReadAt $fs (16 * 2048) 2048
  if ([System.Text.Encoding]::ASCII.GetString($pvd, 1, 5) -ne 'CD001' -or $pvd[0] -ne 1) { throw 'ISO9660 형식이 아닙니다.' }
  $files = @{}
  $stack = New-Object System.Collections.Stack; $stack.Push(@([int64](U32LE $pvd 158), [int64](U32LE $pvd 166), '')); $seen = @{}
  while ($stack.Count -gt 0) {
    $it = $stack.Pop(); $lba = [int64]$it[0]; $size = [int64]$it[1]; $path = $it[2]
    if ($seen.ContainsKey($lba)) { continue }; $seen[$lba] = 1
    if ($size -le 0 -or $size -gt 16MB) { throw '디렉터리 정보를 읽을 수 없습니다.' }
    $b = ReadAt $fs ($lba * 2048) ([int]$size); $o = 0
    while ($o -lt $size) {
      $len = [int]$b[$o]
      if ($len -eq 0) { $o = [int]([Math]::Floor($o / 2048) + 1) * 2048; continue }
      $nl = [int]$b[$o + 32]
      if (-not ($nl -eq 1 -and $b[$o + 33] -le 1)) {
        $name = [System.Text.Encoding]::ASCII.GetString($b, $o + 33, $nl); $sc = $name.IndexOf(';'); if ($sc -ge 0) { $name = $name.Substring(0, $sc) }
        $full = if ($path) { $path + '/' + $name } else { $name }
        if ($b[$o + 25] -band 2) { $stack.Push(@([int64](U32LE $b ($o + 2)), [int64](U32LE $b ($o + 10)), $full)) }
        else { $files[$full.ToUpperInvariant()] = [pscustomobject]@{ lba = [int64](U32LE $b ($o + 2)); size = [int64](U32LE $b ($o + 10)); rec = ($lba * 2048 + $o); multi = ($b[$o + 25] -band 0x80) } }
      }
      $o += $len
    }
  }
  return $files
}
function PatchIso([string]$isoPath) {
  Say "ISO 파일: $isoPath"
  $outPath = Join-Path (Split-Path -Parent $isoPath) ([System.IO.Path]::GetFileNameWithoutExtension($isoPath) + '_KOR.iso')
  if ($Mode -eq 'remove') {
    Say 'ISO 패치는 원본 ISO를 건드리지 않고 새 ISO(_KOR.iso)를 만드는 방식입니다.' 'Yellow'
    Say '한글패치를 지우려면 _KOR.iso 파일을 삭제하고 원본 ISO를 그대로 쓰면 됩니다.' 'Yellow'
    return
  }
  if ([System.IO.Path]::GetFileNameWithoutExtension($isoPath).EndsWith('_KOR')) { throw '이미 한글패치로 만든 ISO입니다. 원본 ISO를 지정하세요.' }
  if (Test-Path -LiteralPath $outPath) { throw ('이미 같은 이름의 한글판 ISO가 있습니다. 지우거나 옮긴 뒤 다시 실행하세요: ' + $outPath) }
  Say 'ISO 확인 중...'
  $src = [System.IO.File]::Open($isoPath, 'Open', 'Read', 'Read')
  $ok = $false
  try {
    $T = ReadTree $src
    $cnf = $T['SYSTEM.CNF']; if (-not $cnf) { throw 'PS2 게임 ISO가 아닙니다(SYSTEM.CNF 없음).' }
    $txt = [System.Text.Encoding]::ASCII.GetString((ReadAt $src ($cnf.lba * 2048) ([int]$cnf.size)))
    if ($txt -notmatch [regex]::Escape($cfg.bootName)) { throw ('이 패치가 지원하는 게임(' + $cfg.titleId + ')의 ISO가 아닙니다.') }
    NeedSpace $outPath ([int64]$src.Length + 1GB)
    NewTmp (Split-Path -Parent $outPath)
    $made = @{}
    foreach ($f in $cfg.files) {
      $rec = $T[$f.dst.ToUpperInvariant()]
      if (-not $rec) { throw ('ISO에서 ' + $f.dst + ' 을(를) 찾지 못했습니다.') }
      if ($rec.multi) { throw ('지원하지 않는 ISO 구조입니다(' + $f.dst + ').') }
      if ([int64]$rec.size -ne [int64]$f.origSize) { throw ('원본 ' + $f.dst + ' 크기가 다릅니다. 지원하지 않는 판본이거나 수정된 ISO입니다.') }
      $orig = Join-Path $TMP ('orig_' + $f.dst)
      $os = [System.IO.File]::Open($orig, 'Create', 'ReadWrite', 'None')
      try { CopyRange $src $os ($rec.lba * 2048) $rec.size 0 } finally { $os.Dispose() }
      Say ('  확인: ' + $f.dst)
      if ((Sha $orig) -ne $f.origSha) { throw ('원본 ' + $f.dst + ' 이(가) 달라 한글판을 만들 수 없습니다. 수정되지 않은 원본 ISO가 필요합니다.') }
      $out = Join-Path $TMP ('new_' + $f.dst)
      Say ('  한글 데이터 만드는 중: ' + $f.dst)
      XdApply $orig $f $out
      Remove-Item -LiteralPath $orig -Force
      $room = [int64]([Math]::Ceiling($rec.size / 2048.0)) * 2048
      if ([int64]$f.size -gt $room) { throw ('지원하지 않는 ISO 구조입니다(' + $f.dst + ' 공간 부족).') }
      $made[$f.dst] = @{ file = $out; rec = $rec; room = $room }
    }
    Say "새 ISO를 만드는 중: $outPath"
    Say '(원본 ISO는 그대로 둡니다. 몇 분 걸릴 수 있습니다)'
    $dst = [System.IO.File]::Open($outPath, 'CreateNew', 'ReadWrite', 'None')
    try {
      CopyRange $src $dst 0 $src.Length 0
      foreach ($k in $made.Keys) {
        $m = $made[$k]; $data = [System.IO.File]::ReadAllBytes($m.file)
        WriteAt $dst ($m.rec.lba * 2048) $data
        if ($m.room -gt $data.Length) { WriteAt $dst ($m.rec.lba * 2048 + $data.Length) (New-Object byte[] ([int]($m.room - $data.Length))) }
        WriteAt $dst ($m.rec.rec + 10) (Both32 ([uint32]$data.Length))
        Say ('  교체: ' + $k)
      }
      $dst.Flush(); $ok = $true
    } finally {
      $dst.Dispose()
      if (-not $ok -and (Test-Path -LiteralPath $outPath)) { Remove-Item -LiteralPath $outPath -Force }
    }
  } finally { $src.Dispose(); CleanupTmp }
  Say ''
  Say '한글패치 ISO 생성 완료!' 'Green'
  Say ('새 ISO: ' + $outPath) 'Green'
  Say '원본 ISO는 바뀌지 않았습니다. 새 ISO로 게임을 실행하세요.'
}

# ================================================================ 시작
Say '============================================================' 'Cyan'
Say (' ' + $cfg.name + ' 한글패치 ' + $cfg.version + ' (xdelta)') 'Cyan'
Say ' 본 한글패치는 개인이 제작한 비공식·비상업적 팬 한글패치입니다.' 'Cyan'
Say ' by Yonggary6425 (용가리)' 'Cyan'
Say '============================================================' 'Cyan'
Say '에뮬레이터(PCSX2)에서 게임을 끈 상태에서 진행하세요.' 'Yellow'

$root = FindGameRoot
try {
  if (IsIso $root) { PatchIso $root; return }
  Say "게임 폴더: $root"
  $bk = Join-Path $root ('_hanpatch_backup_' + $cfg.titleId)
  $statePath = Join-Path $bk 'state.json'
  $cnf = [System.IO.File]::ReadAllText((Join-Path $root 'SYSTEM.CNF'))
  if ($cnf -notmatch [regex]::Escape($cfg.bootName)) { throw ('이 패치가 지원하는 게임(' + $cfg.titleId + ')이 아닙니다.') }

  if ($Mode -eq 'remove') {
    if (-not (Test-Path -LiteralPath $statePath)) { throw '이 패치로 적용한 기록(_hanpatch_backup 폴더)이 없습니다. 제거할 것이 없습니다.' }
    foreach ($f in $cfg.files) {
      $saved = Join-Path $bk $f.dst; $p = Join-Path $root $f.dst
      if (Test-Path -LiteralPath $saved) { if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }; Move-Item -LiteralPath $saved -Destination $p; Say ('  복원: ' + $f.dst) }
      else { Say ('  원본 백업이 없어 그대로 둡니다: ' + $f.dst) 'DarkYellow' }
    }
    Remove-Item -LiteralPath $bk -Recurse -Force
    Say ''
    Say '한글패치를 제거하고 원본 상태로 되돌렸습니다.' 'Green'
    return
  }

  if (Test-Path -LiteralPath $statePath) {
    Say '이전에 적용한 기록이 있어 원본 기준으로 다시 적용합니다.'
  } else {
    Say '원본 파일 확인 중...'
    foreach ($f in $cfg.files) {
      $p = Join-Path $root $f.dst
      if (-not (Test-Path -LiteralPath $p)) { throw ('원본 ' + $f.dst + ' 이(가) 없습니다.') }
      $h = Sha $p
      if ($h -eq $f.sha256) { throw ('이미 한글판으로 바뀐 파일이 있습니다(' + $f.dst + '). 원본 게임 파일로 되돌린 뒤 다시 실행하세요.') }
      if ($h -ne $f.origSha) { throw ('원본 ' + $f.dst + ' 이(가) 아닙니다. 다른 한글패치나 수정이 적용된 상태입니다. 원본 게임 파일로 되돌린 뒤 다시 실행하세요.') }
    }
    New-Item -ItemType Directory -Force -Path $bk | Out-Null
    foreach ($f in $cfg.files) { Move-Item -LiteralPath (Join-Path $root $f.dst) -Destination (Join-Path $bk $f.dst) }
    [pscustomobject]@{ version = $cfg.version } | ConvertTo-Json | Set-Content -LiteralPath $statePath -Encoding UTF8
  }
  NeedSpace $root 1GB
  NewTmp $root
  try {
    foreach ($f in $cfg.files) {
      $saved = Join-Path $bk $f.dst; $p = Join-Path $root $f.dst
      Say ('  한글 데이터 만드는 중: ' + $f.dst)
      $tmpOut = Join-Path $TMP ('new_' + $f.dst)
      XdApply $saved $f $tmpOut
      if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }
      Move-Item -LiteralPath $tmpOut -Destination $p
      Say ('  교체: ' + $f.dst)
    }
  } catch {
    foreach ($f in $cfg.files) {
      $saved = Join-Path $bk $f.dst; $p = Join-Path $root $f.dst
      if (Test-Path -LiteralPath $saved) { if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }; Move-Item -LiteralPath $saved -Destination $p }
    }
    Remove-Item -LiteralPath $bk -Recurse -Force -ErrorAction SilentlyContinue
    throw
  }
  Say ''
  Say '한글패치 적용 완료!' 'Green'
  Say ('원본 백업 폴더: ' + $bk + '  (지우지 마세요. 제거할 때 필요합니다)')
  Say '폴더로 패치한 경우 PCSX2에서 쓰려면 이 폴더로 ISO를 다시 만들어야 합니다. ISO 파일에 바로 적용하는 것을 권장합니다.' 'Yellow'
} finally { CleanupTmp }
