"""Check WinRM into the guest and a separate TCP connection back to the Mac."""
import ipaddress
import secrets
import socket
import subprocess
import sys
from pathlib import Path


def verify(host):
    address = ipaddress.IPv4Address(host)
    if not address.is_private or address.is_loopback or address.is_unspecified:
        raise ValueError("Use the Mac's private LAN IPv4 address")
    nonce = secrets.token_hex(16)
    with socket.socket() as server:
        server.bind((str(address), 0))
        server.listen(2)
        server.settimeout(10)
        port = server.getsockname()[1]
        command = f"""
$ErrorActionPreference = 'Stop'
$os = Get-CimInstance Win32_OperatingSystem
$arch = (Get-CimInstance Win32_Processor | Select-Object -First 1).Architecture
if ($arch -ne 12 -or $os.Caption -notmatch 'Windows 11') {{ throw 'Expected Windows 11 ARM64' }}
Write-Output "$($os.Caption) build $($os.BuildNumber) ARM64"
$tcp = New-Object System.Net.Sockets.TcpClient
try {{
  $tcp.Connect('{address}', {port})
  $bytes = [Text.Encoding]::ASCII.GetBytes('{nonce}')
  $tcp.GetStream().Write($bytes, 0, $bytes.Length)
}} finally {{ $tcp.Dispose() }}
Write-Output 'ABOX_WINRM_OK'
"""
        result = subprocess.run(
            ["vagrant", "winrm", "-c", command],
            cwd=Path(__file__).resolve().parent, text=True,
            # Keep the callback listener alive during slow Windows startups.
            stdout=subprocess.PIPE, check=True, timeout=300,
        )
        if "ABOX_WINRM_OK" not in result.stdout:
            raise RuntimeError("Windows command did not complete")
        print(result.stdout.strip())
        with server.accept()[0] as conn:
            conn.settimeout(5)
            if conn.makefile("rb").read(33) != nonce.encode():
                raise RuntimeError("Unexpected callback")
    print(f"PASS Mac -> Windows (WinRM), Windows -> Mac ({address}:{port} TCP)")


if __name__ == "__main__":
    verify(sys.argv[1] if len(sys.argv) > 1 else subprocess.check_output(
        ["ipconfig", "getifaddr", "en0"], text=True).strip())
