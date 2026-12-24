"""One-time, explicit opt-in to a persistent, local development identity."""
from pathlib import Path
import os
import secrets
import subprocess
import tempfile

os.umask(0o077)
pin = Path(".local/signing-identity")
name = "Relay Local Development"
security = "/usr/bin/security"
openssl = "/usr/bin/openssl"
keychain = Path.home() / "Library/Keychains/login.keychain-db"
if pin.exists():
    raise SystemExit(f"Relay already has a signing identity in {pin}")
if not keychain.is_file():
    raise SystemExit("Login keychain unavailable")
pin.parent.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory() as folder:
    work = Path(folder)
    cert = work / "certificate.pem"
    key = work / "private.pem"
    package = work / "import.p12"
    config = work / "certificate.cnf"
    config.write_text(f"""[req]
prompt = no
distinguished_name = subject
x509_extensions = extensions
[subject]
CN = {name}
[extensions]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
""")
    # Reuse the certificate if a prior run imported it before recording the pin.
    found = subprocess.run([security, "find-certificate", "-c", name, "-p", keychain],
                           capture_output=True)
    if found.returncode == 0:
        cert.write_bytes(found.stdout)
    else:
        if found.returncode != 44:
            raise SystemExit(found.stderr.decode())
        subprocess.run([openssl, "req", "-new", "-x509", "-config", config,
                        "-newkey", "rsa:3072", "-nodes", "-days", "3650",
                        "-keyout", key, "-out", cert], check=True)
        password = secrets.token_hex(24)
        subprocess.run([openssl, "pkcs12", "-export", "-name", name, "-inkey", key,
                        "-in", cert, "-out", package, "-passout", "stdin"], input=(password+"\n").encode(), check=True)
        imported = subprocess.run([security, "import", package, "-k", keychain,
                                   "-f", "pkcs12", "-P", password, "-x", "-T", "/usr/bin/codesign"])
        if imported.returncode:
            raise SystemExit("Certificate import failed")
    fingerprint = subprocess.check_output([openssl, "x509", "-in", cert, "-noout",
                                          "-fingerprint", "-sha1"], text=True)
    identity = fingerprint.strip().split("=")[1].replace(":", "")
    probe = work / "probe"
    probe.write_bytes(Path("build/RelayChooser").read_bytes())
    probe.chmod(0o700)
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", identity, probe], check=True)
    with pin.open("x") as file:
        file.write(identity + "\n")
    print(f"Relay signing identity saved in {pin}")
