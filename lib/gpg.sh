#!/usr/bin/env bash

gpg_in_home() {
  local homedir="$1"
  shift
  if [[ -n "$homedir" ]]; then
    gpg --homedir "$homedir" "$@"
  else
    gpg "$@"
  fi
}

gpg_generate_rsa_key() {
  local homedir="$1" name="$2" email="$3" passphrase="$4"
  local -a options=(--batch --pinentry-mode loopback)

  [[ -z "$passphrase" ]] || options+=(--passphrase "$passphrase")
  {
    cat <<EOF
Key-Type: RSA
Key-Length: 2048
Subkey-Type: RSA
Subkey-Length: 2048
Name-Real: $name
Name-Email: $email
Expire-Date: 1y
EOF
    [[ -n "$passphrase" ]] || printf '%%no-protection\n'
    printf '%%commit\n'
  } | gpg_in_home "$homedir" "${options[@]}" --generate-key
}

gpg_key_field() {
  local homedir="$1" record="$2" field="$3"
  shift 3

  gpg_in_home "$homedir" --with-colons "$@" 2>/dev/null |
    awk -F: -v record="$record" -v field="$field" '
      !found && $1 == record && $field != "" { print $field; found = 1 }
      END { exit !found }
    '
}

gpg_secret_key_id() {
  gpg_key_field "$1" sec 5 --list-secret-keys "$2"
}

gpg_secret_key_fingerprint() {
  gpg_key_field "$1" fpr 10 --list-secret-keys "$2"
}

gpg_public_key_fingerprint() {
  gpg_key_field "$1" fpr 10 --list-keys "$2"
}

gpg_public_key_id_from_file() {
  gpg_key_field "$1" pub 5 --show-keys -- "$2"
}

gpg_delete_key() {
  local homedir="$1" fingerprint="$2"

  if gpg_in_home "$homedir" --list-secret-keys "$fingerprint" >/dev/null 2>&1; then
    gpg_in_home "$homedir" --batch --yes --delete-secret-and-public-key "$fingerprint"
  else
    gpg_in_home "$homedir" --batch --yes --delete-key "$fingerprint"
  fi
}

gpg_sign_key() {
  gpg_in_home "$1" --batch --yes --pinentry-mode loopback \
    --passphrase "$4" --local-user "$2" --quick-sign-key "$3"
}

gpg_set_ownertrust() {
  printf '%s:%s:\n' "$2" "$3" | gpg_in_home "$1" --import-ownertrust >/dev/null
}
