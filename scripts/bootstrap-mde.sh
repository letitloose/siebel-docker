#!/bin/bash
# Git Bash (MSYS2) auto-converts Unix paths to Windows paths before passing
# them to external commands. This breaks docker --workdir /config and similar.
export MSYS_NO_PATHCONV=1
# Bootstraps the Siebel Enterprise inside the MDE container by replicating
# the REST API calls the original Ansible playbook (0004) made against the
# Siebel Cloud Gateway management API. See docs/bootstrap.md for the full
# explanation of what each step does and why.
#
# Idempotent: the script force-recreates the mde container itself before
# doing anything else, so it always starts from the same clean
# just-built state regardless of whether a previous run partially
# succeeded, hung, or failed. Run after the database import has completed.

set -Eeuo pipefail

cd "$(dirname "$0")/.."
set -a
source .env
set +a

source scripts/lib/siebel-health.sh
trap 'echo "ERROR: bootstrap-mde.sh stopped unexpectedly at line ${LINENO}." >&2' ERR

AUTH="${AI_USERNAME}:${AI_USER_PWD}"
CURL_MAX_TIME=120

# Fixed Siebel account names. Their passwords come from .env, but renaming them
# here would not rename the database users, so they are not configurable.
SIEBEL_TABLEOWNER=SIEBEL
SIEBEL_ANON_USER=GUESTCST

# Performs a curl request against the Cloud Gateway API and prints the
# response. -k is required because the server uses the self-signed
# certificate generated at image build time. --max-time bounds how long
# a single call can hang, so a stuck request fails loudly instead of
# blocking the script forever.
api() {
    local method=$1
    local path=$2
    local body=${3:-}
    local args=(-sk --max-time "$CURL_MAX_TIME" -w '\n%{http_code}' -X "$method" --user "$AUTH")
    [ -n "$body" ] && args+=(-H "Content-Type: application/json" -d "$body")

    local out code
    out=$(curl "${args[@]}" "${MDE_URL}${path}") || true
    code=${out##*$'\n'}
    out=${out%$'\n'*}
    echo "$out"
    # The gateway can report a failure in the body of a 200 response.
    if [[ ! "$code" =~ ^2 ]] || echo "$out" | grep -qE 'Validation Failed|"status"[[:space:]]*:[[:space:]]*"[^"]*Error'; then
        echo "ERROR: ${method} ${path} failed (HTTP ${code}). Aborting." >&2
        echo "Log: siebel-volumes/MDE01/cloudgateway/logs/cloudgateway.log" >&2
        exit 1
    fi
}

# Polls a deployment until it reports "Deployed". The enterprise can take about 30 minutes.
# Gives up after 60 minutes, or sooner if the gateway keeps answering with something other
# than "in progress": 3 minutes for an error, 15 minutes for no answer (it can be busy).
wait_for_deployed() {
    local path=$1 start elapsed response code status bad_since="" bad_for limit
    start=$(date +%s)
    echo "Waiting for ${path} to report Deployed..."
    while true; do
        response=$(curl -sk --max-time 30 -w '\n%{http_code}' "${MDE_URL}${path}" --user "$AUTH") || true
        code=${response##*$'\n'}
        response=${response%$'\n'*}
        status=$(tr -d '\n' <<< "$response" | grep -oE '"Status"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | cut -d'"' -f4) || true
        elapsed=$(( $(date +%s) - start ))
        echo "    [$(now)] (+${elapsed}s) ${status:-no status} (HTTP ${code})"
        [ "$status" != Deployed ] || return 0

        if [[ "$code" = 200 && "$status" =~ [Pp]rogress ]]; then
            bad_since=""
        else
            : "${bad_since:=$(date +%s)}"
            bad_for=$(( $(date +%s) - bad_since ))
            limit=180
            [ "$code" != 000 ] || limit=900
            if [ "$bad_for" -ge "$limit" ]; then
                echo "    Last answer: ${response:0:500}" >&2
                fail "${path} is not deploying: ${status:-no status} (HTTP ${code}) for ${bad_for}s." "${LOGS}/cloudgateway/logs/"
            fi
        fi
        [ "$elapsed" -lt 3600 ] || fail "${path} did not report Deployed after ${elapsed}s." "${LOGS}/cloudgateway/logs/"
        sleep 10
    done
}

echo "==> Preparing host volume directories for sysadmin WinSCP access"
LOG_DIRS=(
    siebel-volumes/MDE01/siebsrvr/log
    siebel-volumes/MDE01/siebsrvr/enterprises/dev01/siebses1/log
    siebel-volumes/MDE01/gtwysrvr/log
    siebel-volumes/MDE01/cloudgateway/logs
    siebel-volumes/MDE01/appinterface/logs
)
for dir in "${LOG_DIRS[@]}"; do
    if [ "$(stat -c '%u:%g' "$dir" 2>/dev/null)" != "${SIEBEL_UID}:${SIEBEL_GID}" ]; then
        sudo mkdir -p "${LOG_DIRS[@]}"
        sudo chown -R "${SIEBEL_UID}:${SIEBEL_GID}" siebel-volumes/MDE01/
        sudo chmod -R 755 siebel-volumes/MDE01/
        break
    fi
done

echo "==> Recreating the mde container for a guaranteed clean starting state"
docker compose up -d --force-recreate mde
./scripts/block-outbound.sh
echo "==> Waiting for Siebel schema to be ready"
echo "    This only waits; it never starts an import. Ready in seconds if the import is already done."
echo "    Polling every 10s for the first 5 minutes, then every minute if still waiting."
db_wait_start=$(date +%s)
# Table count for the progress message, from the log export-db.sh writes beside the dump.
# A few system tables are exported but not imported, so progress stops just short of it.
export_log="/opt/oracle/dumps/${DUMP_FILE%_%U.dmp}_export.log"
db_poll_interval=10
idle_since=""
while true; do
    [ -n "$(docker compose ps -q --status running oracle19c)" ] \
        || fail "the database container is not running." "docker compose logs --tail 50 oracle19c"
    db_reply=$(docker compose exec -T oracle19c bash -c \
        "echo 'SELECT count(*) FROM siebel.s_user;' | timeout 30 sqlplus -s -L sys/${ORACLE_PWD}@//localhost:1521/ORCLPDB1 as sysdba" \
        2>&1) || true
    schema_ready=$(grep -qE '^[[:space:]]*[1-9][0-9]*[[:space:]]*$' <<< "$db_reply" && echo yes || echo no)
    # pgrep misses impdp's Oracle worker processes (DM/DW); dba_datapump_jobs
    # is the authoritative signal for whether an import is still executing.
    import_running=$(docker compose exec -T oracle19c bash -c \
        "echo \"SELECT count(*) FROM dba_datapump_jobs WHERE operation='IMPORT' AND state='EXECUTING';\" | timeout 30 sqlplus -s sys/${ORACLE_PWD}@//localhost:1521/ORCLPDB1 as sysdba" \
        2>/dev/null | grep -qE '^[[:space:]]*[1-9][0-9]*[[:space:]]*$' && echo yes || echo no)

    # Creating the database comes before the import, and the setup scripts keep working after it.
    setup_running=$(docker compose exec -T oracle19c bash -c \
        'grep -lsa -e "runUserScript[s].sh" -e "createD[B].sh" /proc/[0-9]*/cmdline' 2>/dev/null | grep -q . && echo yes || echo no)

    if [ "$schema_ready" = "yes" ] && [ "$import_running" = "no" ] && [ "$setup_running" = "no" ]; then
        break
    fi

    if [ "$setup_running" = "no" ] && [ "$import_running" = "no" ] \
        && docker compose exec -T oracle19c test -s /opt/oracle/oradata/import_problems.txt 2>/dev/null; then
        break
    fi

    # Nothing is creating, importing or setting up, so waiting only helps if Oracle is still
    # starting. A missing or empty table, or a refused password, will not fix itself.
    if [ "$setup_running" = "no" ] && [ "$import_running" = "no" ]; then
        : "${idle_since:=$(date +%s)}"
        idle_limit=1800
        ! grep -qE 'ORA-(00942|01017|01005)|^[[:space:]]*0[[:space:]]*$' <<< "$db_reply" || idle_limit=300
        if [ $(( $(date +%s) - idle_since )) -ge "$idle_limit" ]; then
            echo "    The database answers: $(grep -E 'ORA-|SP2-|^[[:space:]]*[0-9]+[[:space:]]*$' <<< "$db_reply" | head -1 || true)" >&2
            echo "    ORA-01017 means ORACLE_PWD in .env is wrong. ORA-00942 or 0 means the Siebel tables were not imported." >&2
            fail "the Siebel tables are not there and no import is running." "docker compose logs --tail 100 oracle19c, and impdp_siebel.log in the dumps directory"
        fi
    else
        idle_since=""
    fi

    elapsed=$(( $(date +%s) - db_wait_start ))
    if [ "$elapsed" -gt 300 ] && [ "$db_poll_interval" -eq 10 ]; then
        db_poll_interval=60
        echo "    [$(date '+%H:%M:%S')] Still waiting — now checking every minute."
    fi

    imported=$(docker compose exec -T oracle19c grep -c '. . imported' /opt/oracle/dumps/impdp_siebel.log 2>/dev/null || true)
    import_total=$(docker compose exec -T oracle19c grep -c '^\. \. exported' "$export_log" 2>/dev/null || true)
    last_obj=$(docker compose logs oracle19c 2>/dev/null \
        | grep "Processing object type" | tail -1 \
        | sed 's/.*Processing object type //') || true
    if [ "$import_running" = "yes" ]; then
        echo "    [$(date '+%H:%M:%S')] ${imported:-0}${import_total:+ of about ${import_total}} tables imported — phase: ${last_obj:-waiting for import to start}"
    else
        echo "    [$(date '+%H:%M:%S')] Waiting for database..."
    fi
    sleep "$db_poll_interval"
done
echo "==> Checking the import before configuring Siebel"
if docker compose exec -T oracle19c test -s /opt/oracle/oradata/import_problems.txt; then
    echo "ERROR: the import lost data or grants:" >&2
    docker compose exec -T oracle19c cat /opt/oracle/oradata/import_problems.txt >&2
    echo "Do not continue until you know what each line means. Log: impdp_siebel.log in the dumps directory." >&2
    echo "If something you need was lost, fix the cause and run scripts/reset.sh, which imports everything again." >&2
    echo "If none of it matters, this accepts the losses and sets up Siebel on the imported data (no new import):" >&2
    echo "  docker compose exec oracle19c rm /opt/oracle/oradata/import_problems.txt && ./scripts/bootstrap-mde.sh" >&2
    exit 1
fi
check_login() {
    printf 'SELECT count(*) FROM siebel.s_user;\n' | docker compose exec -T -e LOGIN_PWD="$2" oracle19c bash -c \
        "timeout 60 sqlplus -s -L \"$1/\\\"\$LOGIN_PWD\\\"@//localhost:1521/ORCLPDB1\"" 2>&1 || true
}
for account in "${AI_USERNAME}:AI_USER_PWD" "${SIEBEL_ANON_USER}:SIEBEL_ANON_PWD"; do
    user=${account%%:*} pwd_var=${account##*:}
    result=$(check_login "$user" "${!pwd_var}")
    if ! echo "$result" | grep -qE '^[[:space:]]*[1-9][0-9]*[[:space:]]*$'; then
        echo "ERROR: ${user} cannot log in with ${pwd_var} from .env and read the Siebel tables:" >&2
        echo "$result" | grep -E 'ORA-|SP2-' | head -3 >&2
        exit 1
    fi
done
echo "    Import is complete; ${AI_USERNAME} and ${SIEBEL_ANON_USER} can read the Siebel tables."

# Reporting copies can have all the business data and none of these. Siebel cannot start then.
config_tables="S_APP_VER S_REPOSITORY S_WORKSPACE S_APPLET"
config_reply=$(for t in $config_tables; do
        echo "SELECT 'rows ${t} ' || count(*) FROM siebel.${t} WHERE rownum = 1;"
    done | docker compose exec -T oracle19c bash -c \
        "timeout 60 sqlplus -s -L sys/${ORACLE_PWD}@//localhost:1521/ORCLPDB1 as sysdba" 2>&1) || true
grep -q '^rows ' <<< "$config_reply" || grep -q 'ORA-00942' <<< "$config_reply" \
    || fail "could not check the Siebel configuration tables: $(grep -m1 -E 'ORA-|SP2-' <<< "$config_reply" || echo "no answer from the database")"
config_missing=""
for t in $config_tables; do
    grep -qE "^rows ${t} 1[[:space:]]*$" <<< "$config_reply" || config_missing+=" ${t}"
done
if [ -n "$config_missing" ]; then
    grep -E 'ORA-|SP2-' <<< "$config_reply" | head -3 >&2 || true
    echo "ERROR: this database has no Siebel configuration, so Siebel cannot start. Empty or missing:${config_missing}" >&2
    echo "    Load it from an export of an environment that has it: ./scripts/load-config.sh NAME" >&2
    echo "    See Troubleshooting in docs/setup-from-db-export.md. Nothing was configured." >&2
    exit 1
fi
echo "    The Siebel configuration is there."

./scripts/disable-outbound-data.sh

echo "==> Starting internal Tomcat (Cloud Gateway)"
docker compose exec -T --workdir /config mde bash ./start_ai_internal.sh

echo "==> Starting external Tomcat (Application Interface)"
docker compose exec -T --workdir /config mde bash ./start_ai_external.sh

echo "==> Waiting for management API to be reachable"
wait_for "management API" 600 "${LOGS}/cloudgateway/logs/ and ${LOGS}/appinterface/logs/" gateway_api_ready

echo "==> 1. Setting Cloud Gateway host info"
api POST /cginfo "{
  \"CGHostURI\": \"${MDE_HOSTNAME}.${PKI_DOMAIN}:${SES_REDIRECT_PORT}\",
  \"CGTlsPort\": \"${GW_TLS_PORT}\"
}"

echo "==> 2. Configuring the Gateway security profile (DB-backed authentication)"
api POST /cloudgateway/GatewaySecurityProfile "{
  \"Profile\": {\"ProfileName\": \"Siebel\"},
  \"SecurityConfigParams\": {
    \"DataSources\": [{
      \"Name\": \"${DB_SERVICE}\",
      \"Type\": \"DB\",
      \"Host\": \"${DB_HOST}\",
      \"Port\": \"${DB_PORT}\",
      \"SqlStyle\": \"Oracle\",
      \"Endpoint\": \"${DB_SERVICE}\",
      \"TableOwner\": \"${SIEBEL_TABLEOWNER}\",
      \"HashUserPwd\": false,
      \"CRC\": \"\"
    }],
    \"SecAdptName\": \"DBSecAdpt\",
    \"SecAdptMode\": \"DB\",
    \"NSAdminRole\": [\"Siebel Administrator\"],
    \"TestUserName\": \"${AI_USERNAME}\",
    \"TestUserPwd\": \"${AI_USER_PWD}\",
    \"DBSecurityAdapterDataSource\": \"${DB_SERVICE}\",
    \"DBSecurityAdapterPropagateChange\": false
  }
}"

if [ "${ALLOW_OUTBOUND:-false}" = true ]; then
echo "==> Importing CaseCenter TLS intermediates into Siebel keystore"
# outboundeai uses siebelkeystore.jks as its TLS truststore for outbound HTTPS.
# The JRE's 2016 cacerts bundle lacks the newer Sectigo intermediate CAs that sign
# nyjc.casecenter.thomsonreuters.com, causing PKIX path building failures at runtime.
# Fetch and import the chain now so the first outbound EAI call succeeds.
docker compose exec -T mde bash << 'TRUSTIMPORT'
KEYTOOL=/siebel/mde/jre/1.8.0/bin/keytool
KS=/siebel/mde/applicationcontainer_internal/siebelcerts/siebelkeystore.jks
KSPASS=thehardestpasswordintheworld

openssl s_client -connect nyjc.casecenter.thomsonreuters.com:443 -showcerts \
    </dev/null 2>/dev/null > /tmp/cc_chain.txt

awk '
  /-----BEGIN CERTIFICATE-----/ { n++; in_cert=1 }
  in_cert { print > "/tmp/cc_cert_"n".pem" }
  /-----END CERTIFICATE-----/ { in_cert=0 }
' /tmp/cc_chain.txt

for i in 2 3 4 5; do
    f="/tmp/cc_cert_${i}.pem"
    [ -f "$f" ] || continue
    CN=$(openssl x509 -in "$f" -noout -subject 2>/dev/null \
        | sed 's/.*CN *= *//;s/,.*//;s/[^A-Za-z0-9]/-/g' \
        | tr '[:upper:]' '[:lower:]' | cut -c1-40)
    ALIAS="casecenter-ca-${i}-${CN}"
    $KEYTOOL -import -noprompt -alias "$ALIAS" -file "$f" \
        -keystore "$KS" -storepass "$KSPASS" 2>&1 | grep -v 'already exists' || true
    echo "    Imported: ${CN}"
done
echo "    Trust store updated."
TRUSTIMPORT
fi

echo "==> Restarting internal Tomcat (security profile now configured + TLS trust updated)"
# The internal Tomcat started before step 2 configured the security profile, which
# causes SecurityManager to fail its DB auth test at first startup (ORA-01017).
# Restarting here picks up the configured profile and the newly imported trust certs.
docker compose exec -T mde bash -c "
    cd /siebel/mde/applicationcontainer_internal/bin
    ./shutdown.sh 2>/dev/null
    sleep 8
    ./startup.sh
"
echo "==> Waiting for management API after restart"
wait_for "management API" 600 "${LOGS}/cloudgateway/logs/ and ${LOGS}/appinterface/logs/" gateway_api_ready

echo "==> 3. Bootstrapping the Cloud Gateway registry"
api POST /cloudgateway/bootstrapCG "{
  \"registryPort\": \"${GW_REGISTRY_PORT}\",
  \"registryUserName\": \"${AI_USERNAME}\",
  \"registryPassword\": \"${AI_USER_PWD}\",
  \"PrimaryLanguage\": \"${SIEBEL_PRIMARY_LANG}\"
}"

echo "==> 4. Creating the Enterprise profile"
api POST /cloudgateway/profiles/enterprises/ "{
  \"Profile\": {\"ProfileName\": \"enterprise_profile\"},
  \"EnterpriseConfigParams\": {
    \"ServerFileSystem\": \"/sfs\",
    \"UserName\": \"${AI_USERNAME}\",
    \"Password\": \"${AI_USER_PWD}\",
    \"DatabasePlatform\": \"Oracle\",
    \"DBConnectString\": \"${DB_SERVICE}\",
    \"DBUsername\": \"${AI_USERNAME}\",
    \"DBUserPasswd\": \"${AI_USER_PWD}\",
    \"TableOwner\": \"${SIEBEL_TABLEOWNER}\",
    \"SecAdptProfileName\": \"Gateway\",
    \"PrimaryLanguage\": \"${SIEBEL_PRIMARY_LANG}\",
    \"Encrypt\": \"SISNAPITLS\",
    \"CACertFileName\": \"/siebel/pki/truststore.jks\",
    \"KeyFileName\": \"/siebel/pki/keystore.jks\",
    \"KeyFilePassword\": \"${PKI_PWD}\",
    \"PeerAuth\": true,
    \"PeerCertValidation\": true
  }
}"

echo "==> 5. Creating the Server profile"
api POST /cloudgateway/profiles/servers/ "{
  \"Profile\": {\"ProfileName\": \"server_profile\"},
  \"ServerConfigParams\": {
    \"Username\": \"${AI_USERNAME}\",
    \"Password\": \"${AI_USER_PWD}\",
    \"AnonLoginUserName\": \"${SIEBEL_ANON_USER}\",
    \"AnonLoginPassword\": \"${SIEBEL_ANON_PWD}\",
    \"EnableCompGroupsSIA\": \"ADM, CommMgmt, DataQual, EAI, CallCenter, PublicSector, SiebelWebTools, eChannel, Workflow, XMLPReport\",
    \"SCBPort\": \"2321\",
    \"LocalSynchMgrPort\": \"40400\",
    \"ModifyServerEncrypt\": true,
    \"ModifyServerAuth\": true,
    \"Encrypt\": \"SISNAPITLS\",
    \"CertFileNameServer\": \"/siebel/pki/keystore.jks\",
    \"CACertFileName\": \"/siebel/pki/truststore.jks\",
    \"ClusteringEnvironmentSetup\": \"NotClustered\",
    \"UseOracleConnector\": \"true\"
  }
}"

echo "==> 6. Creating the Application Interface profile"
api POST /cloudgateway/profiles/swsm/ "{
  \"Profile\": {\"ProfileName\": \"ai_profile\"},
  \"ConfigParam\": {
    \"defaults\": {
      \"DoCompression\": true,
      \"EnableFQDN\": false,
      \"AuthenticationProperties\": {
        \"SessionTimeout\": 900,
        \"GuestSessionTimeout\": 300,
        \"SessionTimeoutWLMethod\": \"HeartBeat\",
        \"SessionTimeoutWLCommand\": \"UpdatePrefMsg\",
        \"SessionTokenMaxAge\": 2880,
        \"SessionTokenTimeout\": 900,
        \"SingleSignOn\": false,
        \"AnonUserName\": \"${SIEBEL_ANON_USER}\",
        \"AnonPassword\": \"${SIEBEL_ANON_PWD}\"
      }
    },
    \"RESTInBound\": {
      \"RESTAuthenticationProperties\": {
        \"AnonUserName\": \"${SIEBEL_ANON_USER}\",
        \"AnonPassword\": \"${SIEBEL_ANON_PWD}\",
        \"AuthenticationType\": \"Basic\",
        \"SessKeepAlive\": 10,
        \"ValidateCertificate\": true
      },
      \"LogProperties\": {\"LogLevel\": \"ERROR\"},
      \"ObjectManager\": \"eaiobjmgr_${SIEBEL_PRIMARY_LANG}\",
      \"Baseuri\": \"${MDE_HOSTNAME}.${PKI_DOMAIN}:${AI_REDIRECT_PORT}/siebel/v1.0/\",
      \"MaxConnections\": 20,
      \"RESTResourceParamList\": []
    },
    \"UI\": {\"LogProperties\": {\"LogLevel\": \"ERROR\"}},
    \"EAI\": {\"LogProperties\": {\"LogLevel\": \"ERROR\"}},
    \"DAV\": {\"LogProperties\": {\"LogLevel\": \"ERROR\"}},
    \"RESTOutBound\": {\"LogProperties\": {\"LogLevel\": \"ERROR\"}},
    \"SOAPOutBound\": {\"LogProperties\": {\"LogLevel\": \"ERROR\"}},
    \"Applications\": [
      {
        \"Name\": \"eai\",
        \"ObjectManager\": \"eaiobjmgr_${SIEBEL_PRIMARY_LANG}\",
        \"Language\": \"${SIEBEL_PRIMARY_LANG}\",
        \"StartCommand\": \"\",
        \"EnableExtServiceOnly\": false,
        \"AvailableInSiebelMobile\": false,
        \"AuthenticationProperties\": {
          \"SessionTimeout\": 900,
          \"GuestSessionTimeout\": 300,
          \"SessionTimeoutWLMethod\": \"HeartBeat\",
          \"SessionTimeoutWLCommand\": \"UpdatePrefMsg\",
          \"SessionTokenMaxAge\": 2880,
          \"SessionTokenTimeout\": 900,
          \"SingleSignOn\": false,
          \"AnonUserName\": \"${SIEBEL_ANON_USER}\",
          \"AnonPassword\": \"${SIEBEL_ANON_PWD}\"
        }
      },
      {
        \"Name\": \"publicsector\",
        \"ObjectManager\": \"psccobjmgr_${SIEBEL_PRIMARY_LANG}\",
        \"Language\": \"${SIEBEL_PRIMARY_LANG}\",
        \"StartCommand\": \"\",
        \"EnableExtServiceOnly\": false,
        \"AvailableInSiebelMobile\": false,
        \"AuthenticationProperties\": {
          \"SessionTimeout\": 900,
          \"GuestSessionTimeout\": 300,
          \"SessionTimeoutWLMethod\": \"HeartBeat\",
          \"SessionTimeoutWLCommand\": \"UpdatePrefMsg\",
          \"SessionTokenMaxAge\": 2880,
          \"SessionTokenTimeout\": 900,
          \"SingleSignOn\": false,
          \"AnonUserName\": \"${SIEBEL_ANON_USER}\",
          \"AnonPassword\": \"${SIEBEL_ANON_PWD}\"
        }
      },
      {
        \"Name\": \"callcenter\",
        \"ObjectManager\": \"sccobjmgr_${SIEBEL_PRIMARY_LANG}\",
        \"Language\": \"${SIEBEL_PRIMARY_LANG}\",
        \"StartCommand\": \"\",
        \"EnableExtServiceOnly\": false,
        \"AvailableInSiebelMobile\": false,
        \"AuthenticationProperties\": {
          \"SessionTimeout\": 900,
          \"GuestSessionTimeout\": 300,
          \"SessionTimeoutWLMethod\": \"HeartBeat\",
          \"SessionTimeoutWLCommand\": \"UpdatePrefMsg\",
          \"SessionTokenMaxAge\": 2880,
          \"SessionTokenTimeout\": 900,
          \"SingleSignOn\": false,
          \"AnonUserName\": \"${SIEBEL_ANON_USER}\",
          \"AnonPassword\": \"${SIEBEL_ANON_PWD}\"
        }
      },
      {
        \"Name\": \"webtools\",
        \"ObjectManager\": \"SWToolsObjMgr_${SIEBEL_PRIMARY_LANG}\",
        \"Language\": \"${SIEBEL_PRIMARY_LANG}\",
        \"StartCommand\": \"\",
        \"EnableExtServiceOnly\": false,
        \"AvailableInSiebelMobile\": false,
        \"AuthenticationProperties\": {
          \"SessionTimeout\": 900,
          \"GuestSessionTimeout\": 300,
          \"SessionTimeoutWLMethod\": \"HeartBeat\",
          \"SessionTimeoutWLCommand\": \"UpdatePrefMsg\",
          \"SessionTokenMaxAge\": 2880,
          \"SessionTokenTimeout\": 900,
          \"SingleSignOn\": false,
          \"AnonUserName\": \"${SIEBEL_ANON_USER}\",
          \"AnonPassword\": \"${SIEBEL_ANON_PWD}\"
        }
      }
    ],
    \"RESTInBoundResource\": [{\"ResourceType\": \"Data\", \"RESTResourceParamList\": []}],
    \"swe\": {
      \"Language\": \"ENU\",
      \"MaxQueryStringLength\": -1,
      \"SeedFile\": \"\",
      \"SessionMonitor\": false,
      \"AllowStats\": true
    }
  }
}"

echo "==> 7. Deploying the Enterprise"
api POST /cloudgateway/deployments/enterprises/ "{
  \"DeploymentInfo\": {\"ProfileName\": \"enterprise_profile\", \"Action\": \"Deploy\"},
  \"EnterpriseDeployParams\": {
    \"SiebelEnterprise\": \"${SIEBEL_ENTERPRISE}\",
    \"EnterpriseDesc\": \"${SIEBEL_ENTERPRISE} Enterprise\"
  }
}"
wait_for_deployed "/cloudgateway/deployments/enterprises/${SIEBEL_ENTERPRISE}"

echo "==> 8. Deploying the Server"
mark_server_start
api POST /cloudgateway/deployments/servers/ "{
  \"DeploymentInfo\": {
    \"PhysicalHostIP\": \"${MDE_HOSTNAME}.${PKI_DOMAIN}:${SES_REDIRECT_PORT}\",
    \"ProfileName\": \"server_profile\",
    \"Action\": \"Deploy\"
  },
  \"ServerDeployParams\": {
    \"SiebelServer\": \"siebses1\",
    \"SiebelServerDesc\": \"siebses1 Siebel Application Server\",
    \"DeployedLanguage\": \"${SIEBEL_PRIMARY_LANG}\"
  }
}"
wait_for_deployed "/cloudgateway/deployments/servers/siebses1"
# "Deployed" only means it was configured; the server can still stop right after.
siebsrvr_came_up || server_failed "the Siebel Server stopped right after it was deployed."

echo "==> 9. Deploying the Application Interface"
api POST /cloudgateway/deployments/swsm/ "{
  \"DeploymentInfo\": {
    \"PhysicalHostIP\": \"${MDE_HOSTNAME}.${PKI_DOMAIN}:${AI_REDIRECT_PORT}\",
    \"ProfileName\": \"ai_profile\",
    \"Action\": \"Deploy\"
  },
  \"DeploymentParam\": {
    \"Node\": \"siebsai1\",
    \"NodeDesc\": \"siebsai1 Siebel Application Interface Node\"
  }
}"
wait_for_deployed "/cloudgateway/deployments/swsm/siebsai1"

echo "==> Patching Application Interface config"
# Step 9 writes CGHostURI (FQDN) and SWSMProfile=<node-name> (siebsai1).
# The profile endpoint GET /profiles/swsm/{name} expects the profile name (ai_profile),
# not the node name (siebsai1), so we patch it here. The file stays in the container
# writable layer and persists across docker compose stop/start — no restore needed.
docker compose exec -T mde bash -c "
    sed -i 's/^SWSMProfile=siebsai1\$/SWSMProfile=ai_profile/' \
        /siebel/mde/applicationcontainer_external/webapps/applicationinterface.properties
"
echo "    SWSMProfile patched to ai_profile (profile name, not node name)."

echo "==> Waiting for Object Managers to initialise"
echo "    First bootstrap: 20-30 min (loading Siebel repository from Oracle)."
echo "    Re-bootstrap with existing DB: 3-5 min."
echo "    Stops with the reason if the Siebel Server dies meanwhile."
WAIT_INTERVAL=15 wait_for "login page" 5400 "${SERVER_LOG_DIR}/" login_or_dead

echo "==> Triggering Web Tools Object Manager initialisation in background (10-20 min)"
curl -sk --max-time 1200 \
    "https://localhost:4443/siebel/app/webtools/${SIEBEL_PRIMARY_LANG}" \
    > /dev/null 2>&1 &
echo "    Web Tools will be warm by the time you need it."

if [ "${OFFSHORE_ACCESS:-false}" = "true" ]; then
    echo "==> Offshore access setup (OFFSHORE_ACCESS=true)"

    : "${OFFSHORE_OS_USER:?Set OFFSHORE_OS_USER in .env when OFFSHORE_ACCESS=true}"
    : "${OFFSHORE_ACCOUNT_EXPIRY:?Set OFFSHORE_ACCOUNT_EXPIRY in .env when OFFSHORE_ACCESS=true}"
    : "${OFFSHORE_DB_PWD:?Set OFFSHORE_DB_PWD in .env when OFFSHORE_ACCESS=true}"

    echo "    Creating restricted Oracle account..."
    sed "s|<STRONG_PASSWORD>|${OFFSHORE_DB_PWD}|g" \
        "$(dirname "$0")/security/01-create-offshore-db-account.sql" | \
        docker compose exec -T oracle19c \
            sqlplus -s "sys/${ORACLE_PWD}@//localhost:1521/ORCLPDB1 as sysdba"

    echo "    Configuring Oracle audit policies..."
    docker compose exec -T oracle19c \
        sqlplus -s "sys/${ORACLE_PWD}@//localhost:1521/ORCLPDB1 as sysdba" \
        < "$(dirname "$0")/security/02-configure-oracle-audit.sql"

    echo "    Creating OS user '${OFFSHORE_OS_USER}' on this host..."
    sudo bash "$(dirname "$0")/security/05-setup-docker-vm-user.sh" \
        "${OFFSHORE_OS_USER}" "${OFFSHORE_ACCOUNT_EXPIRY}"

    echo ""
    echo "    Offshore setup complete."
    echo "    Next steps:"
    echo "      1. Add their SSH public key:"
    echo "           sudo tee /home/${OFFSHORE_OS_USER}/.ssh/authorized_keys <<< '<key>'"
    echo "      2. Apply bastion hardening: scripts/security/04-bastion-sshd-hardening.conf"
    echo "      3. Immediately before granting access, create a restore point:"
    echo "           sqlplus sys/...@//localhost:1521/ORCLPDB1 as sysdba @scripts/security/03-create-restore-point.sql"
fi

echo "==> Bootstrap complete. Siebel is ready:"
echo "    https://localhost:4443/siebel/app/publicsector/${SIEBEL_PRIMARY_LANG}"
echo "    https://localhost:4443/siebel/app/webtools/${SIEBEL_PRIMARY_LANG}"
echo "    Login: ${AI_USERNAME} / (value of AI_USER_PWD in .env)"
