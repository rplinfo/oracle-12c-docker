#!/bin/bash
# Saudável só quando a instância está OPEN e o init terminou.
[ -f "${ORACLE_BASE}/oradata/.initialized" ] || exit 1
status=$(su oracle -s /bin/bash -c "echo 'SET HEADING OFF FEEDBACK OFF
SELECT status FROM v\$instance;' | ${ORACLE_HOME}/bin/sqlplus -S -L / as sysdba" | tr -d '[:space:]')
[ "${status}" = "OPEN" ]
