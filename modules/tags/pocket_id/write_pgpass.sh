set -eu
umask 077
password=
read -r password < "$CREDENTIALS_DIRECTORY/postgres-password" || [ -n "$password" ]
case "$password" in
  *[!0-9a-f]* | "") exit 1 ;;
  *) : ;; # Valid characters; length is checked below.
esac
[ "${#password}" -eq 64 ]
printf '*:5432:pocket_id:pocket_id:%s\n' "$password" > "$1"
