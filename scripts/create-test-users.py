#!/usr/bin/env python3
"""
create-test-users.py — Create Siebel test user accounts from a YAML definition.

Phase 1 (Oracle DB):   CREATE USER with SSE_ROLE via sqlplus in the DB container.
Phase 2 (Siebel REST): Create Employee record, assign Position, assign Responsibilities.

Usage:
    python3 scripts/create-test-users.py [--dry-run] [--skip-db] [--file PATH] [--env PATH]

Options:
    --dry-run    Print all actions without executing any of them.
    --skip-db    Skip Oracle DB user creation (useful if DB user already exists).
    --file PATH  Path to user YAML (default: scripts/test-users.yml).
    --env PATH   Path to .env file (default: .env).

Requires: pip3 install pyyaml

REST API notes:
    The Siebel REST paths below follow Siebel 24.x standard Business Object/Component
    naming. If a call fails with 404 or "invalid BO", check the exact BO/BC names in
    your environment via:
        curl -sk -u SADMIN:pwd https://host:4443/siebel/v1.0/data
"""

import argparse
import base64
import json
import os
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
import ssl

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
    # Merge defaults into each user (user-level keys take precedence)
    for u in users:
        for k, v in defaults.items():
            u.setdefault(k, v)
    return users


# ── Oracle DB phase ───────────────────────────────────────────────────────────

PROFILE_SQL = """\
ALTER SESSION SET "_ORACLE_SCRIPT"=TRUE;
ALTER PROFILE DEFAULT LIMIT PASSWORD_VERIFY_FUNCTION NULL;
ALTER PROFILE DEFAULT LIMIT PASSWORD_REUSE_MAX UNLIMITED;
ALTER PROFILE DEFAULT LIMIT PASSWORD_REUSE_TIME UNLIMITED;
ALTER PROFILE DEFAULT LIMIT PASSWORD_LIFE_TIME UNLIMITED;
ALTER PROFILE DEFAULT LIMIT FAILED_LOGIN_ATTEMPTS UNLIMITED;
EXIT;
"""


def run_sql(db_container, sql, dry_run):
    """Run SQL in the DB container via docker exec sqlplus."""
    if dry_run:
        print(f"    [DRY-RUN] sqlplus:\n{sql}")
        return True
    cmd = ["docker", "exec", "-i", db_container, "bash", "-c",
           "export ORACLE_SID=ORCLCDB; sqlplus -s / as sysdba"]
    try:
        r = subprocess.run(cmd, input=sql, capture_output=True, text=True, timeout=30)
        out = r.stdout + r.stderr
        # ORA-00955 = object name already in use — treat as success (idempotent)
        if "ORA-" in out and "ORA-00955" not in out:
            print(f"    ERROR: {out.strip()}")
            return False
        if "ORA-00955" in out:
            print("    SKIP: Oracle user already exists")
        return True
    except subprocess.TimeoutExpired:
        print("    ERROR: sqlplus timed out")
        return False


def apply_profile_settings(db_container, dry_run):
    print("Applying Oracle profile settings (idempotent)...")
    return run_sql(db_container, PROFILE_SQL, dry_run)


def create_db_user(user, db_container, dry_run):
    uid = user['user_id']
    ts  = user.get('tablespace', 'SIEBEL_DATA')
    tmp = user.get('temp_tablespace', 'TEMP')
    role = user.get('oracle_role', 'SSE_ROLE')

    sql = f"""\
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


# ── Siebel REST client ────────────────────────────────────────────────────────

class SiebelClient:
    def __init__(self, base_url, username, password, dry_run=False):
        self.base = base_url.rstrip('/')
        self.dry_run = dry_run
        token = base64.b64encode(f"{username}:{password}".encode()).decode()
        self.headers = {
            "Authorization": f"Basic {token}",
            "Content-Type": "application/json",
            "Accept": "application/json",
        }
        self.ctx = ssl.create_default_context()
        self.ctx.check_hostname = False
        self.ctx.verify_mode = ssl.CERT_NONE

    def _get(self, path, params=None):
        url = self.base + path
        if params:
            url += "?" + urllib.parse.urlencode(params)
        req = urllib.request.Request(url, headers=self.headers)
        with urllib.request.urlopen(req, context=self.ctx, timeout=30) as r:
            return json.loads(r.read())

    def _post(self, path, payload):
        if self.dry_run:
            print(f"    [DRY-RUN] POST {path}")
            print(f"    {json.dumps(payload)}")
            return {"Id": "DRY-RUN"}
        url = self.base + path
        data = json.dumps(payload).encode()
        req = urllib.request.Request(url, data=data, headers=self.headers, method="POST")
        try:
            with urllib.request.urlopen(req, context=self.ctx, timeout=30) as r:
                return json.loads(r.read())
        except urllib.error.HTTPError as e:
            raise RuntimeError(f"POST {path} → HTTP {e.code}: {e.read().decode()}")

    # ── Lookup helpers ────────────────────────────────────────────────────────

    def find_employee(self, login):
        """Return existing employee dict or None."""
        if self.dry_run:
            return None
        resp = self._get("/data/User/Employee", {
            "searchspec": f'[Login]="{login}"',
            "fields": "Id,Login",
        })
        items = resp.get("items", [])
        return items[0] if items else None

    def find_row_id(self, bo, bc, name_field, name_value):
        """Generic lookup: return Id of first match or None."""
        if self.dry_run:
            return f"DRY-RUN-{bc}-ID"
        resp = self._get(f"/data/{bo}/{bc}", {
            "searchspec": f'[{name_field}]="{name_value}"',
            "fields": f"Id,{name_field}",
        })
        items = resp.get("items", [])
        return items[0]["Id"] if items else None

    # ── Employee operations ───────────────────────────────────────────────────

    def create_employee(self, user):
        payload = {
            "Login": user["user_id"],
            "First Name": user["first_name"],
            "Last Name": user["last_name"],
            "Employee Status": "Active",
        }
        resp = self._post("/data/User/Employee", payload)
        return resp.get("Id", resp.get("id", ""))

    def assign_position(self, emp_id, position_name):
        pos_id = self.find_row_id("Position", "Position", "Name", position_name)
        if not pos_id:
            raise RuntimeError(f"Position not found: '{position_name}' — verify name matches Siebel exactly")
        # Child BC under Employee for position assignment
        # If this path fails, check your BO/BC names:
        #   curl -sk -u SADMIN:pwd https://host:4443/siebel/v1.0/data/User/Employee/{emp_id}
        self._post(f"/data/User/Employee/{emp_id}/Employee Position", {
            "Position Id": pos_id,
            "Primary": "Y",
        })

    def assign_responsibility(self, emp_id, resp_name):
        resp_id = self.find_row_id("Responsibility", "Responsibility", "Name", resp_name)
        if not resp_id:
            raise RuntimeError(f"Responsibility not found: '{resp_name}' — verify name matches Siebel exactly")
        self._post(f"/data/User/Employee/{emp_id}/Employee Responsibilities", {
            "Responsibility Id": resp_id,
        })


# ── Per-user orchestration ────────────────────────────────────────────────────

def process_user(user, client, db_container, skip_db, dry_run):
    uid = user['user_id']
    print(f"\n{'─' * 55}")
    print(f"  {uid}  |  {user.get('position', '')}  |  mirror: {user.get('mirror', '')}")
    print(f"{'─' * 55}")

    # Phase 1: Oracle DB
    if not skip_db:
        ok = create_db_user(user, db_container, dry_run)
        if not ok:
            print(f"  FAILED at DB phase — skipping Siebel steps")
            return False

    # Phase 2: Siebel Employee
    try:
        existing = client.find_employee(uid)
        if existing:
            emp_id = existing["Id"]
            print(f"  [Siebel] Employee {uid} already exists (Id={emp_id}) — skipping create")
        else:
            print(f"  [Siebel] Creating employee record")
            emp_id = client.create_employee(user)
            print(f"  [Siebel] Created (Id={emp_id})")

        position = user.get('position', '').strip()
        if position:
            print(f"  [Siebel] Assigning position: {position}")
            client.assign_position(emp_id, position)

        responsibilities = [r.strip() for r in user.get('responsibilities', []) if r.strip()]
        print(f"  [Siebel] Assigning {len(responsibilities)} responsibilities")
        failed_resps = []
        for resp in responsibilities:
            try:
                client.assign_responsibility(emp_id, resp)
                print(f"    ✓ {resp}")
            except RuntimeError as e:
                print(f"    ✗ {e}")
                failed_resps.append(resp)

        if failed_resps:
            print(f"  WARNING: {len(failed_resps)} responsibility/ies not assigned (see above)")
            return False

        print(f"  ✓ {uid} complete")
        return True

    except RuntimeError as e:
        print(f"  FAILED (Siebel): {e}")
        return False


# ── Main ──────────────────────────────────────────────────────────────────────

def main():
    parser = argparse.ArgumentParser(description="Create Siebel test users")
    parser.add_argument("--file",     default="scripts/test-users.yml", help="User definition YAML")
    parser.add_argument("--env",      default=".env",                   help="Path to .env")
    parser.add_argument("--dry-run",  action="store_true",              help="Print actions, no execution")
    parser.add_argument("--skip-db",  action="store_true",              help="Skip Oracle DB user creation")
    parser.add_argument("--skip-profile", action="store_true",          help="Skip Oracle profile ALTER (if already applied)")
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
    ai_user      = env.get("AI_USERNAME", "SADMIN")
    ai_pwd       = env.get("AI_USER_PWD", "")
    siebel_url   = "https://localhost:4443/siebel/v1.0"

    client = SiebelClient(siebel_url, ai_user, ai_pwd, dry_run=args.dry_run)

    if not args.skip_db and not args.skip_profile:
        apply_profile_settings(db_container, args.dry_run)

    results = {}
    for user in users:
        uid = user.get("user_id", "UNKNOWN")
        results[uid] = process_user(user, client, db_container, args.skip_db, args.dry_run)

    # Summary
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
