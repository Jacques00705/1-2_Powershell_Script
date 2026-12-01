#requires -Version 5.1
#requires -Modules ActiveDirectory

$ErrorActionPreference = 'Stop'
$domain = Get-ADDomain
$server = $domain.PDCEmulator
$departments = @(
    'Service_Direction'
    'Service_RH'
    'Service_Comptabilité'
    'Service_Commercial'
    'Service_Support'
    'Externes'
)

do {
    $employeeId = (Read-Host 'Employee number (without emp- prefix)').Trim()
    if ($employeeId -notmatch '^[a-zA-Z0-9_-]{1,16}$') {
        Write-Warning 'Enter 1 to 16 letters, digits, underscores or hyphens.'
    }
} until ($employeeId -match '^[a-zA-Z0-9_-]{1,16}$')

$login = "emp-$employeeId"
if (Get-ADUser -Filter {SamAccountName -eq $login -or EmployeeID -eq $employeeId} -Server $server) {
    throw "An account already uses login '$login' or employee number '$employeeId'."
}

function Read-RequiredText([string]$Prompt) {
    do {
        $value = (Read-Host $Prompt).Trim()
    } until ($value.Length -gt 0)
    return $value
}

$firstName = Read-RequiredText 'First name (given name)'
$lastName = Read-RequiredText 'Last name (family name)'
$fullName = "$firstName $lastName"

for ($i = 0; $i -lt $departments.Count; $i++) {
    Write-Host ('{0}. {1}' -f ($i + 1), $departments[$i])
}
do {
    $choice = (Read-Host 'Select a department (1-6)').Trim()
} until ($choice -match '^[1-6]$')

$department = $departments[([int]$choice - 1)]
$targetPath = "OU=$department,OU=Utilisateurs,$($domain.DistinguishedName)"
$ou = Get-ADOrganizationalUnit -Identity $targetPath -Server $server

$phone = (Read-Host 'Telephone number (optional, press Enter to skip)').Trim()
$email = (Read-Host 'E-mail address (optional, press Enter to skip)').Trim()

# Include the unique login in the object name so colleagues can share a full name.
$objectName = "$fullName ($login)"
if ($objectName.Length -gt 64) { $objectName = $login }

$password = Read-Host "Temporary password for $login" -AsSecureString
$params = @{
    Name                  = $objectName
    SamAccountName        = $login
    UserPrincipalName     = "$login@$($domain.DNSRoot)"
    Path                  = $ou.DistinguishedName
    Server                = $server
    Enabled               = $false
    PassThru              = $true
}

# Enable only after the domain accepts the password and first-logon setting.
$user = New-ADUser @params
try {
    # Write employee details to the newly created account on the same DC.
    $details = @{
        Identity    = $user.ObjectGUID
        Server      = $server
        EmployeeID  = $employeeId
        DisplayName = $employeeId
        GivenName   = $firstName
        Surname     = $lastName
        Department  = $department
    }
    if ($phone) { $details.OfficePhone = $phone }
    if ($email) { $details.EmailAddress = $email }
    Set-ADUser @details

    Set-ADAccountPassword -Identity $user.ObjectGUID -Reset -NewPassword $password -Server $server
    Set-ADUser -Identity $user.ObjectGUID -ChangePasswordAtLogon $true -Server $server
    Enable-ADAccount -Identity $user.ObjectGUID -Server $server
} catch {
    throw "Account '$login' was created in '$targetPath'. Check its status before retrying. $($_.Exception.Message)"
} finally {
    $password.Dispose()
}

Get-ADUser -Identity $user.ObjectGUID -Server $server -Properties DisplayName, EmployeeID, Department, OfficePhone, EmailAddress |
    Select-Object DisplayName, EmployeeID, GivenName, Surname, Department, OfficePhone, EmailAddress, SamAccountName, UserPrincipalName, Enabled, DistinguishedName |
    Format-List
