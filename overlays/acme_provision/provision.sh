#!/usr/bin/env bash

set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "Usage: acme-provision <acme-host> <machine>" >&2
  exit 2
fi

acme_host=$1
machine=$2
acme_hosts=(@acmeHostsEscaped@)
found=0
for host in "${acme_hosts[@]}"; do
  if [[ "$host" == "$acme_host" ]]; then
    found=1
    break
  fi
done
if [[ "$found" -ne 1 ]]; then
  echo "Unknown ACME host: $acme_host" >&2
  echo "Known ACME hosts: ${acme_hosts[*]}" >&2
  exit 2
fi

acme_ip="$(jq -er --arg m "$acme_host" '.[$m]' "@machinesJson@" 2>/dev/null)" || {
  echo "Unknown ACME machine IP: $acme_host" >&2
  exit 2
}
machine_ip="$(jq -er --arg m "$machine" '.[$m]' "@machinesJson@" 2>/dev/null)" || {
  echo "Unknown machine: $machine" >&2
  exit 2
}

acme_fqdn="$acme_host.node.@domain@"
acme_url="https://${acme_fqdn}:@acmePort@"
common_name="$machine.node.@domain@"
if [[ -n ${CLAN_DIR:-} ]]; then
  clan_dir=$CLAN_DIR
else
  clan_dir=$(git rev-parse --show-toplevel)
fi
account="root@$common_name"
account_dir="@acmeDirectory@/accounts/${acme_fqdn}_@acmePort@/$account"
cert_dir="@acmeDirectory@/certificates"
account_secret_parent="/run/secrets/vars/acme-accounts"
account_secret_json="$account_secret_parent/$acme_host-account.json"
account_secret_key="$account_secret_parent/$acme_host-account.key"
account_secret_json_backup="@acmeDirectory@/previous-acme-account-$acme_host-account.json"
account_secret_key_backup="@acmeDirectory@/previous-acme-account-$acme_host-account.key"
bootstrap_eab="@acmeDirectory@/bootstrap-eab/$acme_host"
provisioned=0

cleanup_bootstrap_eab() {
  ssh -T "root@$acme_ip" systemctl start step-ca-proxy.socket || true
  ssh -T "root@$machine_ip" "rm -f '$bootstrap_eab/kid' '$bootstrap_eab/hmac-key'; rmdir '$bootstrap_eab' 2>/dev/null || true" || true
  if [[ "$provisioned" -eq 0 ]]; then
    ssh -T "root@$machine_ip" bash -s -- \
      "$account_secret_parent" "$account_secret_json" "$account_secret_json_backup" <<'EOF' || true
@restoreAccount@
EOF
    ssh -T "root@$machine_ip" bash -s -- \
      "$account_secret_parent" "$account_secret_key" "$account_secret_key_backup" <<'EOF' || true
@restoreAccount@
EOF
  else
    ssh -T "root@$machine_ip" rm -rf "$account_secret_json_backup" "$account_secret_key_backup" || true
  fi
}
trap cleanup_bootstrap_eab EXIT

kid=$(
  head -c 24 /dev/urandom |
    base64 |
    tr '+/' '-_' |
    tr -d '=\n'
)
hmac_key=$(
  head -c 32 /dev/urandom |
    base64 |
    tr '+/' '-_' |
    tr -d '=\n'
)

ssh -T "root@$machine_ip" true

# Stop socket activation and Step CA so BadgerDB stays unlocked while acme-eab writes;
# restart step-ca-proxy.socket immediately afterward so Step CA wakes on demand for Lego.
ssh -T "root@$acme_ip" systemctl stop step-ca-proxy.socket step-ca-proxy.service step-ca-acme.service
ssh -T "root@$acme_ip" acme-eab add \
  --db "@stepPath@/db" \
  --kid "$kid" \
  --key "$hmac_key" \
  --reference "$machine/$acme_host" \
  --replace
ssh -T "root@$acme_ip" systemctl start step-ca-proxy.socket
ssh -T "root@$acme_ip" systemctl is-active --quiet step-ca-proxy.socket

ssh -T "root@$machine_ip" systemctl stop issue-tls-certificate.service
ssh -T "root@$machine_ip" bash -s -- \
  "$account_secret_json" "$account_secret_json_backup" \
  "$account_secret_key" "$account_secret_key_backup" <<'EOF'
@backupAccount@
EOF
ssh -T "root@$machine_ip" rm -rf "$account_dir" \
  "$cert_dir/$common_name.crt" \
  "$cert_dir/$common_name.issuer.crt" \
  "$cert_dir/$common_name.json" \
  "$cert_dir/$common_name.key"
ssh -T "root@$machine_ip" install -d -m 0700 "$bootstrap_eab"
printf '%s' "$kid" |
  ssh -T "root@$machine_ip" "umask 077; cat > '$bootstrap_eab/kid'"
printf '%s' "$hmac_key" |
  ssh -T "root@$machine_ip" "umask 077; cat > '$bootstrap_eab/hmac-key'"
ssh -T "root@$machine_ip" bash -s -- "$acme_host" <<'EOF'
@issueCertificate@
EOF
ssh -T "root@$machine_ip" "test -s '$account_dir/account.json' && test -s '$account_dir/$account.key'"

ssh -T "root@$machine_ip" cat "$account_dir/account.json" |
  jq -c . |
  clan vars set "$machine" "acme-accounts/$acme_host-account.json"
ssh -T "root@$machine_ip" cat "$account_dir/$account.key" |
  clan vars set "$machine" "acme-accounts/$acme_host-account.key"

all_accounts_present=1
for host in "${acme_hosts[@]}"; do
  for file in account.json account.key; do
    if [[ ! -f "$clan_dir/vars/per-machine/$machine/acme-accounts/$host-$file/secret" ]]; then
      all_accounts_present=0
      break
    fi
  done
done
if [[ "$all_accounts_present" -eq 1 ]]; then
  clan vars fix "$machine"
fi
provisioned=1

printf 'ACME URL: %s/acme/internal/directory\n' "$acme_url"
printf 'Stored ACME account for: %s (%s)\n' "$account" "$acme_host"
