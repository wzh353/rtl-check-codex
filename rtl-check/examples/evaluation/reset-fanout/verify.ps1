#requires -Version 7.2
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
Push-Location -LiteralPath $PSScriptRoot
try {
    $hashes = [ordered]@{}
    function Get-ProbeText([string]$RelativePath) {
        $hashes[$RelativePath]=(Get-FileHash -LiteralPath $RelativePath).Hash
        return [IO.File]::ReadAllText((Resolve-Path -LiteralPath $RelativePath).Path)
    }
    foreach($file in 'split.sv','split.ys','split_tb.sv','split_opt.v','timing.tcl','verify.ps1') { $null=Get-ProbeText $file }
    foreach($src in 'split.sv','split_opt.v') {
        if((Get-ProbeText "$src.log") -cnotmatch '(?m)^PASS histories=4096 checks=47104\s*$'){throw "Missing simulation result for $src"}
    }
    $netlists=[ordered]@{}
    foreach($name in 'before','after'){
        $netlist=Get-ProbeText "$name.json"|ConvertFrom-Json -AsHashtable
        $m=$netlist.modules.split
        $ff=@($m.cells.Values|Where-Object type -CEQ '$adff')
        $first=$m.netnames.first.bits[0]
        $loads=@($ff|Where-Object {$_.connections.D -contains $first})
        $a=$m.netnames.release_a.bits[0]
        $b=$m.netnames.release_b.bits[0]
        $expected=if($name -ceq 'before'){2}else{1}
        if($loads.Count -ne $expected -or $ff.Count -ne 3+$expected -or ($a -eq $b) -ne ($expected -eq 1)) {throw "Unexpected merge on $name"}
        $arst=@(foreach ($lane in 0,1){
            $bit=$m.netnames.capture.bits[$lane]
            $sinks=@($ff|Where-Object {$_.connections.Q -contains $bit})
            if($sinks.Count -ne 1 -or $sinks[0].connections.ARST[0] -ne @($a,$b)[$lane]){throw "Unexpected capture sink on $name"}
            $sinks[0].connections.ARST[0]
        })
        $netlists[$name]=[ordered]@{version=$netlist.creator;firstBit=$first;firstLoads=$loads.Count;releaseBits=@($a,$b);consumerResetBits=$arst;registers=$ff.Count;file="$name.json"}
    }
    $projects=[ordered]@{}
    $configs=@(Compare-Object ((Get-ProbeText 'split.qsf') -split '\r?\n') ((Get-ProbeText 'retain.qsf') -split '\r?\n'))
    if($configs.Count -ne 1 -or $configs[0].InputObject -cne 'set_global_assignment -name REMOVE_DUPLICATE_REGISTERS OFF' -or $configs[0].SideIndicator -cne '=>'){throw 'Config mismatch'}
    $corners=@('Slow 1200mV 85C Model','Slow 1200mV 0C Model','Fast 1200mV 0C Model')
    $reports=0
    $totalRows=0
    foreach ($project in 'split','retain') {
        $null=Get-ProbeText "$project.qpf"
        $fit=Get-ProbeText "output/$project.fit.summary"
        $map=Get-ProbeText "output/$project.map.rpt"
        $net=Get-ProbeText "simulation/modelsim/$project.vo"
        $n=if($project -eq 'retain'){5}else{4}
        if($fit -notmatch 'Fitter Status : Successful' -or $fit -notmatch "Total registers : $n\b" -or
            ([regex]::Matches($net,'(?m)^dffeas ')).Count -ne $n -or
            ([regex]::Matches($net,'\.datad\(\\first~q\s*\)')).Count -ne $n-3 -or
            ($map -match 'release_b~reg0\s*;\s*Merged with release_a~reg0') -ne ($n -eq 4)){throw "Fit mismatch $project"}
        $srcs=if($project -eq 'retain'){@('release_a~reg0','release_b~reg0')}else{@('release_a~reg0','release_a~reg0')}
        $dsts=@('capture[0]~reg0','capture[1]~reg0')
        foreach($i in 0,1){
            $anchor=$net.IndexOf("dffeas \$($dsts[$i]) (")
            if($anchor -lt 0 -or !$net.Substring($anchor,245).Contains(".clrn(\$($srcs[$i])_q )")){throw "Fitted async clear mismatch on $project lane $i"}
        }
        $views=[ordered]@{}
        foreach($view in 'full','cut','tight'){
            $name="$project-$view"
            $folder="timing/$name"
            $log=Get-ProbeText "$name.log"
            if(!$log.Contains('Timing Analyzer was successful. 0 errors')){throw "Incomplete timing run $name"}
            $null=Get-ProbeText "$folder/paths.tsv"
            $rows=@(Import-Csv "$folder/paths.tsv" -Delimiter ([char]9))
            if($rows.Count -ne 12){throw "Expected two sinks across six checks at $name"}
            $expected=if($view -eq 'cut'){1}else{2}
            $checklist=@(foreach($idx in 0,1,2){foreach($op in 'recovery','removal'){
                $filtered=@($rows | Where-Object {$_.check -ceq $op -and $_.cornerId -ceq "$idx"})
                $timed=@($filtered | Where-Object kind -CEQ timed)
                if($filtered.Count -ne 2 -or $timed.Count -ne $expected){throw "Missing endpoint in $name $idx $op"}
                $lanes=@(foreach($i in 0,1){
                    $one=@($filtered|Where-Object {$_.from -ceq $srcs[$i] -and $_.to -ceq $dsts[$i]})
                    if($one.Count -ne 1){throw "Endpoint identity mismatch for $name $idx $op lane $i"}
                    $r=$one[0]
                    $kind=if($view -eq 'cut' -and $i -eq 1){'cut'}else{'timed'}
                    $report="$folder/$idx-$op-$kind.rpt"
                    if($r.kind -cne $kind -or $r.corner -cne $corners[$idx] -or $r.report -cne $report){throw "TSV $name $idx $op lane $i"}
                    $body=Get-ProbeText $report
                    if(!$body.Contains("report_timing -$op ") -or !$body.Contains($r.corner) -or $body.Contains('-false_path') -ne ($kind -eq 'cut')){throw "Native command $report"}
                    $pairs=[regex]::Matches($body,'(?m)^;\s*([+-]?\d+\.\d+)\s*;\s*(release_[ab]~reg0)\s*;\s*(capture\[\d+\]~reg0)\s*;\s*source_clk\s*;\s*source_clk\s*;')
                    $matchesForLane=@($pairs|Where-Object {$_.Groups[2].Value -ceq $r.from -and $_.Groups[3].Value -ceq $r.to})
                    if($pairs.Count -ne $expected -or $matchesForLane.Count -ne 1){throw "Report identity mismatch in $report"}
                    $physicalSlack=[double]$matchesForLane[0].Groups[1].Value
                    if(($kind -ceq 'cut' -and $r.slackNs -cne 'n/a') -or ($kind -ceq 'timed' -and [double]$r.slackNs -ne $physicalSlack)){throw "Reported slack $report"}
                    $totalRows++
                    [ordered]@{from=$r.from;to=$r.to;status=$r.kind;slackNs=if($kind -ceq 'timed'){$physicalSlack};report=$report}
                })
                $reports+=@($filtered.report |Sort-Object -Unique).Count
                $worst=($timed | Measure-Object slackNs -Minimum).Minimum
                if(($worst -lt 0) -and ($view -cne 'tight' -or $op -cne 'recovery')){throw "Unexpected negative slack in $name $idx $op"}
                [ordered]@{corner=$corners[$idx];check=$op;covered=$timed.Count;expected=2;worstTimedSlackNs=$worst;paths=$lanes}
            }})
            $mins=[ordered]@{}
            foreach($mode in 'recovery','removal'){$mins[$mode]=($checklist | Where-Object {$_.check -eq $mode} | ForEach-Object {$_.worstTimedSlackNs} | Measure-Object -Minimum).Minimum}
            if(($mins.recovery -lt 0) -ne ($view -eq 'tight')){throw "Wrong recovery result in $name"}
            $views[$view]=[ordered]@{periodNs=if($view -eq 'tight'){1}else{20};reason=if($expected -eq 1){'false_path'}elseif($mins.recovery -lt 0){'recovery_violation'}else{'covered'};worstNs=$mins;checks=$checklist;tsv="$folder/paths.tsv"}
        }
        $projects[$project]=[ordered]@{registers=$n;launchers=$srcs;consumers=$dsts;map="output/$project.map.rpt";fit="output/$project.fit.summary";fittedVerilog="simulation/modelsim/$project.vo";views=$views}
    }
    if($reports -ne 48 -or $totalRows -ne 72){throw 'Missing reports'}
    $record=[ordered]@{status='passed';scope='Same illustrative RTL. Independent Yosys and Quartus runs. TimeQuest only checks local release-to-CLRN paths, excludes raw reset timing, analog metastability, board behavior and other paths.';rtlSha256=$hashes['split.sv'];simulation=@{engines=@('Icarus RTL','Icarus Yosys opt netlist');historiesEach=4096;checksEach=47104};yosys=$netlists;tool='Quartus II 13.0.1 SP1';device='EP4CE6E22C8';corners=$corners;reports=$reports;rows=$totalRows;projects=$projects;sha256=$hashes}
    [IO.File]::WriteAllText((Join-Path $PWD 'summary.json'),($record|ConvertTo-Json -Depth 15))
    "Verified $reports native reports, $totalRows TSV paths and $($hashes.Count) file hashes."
    foreach($p in $projects.Keys){foreach($v in $projects[$p].views.Keys){$row=$projects[$p].views[$v]; "$p-$v $($row.reason) covered=$($row.checks[0].covered)/2 recovery=$($row.worstNs.recovery) removal=$($row.worstNs.removal)"}}
}finally{
    Pop-Location
}
