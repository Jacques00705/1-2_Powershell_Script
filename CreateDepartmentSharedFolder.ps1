#requires -Version 5.1
#requires -RunAsAdministrator
#requires -Modules ActiveDirectory, SmbShare
[CmdletBinding()]
param(
    [ValidatePattern('^[A-Za-z]:\\')]
    [string]$RootPath = 'C:\SharedFolder',
    [ValidatePattern('^[\p{L}\p{N}_-]{1,80}$')]
    [string]$ShareName = 'SharedFolder'
)

$ErrorActionPreference = 'Stop'
$RootPath = [IO.Path]::GetFullPath($RootPath).TrimEnd('\')
$parent = [IO.Path]::GetDirectoryName($RootPath)
if (-not $parent -or -not [IO.Directory]::Exists($parent)) {
    throw 'Choose a new folder under an existing local directory.'
}
if ((Test-Path -LiteralPath $RootPath) -or (Get-SmbShare | Where-Object Name -eq $ShareName)) {
    throw "The target folder or share already exists. Choose a new RootPath and an unused ShareName."
}

$departments = [ordered]@{
    Direction     = @('DL_Direction_RW')
    RH            = @('DL_RH_RW', 'DL_RH_R')
    Comptabilité  = @('DL_Comptabilité_RW', 'DL_Comptabilité_R')
    Commercial    = @('DL_Commercial_RW', 'DL_Commercial_R')
    Support       = @('DL_Support_RW', 'DL_Support_R')
}

# Resolve every account before making changes. Use SIDs for NTFS rules.
$names = @('DL_Commun_RW', 'DL_Commun_R') + @(
    foreach ($department in $departments.Keys) { $departments[$department] }
)
$domain = (Get-ADDomain -Current LocalComputer).DNSRoot
$groups = @{}
$change = @()
$read = @()
foreach ($name in $names) {
    $group = Get-ADGroup -Identity $name -Server $domain
    if ($group.GroupCategory -ne 'Security') { throw "$name is not a security group." }
    $groups[$name] = $group.SID
    $account = $group.SID.Translate([System.Security.Principal.NTAccount]).Value
    if ($name.EndsWith('_RW')) { $change += $account } else { $read += $account }
}

$admins = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
$system = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-18')
$allChildren = [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'

function Add-Allow {
    param($Acl, $Sid, $Rights, $Inheritance = 'None', $Propagation = 'None')
    $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
        $Sid, $Rights, $Inheritance, $Propagation, 'Allow'
    )
    $Acl.AddAccessRule($rule)
}

function New-FolderAcl {
    $acl = [System.Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    $acl.SetOwner($admins)
    Add-Allow $acl $admins FullControl $allChildren
    Add-Allow $acl $system FullControl $allChildren
    return $acl
}

# Build the tree privately. Publish it only after every ACL is ready.
$stage = Join-Path $parent ([guid]::NewGuid().ToString())
$stageInfo = [IO.DirectoryInfo]::new($stage)
$stageInfo.Create((New-FolderAcl))
try {
    foreach ($department in $departments.Keys) {
        $acl = New-FolderAcl
        foreach ($name in $departments[$department]) {
            if ($name.EndsWith('_RW')) {
                # Modify applies to this folder, its subfolders, and its files.
                Add-Allow $acl $groups[$name] Modify $allChildren
            } else {
                Add-Allow $acl $groups[$name] ReadAndExecute $allChildren
            }
        }
        $child = [IO.DirectoryInfo]::new((Join-Path $stage $department))
        $child.Create($acl)
    }

    $rootAcl = New-FolderAcl
    Add-Allow $rootAcl $groups['DL_Commun_RW'] Modify $allChildren
    Add-Allow $rootAcl $groups['DL_Commun_R'] ReadAndExecute $allChildren
    # Department folders already have protected ACLs. Common rules apply to
    # ordinary public content created later, including files at the root.
    foreach ($department in $departments.Keys) {
        foreach ($name in $departments[$department]) {
            Add-Allow $rootAcl $groups[$name] ReadAndExecute
        }
    }
    $stageInfo.SetAccessControl($rootAcl)
    [IO.Directory]::Move($stage, $RootPath)
} finally {
    # Never recursively delete data after a failure.
    if ([IO.Directory]::Exists($stage)) { Write-Warning "Unpublished staging folder: $stage" }
}

$shareParams = @{
    Name = $ShareName
    Path = $RootPath
    FullAccess = $admins.Translate([System.Security.Principal.NTAccount]).Value
    ChangeAccess = $change
    ReadAccess = $read
    FolderEnumerationMode = 'AccessBased'
}
try {
    New-SmbShare @shareParams | Out-Null
} catch {
    throw "Folder permissions are ready at '$RootPath', but SMB publication failed: $_"
}
Write-Host "Share ready: \\$env:COMPUTERNAME\$ShareName"
Get-SmbShareAccess -Name $ShareName
