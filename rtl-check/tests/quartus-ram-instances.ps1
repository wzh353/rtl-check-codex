#requires -Version 7.2
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')

$root = [IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('rtl-ram-instances-' + [guid]::NewGuid().ToString('N')))).FullName
$header = '; Name ; Type ; Mode ; Clock Mode ; Port B Width ; Implementation Port A Depth ; Implementation Port A Width ; Implementation Port B Depth ; Implementation Port B Width ; Mixed Width RDW Mode ;'
$name = 'top:parent|altsyncram:storage|altsyncram_rqh1:auto_generated|ALTSYNCRAM'
$prefix = 'top:parent|altsyncram:storage'
$row = "; $name ; M9K ; Simple Dual Port ; Single Clock ; 36 ; 256 ; 8 ; 64 ; 32 ; Old data ;"
$policy = [ordered]@{type='M9K'; mode='Simple Dual Port'; clockMode='Single Clock';
    portADepth=256; portAWidth=8; portBDepth=64; portBWidth=32; mixedPortReadDuringWrite='Old data'}
$limits = Read-RtlQuartusRamInstances ([ordered]@{ $prefix=$policy })
$border = '+--------------------+------+--+'
$pass = 0

function Test-Panel([string]$Title, [string[]]$Lines, $Requirements, [string]$Status, [scriptblock]$Assert) {
    $path = Join-Path $root 'report.fit.rpt'
    [IO.File]::WriteAllLines($path, $Lines)
    $fit = @{status='passed'; reason=$null; diagnostic=$null; reportPath=$path; process=@{stdout=$path; stderr=$path}}
    Add-RtlQuartusRamInstanceEvidence $fit $Requirements
    if ($fit.status -cne $Status -or -not (& $Assert $fit)) {
        throw "$Title failed. $($fit.reason) $($fit.diagnostic)"
    }
    $script:pass++
    Write-Host "PASS $Title"
}

try {
    $panel = @('; Fitter RAM Summary ;', $border, $header, $border, $row, $border, '')
    Test-Panel 'Uses implemented widths and keeps full native row identity and digest' $panel $limits 'passed' {
        param($fit)
        $evidence = $fit.ramInstances
        $mem = $evidence.instances[0]
        $evidence.status -ceq 'passed' -and $evidence.panelLine -eq 1 -and $mem.line -eq 5 -and
            $mem.text -ceq $row -and $mem.selector -ceq $prefix -and $mem.name -ceq $name -and
            $mem.values.portBWidth -eq 32 -and $mem.values.portADepth -eq 256 -and
            $evidence.reportSha256 -ceq (Get-FileHash -LiteralPath $fit.reportPath).Hash -and $evidence.mismatches.Count -eq 0
    }
    $shadow = $row.Replace('altsyncram:storage|', 'altsyncram:storage_shadow|')
    $reordered = @('; Fitter RAM Summary ;', $border, '; Mixed Width RDW Mode ; Implementation Port B Width ; Name ;',
        $border, "; Old data ; 32 ; $name ;", $border, '')
    $one = Read-RtlQuartusRamInstances ([ordered]@{ $name=@{portBWidth=32; mixedPortReadDuringWrite='Old data'} })
    Test-Panel 'Reads a complete name with reordered columns and a partial contract' $reordered $one 'passed' {
        param($fit)
        $fit.ramInstances.instances[0].values.portBWidth -eq 32
    }
    $siblings = @('; Fitter RAM Summary ;', $border, $header, $border, $shadow, $row, $border, '')
    Test-Panel 'Matches the prefix at a hierarchy separator' $siblings $limits 'passed' {
        param($fit)
        $fit.ramInstances.instances.Count -eq 1 -and $fit.ramInstances.instances[0].line -eq 6
    }
    $two = Read-RtlQuartusRamInstances ([ordered]@{ $prefix=@{portBWidth=32}; ($prefix+'_shadow')=@{portAWidth=8} })
    Test-Panel 'Checks separate RAM instances in one report' $siblings $two 'passed' {
        param($fit)
        $fit.ramInstances.instances.Count -eq 2 -and $fit.ramInstances.instances[1].values.portAWidth -eq 8
    }
    $faultRow = $row.Replace('rqh1:auto_generated', 'iuh1:auto_generated').Replace('Single Clock','Dual Clocks').Replace('Old data',"Don't care")
    $fault = @('; Fitter RAM Summary ;', $border, $header, $border, $faultRow, $border, '')
    Test-Panel 'Returns repairable clock and collision mismatches when the generated name changes' $fault $limits 'failed' {
        param($fit)
        $mismatches = $fit.ramInstances.mismatches
        $fit.reason -ceq 'ram_instance_mismatch' -and $mismatches.Count -eq 2 -and
            $mismatches[0].field -ceq 'clockMode' -and $mismatches[0].expected -ceq 'Single Clock' -and
            $mismatches[1].field -ceq 'mixedPortReadDuringWrite' -and $mismatches[1].actual -ceq "Don't care" -and
            $mismatches[1].line -eq 5 -and $fit.diagnostic.Contains("Don't care")
    }
    $geometry = @('; Fitter RAM Summary ;', $border, $header, $border, ($row.Replace('; 32 ;', '; 16 ;')), $border, '')
    Test-Panel 'Returns the actual implemented port width on a mismatch' $geometry $limits 'failed' {
        param($fit)
        $mismatch = $fit.ramInstances.mismatches[0]
        $fit.reason -ceq 'ram_instance_mismatch' -and $mismatch.field -ceq 'portBWidth' -and
            $mismatch.expected -eq 32 -and $mismatch.actual -eq 16
    }
    $absentPort = @('; Fitter RAM Summary ;', $border, $header, $border, ($row.Replace('; 32 ;', '; 0 ;')), $border, '')
    Test-Panel 'Reports an explicit zero width as a measured mismatch' $absentPort $limits 'failed' {
        param($fit)
        $fit.reason -ceq 'ram_instance_mismatch' -and $fit.ramInstances.mismatches[0].actual -eq 0
    }
    $large = @('; Fitter RAM Summary ;', $border, '; Name ; Implementation Port A Depth ;', $border,
        "; $name ; 1,024 ;", $border, '')
    $largeLimit = Read-RtlQuartusRamInstances ([ordered]@{ $prefix=@{portADepth=1024} })
    Test-Panel 'Parses grouped native depth as an integer' $large $largeLimit 'passed' {
        param($fit)
        $fit.ramInstances.instances[0].values.portADepth -eq 1024
    }

    $missingName = Read-RtlQuartusRamInstances ([ordered]@{ ($prefix.ToUpperInvariant())=@{portBWidth=32} })
    $parent = Read-RtlQuartusRamInstances @{ 'top:parent'=@{portBWidth=32} }
    $duplicateMatch = Read-RtlQuartusRamInstances ([ordered]@{ $prefix=@{portAWidth=8}; $name=@{portBWidth=32} })
    foreach ($item in @(
        @{title='Reports a missing case-sensitive name as incomplete evidence'; lines=$panel; config=$missingName},
        @{title='Rejects a prefix selecting two physical memories'; lines=$siblings; config=$parent},
        @{title='Rejects two contracts selecting one physical row'; lines=$panel; config=$duplicateMatch},
        @{title='Rejects duplicate Fitter RAM Summary panels'; lines=($panel + $panel); config=$limits},
        @{title='Rejects a row from another Fitter panel'; lines=($panel -replace 'Fitter RAM Summary','Other RAM Summary'); config=$limits},
        @{title='Rejects an incomplete table'; lines=$panel[0..4]; config=$limits},
        @{title='Rejects a missing implemented-width column'; lines=($panel -replace 'Implementation Port B Width','Other Width'); config=$limits},
        @{title='Rejects a repeated native column'; lines=($panel -replace 'Port B Width ; Implementation Port A Depth','Type ; Implementation Port A Depth'); config=$limits},
        @{title='Rejects a partially numeric implemented width'; lines=($panel -replace '; 32 ; Old data','; 32x ; Old data'); config=$limits},
        @{title='Rejects a malformed row with too few columns'; lines=($panel -replace '; 32 ; Old data','; Old data'); config=$limits}
    )) {
        Test-Panel $item.title $item.lines $item.config 'error' {
            param($fit)
            $fit.reason -ceq 'unrecognized_ram_instances' -and -not [string]::IsNullOrWhiteSpace($fit.diagnostic)
        }
    }

    foreach ($wrong in @(
        @{}, @{mem=@{}}, @{mem=@{clockMode=$null}}, @{mem=@{mode='  '}}, @{mem=@{portBWidth='32'}},
        @{mem=@{portADepth=-1}}, @{mem=@{portBWidth=$true}}, @{mem=@{portBDepth=4.25}},
        @{'mem|'=@{mode='Simple Dual Port'}}, @{'mem;bad'=@{portBWidth=32}}, @{mem=@{portBSize=32}}
    )) {
        $blocked = $false
        try { $null = Read-RtlQuartusRamInstances $wrong } catch { $blocked = $_.Exception.Message -match 'synthesis\.ramInstances' }
        if (-not $blocked) { throw 'An invalid RAM instance contract was accepted.' }
    }
    $pass++
    Write-Host 'PASS Rejects invalid RAM instance contracts at load time'
    $blocked = $false
    try {
        $null = Read-RtlSynthesisSettings $root @{top='ram'; engine='gowin'; device='GW1N-9'; ramInstances=@{mem=@{portBWidth=32}}}
    } catch { $blocked = $_.Exception.Message -match 'synthesis\.ramInstances requires Quartus' }
    if (-not $blocked) { throw 'A vendor without Fitter RAM Summary support accepted the contract.' }
    $pass++
    Write-Host 'PASS Restricts the contract to the Quartus engine'
    Write-Host "All $pass Quartus RAM instance report checks passed."
}
finally {
    if ([IO.Path]::GetDirectoryName($root) -eq [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/') -and
        [IO.Path]::GetFileName($root) -match '^rtl-ram-instances-[0-9a-f]{32}$') { [IO.Directory]::Delete($root, $true) }
}
