#!/bin/bash
# Sets Oracle optimizer parameters required for Siebel performance.
# Without these, Oracle defaults cause full-table scans on Siebel's indexed schema,
# turning workspace operations that should take minutes into hours.
#
# These are PDB-level settings (applied to ORCLPDB1) persisted in the SPfile.

echo "==> Applying Siebel-required Oracle optimizer parameters to ORCLPDB1..."

sqlplus -s / as sysdba << 'EOF'
ALTER SESSION SET CONTAINER = ORCLPDB1;

-- Oracle default (100) treats index access as equally expensive as full table scans.
-- At 20, Oracle strongly prefers indexes — critical for Siebel's heavily-indexed schema.
ALTER SYSTEM SET optimizer_index_cost_adj = 20 SCOPE=BOTH;

-- Oracle default (0) assumes no index blocks are cached. At 90, Oracle accounts for
-- the buffer cache, further encouraging index use over FTS.
ALTER SYSTEM SET optimizer_index_caching = 90 SCOPE=BOTH;

-- Prevents Oracle from choosing bitmap-style plans for B-tree indexes,
-- which can perform poorly under Siebel's OLTP-heavy workload.
ALTER SYSTEM SET "_b_tree_bitmap_plans" = FALSE SCOPE=SPFILE;

SELECT NAME, VALUE FROM V$PARAMETER
WHERE NAME IN ('optimizer_index_cost_adj', 'optimizer_index_caching')
ORDER BY NAME;

EXIT;
EOF

echo "==> Optimizer tuning complete."
