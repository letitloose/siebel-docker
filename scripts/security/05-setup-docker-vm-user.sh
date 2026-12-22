#!/bin/bash
# 05-setup-docker-vm-user.sh
# Creates a named, least-privilege OS user on the Docker VM for the offshore resource.
# Mitigates R1 (deliberate exfiltration), R2 (credential theft), R7 (shared/stale access).
#
# The user can SSH in and run sqlplus to query the Oracle DB container.
# The user is NOT in the docker, sudo, or wheel groups.
#
# Usage:
#   sudo bash 05-setup-docker-vm-user.sh [username] [engagement-end-date]
#   sudo bash 05-setup-docker-vm-user.sh offshore 2027-02-28
#
# After running:
#   1. Install Oracle Instant Client so the user can run sqlplus without
#      docker group access (see note at end of script).
#   2. Add the offshore resource's SSH public key:
#        sudo tee /home/<user>/.ssh/authorized_keys <<< "<their-public-key>"
#   3. Send them the account name and DB credentials through separate channels.

set -euo pipefail

OFFSHORE_USER="${1:-offshore}"
ENGAGEMENT_END="${2:-2027-02-28}"

echo "==> Creating user: ${OFFSHORE_USER}"

# Create user with no supplementary groups, no password (SSH-key only)
useradd \
    --create-home \
    --shell /bin/bash \
    --comment "Offshore access - time-limited" \
    "$OFFSHORE_USER"

# Lock the password — SSH key authentication only
passwd --lock "$OFFSHORE_USER"

# Set hard account expiry at engagement end
chage --expiredate "$ENGAGEMENT_END" "$OFFSHORE_USER"
echo "    Account expires: ${ENGAGEMENT_END}"

# SSH directory
SSH_DIR="/home/${OFFSHORE_USER}/.ssh"
install -d -m 700 -o "$OFFSHORE_USER" -g "$OFFSHORE_USER" "$SSH_DIR"
install    -m 600 -o "$OFFSHORE_USER" -g "$OFFSHORE_USER" \
    /dev/null "${SSH_DIR}/authorized_keys"

echo "==> Verifying group membership (must NOT include docker, sudo, wheel)"
groups "$OFFSHORE_USER"

echo ""
echo "==> Done. Next steps:"
echo "    1. Add their SSH public key:"
echo "       sudo tee ${SSH_DIR}/authorized_keys <<< '<their-public-key>'"
echo ""
echo "    2. Install Oracle Instant Client on the VM host so they can run"
echo "       sqlplus without docker group access:"
echo "       # On Oracle Linux / RHEL:"
echo "       dnf install oracle-instantclient-release-el8"
echo "       dnf install oracle-instantclient-sqlplus"
echo "       # Then the user connects with:"
echo "       # sqlplus offshore_access/<pwd>@//localhost:1521/ORCLPDB1"
echo ""
echo "    3. Configure the bastion (04-bastion-sshd-hardening.conf) to"
echo "       restrict what the user can do from the jump host."
echo ""
echo "    4. At engagement end, disable the account immediately:"
echo "       sudo usermod --expiredate 1 ${OFFSHORE_USER}"
echo "       sudo sed -i '/<their-public-key-fingerprint>/d' ${SSH_DIR}/authorized_keys"
