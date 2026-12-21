#!/usr/bin/env bash
# Only the disposable macOS runner exercises Security.framework.  No production
# credential, development team, provisioning profile or trust change is needed.
set +o xtrace
set -euo pipefail
umask 077
helper="$(cd "$(dirname "$0")" && pwd)/ios-import-distribution.sh"
temp=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/signing test.XXXXXX")
keychain="$temp/disposable.keychain-db"
p12="$temp/test identity.p12"
cleanup() {
  if [[ -f "$keychain" ]]; then /usr/bin/security delete-keychain "$keychain"; fi
  rm -rf "$temp"
}
trap cleanup EXIT
cd "$temp"
password="fixture $(openssl rand -hex 12) with spaces"
printf 'fixture\n' > "$p12"

# An executable shim records command names only.  The actual argument vector
# must be exactly -i for every command with a password.
mkdir bin
cat > bin/security <<'SH'
#!/usr/bin/env bash
set -eu
case "$1" in
  -i)
    [[ $# == 1 ]] || exit 3
    IFS= read -r line
    printf '%s\n' "${line%% *}" >> operations
    if [[ "${line%% *}" == import ]]; then
      [[ "$line" == *" \"-P\" \"$expected\""* ]] || exit 4
      [[ "$fail_import" == 0 ]] || exit 5
    fi
    ;;
  set-keychain-settings) [[ $# == 4 ]] || exit 6 ;;
  *) exit 7 ;;
esac
SH
chmod 700 bin/security
# Neither file operand may be treated as an option.  Reject it before the
# first keychain operation, even when the input file exists.
reject_path() {
  local status=0
  builtin printf '%s\n' "$password" |
    PATH="$temp/bin:$PATH" expected="$password" fail_import=0 bash "$helper" "$1" "$2" || status=$?
  [[ "$status" == 2 && ! -e operations ]]
}
printf 'fixture\n' > ./-identity.p12
reject_path "$p12" -destination.keychain-db
reject_path -identity.p12 "$keychain"
reject_path "$p12" ""

mock_import() {
  builtin printf '%s\n' "$1" |
    PATH="$temp/bin:$PATH" expected="$password" fail_import="$2" bash "$helper" "$p12" "$keychain"
}
mock_import "$password" 0
[[ "$(cat operations)" == $'create-keychain\nunlock-keychain\nimport\nset-key-partition-list' ]]
if mock_import "$password" 1 2>error; then exit 8; fi
grep -Fq 'operation failed (import)' error
[[ "$(tail -1 operations)" == import ]]
for bad in "" "$password"$'\nextra' "$password\""; do
  if mock_import "$bad" 0 2>error; then exit 9; fi
  [[ "$(cat error)" == 'Missing or invalid IOS_DIST_P12_PASSWORD on stdin.' ]]
done
if bash "$helper" "$p12" "$keychain" </dev/null 2>error; then exit 10; fi
[[ "$(cat error)" == 'Missing or invalid IOS_DIST_P12_PASSWORD on stdin.' ]]

if [[ "$(uname -s)" == Darwin ]]; then
  [[ "${RUNNER_ENVIRONMENT:-}" == github-hosted && "${GITHUB_ACTIONS:-}" == true ]] || exit 11
  openssl req -new -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=Disposable CI Identity' \
    -keyout fixture.key -out fixture.crt >/dev/null 2>&1
  builtin printf '%s\n' "$password" | openssl pkcs12 -export -in fixture.crt -inkey fixture.key \
    -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 -passout stdin -out "$p12"
  builtin printf '%s\n' "$password" | bash "$helper" "$p12" "$keychain"
  security find-identity "$keychain" | grep -F 'Disposable CI Identity' >/dev/null
  # A single failed command must reach the caller as a failure.
  security lock-keychain "$keychain"
  if printf 'unlock-keychain -p wrong "%s"\n' "$keychain" | security -i >/dev/null 2>&1; then exit 12; fi
fi
