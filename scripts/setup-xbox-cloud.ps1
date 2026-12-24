$ErrorActionPreference = 'Stop'

$packages = @(
    @{ Name = 'Gaming Services'; Id = '9MWPM2CQNLHN'; Appx = 'Microsoft.GamingServices' },
    @{ Name = 'Xbox Identity Provider'; Id = '9WZDNCRD1HKW'; Appx = 'Microsoft.XboxIdentityProvider' },
    @{ Name = 'Xbox app'; Id = '9MV0B5HZVK9Z'; Appx = 'Microsoft.GamingApp' }
)

foreach ($package in $packages) {
    $installed = Get-AppxPackage -Name $package.Appx -ErrorAction SilentlyContinue
    if ($installed -and $installed.Status -eq 'Ok') {
        Write-Host "$($package.Name) already installed: $($installed.Version)" -ForegroundColor Green
        continue
    }

    Write-Host "Installing $($package.Name)..." -ForegroundColor Cyan
    & winget install --id $package.Id -s msstore --accept-source-agreements --accept-package-agreements --disable-interactivity
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to install $($package.Name) (winget exit code $LASTEXITCODE)."
    }
}

foreach ($package in $packages) {
    $installed = Get-AppxPackage -Name $package.Appx -ErrorAction SilentlyContinue
    if (-not $installed -or $installed.Status -ne 'Ok') {
        throw "$($package.Name) is not installed correctly."
    }
    Write-Host "$($package.Name): $($installed.Version) / $($installed.Status)" -ForegroundColor Green
}

Write-Host 'Opening Xbox app. Sign in there with the same Xbox account.' -ForegroundColor Yellow
$xboxApp = Get-StartApps | Where-Object { $_.Name -eq 'Xbox' -or $_.AppID -like 'Microsoft.GamingApp*' } | Select-Object -First 1
if (-not $xboxApp) {
    throw 'Xbox app is installed but its Start app ID was not found.'
}
Start-Process explorer.exe "shell:AppsFolder\$($xboxApp.AppID)"
