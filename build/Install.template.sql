-- Axial SQL CLR Toolkit {{VERSION}}. Run the entire batch in the target user database.
-- Review before execution. This installs a server-wide CLR signing identity.
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF @@TRANCOUNT <> 0 OR DB_ID() <= 4 OR IS_SRVROLEMEMBER('sysadmin') <> 1
    THROW 51000, 'Use a sysadmin connection in a user database without an open transaction.', 1;
IF CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) < 14
    THROW 51001, 'This installer requires SQL Server 2017 or later on Windows.', 1;
IF EXISTS (SELECT 1 FROM sys.databases WHERE database_id = DB_ID() AND is_trustworthy_on = 1)
    THROW 51002, 'Review database dependencies and use a database with TRUSTWORTHY OFF.', 1;
IF NOT EXISTS (SELECT 1 FROM sys.configurations WHERE name = 'clr strict security' AND value_in_use = 1)
    THROW 51003, 'Enable clr strict security before installation.', 1;

DECLARE @dll varbinary(max) = {{DLL}};
DECLARE @hash binary(64) = {{HASH}};
IF HASHBYTES('SHA2_512', @dll) <> @hash
    THROW 51004, 'Embedded DLL checksum mismatch.', 1;
IF EXISTS (SELECT 1 FROM sys.assemblies WHERE name = N'AxialSqlClrToolkit'
           AND clr_name NOT LIKE N'%, publickeytoken={{TOKEN}},%')
    THROW 51005, 'Existing assembly has a different identity. Review migration manually.', 1;
IF EXISTS (SELECT 1 FROM sys.objects o JOIN sys.schemas s ON o.schema_id = s.schema_id
           LEFT JOIN sys.assembly_modules m ON m.object_id = o.object_id
           LEFT JOIN sys.assemblies a ON a.assembly_id = m.assembly_id
           WHERE s.name = N'axial' AND o.name IN ('SendEmail','SendEmailEx','GetDiskUsageStats','GetAssemblyVersion')
             AND ISNULL(a.name, N'') <> N'AxialSqlClrToolkit')
    THROW 51006, 'An unrelated object occupies a toolkit name.', 1;

IF EXISTS (SELECT 1 FROM sys.configurations WHERE name = 'clr enabled' AND value_in_use = 0)
BEGIN
    EXEC master.sys.sp_configure 'clr enabled', 1;
    RECONFIGURE;
END;

-- Scope USE master to this call. Serialize bootstraps across target databases.
DECLARE @setup nvarchar(max) = N'{{MASTER}}';
EXEC master.sys.sp_executesql @setup, N'@dll varbinary(max), @hash binary(64)', @dll, @hash;

BEGIN TRY
    BEGIN TRANSACTION;
    IF SCHEMA_ID(N'axial') IS NULL EXEC(N'CREATE SCHEMA [axial] AUTHORIZATION dbo');
    IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = 'axial' AND principal_id = USER_ID('dbo'))
        THROW 51007, 'The axial schema must be owned by dbo.', 1;

    IF NOT EXISTS (SELECT 1 FROM sys.assemblies WHERE name = N'AxialSqlClrToolkit')
        CREATE ASSEMBLY [AxialSqlClrToolkit] AUTHORIZATION dbo FROM @dll WITH PERMISSION_SET = UNSAFE;
    ELSE IF NOT EXISTS (SELECT 1 FROM sys.assembly_files f JOIN sys.assemblies a ON a.assembly_id = f.assembly_id
                        WHERE a.name = N'AxialSqlClrToolkit' AND f.file_id = 1 AND f.content = @dll)
        ALTER ASSEMBLY [AxialSqlClrToolkit] FROM @dll WITH PERMISSION_SET = UNSAFE;

    EXEC(N'CREATE OR ALTER PROCEDURE axial.SendEmail
        {{ARGS}}
        AS EXTERNAL NAME [AxialSqlClrToolkit].[AxialSqlClrToolkit.EmailSender].[SendEmail]');
    EXEC(N'CREATE OR ALTER PROCEDURE axial.SendEmailEx
        {{ARGS}}, @inlineImages nvarchar(max) = NULL
        AS EXTERNAL NAME [AxialSqlClrToolkit].[AxialSqlClrToolkit.EmailSender].[SendEmailEx]');
    EXEC(N'CREATE OR ALTER FUNCTION axial.GetDiskUsageStats()
        RETURNS TABLE (DriveLetter nvarchar(10), VolumeLabel nvarchar(256), TotalSize bigint, AvailableFreeSpace bigint)
        AS EXTERNAL NAME [AxialSqlClrToolkit].[AxialSqlClrToolkit.DiskInfo].[GetDiskUsageStats]');
    EXEC(N'CREATE OR ALTER FUNCTION axial.GetAssemblyVersion()
        RETURNS nvarchar(64)
        AS EXTERNAL NAME [AxialSqlClrToolkit].[AxialSqlClrToolkit.Metadata].[GetAssemblyVersion]');
    EXEC(N'IF axial.GetAssemblyVersion() <> N''{{VERSION}}'' THROW 51008, ''Unexpected CLR version.'', 1;');
    COMMIT;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;
