#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RES_DIR="$ROOT_DIR/T-Sign/Resources"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

mkdir -p "$RES_DIR"

echo "[T-Sign] Fetching backloop.dev loopback TLS pack..."
curl -fsSL "https://backloop.dev/pack.json" -o "$TMP_DIR/pack.json"

python3 - "$TMP_DIR/pack.json" "$TMP_DIR" "$RES_DIR" << 'PY'
import json, sys, pathlib

pack_path, tmp_dir, res_dir = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3])
data = json.loads(pack_path.read_text(encoding="utf-8"))

cert_pem = data.get("cert", "")
key1 = data.get("key1", "")
key2 = data.get("key2", "")
domain = data.get("info", {}).get("domains", {}).get("commonName", "*.backloop.dev")

if not cert_pem or not (key1 or key2):
    raise SystemExit("backloop.dev pack.json missing cert or private key")

(tmp_dir / "cert.pem").write_text(cert_pem, encoding="utf-8")
(tmp_dir / "key.pem").write_text((key1 + "\n" + key2).strip() + "\n", encoding="utf-8")
(res_dir / "backloop_domain.txt").write_text(domain.strip() + "\n", encoding="utf-8")
print(f"[T-Sign] Domain: {domain}")
PY

# Export PKCS#12 using legacy/compatible PBE when OpenSSL 3 is active or LibreSSL on macOS
if /usr/bin/openssl version | grep -qi "OpenSSL 3"; then
    /usr/bin/openssl pkcs12 -export \
        -legacy \
        -in "$TMP_DIR/cert.pem" \
        -inkey "$TMP_DIR/key.pem" \
        -out "$RES_DIR/backloop.p12" \
        -passout pass:tsign
else
    /usr/bin/openssl pkcs12 -export \
        -in "$TMP_DIR/cert.pem" \
        -inkey "$TMP_DIR/key.pem" \
        -out "$RES_DIR/backloop.p12" \
        -passout pass:tsign
fi

# Verify SecPKCS12Import compatibility on macOS
swift - "$RES_DIR/backloop.p12" << 'SWIFT'
import Foundation
import Security

let path = CommandLine.arguments[1]
let data = try Data(contentsOf: URL(fileURLWithPath: path))
var items: CFArray?
let status = SecPKCS12Import(data as CFData, [kSecImportExportPassphrase as String: "tsign"] as CFDictionary, &items)
guard status == errSecSuccess, let array = items as? [[String: Any]], !array.isEmpty else {
    fputs("SecPKCS12Import failed with status: \(status)\n", stderr)
    exit(1)
}
print("[T-Sign] Verified backloop.p12 via SecPKCS12Import (\(array.count) identity)")
SWIFT
