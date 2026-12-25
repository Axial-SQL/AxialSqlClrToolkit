# Use Windows PowerShell with a disposable LocalDB instance.
$ErrorActionPreference = 'Stop'
$instance = 'Axial' + [guid]::NewGuid().ToString('N').Substring(0,12)
sqllocaldb create $instance -s
if ($LASTEXITCODE) { throw 'Cannot create disposable LocalDB instance.' }
$connection = New-Object System.Data.SqlClient.SqlConnection "Server=(localdb)\$instance;Integrated Security=true;Pooling=false;Connect Timeout=60"
function Invoke-Batch([string]$Sql) {
    $cmd = $connection.CreateCommand()
    try {
        $cmd.CommandTimeout = 90
        $cmd.CommandText = $Sql
        $null = $cmd.ExecuteNonQuery()
    } finally { $cmd.Dispose() }
}
try {
    $connection.Open()
    Invoke-Batch 'CREATE DATABASE ToolkitTest'
    $connection.ChangeDatabase('ToolkitTest')
    $first = Get-Content "$PSScriptRoot/../dist/1.0.0.0/Install.sql" -Raw
    $next = Get-Content "$PSScriptRoot/../dist/1.0.0.1/Install.sql" -Raw
    Invoke-Batch $first
    Invoke-Batch @'
IF (SELECT COUNT(*) FROM sys.parameters
    WHERE object_id IN (OBJECT_ID('axial.SendEmail'), OBJECT_ID('axial.SendEmailEx'))
      AND name IN ('@body','@inlineImages') AND max_length = -1 AND has_default_value = 0) <> 3
    THROW 52007, 'Expected three MAX parameters without CLR defaults', 1;
'@
    Invoke-Batch "CREATE ROLE ToolkitReader; GRANT SELECT ON axial.GetDiskUsageStats TO ToolkitReader;"
    Invoke-Batch $first
    Invoke-Batch $next
    Invoke-Batch @'
IF axial.GetAssemblyVersion() <> N'1.0.0.1' THROW 52000, 'Upgrade failed', 1;
IF NOT EXISTS (SELECT 1 FROM axial.GetDiskUsageStats()) THROW 52001, 'No disk rows', 1;
IF EXISTS (SELECT 1 FROM sys.databases WHERE database_id = DB_ID() AND is_trustworthy_on = 1)
    THROW 52002, 'TRUSTWORTHY changed', 1;
IF EXISTS (SELECT 1 FROM sys.trusted_assemblies WHERE description = N'AxialSqlClrToolkit temporary bootstrap')
    THROW 52003, 'Temporary hash leaked', 1;
IF EXISTS (SELECT 1 FROM master.sys.assemblies WHERE name = N'AxialSqlClrToolkit_Bootstrap')
    THROW 52004, 'Temporary assembly leaked', 1;
IF NOT EXISTS (SELECT 1 FROM sys.database_permissions WHERE major_id = OBJECT_ID('axial.GetDiskUsageStats')
               AND grantee_principal_id = USER_ID('ToolkitReader') AND permission_name = 'SELECT')
    THROW 52005, 'Grant lost', 1;
IF (SELECT COUNT(*) FROM sys.assembly_modules m JOIN sys.assemblies a ON a.assembly_id = m.assembly_id WHERE a.name = 'AxialSqlClrToolkit') <> 4
    THROW 52006, 'Unexpected CLR binding count', 1;
'@
    Write-Host 'PASS clean install, reinstall, upgrade, bindings, permissions and cleanup'
} finally {
    $connection.Dispose()
    sqllocaldb stop $instance -k
    sqllocaldb delete $instance
}
