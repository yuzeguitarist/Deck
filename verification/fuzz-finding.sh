#!/usr/bin/env bash
set -euo pipefail

for artifact in "$1"/*; do
    [[ -f "$artifact" && ! -L "$artifact" ]] || continue
    name="${artifact##*/}"
    if [[ "$name" =~ ^(crash|timeout|oom|leak)-[0-9a-f]{40}$ ]]; then
        printf 'finding=%s\n' "$name" >> "$GITHUB_OUTPUT"
        if [[ -z "${REPORT_CERT:-}" ]]; then
            echo '::warning::No recipient certificate. The input will be discarded.'
            exit 0
        fi

        # Public runners receive only the certificate. Never upload the input or the raw log.
        openssl cms -encrypt -binary -aes-256-gcm -outform DER \
            -recip <(printf '%s\n' "$REPORT_CERT") -keyopt rsa_padding_mode:oaep -keyopt rsa_oaep_md:sha256 \
            -in "$artifact" -out "$RUNNER_TEMP/input.cms"
        echo 'encrypted=true' >> "$GITHUB_OUTPUT"
        break
    fi
done
