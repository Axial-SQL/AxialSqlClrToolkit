#requires -Version 7.2
param(
    [string]$KeyPath = $env:ClrSigningKeyPath,
    [string]$Sn = 'sn.exe',
    [string]$AssemblyVersion = '1.0.0.0',
    [string]$ExpectedPublicKeyHash
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (!$KeyPath -or !(Test-Path -LiteralPath $KeyPath -PathType Leaf)) { throw 'Private signing key required.' }
$key = (Resolve-Path -LiteralPath $KeyPath).Path
if ($AssemblyVersion -notmatch '^\d+\.\d+\.\d+\.\d+$') { throw 'Expected a four-part version.' }
Push-Location "$PSScriptRoot/.."
try {
    if ($key.StartsWith("$PWD$([IO.Path]::DirectorySeparatorChar)", [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Store the signing key outside the repository.'
    }
    dotnet build tests/Tests.csproj -c Release --no-incremental "-p:ClrSigningKeyPath=$key" "-p:AssemblyVersion=$AssemblyVersion"
    if ($LASTEXITCODE) { throw 'Build failed.' }
    $dll = (Resolve-Path 'bin/Release/net48/AxialSqlClrToolkit.dll').Path
    & $Sn -vf $dll
    if ($LASTEXITCODE) { throw 'Strong-name verification failed.' }
    $name = [Reflection.AssemblyName]::GetAssemblyName($dll)
    $token = [Convert]::ToHexString($name.GetPublicKeyToken()).ToLowerInvariant()
    if ($token.Length -ne 16 -or $name.Version.ToString() -ne $AssemblyVersion) { throw 'Unexpected assembly identity.' }
    $publicHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($name.GetPublicKey()))
    if ($ExpectedPublicKeyHash -and $publicHash -ne $ExpectedPublicKeyHash) {
        throw 'Unexpected release signing key. Refusing to package this assembly.'
    }
    $test = (Resolve-Path 'tests/bin/Release/net48/Tests.exe').Path
    if ($IsWindows) { & $test }
    else {
        $config = Join-Path (Split-Path $test) 'Tests.runtimeconfig.json'
        '{"runtimeOptions":{"tfm":"net8.0","framework":{"name":"Microsoft.NETCore.App","version":"8.0.0"}}}' | Set-Content $config
        dotnet exec --runtimeconfig $config $test
    }
    if ($LASTEXITCODE) { throw 'Tests failed.' }

    $bytes = [IO.File]::ReadAllBytes($dll)
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA512]::HashData($bytes))
    $trust = Get-Content "$PSScriptRoot/Trust.sql" -Raw
    $params = @'
@fromName nvarchar(256), @fromAddress nvarchar(256), @toAddress nvarchar(256),
        @replyToAddress nvarchar(256) = NULL, @importance nvarchar(6) = NULL,
        @subject nvarchar(256) = NULL, @body nvarchar(max) = NULL, @smtpServer nvarchar(256),
        @username nvarchar(256) = NULL, @password nvarchar(256) = NULL, @smtpPort int = 25,
        @emailReference nvarchar(256) = NULL, @additionalHeaders nvarchar(1024) = NULL
'@
    $sql = Get-Content "$PSScriptRoot/Install.template.sql" -Raw
    $sql = $sql.Replace('{{MASTER}}', $trust.Replace("'", "''")).Replace('{{ARGS}}', $params)
    $sql = $sql.Replace('{{TOKEN}}', $token).Replace('{{VERSION}}', $AssemblyVersion)
    $sql = $sql.Replace('{{HASH}}', "0x$hash").Replace('{{DLL}}', '0x' + [Convert]::ToHexString($bytes))
    if ($sql.Contains('{{') -or !$sql.Contains('0x4D5A')) { throw 'Invalid installer.' }
    $dest = New-Item -ItemType Directory -Force "dist/$AssemblyVersion"
    Copy-Item $dll $dest.FullName
    Set-Content "$dest/Install.sql" -Value $sql -Encoding ascii
    Get-FileHash "$dest/Install.sql", "$dest/AxialSqlClrToolkit.dll" -Algorithm SHA256 |
        ForEach-Object { "$($_.Hash)  $(Split-Path $_.Path -Leaf)" } | Set-Content "$dest/SHA256SUMS" -Encoding ascii
    Write-Host "Built $dest with public key token $token"
}
finally { Pop-Location }
