# PSSomeIISThings

IIS inspection utilities for PowerShell: sites, bindings and application pools, with remote execution support.

## Requirements

- PowerShell 5.1 or later
- Windows operating system with IIS installed on the inspected host (functions return nothing otherwise)

## Installation

```powershell
# Clone or copy the module to a PowerShell modules directory
Copy-Item -Path ".\PSSomeIISThings" -Destination "$env:USERPROFILE\Documents\PowerShell\Modules\PSSomeIISThings" -Recurse

# Import the module
Import-Module PSSomeIISThings
```

## Quick Start

```powershell
Import-Module PSSomeIISThings

# Sites and bindings of the local machine
Get-IISSiteBinding

# Remote host
Get-IISSiteBinding -ComputerName SRV01 -Credential $cred

# Bindings that are really reachable
Get-IISSiteBinding | Where-Object { $_.State -like 'Started*' -and $_.Listening }
```

## Functions

| Function | Description |
|----------|-------------|
| `Get-IISSiteBinding` | One row per IIS site binding (state, protocol, IP, port, host header, listener actually open, application pool runtime/identity, root path). Reads `applicationHost.config`, no IIS PowerShell module required. |
| `Get-IISApplication` | One row per IIS application with maximum detail: pool, runtime, identity, server-side files, bin DLLs, web.config settings, running worker process, ASP.NET loaded, last log write. Shows whether ASP.NET is really used. |

## Module Structure

```
PSSomeIISThings/
├── PSSomeIISThings.psd1
├── PSSomeIISThings.psm1
└── functions/
    └── Site/
        └── Get-IISApplication.ps1
        └── Get-IISSiteBinding.ps1
```

## Author

**Loïc Ade**

## License

This project is licensed under the [PolyForm Noncommercial License 1.0.0](https://polyformproject.org/licenses/noncommercial/1.0.0/). See the [LICENSE](LICENSE) file for details.
