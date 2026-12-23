function Get-IISApplication {
    <#
    .SYNOPSIS
        Lists the IIS applications of a host with their pool, content and runtime evidence, with remote execution support.

    .DESCRIPTION
        Returns one row per IIS application (the root application "/" of every site and each
        child application), with the information needed to tell whether a site really uses
        ASP.NET (or another server-side technology) and not merely whether the feature is
        installed:

          - Site and application   : site state, bindings, application path, virtual directories.
          - Application pool       : managed runtime, pipeline mode, identity, 32-bit, start mode.
          - Content scan           : physical path, server-side file counts by extension (aspx, ashx,
                                     asmx, svc, asp, php, cshtml, axd), bin folder (DLL count and
                                     newest write), global.asax.
          - web.config             : target framework, compilation debug, authentication mode,
                                     custom errors, explicit machineKey, modules and handlers added
                                     by the application.
          - Runtime evidence       : running w3wp.exe worker(s) of the pool and whether a managed
                                     runtime (clr.dll / System.Web) is loaded in them.
          - Activity               : IIS log directory and the write time of the newest log file.

        Configuration is read from applicationHost.config, so neither the WebAdministration nor
        the IISAdministration module is required. Returns nothing when IIS is not installed.

        The content scan is bounded (-MaxScanDepth, -MaxScanFiles); nested applications located
        inside a parent's folder are counted in the parent as well. A running worker is evidence
        that the pool is in use, but an idle pool may have no worker: a missing worker is not
        proof that the application is unused.

        Supports remote execution via -ComputerName / -Credential or an existing -Session.
        When neither is supplied the local machine is queried.

    .PARAMETER ComputerName
        Remote computer name(s) to query.

    .PARAMETER Credential
        Credentials for remote execution.

    .PARAMETER Session
        Existing PSSession(s) for remote execution. Mutually exclusive with -ComputerName.

    .PARAMETER NoContentScan
        Skips the file system scan (content counts, bin folder, web.config, logs).

    .PARAMETER MaxScanDepth
        Maximum folder depth of the content scan. Default: 4.

    .PARAMETER MaxScanFiles
        Maximum number of server-side files taken into account per application. Default: 5000.

    .OUTPUTS
        [PSCustomObject] one row per application.

    .EXAMPLE
        Get-IISApplication -ComputerName SRV01 -Credential $cred

    .EXAMPLE
        Get-IISApplication | Where-Object { $_.AspNetLoaded -or $_.ServerSideFiles }

    .NOTES
        Author  : Loic Ade
        Version : 1.0.0

        Version History:
        1.0.0 - Initial version
    #>
    [CmdletBinding()]
    Param(
        [Alias("Cn")]
        [string[]]$ComputerName,

        [pscredential]$Credential,

        [System.Management.Automation.Runspaces.PSSession[]]$Session,

        [switch]$NoContentScan,

        [int]$MaxScanDepth = 4,

        [int]$MaxScanFiles = 5000
    )

    Begin {
        if ($Session -and $ComputerName) {
            throw "Incompatible arguments : you can't use Session and ComputerName at the same time"
        }
        $oScriptBlock = {
            Param([bool]$bNoScan, [int]$iDepth, [int]$iMaxFiles)

            $sConfig = Join-Path $env:windir 'System32\inetsrv\config\applicationHost.config'
            if (-not (Test-Path $sConfig)) { return }

            [xml]$xConfig = Get-Content -Path $sConfig -Raw
            $xSites = $xConfig.SelectSingleNode('/configuration/system.applicationHost/sites')
            if (-not $xSites) { return }

            $hState = @{}
            if (Get-Command Get-Website -ErrorAction SilentlyContinue) {
                foreach ($oWeb in @(Get-Website -ErrorAction SilentlyContinue)) { $hState[[string]$oWeb.Id] = "$($oWeb.State)" }
            }

            $xPoolDefaults = $xConfig.SelectSingleNode('/configuration/system.applicationHost/applicationPools/applicationPoolDefaults')
            $hPools = @{}
            foreach ($xPool in @($xConfig.SelectNodes('/configuration/system.applicationHost/applicationPools/add'))) { $hPools[$xPool.name] = $xPool }
            $xSiteDefaults = $xSites.SelectSingleNode('applicationDefaults')
            $xLogDefaults  = $xSites.SelectSingleNode('siteDefaults/logFile')

            # w3wp workers by application pool (the pool name is in the -ap argument).
            $hWorkers = @{}
            foreach ($oProc in @(Get-CimInstance Win32_Process -Filter "Name='w3wp.exe'" -ErrorAction SilentlyContinue)) {
                if ($oProc.CommandLine -match '-ap\s+"([^"]+)"') {
                    if (-not $hWorkers.ContainsKey($matches[1])) { $hWorkers[$matches[1]] = @() }
                    $hWorkers[$matches[1]] += $oProc
                }
            }
            $aManagedModules = @('clr.dll', 'coreclr.dll', 'System.Web.dll', 'System.Web.ni.dll')
            $hRuntime = @{}
            foreach ($sPoolName in $hWorkers.Keys) {
                $bLoaded = $null
                foreach ($oProc in $hWorkers[$sPoolName]) {
                    try {
                        $aMods = @((Get-Process -Id $oProc.ProcessId -ErrorAction Stop).Modules.ModuleName)
                        $bLoaded = [bool]$bLoaded -or [bool]($aMods | Where-Object { $_ -in $aManagedModules })
                    } catch {}
                }
                $hRuntime[$sPoolName] = $bLoaded
            }

            $aServerSideExt = @('*.aspx', '*.ashx', '*.asmx', '*.svc', '*.asp', '*.php', '*.cshtml', '*.axd')

            $fPoolAttr = {
                Param($xPoolNode, [string]$sAttr)
                if ($xPoolNode -and $xPoolNode.HasAttribute($sAttr)) { return $xPoolNode.GetAttribute($sAttr) }
                if ($xPoolDefaults -and $xPoolDefaults.HasAttribute($sAttr)) { return $xPoolDefaults.GetAttribute($sAttr) }
                return $null
            }

            $fWebConfig = {
                Param([string]$sRoot)
                $h = [ordered]@{
                    WebConfigExists = $false; TargetFramework = $null; CompilationDebug = $null; AuthenticationMode = $null
                    CustomErrors = $null; MachineKeyExplicit = $null; ConfigModules = $null; ConfigHandlers = $null; WebConfigError = $null
                }
                $sCfg = Join-Path $sRoot 'web.config'
                if (-not (Test-Path -LiteralPath $sCfg)) { return $h }
                $h.WebConfigExists = $true
                try {
                    [xml]$x = Get-Content -LiteralPath $sCfg -Raw -ErrorAction Stop
                    $fOne = { Param($sXPath) $x.SelectSingleNode($sXPath) }
                    $xComp = & $fOne "//*[local-name()='compilation']"
                    $xRt   = & $fOne "//*[local-name()='httpRuntime']"
                    $h.TargetFramework = if ($xComp -and $xComp.targetFramework) { $xComp.targetFramework } elseif ($xRt -and $xRt.targetFramework) { $xRt.targetFramework } else { $null }
                    $h.CompilationDebug = if ($xComp -and $xComp.debug) { $xComp.debug } else { $null }
                    $xAuth = & $fOne "//*[local-name()='system.web']/*[local-name()='authentication']"
                    $h.AuthenticationMode = if ($xAuth) { $xAuth.mode } else { $null }
                    $xErr = & $fOne "//*[local-name()='customErrors']"
                    $h.CustomErrors = if ($xErr) { $xErr.mode } else { $null }
                    $xKey = & $fOne "//*[local-name()='machineKey']"
                    $h.MachineKeyExplicit = [bool]($xKey -and $xKey.validationKey -and $xKey.validationKey -notmatch '^AutoGenerate')
                    $aMod = @($x.SelectNodes("//*[local-name()='system.webServer']/*[local-name()='modules']/*[local-name()='add']")) |
                        ForEach-Object { if ($_.type) { "$($_.name) [$($_.type)]" } else { "$($_.name)" } }
                    $h.ConfigModules = if ($aMod) { $aMod -join '; ' } else { $null }
                    $aHnd = @($x.SelectNodes("//*[local-name()='system.webServer']/*[local-name()='handlers']/*[local-name()='add']")) |
                        ForEach-Object { "$($_.name) [$($_.path)]" }
                    $h.ConfigHandlers = if ($aHnd) { $aHnd -join '; ' } else { $null }
                } catch { $h.WebConfigError = $_.Exception.Message }
                return $h
            }

            foreach ($xSite in @($xSites.SelectNodes('site'))) {
                $sSiteState = $hState[[string]$xSite.id]
                if (-not $sSiteState) {
                    $sSiteState = if ($xSite.serverAutoStart -eq 'false') { 'Stopped (not autostart)' } else { 'Started (configured)' }
                }
                $sBindings = (@($xSite.SelectNodes('bindings/binding')) | ForEach-Object { "$($_.protocol):$($_.bindingInformation)" }) -join '; '

                $sLogRoot = $null
                $xLog = $xSite.SelectSingleNode('logFile')
                if ($xLog -and $xLog.directory) { $sLogRoot = $xLog.directory }
                elseif ($xLogDefaults -and $xLogDefaults.directory) { $sLogRoot = $xLogDefaults.directory }
                else { $sLogRoot = '%SystemDrive%\inetpub\logs\LogFiles' }
                $sLogDir = Join-Path ([Environment]::ExpandEnvironmentVariables($sLogRoot)) "W3SVC$($xSite.id)"
                $dLastLog = $null
                if (-not $bNoScan -and (Test-Path -LiteralPath $sLogDir)) {
                    $oLast = Get-ChildItem -LiteralPath $sLogDir -Filter '*.log' -File -ErrorAction SilentlyContinue |
                        Sort-Object LastWriteTime -Descending | Select-Object -First 1
                    if ($oLast) { $dLastLog = $oLast.LastWriteTime }
                }

                foreach ($xApp in @($xSite.SelectNodes('application'))) {
                    $sPool = if ($xApp.applicationPool) { $xApp.applicationPool }
                             elseif ($xSiteDefaults -and $xSiteDefaults.applicationPool) { $xSiteDefaults.applicationPool }
                             else { 'DefaultAppPool' }
                    $xPoolNode = $hPools[$sPool]
                    $sRuntime = & $fPoolAttr $xPoolNode 'managedRuntimeVersion'
                    if ($null -eq $sRuntime) { $sRuntime = 'v4.0' }
                    $sPipeline = & $fPoolAttr $xPoolNode 'managedPipelineMode'
                    if (-not $sPipeline) { $sPipeline = 'Integrated' }
                    $sStartMode = & $fPoolAttr $xPoolNode 'startMode'
                    if (-not $sStartMode) { $sStartMode = 'OnDemand' }
                    $xModel = if ($xPoolNode) { $xPoolNode.SelectSingleNode('processModel') }
                    $xDefModel = if ($xPoolDefaults) { $xPoolDefaults.SelectSingleNode('processModel') }
                    $sIdentity = if ($xModel -and $xModel.identityType) { $xModel.identityType }
                                 elseif ($xDefModel -and $xDefModel.identityType) { $xDefModel.identityType }
                                 else { 'ApplicationPoolIdentity' }
                    $sPoolUser = if ($xModel -and $xModel.userName) { $xModel.userName } else { $null }

                    $aVDirs = @($xApp.SelectNodes('virtualDirectory'))
                    $xRootVDir = $aVDirs | Where-Object { $_.path -eq '/' } | Select-Object -First 1
                    $sPhysical = if ($xRootVDir) { [Environment]::ExpandEnvironmentVariables($xRootVDir.physicalPath) } else { $null }
                    $sVDirs = ($aVDirs | ForEach-Object { "$($_.path) => $($_.physicalPath)" }) -join '; '

                    $hScan = [ordered]@{
                        PathExists = $null; ServerSideFiles = $null; ServerSideCount = $null; ScanTruncated = $null
                        HasBin = $null; BinDllCount = $null; BinLatestWrite = $null; HasGlobalAsax = $null
                    }
                    $hCfg = [ordered]@{
                        WebConfigExists = $null; TargetFramework = $null; CompilationDebug = $null; AuthenticationMode = $null
                        CustomErrors = $null; MachineKeyExplicit = $null; ConfigModules = $null; ConfigHandlers = $null; WebConfigError = $null
                    }
                    if (-not $bNoScan -and $sPhysical) {
                        $hScan.PathExists = [bool](Test-Path -LiteralPath $sPhysical)
                        if ($hScan.PathExists) {
                            $aFiles = @(Get-ChildItem -LiteralPath $sPhysical -Recurse -Depth $iDepth -File -Include $aServerSideExt -ErrorAction SilentlyContinue |
                                Select-Object -First $iMaxFiles)
                            $hScan.ServerSideCount = $aFiles.Count
                            $hScan.ScanTruncated   = ($aFiles.Count -ge $iMaxFiles)
                            $hScan.ServerSideFiles = if ($aFiles.Count) {
                                (($aFiles | Group-Object { $_.Extension.ToLower() } | Sort-Object Name | ForEach-Object { "$($_.Name.TrimStart('.')):$($_.Count)" }) -join ', ')
                            } else { $null }
                            $sBin = Join-Path $sPhysical 'bin'
                            $hScan.HasBin = [bool](Test-Path -LiteralPath $sBin)
                            if ($hScan.HasBin) {
                                $aDll = @(Get-ChildItem -LiteralPath $sBin -Filter '*.dll' -File -ErrorAction SilentlyContinue)
                                $hScan.BinDllCount = $aDll.Count
                                if ($aDll.Count) { $hScan.BinLatestWrite = ($aDll | Sort-Object LastWriteTime -Descending | Select-Object -First 1).LastWriteTime }
                            }
                            $hScan.HasGlobalAsax = [bool](Test-Path -LiteralPath (Join-Path $sPhysical 'global.asax'))
                            $hCfg = & $fWebConfig $sPhysical
                        }
                    }

                    $aWorker = if ($hWorkers.ContainsKey($sPool)) { @($hWorkers[$sPool]) } else { @() }

                    $hRow = [ordered]@{
                        Application      = "$($xSite.name)$($xApp.path)"
                        Site             = $xSite.name
                        SiteId           = [int]$xSite.id
                        SiteState        = $sSiteState
                        Path             = $xApp.path
                        Bindings         = $sBindings
                        AppPool          = $sPool
                        RuntimeVersion   = if ($sRuntime) { $sRuntime } else { 'No managed code' }
                        PipelineMode     = $sPipeline
                        PoolIdentity     = $sIdentity
                        PoolUser         = $sPoolUser
                        Enable32Bit      = [bool]((& $fPoolAttr $xPoolNode 'enable32BitAppOnWin64') -eq 'true')
                        PoolStartMode    = $sStartMode
                        PhysicalPath     = $sPhysical
                        VirtualDirectories = $sVDirs
                    }
                    foreach ($sKey in $hScan.Keys) { $hRow[$sKey] = $hScan[$sKey] }
                    foreach ($sKey in $hCfg.Keys)  { $hRow[$sKey] = $hCfg[$sKey] }
                    $hRow.WorkerProcessIds = if ($aWorker.Count) { ($aWorker.ProcessId) -join ', ' } else { $null }
                    $hRow.WorkerStarted    = if ($aWorker.Count) { ($aWorker | Sort-Object CreationDate | Select-Object -First 1).CreationDate } else { $null }
                    $hRow.AspNetLoaded     = if ($aWorker.Count) { $hRuntime[$sPool] } else { $false }
                    $hRow.LogDirectory     = $sLogDir
                    $hRow.LastLogWrite     = $dLastLog
                    [PSCustomObject]$hRow
                }
            }
        }
    }
    Process {
        $hRemote = @{}
        if ($Session) {
            $hRemote.Session = $Session
        } elseif ($ComputerName) {
            $hRemote.ComputerName = $ComputerName
            if ($Credential) { $hRemote.Credential = $Credential }
        }
        Invoke-Command @hRemote -ScriptBlock $oScriptBlock -ArgumentList $NoContentScan.IsPresent, $MaxScanDepth, $MaxScanFiles |
            Select-Object -Property * -ExcludeProperty RunspaceId, PSComputerName, PSShowComputerName
    }
}
