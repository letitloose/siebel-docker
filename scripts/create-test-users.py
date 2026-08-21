#!/usr/bin/env python3
"""
create-test-users.py — Create Oracle DB accounts for existing Siebel dev test users.

The Siebel schema import brings all employee records (S_USER, S_CONTACT, S_PARTY)
with their positions, responsibilities, and profiles already populated. All that's
needed to activate a test user is an Oracle DB account.

Usage:
    python3 scripts/create-test-users.py [--dry-run] [--file PATH] [--env PATH]

Options:
    --dry-run       Print all actions without executing any of them.
    --skip-profile  Skip Oracle profile ALTER (if already applied once).
    --file PATH     Path to user YAML (default: scripts/test-users.yml).
    --env PATH      Path to .env file (default: .env).
"""

import argparse
import subprocess
import sys

try:
    import yaml
except ImportError:
    sys.exit("PyYAML required: pip3 install pyyaml")


# ── Config ────────────────────────────────────────────────────────────────────

def load_env(path):
    env = {}
    try:
        with open(path) as f:
            for line in f:
                line = line.strip()
                if line and not line.startswith('#') and '=' in line:
                    k, _, v = line.partition('=')
                    env[k.strip()] = v.strip().strip('"').strip("'")
    except FileNotFoundError:
        sys.exit(f"ERROR: .env not found: {path}")
    return env


def load_users(path):
    try:
        with open(path) as f:
            data = yaml.safe_load(f)
    except FileNotFoundError:
        sys.exit(f"ERROR: User file not found: {path}")
    except yaml.YAMLError as e:
        sys.exit(f"ERROR: Invalid YAML in {path}: {e}")

    defaults = data.get('defaults', {})
    users = data.get('users', [])
    for u in users:
        for k, v in defaults.items():
            u.setdefault(k, v)
    return users


# ── Oracle DB helpers ─────────────────────────────────────────────────────────

PROFILE_SQL = """\
ALTER SESSION SET container = ORCLPDB1;
ALTER SESSION SET "_ORACLE_SCRIPT"=TRUE;
ALTER PROFILE DEFAULT LIMIT PASSWORD_VERIFY_FUNCTION NULL;
ALTER PROFILE DEFAULT LIMIT PASSWORD_REUSE_MAX UNLIMITED;
ALTER PROFILE DEFAULT LIMIT PASSWORD_REUSE_TIME UNLIMITED;
ALTER PROFILE DEFAULT LIMIT PASSWORD_LIFE_TIME UNLIMITED;
ALTER PROFILE DEFAULT LIMIT FAILED_LOGIN_ATTEMPTS UNLIMITED;
EXIT;
"""


def run_sql(db_container, sql, dry_run):
    if dry_run:
        print(f"    [DRY-RUN] sqlplus:\n{sql}")
        return True
    cmd = ["docker", "exec", "-i", db_container, "bash", "-c",
           "export ORACLE_SID=ORCLCDB; sqlplus -s / as sysdba"]
    try:
        r = subprocess.run(cmd, input=sql, stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True, timeout=30)
        out = r.stdout + r.stderr
        # ORA-00955 / ORA-01920 = user already exists — idempotent
        already_exists = "ORA-00955" in out or "ORA-01920" in out
        if "ORA-" in out and not already_exists:
            print(f"    ERROR: {out.strip()}")
            return False
        if already_exists:
            print("    SKIP: Oracle user already exists")
        return True
    except subprocess.TimeoutExpired:
        print("    ERROR: sqlplus timed out")
        return False


def query_sql(db_container, sql, dry_run):
    """Run a SELECT and return stdout lines (excluding headers/blanks), or [] on dry run."""
    if dry_run:
        return ["DRY-RUN"]
    cmd = ["docker", "exec", "-i", db_container, "bash", "-c",
           "export ORACLE_SID=ORCLCDB; sqlplus -s / as sysdba"]
    try:
        r = subprocess.run(cmd, input=sql, stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True, timeout=15)
        return [l.strip() for l in r.stdout.splitlines()
                if l.strip() and not l.strip().startswith('-') and l.strip() != 'no rows selected']
    except subprocess.TimeoutExpired:
        return []


def siebel_user_exists(db_container, user_id, dry_run):
    """Return True if user_id exists in SIEBEL.S_USER in ORCLPDB1."""
    sql = f"""\
ALTER SESSION SET container = ORCLPDB1;
SELECT COUNT(*) FROM SIEBEL.S_USER WHERE LOGIN = '{user_id}';
EXIT;
"""
    lines = query_sql(db_container, sql, dry_run)
    for line in lines:
        if line.isdigit():
            return int(line) > 0
    return dry_run  # dry-run: assume exists


def apply_profile_settings(db_container, dry_run):
    print("Applying Oracle profile settings (idempotent)...")
    return run_sql(db_container, PROFILE_SQL, dry_run)


def create_db_user(user, db_container, dry_run):
    uid  = user['user_id']
    ts   = user.get('tablespace', 'SIEBEL_DATA')
    tmp  = user.get('temp_tablespace', 'TEMP')
    role = user.get('oracle_role', 'SSE_ROLE')

    sql = f"""\
ALTER SESSION SET container = ORCLPDB1;
ALTER SESSION SET "_ORACLE_SCRIPT"=TRUE;
CREATE USER {uid} IDENTIFIED BY {uid}
    DEFAULT TABLESPACE {ts}
    TEMPORARY TABLESPACE {tmp};
GRANT {role} TO {uid};
ALTER USER {uid} DEFAULT ROLE {role};
EXIT;
"""
    print(f"  [DB] Creating Oracle user: {uid}")
    return run_sql(db_container, sql, dry_run)


# ── Per-user orchestration ────────────────────────────────────────────────────

def process_user(user, db_container, dry_run):
    uid   = user['user_id']
    notes = user.get('notes', '')
    print(f"\n{'─' * 55}")
    print(f"  {uid}" + (f"  —  {notes}" if notes else ""))
    print(f"{'─' * 55}")

    # Verify this user exists as a Siebel employee in the schema
    if not siebel_user_exists(db_container, uid, dry_run):
        print(f"  ERROR: {uid} not found in SIEBEL.S_USER — "
              "schema import may not include this user. Skipping.")
        return False

    return create_db_user(user, db_container, dry_run)


# ── Main ──────────────────────────────────────────────────────────────────────

def main():
    parser = argparse.ArgumentParser(description="Create Oracle DB accounts for Siebel test users")
    parser.add_argument("--file",         default="scripts/test-users.yml", help="User definition YAML")
    parser.add_argument("--env",          default=".env",                   help="Path to .env")
    parser.add_argument("--dry-run",      action="store_true",              help="Print actions, no execution")
    parser.add_argument("--skip-profile", action="store_true",              help="Skip Oracle profile ALTER")
    args = parser.parse_args()

    if args.dry_run:
        print("=" * 55)
        print("DRY-RUN MODE — no changes will be made")
        print("=" * 55)

    env   = load_env(args.env)
    users = load_users(args.file)

    if not users:
        sys.exit("No users defined in YAML.")

    db_container = env.get("DB_HOST", "db19sbl249")

    if not args.skip_profile:
        apply_profile_settings(db_container, args.dry_run)

    results = {}
    for user in users:
        uid = user.get("user_id", "UNKNOWN")
        results[uid] = process_user(user, db_container, args.dry_run)

    print(f"\n{'═' * 55}")
    print("SUMMARY")
    print(f"{'═' * 55}")
    for uid, ok in results.items():
        print(f"  {'✓' if ok else '✗'}  {uid}")

    failed = [u for u, ok in results.items() if not ok]
    if failed:
        sys.exit(f"\n{len(failed)} user(s) failed.")
    else:
        print(f"\nAll {len(results)} user(s) complete.")


if __name__ == "__main__":
    main()
