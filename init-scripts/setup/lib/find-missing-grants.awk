# Prints the grants of the source that the copy lacks, as COMMON|STATEMENT.
#   awk -f find-missing-grants.awk COPY SOURCE     (both written by list-grants.sql)
# Skips accounts, roles and objects the copy does not have, and accounts every database has.
BEGIN { FS = "|" }
FILENAME == ARGV[1] && $1 == "A" { kind[$3] = $2; std[$3] = $4; next }
FILENAME == ARGV[1] && $1 == "O" { object[$2]; next }
FILENAME == ARGV[1] && $1 == "G" {
    have[$3]
    # Holding a grant with ADMIN or GRANT OPTION includes holding it without.
    if (sub(/ WITH (ADMIN|GRANT) OPTION;$/, ";", $3)) have[$3]
    next
}
FILENAME == ARGV[1] { next }
$1 == "A" { from[$3] = $2; next }
$1 == "G" && !($3 in have) && !seen[$3]++ {
    split($3, side, " TO \""); who = side[2]; sub(/".*/, "", who)
    if (!(who in kind) || std[who] == "Y" || kind[who] != from[who]) next
    what = substr(side[1], 7)
    if (what ~ / ON "/) { obj = what; sub(/^.* ON /, "", obj); if (!(obj in object)) next }
    else if (what ~ /^"/) { role = what; gsub(/"/, "", role); if (!(role in kind)) next }
    print $2 "|" $3
}
