@{
    # Module manifest for PSSomeIISThings

    # Script module associated with this manifest
    RootModule        = 'PSSomeIISThings.psm1'

    # Version number of this module
    ModuleVersion     = '1.0.0'

    # ID used to uniquely identify this module
    GUID              = 'c3c4a519-9437-41fb-807b-e9c6b95304cc'

    # Author of this module
    Author            = 'Loïc Ade'

    # Description of the functionality provided by this module
    Description       = 'IIS inspection utilities: sites, bindings and application pools, with remote execution support.'

    # Minimum version of PowerShell required by this module
    PowerShellVersion = '5.1'

    # Functions to export from this module
    FunctionsToExport = '*'

    # Cmdlets to export from this module
    CmdletsToExport   = @()

    # Variables to export from this module
    VariablesToExport  = @()

    # Aliases to export from this module
    AliasesToExport    = @()

    # Private data to pass to the module specified in RootModule
    PrivateData       = @{
        PSData = @{
            Tags       = @('IIS', 'Web', 'Sites', 'Bindings', 'Windows', 'Administration')
            ProjectUri = 'https://github.com/qqt-lo4/PSSomeIISThings'
        }
    }
}
