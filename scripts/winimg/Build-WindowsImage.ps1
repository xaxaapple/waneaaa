<#
Builds a ready-to-boot Windows 11 ARM64 disk image for the WinCore VM, natively on a windows-11-arm runner.

  1. fetch Microsoft's current ARM64 retail ESD (product catalog -> products.xml -> official CDN, SHA-1 verified)
  2. create a GPT disk (EFI + MSR + NTFS) inside an expandable VHDX-less VHD (diskpart, no Hyper-V needed)
  3. DISM /Apply-Image the Pro edition, add unattend + offline registry tweaks, optional NetKVM driver, bcdboot
  4. stream the raw disk through gzip and split it in parts small enough for a release asset

Everything comes from Microsoft's own servers at build time; nothing of Windows is stored in the repository.
#>
param(
    [string]$Lang = 'en-us',
    [string]$Build = '26100',          # preferred build prefix of the ESD (24H2/25H2); newest is used if none matches
    [int]$DiskGB = 32,
    [string]$Work = '',
    [string]$OutDir = 'out',
    [int]$PartMB = 1900,
    [switch]$SkipDrivers
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
function Log($m) { Write-Host ("[winimg] " + $m) }

# ---- work drive: the one with most free space
if (-not $Work) {
    $best = Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Free -gt 0 } | Sort-Object Free -Descending | Select-Object -First 1
    $Work = Join-Path ($best.Root) 'winimg-work'
}
New-Item -ItemType Directory -Force -Path $Work, $OutDir | Out-Null
Get-PSDrive -PSProvider FileSystem | ForEach-Object { Log ("drive {0}: free {1:N1} GB" -f $_.Name, ($_.Free / 1GB)) }
Log "work dir: $Work"

# ---- 1. catalog + ESD
# Windows Update metadata service lists several files; the catalog is the record named products.cab.
function Expand-Catalog([string]$Cab, [string]$Dir, [int]$Depth = 0) {
    New-Item -ItemType Directory -Force -Path $Dir | Out-Null
    & expand.exe $Cab -F:* $Dir | Out-Null
    $found = @()
    foreach ($f in (Get-ChildItem $Dir -Recurse -File)) {
        Log ("  catalog file: {0} ({1:N0} bytes)" -f $f.FullName.Substring($Work.Length), $f.Length)
        $fs = [System.IO.File]::OpenRead($f.FullName)
        $magic = New-Object byte[] 4
        [void]$fs.Read($magic, 0, 4)
        $fs.Dispose()
        if ($magic[0] -eq 0x4D -and $magic[1] -eq 0x53 -and $magic[2] -eq 0x43 -and $magic[3] -eq 0x46 -and $Depth -lt 3) {
            $found += Expand-Catalog $f.FullName (Join-Path $Dir ("n" + $Depth)) ($Depth + 1)   # a cab inside a cab
            continue
        }
        try {
            $t = [System.IO.File]::ReadAllText($f.FullName).TrimStart([char]0xFEFF).TrimStart()
            if ($t.StartsWith('<')) {
                $x = [xml]$t
                if ($x.SelectNodes('//File').Count -gt 0) { $found += ,$x }
            }
        } catch { }
    }
    return $found
}
function Get-Catalogs {
    $docs = @()
    $i = 0
    foreach ($ver in @('26100.0.0.0', '0.0.0.0')) {   # 24H2/25H2 branch first, then whatever is current
        $i++
        try {
            $body = '{"Products":"PN=Windows.Products.Cab.amd64&V=' + $ver + '","DeviceAttributes":"DUScan=1;OSVersion=10.0.26100.1"}'
            $r = Invoke-RestMethod -UseBasicParsing -Method POST -ContentType 'application/json' `
                -Uri 'https://fe3.delivery.mp.microsoft.com/UpdateMetadataService/updates/search/v1/bydeviceinfo' -Body $body
            $recs = @($r.FileLocations)
            Log ("metadata V={0}: {1} records: {2}" -f $ver, $recs.Count, (($recs | ForEach-Object { $_.FileName }) -join ', '))
            $rec = $recs | Where-Object { $_.FileName -eq 'products.cab' } | Select-Object -First 1
            if (-not $rec) { continue }
            Log "catalog $($ver): $($rec.Url)"
            $cab = Join-Path $Work "products$i.cab"
            Invoke-WebRequest -UseBasicParsing -Uri $rec.Url -OutFile $cab
            Log ("cab size {0:N0} bytes" -f (Get-Item $cab).Length)
            $docs += Expand-Catalog $cab (Join-Path $Work "cab$i")
        } catch { Log "catalog V=$ver failed: $($_.Exception.Message)" }
    }
    if (-not $docs) {
        Log 'falling back to the old fixed-URL catalog (21H2, build 22000)'
        $cab = Join-Path $Work 'products_old.cab'
        Invoke-WebRequest -UseBasicParsing -Uri 'https://go.microsoft.com/fwlink?linkid=2156292' -OutFile $cab
        $docs += Expand-Catalog $cab (Join-Path $Work 'cab_old')
    }
    if (-not $docs) { throw 'no product catalog could be read' }
    return $docs
}
$files = @()
foreach ($d in (Get-Catalogs)) {
    $files += @($d.SelectNodes('//File') | Where-Object { $_.Architecture -eq 'ARM64' -and $_.LanguageCode -eq $Lang -and $_.FilePath })
}
if (-not $files) { throw "no ARM64 $Lang ESD in the catalogs" }
Log ("{0} ARM64 {1} ESD entries in total" -f $files.Count, $Lang)
$pro = @($files | Where-Object { $_.Edition -eq 'Professional' -or $_.FileName -match 'CLIENTPRO' })
if ($pro) { $files = $pro }
function BuildKey($f) { $p = ($f.FileName -split '\.'); return ([int64]$p[0]) * 100000 + ([int64]$p[1]) }
$pick = @()
foreach ($pref in @($Build, '26200', '26100')) {
    $pick = @($files | Where-Object { $_.FileName -like "$pref.*" })
    if ($pick) { break }
}
if (-not $pick) { $pick = $files }
$esdInfo = $pick | Sort-Object { BuildKey $_ } -Descending | Select-Object -First 1
Log ("ESD: {0} ({1:N2} GB)" -f $esdInfo.FileName, ([double]$esdInfo.Size / 1GB))
$esd = Join-Path $Work 'install.esd'
for ($try = 1; $try -le 3; $try++) {
    try {
        Invoke-WebRequest -UseBasicParsing -Uri $esdInfo.FilePath -OutFile $esd
        break
    } catch { Log "download attempt $try failed: $($_.Exception.Message)"; if ($try -eq 3) { throw } ; Start-Sleep 15 }
}
if ($esdInfo.Sha256) {
    $h = (Get-FileHash -Algorithm SHA256 -LiteralPath $esd).Hash
    if ($h -ne ([string]$esdInfo.Sha256).ToUpper()) { throw "ESD SHA-256 mismatch: $h vs $($esdInfo.Sha256)" }
    Log 'ESD SHA-256 ok'
} elseif ($esdInfo.Sha1) {
    $h = (Get-FileHash -Algorithm SHA1 -LiteralPath $esd).Hash
    if ($h -ne ([string]$esdInfo.Sha1).ToUpper()) { throw "ESD SHA-1 mismatch: $h vs $($esdInfo.Sha1)" }
    Log 'ESD SHA-1 ok'
}

# ---- pick the Pro image index
$info = & dism.exe /Get-WimInfo /WimFile:$esd | Out-String
$idx = $null
foreach ($m in [regex]::Matches($info, 'Index : (\d+)\s+Name : ([^\r\n]+)')) {
    if ($m.Groups[2].Value.Trim() -eq 'Windows 11 Pro') { $idx = [int]$m.Groups[1].Value }
}
if (-not $idx) { Log $info; throw 'Windows 11 Pro image not found in the ESD' }
Log "Windows 11 Pro is image index $idx"

# ---- 2. disk
$vhd = Join-Path $Work 'win.vhd'
$before = @(Get-Disk | ForEach-Object Number)
$dp = @"
create vdisk file="$vhd" maximum=$($DiskGB * 1024) type=expandable
attach vdisk
"@
$dpFile = Join-Path $Work 'dp1.txt'; $dp | Set-Content -Encoding ASCII $dpFile
& diskpart.exe /s $dpFile | Out-Host
$disk = Get-Disk | Where-Object { $before -notcontains $_.Number } | Select-Object -First 1
if (-not $disk) { throw 'virtual disk did not attach' }
$dn = $disk.Number
Log "virtual disk is disk $dn"
function FreeLetter($prefer) {
    $used = (Get-PSDrive -PSProvider FileSystem).Name
    foreach ($c in ($prefer.ToCharArray() + ('RSTUVWXYZ'.ToCharArray()))) { if ($used -notcontains [string]$c) { return [string]$c } }
}
Initialize-Disk -Number $dn -PartitionStyle GPT
$ls = FreeLetter 'S'
New-Partition -DiskNumber $dn -Size 100MB -GptType '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}' -DriveLetter $ls | Out-Null
Format-Volume -DriveLetter $ls -FileSystem FAT32 -NewFileSystemLabel 'System' -Confirm:$false | Out-Null
New-Partition -DiskNumber $dn -Size 16MB -GptType '{e3c9e316-0b5c-4db8-817d-f92df00215ae}' | Out-Null
$lw = FreeLetter 'W'
New-Partition -DiskNumber $dn -UseMaximumSize -GptType '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}' -DriveLetter $lw | Out-Null
Format-Volume -DriveLetter $lw -FileSystem NTFS -NewFileSystemLabel 'Windows' -Confirm:$false | Out-Null
Log "ESP $($ls): , Windows $($lw):"

# ---- 3. apply
Log 'DISM /Apply-Image ...'
$applyDir = "/ApplyDir:${lw}:\"
& dism.exe /Apply-Image /ImageFile:$esd /Index:$idx $applyDir | Out-Host
if ($LASTEXITCODE -ne 0) { throw "DISM apply failed ($LASTEXITCODE)" }
Remove-Item $esd -Force

# unattend: local account "user" without password, auto logon, OOBE network/account skipped, no recovery loops
$unattend = @'
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
  <settings pass="specialize">
    <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="arm64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <ComputerName>WINCORE</ComputerName>
    </component>
    <component name="Microsoft-Windows-Deployment" processorArchitecture="arm64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <RunSynchronous>
        <RunSynchronousCommand wcm:action="add"><Order>1</Order><Path>reg add HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\OOBE /v BypassNRO /t REG_DWORD /d 1 /f</Path></RunSynchronousCommand>
        <RunSynchronousCommand wcm:action="add"><Order>2</Order><Path>reg add HKLM\SYSTEM\CurrentControlSet\Control\BitLocker /v PreventDeviceEncryption /t REG_DWORD /d 1 /f</Path></RunSynchronousCommand>
      </RunSynchronous>
    </component>
  </settings>
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-International-Core" processorArchitecture="arm64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <InputLocale>0409:00000409</InputLocale><SystemLocale>en-US</SystemLocale><UILanguage>en-US</UILanguage><UserLocale>en-US</UserLocale>
    </component>
    <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="arm64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <OOBE>
        <HideEULAPage>true</HideEULAPage><HideLocalAccountScreen>true</HideLocalAccountScreen>
        <HideOEMRegistrationScreen>true</HideOEMRegistrationScreen><HideOnlineAccountScreens>true</HideOnlineAccountScreens>
        <HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE><ProtectYourPC>3</ProtectYourPC>
      </OOBE>
      <UserAccounts><LocalAccounts><LocalAccount wcm:action="add">
        <Password><Value></Value><PlainText>true</PlainText></Password>
        <DisplayName>user</DisplayName><Group>Administrators</Group><Name>user</Name>
      </LocalAccount></LocalAccounts></UserAccounts>
      <AutoLogon><Password><Value></Value><PlainText>true</PlainText></Password><Enabled>true</Enabled><LogonCount>999</LogonCount><Username>user</Username></AutoLogon>
      <FirstLogonCommands>
        <SynchronousCommand wcm:action="add"><Order>1</Order>
          <CommandLine>cmd /c "powercfg /h off &amp; powercfg /change monitor-timeout-ac 0 &amp; powercfg /change standby-timeout-ac 0"</CommandLine></SynchronousCommand>
        <SynchronousCommand wcm:action="add"><Order>2</Order>
          <CommandLine>cmd /c "bcdedit /set {default} bootmenupolicy standard &amp; bcdedit /set {default} recoveryenabled no"</CommandLine></SynchronousCommand>
      </FirstLogonCommands>
    </component>
  </settings>
</unattend>
'@
New-Item -ItemType Directory -Force -Path "${lw}:\Windows\Panther" | Out-Null
Set-Content -Path "${lw}:\Windows\Panther\unattend.xml" -Value $unattend -Encoding UTF8

# offline registry: no device encryption, skip network onboarding
& reg.exe load HKLM\OFFSYS "${lw}:\Windows\System32\config\SYSTEM" | Out-Null
& reg.exe add HKLM\OFFSYS\ControlSet001\Control\BitLocker /v PreventDeviceEncryption /t REG_DWORD /d 1 /f | Out-Null
[gc]::Collect(); & reg.exe unload HKLM\OFFSYS | Out-Null
& reg.exe load HKLM\OFFSOFT "${lw}:\Windows\System32\config\SOFTWARE" | Out-Null
& reg.exe add HKLM\OFFSOFT\Microsoft\Windows\CurrentVersion\OOBE /v BypassNRO /t REG_DWORD /d 1 /f | Out-Null
[gc]::Collect(); & reg.exe unload HKLM\OFFSOFT | Out-Null

# optional: virtio-net driver (NetKVM) so the guest gets network once libslirp is in the app
if (-not $SkipDrivers) {
    try {
        $iso = Join-Path $Work 'virtio-win.iso'
        Invoke-WebRequest -UseBasicParsing -Uri 'https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/stable-virtio/virtio-win.iso' -OutFile $iso
        $img = Mount-DiskImage -ImagePath $iso -PassThru
        $dl = ($img | Get-Volume).DriveLetter
        $src = "${dl}:\NetKVM\w11\ARM64"
        if (Test-Path $src) {
            $imgArg = "/Image:${lw}:\"
            & dism.exe $imgArg /Add-Driver /Driver:$src /Recurse | Out-Host
        } else { Log "NetKVM ARM64 folder not found in virtio-win.iso" }
        Dismount-DiskImage -ImagePath $iso | Out-Null
        Remove-Item $iso -Force
    } catch { Log "driver injection skipped: $($_.Exception.Message)" }
}

# ---- bootloader
& bcdboot.exe "${lw}:\Windows" /s "${ls}:" /f UEFI | Out-Host
if ($LASTEXITCODE -ne 0) { throw "bcdboot failed ($LASTEXITCODE)" }
& bcdedit.exe /store "${ls}:\EFI\Microsoft\Boot\BCD" /set '{default}' recoveryenabled no | Out-Null
& bcdedit.exe /store "${ls}:\EFI\Microsoft\Boot\BCD" /set '{default}' bootmenupolicy standard | Out-Null
# fallback path: EDK2 starts \EFI\BOOT\BOOTAA64.EFI when NVRAM holds no boot entry (fresh vars.fd)
New-Item -ItemType Directory -Force -Path "${ls}:\EFI\Boot" | Out-Null
Copy-Item "${ls}:\EFI\Microsoft\Boot\bootmgfw.efi" "${ls}:\EFI\Boot\bootaa64.efi" -Force
Log 'bootloader installed'

# ---- 4. raw disk -> gzip -> parts
& fsutil.exe volume dismount "${lw}:" | Out-Null
& fsutil.exe volume dismount "${ls}:" | Out-Null
$size = (Get-Disk -Number $dn).Size
Log ("streaming {0:N1} GB raw disk through gzip" -f ($size / 1GB))
$gz = Join-Path $Work 'windows11.img.gz'
$src = [System.IO.FileStream]::new("\\.\PhysicalDrive$dn", [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite, 1MB)
$dst = [System.IO.File]::Create($gz)
$z = [System.IO.Compression.GZipStream]::new($dst, [System.IO.Compression.CompressionLevel]::Fastest)
$buf = New-Object byte[] (4MB)
$left = [int64]$size
while ($left -gt 0) {
    [int64]$cap = $buf.Length
    if ($left -lt $cap) { $want = [int]$left } else { $want = [int]$cap }
    $n = $src.Read($buf, 0, $want)
    if ($n -le 0) { throw "short read at $($size - $left)" }
    $z.Write($buf, 0, $n)
    $left -= $n
}
$z.Dispose(); $dst.Dispose(); $src.Dispose()
Log ("gzip: {0:N2} GB" -f ((Get-Item $gz).Length / 1GB))
"select vdisk file=`"$vhd`"`ndetach vdisk" | Set-Content -Encoding ASCII (Join-Path $Work 'dp2.txt')
& diskpart.exe /s (Join-Path $Work 'dp2.txt') | Out-Null
Remove-Item $vhd -Force -ErrorAction SilentlyContinue

# split
$in = [System.IO.File]::OpenRead($gz)
$part = 0; $chunk = [int64]$PartMB * 1MB
$b = New-Object byte[] (8MB)
while ($in.Position -lt $in.Length) {
    $name = Join-Path $OutDir ("windows11.img.gz.{0:D3}" -f $part)
    $o = [System.IO.File]::Create($name)
    $w = [int64]0
    while ($w -lt $chunk -and $in.Position -lt $in.Length) {
        [int64]$room = $chunk - $w
        [int64]$blen = $b.Length
        if ($room -lt $blen) { $take = [int]$room } else { $take = [int]$blen }
        $n = $in.Read($b, 0, $take)
        $o.Write($b, 0, $n); $w += $n
    }
    $o.Dispose(); $part++
}
$in.Dispose()
Get-ChildItem $OutDir | ForEach-Object { Log ("{0}  {1:N0} MB" -f $_.Name, ($_.Length / 1MB)) }
Get-ChildItem $OutDir -Filter 'windows11.img.gz.*' | ForEach-Object { "{0}  {1}" -f (Get-FileHash -Algorithm SHA256 $_.FullName).Hash.ToLower(), $_.Name } | Set-Content -Encoding ASCII (Join-Path $OutDir 'SHA256SUMS')
"disk_bytes=$size" | Set-Content -Encoding ASCII (Join-Path $OutDir 'DISK_SIZE.txt')
Log 'done'
