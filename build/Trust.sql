-- Executed in master by the generated installer.
DECLARE @lock int, @added bit = 0;
EXEC @lock = sys.sp_getapplock @Resource = N'AxialSqlClrToolkit.Setup',
    @LockMode = 'Exclusive', @LockOwner = 'Session', @LockTimeout = 30000;
IF @lock < 0 THROW 51010, 'Cannot acquire setup lock.', 1;
BEGIN TRY
    IF NOT EXISTS (SELECT 1 FROM sys.asymmetric_keys WHERE name = N'AxialSqlClrToolkit_{{TOKEN}}')
    BEGIN
        IF SUSER_ID(N'AxialSqlClrToolkit_{{TOKEN}}') IS NOT NULL
            THROW 51011, 'Signing login name already in use.', 1;
        IF NOT EXISTS (SELECT 1 FROM sys.trusted_assemblies WHERE hash = @hash)
        BEGIN
            EXEC sys.sp_add_trusted_assembly @hash, N'AxialSqlClrToolkit temporary bootstrap';
            SET @added = 1;
        END;
        BEGIN TRANSACTION;
        CREATE ASSEMBLY [AxialSqlClrToolkit_Bootstrap] AUTHORIZATION dbo FROM @dll WITH PERMISSION_SET = UNSAFE;
        CREATE ASYMMETRIC KEY [AxialSqlClrToolkit_{{TOKEN}}] FROM ASSEMBLY [AxialSqlClrToolkit_Bootstrap];
        DROP ASSEMBLY [AxialSqlClrToolkit_Bootstrap];
        CREATE LOGIN [AxialSqlClrToolkit_{{TOKEN}}] FROM ASYMMETRIC KEY [AxialSqlClrToolkit_{{TOKEN}}];
        GRANT UNSAFE ASSEMBLY TO [AxialSqlClrToolkit_{{TOKEN}}];
        COMMIT;
        IF @added = 1
        BEGIN
            EXEC sys.sp_drop_trusted_assembly @hash;
            SET @added = 0;
        END;
    END;
    IF NOT EXISTS (
        SELECT 1 FROM sys.asymmetric_keys k
        JOIN sys.server_principals p ON p.sid = k.sid AND p.type = 'K'
        JOIN sys.server_permissions g ON g.grantee_principal_id = p.principal_id
        WHERE k.name = N'AxialSqlClrToolkit_{{TOKEN}}' AND p.name = k.name
          AND g.permission_name = 'UNSAFE ASSEMBLY' AND g.state IN ('G','W'))
        THROW 51012, 'Signing key, login or permission mismatch.', 1;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    EXEC sys.sp_releaseapplock @Resource = N'AxialSqlClrToolkit.Setup', @LockOwner = 'Session';
    IF @added = 1 EXEC sys.sp_drop_trusted_assembly @hash;
    THROW;
END CATCH;
EXEC sys.sp_releaseapplock @Resource = N'AxialSqlClrToolkit.Setup', @LockOwner = 'Session';
