# Axial SQL CLR Toolkit

> **Check out my other projects**<br>
> [**Axial SQL Tools**](https://github.com/Axial-SQL/AxialSqlTools) - Format T-SQL, compare tables and export results in SSMS.<br>
> [**Iseberg**](https://github.com/Axial-SQL/Iseberg) - Write and debug PowerShell 7 scripts.

Send HTML email through SMTP and read local disk capacity from T-SQL. One signed .NET Framework 4.8 assembly supplies four objects in the `axial` schema. The build embeds the DLL in a single SQL installer, so the SQL Server service needs no access to a deployment share.

| Object | Purpose |
| --- | --- |
| `axial.SendEmail` | HTML mail, multiple recipients, priority, reply address, threading and custom headers |
| `axial.SendEmailEx` | Same parameters plus inline images |
| `axial.GetDiskUsageStats()` | Ready non-CD drives visible to the SQL Server process, with sizes in bytes |
| `axial.GetAssemblyVersion()` | Four-part assembly version |

## Build a signed installer

Open [Build and verify SQL CLR](https://github.com/Axial-SQL/AxialSqlClrToolkit/actions/workflows/build.yml), select **Run workflow**, choose **main** and keep the release checkbox checked. Download the signed artifact from the completed run. It contains the DLL, a self-contained SQL installer and checksums. Select the separate publish checkbox only when creating a public GitHub release. The workflow never deploys to your servers. Pushes and pull requests do not start builds.

Uncheck the release option for a disposable test build. It requires no secrets and uploads nothing.

The Windows job signs two versions, verifies them with `sn -vf`, tests against a loopback-only SMTP listener and creates an isolated SQL Server LocalDB instance. It checks first install, repeat install, upgrade, retained grants, all four bindings, disk enumeration and bootstrap cleanup. Only the baseline build is uploaded after the upgrade test succeeds.

## Signing identity

**Release signing.** I sign `AxialSqlClrToolkit.dll` with a dedicated .NET strong-name key for this project. Each [release](https://github.com/Axial-SQL/AxialSqlClrToolkit/releases/latest) also embeds the signed DLL in `Install.sql`. The strong name identifies the assembly to SQL Server. This project does not use Azure Artifact Signing for publisher verification.

The `clr-signing` GitHub environment allows only the `main` branch. Its `CLR_SNK_BASE64` secret holds a dedicated RSA 2048-bit strong-name key. The release build verifies the SHA-256 fingerprint of the full public key before packaging. The expected public key token is `ae0a9e7915681275`.

Restrict changes to main, particularly changes to workflow and build code. Anyone who can execute arbitrary code with this key could sign assemblies trusted by your SQL instances. Do not replace or delete the secret during routine upgrades. GitHub cannot export it from the settings page. A different key requires a planned migration of SQL trust and assembly bindings.

## Build with your own key

For a fork or local build, generate your own key once in a Visual Studio Developer PowerShell session and keep a protected backup outside the checkout. Never use a disposable key for production.

```powershell
$key = Join-Path $HOME 'AxialSqlClrToolkit.snk'
if (Test-Path $key) { throw 'Key already exists. Do not overwrite it.' }
sn.exe -k 2048 $key
if ($LASTEXITCODE) { throw 'Key generation failed' }
```

For a fork, configure your own environment secret, restrict deployments to the release branch and replace the pinned public key hash in the workflow. Use `sn -p` to export the public key and `Get-FileHash -Algorithm SHA256` on that public file.

For a local build use PowerShell 7.2+, the .NET 8 SDK or newer, and the Windows SDK Strong Name tool on PATH. From the repository root run

```powershell
pwsh -File ./build/Build.ps1 -KeyPath $key
```

The versioned directory under `dist` contains `Install.sql`, `AxialSqlClrToolkit.dll` and `SHA256SUMS`. To test the upgrade locally, build again with `-AssemblyVersion 1.0.0.1` and run `powershell.exe -File ./tests/SqlSmoke.ps1` with SQL Server 2022 LocalDB installed. For a later release advance the baseline and smoke-test versions together in the project, build script, workflow and smoke test.

## Install or upgrade

Target **SQL Server 2017+ on Windows** with .NET Framework 4.8 installed. Start on a nonproduction instance. Verify the installer against a trusted release checksum. The embedded hash detects corruption but cannot authenticate a modified installer.

1. Choose a user database with `TRUSTWORTHY OFF`, an unused or dbo-owned `axial` schema and server-level `clr strict security` enabled. Review any pending server configuration changes before installation.
2. Connect as sysadmin and run the complete generated `Install.sql` as one batch in that database with no open transaction. For example, from the extracted artifact directory run
   ```powershell
   sqlcmd -S localhost -d ToolkitDemo -E -b -i Install.sql
   ```
3. Check the version and drive data. Grant only the required object permissions to trusted callers.
   ```sql
   SELECT axial.GetAssemblyVersion() AS ToolkitVersion;
   SELECT DriveLetter, VolumeLabel, TotalSize, AvailableFreeSpace
   FROM axial.GetDiskUsageStats();
   ```

The installer enables CLR if necessary. On first use it temporarily trusts the exact SHA-512 DLL hash, loads a bootstrap assembly in master, extracts its public key, and creates a key-based login with `UNSAFE ASSEMBLY`. It removes the bootstrap assembly and only a hash entry it added itself. Key and login names include the public key token. The assembly uses `UNSAFE` and runs in the SQL Server process. Review the code and limit access accordingly.

Server setup persists independently of the transactional database installation. If interrupted, inspect `sys.trusted_assemblies` for the temporary bootstrap description before retrying. Verify the hash and ownership before cleaning up a leftover entry. Configure trust on every instance that may host a restored or failed-over database. The script never changes database ownership or disables strict security.

Rerun the new installer with the same signing key for upgrades. It uses `ALTER ASSEMBLY` when the bytes change and refreshes wrappers in place. A different signing identity or unrelated object with the same name stops installation. This is a separate installation from any older dbo-based utility. Migrate calls and grants explicitly. No existing utilities are removed.

## Email example

Use a controlled relay. This example uses reserved example domains. Replace them only when ready to send.

```sql
EXEC axial.SendEmailEx
    @fromName = N'Operations',
    @fromAddress = N'ops@example.org',
    @toAddress = N'dba@example.org;alerts@example.org',
    @importance = N'high',
    @subject = N'Disk report',
    @body = N'<p>Report ready.</p><img src="cid:dot">',
    @smtpServer = N'smtp.example.org',
    @smtpPort = 587,
    @additionalHeaders = N'X-Report: Disk;X-Source=SQL',
    @inlineImages = N'dot|image/gif|R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==';
```

Pass `@body` explicitly to both procedures and `@inlineImages` to `SendEmailEx`. Use NULL for an empty value. SQL CLR does not accept defaults on these MAX parameters.

Recipients accept commas and semicolons. Only the first reply address is used. Supply a message ID in `@emailReference` to set both threading headers. Separate inline images with semicolons using `cid|image/type|base64`. Use `SendEmail` without `@inlineImages` for ordinary HTML.

Credentials require both `@username` and `@password`. Authenticated sends and port 587 require STARTTLS. Anonymous sends on other ports, including default port 25, use plaintext. Implicit TLS on port 465 is unsupported. Avoid credentials in SQL text and logs. Limit SMTP egress and procedure access because callers choose the destination server. Mail is sent synchronously and cannot be recalled by rolling back a transaction. The loopback tests do not validate delivery through your relay.

## Contributing

**AI-assisted development.** I use AI for every update to Axial SQL CLR Toolkit. I encourage you to use AI to review your code, too. Let AI help with the implementation so you can spend more time designing useful functions and stored procedures and testing them from T-SQL.
