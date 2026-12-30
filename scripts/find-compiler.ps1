$ErrorActionPreference = 'Stop'
foreach ($folder in 'Framework64', 'Framework') {
    $compiler = Join-Path $env:WINDIR "Microsoft.NET/$folder/v4.0.30319/csc.exe"
    if (Test-Path -LiteralPath $compiler -PathType Leaf) { return $compiler }
}
throw '未找到 C# 编译器。请在安装了 .NET Framework 4.8 的 Windows 上运行。'
