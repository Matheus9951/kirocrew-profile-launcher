# Kiro Crew - Launcher de perfis (WPF)
# Uso:  powershell -STA -File iniciar-kirocrew.ps1            -> abre o launcher
#       ... -Snapshot C:\caminho\tela.png [-Manager]          -> salva uma imagem da tela e sai (teste)
#       ... -Open <id>                                        -> abre o perfil direto, sem janela
param([string]$Snapshot, [switch]$Manager, [string]$Open)

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem

# Solta o launcher do console. Sem isso, o KiroCrew.exe se prende na janela preta
# e fechar a janela fecha o Kiro junto.
Add-Type -Namespace KcLauncher -Name Console -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern bool FreeConsole();
'@
function Hide-OwnConsole {
    $ok = [KcLauncher.Console]::FreeConsole()
    # O Windows Terminal só fecha a aba quando o conhost (dono do console) sai.
    Get-CimInstance Win32_Process -Filter "ParentProcessId=$PID AND Name='conhost.exe'" -ErrorAction SilentlyContinue |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    if ($env:KC_DEBUG) { Add-Content "$env:TEMP\kc-launcher-debug.txt" "$(Get-Date -f HH:mm:ss) FreeConsole=$ok pid=$PID" }
}

$ErrorActionPreference = 'Stop'
$script:Exe          = "$env:LOCALAPPDATA\Programs\KiroCrew\KiroCrew.exe"
$script:ConfigPath   = Join-Path $PSScriptRoot 'perfis.json'
$script:BackupDir    = Join-Path $env:USERPROFILE '.kiro\crew-backups'
$script:DefaultHome  = Join-Path $env:USERPROFILE '.kiro\crew'
$script:DefaultUData = Join-Path $env:APPDATA 'kirocrew-desktop'
$script:Palette      = @('#8B5CF6','#FF7A1A','#22C55E','#3B82F6','#EC4899','#EAB308','#14B8A6','#F43F5E')
$script:Jobs         = New-Object System.Collections.ArrayList

# ======================================================================
#  Configuração
# ======================================================================
function New-Profile($id, $nome, $icone, $cor, $dataHome, $porta, $userData) {
    [pscustomobject]@{ id = $id; nome = $nome; icone = $icone; cor = $cor
        home = $dataHome; porta = $porta; userData = $userData; ultimoUso = $null; criadoEm = (Get-Date).ToString('o')
        conta = $null; contaId = $null }
}

function New-Account($id, $nome, $provider, $startUrl, $region) {
    [pscustomobject]@{ id = $id; nome = $nome; provider = $provider; startUrl = $startUrl; region = $region }
}

function Get-DefaultAccounts {
    @(
        # Contas de Identity Center (IdC) da sua empresa: adicione pelo botão "+ Nova conta".
        (New-Account 'builder'   'Builder ID'   'builder_id' $null $null),
        (New-Account 'google'    'Google'       'google'     $null $null),
        (New-Account 'github'    'GitHub'       'github'     $null $null)
    )
}

function Save-Config {
    $script:Cfg | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $script:ConfigPath -Encoding UTF8
}

function Load-Config {
    if (Test-Path -LiteralPath $script:ConfigPath) {
        $c = Get-Content -LiteralPath $script:ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $c.perfis = @($c.perfis)
        if (-not ($c.PSObject.Properties.Name -contains 'contas')) { $c | Add-Member -NotePropertyName contas -NotePropertyValue (Get-DefaultAccounts) }
        $c.contas = @($c.contas)
        foreach ($p in $c.perfis) {
            foreach ($k in 'conta', 'contaId') { if (-not ($p.PSObject.Properties.Name -contains $k)) { $p | Add-Member -NotePropertyName $k -NotePropertyValue $null } }
        }
        $script:Cfg = $c
        Save-Config
        return
    }
    $script:Cfg = [pscustomobject]@{
        usuario = [Environment]::UserName; padrao = 'pessoal'; autoSegundos = 0; fecharAoAbrir = $true
        contas  = (Get-DefaultAccounts)
        perfis  = @(
            (New-Profile 'pessoal'  'Pessoal'  ([char]::ConvertFromUtf32(0x1F47B)) '#8B5CF6' $null $null $null),
            (New-Profile 'trabalho' 'Trabalho' ([char]::ConvertFromUtf32(0x1F4BC)) '#FF7A1A' (Join-Path $env:USERPROFILE '.kiro\crew-trabalho') 8802 (Join-Path $env:APPDATA 'KiroCrew-trabalho'))
        )
    }
    Save-Config
}

function Get-ProfileById($id) { $script:Cfg.perfis | Where-Object { $_.id -eq $id } | Select-Object -First 1 }
function Test-Principal($p)   { -not $p.home }
function Get-DataHome($p)     { if ($p.home) { $p.home } else { $script:DefaultHome } }
function Get-UData($p)        { if ($p.userData) { $p.userData } else { $script:DefaultUData } }

# ======================================================================
#  Processos
# ======================================================================
function Get-KcProcs { @(Get-CimInstance Win32_Process -Filter "Name='KiroCrew.exe'" -ErrorAction SilentlyContinue) }

function Get-ProcUData($proc) {
    $m = [regex]::Match([string]$proc.CommandLine, '--user-data-dir=(?:"([^"]+)"|(\S+))')
    if (-not $m.Success) { return $null }
    if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[2].Value }
}

function Get-ProfileProcs($p, $procs) {
    $want = (Get-UData $p).TrimEnd('\')
    @($procs | Where-Object {
        $u = Get-ProcUData $_
        if ($u) { $u.TrimEnd('\') -ieq $want } else { Test-Principal $p }
    })
}

function Start-KcProfile($p) {
    Hide-OwnConsole
    $psi = New-Object System.Diagnostics.ProcessStartInfo $script:Exe
    $psi.UseShellExecute = $false
    $psi.EnvironmentVariables.Remove('KIROCREW_HOME') | Out-Null
    $psi.EnvironmentVariables.Remove('KIROCREW_PORT') | Out-Null
    if (-not (Test-Principal $p)) {
        New-Item -ItemType Directory -Force -Path $p.home | Out-Null
        $psi.EnvironmentVariables['KIROCREW_HOME'] = [string]$p.home
        $psi.EnvironmentVariables['KIROCREW_PORT'] = [string]$p.porta
        $psi.Arguments = '--user-data-dir="' + $p.userData + '"'
    }
    [System.Diagnostics.Process]::Start($psi) | Out-Null
    $p.ultimoUso = (Get-Date).ToString('o')
    Save-Config
}

function Stop-KcProfile($p) {
    $procs = Get-ProfileProcs $p (Get-KcProcs)
    foreach ($x in $procs) { Stop-Process -Id $x.ProcessId -Force -ErrorAction SilentlyContinue }
    if ($p.porta) {
        Get-NetTCPConnection -LocalPort ([int]$p.porta) -State Listen -ErrorAction SilentlyContinue |
            ForEach-Object { Stop-Process -Id $_.OwningProcess -Force -ErrorAction SilentlyContinue }
    }
    $procs.Count
}

# ======================================================================
#  Utilidades
# ======================================================================
function Esc($s) { [System.Security.SecurityElement]::Escape([string]$s) }

function Format-Ago($iso) {
    if (-not $iso) { return 'nunca aberto' }
    $d = (Get-Date) - [datetime]$iso
    if ($d.TotalMinutes -lt 1) { 'aberto agora mesmo' }
    elseif ($d.TotalHours -lt 1) { "aberto há $([int]$d.TotalMinutes) min" }
    elseif ($d.TotalDays -lt 1) { "aberto há $([int]$d.TotalHours) h" }
    elseif ($d.TotalDays -lt 2) { 'aberto ontem' }
    else { "aberto há $([int]$d.TotalDays) dias" }
}

function Format-Size([double]$b) {
    if ($b -ge 1GB) { '{0:N1} GB' -f ($b / 1GB) } elseif ($b -ge 1MB) { '{0:N0} MB' -f ($b / 1MB) } else { '{0:N0} KB' -f ($b / 1KB) }
}

function Get-Greeting {
    $h = (Get-Date).Hour
    $g = if ($h -lt 12) { 'Bom dia' } elseif ($h -lt 18) { 'Boa tarde' } else { 'Boa noite' }
    if ($script:Cfg.usuario) { "$g, $($script:Cfg.usuario)" } else { $g }
}

function Get-FreePort {
    $used = @($script:Cfg.perfis | ForEach-Object { [int]$_.porta })
    $port = 8803
    while ($used -contains $port -or (Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue)) { $port++ }
    $port
}

function New-Slug($nome) {
    $n = $nome.Normalize([Text.NormalizationForm]::FormD) -replace '\p{Mn}', ''
    $s = ($n.ToLower() -replace '[^a-z0-9]+', '-').Trim('-')
    if (-not $s) { $s = 'perfil' }
    $base = $s; $i = 2
    while (Get-ProfileById $s) { $s = "$base-$i"; $i++ }
    $s
}

function Ask($text, $title = 'Kiro Crew') {
    [System.Windows.MessageBox]::Show($text, $title, 'YesNo', 'Question') -eq 'Yes'
}
function Info($text, $title = 'Kiro Crew') { [System.Windows.MessageBox]::Show($text, $title, 'OK', 'Information') | Out-Null }

# ---- tarefas em segundo plano (tamanho / backup / conta) ----
function Add-BgJob($job, [scriptblock]$onDone, $ctx = $null) { [void]$script:Jobs.Add(@{ Job = $job; Done = $onDone; Ctx = $ctx }) }
function Invoke-BgJobsTick {
    foreach ($j in @($script:Jobs)) {
        if ($j.Job.State -in 'Completed', 'Failed', 'Stopped') {
            $out = Receive-Job $j.Job -ErrorAction SilentlyContinue
            Remove-Job $j.Job -Force
            $script:Jobs.Remove($j)
            try { & $j.Done $out $j.Ctx } catch {}
        }
    }
    foreach ($l in @($script:LoginProcs)) {
        if ($l.Proc.HasExited) { $script:LoginProcs.Remove($l); Update-Account (Get-ProfileById $l.Id) }
    }
}

# ======================================================================
#  Conta Kiro por perfil  (kirocrew kas login / whoami / logout)
#  Cada perfil guarda o próprio login no cofre da sua pasta de dados.
#  Perfil sem login próprio usa o login do kiro-cli (compartilhado).
# ======================================================================
$script:KcCmd      = "$env:LOCALAPPDATA\Programs\KiroCrew\resources\backend-dist\kirocrew-backend\Scripts\kirocrew.cmd"
$script:KiroCli    = "$env:LOCALAPPDATA\Kiro-Cli\kiro-cli.exe"
$script:CliAcct    = $null
$script:LoginProcs = New-Object System.Collections.ArrayList
$script:Providers  = [ordered]@{ idc = 'Identity Center'; builder_id = 'Builder ID'; google = 'Google'; github = 'GitHub' }

$script:WhoamiJob = {
    param($kc, $dataHome)
    if ($dataHome) { $env:KIROCREW_HOME = $dataHome } else { Remove-Item Env:KIROCREW_HOME -ErrorAction SilentlyContinue }
    Remove-Item Env:KIROCREW_PORT -ErrorAction SilentlyContinue
    $o = & $kc kas whoami --format json 2>$null
    "$LASTEXITCODE|" + (($o | Out-String).Trim())
}
$script:CliWhoamiJob = {
    param($cli)
    $o = & $cli whoami 2>$null | Out-String
    $m = [regex]::Match($o, 'Email:\s*(\S+)')
    if ($m.Success) { $m.Groups[1].Value } else { '' }
}
$script:LogoutJob = {
    param($kc, $dataHome)
    if ($dataHome) { $env:KIROCREW_HOME = $dataHome } else { Remove-Item Env:KIROCREW_HOME -ErrorAction SilentlyContinue }
    & $kc kas logout 2>&1 | Out-String
}

function Get-AccountById($id) { $script:Cfg.contas | Where-Object { $_.id -eq $id } | Select-Object -First 1 }

function Get-AcctLabel($p) {
    $c = $p.conta
    if (-not $c) { return 'conta: verificando...' }
    if ($c.own) { return "conta: $($c.label)" }
    if ($script:CliAcct) { "conta: $script:CliAcct  (login do kiro-cli, compartilhado)" } else { 'conta: login do kiro-cli (compartilhado)' }
}

function Set-AcctUi($p) {
    $r = $script:CardRefs[$p.id]
    if ($r -and $r.Acct) { $r.Acct.Text = Get-AcctLabel $p }
    if ($script:Mgr -and $script:MgrSel -and $script:MgrSel.id -eq $p.id) { Show-MgrAccount $p }
}

function Update-Account($p) {
    if (-not $p) { return }
    $p.conta = $null; Set-AcctUi $p
    $job = Start-Job -ScriptBlock $script:WhoamiJob -ArgumentList $script:KcCmd, $p.home
    Add-BgJob $job {
        param($out, $id)
        $p = Get-ProfileById $id; if (-not $p) { return }
        $parts = ([string]($out | Select-Object -Last 1)) -split '\|', 2
        $info = [pscustomobject]@{ own = $false; label = ''; startUrl = $null; tipo = $null; em = (Get-Date).ToString('o') }
        if ($parts[0] -eq '0' -and $parts.Count -gt 1 -and $parts[1].TrimStart().StartsWith('{')) {
            $j = $parts[1] | ConvertFrom-Json
            $saved = $script:Cfg.contas | Where-Object { $_.startUrl -and $j.startUrl -and ($j.startUrl.TrimEnd('/') -ieq $_.startUrl.TrimEnd('/')) } | Select-Object -First 1
            if (-not $saved -and $j.accountType -match 'Builder') { $saved = $script:Cfg.contas | Where-Object { $_.provider -eq 'builder_id' } | Select-Object -First 1 }
            $label = if ($saved) { $saved.nome } elseif ($j.startUrl) { ([uri]$j.startUrl).Host.Split('.')[0] } else { [string]$j.accountType }
            if ($j.email) { $label += " · $($j.email)" }
            $tipo = if ($j.accountType -match 'Identity') { 'Identity Center' } elseif ($j.accountType) { [string]$j.accountType } else { '' }
            $info.own = $true; $info.label = "$label  ($tipo)"; $info.startUrl = $j.startUrl; $info.tipo = $tipo
            if ($saved) { $p.contaId = $saved.id }
        }
        $p.conta = $info
        Save-Config
        Set-AcctUi $p
    } $p.id
}

function Update-AllAccounts {
    $job = Start-Job -ScriptBlock $script:CliWhoamiJob -ArgumentList $script:KiroCli
    Add-BgJob $job { param($out) $script:CliAcct = [string]($out | Select-Object -Last 1); foreach ($p in $script:Cfg.perfis) { if ($p.conta) { Set-AcctUi $p } } }
    foreach ($p in $script:Cfg.perfis) { Update-Account $p }
}

function Test-AccountFields($a) {
    if ($a.provider -ne 'idc') { return $null }
    if ($a.startUrl -notmatch '^https://[A-Za-z0-9.-]+(/[A-Za-z0-9._~/#-]*)?$') { return 'Start URL inválida. Exemplo: https://minhaorg.awsapps.com/start' }
    if ($a.region -notmatch '^[a-z]{2}(-[a-z]+)+-\d$') { return 'Região inválida. Exemplo: us-east-1' }
    $null
}

function Start-AccountLogin($p, $a) {
    $err = Test-AccountFields $a; if ($err) { Show-Toast $err; return }
    $kargs = "kas login --provider $($a.provider)"
    if ($a.provider -eq 'idc') { $kargs += " --start-url $($a.startUrl) --region $($a.region)" }
    $msg = 'Pronto. Feche e abra o perfil de novo para usar a conta nova.'
    $psi = New-Object System.Diagnostics.ProcessStartInfo "$env:WINDIR\System32\cmd.exe"
    $psi.Arguments = "/c title Entrar na conta Kiro - $($p.nome -replace '[&|<>^%""]', '') & echo Entrando com: $($a.nome -replace '[&|<>^%""]', '') & echo. & $($script:KcCmd) $kargs & echo. & echo $msg & pause"
    $psi.UseShellExecute = $false
    $psi.EnvironmentVariables.Remove('KIROCREW_PORT') | Out-Null
    if ($p.home) { $psi.EnvironmentVariables['KIROCREW_HOME'] = [string]$p.home } else { $psi.EnvironmentVariables.Remove('KIROCREW_HOME') | Out-Null }
    $proc = [System.Diagnostics.Process]::Start($psi)
    [void]$script:LoginProcs.Add(@{ Proc = $proc; Id = $p.id })
    $p.contaId = $a.id; Save-Config
}

function Start-AccountLogout($p) {
    $job = Start-Job -ScriptBlock $script:LogoutJob -ArgumentList $script:KcCmd, $p.home
    Add-BgJob $job { param($out, $id) $p = Get-ProfileById $id; Update-Account $p; if ($script:Mgr) { Show-Toast "Saiu da conta própria de $($p.nome). Feche e abra o perfil." } } $p.id
}

$script:SizeJob = {
    param($path)
    $sum = 0L
    Get-ChildItem -LiteralPath $path -Recurse -File -Force -ErrorAction SilentlyContinue | ForEach-Object { $sum += $_.Length }
    $sum
}

$script:BackupJob = {
    param($src, $dst)
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $src = $src.TrimEnd('\')
    $zip = [System.IO.Compression.ZipFile]::Open($dst, 'Create')
    $ok = 0; $skip = 0
    Get-ChildItem -LiteralPath $src -Recurse -File -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -ne '.gguf' } | ForEach-Object {
            try {
                $in = [System.IO.File]::Open($_.FullName, 'Open', 'Read', 'ReadWrite, Delete')
                try {
                    $entry = $zip.CreateEntry($_.FullName.Substring($src.Length + 1), 'Optimal')
                    $out = $entry.Open(); $in.CopyTo($out); $out.Dispose(); $ok++
                } finally { $in.Dispose() }
            } catch { $skip++ }
        }
    $zip.Dispose()
    "$ok|$skip"
}

# ======================================================================
#  Estilos compartilhados (cara do Kiro Crew: roxo profundo + laranja)
# ======================================================================
$script:Styles = @'
<SolidColorBrush x:Key="Txt"  Color="#F1F5F9"/>
<SolidColorBrush x:Key="Mute" Color="#94A3B8"/>
<SolidColorBrush x:Key="Line" Color="#2E2A4F"/>
<Style x:Key="Btn" TargetType="Button">
  <Setter Property="Foreground" Value="#E5E7EB"/>
  <Setter Property="Background" Value="#1FFFFFFF"/>
  <Setter Property="BorderBrush" Value="#33FFFFFF"/>
  <Setter Property="Padding" Value="14,8"/>
  <Setter Property="Margin" Value="0,0,8,8"/>
  <Setter Property="FontSize" Value="13"/>
  <Setter Property="Cursor" Value="Hand"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="Button">
        <Border x:Name="b" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                BorderThickness="1" CornerRadius="10" Padding="{TemplateBinding Padding}">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.82"/></Trigger>
          <Trigger Property="IsPressed" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.65"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.35"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>
<Style x:Key="Primary" TargetType="Button" BasedOn="{StaticResource Btn}">
  <Setter Property="Background" Value="#FF7A1A"/>
  <Setter Property="BorderBrush" Value="#FF9A4D"/>
  <Setter Property="Foreground" Value="White"/>
  <Setter Property="FontWeight" Value="SemiBold"/>
</Style>
<Style x:Key="Danger" TargetType="Button" BasedOn="{StaticResource Btn}">
  <Setter Property="Background" Value="#26EF4444"/>
  <Setter Property="BorderBrush" Value="#66EF4444"/>
  <Setter Property="Foreground" Value="#FCA5A5"/>
</Style>
<Style x:Key="Chrome" TargetType="Button" BasedOn="{StaticResource Btn}">
  <Setter Property="Background" Value="Transparent"/>
  <Setter Property="BorderBrush" Value="Transparent"/>
  <Setter Property="Padding" Value="10,2"/>
  <Setter Property="Margin" Value="0"/>
  <Setter Property="Foreground" Value="#A5B4FC"/>
</Style>
<Style TargetType="TextBox">
  <Setter Property="Background" Value="#14FFFFFF"/>
  <Setter Property="Foreground" Value="#F1F5F9"/>
  <Setter Property="BorderBrush" Value="#33FFFFFF"/>
  <Setter Property="BorderThickness" Value="1"/>
  <Setter Property="Padding" Value="8,6"/>
  <Setter Property="FontSize" Value="13"/>
  <Setter Property="CaretBrush" Value="#FF7A1A"/>
  <Setter Property="SelectionBrush" Value="#8B5CF6"/>
</Style>
<Style x:Key="Label" TargetType="TextBlock">
  <Setter Property="Foreground" Value="#A5B4FC"/>
  <Setter Property="FontSize" Value="11"/>
  <Setter Property="FontWeight" Value="SemiBold"/>
  <Setter Property="Margin" Value="0,12,0,4"/>
</Style>
<Style TargetType="CheckBox">
  <Setter Property="Foreground" Value="#CBD5E1"/>
  <Setter Property="FontSize" Value="12"/>
  <Setter Property="Cursor" Value="Hand"/>
</Style>
<Style TargetType="ListBoxItem">
  <Setter Property="Foreground" Value="#E5E7EB"/>
  <Setter Property="Padding" Value="10,9"/>
  <Setter Property="Cursor" Value="Hand"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="b" CornerRadius="10" Padding="{TemplateBinding Padding}" Background="Transparent" Margin="0,0,0,4">
          <ContentPresenter/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Background" Value="#14FFFFFF"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="b" Property="Background" Value="#338B5CF6"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>
'@

$script:Ghost = @'
<Viewbox Width="{W}" Height="{H}" xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
  <Canvas Width="100" Height="110">
    <Path Data="M50,4 C24,4 10,24 10,50 L10,104 L23,93 L36,104 L50,93 L64,104 L77,93 L90,104 L90,50 C90,24 76,4 50,4 Z">
      <Path.Fill>
        <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
          <GradientStop Color="#FFFFFF" Offset="0"/>
          <GradientStop Color="#DDD6FE" Offset="1"/>
        </LinearGradientBrush>
      </Path.Fill>
    </Path>
    <Ellipse Canvas.Left="30" Canvas.Top="38" Width="12" Height="17" Fill="#1E1B4B"/>
    <Ellipse Canvas.Left="58" Canvas.Top="38" Width="12" Height="17" Fill="#1E1B4B"/>
    <Ellipse Canvas.Left="22" Canvas.Top="58" Width="12" Height="6" Fill="#F9A8D4" Opacity="0.7"/>
    <Ellipse Canvas.Left="66" Canvas.Top="58" Width="12" Height="6" Fill="#F9A8D4" Opacity="0.7"/>
  </Canvas>
</Viewbox>
'@

function New-Ghost($w, $h) { [Windows.Markup.XamlReader]::Parse(($script:Ghost -replace '\{W\}', $w -replace '\{H\}', $h)) }

function New-Window([string]$body, [int]$width) {
    $xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Perfis - Kiro Crew" Width="$width" SizeToContent="Height" WindowStartupLocation="CenterScreen"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent" ResizeMode="NoResize"
        FontFamily="Segoe UI" UseLayoutRounding="True" TextOptions.TextFormattingMode="Display">
  <Window.Resources>$($script:Styles)</Window.Resources>
  <Border x:Name="Root" CornerRadius="20" Margin="18" BorderThickness="1">
    <Border.BorderBrush>
      <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
        <GradientStop Color="#7C3AED" Offset="0"/><GradientStop Color="#2E2A4F" Offset="0.5"/><GradientStop Color="#FF7A1A" Offset="1"/>
      </LinearGradientBrush>
    </Border.BorderBrush>
    <Border.Background>
      <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
        <GradientStop Color="#2D1460" Offset="0"/><GradientStop Color="#171235" Offset="0.5"/><GradientStop Color="#0D0B1F" Offset="1"/>
      </LinearGradientBrush>
    </Border.Background>
    <Border.Effect><DropShadowEffect BlurRadius="26" ShadowDepth="0" Opacity="0.65" Color="#000000"/></Border.Effect>
    <Grid>
      <Ellipse Width="260" Height="260" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,-90,-70,0" IsHitTestVisible="False">
        <Ellipse.Fill><RadialGradientBrush><GradientStop Color="#55FF7A1A" Offset="0"/><GradientStop Color="#00FF7A1A" Offset="1"/></RadialGradientBrush></Ellipse.Fill>
      </Ellipse>
      <Ellipse Width="300" Height="300" HorizontalAlignment="Left" VerticalAlignment="Bottom" Margin="-120,0,0,-140" IsHitTestVisible="False">
        <Ellipse.Fill><RadialGradientBrush><GradientStop Color="#448B5CF6" Offset="0"/><GradientStop Color="#008B5CF6" Offset="1"/></RadialGradientBrush></Ellipse.Fill>
      </Ellipse>
      $body
    </Grid>
  </Border>
</Window>
"@
    $w = [Windows.Markup.XamlReader]::Parse($xaml)
    try { $w.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create([Uri]$script:Exe) } catch {}
    $w.FindName('Root').Add_MouseLeftButtonDown({ param($s, $e) if ($e.ButtonState -eq 'Pressed') { try { [System.Windows.Window]::GetWindow($s).DragMove() } catch {} } })
    $w
}

function Get-Brush($hex) { [System.Windows.Media.BrushConverter]::new().ConvertFromString($hex) }

# ======================================================================
#  Janela principal
# ======================================================================
$script:MainBody = @'
<Grid Margin="28,16,28,24">
  <Grid.RowDefinitions>
    <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
    <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
  </Grid.RowDefinitions>

  <DockPanel Grid.Row="0" LastChildFill="False">
    <TextBlock DockPanel.Dock="Left" Text="K I R O   C R E W   ·   P E R F I S" Foreground="#A78BFA" FontSize="10" FontWeight="SemiBold" VerticalAlignment="Center"/>
    <Button x:Name="BtnClose" DockPanel.Dock="Right" Style="{StaticResource Chrome}" Content="✕" ToolTip="Fechar (Esc)"/>
    <Button x:Name="BtnMin"   DockPanel.Dock="Right" Style="{StaticResource Chrome}" Content="—" ToolTip="Minimizar"/>
  </DockPanel>

  <StackPanel Grid.Row="1" Orientation="Horizontal" Margin="0,14,0,0">
    <ContentControl x:Name="GhostHost" Margin="0,0,16,0" VerticalAlignment="Center">
      <ContentControl.RenderTransform><TranslateTransform x:Name="GhostY"/></ContentControl.RenderTransform>
    </ContentControl>
    <StackPanel VerticalAlignment="Center">
      <TextBlock x:Name="Greeting" Foreground="White" FontSize="24" FontWeight="Bold"/>
      <TextBlock x:Name="Sub" Foreground="#C4B5FD" FontSize="13" Margin="0,2,0,0"/>
    </StackPanel>
  </StackPanel>

  <StackPanel x:Name="Cards" Grid.Row="2" Margin="0,22,0,0"/>

  <Border x:Name="CountBox" Grid.Row="3" Visibility="Collapsed" CornerRadius="12" Background="#26FF7A1A" BorderBrush="#66FF7A1A" BorderThickness="1" Padding="14,10" Margin="0,0,0,14">
    <Grid>
      <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
      <StackPanel>
        <TextBlock x:Name="CountText" Foreground="#FFD7B5" FontSize="12.5"/>
        <Grid Margin="0,8,0,0" Height="4">
          <Border CornerRadius="2" Background="#33FFFFFF"/>
          <Border x:Name="CountBar" CornerRadius="2" Background="#FF7A1A" HorizontalAlignment="Left" Width="0"/>
        </Grid>
      </StackPanel>
      <Button x:Name="BtnCancelCount" Grid.Column="1" Style="{StaticResource Btn}" Margin="12,0,0,0" Padding="10,4" Content="Cancelar"/>
    </Grid>
  </Border>

  <Grid Grid.Row="4">
    <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
    <Button x:Name="BtnManage" Style="{StaticResource Btn}" Margin="0">
      <StackPanel Orientation="Horizontal"><TextBlock Text="⚙" FontFamily="Segoe UI Symbol" Margin="0,0,8,0"/><TextBlock Text="Gerenciar perfis"/></StackPanel>
    </Button>
    <CheckBox x:Name="ChkClose" Grid.Column="1" Content="Fechar ao abrir" VerticalAlignment="Center" Margin="16,0,0,0"/>
    <TextBlock Grid.Column="2" Text="1-9 abre  ·  Enter = padrão  ·  Esc fecha" Foreground="#64748B" FontSize="11" VerticalAlignment="Center"/>
  </Grid>
</Grid>
'@

$script:CardTpl = @'
<Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Margin="0,0,0,12" Cursor="Hand" Tag="{ID}" FocusVisualStyle="{x:Null}">
  <Button.Template>
    <ControlTemplate TargetType="Button">
      <Border x:Name="bd" CornerRadius="16" Background="#B31B1836" BorderBrush="#2E2A4F" BorderThickness="1.5" Padding="16,14" RenderTransformOrigin="0.5,0.5">
        <ContentPresenter/>
      </Border>
      <ControlTemplate.Triggers>
        <Trigger Property="IsMouseOver" Value="True">
          <Setter TargetName="bd" Property="BorderBrush" Value="{COLOR}"/>
          <Setter TargetName="bd" Property="Background" Value="#E6241F48"/>
        </Trigger>
        <Trigger Property="IsKeyboardFocused" Value="True">
          <Setter TargetName="bd" Property="BorderBrush" Value="{COLOR}"/>
        </Trigger>
        <Trigger Property="IsPressed" Value="True">
          <Setter TargetName="bd" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.985" ScaleY="0.985"/></Setter.Value></Setter>
        </Trigger>
      </ControlTemplate.Triggers>
    </ControlTemplate>
  </Button.Template>
  <Grid>
    <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
    <Grid Width="54" Height="54" Margin="0,0,16,0" VerticalAlignment="Center">
      <Ellipse x:Name="Halo" Fill="{COLOR}" Opacity="0"/>
      <Ellipse Fill="{COLOR}" Opacity="0.18" Margin="3"/>
      <Ellipse Stroke="{COLOR}" StrokeThickness="2" Margin="3"/>
      <TextBlock Text="{ICON}" FontSize="22" Foreground="{COLOR}" FontFamily="Segoe UI Emoji, Segoe UI" FontWeight="Bold"
                 HorizontalAlignment="Center" VerticalAlignment="Center"/>
    </Grid>
    <StackPanel Grid.Column="1" VerticalAlignment="Center">
      <StackPanel Orientation="Horizontal">
        <TextBlock Text="{NAME}" FontSize="17" FontWeight="SemiBold" Foreground="White"/>
        <Border Visibility="{STARVIS}" Margin="10,0,0,0" Background="#33FF7A1A" CornerRadius="6" Padding="7,1" VerticalAlignment="Center">
          <TextBlock Text="★ padrão" FontSize="10.5" Foreground="#FFB37A"/>
        </Border>
      </StackPanel>
      <TextBlock Text="{DETAIL}" FontSize="11.5" Foreground="#94A3B8" Margin="0,3,0,0" TextTrimming="CharacterEllipsis"/>
      <TextBlock x:Name="Acct" Text="{ACCT}" FontSize="11.5" Foreground="#C4B5FD" Margin="0,2,0,0" TextTrimming="CharacterEllipsis"/>
      <StackPanel Orientation="Horizontal" Margin="0,7,0,0">
        <Border x:Name="Pill" CornerRadius="8" Padding="8,2" Background="#22334155">
          <StackPanel Orientation="Horizontal">
            <Ellipse x:Name="Dot" Width="7" Height="7" Fill="#64748B" Margin="0,0,6,0" VerticalAlignment="Center"/>
            <TextBlock x:Name="PillText" Text="parado" FontSize="11" Foreground="#CBD5E1"/>
          </StackPanel>
        </Border>
        <TextBlock Text="{AGO}" FontSize="11" Foreground="#64748B" Margin="10,2,0,0"/>
      </StackPanel>
    </StackPanel>
    <StackPanel Grid.Column="2" VerticalAlignment="Center" Margin="12,0,0,0">
      <Border Background="#14FFFFFF" CornerRadius="8" Width="30" Height="30" BorderBrush="#33FFFFFF" BorderThickness="1">
        <TextBlock Text="{KEY}" Foreground="#E2E8F0" FontWeight="Bold" FontFamily="Consolas" FontSize="14" HorizontalAlignment="Center" VerticalAlignment="Center"/>
      </Border>
      <TextBlock x:Name="Action" Text="abrir ›" Foreground="{COLOR}" FontSize="11" Margin="0,6,0,0" HorizontalAlignment="Center"/>
    </StackPanel>
  </Grid>
</Button>
'@

$script:CardRefs = @{}

function Build-Cards {
    $panel = $script:Main.FindName('Cards')
    $panel.Children.Clear()
    $script:CardRefs = @{}
    $i = 1
    foreach ($p in $script:Cfg.perfis) {
        $detail = if (Test-Principal $p) { 'Dados padrão do Kiro Crew  ·  ' + $script:DefaultHome } else { "$($p.home)  ·  porta $($p.porta)" }
        $x = $script:CardTpl.Replace('{ID}', (Esc $p.id)).Replace('{COLOR}', (Esc $p.cor)).Replace('{ICON}', (Esc $p.icone)).
            Replace('{NAME}', (Esc $p.nome)).Replace('{DETAIL}', (Esc $detail)).Replace('{ACCT}', (Esc (Get-AcctLabel $p))).Replace('{AGO}', (Esc (Format-Ago $p.ultimoUso))).
            Replace('{KEY}', $(if ($i -le 9) { "$i" } else { '·' })).Replace('{STARVIS}', $(if ($p.id -eq $script:Cfg.padrao) { 'Visible' } else { 'Collapsed' }))
        $card = [Windows.Markup.XamlReader]::Parse($x)
        $card.Add_Click({ param($s, $e) Stop-Countdown; Invoke-Launch $s.Tag })
        [void]$panel.Children.Add($card)
        $script:CardRefs[$p.id] = @{ Card = $card; Dot = $card.FindName('Dot'); Text = $card.FindName('PillText'); Pill = $card.FindName('Pill'); Action = $card.FindName('Action'); Halo = $card.FindName('Halo'); Acct = $card.FindName('Acct'); Running = $null }
        $i++
    }
    Update-Status
}

function Update-Status {
    $procs = Get-KcProcs
    $n = 0
    foreach ($p in $script:Cfg.perfis) {
        $r = $script:CardRefs[$p.id]; if (-not $r) { continue }
        $running = (Get-ProfileProcs $p $procs).Count -gt 0
        if ($running) { $n++ }
        if ($r.Running -eq $running) { continue }
        $r.Running = $running
        if ($running) {
            $r.Dot.Fill = Get-Brush '#22C55E'; $r.Text.Text = 'rodando'; $r.Text.Foreground = Get-Brush '#86EFAC'
            $r.Pill.Background = Get-Brush '#2622C55E'; $r.Action.Text = 'focar ›'
            $a = New-Object System.Windows.Media.Animation.DoubleAnimation(1, 0.25, [TimeSpan]::FromMilliseconds(900))
            $a.AutoReverse = $true; $a.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
            $r.Dot.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $a)
        } else {
            $r.Dot.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
            $r.Dot.Fill = Get-Brush '#64748B'; $r.Text.Text = 'parado'; $r.Text.Foreground = Get-Brush '#CBD5E1'
            $r.Pill.Background = Get-Brush '#22334155'; $r.Action.Text = 'abrir ›'
        }
    }
    $total = @($script:Cfg.perfis).Count
    $script:Main.FindName('Sub').Text = "Escolha um perfil para iniciar  ·  $n de $total rodando"
}

function Invoke-Launch($id) {
    $p = Get-ProfileById $id
    if (-not $p) { return }
    $r = $script:CardRefs[$id]
    if ($r) {
        $a = New-Object System.Windows.Media.Animation.DoubleAnimation(0.55, 0, [TimeSpan]::FromMilliseconds(600))
        $r.Halo.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $a)
    }
    try { Start-KcProfile $p } catch { Info "Não consegui abrir o perfil $($p.nome).`n`n$($_.Exception.Message)"; return }
    if ($script:Cfg.fecharAoAbrir) {
        $t = New-Object System.Windows.Threading.DispatcherTimer
        $t.Interval = [TimeSpan]::FromMilliseconds(650)
        $t.Add_Tick({ param($s, $e) $s.Stop(); $script:Main.Close() })
        $t.Start()
    } else { Build-Cards }
}

# ---- contagem regressiva do perfil padrão ----
$script:CountLeft = 0
function Start-Countdown {
    $secs = [int]$script:Cfg.autoSegundos
    $p = Get-ProfileById $script:Cfg.padrao
    if ($secs -le 0 -or -not $p) { return }
    $script:CountTotal = $secs * 10; $script:CountLeft = $script:CountTotal
    $script:Main.FindName('CountBox').Visibility = 'Visible'
    $script:CountTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:CountTimer.Interval = [TimeSpan]::FromMilliseconds(100)
    $script:CountTimer.Add_Tick({
        $script:CountLeft--
        $p = Get-ProfileById $script:Cfg.padrao
        $script:Main.FindName('CountText').Text = "Abrindo $($p.nome) em $([math]::Ceiling($script:CountLeft / 10)) s ...  (clique ou aperte uma tecla para escolher outro)"
        $bar = $script:Main.FindName('CountBar'); $full = $bar.Parent.ActualWidth
        $bar.Width = [math]::Max(0, $full * (1 - $script:CountLeft / $script:CountTotal))
        if ($script:CountLeft -le 0) { Stop-Countdown; Invoke-Launch $p.id }
    })
    $script:CountTimer.Start()
}
function Stop-Countdown {
    if ($script:CountTimer) { $script:CountTimer.Stop(); $script:CountTimer = $null }
    if ($script:Main) { $script:Main.FindName('CountBox').Visibility = 'Collapsed' }
}

function Show-Main {
    $script:Main = New-Window $script:MainBody 600
    $m = $script:Main
    $m.FindName('GhostHost').Content = New-Ghost 58 64
    $m.FindName('Greeting').Text = Get-Greeting
    $chk = $m.FindName('ChkClose'); $chk.IsChecked = [bool]$script:Cfg.fecharAoAbrir
    $chk.Add_Click({ param($s, $e) $script:Cfg.fecharAoAbrir = [bool]$s.IsChecked; Save-Config })
    $m.FindName('BtnClose').Add_Click({ $script:Main.Close() })
    $m.FindName('BtnMin').Add_Click({ $script:Main.WindowState = 'Minimized' })
    $m.FindName('BtnCancelCount').Add_Click({ Stop-Countdown })
    $m.FindName('BtnManage').Add_Click({ Stop-Countdown; Show-Manager; Build-Cards })

    $float = New-Object System.Windows.Media.Animation.DoubleAnimation(0, -6, [TimeSpan]::FromMilliseconds(1600))
    $float.AutoReverse = $true; $float.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
    $float.EasingFunction = New-Object System.Windows.Media.Animation.SineEase
    $m.FindName('GhostY').BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $float)

    $m.Add_PreviewKeyDown({
        param($s, $e)
        $k = [string]$e.Key
        if ($script:CountTimer -and $k -notin 'Return', 'Enter') { Stop-Countdown }
        if ($k -eq 'Escape') { $script:Main.Close(); return }
        if ($k -in 'Return', 'Enter') { Stop-Countdown; Invoke-Launch $script:Cfg.padrao; $e.Handled = $true; return }
        if ($k -match '^(D|NumPad)([1-9])$') {
            $idx = [int]$Matches[2] - 1
            $list = @($script:Cfg.perfis)
            if ($idx -lt $list.Count) { Invoke-Launch $list[$idx].id; $e.Handled = $true }
        }
    })
    $m.Add_PreviewMouseDown({ if ($script:CountTimer) { Stop-Countdown } })

    Build-Cards
    Update-AllAccounts
    $script:StatusTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:StatusTimer.Interval = [TimeSpan]::FromSeconds(3)
    $script:StatusTimer.Add_Tick({ Update-Status; Invoke-BgJobsTick })
    $script:StatusTimer.Start()

    $m.Opacity = 0
    $m.Add_Loaded({
        $fade = New-Object System.Windows.Media.Animation.DoubleAnimation(0, 1, [TimeSpan]::FromMilliseconds(260))
        $script:Main.BeginAnimation([System.Windows.Window]::OpacityProperty, $fade)
        Hide-OwnConsole
        $script:Main.Activate() | Out-Null
        Start-Countdown
    })
    [void]$m.ShowDialog()
}

# ======================================================================
#  Gerenciador de perfis
# ======================================================================
$script:MgrBody = @'
<Grid Margin="26,16,26,22">
  <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>

  <DockPanel Grid.Row="0" LastChildFill="False">
    <ContentControl x:Name="GhostHost" DockPanel.Dock="Left" Margin="0,0,10,0" VerticalAlignment="Center"/>
    <StackPanel DockPanel.Dock="Left" VerticalAlignment="Center">
      <TextBlock Text="Gerenciar perfis" Foreground="White" FontSize="19" FontWeight="Bold"/>
      <TextBlock Text="Cada perfil é um Kiro Crew separado: memória, sessões e ajustes próprios." Foreground="#A5B4FC" FontSize="11.5"/>
    </StackPanel>
    <Button x:Name="BtnClose" DockPanel.Dock="Right" Style="{StaticResource Chrome}" Content="✕" VerticalAlignment="Top"/>
  </DockPanel>

  <Grid Grid.Row="1" Margin="0,18,0,0">
    <Grid.ColumnDefinitions><ColumnDefinition Width="230"/><ColumnDefinition Width="22"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>

    <Border CornerRadius="14" Background="#991B1836" BorderBrush="#2E2A4F" BorderThickness="1" Padding="10">
      <DockPanel>
        <StackPanel DockPanel.Dock="Bottom" Margin="0,8,0,0">
          <Button x:Name="BtnNew" Style="{StaticResource Primary}" Margin="0,0,0,8" Content="+  Novo perfil"/>
          <Button x:Name="BtnDup" Style="{StaticResource Btn}" Margin="0" Content="⧉  Duplicar configuração"/>
        </StackPanel>
        <ListBox x:Name="List" Background="Transparent" BorderThickness="0" ScrollViewer.HorizontalScrollBarVisibility="Disabled"/>
      </DockPanel>
    </Border>

    <StackPanel Grid.Column="2">
      <Border CornerRadius="14" Background="#991B1836" BorderBrush="#2E2A4F" BorderThickness="1" Padding="18,14">
        <StackPanel>
          <DockPanel>
            <TextBlock x:Name="EdTitle" Foreground="White" FontSize="16" FontWeight="SemiBold" VerticalAlignment="Center"/>
            <Border x:Name="EdPill" CornerRadius="8" Padding="8,2" Margin="10,0,0,0" VerticalAlignment="Center" HorizontalAlignment="Left">
              <TextBlock x:Name="EdPillText" FontSize="11"/>
            </Border>
          </DockPanel>
          <TextBlock x:Name="EdNote" Foreground="#94A3B8" FontSize="11.5" TextWrapping="Wrap" Margin="0,4,0,0"/>

          <Grid>
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="12"/><ColumnDefinition Width="80"/><ColumnDefinition Width="12"/><ColumnDefinition Width="90"/></Grid.ColumnDefinitions>
            <StackPanel><TextBlock Style="{StaticResource Label}" Text="NOME"/><TextBox x:Name="EdNome"/></StackPanel>
            <StackPanel Grid.Column="2"><TextBlock Style="{StaticResource Label}" Text="ÍCONE"/><TextBox x:Name="EdIcone" MaxLength="2" FontFamily="Segoe UI Emoji, Segoe UI" HorizontalContentAlignment="Center"/></StackPanel>
            <StackPanel Grid.Column="4"><TextBlock Style="{StaticResource Label}" Text="PORTA"/><TextBox x:Name="EdPorta"/></StackPanel>
          </Grid>

          <TextBlock Style="{StaticResource Label}" Text="COR"/>
          <WrapPanel x:Name="Swatches"/>

          <TextBlock Style="{StaticResource Label}" Text="PASTA DE DADOS (memória, sessões, ajustes)"/>
          <TextBox x:Name="EdHome" IsReadOnly="True" Foreground="#94A3B8"/>

          <TextBlock x:Name="EdSize" Foreground="#64748B" FontSize="11" Margin="0,6,0,0"/>

          <TextBlock Style="{StaticResource Label}" Text="CONTA KIRO DESTE PERFIL"/>
          <Border CornerRadius="10" Background="#14FFFFFF" BorderBrush="#33FFFFFF" BorderThickness="1" Padding="12,8">
            <DockPanel>
              <Button x:Name="BtnAcctRefresh" DockPanel.Dock="Right" Style="{StaticResource Chrome}" Content="↻" FontSize="15" ToolTip="Ver de novo qual conta está em uso"/>
              <StackPanel VerticalAlignment="Center">
                <TextBlock x:Name="EdAcct" Foreground="White" FontSize="13" TextTrimming="CharacterEllipsis"/>
                <TextBlock x:Name="EdAcctHint" Foreground="#94A3B8" FontSize="11" TextWrapping="Wrap" Margin="0,2,0,0"/>
              </StackPanel>
            </DockPanel>
          </Border>
          <TextBlock Foreground="#94A3B8" FontSize="11" Margin="0,8,0,4" Text="Escolha a conta para entrar (clique direito remove):"/>
          <WrapPanel x:Name="AcctChips"/>
          <WrapPanel Margin="0,2,0,0">
            <Button x:Name="BtnLogin"   Style="{StaticResource Primary}" Content="Entrar com esta conta"/>
            <Button x:Name="BtnAcctNew" Style="{StaticResource Btn}" Content="+  Nova conta"/>
            <Button x:Name="BtnLogout"  Style="{StaticResource Danger}" Content="Sair da conta própria"/>
          </WrapPanel>

          <WrapPanel Margin="0,16,0,0">
            <Button x:Name="BtnSave"    Style="{StaticResource Primary}" Content="Salvar"/>
            <Button x:Name="BtnLaunch"  Style="{StaticResource Btn}" Content="▶  Abrir agora"/>
            <Button x:Name="BtnDefault" Style="{StaticResource Btn}" Content="★  Tornar padrão"/>
            <Button x:Name="BtnStop"    Style="{StaticResource Danger}" Content="■  Parar"/>
          </WrapPanel>
          <WrapPanel>
            <Button x:Name="BtnFolder"  Style="{StaticResource Btn}" Content="Pasta de dados"/>
            <Button x:Name="BtnMemory"  Style="{StaticResource Btn}" Content="Memória"/>
            <Button x:Name="BtnLogs"    Style="{StaticResource Btn}" Content="Logs"/>
            <Button x:Name="BtnSize"    Style="{StaticResource Btn}" Content="Ver tamanho"/>
            <Button x:Name="BtnBackup"  Style="{StaticResource Btn}" Content="Backup .zip"/>
            <Button x:Name="BtnShortcut" Style="{StaticResource Btn}" Content="Atalho direto"/>
            <Button x:Name="BtnRemove"  Style="{StaticResource Danger}" Content="Remover da lista"/>
          </WrapPanel>
        </StackPanel>
      </Border>

      <Border CornerRadius="14" Background="#661B1836" BorderBrush="#2E2A4F" BorderThickness="1" Padding="18,6,18,14" Margin="0,14,0,0">
        <Grid>
          <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="12"/><ColumnDefinition Width="150"/><ColumnDefinition Width="12"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
          <StackPanel><TextBlock Style="{StaticResource Label}" Text="SEU NOME (saudação)"/><TextBox x:Name="EdUser"/></StackPanel>
          <StackPanel Grid.Column="2"><TextBlock Style="{StaticResource Label}" Text="AUTO-ABRIR PADRÃO (s)"/><TextBox x:Name="EdAuto" ToolTip="0 = desligado"/></StackPanel>
          <Button x:Name="BtnSaveCfg" Grid.Column="4" Style="{StaticResource Btn}" Margin="0" VerticalAlignment="Bottom" Content="Salvar ajustes"/>
        </Grid>
      </Border>
    </StackPanel>
  </Grid>

  <TextBlock x:Name="Toast" Grid.Row="2" Foreground="#FFB37A" FontSize="12" Margin="0,14,0,0" Opacity="0"/>
</Grid>
'@

$script:MgrSel = $null
$script:MgrColor = $null

function Show-Toast($text) {
    $t = $script:Mgr.FindName('Toast'); $t.Text = $text
    $a = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
    foreach ($kf in @(@(1, 0), @(1, 2600), @(0, 3400))) {
        [void]$a.KeyFrames.Add((New-Object System.Windows.Media.Animation.LinearDoubleKeyFrame($kf[0], [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds($kf[1])))))
    }
    $t.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $a)
}

function Fill-List {
    $list = $script:Mgr.FindName('List')
    $list.Items.Clear()
    foreach ($p in $script:Cfg.perfis) {
        $x = @"
<StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Orientation="Horizontal" Tag="$(Esc $p.id)">
  <Grid Width="30" Height="30" Margin="0,0,10,0">
    <Ellipse Fill="$(Esc $p.cor)" Opacity="0.22"/>
    <TextBlock Text="$(Esc $p.icone)" Foreground="$(Esc $p.cor)" FontFamily="Segoe UI Emoji, Segoe UI" FontSize="14" FontWeight="Bold" HorizontalAlignment="Center" VerticalAlignment="Center"/>
  </Grid>
  <StackPanel VerticalAlignment="Center">
    <TextBlock Text="$(Esc $p.nome)$(if ($p.id -eq $script:Cfg.padrao) { '  ★' })" Foreground="White" FontSize="13" FontWeight="SemiBold"/>
    <TextBlock Text="$(if (Test-Principal $p) { 'principal' } else { 'porta ' + $p.porta })" Foreground="#94A3B8" FontSize="10.5"/>
  </StackPanel>
</StackPanel>
"@
        [void]$list.Items.Add([Windows.Markup.XamlReader]::Parse($x))
    }
}

function Select-InList($id) {
    $list = $script:Mgr.FindName('List')
    foreach ($it in $list.Items) { if ($it.Tag -eq $id) { $list.SelectedItem = $it; return } }
    if ($list.Items.Count) { $list.SelectedIndex = 0 }
}

function Build-Swatches {
    $wp = $script:Mgr.FindName('Swatches'); $wp.Children.Clear()
    foreach ($c in $script:Palette) {
        $ring = if ($c -eq $script:MgrColor) { 'White' } else { 'Transparent' }
        $b = [Windows.Markup.XamlReader]::Parse(@"
<Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Tag="$c" Width="30" Height="30" Margin="0,0,8,0" Cursor="Hand" ToolTip="$c">
  <Button.Template><ControlTemplate TargetType="Button">
    <Grid><Ellipse Stroke="$ring" StrokeThickness="2"/><Ellipse Fill="$c" Margin="4"/></Grid>
  </ControlTemplate></Button.Template>
</Button>
"@)
        $b.Add_Click({ param($s, $e) $script:MgrColor = $s.Tag; Build-Swatches })
        [void]$wp.Children.Add($b)
    }
}

function Show-Profile($p) {
    $m = $script:Mgr
    $script:MgrSel = $p
    $script:MgrColor = $p.cor
    $main = Test-Principal $p
    $m.FindName('EdTitle').Text = "$($p.icone)  $($p.nome)"
    $m.FindName('EdNome').Text = $p.nome
    $m.FindName('EdIcone').Text = $p.icone
    $m.FindName('EdPorta').Text = if ($main) { 'padrão' } else { [string]$p.porta }
    $m.FindName('EdPorta').IsEnabled = -not $main
    $m.FindName('EdHome').Text = Get-DataHome $p
    $m.FindName('EdSize').Text = "Criado: $(if ($p.criadoEm) { ([datetime]$p.criadoEm).ToString('dd/MM/yyyy') } else { '-' })   ·   $(Format-Ago $p.ultimoUso)"
    $m.FindName('EdNote').Text = if ($main) { 'Perfil principal: usa os dados normais do Kiro Crew (esta é a sua instalação original). A pasta e a porta não mudam.' } else { 'Perfil isolado: não vê a memória nem as sessões dos outros perfis.' }
    $m.FindName('BtnRemove').IsEnabled = -not $main
    $m.FindName('BtnDefault').IsEnabled = $p.id -ne $script:Cfg.padrao
    Build-Swatches
    Show-MgrAccount $p
    Update-MgrStatus
}

$script:AcctSel = $null

function Show-MgrAccount($p) {
    $m = $script:Mgr; if (-not $m) { return }
    $c = $p.conta
    $m.FindName('EdAcct').Text = (Get-AcctLabel $p) -replace '^conta: ', ''
    $hint = if (-not $c) { 'Perguntando ao Kiro Crew deste perfil...' } elseif ($c.own) { 'Login próprio deste perfil. Os outros perfis não usam esta conta.' } else { 'Sem login próprio. Entre com uma conta abaixo para separar este perfil.' }
    $m.FindName('EdAcctHint').Text = $hint
    $m.FindName('BtnLogout').IsEnabled = [bool]($c -and $c.own)
    if (-not $script:AcctSel -or -not (Get-AccountById $script:AcctSel)) { $script:AcctSel = if ($p.contaId -and (Get-AccountById $p.contaId)) { $p.contaId } else { @($script:Cfg.contas)[0].id } }
    Build-AcctChips
}

function Build-AcctChips {
    $wp = $script:Mgr.FindName('AcctChips'); $wp.Children.Clear()
    foreach ($a in $script:Cfg.contas) {
        $sel = $a.id -eq $script:AcctSel
        $bg = if ($sel) { '#408B5CF6' } else { '#14FFFFFF' }
        $bd = if ($sel) { '#A78BFA' } else { '#33FFFFFF' }
        $sub = $script:Providers[[string]$a.provider]
        if ($a.startUrl) { $sub += ' · ' + ([uri]$a.startUrl).Host.Split('.')[0] }
        $b = [Windows.Markup.XamlReader]::Parse(@"
<Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Tag="$(Esc $a.id)" Margin="0,0,8,8" Cursor="Hand" ToolTip="$(Esc $a.startUrl)">
  <Button.Template><ControlTemplate TargetType="Button">
    <Border x:Name="b" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" CornerRadius="10" Background="$bg" BorderBrush="$bd" BorderThickness="1.5" Padding="12,6">
      <StackPanel>
        <TextBlock Text="$(Esc $a.nome)" Foreground="White" FontSize="12.5" FontWeight="SemiBold"/>
        <TextBlock Text="$(Esc $sub)" Foreground="#94A3B8" FontSize="10.5"/>
      </StackPanel>
    </Border>
    <ControlTemplate.Triggers>
      <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="BorderBrush" Value="#C4B5FD"/></Trigger>
    </ControlTemplate.Triggers>
  </ControlTemplate></Button.Template>
</Button>
"@)
        $b.Add_Click({ param($s, $e) $script:AcctSel = $s.Tag; Build-AcctChips })
        $b.Add_MouseRightButtonUp({
            param($s, $e)
            $a = Get-AccountById $s.Tag
            if ($a -and (Ask "Remover a conta salva '$($a.nome)' da lista?`n`nIsso não sai da conta em nenhum perfil.")) {
                $script:Cfg.contas = @($script:Cfg.contas | Where-Object { $_.id -ne $a.id }); Save-Config
                if ($script:AcctSel -eq $a.id) { $script:AcctSel = $null }
                Show-MgrAccount $script:MgrSel
            }
        })
        [void]$wp.Children.Add($b)
    }
}

$script:AcctDlgBody = @'
<StackPanel Margin="26,18,26,22">
  <DockPanel>
    <TextBlock Text="Nova conta Kiro" Foreground="White" FontSize="17" FontWeight="Bold"/>
    <Button x:Name="BtnClose" DockPanel.Dock="Right" HorizontalAlignment="Right" Style="{StaticResource Chrome}" Content="✕"/>
  </DockPanel>
  <TextBlock Text="Fica salva aqui para usar em qualquer perfil." Foreground="#A5B4FC" FontSize="11.5" Margin="0,2,0,0"/>
  <TextBlock Style="{StaticResource Label}" Text="NOME (como vai aparecer)"/>
  <TextBox x:Name="AName"/>
  <TextBlock Style="{StaticResource Label}" Text="TIPO"/>
  <WrapPanel x:Name="AType"/>
  <StackPanel x:Name="IdcBox">
    <TextBlock Style="{StaticResource Label}" Text="START URL (Identity Center)"/>
    <TextBox x:Name="AUrl" Text="https://"/>
    <TextBlock Style="{StaticResource Label}" Text="REGIÃO"/>
    <TextBox x:Name="ARegion" Text="us-east-1"/>
  </StackPanel>
  <TextBlock x:Name="AErr" Foreground="#FCA5A5" FontSize="11.5" Margin="0,10,0,0" TextWrapping="Wrap"/>
  <WrapPanel Margin="0,10,0,0">
    <Button x:Name="BtnOk" Style="{StaticResource Primary}" Content="Salvar conta"/>
    <Button x:Name="BtnCancel" Style="{StaticResource Btn}" Content="Cancelar"/>
  </WrapPanel>
</StackPanel>
'@

function Show-AccountDialog {
    $d = New-Window $script:AcctDlgBody 470
    $d.Owner = $script:Mgr
    $script:Dlg = $d; $script:DlgType = 'idc'
    $draw = {
        $wp = $script:Dlg.FindName('AType'); $wp.Children.Clear()
        foreach ($k in $script:Providers.Keys) {
            $b = New-Object System.Windows.Controls.Button
            $b.Content = $script:Providers[$k]; $b.Tag = $k
            $b.Style = $script:Dlg.FindResource($(if ($k -eq $script:DlgType) { 'Primary' } else { 'Btn' }))
            $b.Add_Click({ param($s, $e) $script:DlgType = $s.Tag; & $script:DlgDraw })
            [void]$wp.Children.Add($b)
        }
        $script:Dlg.FindName('IdcBox').Visibility = $(if ($script:DlgType -eq 'idc') { 'Visible' } else { 'Collapsed' })
    }
    $script:DlgDraw = $draw
    & $draw
    $d.FindName('BtnClose').Add_Click({ $script:Dlg.Close() })
    $d.FindName('BtnCancel').Add_Click({ $script:Dlg.Close() })
    $d.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'Escape') { $script:Dlg.Close() } })
    $d.FindName('BtnOk').Add_Click({
        $nome = $script:Dlg.FindName('AName').Text.Trim()
        if (-not $nome) { $script:Dlg.FindName('AErr').Text = 'Dê um nome à conta.'; return }
        $isIdc = $script:DlgType -eq 'idc'
        $a = New-Account ('c-' + [guid]::NewGuid().ToString('N').Substring(0, 8)) $nome $script:DlgType `
            $(if ($isIdc) { $script:Dlg.FindName('AUrl').Text.Trim() } else { $null }) `
            $(if ($isIdc) { $script:Dlg.FindName('ARegion').Text.Trim() } else { $null })
        $err = Test-AccountFields $a
        if ($err) { $script:Dlg.FindName('AErr').Text = $err; return }
        $script:Cfg.contas = @($script:Cfg.contas) + $a; Save-Config
        $script:AcctSel = $a.id
        $script:Dlg.Close()
    })
    $d.FindName('AName').Focus() | Out-Null
    [void]$d.ShowDialog()
    $script:Dlg = $null
    if ($script:MgrSel) { Show-MgrAccount $script:MgrSel }
}

function Update-MgrStatus {
    if (-not $script:Mgr -or -not $script:MgrSel) { return }
    $running = (Get-ProfileProcs $script:MgrSel (Get-KcProcs)).Count -gt 0
    $pill = $script:Mgr.FindName('EdPill'); $txt = $script:Mgr.FindName('EdPillText')
    if ($running) { $pill.Background = Get-Brush '#2622C55E'; $txt.Foreground = Get-Brush '#86EFAC'; $txt.Text = '● rodando' }
    else { $pill.Background = Get-Brush '#22334155'; $txt.Foreground = Get-Brush '#CBD5E1'; $txt.Text = '○ parado' }
    $script:Mgr.FindName('BtnStop').IsEnabled = $running
}

function Open-Path($path) {
    if (Test-Path -LiteralPath $path) { Start-Process explorer.exe -ArgumentList "`"$path`"" }
    else { Show-Toast "Pasta ainda não existe: $path" }
}

function Show-Manager {
    $script:Mgr = New-Window $script:MgrBody 900
    $m = $script:Mgr
    if ($script:Main -and $script:Main.IsLoaded) { $m.Owner = $script:Main }
    $m.FindName('GhostHost').Content = New-Ghost 34 38
    $m.FindName('EdUser').Text = [string]$script:Cfg.usuario
    $m.FindName('EdAuto').Text = [string]$script:Cfg.autoSegundos

    $m.FindName('BtnClose').Add_Click({ $script:Mgr.Close() })
    $m.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'Escape') { $script:Mgr.Close() } })
    $m.FindName('List').Add_SelectionChanged({
        param($s, $e)
        if ($s.SelectedItem) { $p = Get-ProfileById $s.SelectedItem.Tag; if ($p) { Show-Profile $p } }
    })

    $m.FindName('BtnSave').Add_Click({
        $p = $script:MgrSel; if (-not $p) { return }
        $nome = $script:Mgr.FindName('EdNome').Text.Trim()
        if (-not $nome) { Show-Toast 'Dê um nome ao perfil.'; return }
        if (-not (Test-Principal $p)) {
            $porta = 0
            if (-not [int]::TryParse($script:Mgr.FindName('EdPorta').Text.Trim(), [ref]$porta) -or $porta -lt 1024 -or $porta -gt 65535) { Show-Toast 'Porta inválida (use 1024 a 65535).'; return }
            if ($script:Cfg.perfis | Where-Object { $_.id -ne $p.id -and [int]$_.porta -eq $porta }) { Show-Toast "A porta $porta já é de outro perfil."; return }
            $p.porta = $porta
        }
        $p.nome = $nome
        $ic = $script:Mgr.FindName('EdIcone').Text.Trim(); $p.icone = if ($ic) { $ic } else { $nome.Substring(0, 1).ToUpper() }
        $p.cor = $script:MgrColor
        Save-Config; Fill-List; Select-InList $p.id
        Show-Toast "Perfil $nome salvo."
    })

    $m.FindName('BtnLaunch').Add_Click({ if ($script:MgrSel) { Start-KcProfile $script:MgrSel; Show-Toast "Abrindo $($script:MgrSel.nome)..." } })

    $m.FindName('BtnDefault').Add_Click({
        $script:Cfg.padrao = $script:MgrSel.id; Save-Config; Fill-List; Select-InList $script:MgrSel.id
        Show-Toast "$($script:MgrSel.nome) agora é o perfil padrão (Enter abre ele)."
    })

    $m.FindName('BtnStop').Add_Click({
        $p = $script:MgrSel
        $warn = if (Test-Principal $p) { "`n`nAtenção: este é o perfil principal. Se você estiver usando o Kiro Crew dele agora, ele vai fechar." } else { '' }
        if (Ask "Parar o perfil $($p.nome)?$warn") { $n = Stop-KcProfile $p; Show-Toast "Perfil $($p.nome) parado ($n processos)."; Update-MgrStatus }
    })

    $m.FindName('BtnFolder').Add_Click({ Open-Path (Get-DataHome $script:MgrSel) })
    $m.FindName('BtnMemory').Add_Click({ Open-Path (Join-Path (Get-DataHome $script:MgrSel) 'workspace\memory') })
    $m.FindName('BtnLogs').Add_Click({ Open-Path (Join-Path (Get-UData $script:MgrSel) 'logs') })

    $m.FindName('BtnSize').Add_Click({
        $p = $script:MgrSel; $script:Mgr.FindName('EdSize').Text = 'Calculando tamanho...'
        $job = Start-Job -ScriptBlock $script:SizeJob -ArgumentList (Get-DataHome $p)
        Add-BgJob $job { param($out) if ($script:Mgr -and $script:Mgr.IsVisible) { $script:Mgr.FindName('EdSize').Text = "Tamanho dos dados: $(Format-Size ([double]($out | Select-Object -Last 1)))" } }
    })

    $m.FindName('BtnBackup').Add_Click({
        $p = $script:MgrSel
        New-Item -ItemType Directory -Force -Path $script:BackupDir | Out-Null
        $dst = Join-Path $script:BackupDir ("{0}-{1:yyyyMMdd-HHmmss}.zip" -f $p.id, (Get-Date))
        $job = Start-Job -ScriptBlock $script:BackupJob -ArgumentList (Get-DataHome $p), $dst
        Add-BgJob $job ([scriptblock]::Create("param(`$out) `$r = ([string](`$out | Select-Object -Last 1)).Split('|'); if (`$script:Mgr -and `$script:Mgr.IsVisible) { Show-Toast ('Backup pronto: ' + `$r[0] + ' arquivos (' + `$r[1] + ' em uso pulados). ' + '$dst') }"))
        Show-Toast "Backup começou em segundo plano. Vai para $script:BackupDir"
    })

    $m.FindName('BtnShortcut').Add_Click({
        $p = $script:MgrSel
        $desk = [Environment]::GetFolderPath('Desktop')
        $lnkPath = Join-Path $desk ("Kiro Crew - {0}.lnk" -f ($p.nome -replace '[\\/:*?"<>|]', ''))
        $sh = New-Object -ComObject WScript.Shell; $l = $sh.CreateShortcut($lnkPath)
        $l.TargetPath = Join-Path $PSScriptRoot 'iniciar-kirocrew.bat'
        $l.Arguments = "-Open $($p.id)"
        $l.IconLocation = "$script:Exe,0"; $l.WorkingDirectory = $PSScriptRoot; $l.WindowStyle = 7; $l.Save()
        Show-Toast "Atalho criado na área de trabalho: $(Split-Path $lnkPath -Leaf)"
    })

    $m.FindName('BtnRemove').Add_Click({
        $p = $script:MgrSel
        if (-not (Ask "Remover $($p.nome) da lista?`n`nOs dados NÃO são apagados. Eles ficam em:`n$($p.home)")) { return }
        $script:Cfg.perfis = @($script:Cfg.perfis | Where-Object { $_.id -ne $p.id })
        if ($script:Cfg.padrao -eq $p.id) { $script:Cfg.padrao = $script:Cfg.perfis[0].id }
        Save-Config; Fill-List; Select-InList $script:Cfg.padrao
        Show-Toast "$($p.nome) saiu da lista. Os dados continuam no disco."
    })

    $newHandler = {
        param($s, $e)
        $dup = $s.Name -eq 'BtnDup'
        $src = $script:MgrSel
        $nome = if ($dup) { "$($src.nome) (cópia)" } else { 'Novo perfil' }
        $id = New-Slug $nome
        $cor = if ($dup) { $src.cor } else { $script:Palette[@($script:Cfg.perfis).Count % $script:Palette.Count] }
        $icone = if ($dup) { $src.icone } else { 'N' }
        $p = New-Profile $id $nome $icone $cor (Join-Path $env:USERPROFILE ".kiro\crew-$id") (Get-FreePort) (Join-Path $env:APPDATA "KiroCrew-$id")
        $script:Cfg.perfis = @($script:Cfg.perfis) + $p
        Save-Config; Fill-List; Select-InList $id
        $script:Mgr.FindName('EdNome').Focus() | Out-Null; $script:Mgr.FindName('EdNome').SelectAll()
        Show-Toast "Perfil criado. Troque o nome e clique em Salvar. A pasta só é criada na 1ª vez que abrir."
    }
    $m.FindName('BtnNew').Add_Click($newHandler)
    $m.FindName('BtnDup').Add_Click($newHandler)

    $m.FindName('BtnSaveCfg').Add_Click({
        $auto = 0
        if (-not [int]::TryParse($script:Mgr.FindName('EdAuto').Text.Trim(), [ref]$auto) -or $auto -lt 0 -or $auto -gt 60) { Show-Toast 'Auto-abrir: use 0 a 60 segundos.'; return }
        $script:Cfg.autoSegundos = $auto
        $script:Cfg.usuario = $script:Mgr.FindName('EdUser').Text.Trim()
        Save-Config
        if ($script:Main) { $script:Main.FindName('Greeting').Text = Get-Greeting }
        Show-Toast $(if ($auto) { "Ajustes salvos. O padrão abre sozinho em $auto s." } else { 'Ajustes salvos. Auto-abrir desligado.' })
    })

    $t = New-Object System.Windows.Threading.DispatcherTimer
    $t.Interval = [TimeSpan]::FromSeconds(2)
    $t.Add_Tick({ Update-MgrStatus; Invoke-BgJobsTick })
    $t.Start()

    $m.FindName('BtnAcctRefresh').Add_Click({ Update-Account $script:MgrSel })
    $m.FindName('BtnAcctNew').Add_Click({ Show-AccountDialog })
    $m.FindName('BtnLogin').Add_Click({
        $p = $script:MgrSel; $a = Get-AccountById $script:AcctSel
        if (-not $a) { Show-Toast 'Escolha uma conta primeiro.'; return }
        Start-AccountLogin $p $a
        Show-Toast "Abri uma janela de login para $($p.nome). Siga o código no navegador."
    })
    $m.FindName('BtnLogout').Add_Click({
        $p = $script:MgrSel
        if (Ask "Sair da conta própria do perfil $($p.nome)?`n`nEle volta a usar o login do kiro-cli (compartilhado).") { Start-AccountLogout $p; Show-Toast 'Saindo da conta...' }
    })

    Fill-List; Select-InList $script:Cfg.padrao
    if ($Snapshot) { return $m }
    [void]$m.ShowDialog()
    $t.Stop()
    $script:Mgr = $null
}

# ======================================================================
#  Entrada
# ======================================================================
Load-Config

if ($Open) {
    $p = Get-ProfileById $Open
    if ($p) { Start-KcProfile $p }
    return
}

if ($Snapshot) {
    function Save-Png($win, $path) {
        $win.Left = -5000; $win.Top = -5000; $win.ShowInTaskbar = $false
        $win.Show(); $win.UpdateLayout()
        $frame = New-Object System.Windows.Threading.DispatcherFrame
        $tm = New-Object System.Windows.Threading.DispatcherTimer; $tm.Interval = [TimeSpan]::FromMilliseconds(700)
        $tm.Add_Tick({ $tm.Stop(); $frame.Continue = $false }.GetNewClosure()); $tm.Start()
        [System.Windows.Threading.Dispatcher]::PushFrame($frame)
        $root = $win.Content
        $bw = [int]$root.ActualWidth + 36; $bh = [int]$root.ActualHeight + 36
        $bmp = New-Object System.Windows.Media.Imaging.RenderTargetBitmap($bw, $bh, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
        $bmp.Render($root)
        $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
        $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bmp))
        $fs = [IO.File]::Create($path); $enc.Save($fs); $fs.Close()
        $win.Close()
    }
    $script:Main = New-Window $script:MainBody 600
    $script:Main.FindName('GhostHost').Content = New-Ghost 58 64
    $script:Main.FindName('Greeting').Text = Get-Greeting
    $script:Main.FindName('ChkClose').IsChecked = [bool]$script:Cfg.fecharAoAbrir
    Build-Cards
    Update-AllAccounts
    $limit = (Get-Date).AddSeconds(60)
    while (($script:Jobs.Count -gt 0) -and ((Get-Date) -lt $limit)) { Start-Sleep -Milliseconds 300; Invoke-BgJobsTick }
    Build-Cards
    if ($Manager) { Save-Png (@(Show-Manager)[-1]) $Snapshot } else { Save-Png $script:Main $Snapshot }
    return
}

Show-Main
