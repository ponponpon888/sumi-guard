@{
    RootModule = 'SumiGuard.Approval.psm1'
    ModuleVersion = '0.1.0'
    GUID = '1f254a69-443f-4411-a7be-5055e3dd2357'
    Author = 'SUMI Guard'
    Description = 'One-time, time-limited approvals bound to a content hash (S3).'
    PowerShellVersion = '5.1'
    FunctionsToExport = @('New-SumiGuardApprovalRequest', 'Get-SumiGuardApprovalRequest', 'Get-SumiGuardApprovalGrant', 'Grant-SumiGuardApproval', 'Deny-SumiGuardApproval', 'Use-SumiGuardApproval')
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @()
}
