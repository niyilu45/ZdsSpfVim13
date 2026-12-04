function Stage-ConEmuVim {
    param(
        [string]$VimPath,
        [string]$StageRoot,
        [string]$TargetProfile,
        [string[]]$ConEmuConfigs,
        [bool]$GitBashAvailable
    )

    $configPath = $ConEmuConfigs | Where-Object {
        Test-Path -LiteralPath $_ -PathType Leaf
    } | Select-Object -First 1
    # Preserve both interactive Bash modes without assuming a particular
    # login file already sources .bashrc.
    if ($GitBashAvailable) {
        $loginFile = @(".bash_profile", ".bash_login", ".profile") | Where-Object {
            Test-Path -LiteralPath (Join-Path $TargetProfile $_) -PathType Leaf
        } | Select-Object -First 1
        if (-not $loginFile) {
            $loginFile = ".bash_profile"
        }
        $bashPath = $VimPath.Replace("\", "/").Replace("'", "'\''")
        $block = @'
# BEGIN SPF13 CONEMU VIM
if [[ $- == *i* && -n ${ConEmuBaseDir:-} &&
      -x "$ConEmuBaseDir/ConEmuC.exe" &&
      -x '@VIM_PATH@' ]] && ! declare -F vim >/dev/null && ! alias vim >/dev/null 2>&1; then
    vim() {
        "$ConEmuBaseDir/ConEmuC.exe" -c '@VIM_PATH@' -new_console:nh0i "$@"
    }
fi
# END SPF13 CONEMU VIM
'@
        $block = $block.Replace("@VIM_PATH@", $bashPath).Replace("`r`n", "`n")
        $utf8 = New-Object System.Text.UTF8Encoding($false, $true)
        foreach ($file in @(".bashrc", $loginFile)) {
            $target = Join-Path $TargetProfile $file
            $stage = Join-Path $StageRoot $file
            try {
                $original = ""
                if (Test-Path -LiteralPath $target) {
                    $item = Get-Item -LiteralPath $target -Force
                    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                        throw "This path is not a regular file."
                    }
                    $original = $utf8.GetString([IO.File]::ReadAllBytes($target))
                }
                elseif ($file -eq ".bash_profile") {
                    $original = 'if [ -f ~/.bashrc ]; then . ~/.bashrc; fi' + "`n"
                }
                $managed = [regex]'(?ms)^# BEGIN SPF13 CONEMU VIM\r?\n.*?^# END SPF13 CONEMU VIM(?=\r?$)'
                if ($managed.IsMatch($original)) {
                    $updated = $managed.Replace($original, [System.Text.RegularExpressions.MatchEvaluator]{ param($match) $block }, 1)
                }
                elseif ($original -match '(?m)^# (BEGIN|END) SPF13 CONEMU VIM\s*$') {
                    throw "The existing managed block is incomplete."
                }
                else {
                    $updated = $original + "`n" + $block + "`n"
                }

                if ($updated -cne $original) {
                    [IO.File]::WriteAllText($stage, $updated, $utf8)
                    [PSCustomObject]@{ Stage = $stage; Target = $target; BackupName = $file }
                }
            }
            catch {
                Write-Warning "Could not stage the ConEmu Git Bash startup file $file. $($_.Exception.Message)"
            }
        }
    }

    if (-not $configPath) {
        return
    }

    # The Environment page's aliases are local to ConEmu's CMD consoles.
    try {
        $item = Get-Item -LiteralPath $configPath -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "ConEmu uses a linked settings file."
        }
        $xml = New-Object System.Xml.XmlDocument
        $xml.PreserveWhitespace = $true
        $xml.XmlResolver = $null
        $xml.Load($configPath)
        $profile = $xml.SelectSingleNode('/key[@name="Software"]/key[@name="ConEmu"]/key[@name=".Vanilla"]')
        if ($null -eq $profile) {
            throw "The default ConEmu settings profile was not found."
        }
        $environment = $profile.SelectSingleNode('value[@name="EnvironmentSet"]')
        if ($null -eq $environment) {
            $environment = $xml.CreateElement("value")
            $environment.SetAttribute("name", "EnvironmentSet")
            $environment.SetAttribute("type", "multi")
            [void]$profile.AppendChild($environment)
        }
        if ($environment.GetAttribute("type") -ne "multi") {
            throw "The ConEmu Environment setting has an unexpected format."
        }
        $aliasCommand = 'alias vim="' + $VimPath + '" -new_console:nh0i $*'
        $alias = $null
        foreach ($line in $environment.SelectNodes("line")) {
            $data = $line.GetAttribute("data")
            if ($data -match '^\s*alias\s+vim\s*=') {
                if ($data -notmatch '^alias vim="[^"]+" -new_console:nh0i \$\*$') {
                    Write-Warning "ConEmu already has a custom vim alias. It was kept."
                    return
                }
                $alias = $line
            }
        }
        if ($null -ne $alias -and $alias.GetAttribute("data") -ceq $aliasCommand) {
            return
        }
        if ($null -eq $alias) {
            $alias = $xml.CreateElement("line")
            [void]$environment.AppendChild($alias)
        }
        $alias.SetAttribute("data", $aliasCommand)
        $xmlStage = Join-Path $StageRoot "ConEmu-settings.xml"
        $xml.Save($xmlStage)
        [PSCustomObject]@{ Stage = $xmlStage; Target = $configPath; BackupName = "ConEmu-settings.xml" }
    }
    catch {
        Write-Warning "Could not stage the ConEmu CMD alias. $($_.Exception.Message)"
    }
}
