#!/bin/bash
# 04b-bastion-session-recorder.sh
# Wraps SSH sessions in `script` to produce a full terminal recording.
# Referenced by ForceCommand in 04-bastion-sshd-hardening.conf.
# Mitigates R8 (misuse goes undetected) and R1 (deliberate exfiltration).
#
# Install on the bastion:
#   sudo cp 04b-bastion-session-recorder.sh /usr/local/bin/record-ssh-session
#   sudo chmod 755 /usr/local/bin/record-ssh-session
#   sudo mkdir -p /var/log/ssh-sessions
#   sudo chmod 700 /var/log/ssh-sessions  # root-only read

LOG_DIR=/var/log/ssh-sessions
SESSION_LOG="${LOG_DIR}/${USER}_$(date +%Y%m%d_%H%M%S)_$$.log"

mkdir -p "$LOG_DIR"
chmod 700 "$LOG_DIR"

# If this is a port-forwarding-only session (no TTY), allow it through
# without recording — there is nothing interactive to record.
# The PermitOpen restriction in sshd_config controls where it can go.
if [ -z "$SSH_TTY" ]; then
    exec "$SHELL"
fi

# Interactive session: wrap in script
echo "Session recording started. All activity is logged." >&2
exec /usr/bin/script -q -f -c "${SHELL:-/bin/bash}" "$SESSION_LOG"
