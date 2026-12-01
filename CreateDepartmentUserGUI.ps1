#requires -Version 5.1
#requires -Modules ActiveDirectory

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework

$departments = @(
    'Service_Direction'
    'Service_RH'
    'Service_Comptabilité'
    'Service_Commercial'
    'Service_Support'
    'Externes'
)

[xml]$layout = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Create employee account" Width="520" SizeToContent="Height" MaxHeight="720"
        WindowStartupLocation="CenterScreen" Background="#F4F6F8" FontFamily="Segoe UI" FontSize="14">
    <ScrollViewer VerticalScrollBarVisibility="Auto">
        <StackPanel Margin="24">
            <TextBlock FontSize="22" FontWeight="SemiBold" Text="Create employee account"/>
            <TextBlock Margin="0,3,0,10" Text="Fields marked * are required."/>
            <Label Padding="0,4" Content="Employee number *" Target="{Binding ElementName=EmployeeId}"/>
            <TextBox x:Name="EmployeeId" Padding="5" />
            <Label Padding="0,4" Content="First name *" Target="{Binding ElementName=FirstName}"/>
            <TextBox x:Name="FirstName" Padding="5" />
            <Label Padding="0,4" Content="Last name *" Target="{Binding ElementName=LastName}"/>
            <TextBox x:Name="LastName" Padding="5" />
            <Label Padding="0,4" Content="Department OU *" Target="{Binding ElementName=Department}"/>
            <ComboBox x:Name="Department" Padding="5" />
            <Label Padding="0,4" Content="Telephone number" Target="{Binding ElementName=Phone}"/>
            <TextBox x:Name="Phone" Padding="5" />
            <Label Padding="0,4" Content="E-mail" Target="{Binding ElementName=Email}"/>
            <TextBox x:Name="Email" Padding="5" />
            <Label Padding="0,4" Content="Temporary password *" Target="{Binding ElementName=Password}"/>
            <PasswordBox x:Name="Password" Padding="5" />
            <Button x:Name="Create" Content="Create account" HorizontalAlignment="Right"
                    Margin="0,15,0,0" Padding="18,6" IsDefault="True"/>
        </StackPanel>
    </ScrollViewer>
</Window>
'@
$window = [Windows.Markup.XamlReader]::Parse($layout.OuterXml)
$inputs = @{}
foreach ($name in @('EmployeeId', 'FirstName', 'LastName', 'Department', 'Phone', 'Email', 'Password')) {
    $inputs[$name] = $window.FindName($name)
}
$inputs.Department.ItemsSource = $departments
$create = $window.FindName('Create')
$window.Add_ContentRendered({ [void]$inputs.EmployeeId.Focus() })

$create.Add_Click({
    $user = $null
    $password = $null
    $create.IsEnabled = $false
    try {
        $employeeId = $inputs.EmployeeId.Text.Trim()
        $firstName = $inputs.FirstName.Text.Trim()
        $lastName = $inputs.LastName.Text.Trim()
        $department = $inputs.Department.SelectedItem
        $phone = $inputs.Phone.Text.Trim()
        $email = $inputs.Email.Text.Trim()
        $password = $inputs.Password.SecurePassword
        if ($employeeId -notmatch '^[a-zA-Z0-9_-]{1,16}$') {
            throw 'Enter an employee number using 1 to 16 letters, digits, underscores or hyphens, without the emp- prefix.'
        }
        if (!$firstName -or !$lastName -or !$department -or !$password.Length) {
            throw 'Enter both names, select a department, and enter a temporary password.'
        }

        $domain = Get-ADDomain
        $server = $domain.PDCEmulator
        $login = "emp-$employeeId"
        if (Get-ADUser -Filter {SamAccountName -eq $login -or EmployeeID -eq $employeeId} -Server $server) {
            throw "An account already uses login '$login' or employee number '$employeeId'."
        }
        $targetPath = "OU=$department,OU=Utilisateurs,$($domain.DistinguishedName)"
        $ou = Get-ADOrganizationalUnit -Identity $targetPath -Server $server
        $fullName = "$firstName $lastName"
        # Include the unique login in the object name so colleagues can share a full name.
        $objectName = "$fullName ($login)"
        if ($objectName.Length -gt 64) { $objectName = $login }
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

        $saved = Get-ADUser -Identity $user.ObjectGUID -Server $server -Properties DisplayName, EmployeeID, Department, OfficePhone, EmailAddress
        $summary = $saved | Select-Object SamAccountName, DisplayName, EmployeeID, GivenName, Surname, Department, OfficePhone, EmailAddress, Enabled, DistinguishedName | Format-List | Out-String
        [void][Windows.MessageBox]::Show($window, $summary.Trim(), 'Account created', 'OK', 'Information')
        foreach ($field in 'EmployeeId','FirstName','LastName','Phone','Email','Password') {
            $inputs[$field].Clear()
        }
        $inputs.Department.SelectedIndex = -1
        [void]$inputs.EmployeeId.Focus()
    } catch {
        $message = $_.Exception.Message
        if ($user) {
            $inputs.Password.Clear()
            $message = "Account '$login' was created in '$targetPath'. Check its attributes and enabled status before retrying." + [Environment]::NewLine + $message
        }
        [void][Windows.MessageBox]::Show($window, $message, 'Account creation', 'OK', 'Warning')
    } finally {
        if ($null -ne $password) { $password.Dispose() }
        $create.IsEnabled = $true
    }
})
[void]$window.ShowDialog()
