#!/bin/bash
# Creates the Oracle directory object, tablespaces, and password profile
# settings before the full PDB import runs. Users, roles and grants are
# created by the import itself (from the dump's production password hashes).

TEMPLATE="$(dirname "${BASH_SOURCE[0]}")/01-setup.sql.template"

sqlplus -s sys/"${ORACLE_PWD}"@//localhost:1521/ORCLPDB1 as sysdba @"$TEMPLATE"
