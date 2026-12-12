function Write-RtlFormalCoverPrefixModel($Formal, $Jobs, [string]$Mask, [string]$Path) {
    $model=[IO.File]::ReadAllText($Formal.proofModel) | ConvertFrom-Json -AsHashtable
    $module=$model.modules[($Formal['modelTop'] ?? $Formal.top)]
    $bit=(Get-RtlFormalLastBit $module)+1
    $maskBits=@($bit)
    $module.ports[$Mask]=@{direction='input';bits=$maskBits}
    $module.netnames[$Mask]=@{hide_name=0;bits=$maskBits;attributes=@{}}
    foreach ($job in $Jobs) {
        $hit=$module.ports[$job.cover.signal].bits
        $bit++
        Add-RtlFormalAndPort $module ($job.signal+'_and') $job.signal $bit $hit $maskBits @{}
    }
    [IO.File]::WriteAllText($Path,($model|ConvertTo-Json -Depth 80))
}

function Get-RtlFormalCoverMask([string]$Mask, [int]$Through, [int]$Depth) {
    # This input fans out only to diagnostic AND gates. All DUT assumptions
    # stay active for the full horizon, including after the observation window.
    if ($Through -le $Depth-$Through) {
        $first=1; $last=$Through; $inside=1; $default=0
    } else {
        $first=$Through+1; $last=$Depth; $inside=0; $default=1
    }
    $argsText = [Text.StringBuilder]::new("-set $Mask $default")
    for ($i=$first; $i -le $last; $i++) { $null=$argsText.Append(" -set-at $i $Mask $inside") }
    $argsText.ToString()
}

function Invoke-RtlFormalCoverRound($Run, [string]$Name, [string]$Model, $Queries) {
    Assert-RtlCheckActive
    $script="$($Run.folder)/$Name.ys"
    $commands=@("read_json $Model") + @(foreach ($q in $Queries) { "log $($Run.tag) $($q.id)"; $q.command })
    $path=Join-Path $Run.work $script
    [IO.File]::WriteAllLines($path,[string[]]$commands)
    $remaining=$Run.timeout-[int][Math]::Floor($Run.timer.Elapsed.TotalSeconds)
    if ($remaining -lt 1) { throw 'Earliest cover analysis exceeded its time limit.' }
    $process=Invoke-RtlFormalScript $Run.executable $script $Run.work (Join-Path $Run.directory $Name) $remaining
    $Run.processes.Add($process)
    if ($process.timedOut -or $process.exitCode -ne 0) { throw "Yosys could not complete earliest cover query '$Name'." }
    $results=Read-RtlFormalQueries $process.stdout $Run.tag @($Queries|ForEach-Object {$_.id})
    if (!$results) { throw "Incomplete earliest cover solver output for '$Name'." }
    @{results=$results;script=$path;log=$process.stdout}
}

function Add-RtlEarliestFormalCovers($Settings, $Formal, $Ports, $PortNames, [int]$TimeoutSeconds) {
    $search=[ordered]@{status='inconclusive';depth=$Formal.depth;proofModel=$Formal.proofModel;proofModelSha256=$Formal.proofModelSha256;
        searchModel=$null;searchModelSha256=$null;processes=@();diagnostic=$null}
    $Formal.earliestCoverSearch=$search
    $jobs=@(foreach ($cover in $Formal.covers) {
        if ($cover.id -cnotin $Settings.earliestCovers) { continue }
        $evidence=[ordered]@{status='inconclusive';step=$null;provedThroughStep=$null;prefixProof=$null;
            queries=@();witnessPath=$null;witnessSha256=$null;stepsPath=$null;vcdPath=$null}
        $cover.earliest=$evidence
        if ($cover.reached -eq $false) {
            $evidence.status='unreached'; $evidence.provedThroughStep=$Formal.depth
            $evidence.prefixProof=@{throughStep=$Formal.depth;query=$cover.query;log=$Formal.process.stdout}
        } elseif ($cover.reached -eq $true) {
            @{cover=$cover;lower=0;upper=[int]$cover.witnessStep;signal=$cover.signal+'_prefix';witness=$cover}
        }
    })
    $work=[IO.Path]::GetDirectoryName($Formal.proofModel)
    $suffix=[guid]::NewGuid().ToString('N').Substring(0,12)
    $tag='rtlcheck_min_'+$suffix
    $mask=$tag+'_window'
    $folder='min-'+$suffix
    $run=@{work=$work;folder=$folder;directory=(Join-Path $work $folder);tag=$tag;timeout=$TimeoutSeconds;
        executable=$Settings.executable;timer=[Diagnostics.Stopwatch]::StartNew();processes=[Collections.Generic.List[object]]::new()}
    try {
        if ((Get-FileHash -LiteralPath $Formal.proofModel).Hash -cne $search.proofModelSha256) { throw 'The original formal proof model changed.' }
        $pending=@($jobs | Where-Object {$_.upper -gt 1})
        if ($pending.Count) {
            $null=[IO.Directory]::CreateDirectory($run.directory)
            $search.searchModel=Join-Path $run.directory 'prefix.json'
            Write-RtlFormalCoverPrefixModel $Formal $pending $mask $search.searchModel
            $search.searchModelSha256=(Get-FileHash -LiteralPath $search.searchModel).Hash
        }
        $sat="sat -seq $($Formal.depth) -set-assumes"
        $round=0
        while ($pending.Count) {
            $queries=@(foreach ($job in $pending) {
                $job.mid=$job.lower+[int][Math]::Floor(($job.upper-$job.lower)/2)
                $domain=Get-RtlFormalCoverMask $mask $job.mid $Formal.depth
                @{id=$job.cover.query;command="$sat $domain -prove $($job.signal) 0"}
            })
            $round++
            $answer=Invoke-RtlFormalCoverRound $run "prefix-$round" "$folder/prefix.json" $queries
            foreach ($job in $pending) {
                $id=$job.cover.query
                $query=[ordered]@{throughStep=$job.mid;query=$id;outcome=$answer.results[$id];script=$answer.script;log=$answer.log}
                $job.cover.earliest.queries+=@($query)
                if ($query.outcome -ceq 'proved') {
                    $job.lower=$job.mid; $job.cover.earliest.prefixProof=$query
                } elseif ($query.outcome -ceq 'refuted') {
                    $job.upper=$job.mid
                } else { throw "Unexpected prefix result for cover '$($job.cover.id)'." }
            }
            $pending=@($jobs | Where-Object {$_.upper-$_.lower -gt 1})
        }
        $shortened=@($jobs | Where-Object {$_.upper -lt $_.cover.witnessStep})
        if ($shortened.Count) {
            $queries=@(foreach ($job in $shortened) {
                $id=$job.cover.query
                @{id=$id;command="$sat -set-at $($job.upper) $($job.cover.signal) 1 -show-ports -dump_vcd $folder/$id.vcd -dump_json $folder/$id.json"}
            })
            $answer=Invoke-RtlFormalCoverRound $run 'witness' ([IO.Path]::GetFileName($Formal.proofModel)) $queries
            foreach ($job in $shortened) {
                $id=$job.cover.query
                if ($answer.results[$id] -cne 'feasible') { throw "The original model could not reproduce the earliest hit for '$($job.cover.id)'." }
                $witness=@{query=$id;id=$job.cover.id;signal=$job.cover.signal}
                Set-RtlFormalCoverWitness $witness $run.directory $Ports $Formal.depth $PortNames
                if ($witness.witnessStep -ne $job.upper) { throw "Unexpected first hit in the shorter witness for '$($job.cover.id)'." }
                $job.witness=$witness
            }
        }
        if ((Get-FileHash -LiteralPath $Formal.proofModel).Hash -cne $search.proofModelSha256 -or
            ($search.searchModel -and (Get-FileHash -LiteralPath $search.searchModel).Hash -cne $search.searchModelSha256)) { throw 'The formal model changed during earliest cover analysis.' }
        foreach ($job in $jobs) {
            $w=$job.witness; $e=$job.cover.earliest
            $e.witnessSha256=(Get-FileHash -LiteralPath $w.witnessPath).Hash
            $e.witnessPath=$w.witnessPath; $e.vcdPath=$w.vcdPath; $e.stepsPath=$w.stepsPath
            $e.step=$job.upper; $e.provedThroughStep=$job.lower; $e.status='verified'
        }
        if ($Formal.covers | Where-Object {$_['earliest'] -and $_.earliest.status -ceq 'inconclusive'}) { throw 'One or more requested covers lack a valid original witness.' }
        $search.status='verified'
    } catch [OperationCanceledException] { throw }
    catch { Assert-RtlCheckActive; $search.diagnostic=$_.Exception.Message }
    finally { $search.processes=$run.processes.ToArray() }
}
