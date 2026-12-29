param([string]$Destination = (Join-Path $PSScriptRoot '..\models'))
$ErrorActionPreference = 'Stop'
$base = 'https://huggingface.co/TelegramMessenger/TinyASR/resolve/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239'
New-Item -ItemType Directory -Force -Path $Destination | Out-Null
foreach ($line in Get-Content (Join-Path $PSScriptRoot 'models.sha256')) {
    $expected, $path = $line -split '\s+'
    $file = Join-Path $Destination (Split-Path $path -Leaf)
    if ((Test-Path $file) -and (Get-FileHash $file -Algorithm SHA256).Hash -eq $expected) { continue }
    $tmp = "$file.$PID.part"
    try {
        curl.exe -fsSL --retry 4 "$base/$path.gz" -o "$tmp.gz"
        if ($LASTEXITCODE) { throw "Download failed for $path" }
        $inputFile = [IO.File]::OpenRead("$tmp.gz")
        try {
            $gzip = [IO.Compression.GZipStream]::new($inputFile, [IO.Compression.CompressionMode]::Decompress)
            try {
                $outputFile = [IO.File]::Create($tmp)
                try { $gzip.CopyTo($outputFile) } finally { $outputFile.Dispose() }
            } finally { $gzip.Dispose() }
        } finally { $inputFile.Dispose() }
        if ((Get-FileHash $tmp -Algorithm SHA256).Hash -ne $expected) { throw "Checksum mismatch for $path" }
        Move-Item -Force $tmp $file
        Write-Host "Verified $path"
    } finally { Remove-Item -Force "$tmp.gz", $tmp -ErrorAction SilentlyContinue }
}
