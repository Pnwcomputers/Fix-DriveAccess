@{
    # Rules deliberately excluded, with reasons.
    ExcludeRules = @(
        # The script is an interactive bench tool. Write-Host is used for
        # coloured operator output and is the correct choice here; results
        # are not meant to flow down a pipeline.
        'PSAvoidUsingWriteHost',

        # takeown.exe / icacls.exe / robocopy.exe have no cmdlet equivalents
        # that preserve the exact documented semantics this tool depends on.
        'PSAvoidUsingInvokeExpression',

        # -Force on this script means "no prompts" and is documented as such;
        # it also lowers $ConfirmPreference so ShouldProcess honours it.
        'PSAvoidUsingPlainTextForPassword'
    )

    Severity = @('Error', 'Warning')
}
