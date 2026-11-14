#!/usr/bin/env bash
# Startup hook of sbx-kit-playwright. Runs as agent at each boot.
# Puts the certificate authority of the sbx proxy into the NSS database of the user, where Chromium reads it. With
# it, an allowed HTTPS host loads, and a host with no rule shows the 403 of the proxy and not a certificate error.
# Never fails the boot: each result is one line.
set -uo pipefail

nick=sbx-proxy
dir=$HOME/.pki/nssdb
db=sql:$dir
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

say() { echo "sbx-playwright: trust: $*"; }

trust() {
  if ! command -v certutil >/dev/null; then
    say "no certutil, the install hook did not run"
    return
  fi
  if [ -z "${PROXY_CA_CERT_B64:-}" ]; then
    say "no PROXY_CA_CERT_B64 in the env of the hook"
    return
  fi
  if ! printf '%s' "$PROXY_CA_CERT_B64" | base64 -d 2>/dev/null |
    openssl x509 -outform DER -out "$work/want.der" 2>/dev/null; then
    say "PROXY_CA_CERT_B64 holds no certificate"
    return
  fi

  mkdir -p "$dir"
  if [ ! -f "$dir/cert9.db" ] && ! certutil -d "$db" -N --empty-password; then
    say "certutil cannot make $dir"
    return
  fi

  if certutil -d "$db" -L -n "$nick" -r >"$work/have.der" 2>/dev/null && cmp -s "$work/have.der" "$work/want.der"; then
    say "found the proxy authority in place"
    return
  fi

  # A sandbox from a template can hold an older authority under the name.
  while certutil -d "$db" -D -n "$nick" 2>/dev/null; do :; done
  if certutil -d "$db" -A -t 'C,,' -n "$nick" -i "$work/want.der"; then
    say "added the proxy authority"
  else
    say "certutil cannot add the certificate"
  fi
}

trust
exit 0
