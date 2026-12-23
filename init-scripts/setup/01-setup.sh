#!/bin/bash
# Creates the Oracle directory object, tablespaces, and password profile
# settings before the full PDB import runs. Users and roles come from the dump;
# 02-create-missing-accounts.sh fills in any the dump could not carry.

TEMPLATE="$(dirname "${BASH_SOURCE[0]}")/01-setup.sql.template"

sqlplus -s sys/"${ORACLE_PWD}"@//localhost:1521/ORCLPDB1 as sysdba @"$TEMPLATE"
