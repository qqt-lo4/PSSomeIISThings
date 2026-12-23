function Get-IISSiteBinding {
    <#
    .SYNOPSIS
        Lists the IIS sites and their bindings of a host, with remote execution support.

    .DESCRIPTION
        Reads the IIS configuration (applicationHost.config, so neither the WebAdministration nor
        the IISAdministration module is required) and returns one row per site binding, together
        with the site state, root path, application pool settings and whether a listener is
        actually open on the binding port. A site without any binding is returned as a single
        row with empty binding columns.

        Answers "is anything really served by IIS on this host?": a binding is effectively
        reachable when the site is Started and Listening is true.

        Returns nothing when IIS is not installed.

        Supports remote execution via -ComputerName / -Credential or an existing -Session.
        When neither is supplied the local machine is queried.

    .PARAMETER ComputerName
        Remote computer name(s) to query.

    .PARAMETER Credential
        Credentials for remote execution.

    .PARAMETER Session
        Existing PSSession(s) for remote execution. Mutually exclusive with -ComputerName.

    .OUTPUTS
        [PSCustomObject] Site, SiteId, State, Protocol, IPAddress, Port, HostHeader, SslFlags,
        CertificateHash, BindingInformation, Listening, PhysicalPath, AppPool, RuntimeVersion,
        PipelineMode, AppPoolIdentity, Enable32Bit.

    .EXAMPLE
        Get-IISSiteBinding -ComputerName SRV01 -Credential $cred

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

        [System.Management.Automation.Runspaces.PSSession[]]$Session
    )

    Begin {
        if ($Session -and $ComputerName) {
            throw "Incompatible arguments : you can't use Session and ComputerName at the same time"
        }
        $oScriptBlock = {
            $sConfig = Join-Path $env:windir 'System32\inetsrv\config\applicationHost.config'
            if (-not (Test-Path $sConfig)) { return }

            [xml]$xConfig = Get-Content -Path $sConfig -Raw
            $xSites = $xConfig.SelectSingleNode('/configuration/system.applicationHost/sites')
            if (-not $xSites) { return }

            # Runtime state, only when the WebAdministration module is available.
            $hState = @{}
            if (Get-Command Get-Website -ErrorAction SilentlyContinue) {
                foreach ($oWeb in @(Get-Website -ErrorAction SilentlyContinue)) { $hState[[string]$oWeb.Id] = "$($oWeb.State)" }
            }

            $aListeners = @([System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners())

            $xPoolDefaults = $xConfig.SelectSingleNode('/configuration/system.applicationHost/applicationPools/applicationPoolDefaults')
            $hPools = @{}
            foreach ($xPool in @($xConfig.SelectNodes('/configuration/system.applicationHost/applicationPools/add'))) {
                $hPools[$xPool.name] = $xPool
            }
            $xSiteDefaults = $xSites.SelectSingleNode('applicationDefaults')

            foreach ($xSite in @($xSites.SelectNodes('site'))) {
                $xRootApp = $xSite.SelectSingleNode("application[@path='/']")
                $sPool = if ($xRootApp -and $xRootApp.applicationPool) { $xRootApp.applicationPool }
                         elseif ($xSiteDefaults -and $xSiteDefaults.applicationPool) { $xSiteDefaults.applicationPool }
                         else { 'DefaultAppPool' }
                $xVDir = if ($xRootApp) { $xRootApp.SelectSingleNode("virtualDirectory[@path='/']") }
                $xPoolNode = $hPools[$sPool]

                $fPoolAttr = {
                    Param([string]$sAttr)
                    if ($xPoolNode -and $xPoolNode.HasAttribute($sAttr)) { return $xPoolNode.GetAttribute($sAttr) }
                    if ($xPoolDefaults -and $xPoolDefaults.HasAttribute($sAttr)) { return $xPoolDefaults.GetAttribute($sAttr) }
                    return $null
                }
                $sRuntime = & $fPoolAttr 'managedRuntimeVersion'
                if ($null -eq $sRuntime) { $sRuntime = 'v4.0' }
                $sPipeline = & $fPoolAttr 'managedPipelineMode'
                if (-not $sPipeline) { $sPipeline = 'Integrated' }
                $sIdentity = $null
                $xModel = if ($xPoolNode) { $xPoolNode.SelectSingleNode('processModel') }
                if ($xModel -and $xModel.identityType) { $sIdentity = $xModel.identityType }
                elseif ($xPoolDefaults) {
                    $xDefModel = $xPoolDefaults.SelectSingleNode('processModel')
                    $sIdentity = if ($xDefModel -and $xDefModel.identityType) { $xDefModel.identityType } else { 'ApplicationPoolIdentity' }
                }

                $sState = $hState[[string]$xSite.id]
                if (-not $sState) {
                    $sState = if ($xSite.serverAutoStart -eq 'false') { 'Stopped (not autostart)' } else { 'Started (configured)' }
                }

                $aBindings = @($xSite.SelectNodes('bindings/binding'))
                if (-not $aBindings.Count) { $aBindings = @($null) }

                foreach ($xBinding in $aBindings) {
                    $sProto = $null; $sIp = $null; $iPort = $null; $sHost = $null; $bListen = $null; $sInfo = $null
                    if ($xBinding) {
                        $sProto = $xBinding.protocol
                        $sInfo  = $xBinding.bindingInformation
                        if ($sProto -in @('http', 'https') -and $sInfo -match '^(?<ip>[^:]*|\[[^\]]*\]):(?<port>\d+):(?<host>.*)$') {
                            $sIp = $matches['ip']; $iPort = [int]$matches['port']; $sHost = $matches['host']
                            $bListen = [bool]($aListeners | Where-Object {
                                $_.Port -eq $iPort -and ($sIp -eq '*' -or $_.Address.IsIPv6Any -or $_.Address.Equals([System.Net.IPAddress]::Any) -or $_.Address.ToString() -eq $sIp)
                            })
                        }
                    }
                    [PSCustomObject][ordered]@{
                        Site               = $xSite.name
                        SiteId             = [int]$xSite.id
                        State              = $sState
                        Protocol           = $sProto
                        IPAddress          = $sIp
                        Port               = $iPort
                        HostHeader         = $sHost
                        SslFlags           = if ($xBinding) { $xBinding.sslFlags } else { $null }
                        CertificateHash    = if ($xBinding) { $xBinding.certificateHash } else { $null }
                        BindingInformation = $sInfo
                        Listening          = $bListen
                        PhysicalPath       = if ($xVDir) { $xVDir.physicalPath } else { $null }
                        AppPool            = $sPool
                        RuntimeVersion     = if ($sRuntime) { $sRuntime } else { 'No managed code' }
                        PipelineMode       = $sPipeline
                        AppPoolIdentity    = $sIdentity
                        Enable32Bit        = [bool]((& $fPoolAttr 'enable32BitAppOnWin64') -eq 'true')
                    }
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
        Invoke-Command @hRemote -ScriptBlock $oScriptBlock |
            Select-Object -Property * -ExcludeProperty RunspaceId, PSComputerName, PSShowComputerName
    }
}
