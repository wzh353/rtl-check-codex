#requires -Version 7.2
param(
    [string]$QuartusBin,
    [string]$Yosys,
    [string]$IcarusBin,
    [string]$OutDir = (Join-Path ([IO.Path]::GetTempPath()) ('rtl-reset-'+[guid]::NewGuid().ToString('N').Substring(0,8)))
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$work=[IO.Path]::GetFullPath($OutDir,$PWD.Path)
if(Test-Path -LiteralPath $work){throw "Use a fresh run directory. Already exists: $work"}
if(!$Yosys){$Yosys=(Get-Command -Name yosys,yowasp-yosys -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source)}
if(!$Yosys){throw 'Supply -Yosys or add yosys or yowasp-yosys to PATH.'}
if(!$IcarusBin){$IcarusBin=Split-Path -Parent (Get-Command iverilog -CommandType Application).Source}
$Yosys=(Resolve-Path -LiteralPath $Yosys).Path
$IcarusBin=(Resolve-Path -LiteralPath $IcarusBin).Path
if (!$QuartusBin) {
    $QuartusBin=if ($env:QUARTUS_ROOTDIR) { Join-Path $env:QUARTUS_ROOTDIR 'bin64' }
        else { Split-Path -Parent (Get-Command quartus_map -CommandType Application).Source }
}
$QuartusBin=(Resolve-Path -LiteralPath $QuartusBin).Path
function Invoke-Probe([string]$Tool,[string[]]$Arguments,[string]$Log){
    & $Tool @Arguments *> $Log
    if($LASTEXITCODE){throw "Failed with code $LASTEXITCODE for $Tool. See $work/$Log"}
}
$null=[IO.Directory]::CreateDirectory($work)
foreach($name in 'split.sv','split_tb.sv','split.ys','split.qsf','retain.qsf','split.qpf','retain.qpf','timing.tcl','verify.ps1') {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $work
}
Push-Location -LiteralPath $work
try {
    Invoke-Probe $Yosys @('-s','split.ys') 'split.log'
    foreach($src in 'split.sv','split_opt.v'){
        Invoke-Probe "$IcarusBin/iverilog.exe" @('-g2012','-s','split_tb','-o',"$src.vvp",$src,'split_tb.sv') "$src.compile.log"
        Invoke-Probe "$IcarusBin/vvp.exe" @("$src.vvp") "$src.log"
    }
    foreach($project in 'split','retain'){
        Invoke-Probe "$QuartusBin/quartus_map.exe" @($project) "$project-map.log"
        Invoke-Probe "$QuartusBin/quartus_fit.exe" @($project) "$project-fit.log"
        Invoke-Probe "$QuartusBin/quartus_eda.exe" @($project,'--simulation','--tool=modelsim','--format=verilog') "$project-eda.log"
        foreach($view in 'full','cut','tight'){
            Invoke-Probe "$QuartusBin/quartus_sta.exe" @('-t','timing.tcl',$project,$view) "$project-$view.log"
        }
    }
    & ./verify.ps1
    "Summary $work/summary.json"
} finally {
    Pop-Location
}
