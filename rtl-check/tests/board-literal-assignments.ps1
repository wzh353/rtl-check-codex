#requires -Version 7.2
param([string]$QuartusMap,[string]$EvidenceDir)

$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$base=if ($EvidenceDir) {[IO.Path]::GetFullPath($EvidenceDir)} else {[IO.Path]::GetTempPath()}
$root=[IO.Directory]::CreateDirectory((Join-Path $base ('board words '+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$src=Join-Path $kit 'examples/evaluation/counter'
$original=[IO.File]::ReadAllText("$src/board.qsf")
$quoted=$original.Replace('-name IO_STANDARD','-name "IO_STANDARD"')
$profilePath=Join-Path $root 'words.qsf'
$settings=@{device='EP4CE6E22C8';family='Cyclone IV E';board=@{qsf='words.qsf'}}
function Read-WordProfile([string]$Text) {
    [IO.File]::WriteAllText($profilePath,$Text)
    Read-RtlBoardProfile $profilePath $settings
}
function Confirm-RejectedProfile([string]$Text) {
    $failure=try {$null=Read-WordProfile $Text} catch {$_.Exception.Message}
    if (!$failure -or $failure -notmatch 'words\.qsf:\d+') {throw "Expected QSF rejection with a source line. Received $failure"}
}
$reverse=$original.Replace('-name IO_STANDARD "3.3-V LVCMOS" -to count[0]','-to {count[0]} "-name" "IO_STANDARD" "3.3-V LVCMOS"')
foreach ($qsf in $original,$quoted,$reverse,$quoted.Replace('-name STRATIX_DEVICE_IO_STANDARD','-name "STRATIX_DEVICE_IO_STANDARD"')) {
    $p=Read-WordProfile $qsf
    if ($p.standards['count[0]'] -cne '3.3-V LVCMOS' -or $p.defaultStandard -cne '3.3-V LVTTL' -or
        $p.assignments -cnotcontains 'set_instance_assignment -name IO_STANDARD "3.3-V LVCMOS" -to count[0]' -or
        'IO_STANDARD' -in $p.unusedQsfSettings -or 'SYSTEMVERILOG_FILE' -notin $p.unusedQsfSettings) {throw 'Lost QSF override'}
}
'PASS Preserves literal standard overrides in both option orders and reports unused source settings'
Confirm-RejectedProfile $quoted.Replace('-name DEVICE EP4CE6E22C8','-name "DEVICE" EP4CE115F29C8')
Confirm-RejectedProfile $quoted.Replace('-name FAMILY "Cyclone IV E"','"-name" "FAMILY" "Cyclone III"')
Confirm-RejectedProfile $quoted.Replace('-name "IO_STANDARD"','-name {IO_STANDARD}')
Confirm-RejectedProfile $quoted.Replace('-name DEVICE','{-name} DEVICE')
Confirm-RejectedProfile $quoted.Replace('-name "IO_STANDARD"','-name IO_STANDARD_BAD')
Confirm-RejectedProfile $quoted.Replace('-name "IO_STANDARD"','-name "IO_STANDARD" -name UNUSED')
Confirm-RejectedProfile $quoted.Replace('-name DEVICE','-section_id top -name DEVICE')
Confirm-RejectedProfile $quoted.Replace('-name DEVICE','-option DEVICE')
'PASS Refuses a wrong family or device and ambiguous, malformed or unsupported field names'
foreach ($line in @(
    'set_instance_assignment -name "IO_STANDARD" "3.3-V LVTTL" -to count[0]',
    'set_instance_assignment -name LOCATION PIN_70 -to count[0]',
    'set_global_assignment -name IO_STANDARD "2.5 V"',
    'set_location_assignment pin_71 -to fictitious',
    'set_location_assignment PIN_73 -to count[0]',
    'set_instance_assignment -name $setting "3.3-V LVTTL" -to clk',
    'set_instance_assignment -name IO_STANDARD "2.5 V" -to clk -disable',
    'set_global_assignment -name "DEVICE" EP4CE6E22C8 -name "FAMILY" "Cyclone IV E"'
)) { Confirm-RejectedProfile ($quoted+[char]10+$line) }
'PASS Rejects duplicate pins, repeated overrides, alternate locations, dynamic names and unhandled scopes'
$comment=Read-WordProfile ($quoted+[char]10+'set_global_assignment -name VERILOG_FILE "sub dir/x.sv" # -name "IO_STANDARD"')
if ('VERILOG_FILE' -notin $comment.unusedQsfSettings -or $comment.standards.get_Count() -ne 1) {throw 'Invalid handling of comments'}
'PASS A comment cannot change the assignment type'
if (!$QuartusMap) {
    try {$QuartusMap=Find-RtlQuartusMap ''} catch {Write-Host 'SKIP Provide -QuartusMap for native board checks.';return}
}
function Invoke-BoardWords([string]$Name,[string]$Text,[int]$Expected) {
    $dir=[IO.Directory]::CreateDirectory("$root/$Name").FullName
    Copy-Item -LiteralPath "$src/counter.sv" -Destination $dir
    $cfg=@{top='counter';sources=@('counter.sv');synthesis=@{top='counter';device=$settings.device;family=$settings.family
        executable=$QuartusMap;board=@{qsf='board.qsf'}}}
    [IO.File]::WriteAllText("$dir/board.qsf",$Text)
    [IO.File]::WriteAllText("$dir/rtlcheck.json",($cfg|ConvertTo-Json -Depth 8))
    $raw=& ([Environment]::ProcessPath) -NoProfile -File "$kit/rtl-check.ps1" check -Config "$dir/rtlcheck.json" -OutDir "$dir/out" -Json -TimeoutSeconds 120
    $exit=$LASTEXITCODE
    $run=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable -Depth 60
    if ($exit -ne $Expected -or $run.initial.stage -ne 'fit' -or $run.initial.fit.process.exitCode -ne 0 -or
        $Text -cne [IO.File]::ReadAllText("$dir/board.qsf")) {throw "Unexpected fit $Name $($run.error) $($run.initial.diagnostic)"}
    $run.initial.fit
}
$good=Invoke-BoardWords 'quoted' $quoted 0
if (!$good.board.complete -or $good.board.pins['count[0]'].ioStandard -cne '3.3-V LVCMOS' -or
    $good.board.pins['count[1]'].ioStandard -cne '3.3-V LVTTL' -or $good.board.matchedPinCount -ne 11) {throw 'Quoted standard did not reach the physical pin'}
'PASS Native Fitter confirms the quoted override at count[0] independently of the default'
$bad=Invoke-BoardWords 'unused-target' $quoted.Replace('LVCMOS" -to count[0]','LVCMOS" -to absent') 1
if ($bad.reason -cne 'board_mismatch' -or $bad.board.complete -or
    @($bad.board.mismatches | Where-Object {$_.kind -ceq 'missing_io_target' -and $_.port -ceq 'absent'}).Count -ne 1) {
    throw 'Missing override target must fail despite a successful native fit'
}
'PASS A native fit with an ignored target cannot certify the board'
Write-Host "Evidence: $root"
