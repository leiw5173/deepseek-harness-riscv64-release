param(
    [Parameter(Mandatory)][string]$Gh,
    [Parameter(Mandatory)][string]$Fingerprint,
    [string]$Repository = 'leiw5173/deepseek-harness-riscv64-release',
    [string]$Distro = 'Ubuntu',
    [string]$KeyHome = '/var/lib/dsh-bianbu-signing',
    [string]$Proxy,
    [string]$LogPath,
    [string]$StateDirectory,
    [string]$LocalBundle,
    [long]$RunId,
    [switch]$Upload
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$project = Split-Path -Parent $PSScriptRoot
$state = if ($StateDirectory) { [IO.Path]::GetFullPath($StateDirectory) } else { Join-Path $project '.work\community' }
$wsl = Join-Path $env:SystemRoot 'System32\wsl.exe'
$artifact = 'bianbu-community-upload'
$receiptName = 'bianbu-community-submission.json'
$scheduled = -not $RunId

if ($Upload -and -not (Test-Path -LiteralPath (Join-Path $state 'enabled'))) {
    if ($RunId) { throw 'Public upload is paused pending Bianbu key registration.' }
    return
}
if ($LogPath) { Start-Transcript -LiteralPath $LogPath -Append | Out-Null }
if ($Proxy) {
    $env:HTTP_PROXY = $Proxy
    $env:HTTPS_PROXY = $Proxy
}
if ($scheduled) {
    if ($LocalBundle) { throw 'A local bundle requires an explicit Bianbu preparation run.' }
    $query = '[.[] | select(.conclusion=="success")][0].databaseId // empty'
    $latest = & $Gh run list -R $Repository --workflow community.yml --branch main --event schedule --limit 15 --json databaseId,conclusion --jq $query
    if ($LASTEXITCODE -ne 0) { throw 'Could not find a prepared Bianbu upload.' }
    if (-not $latest) {
        Write-Output 'No successful scheduled Bianbu preparation is available.'
        return
    }
    $RunId = [long]$latest
}
$run = & $Gh run view $RunId -R $Repository --json conclusion,event,headBranch,workflowName | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $run.headBranch -ne 'main' -or
    $run.workflowName -ne 'Prepare Bianbu community upload' -or $run.conclusion -ne 'success' -or
    ($scheduled -and $run.event -ne 'schedule')) {
    throw 'The run is not a successful Bianbu preparation on main.'
}
$artifacts = & $Gh api "repos/$Repository/actions/runs/$RunId/artifacts" --jq '[.artifacts[] | select(.expired == false) | .name]'
if ($LASTEXITCODE -ne 0) { throw 'Could not verify the preparation artifact.' }
if ($artifact -notin ($artifacts | ConvertFrom-Json)) {
    Write-Output "Bianbu preparation run $RunId has no eligible upload artifact."
    return
}

if ($LocalBundle) {
    $folder = (Resolve-Path -LiteralPath $LocalBundle).Path
} else {
    $folder = Join-Path $state "$RunId"
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
        $download = Join-Path $state ('.download-{0}-{1}' -f $RunId, [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $download | Out-Null
        try {
            & $Gh run download $RunId -R $Repository --name $artifact --dir $download
            if ($LASTEXITCODE -ne 0) { throw 'Could not download the verified preparation.' }
            Move-Item -LiteralPath $download -Destination $folder
        } finally {
            if (Test-Path -LiteralPath $download -PathType Container) {
                $partial = Get-Item -LiteralPath $download
                if ($partial.Parent.FullName -eq (Get-Item -LiteralPath $state).FullName -and
                    $partial.Name -match '^\.download-[1-9][0-9]*-[0-9a-f]{32}$') {
                    Remove-Item -LiteralPath $partial.FullName -Recurse -Force
                }
            }
        }
    }
}
$list = @(Get-ChildItem -LiteralPath $folder -Filter '*.changes' -File)
if ($list.Count -ne 1 -or $list[0].Name -notmatch '^deepseek-harness_(?<upstream>[0-9]+\.[0-9]+\.[0-9]+(?:~(?:alpha|beta|rc)\.[0-9]+)?)-(?<revision>[1-9][0-9]*)_riscv64\.changes$') {
    throw 'Expected exactly one DeepSeek Harness riscv64 upload.'
}
$changes = $list[0].FullName
$release = 'dsh-v{0}-bianbu.{1}' -f $Matches['upstream'].Replace('~', '-'), $Matches['revision']
$releaseInfo = & $Gh api "repos/$Repository/releases/tags/$release" | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $releaseInfo.draft -or $releaseInfo.author.login -ne 'github-actions[bot]') {
    throw 'The upload no longer corresponds to a verified GitHub release.'
}
if ($scheduled -and ($releaseInfo.prerelease -ne $false -or $release -notmatch '^dsh-v[0-9]+\.[0-9]+\.[0-9]+-bianbu\.[1-9][0-9]*$')) {
    throw "Scheduled Bianbu submission requires a stable release: $release"
}
if ($Upload -and $receiptName -in $releaseInfo.assets.name) { return }

$debName = [IO.Path]::GetFileNameWithoutExtension($changes) + '.deb'
$digest = 'sha256:' + (Get-FileHash -LiteralPath (Join-Path $folder $debName) -Algorithm SHA256).Hash.ToLowerInvariant()
$debAsset = @($releaseInfo.assets | Where-Object Name -EQ $debName.Replace('~', '.'))
if ($debAsset.Count -ne 1 -or $debAsset[0].digest -ne $digest) {
    throw 'The submission binary differs from the verified GitHub release.'
}
$receiptDirectory = Join-Path (Join-Path $state 'receipts') $release
$receipt = Join-Path $receiptDirectory $receiptName
if (-not $Upload -or -not (Test-Path -LiteralPath $receipt)) {
    $scriptPath = Join-Path $project 'scripts\submit-community-upload.sh'
    $linuxScript = & $wsl -d $Distro --exec wslpath -a $scriptPath
    $linuxChanges = & $wsl -d $Distro --exec wslpath -a $changes
    $mode = if ($Upload) { 'upload' } else { 'check' }
    & $wsl -d $Distro -u root --exec /usr/bin/env "GNUPGHOME=$KeyHome" "BIANBU_UPLOAD_FINGERPRINT=$Fingerprint" /bin/bash $linuxScript $linuxChanges $mode
    if ($LASTEXITCODE -ne 0) { throw "Bianbu submission $mode failed." }
    if ($Upload) {
        New-Item -ItemType Directory -Force -Path $receiptDirectory | Out-Null
        @{
            release = $release
            actions_run = $RunId
            ftp_submitted_at = [DateTime]::UtcNow.ToString('o')
            suite = 'experimental'
            binary_digest = $digest
        } | ConvertTo-Json | Set-Content -LiteralPath $receipt -Encoding ascii
    }
}
if ($Upload) {
    & $Gh release upload $release $receipt -R $Repository
    if ($LASTEXITCODE -ne 0) { throw 'The upload succeeded, but the GitHub receipt could not be saved.' }
}
